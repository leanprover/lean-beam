#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Installer summaries describe this run without inspecting or rewriting client config."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
AGENTS = ("Codex", "Claude Code", "Pi Agent", "OpenCode", "Mistral Vibe", "Antigravity")


class InstallSummaryTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="beam-install-summary-")
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name)
        self.codex = self.home / "codex"
        self.codex.mkdir()
        self.config = self.codex / "config.toml"
        self.config.write_text('[mcp_servers.lean-beam]\ncommand = "/existing/lean-beam-mcp"\n')

    def snapshot(self):
        return {p.relative_to(self.home): (p.read_bytes(), p.stat().st_mtime_ns)
                for p in self.home.rglob("*") if p.is_file()}

    def summary(self, actions="", selected_home=None):
        before = self.snapshot()
        result = subprocess.run([
            "bash", "-eu", "-c", """
. scripts/install-beam.sh
set_codex_home "$1"
set_bin_home "$HOME/bin"
set_vibe_home "$HOME/.vibe"
""" + actions + "\nprint_install_summary\n", "installer-summary", str(selected_home or self.codex)],
            cwd=ROOT, env=dict(os.environ, HOME=str(self.home), CODEX_HOME=str(self.codex)),
            capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(before, self.snapshot(), "summary must not rewrite or create client configuration")
        self.assertIn("lean-beam doctor clients", result.stderr)
        self.assertIn("./scripts/install-beam.sh --help", result.stderr)
        return result.stderr

    def assert_agent_rows(self, output, expected):
        if expected:
            self.assertIn("Agent Setup This Run", output)
        else:
            self.assertNotIn("Agent Setup This Run", output)
        rows = {}
        for agent in AGENTS:
            rows_for_agent = re.findall(rf"(?m)^  {re.escape(agent)} +(.+)$", output)
            self.assertLessEqual(len(rows_for_agent), 1, output)
            if rows_for_agent:
                rows[agent] = rows_for_agent[0]
        self.assertEqual(rows, expected)
        self.assertNotIn("not registered", output)
        self.assertNotIn("not installed", output)
        self.assertNotIn("--all-skills", output)

    def test_unrequested_registration_is_omitted_with_or_without_existing_config(self):
        self.assert_agent_rows(self.summary(), {})
        self.config.unlink()
        self.assert_agent_rows(self.summary(), {})

    def test_skipped_agent_setup_does_not_claim_success(self):
        output = self.summary("prompt_agent_selection <<< ''\nregister_requested_mcp_servers")
        self.assert_agent_rows(output, {})
        self.assertNotIn("Manual Step Required", output)

    def test_mixed_actions_and_manual_instructions(self):
        output = self.summary("""
installed_skill_targets=("Codex: fixture" "Pi Agent: fixture" "OpenCode: fixture")
registered_mcp_targets=("Codex: lean-beam" "Claude Code: lean-beam")
manual_mcp_targets=("OpenCode: lean-beam" "Mistral Vibe: lean-beam")
""")
        self.assert_agent_rows(output, {
            "Codex": "Lean skill installed, MCP: registered this run",
            "Claude Code": "MCP: registered this run",
            "Pi Agent": "Lean skill installed",
            "OpenCode": "Lean skill installed, MCP: manual setup below",
            "Mistral Vibe": "MCP: manual setup below",
        })
        self.assertIn("Manual Step Required: OpenCode MCP", output)
        self.assertIn("opencode mcp add", output)
        self.assertIn("Manual Step Required: Mistral Vibe MCP", output)
        self.assertIn('[[mcp_servers]]', output)

    def test_agy_noop_reports_already_registered_when_requested(self):
        self.assert_agent_rows(self.summary("parse_args --agy-mcp\nagy_plan_token=noop"), {
            "Antigravity": "MCP: already registered",
        })

    def test_agy_new_registration_and_lean_skill(self):
        output = self.summary("""
installed_skill_targets=("Antigravity: fixture")
registered_mcp_targets=("Antigravity: lean-beam")
""")
        self.assert_agent_rows(output, {
            "Antigravity": "Lean skill installed, MCP: registered this run",
        })

    def test_alternate_codex_home_does_not_infer_setup_from_default_home(self):
        alternate = self.home / "unrelated codex home"
        output = self.summary("installed_skill_targets=('Codex: fixture')", selected_home=alternate)
        self.assert_agent_rows(output, {"Codex": "Lean skill installed"})
        self.assertFalse(alternate.exists())


if __name__ == "__main__":
    unittest.main()
