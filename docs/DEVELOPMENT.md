# Development

This repository is AI-first in practice, but the local workflow should work for both humans and AI
agents.

The primary product entry point is `lean-beam`. The local development harness is for maintainers and
contributors.

## Current Priorities

Current maintainer priorities are:

- keep README human-facing and release-ready
- keep maintainer and agent workflow guidance out of README
- make the harness work well for both humans and AI agents without turning it into public product
  surface
- prefer small targeted fixes over broad refactors unless a release-facing doc or workflow problem
  demands the larger change

## Entry Points

- human user of the project: [README.md](../README.md)
- human contributor: [CONTRIBUTING.md](../CONTRIBUTING.md)
- maintainer using local harness workflows: this document
- AI agent working inside the repo: [AGENTS.md](../AGENTS.md) plus the relevant installed skill doc

If the question is "how do I use the product?", do not start here.
If the question is "how do I work on the repo safely and efficiently?", start here.

## Code Organization

- `Beam.LSP`: Lean LSP server plugin code, including the `$/lean/runAt` request for speculative
  execution at saved document positions.
- `Beam`: shared broker, CLI, and MCP layer over Lean LSP plus Beam-specific extensions.
- `skills`: installed workflow guidance for supported agent clients built around `lean-beam`.
- `tests`: scenario-DSL coverage for LSP-level behavior, concurrent stress coverage, broker and
  wrapper regression suites, and install/runtime validation.

Document acceptance owns the private construction of `DocState` and `DocumentBasis`; the LSP
version is a projection of the accepted basis. Other modules use document transitions rather
than constructing or rewriting document records.

Pending document requests and saves carry an internal `DocumentRef` that captures the owning
runtime, backend session, URI, and accepted basis together. Completion operations use that
runtime and validate ownership under its state lock before changing current state. A reference
does not prevent replacement or keep a document open. Committed checkpoint evidence survives
refused finalization; see [the save contract](SYNC_AND_DIAGNOSTICS.md).
These internal references have no public encoding and do not change numeric version arguments.

## Local Workflow

Start from the repo root and prefer dedicated worktrees for new tasks:

```bash
./scripts/codex-harness.sh session start <task-id>
```

That keeps new work off the primary checkout and matches the repository's default agent workflow
for both Codex and Claude Code. By default, the harness uses `.codex-worktrees/lean-beam` inside the
repo rather than `/tmp` or a home-global worktree root.

Harness behavior that agents and humans can rely on:

- a new task branch starts from a freshly fetched `origin/main`, not from the local `main`; pass an
  explicit base ref as the last argument to start elsewhere. If the fetch fails, for example in a
  sandbox without network access, the harness uses the last fetched `origin/main` and names its
  commit on stderr. Remote commands never wait on terminal prompts, and unless `GIT_SSH_COMMAND`,
  `GIT_SSH`, or `core.sshCommand` is set, ssh runs with `BatchMode` and a 15-second connect timeout.
- task branches do not track their base, so a plain `git push` cannot target `main`
- tasks always live under the primary checkout's `.codex-worktrees/lean-beam`, also when the harness
  runs from a task worktree
- tracked edits in the primary checkout block new tasks but not `--resume`
- an existing task worktree or task branch is refused unless `--resume` is passed:
  `./scripts/codex-harness.sh session start --resume <task-id>`
- `./scripts/codex-harness.sh worktree drop <task-id>` deletes a task branch only when every commit is
  on a branch that `origin` has right now (asked with `git ls-remote`, so local remote-tracking refs
  are neither trusted nor changed), or when merging the branch into a freshly fetched `origin/main`
  would change nothing, as after a squash merge (Git 2.38 or newer). Otherwise it refuses, for
  example once `main` has changed lines next to a squash merge, and `--force` deletes the branch
  anyway. Uncommitted or untracked changes always block `drop`; ignored files such as `.lake` and
  `.beam` are deleted with the worktree.
- stdout carries the worktree path (after the session summary for `session start`); errors and
  warnings go to stderr

Important local scripts:

- `scripts/codex-harness.sh`: start and manage dedicated task worktrees
- `scripts/codex-session-start.sh`: lower-level helper used by the harness
- `scripts/validate-defensive.sh`: slower guarded validation in a cloned `/tmp` sandbox
- `scripts/lean-beam`: installed wrapper entry point

Preferred maintainer entrypoints:

- new Codex task: `./scripts/codex-harness.sh session start <task-id>`
- risky wrapper/install validation: `bash scripts/validate-defensive.sh`
- public workflow checks: `lean-beam` and the skill docs
- sandboxed repeated wrapper probes: `lean-beam serve`, then interrupt that foreground
  process when the probe loop is finished
- contributor process questions: [CONTRIBUTING.md](../CONTRIBUTING.md)

## Executable Linking And Runtime Libraries

The three product executables, `beam-cli`, `beam-daemon`, and `lean-beam-mcp`, use Lake's
`moreLinkLibs` and `Dynlib` interfaces. The `beamSharedRuntime` target in
[lakefile.lean](../lakefile.lean) derives Lake's shared library and its complete dependency graph
from `LakeInstall.ofLean`, including Lean's split-library stubs. On Windows, `supportInterpreter`
selects Lake's shared Lean linker flags, so the CLI enables it there too.

Here the Lean SDK is the selected Lean installation, including Lean, Lake, and their libraries.
The target stages these prebuilt inputs beside its outputs. Each changed library is published
by atomic rename; unchanged libraries keep their existing files. The `beamSharedRuntimeFiles`
Lake script supplies the exact staged dependency list to installation construction, avoiding a
second hard-coded library list or directory scan.

