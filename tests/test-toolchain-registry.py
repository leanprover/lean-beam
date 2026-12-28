#!/usr/bin/env python3

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
# Author: Emilio J. Gallego Arias

"""Check toolchain registry handling and installer policy without building Lean."""

from pathlib import Path
import os
import pty
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
PINNED = "leanprover/lean4:v99.2.0-rc1"
STABLE = "leanprover/lean4:v99.1.2"
PINNED_LINE = "leanprover/lean4:v99.2"
STABLE_LINE = "leanprover/lean4:v99.1"


class ToolchainRegistryTests(unittest.TestCase):
    def read_registry(self, contents):
        with tempfile.TemporaryDirectory(prefix="beam-toolchain-registry-") as tmp:
            registry = Path(tmp) / "supported toolchains"
            if contents is not None:
                registry.write_bytes(contents.encode("utf-8"))
            return subprocess.run(
                ["bash", "-c", 'set -euo pipefail; . "$1"; beam_test_read_registry_entries "$2"',
                 "registry-test", str(ROOT / "tests/lib/toolchain-registry.sh"), str(registry)],
                cwd=tmp, capture_output=True, check=False,
            )

    def run_consumer(self, script, contents=None, partial_read_failure=False):
        with tempfile.TemporaryDirectory(prefix="beam-toolchain-consumer-") as tmp:
            root = Path(tmp)
            shutil.copytree(ROOT / "tests/lib", root / "tests/lib")
            shutil.copyfile(ROOT / "tests" / script, root / "tests" / script)
            (root / "scripts").mkdir()
            shutil.copyfile(ROOT / "scripts/shared-lib.sh", root / "scripts/shared-lib.sh")
            if contents is not None:
                (root / "validated-lean-toolchains").write_bytes(contents.encode("utf-8"))
            stub_bin = root / "bin"
            stub_bin.mkdir()
            setup_marker = root / "setup-called"
            # Stop at setup even for valid inputs; these tests must never build Lean or install Beam.
            for command in ["mktemp", "lake"]:
                stub = stub_bin / command
                stub.write_text(
                    '#!/usr/bin/env bash\n'
                    'printf "%s\\n" "$0" >> "$BEAM_REGISTRY_SETUP_MARKER"\nexit 77\n'
                )
                stub.chmod(0o755)
            if partial_read_failure:
                stub = stub_bin / "awk"
                stub.write_text(
                    '#!/usr/bin/env bash\n'
                    f'printf "%s\\n" "{PINNED}"\n'
                    'echo "injected registry read failure" >&2\nexit 23\n'
                )
                stub.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(stub_bin) + os.pathsep + env["PATH"]
            env["BEAM_REGISTRY_SETUP_MARKER"] = str(setup_marker)
            result = subprocess.run(
                ["bash", str(root / "tests" / script), STABLE], cwd=root, env=env,
                capture_output=True, timeout=10, check=False,
            )
            return result, setup_marker.exists()

    def assert_entries(self, contents, expected):
        result = self.read_registry(contents)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        self.assertEqual(result.stdout, "".join(entry + "\n" for entry in expected).encode("utf-8"))

    def test_padded_entries_remain_exact_toolchain_names(self):
        for newline in ["\n", "\r\n"]:
            with self.subTest(newline=repr(newline)):
                self.assert_entries(
                    newline.join(["  # selected releases", "", f" \t{PINNED} \t",
                                  "\t# stable line", f"  {STABLE}  ", " \t", ""]),
                    [PINNED, STABLE],
                )

    def test_last_entry_does_not_need_a_newline(self):
        self.assert_entries(f"{PINNED}\n  {STABLE}  ", [PINNED, STABLE])

    def test_crlf_entries_do_not_keep_carriage_returns(self):
        self.assert_entries(f"{PINNED}\r\n{STABLE}\r\n", [PINNED, STABLE])

    def test_empty_or_comment_only_registry_has_no_entries(self):
        for contents in ["", " \t\r\n\t# no releases\r\n"]:
            with self.subTest(contents=contents):
                self.assert_entries(contents, [])

    def test_order_duplicates_and_invalid_entries_reach_policy_validation(self):
        entries = [STABLE, PINNED, STABLE, "invalid toolchain", PINNED + " # inline comment"]
        self.assert_entries("\n".join(entries) + "\n", entries)

    def test_missing_registry_fails_without_entries(self):
        result = self.read_registry(None)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"supported toolchains", result.stderr)

    def test_missing_registry_stops_consumers_before_setup(self):
        for script in ["test-beam-install.sh", "test-beam-toolchain-compat.sh"]:
            with self.subTest(script=script):
                result, setup_called = self.run_consumer(script)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"failed to read validated Lean toolchain registry", result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertFalse(setup_called)

    def test_partial_reader_failure_stops_consumers_before_setup(self):
        for script in ["test-beam-install.sh", "test-beam-toolchain-compat.sh"]:
            with self.subTest(script=script):
                result, setup_called = self.run_consumer(
                    script, PINNED + "\n", partial_read_failure=True,
                )
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"injected registry read failure", result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertFalse(setup_called)

    def test_unlisted_toolchain_does_not_count_as_a_read_failure(self):
        for script in ["test-beam-install.sh", "test-beam-toolchain-compat.sh"]:
            with self.subTest(script=script):
                result, setup_called = self.run_consumer(script, PINNED + "\n")
                self.assertEqual(result.returncode, 77, result.stderr)
                self.assertEqual(result.stderr, b"")
                self.assertTrue(setup_called)


