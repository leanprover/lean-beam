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
            try:
                process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                pass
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


def codex_session(client, server_cwd, project, env, stderr):
    process = subprocess.Popen([client, "app-server", "--stdio"], cwd=server_cwd, env=env,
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
        "ELAN_TOOLCHAIN": "leanprover/lean4:v4.37.0-plugin-probe",
        "ELAN_HOME": str(home / ".elan-probe"),
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    })
    for key in ("TMPDIR", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME",
                "XDG_STATE_HOME", "CODEX_HOME", "CODEX_SQLITE_HOME", "CLAUDE_CONFIG_DIR"):
        Path(env[key]).mkdir(parents=True, exist_ok=True)
    return env


def assert_skill_tree_matches(expected_skill_dir, cached):
    expected = {
        path.relative_to(expected_skill_dir).as_posix(): path.read_bytes()
        for path in sorted(expected_skill_dir.rglob("*"))
        if path.is_file()
    }
    actual = {
        path.relative_to(cached).as_posix(): path.read_bytes()
        for path in sorted(cached.rglob("*"))
        if path.is_file()
    }
    assert actual == expected, (sorted(actual), sorted(expected))


def assert_no_repo_baggage(installed_dir):
    for forbidden in ("AGENTS.md", "CLAUDE.md", "lean-toolchain", "lakefile.lean"):
        assert not (installed_dir / forbidden).exists(), f"unexpected file copied into plugin: {installed_dir / forbidden}"


def install_and_upgrade_claude(client, home, env, repo_pkg):
    """Check that an update replaces the cached skill and removes its old guide."""
    plugin = repo_pkg / "plugins" / "lean-beam"
    manifest = plugin / ".claude-plugin" / "plugin.json"
    skill = plugin / "skills" / "lean-beam" / "SKILL.md"
    current_manifest, current_skill = manifest.read_bytes(), skill.read_bytes()
    current = json.loads(current_manifest)
    name = "lean-beam@lean-beam"

    def installed_path(version):
        installed = json.loads(run(client, ["plugin", "list", "--json"], home, env))
        matches = [p for p in installed if p["id"] == name]
        assert len(matches) == 1 and matches[0]["version"] == version, matches
        return Path(matches[0]["installPath"])

    # Simulate the previous package layout without depending on an old Git checkout.
    previous = current_skill + b"\nPrevious skill marker.\n"
    old_page = skill.parent / "references" / "guide.md"
    old_page.parent.mkdir()
    old_page.write_text("Old guide", encoding="utf-8")
    try:
        manifest.write_text(json.dumps({**current, "version": "0.2.1"}), encoding="utf-8")
        skill.write_bytes(previous)
        run(client, ["plugin", "marketplace", "add", str(repo_pkg)], home, env)
        run(client, ["plugin", "install", name], home, env)
        cached = installed_path("0.2.1")
        assert (cached / "skills" / "lean-beam" / "SKILL.md").read_bytes() == previous
        assert (cached / old_page.relative_to(plugin)).is_file()
    finally:
        old_page.unlink()
        old_page.parent.rmdir()
        manifest.write_bytes(current_manifest)
        skill.write_bytes(current_skill)

    run(client, ["plugin", "marketplace", "update", "lean-beam"], home, env)
    run(client, ["plugin", "update", name], home, env)
    return installed_path(current["version"])


