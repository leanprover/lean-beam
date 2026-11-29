#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Exercise real two-target standalone construction against a private home, install root, and elan home.

Requires the oldest non-pinned and pinned targets from `scripts/ci-toolchains.py --construction-pair`
in the host elan home. Never writes outside its own temporary root except the checkout's `.lake`
build output, as any installer run does. Keep two cache-disabled constructions for the independent
rebuild check before populating and reusing a fixture-owned cache across the later failure-fence and
additive-update cases."""

import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
targets = json.loads(
    subprocess.check_output(
        [sys.executable, str(ROOT / "scripts/ci-toolchains.py"), "--construction-pair"],
        text=True,
    )
)
assert len(targets) == 2 and targets[0] != targets[1], targets
validation = Path(tempfile.mkdtemp(prefix="beam-construction-native-")).resolve()
host_elan = Path(os.environ.get("ELAN_HOME") or Path.home() / ".elan").resolve()
fixture_elan = validation / "construction-elan"
(fixture_elan / "toolchains").mkdir(parents=True)
for selector in targets:
    name = selector.replace("/", "--").replace(":", "---")
    source = host_elan / "toolchains" / name
    assert source.is_dir(), source
    (fixture_elan / "toolchains" / name).symlink_to(source, target_is_directory=True)
home = validation / "home"
home.mkdir()
env = dict(os.environ, ELAN_HOME=str(fixture_elan), LAKE_CACHE_DIR="", HOME=str(home),
           BEAM_INSTALL_ROOT=str(home / ".local/share/beam"), BEAM_BIN_HOME=str(home / ".local/bin"),
           CODEX_HOME=str(home / ".codex"), CLAUDE_HOME=str(home / ".claude"))


def install(label, *options, ok=True):
    print(f"[install-construction] {label}", flush=True)
    start = time.perf_counter()
    try:
        result = subprocess.run(["bash", "scripts/install-beam.sh", "--dont-ask", *options],
                                cwd=ROOT, env=env, capture_output=True, text=True, timeout=900)
    finally:
        print(f"[install-construction] {label} finished in {time.perf_counter() - start:.3f}s", flush=True)
    if ok and result.returncode:
        raise AssertionError(result.stdout + result.stderr)
    return result


install_root = Path(env["HOME"]) / ".local/share/beam"
install_root.mkdir(parents=True)
add_options = [option for target in targets for option in ["--add-toolchain", target]]
install("add targets to an empty installation (cache disabled)", *add_options)
options = [option for target in targets for option in ["--toolchain", target]]
generation = (install_root / "current").resolve()
record_path = generation / "manifest.json"
record_bytes = record_path.read_bytes()
record = json.loads(record_bytes)
assert record["schemaVersion"] == 4
assert len(record["components"]["targets"]) == 2
assert record["components"]["frontends"]["compilerRevision"] != record["components"]["targets"][0]["compilerRevision"]
assert {entry["toolchain"] for entry in record["components"]["targets"]} == set(targets)
assert generation.name == record["payloadHash"]
for artifact in record["artifacts"]:
    path = generation / artifact["destination"]
    assert path.is_file() and not path.is_symlink(), path
    assert hashlib.sha256(path.read_bytes()).hexdigest() == artifact["hash"], path
for target in record["components"]["targets"]:
    for role in ["daemon", "plugin"]:
        path = Path(target[role])
        assert not path.is_absolute() and path.parts[0] == "runtimes", target
        assert (generation / path).is_file(), path
assert not (generation / "libexec/beam-daemon").exists()
assert not (generation / "libexec/beam-install-runtime").exists()
print("real two-target construction and installed artifact hashes passed", flush=True)

install("second independent construction (cache disabled)", *options)
reinstalled = (install_root / "current").resolve()
if reinstalled != generation:
    # Name the artifacts whose bytes differ, so a non-reproducible build is diagnosable.
    before = {artifact["destination"]: artifact["hash"] for artifact in record["artifacts"]}
    after = {artifact["destination"]: artifact["hash"]
             for artifact in json.loads((reinstalled / "manifest.json").read_text())["artifacts"]}
    differing = sorted(path for path in before.keys() | after.keys() if before.get(path) != after.get(path))
    raise AssertionError(f"unchanged reinstall published another generation; differing artifacts: {differing}")
assert record_path.read_bytes() == record_bytes, "reuse rewrote the immutable generation"
assert len(list((install_root / "versions").iterdir())) == 1
print("unchanged reinstall reused the complete immutable generation", flush=True)

assert not (generation / ".construction").exists(), "temporary target builds reached the publication"
assert not (install_root / "state").exists(), "construction persisted state outside the generation"
assert not list(install_root.glob(".staging-*")), "construction retained a staging tree"
print("construction left no build directories or persistent cache", flush=True)

def additive_plan(*options, cold=False):
    # The lack of a terminal declines approval before any persistent setup.
    command = ["bash", "scripts/install-beam.sh", *options]
    if cold:
        command = ["bash", "-c", '. scripts/install-beam.sh; construction_tool="$PWD/.absent-helper"; main "$@"',
                   "cold-install", *options]
    return subprocess.run(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=30)


for cold in [False, True]:
    plan = additive_plan("--add-toolchain", targets[0], cold=cold)
    assert plan.returncode != 0 and "refusing to install without confirmation" in plan.stderr, plan.stderr
    assert "keep active targets and add the requested toolchains" in plan.stderr, plan.stderr
    assert all(selector in plan.stderr for selector in targets), plan.stderr
    assert "Elan will download" not in plan.stderr, plan.stderr
    assert (install_root / "current").resolve() == generation
    assert record_path.read_bytes() == record_bytes
    assert not list(install_root.glob(".staging-*"))

shortened = json.loads(record_bytes)
shortened["components"]["targets"].pop()
for invalid_record in ['{"schemaVersion":4,"payloadHash":"invalid"}', json.dumps(shortened)]:
    try:
        record_path.write_text(invalid_record)
        for cold in [False, True]:
            invalid = additive_plan("--add-toolchain", targets[0], cold=cold)
            assert invalid.returncode != 0 and "cannot add toolchains" in invalid.stderr, invalid.stderr
            assert "Install Plan" not in invalid.stderr
    finally:
        record_path.write_bytes(record_bytes)

active_sdk_link = fixture_elan / "toolchains" / targets[0].replace("/", "--").replace(":", "---")
sdk_source = active_sdk_link.readlink()
active_sdk_link.unlink()
try:
    missing = additive_plan("--add-toolchain", targets[1])
    assert missing.returncode != 0 and f"cannot keep active Lean target {targets[0]}" in missing.stderr, (
        missing.stderr
    )
    assert "Install Plan" not in missing.stderr, missing.stderr
finally:
    active_sdk_link.symlink_to(sdk_source, target_is_directory=True)

assert (install_root / "current").resolve() == generation
assert record_path.read_bytes() == record_bytes
print("additive preflight preserved the active generation and refused invalid or missing targets", flush=True)

# Both constructions above are cache-disabled. Later failure-fence and additive-update cases
# populate and share only this owned fixture cache, leaving the independent rebuild comparison and
# host SDK caches untouched.
fixture_cache = validation / "lake-cache"
fixture_cache.mkdir()
assert not list(fixture_cache.iterdir())
env["LAKE_CACHE_DIR"] = str(fixture_cache)

# An upgraded root may still hold an earlier construction cache; the installer neither reads,
# removes, nor extends it.
legacy = install_root / "state/install-bundles/linux-x86_64/legacy-entry"
legacy.mkdir(parents=True)
(legacy / "sentinel").write_text("earlier construction cache")
legacy_before = sorted(str(path.relative_to(install_root)) for path in (install_root / "state").rglob("*"))

missing_name = "construction-missing"
failed = install("reject missing later target (fixture cache)",
                 "--toolchain", targets[0], "--custom-toolchain", missing_name, ok=False)
assert failed.returncode != 0
assert f"Could not prepare Beam for '{missing_name}'." in failed.stderr, failed.stderr
assert f"at 'Build Beam for':\n  {targets[0]}\n" in failed.stderr, failed.stderr
assert (install_root / "current").resolve() == generation
assert record_path.read_bytes() == record_bytes
assert len(list((install_root / "versions").iterdir())) == 1
assert not list(install_root.glob(".staging-*")), "failed construction retained a publishable partial tree"
print("failed later-target construction preserved publication and removed owned staging", flush=True)


def qualification_failing_sdk(original, sdk):
    """Link a real SDK whose lean builds normally but refuses every plugin load."""
    sdk.mkdir()
    for entry in original.iterdir():
        if entry.name != "bin":
            (sdk / entry.name).symlink_to(entry, target_is_directory=entry.is_dir())
    (sdk / "bin").mkdir()
    for entry in (original / "bin").iterdir():
        if entry.name not in {"lean", "lake"}:
            (sdk / "bin" / entry.name).symlink_to(entry, target_is_directory=entry.is_dir())
    # Copy Lake so it resolves this SDK rather than its original executable directory.
    shutil.copy2(original / "bin/lake", sdk / "bin/lake")
    (sdk / "bin/lean").write_text(
        "#!/bin/sh\n"
        'for arg in "$@"; do case "$arg" in --plugin=*) '
        'echo "fixture SDK refuses plugin loads" >&2; exit 1 ;; esac; done\n'
        'case "${1-}" in\n'
        f"  --print-prefix) printf '%s\\n' {shlex.quote(str(sdk))} ;;\n"
        f"  --print-libdir) printf '%s\\n' {shlex.quote(str(sdk / 'lib/lean'))} ;;\n"
        f'  *) exec {shlex.quote(str(original / "bin/lean"))} "$@" ;;\n'
        "esac\n", encoding="utf-8")
    (sdk / "bin/lean").chmod(0o755)


# A later target that builds and stages but whose staged plugin fails qualification must not publish.
failing_name = "qualification-fails"
failing_sdk = validation / "qualification-fails-sdk"
rc_sdk = (host_elan / "toolchains" / targets[1].replace("/", "--").replace(":", "---")).resolve()
qualification_failing_sdk(rc_sdk, failing_sdk)
subprocess.run(["elan", "toolchain", "link", failing_name, failing_sdk], env=env, check=True,
               capture_output=True)
failed = install("reject later plugin qualification (fixture cache)",
                 "--toolchain", targets[0], "--custom-toolchain", failing_name, ok=False)
assert failed.returncode != 0, failed.stdout + failed.stderr
assert f"failed to qualify the Beam runtime for target {failing_name}" in failed.stderr, failed.stderr
assert "fixture SDK refuses plugin loads" in failed.stderr, failed.stderr
assert f"Could not prepare Beam for '{failing_name}'." in failed.stderr, failed.stderr
assert f"at 'Build Beam for':\n  {targets[0]}\n" in failed.stderr, failed.stderr
assert (install_root / "current").resolve() == generation
assert record_path.read_bytes() == record_bytes
assert len(list((install_root / "versions").iterdir())) == 1
assert not list(install_root.glob(".staging-*")), "failed qualification retained a staging tree"
print("staged-plugin qualification failure on a later target preserved publication", flush=True)

install("select a single toolchain for an additive update", "--toolchain", targets[0])
single = (install_root / "current").resolve()
single_record = (single / "manifest.json").read_bytes()
assert single != generation
install("add the pinned toolchain to the active toolchain set", "--add-toolchain", targets[1].split(":v", 1)[1])
assert (install_root / "current").resolve() == generation
assert record_path.read_bytes() == record_bytes
assert (single / "manifest.json").read_bytes() == single_record
assert any(path.is_file() for path in fixture_cache.rglob("*")), "fixture cache was not populated"
assert (legacy / "sentinel").read_text() == "earlier construction cache"
assert sorted(str(path.relative_to(install_root)) for path in (install_root / "state").rglob("*")) == legacy_before
print("adding the pinned toolchain reused the verified complete generation and left legacy state untouched", flush=True)

# Warm construction, failed qualification, and additive reuse must not mutate the immutable
# installed generation, including through cache-linked build outputs.
for artifact in record["artifacts"]:
    path = generation / artifact["destination"]
    assert not path.is_symlink() and path.stat().st_nlink == 1, path
    assert hashlib.sha256(path.read_bytes()).hexdigest() == artifact["hash"], path

# The relinked SDK reports the same compiler revision. The canonical command is still different.
custom = "construction-dev"
custom_link = fixture_elan / "toolchains" / custom
custom_link.symlink_to(rc_sdk, target_is_directory=True)
install("install a custom target to test additive retention", "--custom-toolchain", custom)
custom_generation = (install_root / "current").resolve()
custom_manifest = custom_generation / "manifest.json"
custom_record = custom_manifest.read_bytes()
custom_link.unlink()
custom_link.symlink_to(failing_sdk, target_is_directory=True)
failed = install("reject a relinked active custom target", "--add-toolchain", targets[0], ok=False)
assert failed.returncode != 0 and f"Active Lean target {custom} changed since installation" in failed.stderr, (
    failed.stderr
)
assert "rebuild explicitly with --toolchain or --custom-toolchain" in failed.stderr, failed.stderr
assert "building beam runtime for" not in failed.stderr, failed.stderr
assert (install_root / "current").resolve() == custom_generation
assert custom_manifest.read_bytes() == custom_record
assert not list(install_root.glob(".staging-*"))
print("additive construction refused a relinked custom target and preserved publication", flush=True)

for selector in targets:
    name = selector.replace("/", "--").replace(":", "---")
    (fixture_elan / "toolchains" / name).unlink()

# With no local official SDK, the frontend would need the missing addition. Intercept any attempt
# to download it while letting the real Elan handle installed-only fingerprints.
real_elan = shutil.which("elan", path=env["PATH"])
assert real_elan is not None
stub_bin = validation / "bootstrap-probe"
stub_bin.mkdir()
download_attempt = validation / "bootstrap-download-attempt"
stub = stub_bin / "elan"
stub.write_text(
    "#!/bin/sh\n"
    'if [ "${1-}" = run ] && [ "${2-}" = --install ]; then\n'
    f'  printf "%s\\n" "$3" > {shlex.quote(str(download_attempt))}\n'
    "  exit 97\n"
    "fi\n"
    f'exec {shlex.quote(real_elan)} "$@"\n',
    encoding="utf-8",
)
stub.chmod(0o755)
env["PATH"] = str(stub_bin) + os.pathsep + env["PATH"]
failed = install("reject a relinked target before a frontend SDK download", "--add-toolchain", targets[0], ok=False)
assert failed.returncode != 0 and f"Active Lean target {custom} changed since installation" in failed.stderr, (
    failed.stderr
)
assert not download_attempt.exists(), failed.stderr

custom_link.unlink()
custom_link.symlink_to(rc_sdk, target_is_directory=True)
blocked = install("allow frontend SDK download after verifying a healthy target", "--add-toolchain", targets[0], ok=False)
assert blocked.returncode == 97 and download_attempt.read_text().strip() == targets[0], blocked.stderr
assert (install_root / "current").resolve() == custom_generation
assert custom_manifest.read_bytes() == custom_record
assert not list(install_root.glob(".staging-*"))
print("frontend bootstrap downloads are gated by retained SDK identity", flush=True)

shutil.rmtree(validation)