class InstallerRegistryTests(unittest.TestCase):
    def run_installer(self, *, registries=None, missing=None, partial_failure=None,
                      args=("--all-validated",), pinned=PINNED, selection=None, installed=(),
                      active=None, aliases=None, plan_only=False, interactive=None):
        with tempfile.TemporaryDirectory(prefix="beam-installer-registry-") as tmp:
            root = Path(tmp)
            (root / "scripts").mkdir()
            for name in ["install-beam.sh", "install-lib.sh", "install-locations.sh",
                         "install-mcp.sh", "shared-lib.sh"]:
                shutil.copyfile(ROOT / "scripts" / name, root / "scripts" / name)
            (root / "lean-toolchain").write_text(pinned + "\n")
            entries = {
                "validated-lean-toolchains": PINNED + "\n" + STABLE + "\n",
                "compatible-lean-release-lines": PINNED_LINE + "\n" + STABLE_LINE + "\n",
            }
            entries.update(registries or {})
            for name, contents in entries.items():
                if name != missing:
                    (root / name).write_bytes(contents.encode("utf-8"))

            stub_bin = root / "bin"
            stub_bin.mkdir()
            elan_dir = root / "elan home"
            for toolchain in installed:
                bin_dir = elan_dir / "toolchains" / toolchain.replace("/", "--").replace(":", "---") / "bin"
                bin_dir.mkdir(parents=True)
                for exe in ["lean", "lake"]:
                    path = bin_dir / exe
                    path.write_text("#!/bin/sh\nexit 77\n")
                    path.chmod(0o755)
            for alias, toolchain in (aliases or {}).items():
                sdk = elan_dir / "toolchains" / toolchain.replace("/", "--").replace(":", "---")
                (elan_dir / "toolchains" / alias).symlink_to(sdk, target_is_directory=True)
            marker = root / "setup-called"
            if active is not None:
                payload = "a" * 64
                install = root / "install"
                current = install / "versions" / payload
                current.mkdir(parents=True)
                (install / "current").symlink_to(current, target_is_directory=True)
                (install / ".lean-beam-install-root").write_text(f"schema=1\nowner=lean-beam\nroot={install}\n")
                for artifact in ["LICENSE", "bin/lean-beam", "bin/lean-beam-search", "bin/lean-beam-mcp",
                                 "libexec/beam-cli", "libexec/lean-beam-mcp"]:
                    path = current / artifact
                    path.parent.mkdir(exist_ok=True)
                    path.touch()
                    path.chmod(0o755)
                (current / "manifest.json").write_text("\n".join(active) + "\n")
                helper = root / ".lake/build/bin/beam-install-runtime"
                helper.parent.mkdir(parents=True)
                helper.write_text('#!/bin/sh\n[ "$1" = generation-targets ] || exit 77\ncat "$2"\n')
                helper.chmod(0o755)
            # No write approval is given. Guard setup/build commands against accidental execution.
            for command in ["elan", "lake", "mkdir", "mktemp"]:
                stub = stub_bin / command
                stub.write_text(
                    '#!/usr/bin/env bash\n'
                    'printf "%s\\n" "$0" >> "$BEAM_REGISTRY_SETUP_MARKER"\nexit 77\n'
                )
                stub.chmod(0o755)
            env = os.environ.copy()
            env.update({
                "PATH": str(stub_bin) + os.pathsep + env["PATH"],
                "HOME": str(root / "home"),
                "ELAN_HOME": str(elan_dir),
                "BEAM_BIN_HOME": str(root / "commands"),
                "BEAM_INSTALL_ROOT": str(root / "install"),
                "BEAM_REGISTRY_SETUP_MARKER": str(marker),
            })
            if interactive is not None:
                # Exercise both detection signals. Running an agent during planning
                # would hit the same write sentinel as the build and setup commands.
                (stub_bin / "codex").symlink_to(stub_bin / "elan")
                pi_home = root / "pi home"
                pi_home.mkdir()
                env.pop("CLAUDE_CONFIG_DIR", None)
                env.update({
                    "CODEX_HOME": str(root / "codex home"),
                    "CLAUDE_HOME": str(root / "home/.claude"),
                    "BEAM_CLAUDE_MCP_CONFIG": str(root / "home/.claude.json"),
                    "PI_CODING_AGENT_DIR": str(pi_home),
                    "OPENCODE_CONFIG_DIR": str(root / "home/.config/opencode"),
                    "VIBE_HOME": str(root / "home/.vibe"),
                    "BEAM_AGY_HOME": str(root / "home"),
                })
            if partial_failure:
                env["BEAM_REGISTRY_FAIL_PATH"] = str(root / partial_failure)
                env["BEAM_REGISTRY_REAL_AWK"] = shutil.which("awk")
                env["BEAM_REGISTRY_PARTIAL_ENTRY"] = (
                    PINNED if partial_failure == "validated-lean-toolchains" else PINNED_LINE
                )
                stub = stub_bin / "awk"
                stub.write_text(
                    '#!/usr/bin/env bash\n'
                    'if [ "${!#}" = "$BEAM_REGISTRY_FAIL_PATH" ]; then\n'
                    '  printf "%s\\n" "$BEAM_REGISTRY_PARTIAL_ENTRY"\n'
                    '  echo "injected registry read failure" >&2\n  exit 23\nfi\n'
                    'exec "$BEAM_REGISTRY_REAL_AWK" "$@"\n'
                )
                stub.chmod(0o755)
            installer = str(root / "scripts/install-beam.sh")
            command = ["bash", installer, *args]
            input_text = b""
            if selection is not None or plan_only:
                # Exercise the real menu and plan without a terminal or permission to install.
                command = ["bash", "-eu", "-c",
                           '. "$1"; prepared_repo_toolchain="$2"; prepare_local_toolchains; '
                           'prepare_active_installation; '
                           'if [ "$3" = menu ]; then prompt_toolchain_selection; '
                           'else ensure_install_root_ready() { exit 78; }; fi; shift 3; main "$@"',
                           "installer-menu", installer, pinned, "menu" if not plan_only else "plan", *args]
                input_text = ((selection or "") + "\n").encode()
            if interactive is None:
                result = subprocess.run(command, cwd=root, env=env, input=input_text,
                                        capture_output=True, timeout=10, check=False)
            else:
                master, slave = pty.openpty()
                try:
                    os.write(master, interactive.encode())
                    result = subprocess.run(command, cwd=root, env=env, stdin=slave,
                                            capture_output=True, timeout=10, check=False)
                finally:
                    os.close(slave)
                    os.close(master)
                self.assertFalse((root / "codex home").exists(), result.stderr)
                self.assertEqual(list(pi_home.iterdir()), [], result.stderr)
            self.assertEqual(result.stdout, b"")
            self.assertFalse(marker.exists(), result.stderr)
            for name in ["home", "commands", "install", ".lake"]:
                if active is not None and name in {"install", ".lake"}:
                    continue
                self.assertFalse((root / name).exists(), result.stderr)
            return result

    def test_missing_registries_stop_install_planning(self):
        for name, label in [("validated-lean-toolchains", "validated Lean toolchain"),
                            ("compatible-lean-release-lines", "compatible Lean release-line")]:
            with self.subTest(registry=name):
                result = self.run_installer(missing=name)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(f"failed to read {label} registry".encode(), result.stderr)
                self.assertIn(
                    f"restore {name} from the same Beam revision or fix its read permissions".encode(),
                    result.stderr,
                )
                self.assertNotIn(b"Install Plan", result.stderr)

    def test_partial_reads_stop_install_planning(self):
        for name, label in [("validated-lean-toolchains", "validated Lean toolchain"),
                            ("compatible-lean-release-lines", "compatible Lean release-line")]:
            with self.subTest(registry=name):
                result = self.run_installer(partial_failure=name)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"injected registry read failure", result.stderr)
                self.assertIn(f"failed to read {label} registry".encode(), result.stderr)
                self.assertIn(
                    f"restore {name} from the same Beam revision or fix its read permissions".encode(),
                    result.stderr,
                )
                self.assertNotIn(b"Install Plan", result.stderr)

    def test_formatted_registries_reach_confirmation_without_writing(self):
        for newline in ["\n", "\r\n"]:
            with self.subTest(newline=repr(newline)):
                result = self.run_installer(registries={
                    "validated-lean-toolchains": newline.join(
                        ["  # exact releases", "", f" \t{PINNED}\t ", f"  {STABLE}  "]),
                    "compatible-lean-release-lines": newline.join(
                        ["\t# release lines", f"  {PINNED_LINE}  ", f" \t{STABLE_LINE}\t "]),
                })
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"Install Plan", result.stderr)
                self.assertLess(result.stderr.index(PINNED.encode()), result.stderr.index(STABLE.encode()))
                self.assertIn(b"refusing to install without confirmation", result.stderr)
                self.assertNotIn(b"failed to read", result.stderr)

    def test_invalid_and_duplicate_entries_still_fail_policy_checks(self):
        for name, contents, expected in [
            ("validated-lean-toolchains", "invalid toolchain\n", "invalid validated Lean toolchain"),
            ("validated-lean-toolchains", "leanprover/lean4:v4.34.0-rc01\n",
             "invalid validated Lean toolchain: leanprover/lean4:v4.34.0-rc01"),
            ("validated-lean-toolchains", f"{PINNED}\n{PINNED}\n", "duplicate validated Lean toolchain"),
            ("compatible-lean-release-lines", "invalid line\n", "invalid compatible Lean release line"),
            ("compatible-lean-release-lines", f"{PINNED_LINE}\n{PINNED_LINE}\n",
             "duplicate compatible Lean release line"),
        ]:
            with self.subTest(registry=name, expected=expected):
                result = self.run_installer(registries={name: contents})
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(expected.encode(), result.stderr)
                self.assertNotIn(b"failed to read", result.stderr)
                self.assertNotIn(b"Install Plan", result.stderr)

    def test_retired_toolchains_are_rejected_by_checked_in_policy(self):
        registries = {
            name: (ROOT / name).read_text()
            for name in ["validated-lean-toolchains", "compatible-lean-release-lines"]
        }
        pinned = (ROOT / "lean-toolchain").read_text().strip()
        retired_toolchains = [
            "leanprover/lean4:v4.26.0",
            "leanprover/lean4:v4.28.0", "leanprover/lean4:v4.28.1", "leanprover/lean4:v4.28.0-rc1",
            "leanprover/lean4:v4.29.0", "leanprover/lean4:v4.29.1", "leanprover/lean4:v4.29.0-rc1",
            "leanprover/lean4:v4.30.0", "leanprover/lean4:v4.30.1", "leanprover/lean4:v4.30.0-rc2",
            "leanprover/lean4:v4.31.0", "leanprover/lean4:v4.31.1", "leanprover/lean4:v4.31.0-rc1",
            "leanprover/lean4:v4.32.0", "leanprover/lean4:v4.32.1", "leanprover/lean4:v4.32.2",
            "leanprover/lean4:v4.32.0-rc1",
            "leanprover/lean4:v4.33.0", "leanprover/lean4:v4.33.1", "leanprover/lean4:v4.33.2",
            "leanprover/lean4:v4.33.0-rc1",
            "leanprover/lean4:v4.34.0-rc1", "leanprover/lean4:v4.34.1",
            "leanprover/lean4:v4.35.0-rc1", "leanprover/lean4:v4.35.0",
        ]
        for toolchain in retired_toolchains:
            with self.subTest(toolchain=toolchain):
                result = self.run_installer(
                    registries=registries, pinned=pinned, args=("--toolchain", toolchain),
                )
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(
                    f"unsupported Lean toolchain requested for install: {toolchain}".encode(),
                    result.stderr,
                )
                self.assertNotIn(b"Install Plan", result.stderr)

    def test_release_line_variant_reaches_confirmation_without_writing(self):
        toolchain = STABLE_LINE + ".0-rc1"
        result = self.run_installer(args=("--toolchain", toolchain))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(b"Install Plan", result.stderr)
        self.assertIn(toolchain.encode(), result.stderr)
        self.assertIn(b"refusing to install without confirmation", result.stderr)
        self.assertNotIn(b"unsupported Lean toolchain", result.stderr)

    def test_interactive_agent_choices_retry_and_share_one_plan(self):
        result = self.run_installer(interactive="claude, typo\nnone, codex\n2, pi, open-code, vibe\nN\n")
        output = result.stderr.decode()
        self.assertEqual(result.returncode, 1, output)
        menu, plan = output.split("Install Plan")
        self.assertEqual(menu.count("Configure coding agents"), 1)
        self.assertIn("Codex (detected)", menu)
        self.assertIn("Pi Agent (detected) (skill only)", menu)
        self.assertIn("unknown agent selection: typo", menu)
        self.assertIn("cannot combine none with other agent selections", menu)
        self.assertEqual(menu.count("Select agents [Enter: none"), 3)
        self.assertIn("Codex skills", plan)
        self.assertIn("codex home/skills/lean-beam", plan)
        self.assertIn("Codex MCP", plan)
        self.assertIn("codex home/config.toml", plan)
        self.assertNotIn("Claude Code", plan)
        self.assertIn("Pi Agent skills", plan)
        self.assertNotIn("Pi Agent MCP", plan)
        self.assertRegex(plan, r"OpenCode MCP +manual setup after install")
        self.assertRegex(plan, r"Mistral Vibe MCP +manual setup after install")
        self.assertIn("OpenCode skills", plan)
        self.assertIn("Mistral Vibe skills", plan)
        self.assertEqual(plan.count("[y/N]"), 1)
        self.assertIn("creates missing parent directories and temporary staging or backup entries beside the listed targets", plan)
        for path in ("install", "commands/{lean-beam,lean-beam-search,lean-beam-mcp}",
                     ".lake", "codex home/skills/lean-beam", "codex home/config.toml"):
            self.assertEqual(len(re.findall(rf"/{re.escape(path)}$", plan, re.MULTILINE)), 1, output)
        self.assertNotIn("Write Locations", plan)
        self.assertIn("cancelled before installation", plan)

    def test_detected_claude_home_without_cli_labels_dependency_and_suggests_skill_only(self):
        with tempfile.TemporaryDirectory(prefix="beam-installer-missing-cli-") as tmp:
            root = Path(tmp)
            (root / "scripts").mkdir()
            for name in ["install-beam.sh", "install-lib.sh", "install-locations.sh",
                         "install-mcp.sh", "shared-lib.sh"]:
                shutil.copyfile(ROOT / "scripts" / name, root / "scripts" / name)
            (root / "lean-toolchain").write_text(PINNED + "\n")
            (root / "validated-lean-toolchains").write_text(PINNED + "\n" + STABLE + "\n")
            (root / "compatible-lean-release-lines").write_text(PINNED_LINE + "\n" + STABLE_LINE + "\n")
            claude_home = root / "claude home"
            claude_home.mkdir()
            codex_home = root / "codex home"
            codex_home.mkdir()
            stub_bin = root / "bin"
            stub_bin.mkdir()
            for tool in ["awk", "basename", "bash", "dirname", "env", "find", "grep", "mktemp", "sed", "sort", "tr", "uname"]:
                found = shutil.which(tool)
                if found:
                    (stub_bin / tool).symlink_to(found)
            elan_stub = stub_bin / "elan"
            elan_stub.write_text("#!/bin/sh\nexit 77\n")
            elan_stub.chmod(0o755)
            env = {
                "PATH": str(stub_bin),
                "HOME": str(root / "home"),
                "ELAN_HOME": str(root / "elan home"),
                "CODEX_HOME": str(codex_home),
                "CLAUDE_HOME": str(claude_home),
                "BEAM_CLAUDE_MCP_CONFIG": str(root / "home/.claude.json"),
                "BEAM_BIN_HOME": str(root / "commands"),
                "BEAM_INSTALL_ROOT": str(root / "install"),
            }
            bash_path = shutil.which("bash")
            for choice, expected_label, expected_err in [
                ("claude", "Claude Code (detected) (claude CLI not on PATH)",
                 "cannot register Claude Code MCP server because claude is not on PATH; "
                 "rerun with --claude to install only the skill"),
                ("codex", "Codex (detected) (codex CLI not on PATH)",
                 "cannot register Codex MCP server because codex is not on PATH; "
                 "rerun with --codex to install only the skill"),
            ]:
                with self.subTest(choice=choice):
                    master, slave = pty.openpty()
                    try:
                        proc = subprocess.Popen(
                            [bash_path, str(root / "scripts/install-beam.sh"), "--all-validated"],
                            cwd=root, env=env, stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                        )
                    finally:
                        os.close(slave)
                    try:
                        os.write(master, f"{choice}\ny\n".encode())
                        stdout, stderr = proc.communicate(timeout=10)
                    finally:
                        os.close(master)
                    output = stderr.decode()
                    self.assertEqual(proc.returncode, 1, output)
                    self.assertEqual(stdout, b"")
                    self.assertIn(expected_label, output)
                    self.assertIn(expected_err, output)
                    self.assertFalse((root / "install").exists())

    def test_interactive_enter_skips_agents_and_one_yes_approves_plan(self):
        result = self.run_installer(interactive="\nY\n", plan_only=True)
        output = result.stderr.decode()
        self.assertEqual(result.returncode, 78, output)
        self.assertIn("Configure coding agents", output)
        _, plan = output.split("Install Plan")
        self.assertNotIn("skills", plan)
        self.assertNotIn("MCP", plan)
        self.assertEqual(plan.count("[y/N]"), 1)

    def test_dont_ask_shows_plan_without_prompting_even_on_a_terminal(self):
        result = self.run_installer(args=("--dont-ask", "--codex"), interactive="", plan_only=True)
        output = result.stderr.decode()
        self.assertEqual(result.returncode, 78, output)
        _, plan = output.split("Install Plan")
        self.assertIn("Codex skills", plan)
        self.assertNotIn("Configure coding agents", output)
        self.assertNotIn("[y/N]", output)

    def test_explicit_agent_flags_skip_agent_prompt(self):
        for flags, expected, omitted in [
            (("--codex",), "Codex skills", "Codex MCP"),
            (("--claude-mcp",), "Claude Code MCP", "Claude Code skills"),
            (("--all-skills",), "Antigravity skills", "Antigravity MCP"),
            (("--all-mcp",), "Antigravity MCP", "Antigravity skills"),
        ]:
            with self.subTest(flags=flags):
                result = self.run_installer(args=("--all-validated", *flags), interactive="N\n")
                output = result.stderr.decode()
                self.assertEqual(result.returncode, 1, output)
                self.assertNotIn("Configure coding agents", output)
                self.assertIn(expected, output)
                self.assertNotIn(omitted, output)
                self.assertEqual(output.count("[y/N]"), 1)
                self.assertIn("cancelled before installation", output)

    def test_interactive_all_keeps_an_explicit_rc(self):
        rc = STABLE_LINE + ".0-rc2"
        local_patch = STABLE_LINE + ".0"
        result = self.run_installer(args=(), selection="all,99.1.0-rc2 2",
                                    installed=[local_patch])
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assert_plan_targets(result, [local_patch, rc, STABLE])

    def assert_plan_targets(self, result, expected):
        _, plan = result.stderr.decode().split("Install Plan", 1)
        target_list = plan.split("build Beam for", 1)[1].split("target set", 1)[0]
        self.assertEqual(target_list.split(), expected)
        self.assertIn("refusing to install without confirmation", plan)

    def test_interactive_menu_lists_and_selects_locally_installed_versions(self):
        local_patch = STABLE_LINE + ".0"
        retired = "leanprover/lean4:v99.0.9"
        result = self.run_installer(args=(), selection="999\n3",
                                    installed=[STABLE, local_patch, retired])
        self.assertEqual(result.returncode, 1, result.stderr)
        menu = result.stderr.decode().split("Install Plan", 1)[0]
        self.assertIn("1  99.2.0-rc1 (not installed - Elan will download)", menu)
        self.assertIn("2  99.1.2 (installed)", menu)
        self.assertIn("3  99.1.0 (installed)", menu)
        self.assertIn("No Lean version numbered 999.", menu)
        self.assertEqual(menu.count("Build Beam for [Enter: installed versions]"), 2)
        self.assertNotIn("99.0.9", menu)
        self.assert_plan_targets(result, [local_patch])

    def test_minimum_release_variants_reach_confirmation_without_writing(self):
        registries = {
            name: (ROOT / name).read_text()
            for name in ["validated-lean-toolchains", "compatible-lean-release-lines"]
        }
        pinned = (ROOT / "lean-toolchain").read_text().strip()
        for toolchain in ["leanprover/lean4:v4.36.0", "leanprover/lean4:v4.36.1",
                          "leanprover/lean4:v4.36.2", "leanprover/lean4:v4.36.0-rc1"]:
            with self.subTest(toolchain=toolchain):
                result = self.run_installer(
                    registries=registries, pinned=pinned, args=("--toolchain", toolchain),
                )
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"Install Plan", result.stderr)
                self.assertIn(toolchain.encode(), result.stderr)
                self.assertIn(b"refusing to install without confirmation", result.stderr)
                self.assertNotIn(b"unsupported Lean toolchain", result.stderr)

    def test_invalid_interactive_custom_name_reprompts(self):
        result = self.run_installer(args=(), selection="custom:..\ncustom:\ncustom:dev", installed=[PINNED])
        menu = result.stderr.decode().split("Install Plan", 1)[0]
        self.assertIn("Invalid custom Lean toolchain: custom:..", menu)
        self.assertEqual(menu.count("Build Beam for [Enter: installed versions]"), 3)
        self.assert_plan_targets(result, ["dev", "(custom)"])

        result = self.run_installer(args=("--custom-toolchain", ".."))
        self.assertIn(b"invalid custom Lean toolchain name: ..", result.stderr)
        self.assertNotIn(b"Install Plan", result.stderr)

    def test_default_install_requires_confirmation_without_writing(self):
        local_rc = STABLE_LINE + ".0-rc2"
        for selection in [None, ""]:
            with self.subTest(selection=selection):
                result = self.run_installer(args=(), selection=selection, installed=[local_rc])
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assert_plan_targets(result, [local_rc])
                self.assertNotIn(b"Elan will download", result.stderr.split(b"Install Plan", 1)[1])

    def test_exact_version_spellings_select_same_sdk(self):
        for spelling in ["99.2.0-rc1", "v99.2.0-rc1", PINNED]:
            with self.subTest(spelling=spelling):
                result = self.run_installer(args=("--toolchain", spelling))
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assert_plan_targets(result, [PINNED])

    def test_cold_default_labels_the_pinned_sdk_download(self):
        result = self.run_installer(args=(), selection="")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assert_plan_targets(result, [PINNED])
        self.assertIn(f"Elan will download {PINNED}".encode(), result.stderr)
        unattended = self.run_installer(args=("--dont-ask",), plan_only=True)
        self.assertEqual(unattended.returncode, 78, unattended.stderr)
        self.assertIn(f"Elan will download {PINNED}".encode(), unattended.stderr)

    def test_default_labels_but_omits_a_missing_active_release(self):
        local_rc = STABLE_LINE + ".0-rc2"
        result = self.run_installer(args=(), installed=[local_rc], active=[STABLE, local_rc], selection="")
        self.assert_plan_targets(result, [local_rc])
        self.assertIn(b"99.1.0-rc2 (installed, active in Beam)", result.stderr)
        self.assertIn(b"99.1.2 (not installed - Elan will download, active in Beam)", result.stderr)
        self.assertNotIn(b"Elan will download", result.stderr.split(b"Install Plan", 1)[1])

    def test_default_keeps_active_alias_for_an_installed_compiler(self):
        for selection in [None, "", "all"]:
            with self.subTest(selection=selection):
                result = self.run_installer(args=(), selection=selection, installed=[STABLE, PINNED],
                                            active=["dev"], aliases={"dev": STABLE})
                self.assert_plan_targets(result, [PINNED, "dev", "(custom)"])
                if selection is not None:
                    menu = result.stderr.decode().split("Install Plan", 1)[0]
                    self.assertIn("dev (installed, active in Beam)", menu)
                    self.assertNotIn("99.1.2 (installed)", menu)

    def test_additive_plan_has_only_the_active_set_and_normalized_additions(self):
        rc = "leanprover/lean4:v99.1.0-rc2"
        for spelling in ["99.1.0-rc2", "v99.1.0-rc2", rc]:
            with self.subTest(spelling=spelling):
                result = self.run_installer(args=("--add-toolchain", spelling),
                                            installed=[STABLE, PINNED], active=[STABLE])
                self.assert_plan_targets(result, [STABLE, rc])
                self.assertIn(f"Elan will download {rc}".encode(), result.stderr)

    def test_additive_plan_refuses_to_drop_an_unavailable_active_release(self):
        result = self.run_installer(args=("--add-toolchain", "99.1.0-rc2"),
                                    installed=[PINNED], active=[STABLE])
        self.assertIn(f"cannot keep active Lean target {STABLE}".encode(), result.stderr)
        self.assertNotIn(b"Install Plan", result.stderr)

    def test_additive_custom_target_must_be_local(self):
        result = self.run_installer(args=("--add-custom-toolchain", "lean-dev"),
                                    installed=[PINNED], active=[PINNED])
        self.assertIn(b"cannot add custom Lean target lean-dev", result.stderr)
        result = self.run_installer(args=("--add-custom-toolchain", "lean-dev"),
                                    installed=[PINNED, "lean-dev"], active=[PINNED])
        self.assert_plan_targets(result, [PINNED, "lean-dev", "(custom)"])


if __name__ == "__main__":
    unittest.main()
