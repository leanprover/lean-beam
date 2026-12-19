---
name: lean-beam
description: Work on Lean projects with Beam via MCP or CLI for diagnostics, speculative checks, and module checkpoints.
---

# Lean Beam

Read the guide from your trusted Beam installation before editing or starting a session.
Read it again when switching servers, toolchains, or executables. No agent restart is needed.

- Connected MCP — call `beam_skill` with `{}` and read `markdown`. Read the profiling topic with
  `{"topic":"profiling"}`. Use only listed tools. MCP owns its sessions. Never start `serve`.
- CLI — run `lean-beam skill` from the project and read stdout on success. For bundled Beam,
  use `elan run SELECTOR lean-beam skill` with the project's toolchain selector. Keep that
  prefix for every command. Use `skill --list` or `skill profiling` without a session.

## If the guide is unavailable

- MCP error `-32024` means busy. Wait for capacity and retry only the rejected request.
  Failed discovery leaves tool availability unknown. Never duplicate pending work.
- If a successful `tools/list` omits `beam_skill`, call `beam_version` on that server. If the
  CLI reports an unknown `skill` command, run `lean-beam version` with the same selector.
- Use the reported source commit to find `skills/lean-beam/SKILL.md` and its references
  in a trusted copy of that revision. If you cannot verify the match or those instructions
  lead back here, stop and report the gap. Never substitute another CLI or rely on the
  version number alone.
