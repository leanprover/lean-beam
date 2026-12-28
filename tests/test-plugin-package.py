#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Validate plugins/lean-beam manifests, marketplaces, icon constraints, and skill contents."""

import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PLUGIN_ROOT = ROOT / "plugins" / "lean-beam"
PLUGIN_SKILL = PLUGIN_ROOT / "skills" / "lean-beam"


def project_version():
    text = (ROOT / "Beam" / "Version.lean").read_text(encoding="utf-8")
    match = re.search(r'def projectVersion\s*:\s*String\s*:=\s*\n\s*"([^"]+)"', text)
    assert match, "could not parse projectVersion from Beam/Version.lean"
    return match.group(1)


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def check_square_png(path):
    data = path.read_bytes()
    assert len(data) <= 2 * 1024 * 1024, f"{path} exceeds 2 MiB limit"
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"{path} is not a valid PNG file"
    assert data[12:16] == b"IHDR", f"{path} missing PNG IHDR chunk"
    width, height = struct.unpack(">II", data[16:24])
    assert width == height, f"{path} must be square, got {width}x{height}"
    assert 512 <= width <= 2048, f"{path} dimensions must be 512..2048 px, got {width}x{height}"


def parse_semver(value):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", value or "")
    assert match, f"expected X.Y.Z semver version, got {value!r}"
    return tuple(int(part) for part in match.groups())


def tracked_paths():
    raw = subprocess.check_output(["git", "-C", str(ROOT), "ls-files", "-z"])
    return {os.fsdecode(item) for item in raw.split(b"\0") if item}


def has_tracked_entry(tracked, prefix):
    return prefix in tracked or any(path.startswith(prefix + "/") for path in tracked)


def beam_server(client, config):
    servers = config.get("mcpServers")
    assert isinstance(servers, dict) and set(servers) == {"lean-beam"}, (
        f"{client} must register exactly one MCP server named lean-beam", servers
    )
    server = servers["lean-beam"]
    assert isinstance(server, dict) and server.get("command") == "lean-beam-mcp", (client, server)
    assert "cwd" not in server, (client, server)
    assert not server.get("args"), (client, server)
    return server


