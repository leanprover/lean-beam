#!/usr/bin/env python3

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Exercise client writes and failure handling without constructing another runtime."""

import json
import os
from pathlib import Path
import pty
import signal
import subprocess
import sys
import tempfile
import tomllib
import unittest


REPO = Path(__file__).resolve().parents[1]
SKILL = REPO / "plugins/lean-beam/skills/lean-beam"
TOOL = Path(sys.argv.pop(1)).resolve()


class InstallerClientTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="beam-install-clients-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            CODEX_HOME=str(self.root / "codex"),
            CLAUDE_HOME=str(self.root / "claude"),
            PI_CODING_AGENT_DIR=str(self.root / "pi"),
            OPENCODE_CONFIG_DIR=str(self.root / "opencode"),
            VIBE_HOME=str(self.root / "vibe"),
            BEAM_AGY_HOME=str(self.root / "agy"),
            BEAM_INSTALL_ROOT=str(self.root / "runtime"),
            BEAM_BIN_HOME=str(self.root / "bin"),
            BEAM_CLAUDE_MCP_CONFIG=str(self.home / ".claude.json"),
            BEAM_TEST_CONSTRUCTION_TOOL=str(TOOL),
            BEAM_TEST_MCP_STUB_LOG=str(self.root / "claude.log"),
        )
        self.env.pop("CLAUDE_CONFIG_DIR", None)

    def run_installer(self, script, *args, reply=None, **env):
        argv = ["bash", "-c", """
. scripts/install-beam.sh
construction_tool="$BEAM_TEST_CONSTRUCTION_TOOL"
dont_ask=1
""" + script, "installer-test", *args]
        options = dict(cwd=REPO, env={**self.env, **env}, capture_output=True, text=True, timeout=20)
        if reply is None:
            return subprocess.run(argv, **options)
        master, slave = pty.openpty()
        try:
            os.write(master, reply.encode())
            return subprocess.run(argv, stdin=slave, **options)
        finally:
            os.close(slave)
            os.close(master)

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)

    def assert_failure(self, result, diagnostic):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(diagnostic, result.stderr)

    def assert_no_config_stage(self, config):
        self.assertEqual(list(config.parent.glob(f"{config.name}.lean-beam-*")), [])

    def test_upgrade_replaces_managed_skill_with_bootstrap(self):
        target = Path(self.env["CODEX_HOME"]) / "skills/lean-beam"
        install = 'install_skill_target Codex "$CODEX_HOME/skills"'
        self.assert_success(self.run_installer(install))
        (target / "references").mkdir()
        (target / "references/guide.md").write_text("stale guide")
        (target / "SKILL.md").write_text("old skill")
        self.assert_success(self.run_installer(install))
        files = {f.relative_to(target).as_posix() for f in target.rglob("*") if f.is_file()}
        self.assertEqual(files, {"SKILL.md", "agents/openai.yaml", ".lean-beam-skill"})
        for name in ("SKILL.md", "agents/openai.yaml"):
            self.assertEqual((target / name).read_bytes(), (SKILL / name).read_bytes())

    def test_skill_partial_copy_preserves_each_client_install(self):
        for flag, skills_home in [
            ("--codex", Path(self.env["CODEX_HOME"]) / "skills"),
            ("--claude", Path(self.env["CLAUDE_HOME"]) / "skills"),
            ("--pi", Path(self.env["PI_CODING_AGENT_DIR"]) / "skills"),
            ("--opencode", Path(self.env["OPENCODE_CONFIG_DIR"]) / "skills"),
            ("--vibe", Path(self.env["VIBE_HOME"]) / "skills"),
            ("--agy", Path(self.env["BEAM_AGY_HOME"]) / ".gemini/config/skills"),
        ]:
            with self.subTest(client=flag):
                self.check_skill_failure(flag, skills_home, """
cp() {
  printf 'partial copy\n' >"${3%/}/SKILL.md"
  return 47
}
""", "could not stage lean-beam skill")

    def test_skill_publish_failure_restores_previous_directory(self):
        self.check_skill_failure("--codex", Path(self.env["CODEX_HOME"]) / "skills", """