Unix executables use a relative `../lib/lean` loader path; Windows loads DLLs beside each
executable. Build outputs under `.lake/build` and `.lake/toolchain-build` are staging layouts.
Published command and plugin locations follow the two
[installation paths](SETUP.md) and their
[runtime layouts](TOOLCHAIN_BUNDLING.md#installation-records-and-runtime-libraries).

Report executable file sizes separately from shared-library and complete installation sizes.
Bundled Lean distributions reuse the containing SDK's libraries. Checkout installations carry
libraries for their frontends and each selected target, which may use different Lean compilers;
include those files when reporting installation size.

## Human And AI Roles

- README is for humans who want to understand and use the project
- [docs/SETUP.md](SETUP.md) is the canonical user path for install, supported toolchains, first CLI
  use, MCP setup, installer locations, and offline notes
- [docs/MAINTENANCE.md](MAINTENANCE.md) owns upgrade, toolchain-change, session-recovery, and
  pruning procedures for existing installations
- [docs/TOOLCHAIN_BUNDLING.md](TOOLCHAIN_BUNDLING.md) owns the release-builder commands, packaged
  layouts, and installation record contract
- [docs/STATUS.md](STATUS.md) is the public beta scope, limitation, and direction summary
- [docs/MCP.md](MCP.md) owns MCP implementation, protocol, tool-list, and conformance notes
- [docs/SYNC_AND_DIAGNOSTICS.md](SYNC_AND_DIAGNOSTICS.md) owns the exact sync, refresh, save,
  progress, diagnostics, readiness, and stale-version contract
- [docs/COMPATIBILITY.md](COMPATIBILITY.md),
  [validated-lean-toolchains](../validated-lean-toolchains), and
  [compatible-lean-release-lines](../compatible-lean-release-lines) own compatibility targets
- skills document the installed workflow surface that agents should follow
- `AGENTS.md` carries repo-specific agent instructions
- this document is for maintainers working locally, whether the operator is a human or an AI; do not
  use it as a second source of truth for user-visible setup, status, or protocol behavior
- the Codex harness scripts are maintainer tools, not public product surface

## Change Discipline

- prefer the wrapper over raw LSP when the task fits
- if a subtle behavior changes, add or update a regression test first
- keep destructive cleanup scoped to owned temp or worktree paths
- if Lean reports stale or rebuild trouble unexpectedly, stop and surface it explicitly

## Transactional I/O

Use `Beam.Transaction.run` to execute an operation with prepared rollback and commit-cleanup
actions. It attempts every recovery action in reverse order and retains typed errors with their
action indices. A failed operation retains both its original error and any rollback errors. A
committed operation stays committed when cleanup fails; its cleanup errors are returned separately.
There is no unconditional cleanup after rollback, because failed recovery may need its backups.

The caller owns isolation, the cancellation boundary, and the beforeimages needed for recovery.
Rollback must be valid even if the operation changed nothing or completed only part of its work.
Acquisition can use the same helper with a separate rollback plan. The helper does not provide
process-crash recovery or make multiple filesystem changes atomically visible.

The broker owns canonical checkpoint publication and recovery. Workers serialize into the
broker's unique private destinations; failed preparation may leave a partial private family.
See the [publication implementation](CLOSE_SAVE_MODEL.md#publication-implementation) for ownership,
cleanup, and cancellation boundaries.

## Common Code Smells

- do not stringify typed errors or responses and later parse the rendered exception text to recover
  control flow; keep `Response`, `BrokerFailure`, or structured error data typed across
  async/pending boundaries, and stringify only at transport, CLI, or diagnostic display edges
- do not add useless backward compatibility support; this pre-stable project has no legacy users, so
  remove obsolete aliases, inferred envelope shapes, and compatibility branches unless they support
  an explicitly listed Lean/tooling version or another target named in
  [Compatibility Policy](COMPATIBILITY.md)

## Compatibility Policy

The compatibility policy is [docs/COMPATIBILITY.md](COMPATIBILITY.md). Development changes that add
shims, aliases, permissive decoders, or deprecated fields should name the concrete target there.

## Lean LSP Request Families

[Beam/LSP/Plugin.lean](../Beam/LSP/Plugin.lean) should stay a thin registration module. Each
request family owns its method constants, JSON payload types, handler, and request-local helpers:

- [Beam/LSP/RunAt.lean](../Beam/LSP/RunAt.lean): `$/lean/runAt`, `$/lean/runWith`, and
  `$/lean/releaseHandle`; handle state lives under
  [Beam/LSP/RunAt](../Beam/LSP/RunAt)
- [Beam/LSP/Goals.lean](../Beam/LSP/Goals.lean): `$/lean/goalsAfter` and `$/lean/goalsPrev`
- [Beam/LSP/Todo.lean](../Beam/LSP/Todo.lean): `$/lean/todo`
- [Beam/LSP/Save.lean](../Beam/LSP/Save.lean): save-readiness helpers and artifact requests
- [Beam/LSP/DiagnosticsBarrier.lean](../Beam/LSP/DiagnosticsBarrier.lean): broker-only diagnostics
  barrier handler returning direct imports from Lean's accepted header snapshot and Lean-side
  save-readiness metadata; the broker decodes the matching small JSON contract without importing
  this handler module

Use `Beam.LSP.Lib.*` only for helpers shared across multiple families, such as request hygiene,
proof-state projection, unfilled-placeholder lookup, diagnostics compatibility, and native shared-library naming. Keep
feature-specific mutable state in the owning family.

## Daemon Runtime Safety

The Beam daemon embeds Lean and Lake as libraries. Daemon/importable broker code must treat
process-wide exits as fatal bugs, not as ordinary control flow.

Do not call Lean/Lake APIs from daemon paths when they may call `IO.Process.exit`, `IO.exit`, or an
equivalent process-wide exit. Known hazards include Lake `runBuild` with `noBuild := true`, which is
CLI-oriented and can exit with Lake's no-build status, and `Lake.loadWorkspace` with
`updateToolchain := true`, which can request a Lake restart by exiting the current process. In daemon
code, use exception-returning checks such as `Workspace.checkNoBuild` for preflight decisions, run
follow-up trace computation without `noBuild`, and set `updateToolchain := false` on broker-side
`LoadConfig` literals.

The cheap regression guard is [scripts/check-daemon-safety.sh](../scripts/check-daemon-safety.sh).
It is intentionally conservative and should be updated when a new daemon-safe wrapper around an
exit-capable Lean/Lake API is introduced.

Save dispatch currently holds the runtime-wide state lock across the accepted-document comparison,
Lake trace invalidation, and backend request write. Trace invalidation performs filesystem I/O, so
include this path when reducing shared-lock work alongside workspace loading
([#308](https://github.com/leanprover/lean-beam/pull/308)). Moving invalidation outside the lock alone
would allow document replacement between validation and dispatch; a narrower lock or ordered
delivery mechanism must preserve that ordering. See the `before-dispatch` case in
[the save-finalization regression](../tests/test-save-finalization.py).

The broker has no default workspace. Every workspace-bound broker request names a workspace or
carries a continuation handle that names one, and daemon startup receives its initial workspace id
explicitly through `--workspace-id`. The public CLI still manages one daemon per project, but that
policy stays in `Beam.Cli`: its request adapter supplies a CLI-owned private identifier. That value
is an implementation detail, not part of the broker protocol. Ordinary requests do not repeat the
workspace root; the root belongs to workspace initialization, and the selected workspace is the
single source of routing truth. Broker stats and open-document
requests without an id remain process-wide; stats report `uptimeMs` and the `workspaces` map. Every
broker request except `cancel` and `shutdown` is tracked even when it has no client request id;
anonymous requests use an internal admission token so disconnect cancellation cannot affect a later
request. Wrapper requests carry a generated request id so each one can be cancelled by its exact
admission handle. The CLI scopes those requests before sending them.
`Beam.Broker.Op.workspaceScope` is the shared operation classification; CLI and test adapters should
use it instead of maintaining their own operation lists.

Workspace teardown must not wait for backend shutdown while holding `ServerRuntime.state`: reset,
drop, and runtime close detach backend sessions and commit the new workspace state atomically, then
wait for or terminate the detached processes after releasing the mutex. This keeps teardown of one
workspace from blocking state access for every other workspace. If cleanup throws, a reset's new
workspace ownership or a drop's removal remains committed; the error does not roll back the
transition. Request-time cleanup follows the same detach-then-clean-up pattern and remains fenced
to the request's workspace generation. Starting a replacement backend session may still perform
process I/O while holding the mutex.

Each workspace owns at most one Lean session. A reset or drop carries an optional detached session;
broker-wide close follows the [shared runtime teardown contract](#broker-server-boundaries).
Cancellation collects only present sessions selected by the request's workspace scope and matches
pending work by its exact admission identity.

Accepted document state retains compact UTF-16 line bounds. Each `FileSnapshot` defers deriving
them from its normalized source until a new revision is accepted; unchanged and superseded reads
reuse the tracked bounds. Standard Lean position queries validate those bounds
after checking the requested version, before dispatching the original LSP method. Superseded source
reads preserve the newer accepted bounds; validation does not retain another source/FileMap copy.
Beam's LSP request families share the same pure bounds check.

## MCP Projection Changes

MCP work should go through the shared Lean operation layer in
[Beam/Lean/Operation.lean](../Beam/Lean/Operation.lean) and the typed projection in
[Beam/Mcp/Projection.lean](../Beam/Mcp/Projection.lean). `Beam.Lean.Operation` owns curated
operations, typed inputs, broker adapters, descriptions, and base schemas. The MCP projection adds
its required workspace descriptor and normalizes result names.

The local descriptor lives in
[Beam/Workspace/Protocol.lean](../Beam/Workspace/Protocol.lean). Every workspace-bound request must
carry `{"workspace":{"root":"/absolute/project"}}`. Resolve it through
[Beam/Lean/Workspace.lean](../Beam/Lean/Workspace.lean), canonicalize it before deriving the private
broker cache key, and never store a current/default workspace in MCP protocol state. MCP server
state owns only the optional shared `ServerRuntime`; workspace membership and canonical roots remain
broker-owned and must be observed through typed broker queries rather than a transport-side mirror.
`ServerState` also owns the runtime-control mutex used by every transport and direct request entry
point. Runtime creation, workspace eviction, and close are serialized there; close first transfers
the runtime out of `ServerState`, then drains it while preventing a competing creation.
In-process MCP lifecycle calls use the broker's typed `initWorkspaceWithConfig` and `dropWorkspace`
results directly; do not route them through broker JSON dispatch and decode them back into the same
types.

CLI and MCP share semantic dispatch, not transport coordination. A daemon accepts one broker request
per socket connection, so the connection itself supplies response routing and disconnect lifetime.
MCP multiplexes requests over one stdio stream, so `Beam.Mcp.StdioServer` must own exact JSON-RPC ID
routing, serialized output, client cancellation, and workspace-control barriers. Both paths converge
on `ServerRuntime.dispatchRequestWithHandle`, whose admission handle is the shared cancellation and
drain boundary. `ServerRuntime` remains transport-agnostic; the daemon's private transport context
owns its endpoint, listener, and stop state. Keep the two ingress coordinators separate unless a
future transport has the same wire-level ownership rules; do not duplicate semantic operation
dispatch above that boundary.

The executable path is split into importable modules:

- [Beam/Mcp/Protocol.lean](../Beam/Mcp/Protocol.lean): current MCP JSON-RPC helpers
- [Beam/Mcp/Reporting.lean](../Beam/Mcp/Reporting.lean): runtime-free logging policy and raw-text projection data shared by execution and delivery
- [Beam/Mcp/Options.lean](../Beam/Mcp/Options.lean): executable options and usage
- [Beam/Mcp/Application.lean](../Beam/Mcp/Application.lean): installation-owned runtime admission
- [Beam/Mcp/Server.lean](../Beam/Mcp/Server.lean): descriptor resolution, lazy runtime dispatch, and
  the synchronous protocol-test seam
- [Beam/Mcp/StdioServer.lean](../Beam/Mcp/StdioServer.lean): permanent stdin reader, concurrent
  request coordination, cancellation, cache-control barriers, and shutdown
- [Beam/Mcp/StdioOutput.lean](../Beam/Mcp/StdioOutput.lean): bounded output reservations,
  notification buffering, and the sole stdout writer
- [Beam/Mcp/ServerMain.lean](../Beam/Mcp/ServerMain.lean): executable entry point

The [MCP transport contract](MCP_TRANSPORT_CONTRACT.md) defines execution, delivery, cancellation,
and shutdown ownership, including bounded delivery of raw Lake helper output.

Installed and relocated native executable checks use the external `McpClient` in
`tests/test-mcp-stdio.py`, via `tests/lib/installed-mcp-smoke.py`. Keep client conversation and
integration-test process supervision outside the server executable.

Keep these stdio invariants explicit:

- one dedicated input task reads stdin; one transport writer owns every stdout message
- admitted workers, notifications, and broker cleanup never wait for stdout capacity; only full
  rejection-reserve saturation pauses input, delaying later cancellation and EOF observation
- the server emits no JSON-RPC requests to clients
- request IDs preserve their string-versus-integer kind and their string or numeric value
- ordinary calls may overlap; cache eviction globally fences earlier execution and cleanup, and
  later broker work waits for that eviction's execution and cleanup; neither fence waits for stdout
- execution completion releases broker resources and execution admission independently of delivery;
  pending output is bounded by byte budgets and does not retain a dedicated waiting thread
- observed EOF closes admission and starts backend teardown before joining execution; an unread
  response cannot hold backend resources alive
- queued evictions may be cancelled; started evictions retain a truthful terminal outcome
- terminal acceptance and exact ID retirement share the cancellation cutoff; late publishers and
  completions cannot affect another generation that reuses the same external request ID
- once a request is registered, setup must either transfer it to a worker or complete it terminally
- cancelled execution retains its small terminal reservation until cleanup finishes; oversize/storage
  failures return per-request errors, diagnostics report omissions, and progress remains replaceable
- admission overload returns busy before execution; the separate rejection reserve backpressures input
  only when full, without holding coordinator locks
- ordinary tool calls bind cancellation to the exact broker admission handle
- nested state locks flow routing → request → output; no physical output or broker cleanup runs
  under these locks, and detached workspace cleanup runs outside the MCP runtime mutex
- JSON-RPC envelopes and current-method parameter objects reject undeclared fields; protocol
  extensions belong in `_meta` or in a deliberately versioned schema change

Both application adapters obtain `Beam.Runtime.Description` through exact local installation
membership lookup. The owner retains the description while execution receives only admitted paths.
Creation and reuse never provision targets. Reuse checks the retained binding before dispatch;
drop clears it without resolving the current installation.
Clients supply descriptors, not raw commands or plugin paths.

When adding an MCP-facing operation:

1. Add or reuse a `Beam.Lean.Operation` with a typed input, broker adapter, description, and closed
   schema.
2. Project it through `Beam.Mcp.Projection` and classify its Beam-managed effects explicitly in
   `ToolName.annotations`, retaining the conservative protocol defaults when uncertain. Do not
   expose raw LSP or generic broker escape hatches.
3. Add CLI projection work separately when the operation also belongs on the CLI.
4. Require the descriptor in the generated MCP schema. Pass only the canonical private key to the
   broker. Do not add init/select/list tools or restore startup-root or Roots fallback.
5. Normalize agent-facing output, including `next_handle`, `proof_state`, and the canonical workspace
   descriptor. Keep errors typed until the transport edge.
6. Treat `lean_drop_workspace` only as idempotent cache eviction. It invalidates that runtime's
   handles; the next descriptor-bound call recreates it lazily. Preserve the canonical descriptor
   recovery path when the project directory or its Lean/Lake markers no longer resolve. Reconcile
   cached membership with the broker even when detached-session cleanup throws after committing
   removal; propagate the original cleanup error without restoring stale membership. The broker
   owns workspace membership; MCP caches the admitted runtime description and an instance token
   used to reject requests racing a drop/recreate.
7. Update projection, protocol, and real stdio coverage, including missing/relative descriptors,
   canonical aliases, multi-root isolation, cross-workspace handles, and eviction/recreation.
8. Run the projection/protocol builds and executables, the concurrent stdio scenario,
   `git diff --check`, and `bash tests/test-beam-fast.sh`.

Broker `Request` values use a small routing/correlation envelope around a tagged `RequestPayload`.
The explicit codec keeps the daemon wire format flat: `op` selects the payload decoder, required
operation fields decode directly to non-optional fields, and unrelated fields are rejected. Add new
fields to only their owning payload variant and its codec. Keep `Request.validateFields` at the JSON
decoder and direct dispatch boundaries for common-envelope routing invariants. The broker protocol's
`.cancel` operation is workspace-scoped and is identified by that workspace plus `cancelRequestId`;
the CLI wrapper adapter injects its fixed workspace and does not let callers select one.

Broker `Response` and `StreamMessage` values are tagged unions internally. Their explicit JSON
codecs retain the public `ok` and `kind` discriminants while preventing mismatched payloads from
being constructed after decoding; consume stream messages with exhaustive pattern matching rather
than rebuilding optional payload views. Every stream variant uses the same wire `payload` field;
the `kind` discriminant selects its typed decoder. `StreamMessage` owns `clientRequestId` uniformly
for progress, diagnostic, and terminal response variants; semantic `Response` values do not own
transport identity. CLI output may decorate a printed response with a caller-visible request ID only
at that presentation edge. Internal request and pending error channels carry `ResponseFailure`,
never the full response sum; `Response.errorResult` carries that exact failure when a request is
completed. Use the closed `BrokerFailure` code set for failures generated by Beam itself; use
`ResponseFailure` when preserving an exact typed backend error and response metadata.
`Operation.toBrokerRequest` validates every operation input
against its closed `Operation.inputSchema` before typed decoding. Keep sync/refresh and
save/close-save operation inputs separate: only sync-like inputs may carry final diagnostic replay
control. Likewise, keep redundant wire observations derived internally: diagnostic `total` is the
severity sum, save `path` and `version` come from its nested sync result, and a decoded close-save
result is always closed.

### Internal Broker Stream Contract

The daemon transport is a private implementation boundary. A completed delivery consists of zero or
more `fileProgress`, `diagnostic`, and `workspaceOutput` messages followed by one terminal `response`.
At most one terminal response is sent per request, and no request messages follow it. An uncertain
partial write requires abandoning the connection, and daemon shutdown can interrupt a pending reply.
Either case may leave the caller without a response; connection closure does not establish operation
completion. Every variant uses the same
`kind`, `payload`, and optional `clientRequestId` envelope, while the semantic response payload never
owns transport correlation.
The terminal response carries the latest progress observation available when it was constructed,
which may be newer than the last live progress event. Keep these invariants exhaustive in
`Beam.Broker.StreamMessage` and encode their exact wire behavior in `StreamContractTest`; do not
promote this stream to an installed client API.

`workspaceOutput` carries a stdout/stderr source, 1–8192 UTF-8 bytes of text, and an `omittedBefore`
flag. The receiving buffer preserves that flag across splitting and later eviction. One request
shares a 256 KiB/256-record buffer across all its Lake helpers. Retiring a helper preserves its
accepted text. Normal execution completion seals the buffer and preserves its tail before the
terminal response; cancellation revokes publishers and discards optional output.

[Beam/Broker/Output.lean](../Beam/Broker/Output.lean) separates execution from delivery for TCP and
CLI requests. It retains typed notifications and outcomes, keeps the latest pending file-progress
update, and reserves 16 MiB/64 records for required diagnostics, preserving the existing frame allowance. Pending progress has a separate
64 KiB budget. Required-output exhaustion fails delivery rather than silently dropping a diagnostic.
Only one consumer writes; helper pipe drains, request cancellation, and execution cleanup never
wait for physical output. A synchronous CLI stderr write can remain blocked, so this does not
promise a fixed process-exit deadline for an unread stderr pipe.

In-process dispatch also accepts an optional text buffer. Its caller owns sealing or discarding
that buffer after execution cleanup. MCP reserves the raw buffer and its packet allowance within
the shared outbox budget, then the sole writer claims chunks directly. Typed projection metadata
retains no runtime authority; legacy logging holds only the protocol-state mutex. Buffer claims,
policy reads and encoding happen outside the outbox lock. One asynchronous readiness observer per
empty buffer generation wakes the writer, while the pending tail remains bounded.

Each TCP connection has one receive owner. Keep all framed reads on the same
`Beam.Broker.Transport.Connection`, which retains unread bytes between frames; concurrent reads or
raw socket reads would bypass that ownership. After a timeout, interruption, or framing error,
discard the connection. A later receive does not resume a partially consumed frame. A completed
socket read takes precedence over a stop check; buffered bytes check interruption and deadlines
before consumption.

The transport uses 4096-byte lookahead to amortize socket reads and polling waits across small
frames. This is an internal tuning choice, independent of the frame-length limit and wire format.
Large payloads still request their full remaining body. The cursor releases exhausted storage;
lookahead bounds do not include the active payload or change the underlying polling interval.
`beam-transport-test` covers framing, refill boundaries and pending-read cancellation without CLI
or POSIX process fixtures, and runs in Fast and native platform qualification, including Windows.

Lean/Lake root validation remains shared with the CLI. MCP descriptors use
`Beam.Lean.Workspace.resolveRoot`, which requires absolute paths; ordinary `lean-beam` CLI paths use
`resolveCliRoot`. The MCP executable itself has no startup-root option.

`Beam.Mcp.protocolVersion` is the preferred modern MCP revision;
`Beam.Mcp.perRequestProtocolVersions` is the list returned by discovery and unsupported-version
errors; and `Beam.Mcp.legacyProtocolVersion` is the initialization-based compatibility revision.
Do not add an initialization-only revision to the per-request list. Change any of these only with a
protocol audit: check the upstream MCP schema/changelog, update local protocol tests, run the
Lean-backed stdio harness, update
[docs/MCP.md](MCP.md) and any affected status notes, and run
[tests/test-mcp-modern-sdk.sh](../tests/test-mcp-modern-sdk.sh),
[tests/test-mcp-modern-conformance.sh](../tests/test-mcp-modern-conformance.sh), and the legacy
[tests/test-mcp-conformance.sh](../tests/test-mcp-conformance.sh) against their revised baselines.

The local Streamable HTTP bridge under [tests/mcp_http_bridge.py](../tests/mcp_http_bridge.py) is a
test/conformance adapter over the stdio executable, not a separate product transport. Keep it thin:
it should translate HTTP status/header rules to the stdio server without adding a second MCP tool
implementation.

The legacy and modern conformance scripts own their package and scenario pins. The modern alpha gate
only runs scenarios that do not require an upstream synthetic tool surface or unadvertised
prompt/resource methods. The real stdio interoperability script separately owns its released
`@modelcontextprotocol/client` pin. Changing a package version or scenario baseline is a protocol
change: update [docs/TESTING.md](TESTING.md), run all affected local scripts, and check the workflow
with `actionlint`.

## Broker Server Boundaries

The [exclusive close-save model](CLOSE_SAVE_MODEL.md) specifies the broker's implemented scoped
document reservation, delayed-read admission, and committed checkpoint evidence. Its proofs and
race traces validate the abstract model; runtime I/O, lifecycle, and publication guarantees also
require integration tests.

Keep [Beam/Broker/Server.lean](../Beam/Broker/Server.lean) focused on session lifecycle, request
dispatch, cancellation, document sync, and save barriers. Pure metrics structures and JSON encoding
live in [Beam/Broker/Metrics.lean](../Beam/Broker/Metrics.lean), so adding counters or changing
stats payloads does not require mixing pure reporting code into the process/session runtime.

The broker is not a raw LSP proxy. Its narrow public job is still to expose small Beam requests, but
internally it coordinates several responsibilities around the LSP process:

- the CLI owns process identity: project-root detection, bundle selection, registry files,
  endpoint/root/generation validation, explicit session ownership, startup/shutdown, and
  control-directory locks
- the broker owns request identity: workspace selection, backend session lifetime, request
  dispatch, cancellation, active-request bookkeeping, transport errors, and the LSP document mirror
- the LSP server and plugin own Lean semantic facts: elaboration, diagnostics, progress,
  goals, runAt execution, direct imports, save readiness, and save artifact generation
- Lake owns build graph and trace semantics; broker code may preflight and translate Lake outcomes,
  but daemon paths must not enter Lake APIs that can terminate the process

`ServerRuntime.dispatchRequestWithHandle` is the asynchronous admission boundary for in-process
consumers such as MCP. It validates common routing invariants, registers the request's active
identity, exposes one opaque `RequestHandle`, and owns unregistering that handle on success,
rejection, or exception. Operation field ownership is already enforced by the tagged payload and
the flat JSON decoder. A handle uses a per-admission token and must become
inert after that lexical scope, including when a later request reuses the same client request ID.
Keep ordinary daemon and CLI dispatch on
`ServerRuntime.dispatchRequest`; transport layers must not mutate the active-request registry
directly. Pending LSP requests must retain the same per-admission cancellation identity; after a
handle has been validated, never fall back to matching a reusable client request ID. Pass and await
the `PendingRequest` as one value instead of separating its promise from its cancellation reference.
Once that reference is marked, cancellation takes precedence over a concurrent backend failure;
an already-completed backend success remains successful.
The private workspace request context carries that reference through every operation phase. Handlers
must not take a second cancellation argument. `RequestCancellation.backendFailure` interprets both
failed pending outcomes and retained channel rejections for the caller, preserving file progress
without changing the shared channel failure. It reads cancellation when interpreting failure, rather
than recording which event happened first. Broker-generated validation and freshness failures keep
their existing semantics. A successful backend reply still requires the broker's remaining identity,
sync, and save-publication checks before the whole operation can succeed.
After initialization, `sessionReaderLoop` is the backend session's only stdout reader. Shutdown
replies use the same pending-request store and reader loop; do not add a second direct stdout read.

`ServerRuntime.close` is the shared runtime teardown boundary. It closes admission, marks every
admitted request for cancellation, shuts down backend sessions to unblock pending work, waits for
all admitted dispatch scopes to unregister, and performs a final backend sweep so a request that
was between admission and session creation cannot leave a late process behind. Concurrent and
repeated callers wait for the same result. Every teardown phase and detached session is attempted,
retaining the first typed `IO.Error` as that shared result. Transport owners decide what triggers
closure and how their listener or stdio connection stops; they must not duplicate broker draining
or backend teardown.

A successful POSIX child wait consumes its exit status. Each backend has one shared
`BackendProcess` owner that serializes child observation and termination and retains the first exit
or wait failure. Reader failure, request-time cleanup, and runtime close must use that owner;
session copies must never independently wait on or signal the raw child. Observe and signal in one
critical section so another cleanup path cannot reap the child between them. Release this lock
between exit polls, and never hold it across pipe I/O or reply waits.

Process observation and termination have different result types. `BackendObservation.waitFailed`
stops further raw operations through the owner but does not confirm exit. `BackendTermination`
distinguishes confirmed exit from unconfirmed termination and preserves wait and signalling errors
as typed data. A signalling error followed by confirmed exit is successful process cleanup.
Startup failure, reader failure, and explicit shutdown apply the same cleanup-success policy:
unconfirmed exit and stderr source failure must be reported independently. Termination returns
these outcomes instead of throwing them past mandatory pending-request settlement.

Cleanup observes the owner before the graceful LSP `shutdown`/`exit` handshake; a retained exit or
wait failure skips its writes and response wait. The handshake waits directly on its pending
promise within a bound. Only a successful reply permits the `exit` notification and graceful exit
wait; a timeout, failed reply, or failed write proceeds directly to process termination.
The pending-request store also owns terminal channel failure. Reader failure closes admission and
settles all admitted requests after its bounded cleanup attempt, retaining the original typed failure
and cleanup context. Registration and closure share one mutex: a request racing closure is either
admitted and settled by it, or rejected with that same failure before its request write. A request
admitted before closure may still write afterward; closure does not cancel an in-progress write or
serialize document notifications with failure publication. Session copies share this gate, and
repeated closure retains the first failure. If an admitted write then fails and observes a closed
store, it settles through that retained typed failure rather than replacing it with an I/O error.
A session whose reader has failed cannot serve later requests even if its child is still running;
workspace reset or removal remains available, and unrelated workspaces remain usable. Confirmed
process exit still uses the existing detach-and-restart path. If reader failure leaves the process
observed running, the retained failure tells the caller to drop the workspace or restart its owning
session. For wrapper sessions, run `lean-beam --root <workspace-root> stop`, then start a new
`lean-beam --root <workspace-root> serve` owner before retrying.
Final cleanup explicitly settles remaining requests with `workerExited`
and the retained process outcome, even when an inherited stdout pipe prevents reader EOF.
After settling pending work and observing stderr completion, unconfirmed process exit is reported
as a cleanup error. Runtime closure retains that error for concurrent and repeated callers while
continuing the remaining teardown phases; workspace reset and removal keep their committed state.
The reply bound does not bound a blocking stdin write. Stderr completion comes from its drain task,
including when a process wait fails.
Use `StderrCapture.awaitCompletion` to observe EOF, a source error, or an unfinished drain
within a bound; none of these outcomes alone proves that the writer exited. Report an open pipe
only when that bounded drain has not completed.
Use `IO.Process.Child.kill` followed by a bounded exit wait for forced termination. On supported
Lean toolchains, the [runtime implementation](https://github.com/leanprover/lean4/blob/v4.35.0/src/runtime/process.cpp#L392-L399)
already uses `SIGKILL` on POSIX and `TerminateProcess` on Windows; a separate kill subprocess adds
no stronger termination guarantee.

A newly spawned backend remains a provisional resource until its initialization response arrives
within the 30-second startup deadline and the broker sends `initialized`. Any initialization error,
timeout, or notification-write failure attempts termination before acquisition fails, reporting
unconfirmed exit alongside the original startup failure. Only a fully initialized session enters
workspace state. Keep this acquisition bracket intact so runtime closure never has to discover an
unowned provisional process.

Target-built Lake helpers evaluate project configuration outside the frontend's Lean runtime.
Each helper request owns one child and observes the broker request's cancellation flag. Loading
the server environment and preparing a save have no fixed response deadline: both evaluate Lake
workspace configuration, which can take longer than 30 seconds. This policy does not change
daemon readiness or backend initialization deadlines. Request and response JSON use a private
temporary directory with bounded message size; project stdout/stderr do not carry protocol data. A completed response is published
atomically before the owner terminates and reaps the helper. Cancellation also attempts termination
and final collection before returning a typed broker failure; cleanup failures remain visible as
described below. Owner loss terminates the helper even during an unbounded server-environment wait. A cold load still holds the broker state
mutex; removing its deadline does not provide concurrent workspace loading. MCP workspace drop
remains a global execution fence: cancel an earlier stalled request so the drop can evict its backend.
The typed operation wrappers use this cancellation policy without a caller deadline override.
The test harness supplies its own external watchdog.

The helper waits for an owner handshake before binding its installation or evaluating project
code. One process-job scope owns assignment, observation, termination, and the final child wait.
Its caller receives an observation capability rather than maintaining a separate ownership flag.
Observation and teardown are serialized: loss of child ownership is permanent, and a capability
retained past teardown rejects observation and releases its reference to the child and pipes. The caller must not
wait or kill the raw child separately. Native failures retain their OS error code in `IO.Error`.
The ownership mutex remains held through final collection. Concurrent observation can wait for
collection to finish; afterward it rejects the closed scope even if cleanup failed. This does not
promise prompt polling or cancellation while collection is blocked.

Helper completion retains the typed operation result, process-job cleanup, temporary-directory
cleanup, and output-capture cleanup separately until the broker response is formed. Any cleanup
failure makes the overall result `internalError` with reason `helperCleanupFailed`. Its data records
the failed cleanup phases and the original operation outcome, including its error code, message,
and data. The file boundary decodes directly to a typed result; unknown fields, mixed envelopes,
and unknown failure codes are rejected there. If the client read a JSON reply, `operationResponse`
retains that raw diagnostic evidence, including a rejected reply. It does not establish acceptance
or override the separately recorded typed outcome. A completed preparation
reply can therefore coexist with failed cleanup. The reply does not establish canonical checkpoint
publication, rollback, or safe retry.
The helper's atomic reply publication commits its operation. If the first lookup misses and the
leader has exited, the owner checks once more before returning `workerExited` with `newHelper`
recovery guidance. Output capture starts before the handshake and finishes after process cleanup.
A returned `sourceFailed` or `pipeStillOpen` is best-effort stdout/stderr evidence. A committed
success or broker error retains its meaning in either case. An exception finishing capture or
retiring its publisher is recorded in `outputCleanup`.

The broker finalizes save traces after the artifact worker has acknowledged completion. It hashes
the private outputs, fills the output descriptors in the target-prepared dependency metadata, and
writes the fresh private candidate before canonical publication. Its `IO.FS.withFile` handle stays
local, and an explicit flush reports buffered I/O failures before readiness. Exclusive creation
rejects an occupied candidate; a missing private parent is not recreated. The publication plan owns
cleanup and canonical promotion, so no second trace staging file or asynchronous writer is needed.
This does not evaluate project code or start another helper. The metadata schema must match the
broker's supported Lake format; independent target-SDK readers qualify metadata and binary artifact
hashes across supported versions. Flushing reports buffered I/O failures; it does not add crash
recovery or a filesystem durability guarantee.
Cancellation is checked after local trace finalization and again by the final publication guard.

Beam launches each target Lake helper and each foreground-owned daemon through
`Beam.OwnedProcess.spawn`. The parent retains the leader until teardown and owns three pipe
endpoints. Closing the daemon's stdin writer sends EOF once any outstanding write finishes.
Readers retain their endpoint through each blocking read, so closing a reader concurrently
prevents future reads and lets the active read finish. Ordinary backend children use Lean's
`IO.Process.Child`.

On POSIX, `posix_spawn` establishes a new session before the helper or daemon runs. The child
is the session and process-group leader. Beam observes its exit status with `waitid(WNOWAIT)`,
signals the retained group, then collects the leader with `waitpid`. On Darwin, signalling
a group whose last members are exiting can return `EPERM`. Beam accepts that result only when
a complete kernel query confirms every member is a zombie or has the kernel's `P_WEXIT` flag.
A descendant that deliberately leaves the group is outside group teardown.

On Windows, `CreateProcessW` assigns the child to a non-inheritable kill-on-close Job Object at
creation and passes the three standard streams through an explicit handle list. The broker
serializes helper and ordinary backend creation while those child handles are inheritable. Beam observes
exit through the original process handle. Closing the job terminates surviving members even
after the leader has exited. Both platforms retain the original leader's exit status through
cleanup. The Lake helper waits for the parent's go-ahead before evaluating project code.

The thick part of the broker is request orchestration. For `sync`, `runAt`, `goals`, `runWith`,
`release`, and `save`, the broker reads the source file, updates the LSP document mirror, waits for
the relevant diagnostics/progress barrier when needed, asks the backend for semantic facts, and
shapes the final Beam response. Keep that boundary explicit: the broker may order requests, attach
typed observations such as `fileProgress`, and report stale direct-dependency hints, but save
readiness is a backend/LSP verdict. Do not rebuild or override the save decision from progress,
diagnostic counts, saved-olean bookkeeping, or other broker-side observations.
For checkpoint decisions, the broker passes the expected document version and text hash to the
Lean-side save-artifact request. The broker uses the save-readiness metadata returned by the
diagnostics barrier that already waited for the same document version. Streamed diagnostics and
broker summaries are evidence attached to that verdict, not the authority for it. Lake setup
options, dynamic libraries, and plugins already applied by the file worker are part of that accepted
snapshot. Strong batch-only `moreLeanArgs` are not; reject them with `saveUnsupportedSetup` instead
of rebuilding from the broker.

The saved environment is the accepted Lean server environment, not the result of a new batch
elaboration. This is an intentional development-loop tradeoff: elaborators that inspect
`Lean.Elab.inServer` or otherwise observe server mode can produce a different environment under
`lake build`. Keep readiness and response text scoped to "server snapshot accepted and
checkpointed"; do not describe a Beam save as batch-build or CI success. User and agent docs must
also make clear that routine local work does not require an expensive clean rebuild. Final batch
evidence must come from CI running `lake build` from clean artifacts, or from a one-time clean local
build when no successful clean CI result is available, as defined in
[SYNC_AND_DIAGNOSTICS.md](SYNC_AND_DIAGNOSTICS.md#development-checkpoints-and-batch-validation).

Do not remove broker-side ordered file snapshots when thinning orchestration. Beam requests are
path-based and may run concurrently, while LSP document updates are an ordered client stream. The LSP
server can validate ordering only after the broker sends `didOpen` / `didChange`; it cannot know that
one filesystem read is older than another. `FileSyncSnapshot` in
[Beam/Broker/Server.lean](../Beam/Broker/Server.lean) and `syncSnapshotSeq` in
[Beam/Broker/DocumentState.lean](../Beam/Broker/DocumentState.lean) protect that pre-LSP race:
request handlers reserve a sequence number under the broker mutex, read and hash the file outside the
mutex, then ignore a completed snapshot if a newer read has already been applied to the same document.
In-session syncs use sequence zero because they run inside the already-ordered session flow.

Keep readiness claims deliberately narrow: `fileProgress` is an observable LSP progress signal, and
it is a barrier input only for the operations that define a diagnostics/save barrier (`sync`,
`refresh`, `save`, and `close-save`). It is not a general semantic-ready signal, and it is not the
save-readiness authority. Tests that need to prove request overlap, cancellation, startup, or
stale-state transitions should wait on explicit state such as request IDs, response files, registry
files, or fixture sentinels instead of treating progress as a proxy for readiness.

Readiness response helpers and sync/save response shaping live in
[Beam/Broker/Readiness.lean](../Beam/Broker/Readiness.lean). Keep LSP/session IO in
`Beam/Broker/Server.lean`, but put barrier interpretation, top-level `fileProgress` attachment, and
sync/save success or `syncBarrierIncomplete` response construction behind that named boundary. Save
response shaping must preserve the backend save-readiness verdict rather than substituting a
broker-derived decision.

## Sandboxed Wrapper Path

This wrapper path is easy to break accidentally, so keep the mental model simple.

A CLI session descriptor is the schema-versioned `beam-daemon.json` selected by the session
directory. It contains one generation identity, capability, lifecycle, endpoint, and one frozen
workspace binding. Exactly one foreground `lean-beam serve` process owns the generation. It
starts the daemon in a dedicated process session, passes the identity, effective configuration
hash, and random capability through piped stdin, and retains the pipe's write end. Before creating
the lock or descriptor, Beam creates a missing control leaf with mode `0700`, or validates that an
existing leaf is a real, non-symlinked directory owned by the current effective POSIX user and
already using mode `0700`. Control directories currently support one OS user; sharing between
different OS users is unsupported. Wrong ownership and wrong mode are distinct rejections.
Ownership rejection gives an earlier, specific diagnostic; ordinary unprivileged filesystem
access would already fail for another user's `0700` directory. Creation supplies the permissions
in the OS call, so concurrent creators cannot observe a temporarily public leaf. On Windows, one
exact-leaf handle supplies both attributes and DACL information; the directory must
belong to the current user and have an allow-only DACL granting that user full access. Only SYSTEM
and Administrators may have additional grants. Deny, object and callback entries are rejected
rather than approximating their effective access. Link, permission and inspection failures remain
distinct; Beam never changes an existing selection's permissions. Incident directories use the
same private creation operation without creating parents, so cleanup cannot recreate a deleted
control directory or project. `tests/test-system-contracts.py` exercises these native contracts in
both the fast suite and selected-SDK qualification. The mode-`0600` descriptor is written through an
exclusive random temporary path and publishes `live` or `draining`; descriptor reads and in-place lifecycle
updates reject a symbolic-link or non-file descriptor leaf. Every wrapper request, including
cancellation, generation probes, and shutdown, first verifies the selected generation through the
daemon's bounded same-connection identity greeting and then presents the capability. The greeting
prevents a stale descriptor whose port was reused from receiving request contents or fabricating a
valid wrapper result; it is identity pinning, not a cryptographic proof against an actively hostile
process that already knows the descriptor. Foreground ownership watches SIGINT and, on POSIX, SIGTERM and SIGHUP through the same shutdown path.
The watchers remain active from acquisition through final cleanup, so repeated signals do not bypass
that cleanup. Unexpected daemon crashes and incomplete cleanup retain their recovery fences.
The daemon watches the
pipe's read end;
EOF closes admission, marks admitted requests for cancellation, shuts down backend sessions, and
stops the listener. There is no heartbeat, lease, or time-based retirement fence.

Ordinary wrapper commands never start a daemon or recompute its desired toolchain/bundle
configuration. Without taking the session mutation lock or creating control files, they select the
canonical root's frozen workspace binding, then send their one capability-bound operation. That
operation uses one connection: the daemon greeting is checked before the request is sent, without
adding a separate probe connection. Descriptor selection remains observation-only: absent, legacy,
malformed, unsupported, unsafe-leaf, or
draining states are never rewritten by an attaching command, and connection or protocol failures
likewise cannot change lifecycle state. Lifecycle and diagnostic commands use bounded authenticated
identity probes when they need to classify endpoint health or exact generation. Persisted PIDs are
display-only diagnostics, never probed, signalled, or used as automatic stale-reclamation proof.
Only the foreground owner may force termination, through its retained child handle and process
group.

Owner startup delegates endpoint allocation to the OS. The daemon binds loopback port `0`, obtains
the assigned port, and emits one bounded, typed, versioned readiness message on its private stdout pipe only
after its listener and lifetime watchers are installed. The owner validates the readiness generation
and configuration before publishing the session descriptor. Daemon stderr is drained into the exact
private startup-log inode opened by the owner until readiness or a 64-KiB bound. The shared stderr
capture continues draining into a bounded in-memory tail if that file sink fails, records the first
sink failure, and prevents that failure from stopping subsequent daemon-pipe draining. Sink shutdown
is synchronized with the current write. `StderrCapture.awaitCompletion` waits within a bound for
the drain task independently of process exit. It never assumes task cancellation interrupts a
synchronous pipe read; an unfinished drain returns `pipeStillOpen` and remains active.
`StderrSink` callbacks must complete within a caller-appropriate bound because disabling a sink
waits for any callback already in progress before reporting its stable failure state.
Owner cleanup retains process exit and stderr capture as independent outcomes, so a capture failure
cannot erase an abnormal daemon exit or accidentally authorize registry removal.
Startup does not invoke a shell,
reopen the checked pathname, guess a port, probe for readiness, or parse log text as control flow.

The owner watches its exact descriptor generation and daemon child. `lean-beam --root ROOT stop` changes
that generation from `live` to `draining` under the control lock before sending authenticated
shutdown. A repeated stop observes the committed drain and does not deliver another request; a
post-commit delivery failure is presentation detail rather than a rollback of the fence. Normal
holder exit likewise publishes `draining`, closes its pipe, waits for graceful
teardown, and requests group or job termination when the grace period expires. The owner removes
only its exact draining generation after successful owned cleanup and daemon stderr EOF. The
collected leader must have exited at zero or have a status consistent with force requested while
last observed running. On POSIX that means signal death by SIGKILL. Natural exit 137 is a distinct
outcome. On Windows the owner calls `TerminateJobObject` with a designated exit code and collects
the original process handle. Another actor can produce the same signal or exit code in that
interval. Other abnormal exits, failed cleanup and incomplete drains retain the shutdown fence.

After an unexpected leader exit the owner requests teardown of surviving group members, collects
the leader, and observes stderr separately. Its live descriptor continues to require recovery,
including after unexpected exit zero. Abrupt owner loss also leaves the descriptor fenced.
A grace period bounds observation. EOF establishes that the pipe closed, and successful collection
establishes the leader's exit. Neither gives a deadline for every descendant to settle. POSIX
cleanup can reach processes that remain in the owned group. When explicit cleanup cannot collect
a leader immediately after a signaling failure, it reports the failure and transfers the remaining
wait to a reaper established before launch. Once the operator establishes that the old session is no longer authoritative,
`lean-beam --root ROOT recover --generation ID` quarantines that exact descriptor without signalling
any recorded process. Installation control admission runs before endpoint probes or registry
mutation and compares the recorded daemon path with the invoking executable’s concrete installation
root. It does not read current provenance, resolve the project selector, or require a working plugin.
Independent installations cannot stop or recover each other’s owners. Opaque or malformed state
cannot establish ownership and remains fenced for explicit operator archival after its owner stops.
A paused holder keeps its pipe open and remains valid without expiry. If the project root
disappears, cleanup uses the already resolved control path without recreating the project.

Human commands infer the nearest Lean/Lake project root. Automated callers should pass
an explicit root, invoke typed wrapper commands, check exit status, and parse final stdout JSON only
when present. Pre-dispatch selector, setup, and transport failures may report only human stderr.
Lifecycle shutdown
remains the dedicated `lean-beam --root ROOT stop` command so it can publish `draining` first. Beam
does not install a raw port-oriented generic broker client. A wrapper-owned daemon rejects
`initWorkspace`, `listWorkspaces`, and `dropWorkspace`; a separately launched broker retains the
generic multi-workspace surface and has its own explicit owner. Broker runtime ownership is a typed
`ServerMode`: wrapper identity and capability cannot be constructed independently.

Direct standalone-broker behavior is an internal maintainer surface. It retains generic
multi-workspace routing for protocol and runtime tests, while the supported wrapper session remains
single-workspace and MCP owns its separate in-process multi-workspace runtime. Do not promote the
standalone transport, unauthenticated launch mode, or workspace-administration operations into the
public CLI contract.

The default session directory is `<root>/.beam`, discoverable to project-scoped agents.
An absolute `--session-dir DIR` is an exact, stateless selection that every participant must repeat.
`BEAM_SESSION_ROOT` must be absolute, resolves the base through its longest existing ancestor, and
hashes each canonical root below that writable base for
sandboxed/read-only roots. The selected directory is private to one local account; coordination is
supported between that account's processes, not across a group-shared control directory. Existing
directories must be prepared explicitly as mode `0700`; validation rejects symlinks, other file
types, and broader permissions without mutating them.

Do not hide policy inside automatic fallback between these locations. Wrapper descriptors stay
single-workspace until a concrete multi-workspace CLI design defines explicit configuration and
workspace selection.

Keep these invariants covered:

- only `serve` may create and publish a wrapper daemon generation
- a second owner is rejected while the current endpoint/root/generation identity is live
- ordinary wrapper commands are read-only with respect to registry and process lifecycle, including
  in ambiguous or unsafe state; they attach to frozen owner configuration rather than recomputing it
- normal holder teardown retains a generation-specific draining fence until owned cleanup completes
  and cannot remove a replacement; abnormal exit leaves the fence for explicit recovery
- recovery of a current descriptor requires both its exact generation and its recorded workspace
  root; a wrong-root caller cannot quarantine another session
- control preparation changes permissions only on a leaf Beam just created; an existing control
  path must be a non-symlinked mode-`0700` directory and rejection leaves it untouched
- owner EOF, explicit shutdown, and project-root disappearance all close admission before backend
  teardown; normal foreground-owner cleanup is bounded through its retained child handle, while
  abrupt owner loss remains fenced and relies on cooperative daemon cleanup
- persisted numeric PIDs are never signalled or used for automatic stale reclamation
- every wrapper request is bound to its random generation capability, and transport frame, initial
  request, connection, and task counts are bounded; the selected generation's same-connection
  greeting is verified before capability or semantic contents are sent
- an interrupted wrapper call observes cancellation during connect, greeting, send, and receive,
  then relinquishes its own one-request connection without waiting behind a blocked write; the
  server-side disconnect
  watcher cancels that exact admission and is joined by that connection handler; explicit request
  IDs remain available for cross-process
  `cancel`, and per-admission tokens retain exact disconnect and close semantics
- the regressions for this path are
  [tests/test-beam-wrapper-daemon.sh](../tests/test-beam-wrapper-daemon.sh) and
  [tests/test-beam-wrapper-sandbox.sh](../tests/test-beam-wrapper-sandbox.sh)

Generic process helpers live in [Beam/System.lean](../Beam/System.lean). Kernel-backed stable file locks live in
[Beam/Cli/Lock.lean](../Beam/Cli/Lock.lean); lock files remain after release so contenders always
coordinate on the same inode, while the kernel releases ownership when a process exits. Project
daemon control mutations use a bounded wait so a live but stuck wrapper process produces owner
diagnostics instead of making another mutation wait silently; ordinary attachment does not take
this lock.
`BEAM_CONTROL_LOCK_TIMEOUT_MS` can shorten or lengthen that wait for local debugging.
The shell installer's `.install-lock` remains an atomic directory
compatibility boundary: it is never stale-reaped, and a crashed installer requires explicit
operator recovery. Prune protects its owned directory before PID initialization and releases only
the known PID file and empty lock directory. Unexpected contents remain untouched. Operation and
cleanup failures stay typed until the CLI reports both; a sole failure retains its original
`IO.Error`. Reusable CLI argument parsing lives in
[Beam/Cli/Args.lean](../Beam/Cli/Args.lean). Project-root inference lives in
[Beam/Cli/Project.lean](../Beam/Cli/Project.lean). The application adapter in
[Beam/Installation/Lookup.lean](../Beam/Installation/Lookup.lean) selects standalone or SDK (bundled with a complete Lean installation) membership lookup.
Construction records and bundled build assertions live in
[Beam/Installation/Bundled.lean](../Beam/Installation/Bundled.lean).
Shared filesystem path helpers live in [Beam/Path.lean](../Beam/Path.lean). Use them instead of
copying string-prefix checks or raw `IO.FS.realPath` wrappers:

- `resolveExistingPath` resolves an existing path to its canonical spelling.
- `resolvePathAgainstRoot` resolves an absolute path as-is or a relative path under an already
  resolved root.
- `sameFilePath` compares existing paths through canonical spelling and falls back to exact text
  equality for missing paths.
- `pathRelativeToRoot?` and `pathRelativeToRootOrSelf` derive workspace-relative display/cache paths
  with a real directory-boundary check, so `/tmp/foo` does not accidentally match `/tmp/foobar`.

Keep raw path strings only for JSON payloads, diagnostics, and intentionally stable cache keys.
When symlink or platform-alias behavior matters, resolve paths before deriving workspace-relative
strings.

Direct `IO.asTask`, `BaseIO.asTask`, and `EIO.asTask` calls should make their priority explicit.
Use `Task.Priority.dedicated` for blocking or long-lived IO such as process pipe readers, accepted
client handlers, signal watchers, and streaming callback loops. Lean's regular task pool is bounded
and shared with Lake/elaboration work, so a tiny task that blocks in an OS read can still starve
normal-priority work on low-core runners. The cheap regression guard is
[scripts/check-task-priority.sh](../scripts/check-task-priority.sh).

Shared registry, startup-log, and incident paths live in
[Beam/Daemon/Paths.lean](../Beam/Daemon/Paths.lean), and the typed parent/daemon readiness message
lives in [Beam/Daemon/Startup.lean](../Beam/Daemon/Startup.lean). Daemon registry management,
explicit owner lifetime, OS-assigned endpoint readiness, and explicit non-signalling recovery live in
[Beam/Cli/DaemonManager.lean](../Beam/Cli/DaemonManager.lean). Broker request plumbing,
progress messages, connection-owned cancellation-on-interrupt, and response failure notes live in
[Beam/Cli/Broker.lean](../Beam/Cli/Broker.lean). User-facing stdout/stderr formatting helpers live
in [Beam/Cli/Output.lean](../Beam/Cli/Output.lean). Version and doctor reporting live in
[Beam/Cli/Info.lean](../Beam/Cli/Info.lean), with runtime inspection supplied by the installation
adapter. Identity data and rendering in
[Beam/Version.lean](../Beam/Version.lean) are pure; installation metadata is admitted in
[Beam/Installation/Lookup.lean](../Beam/Installation/Lookup.lean). The command dispatch
table lives in [Beam/Cli/Commands.lean](../Beam/Cli/Commands.lean), and [Beam/Cli/Usage.lean](../Beam/Cli/Usage.lean)
owns the help text. Lean command to broker-request projection lives in
[Beam/Cli/LeanOperation.lean](../Beam/Cli/LeanOperation.lean). Conservative installed-state
planning and removal for `lean-beam prune` lives in [Beam/Cli/Prune.lean](../Beam/Cli/Prune.lean).

Installation code is split by who runs it:

- [Beam/Installation](../Beam/Installation) is the installation model that shipped executables read:
  manifest and component records, exact target lookup, bundled provenance, and the standalone
  install-root layout ([StandaloneLayout.lean](../Beam/Installation/StandaloneLayout.lean): layout
  metadata, install-root ownership checks, and source/installed/invalid runtime classification).
- [Beam/Install](../Beam/Install) is the source-side installer tool, `beam-install-runtime`. It is
  never installed, and `tests/test-runtime-boundary.py` rejects any import of it from a shipped
  executable or the plugin. [Main.lean](../Beam/Install/Main.lean) holds its commands;
  [Construction.lean](../Beam/Install/Construction.lean) builds, stages, qualifies, and records
  targets; [TargetBuild.lean](../Beam/Install/TargetBuild.lean) builds one target in a fresh Lake
  workspace; [Toolchain.lean](../Beam/Install/Toolchain.lean) fingerprints a selected SDK;
  [Sources.lean](../Beam/Install/Sources.lean) lists the files a build copies; and
  [Checksum.lean](../Beam/Install/Checksum.lean) selects the SHA-256 tool.

Normal execution performs exact installation membership lookup and never builds a runtime.
Construction keeps no Beam-owned cache: every install builds each target from a fresh copy of the
source, and Beam never selects a previous build. Lake's own build traces govern any artifact reuse
from its cache. Which
toolchains an install may select is installer policy in `scripts/install-beam.sh`. The user-facing
model is in [CUSTOM_TOOLCHAINS.md](CUSTOM_TOOLCHAINS.md).

Construction consumes the [shared-runtime dependency list](#executable-linking-and-runtime-libraries).
Construction copies each compiler's libraries into its own loader layout and includes their bytes
in the single installed artifact inventory.

[Beam/Install/Construction.lean](../Beam/Install/Construction.lean) builds selected runtimes, copies
their artifacts into staging, qualifies the staged copies, and finalizes the standalone manifest. The
`beam-install-runtime` executable is a source-side construction tool; it is not installed. Its
`construct SOURCE FRONTEND-SDK STAGING SOURCE-COMMIT|- TARGET...` command prints only the completed generation
on stdout. Its `verify ROOT` command validates the complete recorded payload without rewriting it.
`verify-installed ROOT` additionally validates the immutable installed layout for reuse; `layout`
prints the construction layout as JSON. These commands are not part of the installed CLI.
The installer captures `FRONTEND-SDK` before building and uses its explicit Lean/Lake executables
for both frontend compilation and shared-library construction, without resolving the selector again.
Install manifests name fixed companions and complete targets through the shared membership model in
[Beam/Installation/Components.lean](../Beam/Installation/Components.lean), with references into one
artifact inventory. The current formats and rejection of earlier incomplete records are documented
in [COMPATIBILITY.md](COMPATIBILITY.md).

CLI failure presentation is selected at the process boundary. Typed operations retain JSON on
stdout plus a stderr diagnostic; human-facing commands use text errors, and doctor selects JSON
explicitly with `--json`. `CliFailure.contextLines` retains diagnostic context as typed lines until
presentation, so rendering does not decode a previously serialized error to recover that context.
Output selection inspects only global-selector syntax and leaves probe text opaque.

Client configuration inspection lives in [Beam/Cli/ClientDoctor](../Beam/Cli/ClientDoctor.lean):
`Types` defines findings and independent MCP/skill states, `Locations` describes candidate files,
`Parse` handles in-process JSON/JSONC/TOML, and `Inspect` performs bounded reads and static checks.
Rendering uses the typed report rather than reconstructing state from finding codes. Completed
reports return a normal CLI exit result; usage/setup failures use `CliFailure`. The report writer
retains the completed result and suppresses fallback JSON if a write or flush fails. Keep client
exceptions and configuration contents out of diagnostics. Reuse installation metadata APIs;
do not execute configured commands or add a second runtime admission path.
Keep named overrides until all source files establish the Beam aliases. OpenCode merging accepts
only source entries admitted by its per-file validator, represented by `OpenCodeSourceEntry`.
Do not synthesize settings from OpenCode native-format fields: its whole-entry conversion and
fallback are outside the supported subset. Numeric checks use values, not JSON spelling.
Keep source acquisition completeness separate from collected settings; missing files establish
absence, but unread or undecodable files cannot establish effective selection or disablement.
Policy extraction records whether a setting concerns MCP tools or skill access; rendering and
generic policy matching must not infer that domain from a mention of Beam's name.

Keep [Beam/Cli.lean](../Beam/Cli.lean) as the executable entry point: parse top-level options,
select the installation adapter, and delegate to `runCommand`. Adapter selection does not validate
a runtime. Runtime resolution happens at its consumer, after private control-directory validation
when starting an owner. Recorded-owner stop and recovery require the owning installation but do not resolve its current runtime.

Installer shell helpers are split by ownership boundary: generic path/style helpers live in
[scripts/install-lib.sh](../scripts/install-lib.sh), write-location prompting and validation live in
[scripts/install-locations.sh](../scripts/install-locations.sh), and MCP client
registration lives in [scripts/install-mcp.sh](../scripts/install-mcp.sh). Keep new client-specific
registration behavior out of [scripts/install-beam.sh](../scripts/install-beam.sh) unless it is
part of the main install orchestration.

What this does not promise:

- it does not promise the daemon will still be alive after all sandboxed wrapper calls have exited
- the guarantee is narrower: overlapping wrapper requests on the same root should survive correctly

## Recommended Test Order

Beam enables Lake's toolchain-scoped local artifact cache. Cached artifacts are restored into the
ordinary `.lake/build` layout because the wrapper, installer, and test harnesses consume those
paths directly. This lets task worktrees reuse unchanged compilation outputs without changing the
repository's runtime layout contract. For a genuinely cold Beam rebuild, point `LAKE_CACHE_DIR` at
a fresh temporary directory; Lake's `--no-cache` option controls remote package caches rather than
this explicit local package cache. Restricted automation that cannot write to the default cache
inside the elan toolchain can point `LAKE_CACHE_DIR` at a writable directory shared only by builds
using the same exact compiler. A fixed override also reaches subprocesses that select other
toolchains, so do not share it across versions. For mixed-toolchain validation without access to
the default caches, use `LAKE_CACHE_DIR= bash tests/test-beam-fast.sh` (or the relevant suite) to
keep artifact caches local to each build workspace. The save/checkpoint regression
suite uses separate fixture packages and disables their artifact caches so a Lake replay cannot
masquerade as a Beam-written artifact.
`tests/test-beam-checkpoint-hashes.py` instead gives each case a private `LAKE_CACHE_DIR`; that
isolates its cache rather than disabling it. Its first unchanged-consumer build is an ordinary
incremental build, with no intervening cache repair or forced rebuild.

Lake may hard-link executables to its artifact cache. On macOS, dyld can identify that inode by its
cache path, so a raw cached frontend may fail to find its sibling `lib/lean` libraries. Construction
and native packaging copy executables into independent files before running them. The application
startup regression uses that boundary; its cache-linked input simulates the hardlink layout rather
than running Lake's cache save/restore cycle. See [the application test coverage](TESTING.md#beam-surface)
for its discovery checks. Do not modify a cache-linked build output in place.

CI restores the artifact cache for every Lean job. In combined macOS mode, `beam-fast` writes the
Linux cache and `macos-platform` writes the macOS cache. With `BEAM_FULL_MACOS_CI=true`, the
`beam-fast` matrix writes both.
Keeping one writer per OS and commit avoids concurrent immutable GitHub cache entries and bounds cache
growth. CI archives the active root toolchain's exact Lake cache directory separately from the elan
toolchain cache. It does not override `LAKE_CACHE_DIR`, so compatibility tests that select another
toolchain continue using Lake's toolchain-isolated default instead of replaying incompatible native
artifacts.

- LSP request / handle / scenario changes: `bash tests/test-lsp.sh`
- Beam broker protocol / stream / barrier changes: `bash tests/test-beam-fast.sh`
- MCP stdio lifecycle / workspace routing: `python3 tests/test-mcp-stdio.py --iterations 1 --restart-cycles 1 --timeout 60`
- Beam save replay changes: `bash tests/test-beam-save-olean.sh`
- Beam wrapper / install / bundle-resolution changes: `bash tests/test-beam-slow.sh`
- Beam install / runtime layout changes: `bash tests/test-beam-install.sh`
- supported Lean toolchain changes: `bash tests/test-beam-toolchain-compat.sh <toolchain>`
- maintainer harness / validation wrapper changes: `bash tests/test-maintainer.sh`
- risky local install or wrapper validation: `bash scripts/validate-defensive.sh`
- shell changes: `bash scripts/lint-shell.sh`

Use `bash tests/test-beam.sh` when you want the aggregate default Beam signal.
Keep the focused scripts as the normal local development loop; the aggregate and slow suites are
broader CI or pre-release signals, not prerequisites for every targeted change.

CI uses Node 24-compatible first-party GitHub Actions majors for checkout, setup-node, and cache.
The MCP SDK and conformance jobs' `node-version` is the JavaScript test runtime and may stay pinned
separately from the action runtime.

## Upstream Lean API Backlog

Beam carries a few local workarounds for missing or version-skewed Lean/Lake APIs. When upstream
support lands, prefer deleting the workaround over preserving compatibility branches.

- The owned launcher is a temporary native dependency for Lake helpers and foreground daemons.
  P1 retirement cards cover the lifecycle and owner-loss facility (ULC-0009), retained POSIX
  group identity and collection (ULC-0010), Windows job ownership at creation (ULC-0019), and
  independently closeable pipe endpoints (ULC-0020). When all supported SDKs provide those
  capabilities, remove the native launcher, its fallback reaper and its source-level harness.
  Generation checks, reply publication and capture policy belong to Beam.

- Lean file-worker `lake setup-file` progress is currently exposed as ordinary information
  diagnostics with a synthetic file-start range. Beam recognizes Lake build-monitor text such as
  `✔ [1/2] Built ...` so MCP/wrapper clients can see cold Lake setup activity during long syncs
  and `runAt` probes.
  This is deliberately brittle. A typed Lean API or LSP notification for setup/build progress,
  including the module/target caption and completion/failure status, would let Beam stop matching
  diagnostic strings.
- File workers do not retain the import artifacts that `lake setup-file` handed them, so Beam
  fingerprints the Lake traces of each loaded import closure itself and refuses `save` with
  `saveImportsChanged` when they no longer match
  ([#370](https://github.com/leanprover/lean-beam/issues/370)). When a worker exposes its loaded
  artifacts, or Beam watches dependency files, delete:
  - [Beam/LSP/ImportBasis.lean](../Beam/LSP/ImportBasis.lean) and its two plugin registrations;
  - the capture request in `syncFileSnapshotDetailed`, and `sendUntrackedRequestJson` if nothing
    else uses it;
  - `Session.publishedModules` and its recording in `Internal.withDocumentPublication`;
  - `requireCurrentImportBasis`, rewriting `importsChangedFailure` for the replacement check;
  - the `$/beam/importBasis/*` LSP tests and coverage entries, `ImportBasisStateTest`, and
    `PublicationClaimTest.checkPublicationRecord`.

  Keep `tests/test-save-import-basis.py` as the product regression for any replacement. Related
  cleanup is deferred until then:
  - Two histories record Beam saves: `moduleHistory.lastSaveEventSeq` drives stale-dependency hints
    and is updated only while the saved document is tracked, while `publishedModules` records every
    promotion. If #370 slips, move the stale-dependency hints onto the publication record.
  - A dependency saved through Beam can fail an importer's save with either
    `syncBarrierIncomplete` or `saveImportsChanged`, each with its own recovery plan. Unify them into
    one outcome, then require that code in the `beam_saved_dependency` case.
  - `saveImportsChanged` error data uses the broker's camelCase field names; rename them with the
    rest of the public error data when that projection changes.
  - `checkImportBasisFailedCaptureStaysUnknown` briefly renames a trace in the shared `.lake` build;
    move it to a private fixture copy if LSP tests ever share that build concurrently.

## Lean Compatibility Shims

Exact validated Lean toolchains live in
[validated-lean-toolchains](../validated-lean-toolchains), while canonical RC and patch admission
lives in [compatible-lean-release-lines](../compatible-lean-release-lines). Use those registries,
not this maintainer note, as the source of truth. Keep one exact toolchain per release line: its
latest stable point release, or the pinned RC before that line has a stable release. Other RCs and
superseded stable points use local qualification.
[scripts/ci-toolchains.py](../scripts/ci-toolchains.py) checks canonical entries, one per line,
inclusion of the pinned default, and rejection of every unpinned RC. It emits the validated entries
as a JSON array for the compatibility matrix; the workflow does not maintain another version list.

The remaining shim spans the supported release lines and pinned nightly development target.
Re-check it when those targets change and delete obsolete compatibility code rather than preserving
stale branches.

- `Beam/Broker/LakeSave.lean`: `mkModuleOutputDescrsCompat` selects the supported Lake output
  descriptor for generated C: 4.34–4.35 require `c`, while 4.36+ and nightly-2026-10-13 use
  optional `c?`. Beam supplies `some c` on that shape because saves write generated C.

Lean v4.34 is the minimum supported release. Save traces use `ModulePreSetup.trace` directly,
and module IR signature paths come from `Module.irSigFile`. Module-save requests require all four
companion paths: `.olean.server`, `.olean.private`, `.ir`, and `.ir.sig`. Worker diagnostics use
`EditableDocumentCore.collectCurrentDiagnostics`, request `FileSource` instances return
`DocumentUri`, and saves use `Lean.Compiler.LCNF.emitC` and the postponed-compilation extension
directly. No pre-v4.34 API selection remains. The transport still uses `Std.Internal.UV.TCP`
directly so interruption and timeout can cancel the exact pending receive.

CLI request and owner signal scopes use `try`/`finally` around successfully started subscriptions.
`withRequestInterruptWatcher` installs one-shot SIGINT; the private request runners return before
completed-response rendering. `withOwnerInterruptWatcher` retains repeating SIGINT and POSIX
SIGTERM/SIGHUP from before owner acquisition until after owner cleanup. Startup borrows the owner
watcher rather than registering nested request handlers. The observation capability is valid during
the enclosing callback; it does not enforce a linear lifetime. These CLI scopes own process-wide
signal policy, not independently nestable library-local dispositions. On POSIX, libuv restores
SIG_DFL when the last watcher stops, rather than restoring arbitrary previous dispositions.
On Windows, stopping removes the watcher from libuv's console-handler dispatch tree.

CLI interrupt watchers stop their signal handler with `Std.Internal.UV.Signal.stop`. The runtime
already releases the pending promise in 4.34–4.35, although those releases' Lean API comments claim
otherwise; see the [4.34.1 runtime implementation](https://github.com/leanprover/lean4/blob/v4.34.1/src/runtime/uv/signal.cpp).
An extra `Signal.cancel` call is not needed to release that wait. A failed `Signal.next` has no
subscription to stop: release the native object and propagate the start error. Calling `stop` after
a failed start can double-release the loop reference on 4.34. The native watcher regression
(`python3 tests/test-interrupt-watcher.py`, using the executable, plugin, and daemon-fixture
builds listed in `tests/test-beam-fast.sh`) checks pending
waiters on normal and exceptional exits. On POSIX it also checks INT/TERM/HUP delivery, retained stop
observations after the first waiter completes, survival of repeated signals in a held owner scope,
isolation of a later watcher, default actions after normal and exceptional teardown, and blocked
stdout/stderr in the real CLI request/rendering paths. This cleanup does
not require raising the minimum Lean version. The
[support-window roadmap](STATUS.md#lean-support-window) records the remaining tradeoffs.

The acquisition regression gates runtime resolution, latches the borrowed cancellation observation,
then releases acquisition of a real fixture daemon. It joins the owned task before checking the
nonzero exit, absent readiness, reaped daemon, and removed session descriptor. Signal delivery is
tested separately, so this exit-status regression does not depend on signal scheduling.

Lean 4.34–4.35 retain an upstream race between one-shot callback completion and `Signal.stop`.
The ownership-ordering fixes in [Lean #14793](https://github.com/leanprover/lean4/pull/14793) and
[Lean #15523](https://github.com/leanprover/lean4/pull/15523) are present from 4.36 onward.
Passing lifecycle tests does not establish race-free one-shot teardown on the older targets;
backporting those fixes or changing the supported-version floor is separate support-window work.

Cancellation polling returns the stop before interruption diagnostics are printed. Forced owner
cleanup attempts child termination and exit collection before printing its diagnostic. A stderr
capture failure preserves the session descriptor before printing the source-failure diagnostic.
Once shutdown changes the descriptor from `live` to `draining`, failed cleanup leaves that exact
record for explicit recovery; it never rolls the lifecycle back to `live`. Other cleanup work can
remain after these messages, so blocked diagnostics can delay finalization.
`finally` runs when an action returns or throws; it cannot interrupt a blocked synchronous write.
Owner shutdown therefore remains cooperative, and repeated ordinary signals do not force exit.

## Installation admission and workspace ownership

The installer constructs and qualifies a complete target set before publishing its immutable
manifest. Each target builds from a fresh source copy in `STAGING/.construction/N`. Construction
copies the declared daemon, plugin, and shared libraries into staging, rejecting links and missing
outputs, then loads the *staged* plugin in the target's Lean and runs the *staged* daemon: the bytes
that pass qualification are the bytes that ship. The build directory is removed before the
installation inventory is taken, and that inventory hashes every staged file once. A failed
construction discards the whole staging tree and preserves the prior `current` installation. This
is construction work, not per-request artifact hashing.

Rebuilding an unchanged target is cheap only through Lake's own artifact cache
(`enableArtifactCache`); Beam keeps no construction state between installs.

[Beam/Installation/Lookup.lean](../Beam/Installation/Lookup.lean) anchors each
process to its concrete installation and startup record. Project selection uses local paths and
locally installed Elan descriptors; it never runs a candidate compiler, calls Elan, downloads, or
builds a missing runtime. Floating selectors require an explicit local link or an exact project pin.
A target absent from the record produces setup guidance even if another installation has matching
compiler versions or source revisions.

Each operation retains a checked observation of the complete installation. Target lookup and
identity reporting consume its resolved member paths; `doctor` shares one observation for both.
Subsequent operations repeat the live member checks and compare with the process's startup record.
Observations rely on immutable publication and stay local to the operation that requested them.

Standalone SDKs are external dependencies, outside the owned artifact inventory. Observation checks
every owned component, executable role, and recorded compiler relationship, while retaining the
recorded absolute SDK paths. Project lookup resolves only the selected compiler and requires its
canonical path to match a recorded target. Removing an unrelated external SDK therefore does not
block identity reporting or healthy targets. Selecting a missing SDK still returns a typed selection
failure; a changed link cannot substitute an unrecorded compiler. Bundled Lean remains an owned
inventory member and retains the complete member checks.

Local Elan aliases must be actual links. On Windows these include directory junctions; an ordinary
directory does not become an alias merely because its `bin` directory links to an admitted compiler.
Lean 4.36.0-rc1's Windows `symlinkMetadata` follows links, so Beam's filesystem helper inspects the
leaf's symbolic-link or mount-point reparse tag without following it. POSIX uses `lstat`.
A local link selected by release name takes precedence over an exact installed descriptor. The link
must resolve to a regular compiler file; a missing compiler, dangling link, or observation error ends
selection. Descriptor lookup is available only when no applicable local link exists.

A genuinely absent `lean-toolchain` permits the bundled default. Present links, dangling targets,
metadata failures, and unreadable files do not become absence. Selector inspection preserves typed
I/O failures; on Windows a non-following directory observation distinguishes a dangling file link
from a missing marker when metadata follows it.

The CMake installer and Lean reader consume the same writer-generated structural corpus in
`tests/test-installation-manifest.py`: logical role references require exact inventory membership,
while case-folded keys only reject collisions. Portable paths reject all ASCII controls and the
same invalid segments. CMake acceptance never weakens the reader's path contract.

CLI, MCP, daemon, and Lake-helper applications admit the recorded target before lowering its
complete runtime description into execution configuration. Reuse compares against the retained
workspace binding; changing project selection requires dropping and recreating that workspace.
Replacing the process's installation record requires a restart. Switching an installer's `current`
launcher does not change a process already anchored to the old concrete installation.

Local admission observes request cancellation. MCP performs reuse admission outside its runtime
mutex and checks the workspace instance again before broker dispatch. Discovery and drop do not require a usable current runtime. Owner
cleanup additionally requires the matching concrete installation, independently of current runtime
admission. Runtime identity carries the canonical owning root and published generation as separate
typed fields. The schema-5 session descriptor retains that root, and its configuration hash binds
both identity fields. Control compares the recorded root with the invoking executable's concrete
root; daemon paths cannot establish ownership because native and standalone layouts can overlap.
This preserves cleanup with missing metadata while rejecting independent nested installations.
Schema-4 descriptors lack this ownership field and remain fenced for operator recovery.
The obsolete external-CLI and compiler probes,
and their native capture/termination implementation, are removed.

The broker's Lean configuration requires its recorded Lake helper. Parent-side environment and
save requests always call that helper; helper-side `computeServerEnvironment` and
`computeSaveSpecification` evaluate Lake using the bound target command. Missing Lake configuration,
and configuration load errors retain their separate behavior. Compiler-origin disagreement fails
environment preparation before backend startup and requires repair or reinstallation. A shared
`LeanSaveOutputs` record carries output paths across the unchanged flat JSON protocol. Local save
preparation retains a live `BuildTrace`; broker preparation retains serialized metadata and the
helper, with no option-driven switch between execution strategies.

`tests/test-installation-lookup.py` uses real `elan toolchain link` fixtures and exercises two targets,
aliases, ordinary-directory impostors, floating selectors, changed records, incomplete installations,
and independent installations with identical bytes. It keeps an exact release installed while a
shadowing alias moves through healthy foreign, missing compiler, non-file compiler, observation
failure, dangling link, and removal states; only removal restores exact-release admission.
Its candidate compiler files are unusable; on POSIX they also record invocation attempts. Lookup must
not run them or create provider caches.
The lookup and installed-entrypoint regressions remove one of two external SDKs, including a
dangling-link case, and check identity, surviving-target admission, and typed selected-target failure.
An in-process remove/restore control retains installations opened before and during SDK absence;
both reject the missing compiler and recover the same runtime after restoration, without restarting.
The MCP protocol tests retain creation/admission counters, cancellation, independent workspaces,
and a controlled drop/recreate race. Native qualification tests selector aliases with live handles,
generation replacement, and cleanup after provenance becomes unusable in both protocol families.

## Process

For commit, PR, and author identity guidance, see [CONTRIBUTING.md](../CONTRIBUTING.md).
