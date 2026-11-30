#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Portable static client checks against the already-built native CLI; no client is launched."""

import hashlib
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile

REPO = Path(__file__).resolve().parent.parent
EXE = ".exe" if os.name == "nt" else ""
CLI = REPO / ".lake/build/bin" / ("beam-cli" + EXE)


@contextmanager
def inspection_cli():
    # Darwin may resolve a cache hard link by its cache pathname. Keep an independent
    # executable beside the staged libraries, without editing the build or cache entry.
    descriptor, name = tempfile.mkstemp(prefix="beam-client-doctor-", suffix=EXE, dir=CLI.parent)
    os.close(descriptor)
    command = Path(name)
    try:
        shutil.copyfile(CLI, command)
        assert not command.is_symlink() and command.stat().st_nlink == 1, command
        assert not command.samefile(CLI) and command.read_bytes() == CLI.read_bytes(), command
        command.chmod(0o700)
        yield command
    finally:
        command.unlink()


def snapshot(root):
    result = {}
    for path in root.rglob("*"):
        metadata = path.lstat()
        result[str(path.relative_to(root))] = (
            metadata.st_mode, metadata.st_mtime_ns,
            hashlib.sha256(path.read_bytes()).hexdigest() if stat.S_ISREG(metadata.st_mode) else None,
        )
    return result