mv() {
  case "$*" in
    *'/previous/'*) command mv "$@" ;;
    *'.staging-'*) return 48 ;;
    *) command mv "$@" ;;
  esac
}
""", "could not publish lean-beam skill")

    def check_skill_failure(self, flag, skills_home, injection, diagnostic):
        target = skills_home / "lean-beam"
        target.mkdir(parents=True)
        (target / "SKILL.md").write_text("previous working skill\n")
        (target / ".lean-beam-skill").write_text("previous marker\n")
        result = self.run_installer("""
prepare_install_environment() {
  mkdir -p "$install_root"
}
prepare_install_version() { rmdir "$1"; }
publish_runtime() { :; }
print_install_summary() { printf 'Install Complete\n'; }
trap 'printf "recorded skills=%s\n" "${installed_skill_targets[*]:-none}"' EXIT
""" + injection + """
main --dont-ask "$@"
""", flag)
        self.assert_failure(result, diagnostic)
        self.assertNotIn("Install Complete", result.stdout)
        self.assertIn("recorded skills=none", result.stdout)
        self.assertEqual((target / "SKILL.md").read_text(), "previous working skill\n")
        self.assertEqual((target / ".lean-beam-skill").read_text(), "previous marker\n")
        self.assertEqual(list(target.parent.iterdir()), [target])

    def test_claude_config_dir_refused_before_approval(self):
        for value in (str(self.root / "native-claude"), ""):
            for config_arg in ([], ["--claude-mcp-config", str(self.root / "custom/.claude.json")]):
                with self.subTest(value=value, config_arg=config_arg):
                    result = self.run_installer("""
dont_ask=0
parse_args --claude-mcp "$@"
approve_requested_writes
""", *config_arg, reply="y\n", CLAUDE_CONFIG_DIR=value)
                    self.assert_failure(result, "CLAUDE_CONFIG_DIR is set; unset it")
                    self.assertNotIn("Install Plan", result.stdout + result.stderr)
                    self.assertEqual(list(self.home.iterdir()), [])
                    self.assertFalse((self.root / "native-claude").exists())
                    self.assertFalse((self.root / "custom").exists())

    def test_claude_add_or_remove_failure_preserves_config(self):
        for operation in ("add", "remove"):
            with self.subTest(operation=operation):
                config = self.home / ".claude.json"
                config.write_text('{"mcpServers":{"lean-beam":{"command":"/old","env":{"KEY":"value"}},'
                                  '"other":{"command":"/unrelated"}},"otherSettings":true}\n')
                config.chmod(0o640)
                original = config.read_bytes()
                result = self.run_installer("""
. tests/lib/install-fixtures.sh
beam_install_setup_mcp_cli_stubs "$HOME/stubs" "$BEAM_TEST_MCP_STUB_LOG"
export PATH="$HOME/stubs:$PATH"
trap 'printf "registrations=%s\n" "${registered_mcp_targets[*]:-none}"' EXIT
register_claude_mcp_server
""", BEAM_TEST_FAIL_CLAUDE_MCP=operation)
                self.assert_failure(result, f"Claude Code MCP {operation} failed for lean-beam (exit 73)")
                self.assertIn(f"fixture Claude MCP {operation} failure", result.stderr)
                self.assertIn("registrations=none", result.stdout)
                calls = (self.root / "claude.log").read_text()
                self.assertIn("|remove|--scope|user|lean-beam", calls)
                self.assertEqual("|add|--scope|user|lean-beam" in calls, operation == "add")
                self.assertEqual(config.read_bytes(), original)
                self.assertEqual(config.stat().st_mode & 0o777, 0o640)
                self.assert_no_config_stage(config)

    def test_claude_successfully_replaces_existing_user_registration(self):
        config = self.home / ".claude.json"
        config.write_text('{"mcpServers":{"lean-beam":{"command":"/old"},"other":{"command":"/keep"}}}')
        result = self.run_installer("""
