---
name: lean-beam
description: Work on Lean projects with Beam via MCP or CLI for diagnostics, speculative checks, and module checkpoints.
---

# Lean Beam

Read the guide from your trusted Beam installation before editing or starting a session.
Fetch it again after changing servers, toolchains, or executables. Reading it needs no restart.

- Connected MCP — call `beam_skill` with `{}` and read `markdown`. Read the profiling topic with
  `{"topic":"profiling"}`. Use only listed tools. MCP owns its sessions. Never start `serve`.
- CLI — run `lean-beam skill` and read stdout on success. For bundled Beam, get the SDK path
  with `elan run SELECTOR lean --print-prefix` and use its `bin/lean-beam` for every command.
  If that executable is missing, report it. Use `skill --list` or `skill profiling` without a session.

## If the guide is unavailable

- MCP error `-32024` means busy. Wait for capacity and retry only the rejected request.
  Failed discovery leaves tool availability unknown. Never duplicate pending work.
- If a successful `tools/list` omits `beam_skill`, check `beam_version` on that server. If the CLI
  rejects `skill` as unknown, check `lean-beam version` on the same executable.
  Report the missing guide. Ask the operator to check for stale installs and upgrade Beam.
  Reconnect after replacing the server. Never switch installations or guess from a version number.