def main():
    runtime_version = project_version()
    runtime_semver = parse_semver(runtime_version)

    # Marketplaces must declare exactly one lean-beam plugin pointing at ./plugins/lean-beam.
    codex_mp = read_json(ROOT / ".agents" / "plugins" / "marketplace.json")
    assert codex_mp["name"] == "lean-beam", codex_mp
    assert len(codex_mp["plugins"]) == 1, codex_mp
    assert codex_mp["plugins"][0]["name"] == "lean-beam", codex_mp
    assert codex_mp["plugins"][0]["source"] == {"source": "local", "path": "./plugins/lean-beam"}, codex_mp

    claude_mp = read_json(ROOT / ".claude-plugin" / "marketplace.json")
    assert claude_mp["name"] == "lean-beam", claude_mp
    assert len(claude_mp["plugins"]) == 1, claude_mp
    assert claude_mp["plugins"][0]["name"] == "lean-beam", claude_mp
    assert claude_mp["plugins"][0]["source"] == "./plugins/lean-beam", claude_mp

    # Client plugin manifests must agree on name, valid semver (>= runtime version), and MCP config.
    codex = read_json(PLUGIN_ROOT / ".codex-plugin" / "plugin.json")
    claude = read_json(PLUGIN_ROOT / ".claude-plugin" / "plugin.json")
    agy = read_json(PLUGIN_ROOT / ".antigravity-plugin" / "plugin.json")
    agy_mcp = read_json(PLUGIN_ROOT / "mcp_config.json")

    versions = set()
    for label, manifest in (("codex", codex), ("claude", claude), ("agy", agy)):
        assert manifest.get("name") == "lean-beam", (label, manifest)
        ver = manifest.get("version")
        assert parse_semver(ver) >= runtime_semver, (label, ver, runtime_version)
        versions.add(ver)
        assert manifest.get("description"), (label, manifest)
    assert len(versions) == 1, f"plugin manifests disagree on version: {versions}"
    plugin_version = next(iter(versions))

    codex_server = beam_server("codex", codex)
    assert codex.get("skills") == "./skills/", codex
    assert codex_server.get("env_vars") == ["ELAN_TOOLCHAIN", "ELAN_HOME"], codex
    assert codex_server.get("supports_parallel_tool_calls") is True, codex

    claude_server = beam_server("claude", claude)
    assert claude_server.get("type") == "stdio", claude
    assert "supports_parallel_tool_calls" not in claude_server, claude

    agy_server = beam_server("agy", agy_mcp)
    assert agy.get("displayName") == "Lean Beam", agy
    assert agy.get("suggestedPrompts"), agy
    assert "supports_parallel_tool_calls" not in agy_server, agy_mcp

    # Keep the tracked repository root and plugin directory clean without failing on untracked
    # local tool state (such as a sandboxed Claude Code placeholder .mcp.json).
    tracked = tracked_paths()
    for forbidden_root in (".mcp.json", "mcp_config.json", ".codex-plugin", ".antigravity-plugin"):
        assert not has_tracked_entry(tracked, forbidden_root), (
            f"unexpected tracked repo-root file/dir: {forbidden_root}"
        )
    assert ".claude-plugin/plugin.json" not in tracked, "plugin.json belongs under plugins/lean-beam/"

    for forbidden_plugin in ("AGENTS.md", "CLAUDE.md", "lean-toolchain", ".mcp.json", ".lake", ".beam"):
        rel = f"plugins/lean-beam/{forbidden_plugin}"
        assert not has_tracked_entry(tracked, rel), f"unexpected tracked file in plugin: {rel}"

    # The same small directory ships through plugins and standalone client installs.
    assert not has_tracked_entry(tracked, "skills/lean-beam"), "duplicate standalone skill"
    prefix = PLUGIN_SKILL.relative_to(ROOT).as_posix() + "/"
    expected = {"SKILL.md", "agents/openai.yaml"}
    packaged = {name.removeprefix(prefix) for name in tracked if name.startswith(prefix)}
    assert packaged == expected, packaged
    files = {path.relative_to(PLUGIN_SKILL).as_posix() for path in PLUGIN_SKILL.rglob("*")
             if path.is_file() or path.is_symlink()}
    assert files == expected, files
    for name in files:
        path = PLUGIN_SKILL / name
        assert not path.is_symlink() and path.read_bytes().strip(), path
    skill = (PLUGIN_SKILL / "SKILL.md").read_text(encoding="utf-8")
    assert "beam_skill" in skill and "lean-beam skill" in skill and "references/" not in skill
    assert (PLUGIN_ROOT / "LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes(), (
        "plugins/lean-beam/LICENSE is out of sync with LICENSE"
    )

    readme = (PLUGIN_ROOT / "README.md").read_text(encoding="utf-8")
    assert "/plugin install lean-beam --marketplace leanprover/lean-beam" in readme, "missing Claude one-step install"
    assert "agy plugin install https://github.com/leanprover/lean-beam/tree/main/plugins/lean-beam" in readme
    assert "codex plugin add lean-beam@lean-beam" in readme

    # Validate icon/logo assets whenever declared.
    if "icon" in claude:
        check_square_png(PLUGIN_ROOT / claude["icon"])
    if "logo" in agy:
        logo_path = PLUGIN_ROOT / agy["logo"]
        assert logo_path.is_file(), f"missing logo: {logo_path}"
        if logo_path.suffix.lower() == ".png":
            check_square_png(logo_path)

    print(f"Agent plugin package verified (version {plugin_version}, {len(files)} skill files).")


if __name__ == "__main__":
    try:
        main()
    except AssertionError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
