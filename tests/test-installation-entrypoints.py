#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Shipped entry points cannot select foreign components or attach across installations."""

import importlib.util
import json
import os
import shlex
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from installation_fixture import EXE, stage

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("installation_mcp_client", ROOT / "tests/test-mcp-stdio.py")
stdio = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stdio)


def run(command, *arguments, env, cwd, ok=True, input=None):
    result = subprocess.run([command, *arguments], env=env, cwd=cwd, input=input,
                            text=True, capture_output=True, timeout=30)
    if ok:
        assert result.returncode == 0, (arguments, result.stdout, result.stderr)
    else:
        assert result.returncode != 0, (arguments, result.stdout, result.stderr)
    return result


def check_skill(cli, mcp, cwd, env):
    workflow = ROOT / "docs/workflow"
    pages = {path.stem: path.read_text(encoding="utf-8") for path in workflow.glob("*.md")}

    def skill(*args, ok=True):
        return run(cli, "skill", *args, cwd=cwd, env=env, ok=ok).stdout

    assert skill() == pages["guide"]
    topics = skill("--list").splitlines()
    assert sorted(topics) == sorted(pages)
    index = json.loads(skill("--json"))
    assert index["identity"]["name"] == "lean-beam"
    assert index["default_topic"] == "guide" and index["topics"] == topics
    for topic, markdown in pages.items():
        assert skill(topic) == markdown, topic
    for args in [("../SKILL.md",), ("unknown",), ("guide", "profiling")]:
        assert not skill(*args, ok=False), args

    catalogs = {}
    for toolset in ["default", "core", "full"]:
        command = [mcp] if toolset == "default" else [mcp, "--toolset", toolset]
        client = stdio.McpClient(cwd, cwd, 30, label=f"skill-{toolset}",
                                 server_command=command, extra_env=env)
        try:
            client.initialize()
            tools = stdio.expect_result(client.request("tools/list"))["tools"]
            catalogs[toolset] = tools
            names = {tool["name"] for tool in tools}
            assert "beam_skill" in names and "lean_run_at" in names
            assert ("beam_stats" in names) == (toolset == "full")
            if toolset == "default":
                stdio.expect_error_message_contains(
                    client.request("tools/call", {"name": "beam_stats", "arguments": {}}),
                    -32602, "not enabled in the 'core' MCP toolset")
            assert client.call_tool("beam_skill", {})["markdown"] == pages["guide"]
            for topic, markdown in pages.items():
                result = client.call_tool("beam_skill", {"topic": topic})
                assert result == {"topic": topic, "topics": topics, "markdown": markdown}, topic
            for arguments in [{"topic": "../SKILL.md"}, {"topic": None}, {"workspace": {}}]:
                result = stdio.expect_result(client.request("tools/call", {
                    "name": "beam_skill", "arguments": arguments}))
                assert result["isError"] and result["structuredContent"]["code"] == "invalidInput", result
            assert client.call_tool("beam_version")["runtime_active"] is False
        finally:
            client.close()
    assert catalogs["default"] == catalogs["core"]