. tests/lib/install-fixtures.sh
beam_install_setup_mcp_cli_stubs "$HOME/stubs" "$BEAM_TEST_MCP_STUB_LOG"
export PATH="$HOME/stubs:$PATH"
register_claude_mcp_server
printf '%s\n' "${registered_mcp_targets[*]}"
""")
        self.assert_success(result)
        self.assertIn("Claude Code: lean-beam", result.stdout)
        servers = json.loads(config.read_bytes())["mcpServers"]
        self.assertEqual(servers["lean-beam"]["command"], f"{self.root}/bin/lean-beam-mcp")
        self.assertEqual(servers["other"]["command"], "/keep")
        self.assert_no_config_stage(config)

    def set_config(self, client, content):
        config = Path(self.env[f"{client.upper()}_HOME"]) / "config.toml"
        config.parent.mkdir(exist_ok=True)
        config.write_bytes(content.encode())
        return config

    def test_codex_matches_exact_keys_and_preserves_comments(self):
        other = '[mcp_servers."lean - beam"]\nsupports_parallel_tool_calls = false\n'
        for header in ("[mcp_servers.lean-beam]", '[ "mcp_servers" . "lean-beam" ]',
                       "[ mcp_servers . 'lean-beam' ]"):
            with self.subTest(header=header):
                original = (other + f'{header} # keep header\n'
                            '  "supports_parallel_tool_calls" \t= false # keep setting\n'
                            '[mcp_servers.lean-beam.env]\nsupports_parallel_tool_calls = "keep"\n')
                original = original.replace("\n", "\r\n")
                config = self.set_config("codex", original)
                result = self.run_installer("set_codex_parallel_tool_calls")
                self.assert_success(result)
                expected = original.replace("false # keep setting", "true # keep setting")
                self.assertEqual(config.read_bytes(), expected.encode())
                self.assert_no_config_stage(config)

    def test_codex_inserts_into_server_table_even_after_preceding_subtable(self):
        original = (
            '[mcp_servers.lean-beam.env]\n'
            'FOO = "bar"\n\n'
            '[mcp_servers.lean-beam]\n'
            'command = "/bin/lean-beam-mcp"\n'
        )
        config = self.set_config("codex", original)
        self.assert_success(self.run_installer("set_codex_parallel_tool_calls"))
        first = config.read_bytes()
        parsed = tomllib.loads(first.decode())
        self.assertIs(parsed["mcp_servers"]["lean-beam"]["supports_parallel_tool_calls"], True)
        self.assertNotIn("supports_parallel_tool_calls", parsed["mcp_servers"]["lean-beam"]["env"])
        self.assert_success(self.run_installer("set_codex_parallel_tool_calls"))
        self.assertEqual(config.read_bytes(), first)
        self.assert_no_config_stage(config)

    def test_codex_requires_the_exact_target_table(self):
        original = '[mcp_servers."lean - beam"]\nsupports_parallel_tool_calls = false\n'
        config = self.set_config("codex", original)
        result = self.run_installer("set_codex_parallel_tool_calls")
        self.assert_failure(result, "lacks the lean-beam server table")
        self.assertEqual(config.read_bytes(), original.encode())
        self.assert_no_config_stage(config)

    def start_interruptible_bash(self, script, extra_path=None):
        launcher = (
            "import os, signal, sys; "
            "signal.signal(signal.SIGINT, signal.SIG_DFL); "
            "signal.signal(signal.SIGTERM, signal.SIG_DFL); "
            "os.execvp('bash', ['bash', '-c', sys.argv[1]])"
        )
        env = dict(self.env)
        if extra_path is not None:
            env["PATH"] = f"{extra_path}:{env['PATH']}"
        return subprocess.Popen(
            [sys.executable, "-c", launcher, script],
            cwd=REPO, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, start_new_session=True,
        )

    def test_signal_interruption_restores_claude_config_and_skill_swap(self):
        config = self.home / ".claude.json"
        config.write_text('{"mcpServers":{"lean-beam":{"command":"/old"},"other":{"command":"/keep"}}}\n')
        original = config.read_bytes()
        stub_bin = self.root / "signal-stubs"
        stub_bin.mkdir()
        claude_stub = stub_bin / "claude"
        claude_stub.write_text("""#!/usr/bin/env bash
