---
name: lean-beam
description: Work on Lean projects with Beam via MCP or CLI for diagnostics, speculative checks, and module checkpoints.
---

# Lean Beam

Read the guide from your trusted Beam installation before editing or starting a session.
Fetch it again after changing servers, toolchains, or executables. Reading it needs no restart.

- Connected MCP — call `beam_skill` with `{}` and read `markdown`. Read the profiling topic with
  `{"topic":"profiling"}`. Use only listed tools. MCP owns its sessions. Never start `serve`.
- Bundled CLI — from the project root, run `elan which lean-beam`. If it fails, stop and
  report the error. Use the returned absolute path for `skill` and every session command.
  For an explicitly pinned SDK, use its `bin/lean-beam` directly.
- Standalone CLI — use the selected installation's `lean-beam skill`. For either CLI, read
  stdout only on success. Use `skill --list` or `skill profiling` without a session.

## If the guide is unavailable

- MCP error `-32024` means busy. Wait for capacity and retry only the rejected request.
  Failed discovery leaves tool availability unknown. Never duplicate pending work.
- If a successful `tools/list` omits `beam_skill`, check `beam_version` on that server. If the CLI
  rejects `skill` as unknown, check `lean-beam version` on the same executable.
  Stop Beam work and report the missing guide. Ask the operator to check the selected SDK
  or standalone install and follow [setup and recovery](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md#read-the-guide-from-beam).
  Never switch installations or guess from a version number.