with tempfile.TemporaryDirectory(prefix="beam-entrypoints-") as temporary:
    directory = Path(temporary).resolve()
    g = directory / "G with spaces"
    h = directory / "H"
    marker = directory / "foreign-invocations"
    construction_shim = directory / "construction-shim"
    construction_shim.mkdir()
    fake_elan = construction_shim / "elan"
    fake_elan.write_text(f'#!/bin/sh\nprintf invoked >> "{marker}"\nexit 99\n')
    fake_elan.chmod(0o755)
    unrelated_sdk = directory / "unrelated-sdk"
    unrelated_lean = unrelated_sdk / "bin" / ("lean" + EXE)
    unrelated_lean.parent.mkdir(parents=True)
    unrelated_lean.write_bytes(fake_elan.read_bytes())
    unrelated_lean.chmod(0o755)
    # The fixture captures its compiler first; constructing with it must not reselect via elan.
    compiler = stage(g, extra_target=unrelated_lean, constructor_env=dict(os.environ,
        PATH=str(construction_shim) + os.pathsep + os.environ["PATH"]))
    assert not marker.exists(), "construction reselected the captured frontend SDK"
    shutil.copytree(g, h)
    record = json.loads((g / "manifest.json").read_text())
    assert json.loads((h / "manifest.json").read_text()) == record
    target, _ = record["components"]["targets"]
    project = directory / "project"
    project.mkdir()
    (project / "lean-toolchain").write_text(str(compiler) + "\n")
    (project / "lakefile.toml").write_text('name = "entrypoint_smoke"\n[[lean_lib]]\nname = "Smoke"\n')
    (project / "Smoke.lean").write_text("def smoke : Nat := 42\n")
    foreign = directory / "foreign"
    (foreign / "bin").mkdir(parents=True)
    for name in ["lean", "lake", "elan", "beam-cli", "beam-daemon", "lean-beam-mcp"]:
        path = foreign / "bin" / (name + EXE)
        path.write_text(f'#!/bin/sh\nprintf invoked >> "{marker}"\nexit 99\n')
        path.chmod(0o755)
    env = dict(os.environ, BEAM_HOME=str(foreign),
               BEAM_SESSION_ROOT=str(directory / "sessions"),
               PATH=str(foreign / "bin") + os.pathsep + os.environ["PATH"])
    cli_g = g / record["components"]["frontends"]["cli"]
    cli_h = h / record["components"]["frontends"]["cli"]
    mcp = g / record["components"]["frontends"]["mcp"]
    daemon = g / target["daemon"]
    unavailable_project = directory / "unavailable-project"
    unavailable_project.mkdir()
    (unavailable_project / "lean-toolchain").write_text(str(unrelated_sdk) + "\n")
    (unavailable_project / "lakefile.toml").write_text('name = "unavailable_target"\n')
    (unavailable_project / "Smoke.lean").write_text("def smoke : Nat := 42\n")
    manifest_bytes = (g / "manifest.json").read_bytes()
    parked_sdk = directory / "unrelated-sdk-parked"
    unrelated_bytes = unrelated_lean.read_bytes()
    for phase in ["missing", "dangling"]:
        if phase == "missing":
            unrelated_lean.unlink()
        else:
            unrelated_sdk.rename(parked_sdk)
            if os.name == "nt":
                subprocess.run(["cmd", "/d", "/c", "mklink", "/J", unrelated_sdk,
                                directory / "absent-sdk"], check=True, capture_output=True, timeout=15)
            else:
                unrelated_sdk.symlink_to(directory / "absent-sdk", target_is_directory=True)
        try:
            if phase == "missing":
                check_skill(g / "bin/lean-beam", g / "bin/lean-beam-mcp", unavailable_project, env)
            for executable in [cli_g, mcp, g / "bin/lean-beam", g / "bin/lean-beam-mcp"]:
                for cwd in [project, unavailable_project]:
                    version = run(executable, "--version", env=env, cwd=cwd)
                    assert str(g) in version.stdout, version.stdout
            healthy = run(cli_g, "doctor", "--json", env=env, cwd=project)
            assert "error" not in json.loads(healthy.stdout), healthy.stdout
            rejected_target = run(cli_g, "doctor", "--json", env=env,
                                  cwd=unavailable_project, ok=False)
            failure = json.loads(rejected_target.stdout)["error"]
            assert failure["code"] == "setupError", failure
            assert "unavailable locally" in failure["message"], failure
            assert "restore or link its exact Lean installation, then retry" in failure["message"], failure
            assert "reinstall" not in failure["message"], failure
            assert not rejected_target.stderr, rejected_target.stderr
            client = stdio.McpClient(directory, project, 30, label=f"external-{phase}",
                                     server_command=[mcp], extra_env=env)
            try:
                client.initialize()
                identity = client.call_tool("beam_version")
                assert identity["beam_home"] == str(g), identity
                assert identity["runtime_active"] is False, identity
                denied = stdio.expect_error_code(client.request("tools/call", {
                    "name": "lean_sync", "arguments": {
                        "workspace": {"root": str(unavailable_project)}, "path": "Smoke.lean"}}), -32600)
                assert "unavailable locally" in denied["message"], denied
                assert "restore or link its exact Lean installation, then retry" in denied["message"], denied
                assert "reinstall" not in denied["message"], denied
                synced = client.call_tool("lean_sync", {
                    "workspace": {"root": str(project)}, "path": "Smoke.lean"})
                assert "document_progress" in synced, synced
            finally:
                client.close()
            assert (g / "manifest.json").read_bytes() == manifest_bytes
            assert not (unavailable_project / ".beam").exists()
            assert not marker.exists(), "unavailable target caused a foreign compiler invocation"
            print(f"unrelated external SDK {phase}: CLI/MCP identity and surviving runtime passed", flush=True)
        finally:
            if phase == "missing":
                unrelated_lean.write_bytes(unrelated_bytes)
                unrelated_lean.chmod(0o755)
            else:
                if os.name == "nt":
                    unrelated_sdk.rmdir()
                else:
                    unrelated_sdk.unlink()
                parked_sdk.rename(unrelated_sdk)
    # Reject a target outside the installation before creating any session state. Existing
    # private state belongs to its owner and must remain untouched when admission fails.
    admission_env = dict(env, HOME=str(directory / "admission-home"),
                         ELAN_HOME=str(directory / "admission-elan"))
    admission_env.pop("BEAM_SESSION_ROOT", None)
    for explicit in [False, True]:
        for existing in [False, True]:
            rejected_project = directory / f"rejected-project-{explicit}-{existing}"
            rejected_project.mkdir()
            (rejected_project / "lean-toolchain").write_text(str(foreign) + "\n")
            (rejected_project / "lakefile.toml").write_text('name = "rejected_target"\n')
            control = (directory / f"rejected-session-{existing}" if explicit
                       else rejected_project / ".beam")
            if existing:
                control.mkdir(mode=0o700)
                (control / "retained-owner-state").write_bytes(b"must not change\n")
                control_mode = control.stat().st_mode
            arguments = ["--root", str(rejected_project)]
            if explicit:
                arguments += ["--session-dir", str(control)]
            refused = run(cli_g, *arguments, "serve", env=admission_env,
                          cwd=rejected_project, ok=False)
            assert "has no runtime for" in refused.stderr, refused.stderr
            error = json.loads(refused.stdout)["error"]
            assert error["code"] == "setupError", error
            assert error["data"]["selector_path"] == str(rejected_project / "lean-toolchain"), error
            assert error["data"]["selector_text"] == str(foreign), error
            assert "remedy_command" not in error["data"], error
            if existing:
                assert [path.name for path in control.iterdir()] == ["retained-owner-state"]
                assert (control / "retained-owner-state").read_bytes() == b"must not change\n"
                assert control.stat().st_mode == control_mode
            else:
                assert not control.exists(), f"rejected target created session state: {control}"
            if explicit:
                assert not (rejected_project / ".beam").exists()
    # A Lean source checkout can select its stage1 SDK directly, without a lakefile.
    # Distinguish an existing compiler without a Beam runtime from a missing compiler.
    source_root = directory / "lean4 source"
    source_compiler = source_root / "build/release/stage1/bin" / ("lean" + EXE)
    source_compiler.parent.mkdir(parents=True)
    source_compiler.write_bytes((foreign / "bin" / ("lean" + EXE)).read_bytes())
    source_compiler.chmod(0o755)
    selector = source_root / "lean-toolchain"
    selector.write_text("build/release/stage1\n")
    selector_bytes = selector.read_bytes()
    for arguments, cwd in [((), source_root), (("--root", str(source_root)), directory)]:
        diagnosis = run(cli_g, *arguments, "doctor", "--json", env=admission_env, cwd=cwd, ok=False)
        assert diagnosis.returncode == 1
        error = json.loads(diagnosis.stdout)["error"]
        assert error["code"] == "setupError", error
        assert str(source_compiler.resolve()) in error["message"], error
        assert "has no runtime for" in error["message"], error
        assert "compiler was found" in error["message"], error
        assert "docs/CUSTOM_TOOLCHAINS.md" in error["message"], error
        assert f"project root: {source_root}" in error["data"]["diagnostics"], error
        assert "daemon status: absent" in error["data"]["diagnostics"], error
        assert not diagnosis.stderr, diagnosis.stderr
        assert not (source_root / ".beam").exists(), "doctor created session state"
        assert selector.read_bytes() == selector_bytes, "doctor changed project selection"
    source_compiler.unlink()
    diagnosis = run(cli_g, "doctor", env=admission_env, cwd=source_root, ok=False)
    assert "unavailable locally" in diagnosis.stderr, diagnosis.stderr
    assert "has no runtime for" not in diagnosis.stderr, diagnosis.stderr
    assert not (source_root / ".beam").exists()
    assert not marker.exists(), "doctor invoked a compiler or provider while inspecting the target"
    assert not Path(admission_env["HOME"]).exists()
    assert not Path(admission_env["ELAN_HOME"]).exists()
    # Frontends and each separately compiled target carry independent shared-library closure.
    # Removing the selected core must fail even while the original SDK remains available.
    core = "libleanshared" + (".dll" if os.name == "nt" else ".dylib" if sys.platform == "darwin" else ".so")
    for executable, arguments, library in [
        (cli_g, ["--version"], g / ("libexec" if os.name == "nt" else "lib/lean") / core),
        (mcp, ["--version"], g / ("libexec" if os.name == "nt" else "lib/lean") / core),
        (daemon, ["build-info"], daemon.parent / core if os.name == "nt" else daemon.parent.parent / "lib/lean" / core),
    ]:
        assert library.is_file(), f"missing constructed runtime library: {library}"
        run(executable, *arguments, env=env, cwd=project)
        parked = library.with_name(library.name + ".parked")
        library.rename(parked)
        try:
            run(executable, *arguments, env=env, cwd=project, ok=False)
        finally:
            parked.rename(library)
    doctor = run(cli_g, "--root", str(project), "doctor", env=env, cwd=project)
    assert target["lean"] in doctor.stdout and str(g / target["plugin"]) in doctor.stdout
    for flag in ["--beam-cli", "--lean-cmd", "--lean-plugin"]:
        run(mcp, flag, str(cli_h), env=env, cwd=project, ok=False)
    run(daemon, "--root", str(project), "--workspace-id", "fixture", "--lean-cmd",
        str(foreign / "bin/lean"), env=env, cwd=project, ok=False)
    forged = run(daemon, "--root", str(project), "--workspace-id", "fixture", "--daemon-id",
                 "forged", "--config-hash", "foreign", env=env, cwd=project, ok=False)
    assert "does not belong" in forged.stderr
    helper_client = Path(__file__).resolve().parent.parent / ".lake/build/bin" / ("beam-lake-helper-client-fixture" + EXE)
    helper = run(helper_client, str(daemon), "server-env", env=env, cwd=project,
                 input=json.dumps({"root": str(project), "leanCmd": str(foreign / "bin/lean")}))
    assert "error" in json.loads(helper.stdout), helper.stdout

    # An independent installation remains foreign when relocated beneath G's root.
    nested_h = g / "independent-H"
    h.rename(nested_h)
    h = nested_h
    cli_h = h / record["components"]["frontends"]["cli"]

    original_components = [(root / relative, (root / relative).read_bytes())
                           for root in [g, h] for relative in [target["plugin"], "manifest.json"]]
    for missing_record in [False, True]:
        for path, contents in original_components:
            path.write_bytes(contents)
        (project / "lean-toolchain").write_text(str(compiler) + "\n")
        owner_log = directory / f"owner-missing-record-{missing_record}.log"
        with owner_log.open("w") as log:
            owner = subprocess.Popen([cli_h, "--root", project, "serve"], cwd=project, env=env,
                                     stdout=subprocess.DEVNULL, stderr=log, start_new_session=True)
            try:
                deadline = time.monotonic() + 30
                while "serving Beam session" not in owner_log.read_text():
                    assert owner.poll() is None, owner_log.read_text()
                    assert time.monotonic() < deadline, owner_log.read_text()
                    time.sleep(0.05)
                update = run(cli_h, "--root", str(project), "update", "Smoke.lean", env=env, cwd=project)
                assert "version" in update.stdout
                denied = run(cli_g, "--root", str(project), "update", "Smoke.lean", env=env,
                             cwd=project, ok=False)
                assert "config" in denied.stderr.lower(), denied.stderr
                (project / "lean-toolchain").write_text(str(foreign) + "\n")
                run(cli_g, "--root", str(project), "doctor", env=env, cwd=project, ok=False)
                (g / target["plugin"]).unlink()
                (g / "manifest.json").write_text("broken foreign provenance\n", encoding="utf-8")
                run(cli_g, "--root", str(project), "doctor", env=env, cwd=project, ok=False)
                # Control is installation-owned too, even when the independent copy has identical bytes.
                registries = list(directory.rglob("beam-daemon.json"))
                assert len(registries) == 1, registries
                registry = registries[0]
                descriptor_bytes = registry.read_bytes()
                descriptor = json.loads(descriptor_bytes)
                for arguments in [("stop",), ("recover", "--generation", descriptor["daemonId"])]:
                    foreign_control = run(cli_g, "--root", str(project), *arguments,
                                          env=env, cwd=project, ok=False)
                    error = json.loads(foreign_control.stdout)["error"]
                    assert error["code"] == "sessionInstallationMismatch", error
                    assert error["data"]["installation_root"] == str(h.resolve()), error
                    assert error["data"]["current_installation_root"] == str(g.resolve()), error
                    assert error["data"]["generation"] == descriptor["daemonId"], error
                    assert shlex.split(foreign_control.stderr.splitlines()[-1]) == [
                        error["data"]["remedy_command"]["executable"],
                        *error["data"]["remedy_command"]["arguments"]]
                    assert owner.poll() is None, owner_log.read_text()
                    assert registry.read_bytes() == descriptor_bytes
                run(cli_h, "--root", str(project), "recover", "--force", env=env, cwd=project, ok=False)
                # The owning installation can clean up without its plugin, selector, or manifest.
                (h / target["plugin"]).unlink()
                if missing_record:
                    (h / "manifest.json").unlink()
                else:
                    (h / "manifest.json").write_text("broken provenance\n", encoding="utf-8")
                run(cli_h, "--root", str(project), "stop", env=env, cwd=project)
                assert owner.wait(timeout=30) == 0, owner_log.read_text()
            finally:
                if owner.poll() is None:
                    run(cli_h, "--root", str(project), "stop", env=env, cwd=project)
                    owner.wait(timeout=30)
    assert not marker.exists(), "a foreign component was invoked before rejection"
    print("shipped component restrictions, independently validated daemon identity, cross-installation rejection, and recovery passed")