if [ "$2" = remove ]; then
  printf '{"mcpServers":{"other":{"command":"/keep"}}}\\n' >"$HOME/.claude.json"
  exit 0
fi
printf 'READY\\n' >&3
exec sleep 30
""")
        claude_stub.chmod(0o755)
        proc = self.start_interruptible_bash("""
exec 3>&1
. scripts/install-beam.sh
construction_tool="$BEAM_TEST_CONSTRUCTION_TOOL"
dont_ask=1
register_claude_mcp_server
""", extra_path=stub_bin)
        self.assertEqual(proc.stdout.readline().strip(), "READY")
        os.killpg(proc.pid, signal.SIGINT)
        _, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 130, stderr)
        self.assertEqual(config.read_bytes(), original)
        self.assert_no_config_stage(config)

        cp_stub_bin = self.root / "cp-signal-stubs"
        cp_stub_bin.mkdir()
        cp_stub = cp_stub_bin / "cp"
        cp_stub.write_text("""#!/usr/bin/env bash
printf '{"truncated":' >"$3"
printf 'READY\\n' >&3
exec sleep 30
""")
        cp_stub.chmod(0o755)
        proc = self.start_interruptible_bash("""
exec 3>&1
. scripts/install-beam.sh
construction_tool="$BEAM_TEST_CONSTRUCTION_TOOL"
dont_ask=1
register_claude_mcp_server
""", extra_path=cp_stub_bin)
        self.assertEqual(proc.stdout.readline().strip(), "READY")
        os.killpg(proc.pid, signal.SIGINT)
        _, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 130, stderr)
        self.assertEqual(config.read_bytes(), original)
        self.assert_no_config_stage(config)

        target = Path(self.env["CODEX_HOME"]) / "skills" / "lean-beam"
        target.mkdir(parents=True)
        (target / "SKILL.md").write_text("previous working skill\n")
        (target / ".lean-beam-skill").write_text("previous marker\n")
        real_mv = subprocess.check_output(["sh", "-c", "command -v mv"], text=True).strip()
        mv_stub = stub_bin / "mv"
        mv_stub.write_text(f"""#!/usr/bin/env bash
case "$*" in
  *'/previous/'*) exec "{real_mv}" "$@" ;;
  *'.staging-'*)
    printf 'READY\\n' >&3
    exec sleep 30
    ;;
  *) exec "{real_mv}" "$@" ;;
esac
""")
        mv_stub.chmod(0o755)
        proc = self.start_interruptible_bash("""
exec 3>&1
. scripts/install-beam.sh
dont_ask=1
install_skill_target Codex "$CODEX_HOME/skills"
""", extra_path=stub_bin)
        self.assertEqual(proc.stdout.readline().strip(), "READY")
        os.killpg(proc.pid, signal.SIGTERM)
        _, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertEqual((target / "SKILL.md").read_text(), "previous working skill\n")
        self.assertEqual(list(target.parent.iterdir()), [target])

        # Interrupt during failed-rollback cleanup when a competing target exists: both survive.
        real_rm = subprocess.check_output(["sh", "-c", "command -v rm"], text=True).strip()
        race_stub_bin = self.root / "race-signal-stubs"
        race_stub_bin.mkdir()
        race_mv = race_stub_bin / "mv"
        race_mv.write_text(f"""#!/usr/bin/env bash
case "$*" in
  *'/previous/'*)
    "{real_mv}" "$@"
    mkdir -p "{target}"
    printf 'competing skill\\n' >"{target}/SKILL.md"
    ;;
  *) exec "{real_mv}" "$@" ;;
esac
""")
        race_mv.chmod(0o755)
        race_rm = race_stub_bin / "rm"
        race_rm.write_text(f"""#!/usr/bin/env bash
