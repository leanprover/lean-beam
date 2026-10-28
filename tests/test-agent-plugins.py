#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Opt-in smoke test with installed Codex/Claude/Agy clients; no model requests or real Beam process."""

import argparse
import json
import os
from pathlib import Path
import queue
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
REQUEST_TIMEOUT_SECONDS = 45.0


def terminate_process_group(process):
    pgid = process.pid
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    # Always reap surviving group members (e.g. child MCP processes holding stdout open),
    # even when the group leader has already exited.
    for sig, grace in ((signal.SIGTERM, 2.0), (signal.SIGKILL, 2.0)):
        try:
            os.killpg(pgid, sig)
        except ProcessLookupError:
            break
        deadline = time.monotonic() + grace
        while time.monotonic() < deadline:
            try:
                os.killpg(pgid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass


def run(client, args, cwd, env):
    with subprocess.Popen([client, *args], cwd=cwd, env=env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          start_new_session=True) as process:
        try:
            stdout, stderr = process.communicate(timeout=REQUEST_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            terminate_process_group(process)
            process.communicate(timeout=5)
            raise
        if process.returncode:
            raise RuntimeError(f"{client} {args}:\n{stdout}\n{stderr}")
        return stdout


def wait_for_response(messages, request_id, method, client_name):
    deadline = time.monotonic() + REQUEST_TIMEOUT_SECONDS
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError(f"{client_name} timed out waiting for {method}")
        try:
            message = messages.get(timeout=remaining)
        except queue.Empty as exc:
            raise TimeoutError(f"{client_name} timed out waiting for {method}") from exc
        if message is None:
            raise RuntimeError(f"{client_name} exited during {method}")
        if message.get("id") == request_id:
            if "error" in message:
                raise RuntimeError(f"{method}: {message['error']}")
            return message["result"]


def codex_session(client, project, env, stderr):
    process = subprocess.Popen([client, "app-server", "--stdio"], cwd=project, env=env,
                               text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=stderr, start_new_session=True)
    messages = queue.Queue()

    def read():
        try:
            for line in process.stdout:
                messages.put(json.loads(line))
        finally:
            messages.put(None)

    reader = threading.Thread(target=read, daemon=True)
    reader.start()

    def send(message):
        process.stdin.write(json.dumps(message) + "\n")
        process.stdin.flush()

    def request(request_id, method, params):
        send({"id": request_id, "method": method, "params": params})
        return wait_for_response(messages, request_id, method, "Codex")

    try:
        request(1, "initialize", {
            "clientInfo": {"name": "beam_plugin_smoke", "version": "1"},
            "capabilities": {"experimentalApi": True},
        })
        send({"method": "initialized"})
        thread = request(2, "thread/start", {"cwd": str(project), "ephemeral": True})
        status = request(3, "mcpServerStatus/list", {
            "threadId": thread["thread"]["id"], "serverName": "lean-beam",
        })
        servers = status["data"]
        assert len(servers) == 1, status
        assert servers[0]["pluginId"] == "lean-beam@lean-beam", status
        assert "beam_plugin_probe" in servers[0]["tools"], status
        skills = request(4, "skills/list", {"cwds": [str(project)]})
        beam = [s for group in skills["data"] for s in group["skills"]
                if s.get("pluginId") == "lean-beam@lean-beam"]
        assert len(beam) == 1 and beam[0]["enabled"], beam
    finally:
        process.stdin.close()
        terminate_process_group(process)
        reader.join(timeout=5)
        process.stdout.close()


def agy_session(client, project, env, stderr):
    process = subprocess.Popen(
        [client, "acp", "--stdio", "--disable-telemetry"], cwd=project, env=env,
        text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=stderr, start_new_session=True)
    messages = queue.Queue()

    def read():
        try:
            for line in process.stdout:
                line = line.strip()
                if line:
                    messages.put(json.loads(line))
        finally:
            messages.put(None)

    reader = threading.Thread(target=read, daemon=True)
    reader.start()

    def request(request_id, method, params):
        process.stdin.write(json.dumps({
            "jsonrpc": "2.0", "id": request_id, "method": method, "params": params,
        }) + "\n")
        process.stdin.flush()
        return wait_for_response(messages, request_id, method, "Antigravity")

    try:
        request(1, "initialize", {
            "protocolVersion": 1,
            "clientCapabilities": {},
            "clientInfo": {"name": "beam_plugin_smoke", "version": "1"},
        })
        session = request(2, "session/new", {"cwd": str(project), "mcpServers": []})
        assert session.get("sessionId"), session
    finally:
        process.stdin.close()
        terminate_process_group(process)
        reader.join(timeout=5)
        process.stdout.close()


def stage_tracked_package(destination):
    """Copy the exact tracked repository tree users install, excluding .git and untracked build state."""
    tracked = subprocess.check_output(
        ["git", "-C", str(ROOT), "ls-files", "-z"],
    ).split(b"\0")
    for raw in tracked:
        if not raw:
            continue
        rel = os.fsdecode(raw)
        source = ROOT / rel
        target = destination / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.is_symlink():
            target.symlink_to(os.readlink(source))
        elif source.is_file():
            shutil.copy2(source, target)


def build_isolated_env(home, binary, tmp_dir):
    """Construct a minimal allowlisted environment so client caches, SQLite DBs, and logs stay inside the fixture."""
    env = {}
    for key in ("LANG", "LC_ALL", "LC_CTYPE", "TERM", "USER", "LOGNAME", "SHELL"):
        if key in os.environ:
            env[key] = os.environ[key]
    env.update({
        "HOME": str(home),
        "TMPDIR": str(tmp_dir),
        "PATH": str(binary) + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
        "XDG_CONFIG_HOME": str(home / ".config"),
        "XDG_CACHE_HOME": str(home / ".cache"),
        "XDG_DATA_HOME": str(home / ".local" / "share"),
        "XDG_STATE_HOME": str(home / ".local" / "state"),
        "CODEX_HOME": str(home / ".codex"),
        "CODEX_SQLITE_HOME": str(home / ".codex" / "sqlite"),
        "CLAUDE_CONFIG_DIR": str(home / ".claude"),
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    })
    for key in ("TMPDIR", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME",
                "XDG_STATE_HOME", "CODEX_HOME", "CODEX_SQLITE_HOME", "CLAUDE_CONFIG_DIR"):
        Path(env[key]).mkdir(parents=True, exist_ok=True)
    return env


def assert_skill_tree_matches(cached):
    for source in (ROOT / "skills" / "lean-beam").rglob("*"):
        if source.is_file():
            relative = source.relative_to(ROOT / "skills" / "lean-beam")
            assert (cached / relative).read_bytes() == source.read_bytes(), relative


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clients", nargs="+", choices=["codex", "claude", "agy"],
                        default=["codex", "claude", "agy"])
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("this opt-in fixture uses POSIX executable scripts and process groups")
    clients = {name: shutil.which(name) for name in args.clients}
    if not all(clients.values()):
        parser.error(f"install the requested clients first: {clients}")
    with tempfile.TemporaryDirectory(prefix="beam-agent-plugin-") as tmp:
        base = Path(tmp)
        package = base / "relocated package"
        package.mkdir()
        stage_tracked_package(package)
        home = base / "home"
        home.mkdir()
        binary = base / "bin"
        binary.mkdir()
        log = base / "launches.jsonl"
        fake = binary / "lean-beam-mcp"
        fake.write_text(f"#!{sys.executable}\n" + f"log = {str(log)!r}\n" + '''import json, os, sys
with open(log, "a") as output:
    output.write(json.dumps({"cwd": os.getcwd()}) + "\\n")
for line in sys.stdin:
    message = json.loads(line)
    if "id" not in message:
        continue
    if message["method"] == "initialize":
        result = {"protocolVersion": message["params"]["protocolVersion"],
                  "capabilities": {"tools": {}},
                  "serverInfo": {"name": "beam-plugin-probe", "version": "1"}}
    elif message["method"] == "tools/list":
        result = {"tools": [{"name": "beam_plugin_probe", "description": "Launch probe",
                             "inputSchema": {"type": "object"}}]}
    else:
        result = {}
    print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
''')
        fake.chmod(0o755)
        env = build_isolated_env(home, binary, base / "tmp")
        projects = [base / "project one", base / "project two"]
        for project in projects:
            project.mkdir()
        expected = []
        for name, client in clients.items():
            assert client is not None
            print(run(client, ["--version"], home, env).strip())
            if name == "codex":
                run(client, ["plugin", "marketplace", "add", str(package)], home, env)
                installed = json.loads(run(client, ["plugin", "add", "lean-beam@lean-beam",
                                                   "--json"], home, env))
                assert_skill_tree_matches(Path(installed["installedPath"]) / "skills" / "lean-beam")
                with (base / "codex-stderr.log").open("w") as stderr:
                    for project in projects:
                        codex_session(client, project, env, stderr)
                expected.extend(str(project.resolve()) for project in projects)
            elif name == "claude":
                for manifest in [package, package / ".claude-plugin" / "plugin.json"]:
                    run(client, ["plugin", "validate", str(manifest)], home, env)
                run(client, ["plugin", "marketplace", "add", str(package)], home, env)
                run(client, ["plugin", "install", "lean-beam@lean-beam"], home, env)
                details = run(client, ["plugin", "details", "lean-beam"], home, env)
                assert "Skills (1)" in details and "MCP servers (1)" in details, details
                cached_skills = list((home / ".claude" / "plugins" / "cache").glob(
                    "lean-beam/lean-beam/*/skills/lean-beam"))
                assert len(cached_skills) == 1, cached_skills
                assert_skill_tree_matches(cached_skills[0])
                for project in projects:
                    status = run(client, ["mcp", "list"], project, env)
                    assert "plugin:lean-beam:lean-beam" in status and "Connected" in status, status
                expected.extend(str(project.resolve()) for project in projects)
            else:
                validation = json.loads(run(client, ["plugin", "validate", str(package), "--json"], home, env))
                assert validation.get("manifest") == ".antigravity-plugin/plugin.json", validation
                components = validation.get("components", {})
                assert components.get("skills") == 1 and components.get("mcpServers") == 1, validation
                errors = [f for f in validation.get("findings", []) if f.get("severity") == "error"]
                unexpected_warnings = [
                    f for f in validation.get("findings", [])
                    if f.get("severity") == "warning" and f.get("file") != "AGENTS.md"
                ]
                assert not errors and not unexpected_warnings, validation
                run(client, ["plugin", "install", str(package)], home, env)
                plugins = json.loads(run(client, ["plugin", "list", "--json"], home, env))
                beam_plugins = [p for p in plugins if p.get("name") == "lean-beam"]
                assert len(beam_plugins) == 1, plugins
                plugin = beam_plugins[0]
                assert plugin.get("enabled") is True, plugin
                assert plugin.get("source") == "antigravity", plugin
                assert plugin.get("skills") == ["lean-beam"], plugin
                assert plugin.get("mcpServers") == ["lean-beam"], plugin
                installed_dir = Path(plugin["path"]).resolve()
                assert_skill_tree_matches(installed_dir / "skills" / "lean-beam")
                assert (installed_dir / "lean-toolchain").read_bytes() == (ROOT / "lean-toolchain").read_bytes()
                with (base / "agy-stderr.log").open("w") as stderr:
                    for project in projects:
                        agy_session(client, project, env, stderr)
                # Antigravity launches plugin MCP servers from the installed plugin directory.
                expected.extend(str(installed_dir) for _ in projects)
        launches = [json.loads(line)["cwd"] for line in log.read_text().splitlines()]
        assert sorted(launches) == sorted(expected), (launches, expected)
        print(f"Passed: one skill and MCP server per client ({', '.join(clients)}); "
              f"{len(launches)} launches verified.")


if __name__ == "__main__":
    main()