def configure_elan_projects(projects, plugin_dir, fake, env):
    """Use real Elan dispatch with two local SDKs and a separate ELAN_HOME."""
    executable = shutil.which("elan")
    if not executable:
        raise RuntimeError("--elan requires Elan with Beam proxies on PATH")
    elan = Path(executable).absolute()
    proxy = elan.with_name("lean-beam-mcp")
    if not proxy.is_file() or not proxy.samefile(elan):
        raise RuntimeError(f"expected an Elan proxy at {proxy}")
    standalone = fake.with_name("lean-beam")
    standalone.write_text('#!/bin/sh\n[ "$1" = skill ] && echo "standalone guide"\n', encoding="utf-8")
    standalone.chmod(0o755)
    del env["ELAN_TOOLCHAIN"]
    standalone_env = env.copy()  # The standalone wrapper precedes the proxies on PATH.
    env["PATH"] = str(elan.parent) + os.pathsep + env["PATH"]
    servers = {}
    for index, project in enumerate(projects):
        name = f"beam-probe-{index}"
        sdk = project.parent / name
        binary = sdk / "bin"
        binary.mkdir(parents=True)
        shutil.copy2(fake, binary / "lean")
        run(elan, ["toolchain", "link", name, str(sdk)], project, env)
        (project / "lean-toolchain").write_text(name + "\n", encoding="utf-8")
        # A proxy on PATH alone cannot supply an SDK's missing CLI.
        missing = subprocess.run([elan, "which", "lean-beam"], cwd=project, env=env,
                                 capture_output=True, timeout=REQUEST_TIMEOUT_SECONDS)
        assert missing.returncode and not missing.stdout, missing
        wrapper = run("sh", ["-c", "command -v lean-beam"], project, standalone_env).strip()
        assert Path(wrapper).samefile(standalone), wrapper
        assert run(wrapper, ["skill"], project, standalone_env).strip() == "standalone guide"
        shutil.copy2(fake, binary / "lean-beam")
        shutil.copy2(fake, binary / "lean-beam-mcp")
        cli = run(elan, ["which", "lean-beam"], project, env).strip()
        assert Path(cli).samefile(binary / "lean-beam"), cli
        server = (binary / "lean-beam-mcp").resolve()
        servers[str(project.resolve())] = str(server)
        # SDK lookup can succeed even when a standalone command shadows the proxy.
        found = run(elan, ["which", "lean-beam-mcp"], project, standalone_env)
        launched = run("lean-beam-mcp", ["--version"], project, standalone_env)
        assert Path(found.strip()).samefile(server) and Path(launched.strip()).samefile(fake)
        # Model Antigravity's launch directory with a real proxy and a process override.
        pinned = run("lean-beam-mcp", ["--version"], plugin_dir, {**env, "ELAN_TOOLCHAIN": name})
        assert Path(pinned.strip()).samefile(server), pinned
    return servers


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clients", nargs="+", choices=["codex", "claude", "agy"])
    parser.add_argument("--elan", action="store_true",
                        help="check project selection through Elan with Codex and Claude Code")
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("this opt-in fixture uses POSIX executable scripts and process groups")
    names = args.clients or (["codex", "claude"] if args.elan else ["codex", "claude", "agy"])
    if args.elan and "agy" in names:
        parser.error("Antigravity launches the server outside the project directory")
    clients = {name: shutil.which(name) for name in names}
    if not all(clients.values()):
        parser.error(f"install the requested clients first: {clients}")
    with tempfile.TemporaryDirectory(prefix="beam-agent-plugin-") as tmp:
        base = Path(tmp)
        repo_pkg = base / "relocated repo"
        repo_pkg.mkdir()
        stage_tracked_package(repo_pkg)
        plugin_dir = repo_pkg / "plugins" / "lean-beam"
        expected_skill_dir = plugin_dir / "skills" / "lean-beam"
        home = base / "home"
        home.mkdir()
        binary = base / "bin"
        binary.mkdir()
        log = base / "launches.jsonl"
        fake = binary / "lean-beam-mcp"
        fake.write_text(f"#!{sys.executable}\n" + f"log = {str(log)!r}\n" + '''import json, os, sys
if sys.argv[1:] == ["--version"]:
    print(os.path.realpath(__file__))
    sys.exit(0)
with open(log, "a") as output:
    output.write(json.dumps({
        "cwd": os.getcwd(),
        "server": os.path.realpath(__file__),
        "elan_toolchain": os.environ.get("ELAN_TOOLCHAIN"),
        "elan_home": os.environ.get("ELAN_HOME"),
    }) + "\\n")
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
        servers = configure_elan_projects(projects, plugin_dir, fake, env) if args.elan else {}
        if "claude" in clients:
            # Claude Code 2.1.347 checks plugin stdio servers only in trusted folders.
            # Seed just these two projects in the disposable client home.
            config = home / ".claude" / ".claude.json"
            with config.open("x", encoding="utf-8") as out:
                json.dump({"projects": {
                    str(project.resolve()): {"hasTrustDialogAccepted": True}
                    for project in projects
                }}, out)
        expected = []
        for name, client in clients.items():
            assert client is not None
            print(run(client, ["--version"], home, env).strip())
            if name == "codex":
                run(client, ["plugin", "marketplace", "add", str(repo_pkg)], home, env)
                installed = json.loads(run(client, ["plugin", "add", "lean-beam@lean-beam",
                                                   "--json"], home, env))
                installed_dir = Path(installed["installedPath"]).resolve()
                assert_no_repo_baggage(installed_dir)
                assert_skill_tree_matches(expected_skill_dir, installed_dir / "skills" / "lean-beam")
                with (base / "codex-stderr.log").open("w") as stderr:
                    for project in projects:
                        # Start app-server outside the session project to confirm thread cwd is used.
                        codex_session(client, home, project, env, stderr)
                expected.extend(str(project.resolve()) for project in projects)
            elif name == "claude":
                run(client, ["plugin", "validate", "--strict", str(repo_pkg)], home, env)
                run(client, ["plugin", "validate", "--strict", str(plugin_dir)], home, env)
                claude_manifest = json.loads((plugin_dir / ".claude-plugin" / "plugin.json").read_text())
                validate_args = ["plugin", "validate", "--profile", "directory", str(plugin_dir)]
                if "icon" in claude_manifest:
                    validate_args.insert(2, "--strict")
                run(client, validate_args, home, env)
                installed_dir = install_and_upgrade_claude(client, home, env, repo_pkg)
                details = run(client, ["plugin", "details", "lean-beam"], home, env)
                assert "Skills (1)" in details and "MCP servers (1)" in details, details
                assert_no_repo_baggage(installed_dir)
                assert_skill_tree_matches(expected_skill_dir, installed_dir / "skills" / "lean-beam")
                for project in projects:
                    status = run(client, ["mcp", "list"], project, env)
                    assert "plugin:lean-beam:lean-beam" in status and "Connected" in status, status
                expected.extend(str(project.resolve()) for project in projects)
            else:
                run(client, ["plugin", "validate", str(plugin_dir), "--strict"], home, env)
                run(client, ["plugin", "install", str(plugin_dir)], home, env)
                plugins = json.loads(run(client, ["plugin", "list", "--json"], home, env))
                beam_plugins = [p for p in plugins if p.get("name") == "lean-beam"]
                assert len(beam_plugins) == 1, plugins
                plugin = beam_plugins[0]
                assert plugin.get("enabled") is True, plugin
                assert plugin.get("source") == "antigravity", plugin
                assert plugin.get("skills") == ["lean-beam"], plugin
                assert plugin.get("mcpServers") == ["lean-beam"], plugin
                installed_dir = Path(plugin["path"]).resolve()
                assert_no_repo_baggage(installed_dir)
                assert_skill_tree_matches(expected_skill_dir, installed_dir / "skills" / "lean-beam")
                with (base / "agy-stderr.log").open("w") as stderr:
                    for project in projects:
                        agy_session(client, project, env, stderr)
                # Antigravity launches plugin MCP servers from the installed plugin directory.
                expected.extend(str(installed_dir) for _ in projects)
        records = [json.loads(line) for line in log.read_text().splitlines()]
        launches = [entry["cwd"] for entry in records]
        assert sorted(launches) == sorted(expected), (launches, expected)
        for entry in records:
            if args.elan:
                assert entry["server"] == servers[entry["cwd"]], entry
            else:
                assert entry["elan_toolchain"] == env["ELAN_TOOLCHAIN"], entry
            assert entry["elan_home"] == env["ELAN_HOME"], entry
        check = "project SDK selection" if args.elan else "Elan environment forwarding"
        print(f"Passed: one skill and MCP server per client ({', '.join(clients)}); "
              f"{len(launches)} launches verified for {check}.")


if __name__ == "__main__":
    main()