"{real_rm}" "$@"
printf 'READY\\n' >&3
exec sleep 30
""")
        race_rm.chmod(0o755)
        proc = self.start_interruptible_bash("""
exec 3>&1
. scripts/install-beam.sh
dont_ask=1
install_skill_target Codex "$CODEX_HOME/skills"
""", extra_path=race_stub_bin)
        self.assertEqual(proc.stdout.readline().strip(), "READY")
        os.killpg(proc.pid, signal.SIGTERM)
        _, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertEqual((target / "SKILL.md").read_text(), "competing skill\n")
        retained = list(target.parent.glob(".lean-beam.staging-*/previous/lean-beam/SKILL.md"))
        self.assertEqual(len(retained), 1)
        self.assertEqual(retained[0].read_text(), "previous working skill\n")
        for staging in target.parent.glob(".lean-beam.staging-*"):
            subprocess.run([real_rm, "-rf", str(staging)], check=True)
        (target / "SKILL.md").write_text("previous working skill\n")
        (target / ".lean-beam-skill").write_text("previous marker\n")

        # Interrupt right after a successful publish rename: new skill stays and staging is removed.
        post_publish_bin = self.root / "post-publish-stubs"
        post_publish_bin.mkdir()
        post_mv = post_publish_bin / "mv"
        post_mv.write_text(f"""#!/usr/bin/env bash
case "$*" in
  *'/previous/'*) exec "{real_mv}" "$@" ;;
  *'.staging-'*)
    "{real_mv}" "$@"
    printf 'READY\\n' >&3
    exec sleep 30
    ;;
  *) exec "{real_mv}" "$@" ;;
esac
""")
        post_mv.chmod(0o755)
        proc = self.start_interruptible_bash("""
exec 3>&1
. scripts/install-beam.sh
dont_ask=1
install_skill_target Codex "$CODEX_HOME/skills"
""", extra_path=post_publish_bin)
        self.assertEqual(proc.stdout.readline().strip(), "READY")
        os.killpg(proc.pid, signal.SIGTERM)
        _, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertEqual(
            (target / "SKILL.md").read_bytes(),
            (SKILL / "SKILL.md").read_bytes(),
        )
        self.assertEqual(list(target.parent.iterdir()), [target])

    def test_vibe_mcp_prints_manual_snippet_without_editing_config(self):
        tricky_bin = str(self.root / 'bin"quoted\\tdir')
        result = self.run_installer("""
register_vibe_mcp_server
print_manual_mcp_steps
printf 'manual=%s\n' "${manual_mcp_targets[*]}"
""", BEAM_BIN_HOME=tricky_bin)
        self.assert_success(result)
        self.assertIn("manual=Mistral Vibe: lean-beam", result.stdout)
        self.assertIn("Manual Step Required: Mistral Vibe MCP", result.stderr)
        snippet = result.stderr.split("\n  [[mcp_servers]]\n", 1)[1]
        parsed = tomllib.loads("[[mcp_servers]]\n" + snippet)
        self.assertEqual(parsed["mcp_servers"][0]["command"], [f"{tricky_bin}/lean-beam-mcp"])
        self.assertEqual(parsed["mcp_servers"][0]["args"], [])
        self.assertFalse((Path(self.env["VIBE_HOME"]) / "config.toml").exists())

        result = self.run_installer("""
mcp_toolset=core
register_vibe_mcp_server
print_manual_mcp_steps
""")
        self.assert_success(result)
        self.assertIn('args = ["--toolset", "core"]', result.stderr)
        self.assertFalse((Path(self.env["VIBE_HOME"]) / "config.toml").exists())

    def test_toml_move_failure_leaves_config_and_cleans_stage(self):
        original = '[mcp_servers.lean-beam]\nsupports_parallel_tool_calls = false\n'
        config = self.set_config("codex", original)
        result = self.run_installer("mv() { return 49; }\nset_codex_parallel_tool_calls")
        self.assert_failure(result, "could not publish MCP config")
        self.assertEqual(config.read_bytes(), original.encode())
        self.assert_no_config_stage(config)


if __name__ == "__main__":
    unittest.main()