def main():
    with (tempfile.TemporaryDirectory(prefix="beam client doctor Ω ") as temporary,
          inspection_cli() as cli):
        root = Path(temporary).resolve()
        home, workspace = root / "home", root / "workspace"
        home.mkdir()
        workspace.mkdir()
        (workspace / ".git").mkdir()
        env = dict(os.environ, HOME=str(home), USERPROFILE=str(home))
        for key in ["CODEX_HOME", "CLAUDE_HOME", "CLAUDE_CONFIG_DIR", "BEAM_CLAUDE_MCP_CONFIG",
                    "PI_CODING_AGENT_DIR", "XDG_CONFIG_HOME", "OPENCODE_CONFIG_DIR",
                    "OPENCODE_CONFIG", "OPENCODE_CONFIG_CONTENT", "VIBE_HOME",
                    "BEAM_AGY_HOME", "BEAM_SESSION_ROOT"]:
            env.pop(key, None)

        def inspect(*args, expected=0, environment=None, report=True):
            before = snapshot(root)
            result = subprocess.run([cli, "doctor", "clients", *args, "--json"], cwd=workspace,
                                    env=env if environment is None else environment,
                                    capture_output=True, text=True, encoding="utf-8", timeout=15)
            assert result.returncode == expected, (result.returncode, result.stdout, result.stderr)
            value = json.loads(result.stdout)
            assert snapshot(root) == before, "client inspection wrote files or created Beam state"
            if report:
                assert value["kind"] == "clientInspection", value
                assert not result.stderr, result.stderr
            else:
                assert not value["ok"] and value["error"]["code"] == "invalidParams", value
                assert "kind" not in value, value
            return value

        pi = inspect("pi")
        assert pi["clients"][0]["mcp"] == "notApplicable", pi
        launcher = root / ("lean-beam-mcp" + EXE)
        launcher.write_bytes(b"static inspection only; this is not a runnable MCP server")
        launcher.chmod(0o700)
        codex = home / ".codex/config.toml"
        codex.parent.mkdir()
        codex.write_text("[mcp_servers.alias]\ncommand = " + json.dumps(str(launcher)) +
                         "\nsupports_parallel_tool_calls = true\n", encoding="utf-8")
        expected = 2 if os.name == "nt" else 0
        result = inspect("codex", expected=expected)
        findings = {finding["code"] for finding in result["clients"][0]["findings"]}
        assert "launch.file" in findings, result
        assert ("launch.permissions" in findings) == (os.name == "nt"), result
        assert "mcp.notConfigured" not in findings, result
        inspect("codex", "--config", str(root / "absent.toml"), expected=1)
        inspect("unknown-client", expected=2, report=False)
        opencode = home / ".config/opencode/opencode.json"
        opencode.parent.mkdir(parents=True)
        local = {"type": "local", "command": [str(launcher)]}
        source = json.dumps({"mcp": {"lean-beam": {**local, "timeout": "TIMEOUT"}}})
        for spelling in ["5000", "5000.0", "50000e-1"]:
            opencode.write_text(source.replace('"TIMEOUT"', spelling), encoding="utf-8")
            value = inspect("opencode", expected=expected)
            codes = {f["code"] for f in value["clients"][0]["findings"]}
            assert "launch.file" in codes and "mcp.invalidEntry" not in codes, value
        opencode.write_text(json.dumps({"mcp": {"lean-beam": {**local, "enabled": False}}}), encoding="utf-8")
        (workspace / "opencode.json").write_text(json.dumps({"mcp": {"lean-beam": {
            **local, "disabled": False, "timeout": 5000}}}), encoding="utf-8")
        value = inspect("opencode", expected=2)
        assert value["clients"][0]["mcp"] == "unverified", value
        assert any(f["code"] == "config.sourceUnsupported" for f in value["clients"][0]["findings"]), value
        vibe = home / ".vibe/config.toml"
        vibe.parent.mkdir()
        vibe.write_text("[[mcp_servers]]\nname = 'lean-beam'\ntransport = 'stdio'\ndisabled = true\n"
                        "command = " + json.dumps(str(launcher)) + "\n", encoding="utf-8")
        result = inspect("vibe", expected=1)
        assert any(f["code"] == "mcp.disabled" for f in result["clients"][0]["findings"]), result
        agy_entry = json.dumps({"mcpServers": {"lean-beam": {"command": str(launcher)}}}).encode("utf-8")
        agy = home / ".gemini/config/mcp_config.json"
        agy.parent.mkdir(parents=True)
        for contents in (b"\xef\xbb\xbf", b"\xef\xbb\xbf \n\t\r", b"// comment\n", b"\xef\xbb\xbf{}"):
            agy.write_bytes(contents)
            client = inspect("agy")["clients"][0]
            assert client["discovered"] and client["mcp"] == "notConfigured", client
        jsonc = agy_entry[:-1] + b",}"
        agy.write_bytes(b"\xef\xbb\xbf{/* header */ // comment\n" + jsonc[1:])
        client = inspect("agy", expected=expected)["clients"][0]
        codes = {f["code"] for f in client["findings"]}
        assert client["mcp"] == ("unverified" if expected else "checked"), client
        assert "launch.file" in codes and ("launch.permissions" in codes) == (os.name == "nt"), client
        assert any(Path(s["path"]) == agy and s["state"] == "ok" for s in client["sources"]), client
        agy.unlink()

        project_agy = workspace / ".agents/mcp_config.json"
        project_agy.parent.mkdir(parents=True)
        project_agy.write_bytes(agy_entry)
        client = inspect("agy", expected=expected)["clients"][0]
        assert any(Path(s["path"]) == project_agy and s["state"] == "ok" for s in client["sources"]), client
        project_agy.unlink()

        nonrepo_parent = home / "nonrepo"
        nonrepo_workspace = nonrepo_parent / "workspace"
        nonrepo_workspace.mkdir(parents=True)
        ancestor_agy = nonrepo_parent / ".agents/mcp_config.json"
        ancestor_agy.parent.mkdir(parents=True)
        ancestor_agy.write_bytes(agy_entry)
        custom_home = root / "custom agy home"
        nonrepo_env = dict(env, BEAM_AGY_HOME=str(custom_home))
        result = subprocess.run(
            [str(cli), "--root", str(nonrepo_workspace), "doctor", "clients", "agy", "--json"],
            cwd=nonrepo_workspace, env=nonrepo_env, capture_output=True, text=True, check=False,
        )
        assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
        client = json.loads(result.stdout)["clients"][0]
        assert not client["discovered"] and client["mcp"] == "notConfigured", client
        assert Path(ancestor_agy) not in {Path(s["path"]) for s in client["sources"]}, client
        remediation = next(f["remediation"] for f in client["findings"] if f["code"] == "mcp.notConfigured")
        assert str(custom_home / ".gemini/config/mcp_config.json") in remediation, client
        assert "agy mcp add" not in remediation, client

        blocked_workspace = root / "blocked-workspace"
        blocked_workspace.mkdir()
        (blocked_workspace / ".git").mkdir()
        for dotpath in (".codex", ".claude", ".pi", ".opencode", ".vibe", ".agents"):
            (blocked_workspace / dotpath).write_text("", encoding="utf-8")
        blocked = subprocess.run(
            [str(cli), "--root", str(blocked_workspace), "doctor", "clients", "agy", "--json"],
            cwd=blocked_workspace, env=nonrepo_env, capture_output=True, text=True, encoding="utf-8", check=False,
        )
        assert blocked.returncode == 0, (blocked.returncode, blocked.stdout, blocked.stderr)
        blocked_client = json.loads(blocked.stdout)["clients"][0]
        assert not blocked_client["discovered"] and blocked_client["mcp"] == "notConfigured", blocked_client
        assert {f["code"] for f in blocked_client["findings"]}.isdisjoint({"file.unreadable", "agy.pluginLayer"}), blocked_client
        blocked_explicit = subprocess.run(
            [str(cli), "--root", str(blocked_workspace), "doctor", "clients", "codex",
             "--config", str(blocked_workspace / ".codex/config.toml"), "--json"],
            cwd=blocked_workspace, env=env, capture_output=True, text=True, encoding="utf-8", check=False,
        )
        assert blocked_explicit.returncode == 1, (blocked_explicit.returncode, blocked_explicit.stdout, blocked_explicit.stderr)
        blocked_codes = {f["code"] for f in json.loads(blocked_explicit.stdout)["clients"][0]["findings"]}
        assert "config.missing" in blocked_codes and "file.unreadable" not in blocked_codes, blocked_explicit.stdout

        if os.name == "nt":
            no_home = {key: value for key, value in env.items() if key != "HOME"}
            result = inspect("codex", expected=2, environment=no_home)
            assert any(Path(source["path"]) == codex for source in result["clients"][0]["sources"]), result
        assert launcher.read_bytes() == b"static inspection only; this is not a runnable MCP server"
    print("Native client doctor: aliases, optional integration, typed failures and read-only files passed")


if __name__ == "__main__":
    main()
