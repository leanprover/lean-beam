# Lean Beam

Keep using the CLI executable or connected MCP server that supplied this guide.
For bundled Beam, substitute the SDK's absolute `bin/lean-beam` path in every CLI example.
MCP owns its sessions. Never start `serve` for MCP. Use only tools the server lists.
Every workspace call needs an explicit descriptor. For example, call `lean_sync` with
`{"workspace":{"root":"/absolute/project"},"path":"Foo.lean"}`.

## Session (CLI only)

```bash
lean-beam serve                  # keep one owner running
lean-beam --root ROOT stop       # closes docs and stops owner
```

- Document commands attach to a live `serve` owner and never start one implicitly.
- Set `BEAM_SESSION_ROOT` to a writable directory in read-only or sandboxed trees.
- After Lake/toolchain/option changes, stop the owner, confirm `status` is `absent`, and restart
  `serve` (`refresh` does not reload workspace config).

## Inner Loop

Beam only reads saved `.lean` files and never edits them.

1. Edit and save the `.lean` file with your own tools.
2. Sync to get a document `version` and wait for diagnostics.
   ```bash
   lean-beam sync Foo.lean                        # add --diagnostics all for warnings/info
   lean-beam run-at Foo.lean VERSION 10 2 "omega" # or supply text via --stdin / --text-file
   lean-beam save MyPkg/Sub/Module.lean           # optional zero-build checkpoint (one module)
   ```
   For optional timing, use `lean-beam run-at Foo.lean VERSION 10 2 --profile -- "omega"`.
   MCP defaults to errors and save blockers. Pass `diagnostics: "all"` for warnings/info/hints.
3. Pass the latest `version` from `sync`, `update`, or `refresh`. Use `update` only to get a
   version without waiting for diagnostics. After a refresh, reopen, or restart, locate the
   goal again even if the version repeats. Across files, `save` the dependency, then `refresh`
   and `save` intermediate importers in dependency order before refreshing the target.
4. Use `goals before|after`, `todo` (code actions require a range), or `close-save` as needed.
   For navigation and speculative handles, see `workflow-details`. These require full MCP or CLI.
   Same-document edits, close, and restarts invalidate handles.
5. Do not call `stats`, `doctor`, or `open-files` during routine work; use only for failure triage.

## `run-at` Rules

`run-at` means "try this Lean text here", not "edit the file here".

- 0-based LSP coordinates (`line`, UTF-16 `character`); empty lines allow only char `0`.
- To replace a tactic, probe at its first char after indentation. At `sorry`, `_`, or `?x` (or a
  `todo` item's `run_at_position`), `run-at` starts from that goal.
- Isolated in elaboration state (safe in parallel), not an OS sandbox (Lean code may run IO).
  Returns no file diagnostics; edit and `sync` to commit.
- Command positions take one command; tactic positions take a tactic sequence (no leading `by`).
  The probe's first line is column `0`; align sibling tactics at column `0` (not the file's
  indentation) and preserve nested indentation for sub-blocks such as `have ... := by` (use `;`
  or `--stdin` for multiline). Tactic probes reject new local `let rec` (save and `sync` instead).

## Output, Cancellation & Stop Rules

- CLI document commands require exit 0 and `ok: true` in stdout JSON. Read `result`. Never parse
  stderr. For MCP, check for transport errors and require `isError` absent or false, then read
  `structuredContent`.
- For `run-at` and continuations, inspect `success`, `messages`, and any remaining `proof_state.goals`.
- For `sync` or `refresh`, inspect `diagnostics.items` and `readiness.save_ready` directly.
  For `save`, read both under `sync`. For `close-save`, read both under `saved.sync`.
- On failure, check CLI `error.data` or MCP `structuredContent.data` for recovery steps and
  committed receipts before retrying.
- Cancellation is soft: client exit does not prove backend settlement or undo a committed save.
- Before `lake build`, stop CLI owners / drop MCP workspaces, confirm cleanup, then recreate
  afterward. Prefer clean CI `lake build` over rebuilding after every checkpoint.
- `save_ready` can include `sorry` warnings and is not adversarial proof confirmation. When probes
  stop clarifying, change approach rather than retrying small variations.

## On demand

Use `lean-beam skill TOPIC` or call `beam_skill` with `{"topic":"TOPIC"}`. For sibling links,
use the filename without `.md` or the anchor. Links to `main` describe current upstream docs.
Read `troubleshooting` before recovering from stalls, `syncBarrierIncomplete`, or `saveTraceStale`.

- `workflow-details`, `lean-run-at-semantics`, `commit-speculative`, `mcts-search`, `profiling`
- `setup-and-recovery`, `anti-patterns`, `trust-and-validation`, `feedback`
