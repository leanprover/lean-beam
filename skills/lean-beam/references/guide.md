# Lean Beam

Use the same CLI invocation or connected MCP server that supplied this guide. For bundled CLI,
prefix commands with `elan run SELECTOR`. MCP owns its sessions. Never run `serve` for MCP.
Pass an explicit local workspace descriptor on workspace calls. Use only tools the server lists.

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
   lean-beam run-at Foo.lean VERSION 10 2 "omega" # or --stdin / --text-file / --profile
   lean-beam save MyPkg/Sub/Module.lean           # optional zero-build checkpoint (one module)
   ```
   MCP defaults to errors and save blockers. Pass `diagnostics: "all"` for warnings/info/hints.
3. Pass the latest `version` from `sync`, `update`, or `refresh`. Use `update` only to get a
   version without waiting for diagnostics. After a refresh, reopen, or restart, locate the
   goal again even if the version repeats. Across files, `save` the dependency, then `refresh`
   and `save` intermediate importers in dependency order before refreshing the target.
4. Other commands when needed: `goals before|after`, `todo` (code actions require an explicit
   range), `close-save`, `hover`, `signature-help`, `definition`, `references`, `document-symbols`,
   `workspace-symbols`, handles (`run-at-handle`, `run-with`, `run-with-linear`, `release`,
   `lean-beam-search`; handles are invalidated by same-document edits, close, or restart).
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

Use `lean-beam skill TOPIC` or call `beam_skill` with `{"topic":"TOPIC"}`. For sibling Markdown
links, use the filename without `.md` as the topic. Read `troubleshooting` for stalled calls,
`syncBarrierIncomplete`, or `saveTraceStale` before taking recovery steps.

- `workflow-details`, `lean-run-at-semantics`, `commit-speculative`, `mcts-search`, `profiling`
- `setup-and-recovery`, `anti-patterns`, `trust-and-validation`, `feedback`
