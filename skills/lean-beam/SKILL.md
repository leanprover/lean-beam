---
name: lean-beam
description: Work on Lean projects with Beam via MCP or CLI for diagnostics, speculative checks, and module checkpoints.
---

# Lean Beam

Read the guide from the trusted Beam installation you will use. Do this before starting a
session or editing files, and again when changing servers, toolchains, or executables.

1. If a Beam MCP server is connected, call `beam_skill` with `{}`. Read the returned `markdown`
   and use only the tools this server exposes. Use `{"topic":"profiling"}` for profiling.
   MCP owns its sessions. Do not start a CLI owner for MCP.
2. For CLI work, run `lean-beam skill` from the project. With Beam bundled in Lean, use
   `elan run SELECTOR lean-beam skill` with the project's Lean toolchain selector. Keep that
   same invocation for every command. Read stdout on success. Use `skill --list` to list
   topics and `skill profiling` to read one. No running session is needed for these commands.
3. If the selected interface lacks the guide, report which command or tool is missing. Use
   documented guidance for that exact build or ask before changing installations. Never infer
   compatibility from a version number, a different executable, or a cached skill.

Read topic links through the same interface. No agent restart is needed to read returned text.
