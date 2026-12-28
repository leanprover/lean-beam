---
name: lean-beam
description: Work on Lean projects with Beam via MCP or CLI for diagnostics, speculative checks, and module checkpoints.
---

# Lean Beam

Read the guide from your trusted Beam installation before editing or starting a session.
Fetch it again after changing servers, toolchains, or executables. Reading it needs no restart.

## Connected MCP

Call `beam_skill` with `{}` and read `markdown`. Read the profiling topic with
`{"topic":"profiling"}`. Use only listed tools. MCP owns its sessions. Never start `serve`.

## CLI

1. Use the CLI the user selected. For standalone Beam, use the configured wrapper. For a fixed
   SDK, use its `bin/lean-beam`. Otherwise check `command -v lean-beam` from the project root.
   Use a standalone wrapper or direct SDK executable found there without consulting Elan.
2. For an Elan proxy (normally in `~/.elan/bin`) or no command on `PATH`, run
   `elan which lean-beam` from the project root. Elan may download a missing SDK. If the
   selected SDK disagrees with `lean-toolchain`, check `ELAN_TOOLCHAIN` and directory overrides.
   Stop and report failed lookup or an unresolved mismatch. Leave project pins unchanged.
3. Run `lean-beam skill` using the selected absolute path. Read stdout only on success.
   Keep that path for every session command. Use `skill --list` or `skill profiling`
   without a session.

## If the guide is unavailable

- MCP error `-32024` means busy. Wait for capacity and retry only the rejected request.
  Failed discovery leaves tool availability unknown. Never duplicate pending work.
- If a successful `tools/list` omits `beam_skill`, check `beam_version` on that server. If the CLI
  rejects `skill` as unknown, check `lean-beam version` on the same executable.
  Stop Beam work and report the missing guide. Ask the operator to check the selected SDK
  or standalone install and follow [setup and recovery](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md#read-the-guide-from-beam).
  Never switch installations on failure or guess from a version number.
