# Testing

This is contributor and maintainer documentation. Normal Lean Beam users should not need to read
this document to install or use the CLI.

CI is the validation record for routine checks. PR descriptions should mention tests only for rare
local validation that CI cannot represent; see [CONTRIBUTING.md](../CONTRIBUTING.md#pull-requests).

The repository treats testing as three distinct surfaces:

- `LSP`: every method registered by the Lean plugin in [Beam/LSP/Plugin.lean](../Beam/LSP/Plugin.lean)
- `Beam`: broker, daemon/client protocol, CLI wrapper, install/runtime packaging, MCP, toolchain support
- `Maintainer`: local workflow helpers and defensive validation wrappers that are not part of the product surface

This split is organizational. It is also the supported top-level test layout.

Choose a suite by the behavior being changed; the individual fixtures below are a coverage map,
not a checklist of additional commands to run after that suite:

| Change | Qualification command |
| --- | --- |
| Broker, wrapper, MCP, or standalone packaging | `bash tests/test-beam.sh` |
| Plugin requests, positions, cancellation, or handles | `bash tests/test-lsp.sh` |
| A bundled distribution for any release or nightly SDK | `python3 tests/test-native-toolchain.py /path/to/SDK` |
| Standalone admission for a particular Lean version | `bash tests/test-beam-toolchain-compat.sh TOOLCHAIN` |
| Maintainer workflow helpers | `bash tests/test-maintainer.sh` |

`test-beam.sh` already runs the fast, slow, and installer suites. The slow suite owns the wrapper
aggregate and its focused slices. Use those smaller commands to investigate a failure or iterate
on one behavior. A new compiler version should be an input to an existing qualification command;
it should not introduce another runner with its own checkout, cleanup, and reporting behavior.

Importable Lean test code lives under [tests/lean/BeamTest](../tests/lean/BeamTest) and is exposed
to Lake as the `BeamTest` library. The rest of [tests](../tests) contains shell and Python
entrypoints, scenario scripts, interactive golden inputs, fixture projects, and shared test helper
scripts.

### Agent plugin packaging

With Codex CLI `0.180.0`, Claude Code `2.1.358`, and Antigravity CLI `1.5.32` installed, run
`python3 tests/test-agent-plugins.py` on Linux or macOS. Use `--clients codex`, `--clients claude`,
or `--clients agy` to test a subset. This opt-in check is separate from CI because it requires
those third-party client executables (and Antigravity's `session/new` check requires network/auth
access in the host environment).

The CI check `python3 tests/test-plugin-package.py` verifies `plugins/lean-beam/` manifest
consistency, exactly one `lean-beam` server per client, marketplace paths, unset `cwd`,
Codex `env_vars` (`ELAN_TOOLCHAIN`, `ELAN_HOME`),
tracked-tree cleanliness (`git ls-files`, ignoring untracked local tool files such as `.mcp.json`),
icon constraints when present, and the two files in `plugins/lean-beam/skills/lean-beam/`.
All three client manifests share one `X.Y.Z` plugin version. Bump it when shipping skill,
manifest, or asset updates so cached Claude Code installs pick up the update. The Beam runtime
has its own version. Runtime-only changes, including edits to `docs/workflow/`, do not require
a plugin version bump.

The opt-in test copies the files listed by `git ls-files` into a temporary package. It installs
that package in private client homes and marks only its two test projects as trusted in
the temporary Claude Code home so `claude mcp list` can start the plugin server.
For Claude Code it first installs a simulated `0.2.1` package with an old skill and a reference
page, then updates the marketplace and plugin. It checks the active installation's version and
cached skill bytes, including removal of the old page.

It checks the Claude and Antigravity manifests, compares installed skills byte for byte, and
checks that the package excludes project files such as `AGENTS.md`, `CLAUDE.md`, and
`lean-toolchain`. Each client should register one MCP server. The test verifies both the launch
directory and forwarded `ELAN_TOOLCHAIN`/`ELAN_HOME` variables from both projects using
`codex app-server --stdio`, `claude mcp list`, and `agy acp --stdio`. A mock `lean-beam-mcp` comes
first on a private `PATH`. The test makes no model requests and leaves interactive Claude sessions,
proof execution, and native Windows clients outside its scope.

Run `python3 tests/test-agent-plugins.py --elan` with Elan 4.3.0 or newer to check Codex and
Claude Code with real Elan proxies. The fixture links two mock SDKs in a disposable `ELAN_HOME`,
clears `ELAN_TOOLCHAIN` and verifies that `elan which lean-beam` and the plugin's actual server
launch follow each project's `lean-toolchain`. It checks that a standalone wrapper first on
`PATH` works when the SDK lacks Beam and can shadow a bundled server even when SDK lookup
succeeds. It also launches the real Elan proxy from the plugin directory with `ELAN_TOOLCHAIN`
set to simulate Antigravity. The environment forwarding check above covers the actual client.

Before submitting to Claude’s public directory, run
`claude plugin validate --strict --profile directory plugins/lean-beam`. Directory validation
requires a square listing icon (locked at first portal submission) and declared `network.hosts`.
Repository installation works without them.

Codex and Claude declare `mcpServers` inline inside `plugins/lean-beam/.codex-plugin/plugin.json`
and `plugins/lean-beam/.claude-plugin/plugin.json` with `cwd` unset; Antigravity uses
`plugins/lean-beam/.antigravity-plugin/plugin.json` with `plugins/lean-beam/mcp_config.json`.
Codex's portable Agent Plugins format currently defaults `cwd` to the plugin cache and restricts
it to plugin-owned directories, so it does not preserve project-based Elan selection. When changing
manifest formats, repeat the launch test rather than relying only on JSON validation.

When a test copies `tests/save_olean_project`, it excludes the fixture's untracked `.beam`
directory. That directory may contain large machine-local runtime bundles from an earlier run; it
is cache state, not fixture input, and copying it can hide cold-start behavior or exhaust disk
space.

For public CLI failure behavior, pair a cheap typed or parser-level test with the focused wrapper
test that exercises the real command line. Run that focused entrypoint after the final error
assertion is written; a pass obtained before the assertion or through a neighboring suite does not
validate the public wording or exit path.

The LSP surface also has a lightweight coverage registry under
[tests/lsp-coverage](../tests/lsp-coverage). The registry ties every method registered by
[Beam/LSP/Plugin.lean](../Beam/LSP/Plugin.lean) to concrete test pointers and required coverage
tags such as isolation, stale-edit, cancellation, handle lifecycle, and mixed concurrency.
Method-isolated Lean request tests live under
[tests/lean/BeamTest/LSP/Requests](../tests/lean/BeamTest/LSP/Requests), with
[tests/lean/BeamTest/LSP/RequestSurfaceTest.lean](../tests/lean/BeamTest/LSP/RequestSurfaceTest.lean)
remaining as the aggregate request-surface runner.

## Race-Test Discipline

`lake build BeamModel` checks the independent specification library, including proofs for the
[exclusive close-save model](CLOSE_SAVE_MODEL.md). `lake build beam-closing-model-test`
builds that library and its scenario runner; `.lake/build/bin/beam-closing-model-test` runs the
explicit transition schedules. The fast suite includes the runner and its library dependency.
These checks validate the abstract model; the broker's runtime guarantees also require integration
tests.

Race and concurrency regressions should wait for observable state, not for guessed wall-clock
delays. Prefer request IDs plus cancellation acknowledgements, wrapper progress text, registry
files, non-empty response files, and Lean-side sentinel files that prove a slow command reached the
intended phase. Use [tests/lib/beam-wrapper-common.sh](../tests/lib/beam-wrapper-common.sh) helpers
for repeated shell polling patterns. Prefer its JSON assertion helpers for wrapper response checks
so failures print payloads and captured context consistently.

Keep `document_progress` and readiness distinct in assertions. For `lean-beam sync`, `lean-beam save`,
and `lean-beam close-save`, completed progress is part of the diagnostics/save barrier contract.
For other wrapper requests, progress text is a useful synchronization marker only; it is not proof
that the file or request has reached a stronger semantic readiness state.

Fixed sleeps are acceptable only when the behavior under test is explicitly elapsed-time behavior,
such as "the daemon remains live after a short idle interval". When a test is trying to observe
startup, overlap, cancellation, or a stale-state transition, add a bounded polling helper or a
fixture sentinel instead.

## LSP Surface

Primary entrypoint:

- [tests/test-lsp.sh](../tests/test-lsp.sh)
- [tests/lsp-coverage/check.py](../tests/lsp-coverage/check.py) validates LSP coverage metadata
  before the executable LSP tests run.

Current LSP coverage includes:

- interactive file-anchored regressions through [tests/interactive](../tests/interactive) and [tests/lean/BeamTest/LSP/TestRunner.lean](../tests/lean/BeamTest/LSP/TestRunner.lean)
- multi-document and async scenario coverage through [tests/scenario](../tests/scenario) and [tests/lean/BeamTest/LSP/ScenarioRunner.lean](../tests/lean/BeamTest/LSP/ScenarioRunner.lean)
- programmatic scenario API coverage in [tests/lean/BeamTest/LSP/Scenario/ApiTest.lean](../tests/lean/BeamTest/LSP/Scenario/ApiTest.lean)
- shuffled concurrent workload coverage in [tests/lean/BeamTest/LSP/Scenario/StressTest.lean](../tests/lean/BeamTest/LSP/Scenario/StressTest.lean)
- handle API, restart, lifecycle, and nested-failure coverage in [tests/lean/BeamTest/LSP/Handle](../tests/lean/BeamTest/LSP/Handle)
- full registered LSP request coverage through request-family tests under [tests/lean/BeamTest/LSP/Requests](../tests/lean/BeamTest/LSP/Requests), aggregated by [tests/lean/BeamTest/LSP/RequestSurfaceTest.lean](../tests/lean/BeamTest/LSP/RequestSurfaceTest.lean), including `$/lean/todo` and `$/lean/runAt` composition; the agent corpus [tests/save_olean_project/TodoAgentSmoke.lean](../tests/save_olean_project/TodoAgentSmoke.lean) pins one whole-file `todo` item per common proof mistake, with its goal, and a `runAt` solution for each at the item's position, including term placeholders and a handle continued from one
- tactic-sequence parsing in [RunAt/BasicTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/BasicTest.lean): newline- and `;`-separated tactics, comments and nested bullets, more-indented argument continuation, a line break that must end `intro`'s binders instead of naming one after the next tactic, the same text through a `runWith` continuation, rollback of a continuation whose second tactic fails (no successor handle; a non-linear parent stays reusable, a linear parent is consumed), and a clear error for comment-only text
- placeholder probes in the same file: tactics at an unfilled `sorry`, `_`, or `?x` term run against its goal, with its local context and instances, from its first character through its end, inside a tactic proof as well; a hole that elaboration filled keeps the command basis, and a `?_` whose goal a later tactic solved or closed with `sorry` keeps the tactic basis; a stored handle continues goals the tactics leave; placeholder contexts with `let` values, local instances, open namespaces, local notation, and section or header universes; a local introduced by one probe visible only through its stored handle, also across concurrent probes; handles stored at a placeholder invalidated by an edit; and the documented self-reference limitation (a probe may use the declaration being proved, while later declarations stay unknown)
- opt-in profiling in [ProfileTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/ProfileTest.lean): timed tactic and asynchronous command execution, failure evidence before rollback, placeholder and handle continuation, concurrent trace isolation, cancellation and edits, bounded non-rendering trace projection, late roots after early fine-grained work, duration retention with ancestor closure and stable ties, visit exhaustion, filtering heartbeat-clock nodes using recorded options, source-level profiler overrides, documented/attributed declaration boundaries, and restoration of visible profiler options. [ProfileContractsTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/ProfileContractsTest.lean) covers direct, scoped and macro-expanded trace assertions, unexecuted quoted syntax, deferred realization, mandatory profiling on successor handles, and rejected linear calls preserving their handles. [ProfileSummaryTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/ProfileSummaryTest.lean) checks inclusive path ranking, selection of substantial inner members past wrappers but before tiny leaves, the half-duration boundary and zero-duration cases, branching and partial trees, separate collapsed/omitted counts including undisplayed tails, observed phases, selected headers rendered once with their context, output capture and Unicode clipping without marking the projection truncated, unchanged timing, and cancellation between formatters. The resource-limit cases in `RunAt/BasicTest.lean` also cover profiled direct probes and both handle continuation modes
- auxiliary-declaration conformance in [AuxiliaryDeclarationTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/AuxiliaryDeclarationTest.lean), comparing `runAt` with identical tactic replacements through ordinary LSP document edits, including private and nested proofs, stored-handle branches, and failure isolation
- proof-context combinations in the same fixture: universe-polymorphic kernel `decide` and `grind`, rollback within `first`, local instances and dependent induction across handle branches, native computation, `conv` under binders, and bitvector solver success and counterexamples
- available-goal execution in [AvailabilityTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/AvailabilityTest.lean): a later tactic signals entry and waits on a gate; goal inspection and `runAt` must finish before that gate is released, with both synchronous and asynchronous elaboration
- declaration-header universes in [HeaderUniverseTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/HeaderUniverseTest.lean): synchronous proofs use universes absent from their goals and local types, including private, nested, mutual, and handle continuations; paired document edits also preserve Lean's asynchronous unused-universe rejection
- search-style handle workflows in [tests/lean/BeamTest/LSP/Scenario/MctsProofSearchTest.lean](../tests/lean/BeamTest/LSP/Scenario/MctsProofSearchTest.lean)
- parallel multi-sorry workflow coverage in [tests/lean/BeamTest/LSP/Scenario/ParallelGrindBatchTest.lean](../tests/lean/BeamTest/LSP/Scenario/ParallelGrindBatchTest.lean), which queries actionable todos with `$/lean/todo`, validates one `$/lean/runAt` request per returned item, and then mirrors those exact replacements in one atomic batched `didChange`
- lightweight search-workload latency reporting in [tests/lean/BeamTest/LSP/Scenario/SearchWorkloadReport.lean](../tests/lean/BeamTest/LSP/Scenario/SearchWorkloadReport.lean) and [scripts/search-workload-report.sh](../scripts/search-workload-report.sh)

Run the LSP surface when the change touches request semantics, proof-vs-command basis selection, positions, cancellation, handles, stale snapshots, per-request isolation, or any method in [Beam/LSP/Plugin.lean](../Beam/LSP/Plugin.lean).

For proof-execution regressions, compare speculative execution with ordinary Lean elaboration of
the same replacement. Assert the relevant effect as well as goal closure: the auxiliary-declaration
fixture's `fresh_aux` tactic checks an actual declaration-set difference, so a cached lemma cannot
hide a missing creation path. Its handle tests retain one lemma, create different lemmas after
resuming, and check that failed attempts and sibling branches leave the original snapshot intact.
Keep ordinary Lean's own rejection cases as controls; for example, `decide +kernel` rejects a goal
containing free variables in both execution paths.

The source-context and artifact-lifetime invariants are documented beside the implementation in
[RunAt.lean](../Beam/LSP/RunAt.lean). The suggestion regressions in
[SuggestionTest.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/SuggestionTest.lean) exercise fresh
tactic and command probes, then handle continuations with different input text:

- Test shifted ASCII input as well as multibyte document and probe text. Invalid offsets are not
  exclusively a Unicode problem.
- Inspect Lean's typed `TryThisInfo` edits with
  [SuggestionSupport.lean](../tests/lean/BeamTest/LSP/Requests/RunAt/SuggestionSupport.lean). Require
  valid UTF-8 boundaries, round trips through LSP's UTF-16 positions, and a range selecting the
  actual `exact?` source. Rendered suggestion text alone does not establish range correctness.
- Require new command suggestions and errors to survive a continuation from a handle whose
  command already emitted messages. A failed continuation must produce no successor handle;
  the original handle must remain usable for a separate branch.
- Check the real document's goals and disk source remain unchanged, and compare any newly
  published diagnostics with the initial diagnostics.

Require absence of captured panic output as well as success and closed goals: a suggestion
formatter panic can otherwise coexist with an apparently successful tactic result.

The local-recursion tests deliberately distinguish tactic fragments from complete declarations.
Valid tactic-local `let rec` fragments, including postponed terms and nested `have`/`refine` terms,
must return an explicit unsupported diagnostic with unchanged goals and no successor handle. Their
ordinary document replacements must elaborate successfully; a nonterminating control must fail
ordinary Lean's termination check. Command probes must finalize valid recursion and reject the
nonterminating declaration. A discarded recursive branch inside `first` must leave no pending
definitions. The `postpone_exact` fixture tactic uses Lean's postponement API to ensure synthesis
after tactic evaluation is covered by the same failure and restoration boundary.

## Beam Surface

Default Beam entrypoints:

- [tests/test-beam-fast.sh](../tests/test-beam-fast.sh): fast broker stream, barrier, request-contract,
  MCP projection, HTTP bridge, installed stdio smoke, and toolchain registry/matrix coverage
- [tests/test-beam-slow.sh](../tests/test-beam-slow.sh): wrapper, MCP stdio stress and
  multi-toolchain workspace coverage, sandbox-wrapper, and save-replay coverage
- [tests/test-beam-install.sh](../tests/test-beam-install.sh): installer and installed-runtime layout
- [tests/test-beam.sh](../tests/test-beam.sh): aggregate default Beam surface

Additional Beam lanes:

- [tests/test-beam-doctor.py](../tests/test-beam-doctor.py): missing-toolchain and missing-project-marker
  inspection, session output before toolchain probing, selected-session incident reporting,
  preserved recovery evidence, failure exit status, and absence of setup writes
- [tests/test-client-doctor.py](../tests/test-client-doctor.py): isolated client homes, read-only
  snapshots, executable sentinels, typed report/usage distinction and partial-output failure.
  The fast suite runs these checks. [tests/test-client-doctor-native.py](../tests/test-client-doctor-native.py)
  also runs in native SDK jobs, including Windows `.exe` aliases and home discovery. Existing
  system-contract tests execute POSIX execute-bit observation and explicitly unsupported Windows
  permission checks. The installer suite uses
  [tests/test-client-doctor-installed.py](../tests/test-client-doctor-installed.py) against real
  installer output, including OpenCode XDG location parity.

- [tests/test-beam-toolchain-compat.sh](../tests/test-beam-toolchain-compat.sh) `<toolchain>`: exact
  validated or release-line-compatible bundle qualification, admission diagnostics, module save/replay
  (including the required `.ir.sig` companion), and stale-import diagnostic wording compatibility
- [tests/test-worker-memory.py](../tests/test-worker-memory.py) checks that the worker
  observes the Lake project's `-M` setting in the toolchain compatibility suite. To exercise
  the kernel limit locally, use the directory containing the standalone installation's
  `manifest.json` and an exact toolchain from that manifest.

  ```bash
  python3 tests/test-worker-memory.py --installation PATH --toolchain TOOLCHAIN --exercise-limit
  ```

  The same finite proof should succeed at 4096 MiB and produce a memory diagnostic at 768 MiB. The test
  checks a sibling file and recovery after editing the proof. These thresholds were measured
  on Linux x86_64. Memory use varies across SDKs and machines, so CI checks forwarding only.
- [tests/test-save-replay.py](../tests/test-save-replay.py) compares `save` and `close-save`
  with a batch build. It requires replay without rebuilding and checks complete message logs,
  `--wfail`, text lints and code-quality metrics in both ordinary and `module` files.
  It edits open documents and saves twice to catch stale messages or duplicated metrics.
  Native cases compare the generated C and `.ilean` files, check initializer selection across
  overlapping import paths, and run executables with and without a runtime dependency on Lean.
  Both the slow suite and the toolchain compatibility suite supply a test installation.
  For a standalone comparison, pass `--toolchain TOOLCHAIN` and `--installation PATH`.
  Omitting the installation uses the SDK's bundled Beam.
- [tests/test-save-trace-format.py](../tests/test-save-trace-format.py): independent target-Lake
  decoding and artifact-hash verification of a broker-written trace, plus a POSIX file-size-limit
  regression for buffered write failure. Fast and native qualification run it. Repeat
  `--lean-prefix <SDK>` to check the same trace against several SDKs without rebuilding them.
- [tests/test-native-toolchain.py](../tests/test-native-toolchain.py) `<SDK-prefix>`: native
  build/install, relocation, installed-runtime, and save/replay qualification for any supplied SDK
- [tests/test-mcp-conformance.sh](../tests/test-mcp-conformance.sh): external MCP `2025-11-25`
  conformance scenarios over the local Streamable HTTP bridge
- [tests/test-mcp-modern-sdk.sh](../tests/test-mcp-modern-sdk.sh): released official TypeScript
  client interoperability with the real `2026-07-28` stdio server
- [tests/test-mcp-modern-conformance.sh](../tests/test-mcp-modern-conformance.sh): applicable
  `2026-07-28` scenarios from the pinned alpha conformance runner over the test-only HTTP bridge

Current Beam coverage includes:

- fast Beam daemon smoke, broker stream ordering, save-stream, wrapper-readiness codec checks,
  buffered TCP framing and receive cancellation,
  backend-startup failure with provisional backend cleanup, tracked-diagnostic dedup,
  exact broker request-handle lifetime, identity-matched daemon-generation probes, terminal shutdown
  response delivery, framed errors for oversized initial requests and the first-message timeout,
  shutdown after the requesting TCP client resets its connection, protocol tests,
  and validated-toolchain/release-line CI policy consistency through
  [tests/test-beam-fast.sh](../tests/test-beam-fast.sh)
- wrapper coverage through [tests/test-beam-wrapper.sh](../tests/test-beam-wrapper.sh), which reports
  focused probe, runtime, sync/save, handle, and diagnostic slices independently
- focused daemon lifecycle coverage in [tests/test-beam-wrapper-daemon.sh](../tests/test-beam-wrapper-daemon.sh),
  including the no-implicit-start contract, duplicate-owner rejection, authenticated generation
  probes, interruption of a request whose authenticated endpoint stops reading during send,
  mode-`0700` session-directory and mode-`0600` descriptor publication, rejection of symlinked or non-private
  existing session paths without mutating their targets, stable missing-path canonicalization,
  wrong-root status classification and recovery rejection with
  byte-for-byte descriptor preservation, unauthorized-shutdown rejection without listener teardown, oversized-frame
  and first-message limits, cross-root
  unsafe-registry preservation that does not affect the daemon
  serving the other root, configuration-drift preservation of the owner and active request,
  typed two-installation control refusal and literal execution of the owning installation's stop
  remedy with the other installation first on `PATH`,
  explicit stop, committed-state reporting after shutdown delivery failure, cancellation of requests
  active during shutdown or owner loss, exact-generation cleanup that preserves a replacement
  registry, wait/status guidance for repeated stop after unconfirmed shutdown, a published draining fence while
  a daemon is paused, rejection of attachment or replacement while that generation remains
  published, forced process-group cleanup of the daemon and its backend, explicit recovery of an
  exact retained shutdown record only after the fixture has independently settled its producers,
  holder reporting and recovery-required projection after an unexpected daemon crash, abrupt owner
  death through inherited-pipe EOF,
  read-only crash-fence lookup, four-state status projection, ambiguity-safe human root inference,
  explicit-root lifecycle commands, exact-generation non-signalling recovery, exact session-directory
  selection, and self-termination after the project worktree disappears without recreating it
- Linux-only PID-isolated sandbox wrapper coverage in [tests/test-beam-wrapper-sandbox.sh](../tests/test-beam-wrapper-sandbox.sh),
  including cross-namespace endpoint attachment, duplicate-owner rejection, a paused owner without
  time-based expiry, explicit stop, killed-owner EOF cleanup, fail-closed preservation of an
  unavailable foreign-domain descriptor before explicit recovery, distinct generation identity,
  and the absence of legacy lease/retirement artifacts
- zero-build save replay, structured-setup support, batch-only-argument rejection, and stale-save
  race coverage in
  [tests/test-beam-save-olean.sh](../tests/test-beam-save-olean.sh)
- install flow, installed runtime layout, manifest metadata, exact/compatible construction targets,
  shell/Lean owned-root marker parity, required artifact and executable-mode validation,
  complete immutable installation reuse, incomplete-manifest rejection,
  `doctor`, installed-state pruning, and installed MCP wrapper coverage
  in [tests/test-beam-install.sh](../tests/test-beam-install.sh), with focused prune safety and
  invalid-runtime identity cases in [tests/test-beam-prune.sh](../tests/test-beam-prune.sh).
  Fast and native SDK qualification also run `beam-prune-lock-test` for cleanup before and after
  PID initialization, immediate reacquisition, untouched contending locks, and preservation of
  typed operation and cleanup failures without recursively deleting unexpected contents.
  [tests/test-install-lock.sh](../tests/test-install-lock.sh) covers shell installer exit statuses,
  lock and staging cleanup failures, preserved contents, and success reporting after lock release.
  The installer suite also runs [tests/test-installation-construction-native.py](../tests/test-installation-construction-native.py):
  two cache-disabled two-target constructions for the independent rebuild comparison, followed by a
  fixture-owned Lake cache populated and reused across the legacy-state, later-target failure, and
  additive-update cases.
  The cache stays inside the fixture's temporary root. Compiler qualification, installed hashes,
  immutable generation reuse, and failure publication checks remain active; retained artifacts
  are rehashed after the warm, failure, and additive-reuse cases and must have independent inodes.
- MCP protocol-family selection, projection, modern and legacy stdio, HTTP bridge, installed smoke, released
  official-client interoperability, and external legacy/modern conformance coverage

Run the Beam surface when the change touches broker protocol or transport, request/progress/diagnostics streams, daemon session or restart logic, wrapper CLI behavior, installation lookup or construction, install layout, `doctor`, save replay, save barriers, and MCP.

For save-only work, use [tests/test-beam-save-olean.sh](../tests/test-beam-save-olean.sh) as the
local development loop. The slow and aggregate Beam suites remain useful CI or pre-release signals,
but save replay by itself does not require running them locally.

Focused stdio, wrapper, and save scripts consume a complete installation through
`BEAM_TEST_INSTALLATION`. It must include both the repository-pinned toolchain and the toolchain
in `tests/save_olean_project/lean-toolchain` when a scenario uses both. For an existing standalone
installation constructed with those targets:

```bash
export BEAM_TEST_INSTALLATION="$(cd -P "$HOME/.local/share/beam/current" && pwd)"
python3 tests/test-mcp-stdio.py --iterations 1 --restart-cycles 1 --timeout 60
```

`tests/test-beam-slow.sh` constructs its own complete installation before invoking these scripts.
The fast and MCP interoperability suites instead use a non-shipped staging fixture for their
same-compiler transport tests; this is not cross-compiler construction qualification. Test launchers
do not restore removed component-selection flags or allow runtime provisioning.

The fast suite runs [tests/test-lake-save-preflight.py](../tests/test-lake-save-preflight.py) against
the target-built Lake helper. Package and library `moreLeanArgs` must fail before a dependency-fetch
marker is written, even with a stale source hash. A structured `leanOptions` control must reach
that marker. The broker save-stream test checks that these setup errors retain the completed sync
verdict and progress through both save and close-save.

The fast suite runs [tests/test-save-finalization.py](../tests/test-save-finalization.py) against
the non-shipped daemon fixture and the real Lean plugin. Explicit helper readiness/release gates
cover changed and identical-text replacements after artifacts commit, exact and unchanged
closures, retained replacement handles, historical saves, absent documents, and workspace loss.
A prepare-helper gate also verifies that a stale basis preserves the preceding trace and
artifacts before save dispatch. Both native fixture gates run after the helper's ownership
handshake, wait at most 25 seconds for explicit release, and use no production test hooks.
The prepare gate precedes real preparation; the identical-text replacement retains the source
bytes and modification time. Pure document-state tests cover ordered acceptance identity and
refused late progress; protocol and MCP projection tests retain committed failure evidence.

The fast suite also runs [tests/test-lake-helper-lifetime.py](../tests/test-lake-helper-lifetime.py)
against the actual staged daemon and a non-shipped helper client. A fresh public `lean-beam serve`
holds Lake evaluation behind a latch for over 31 seconds, then releases it and checks completed
`sync` progress and save readiness. Before release, stderr must explain that configuration is
loading while stdout contains no readiness result. Flushed stdout/stderr fragments without a
newline must reach stderr before the helper's release gate, including non-TTY cases without
forced progress. CLI interruption and owner loss exercise cold-load cleanup.
With `BEAM_PROGRESS=1`, the same held `serve` receives periodic raw output for eight seconds and
must suppress redundant waiting reminders during that output. Reminders must resume once output
goes quiet, with no reminder before five seconds and at least five seconds between reminders.
This reuses the existing 31-second hold rather than adding another slow test scenario.
Normal stop must report acknowledged shutdown without a warning, and both stop and interruption
must release the owner pipe without forced daemon termination. The foreground owner still has
the same 15-second exit assertion.
The existing CLI daemon unit executable also checks strict text-event decoding, preservation of
accepted text before the terminal response, and execution cleanup while a gated writer remains
blocked. Cancellation must reject pending and late optional output; required diagnostic overflow
must fail delivery explicitly.
The portable `beam-backend-process-test` executable checks raw pipe capture, short flushed UTF-8
fragments, bounded overflow and omission markers, and cancellation of an active output flood.
Both the fast suite and native toolchain jobs run it, including Windows and macOS native jobs.
The MCP output fixture checks repeated empty-buffer wakeups, a completion tail behind a blocked
writer, shared storage including escaped envelope metadata, legacy delivery-time log filtering,
immutable modern logging, and cancellation/reuse. The real helper fixture requires raw output
notifications before the helper is released in both MCP protocol families.
In the standalone fast suite, the held CLI fixture also clones a local git dependency and checks
that normal Lake information and warnings remain visible while trace entries are hidden. Native
qualification keeps its forbidden-Git shim active and runs the helper lifecycle and streaming
cases without that dependency. CLI presentation tests put omission
markers on separate lines and recover from truncated UTF-8 lines spanning multiple chunks.
The fixture also checks completed requests, abrupt helper exit with a live descendant, explicit
external watchdogs, cancellation, and parent death, then cancellation/drop and
EOF shutdown through both legacy and modern MCP. Save preparation is also cancelled with a
retained document/backend after its Lake configuration changes; one modern MCP case holds that
helper for over 31 seconds before cancelling it. Independent CLI and MCP cases run concurrently
so these real-time checks overlap. A stalled configuration records helper and
descendant PIDs before cancellation, so an unrelated early error cannot satisfy the test. The
external watchdog bounds the fixtures; loading the server environment and preparing a save have
no fixed production deadline. Save-trace finalization runs locally in the broker. Run this fixture on
Windows and macOS as well as Linux when changing the native process-job implementation. Native
toolchain qualification invokes the same fixture with `--native-prefix` against the relocated SDK
and checks both native C objects when switching compilers through the isolated native build cache.

The user-facing installer behavior, write locations, MCP registration paths, and toolchain options
are documented in [SETUP.md](SETUP.md). The notes below cover maintainer test fixtures and
offline validation knobs.

`tests/test-beam-install.sh` uses fresh fake homes, so first runs may otherwise download Lean
toolchains repeatedly. By default it opportunistically pre-seeds each fake `ELAN_HOME` with symlinks
to matching toolchains already present in the host elan cache. Set
`BEAM_INSTALL_TEST_PRESEED_ELAN=0` to force fully fresh fake homes, or set
`BEAM_INSTALL_TEST_PRESEED_ELAN=require` when working on a slow/offline connection and you want the
test to fail fast if an exact validated toolchain is missing from the host cache.

Installer tests should keep filesystem side effects inside their fake homes and owned temp roots.
Use [tests/lib/install-fixtures.sh](../tests/lib/install-fixtures.sh) for installer-specific
fixtures and [tests/lib/tmp-guards.sh](../tests/lib/tmp-guards.sh) for generic shell-test cleanup
guards. New tests that remove temp paths should declare their expected `/tmp` prefix explicitly and
use the guard helpers instead of raw `rm -rf`; the helpers also allow the nested
`/tmp/beam-validate-*/tmp/...` layout used by [scripts/validate-defensive.sh](../scripts/validate-defensive.sh).

The installer and compatibility tests read toolchain registries through
[tests/lib/toolchain-registry.sh](../tests/lib/toolchain-registry.sh). The reader trims surrounding
whitespace (including CRLF endings) and skips blank lines and whole-line comments, matching the
installer. It preserves entry order and contents for the existing policy checks.
Both suites check the read status before setup and stop on failure, including reads that emit partial
output before failing. An unlisted toolchain remains distinct from a registry read failure.
The installer's own registry loaders also check read status before consuming entries or planning an
install. Read failures preserve the underlying diagnostic on stderr and identify the policy file to
restore from the same Beam revision or make readable. Installation stops before the plan, builds,
or filesystem changes.

Run `python3 tests/test-toolchain-registry.py` to check normalization, read failures, and
installer policy rejection without building Lean. These fast tests own retired-toolchain rejection
against the checked-in registries, malformed registry entries, release-line install planning, and
noninteractive write confirmation. Their installer fixtures invoke the real entrypoint with fake
homes and guarded setup commands; valid inputs stop at the write-confirmation boundary. The
installer suite retains interactive approvals, filesystem ownership checks, and installation tests.

For slow or offline validation, pre-seed the host elan cache before running installer tests. A
typical setup is:

```bash
. tests/lib/toolchain-registry.sh
beam_test_read_registry_entries validated-lean-toolchains |
  while IFS= read -r toolchain; do
    elan toolchain install "$toolchain"
  done

BEAM_INSTALL_TEST_PRESEED_ELAN=require bash tests/test-beam-install.sh
```

The save suite also runs [tests/test-beam-deferred-save.py](../tests/test-beam-deferred-save.py).
It uses the oldest supported Lean release pinned by `tests/save_olean_project/lean-toolchain`.
All supported releases provide deferred compilation. The wrapper, LSP and native distribution
tests exercise its rejection unconditionally. The wrapper test checks both Lake options and declaration-scoped
`compiler.postponeCompile`: sync must report the unsupported readiness reason, both save commands
must reject the checkpoint, and every prior artifact and the Lake trace must remain unchanged.

The slow suite runs [tests/test-beam-checkpoint-hashes.py](../tests/test-beam-checkpoint-hashes.py)
against its constructed installation. It covers `save`, `close-save`, both commands with module
companions, and both commands with an output-hash removal error. After weakening a provider's
theorem, the first ordinary incremental consumer build must reject the unchanged consumer; no
clean, forced build, or hash repair precedes that verdict. The fixture checks invalidation of
written output hashes, preservation of unrelated hashes, and removal of backup/staging paths
before owner shutdown. Hash-removal errors must preserve canonical bytes and leave no final trace.
For a focused run, supply `--installation PATH --toolchain TOOLCHAIN`, optionally `--case CASE`;
`--keep NEW-DIRECTORY` retains the evidence and requires a directory that does not yet exist.

The slow suite also runs [tests/test-save-import-basis.py](../tests/test-save-import-basis.py),
which rebuilds imports outside Beam after a file worker loaded them and requires `save` or
`close-save` to refuse with `saveImportsChanged` while Lake keeps treating the importer as out of
date. Cases cover a direct import, a transitive change behind an unchanged direct `.olean`, a
non-`module` importer of a module-system dependency's private body, a root namespace split across
two packages, a rejected `close-save` that keeps the document, its handle and the previous
checkpoint, a dependency saved through Beam, repeated saves with unchanged imports, an owner
whose inherited `LEAN_PATH` already names the project's library directory, and an unchanged
dependency re-saved under a Lake `srcDir`, which only the publication record of its Lake module
name can refuse. The `$/beam/importBasis/capture` and `$/beam/importBasis/check` LSP tests cover the Beam-save fence, a later capture of
a reused header environment, and a failed capture that must stay unknown after a body edit;
`tests/lean/BeamTest/LSP/ImportBasisStateTest.lean`, run by `tests/test-lsp.sh`, injects a capture
whose collection throws and requires a later capture of the same environment to stay unknown; the
broker's `PublicationClaimTest` checks that a promotion stays
recorded after its document closes. For a focused run, supply
`--installation PATH --toolchain TOOLCHAIN`.

`lake exe beam-transaction-test` checks reverse recovery order, typed original and recovery errors,
and commit-cleanup failures. Fast and native-toolchain suites run it. The broker's
`beam-publication-test` runs in Fast and native-toolchain suites and owns real-filesystem backup,
replacement, restoration, and cleanup-failure coverage. It checks a real obstruction at the last
output hash and requires all output hashes to be absent before the first canonical replacement.
LSP save scenarios check complete
ordinary and module families, partial private preparation failure, invalid output shapes, and
concurrent disjoint attempts. Optional bitcode checks run when the compiler has an LLVM backend;
otherwise the scenarios explicitly report that bitcode is unsupported.

Use [tests/test-beam-toolchain-compat.sh](../tests/test-beam-toolchain-compat.sh) to validate one
supported bundle lane at a time. The module-save case requires and removes the batch-produced IR
signature, edits `SaveSmoke.ModuleB`, and saves it through `close-save`. It checks the complete artifact
family and requires `lake --no-cache build -v SaveSmoke/ModuleB.lean` to replay the saved outputs;
`CheckModuleB.lean` then imports the saved definition and checks its new value.
`lake --no-cache build checkModuleBNative` compiles and links a consumer that calls the saved
`@[noinline]` definition; running it must print the new value. The lane also checks
that Lean's stale-import diagnostic wording
still matches Beam's temporary text-based detector while the structured Lean stale-dependency API is
pending. If bundle installation stalls on a slow machine, raise
`BEAM_TOOLCHAIN_COMPAT_TIMEOUT` from its default 600 seconds. On failure, the test prints the fake
home, agent homes, bundle directory, platform, and captured build/bundle/stale-diagnostic
log tails so the bundle or stale-diagnostic state can be diagnosed from the test log. Set
`BEAM_TOOLCHAIN_COMPAT_KEEP_TMP_ON_FAILURE=1` to preserve the fake roots for local inspection after
a failed run.

## Test fixture infrastructure

[PipeLineReader](../tests/lib/pipe_lines.py) keeps one byte buffer for a subprocess stdout stream.
Fast's embedded client, the HTTP bridge, and the main MCP test client use it. The main client's
paused manual reads and continuous reader share that buffer. Only one consumer may read at a time;
starting the background reader transfers consumption without losing read-ahead. A dedicated reader can block on all supported platforms. Deadline reads use POSIX pipe
readiness. Framing tests cover combined messages, partial UTF-8, deadlines, and unterminated EOF.

The save-replay shell fixture binds its commands to the project with
[beam_test_project_command](../tests/lib/project-sdk.sh). It resolves `lean` or `lake` through Elan
in the fixture directory, with inherited `ELAN_TOOLCHAIN` cleared for that observation only. The
SDK used to build Beam can differ from the fixture's SDK; putting it first on `PATH` must not choose
the replay oracle. Selection failure is an error, with no fallback to an ambient command.

The save-replay fixture uses one owned scratch workspace. It stops and collects its owners before
removing successful scratch state. Failure preserves the workspace and copies a small evidence
packet to `.beam/test-failures/`: compiler commands and revisions, the installation manifest,
scenario/owner logs, and the trace/setup/hash records captured before exact-target replay. Scenario
logs remain in the workspace through assertion failures and are removed only with successful
workspace cleanup. The workspace tests use `$BEAM_VALIDATION_ROOT/tmp` under defensive validation
and `/tmp` otherwise, matching the shared ownership guards. The pre-replay inventory records artifact
hashes and modification times, since a failed replay check may already have rebuilt those files.
Evidence-copy failure reports the retained workspace and preserves the original test exit status.

Fast, Slow, and the combined macOS job upload `.beam/test-failures/` through the shared
[test-evidence action](../.github/actions/test-evidence/action.yml). Packets contain diagnostic data,
not SDK or compiled-artifact copies, and are retained for 14 days. For local defensive validation,
use `--keep-root` to keep the enclosing clone as well as the inner failed workspace. Remove only
the printed owned scratch directory after the evidence is no longer needed.

The native system-contract fixture checks non-following entry classification for ordinary files,
directories, file links, Windows junctions, dangling links, missing paths, invalid paths and
observation errors (plus FIFOs on POSIX). It checks that selector fallback requires a usable
project directory, registry/session admission rejects linked leaves before canonicalization, and
Windows publication rejection preserves existing links, their targets, trace bytes and output hashes.
On POSIX, injected publication failures check restoration of original non-directory entries, including
live and dangling file links and FIFOs. The fixture requires the injected failure to be reached before
checking rollback, so an earlier backup error cannot satisfy the preservation assertions.
Unknown Windows reparse tags remain distinct from ordinary files. Private-directory admission
continues to reject all reparse points under its stricter policy.
The Windows runner must allow file symbolic-link creation; these controls do not replace file
links with ordinary copies or skip the no-follow assertions when that prerequisite is missing.

`python3 tests/test-session-remedies.py` runs in the fast suite and against the installed native
SDK. It checks owning-installation command generation, exact root/session selectors, Unicode and
apostrophes, and native argument transport of control characters, trailing backslashes and empty
arguments. It executes read-only status against a fixture-owned absent session; it does not execute
conditional recovery or infer producer settlement from a remedy.

## Native Toolchain Qualification

[tests/test-native-toolchain.py](../tests/test-native-toolchain.py) takes an SDK prefix and checks
build/install, relocation, provenance, installed CLI/MCP execution, module save/replay, native
consumers, and rejection of foreign or incomplete runtimes. Release and nightly CI use the same
assertions and reporting; see [release qualification](TOOLCHAIN_BUNDLING.md#release-qualification)
for the build integration contract.

The fixture installs and relocates the SDK into distinct paths containing spaces and Unicode,
then exercises CRLF sources, inferred project roots, save/replay, native consumers, and MCP stdio.
The native build also checks `BeamTest.PathBoundaryTest` compile-time assertions for filesystem
roots, native separators, Unicode module names, and sibling-prefix rejection. The fast CLI tests
import those same assertions.

Windows construction uses the configured native SDK headers. Before construction, relative
system-include and Clang-resource directories vary independently between two caller directories
(A → B → A); both native objects' dependency hashes must change for B and return for A.
Compiler header fixtures use junctions to the official headers without copying them.

Every installed Windows entrypoint runs with only the relocated SDK's `bin` directory and Windows
`System32` on `PATH`. POSIX runtime checks retain traps for Elan and other provisioning commands.
Fixture creation invokes the captured Elan executable in a separate environment sharing the
fixture-owned `ELAN_HOME`. Selector, MCP, and helper-lifetime checks retain runtime isolation.
Windows qualification also checks that rejecting a non-private session directory preserves its
DACL, sentinel bytes, and directory entries. Owner shutdown attempts are bounded and preserve an
existing scenario failure; the separate helper-lifetime tests check descendant settlement.

Each invocation prints its unique scratch directory under `.native-test/` (`--scratch` overrides
the parent). Its `qualification.json` records SDK and Beam identity, source dirty status, platform,
and test options. The result starts as `running`, becomes `passed` or `failed` on completion, and
may remain `running` after interruption. Reports are published by atomic replacement. A failed
update preserves the previous complete record; failure to publish the final success report fails
the command. Failure-report I/O preserves the original test error.

Failed SDK probes retain earlier observations. Failure reports include the traceback and captured
subprocess timeout output; commands are printed as they run, and command failures include captured
stdout/stderr. Scratch directories remain available for diagnosis, and reruns create new directories.
Native CI jobs, including the combined macOS job, retain reports and owner/runtime logs on success
or failure, including `.beam` JSON records, without uploading SDK copies or build outputs.
[test-native-provenance.py](../tests/test-native-provenance.py) covers report failure paths alongside
construction provenance without downloading or building Lean.

For local filesystem isolation, the existing [defensive validation wrapper](../scripts/validate-defensive.sh)
can run the command in a clone:
`bash scripts/validate-defensive.sh --keep-root -- python3 tests/test-native-toolchain.py "$lean_prefix" --crlf`.
The wrapper prints its retained root; SDK relocation may require extra disk space when the clone
and installed SDK are on different filesystems.

## Nightly Qualification

[Lean Nightly](../.github/workflows/nightly.yml) runs daily, on relevant pull requests, and through
manual workflow dispatch on Linux. It selects and installs the latest published dated nightly once,
or accepts an explicit `leanprover/lean4-nightly:nightly-YYYY-MM-DD`, then invokes the native
qualification command above. Mutable aliases are rejected. Selection details are retained under
`.native-test/selection/`, including the dated tag before installation starts.

The workflow clears inherited `ELAN_TOOLCHAIN`, `LEAN_SYSROOT`, and `LAKE_CACHE_DIR` values and
leaves the repository's `lean-toolchain` and public toolchain registries unchanged. Keep the lane
advisory rather than a required branch-protection check: an upstream nightly regression can affect
otherwise unrelated Beam changes. A passing run qualifies that exact Beam revision and SDK;
it does not admit the SDK to stable support. Native release CI covers supported platforms;
nightly qualification remains one Linux job. Standalone installation and mixed-toolchain workspace
coverage stay in their existing suites.

To reproduce a run, use a dedicated checkout and the tag recorded by CI:

```bash
unset ELAN_TOOLCHAIN LEAN_SYSROOT LAKE_CACHE_DIR
elan toolchain install leanprover/lean4-nightly:nightly-2026-10-19
lean_prefix="$(elan run leanprover/lean4-nightly:nightly-2026-10-19 lean --print-prefix)"
python3 tests/test-native-toolchain.py "$lean_prefix" --crlf
```

## Save Replay Timeout Investigation

[tests/test-beam-save-olean.sh](../tests/test-beam-save-olean.sh) includes a save-race case
that injects a slow Lean command into `SaveSmoke/B.lean`. The command writes
`LEAN_BEAM_SAVE_RACE_SENTINEL` when elaboration reaches the intended race window, then sleeps long
enough for the shell test to edit the source file while `close-save` is still in flight.

If the sentinel is not written before `BEAM_SAVE_RACE_SENTINEL_TIMEOUT` (default 60 seconds), the
test now dumps the active save PID, runner CPU/platform context, Beam/Lean process snapshot, current
`SaveSmoke/B.lean`, the sentinel file state, daemon registry, daemon log tail, and captured save
stdout/stderr. The race and cancel-sentinel cases start their daemon with broker trace enabled by
default (`BEAM_SAVE_RACE_BROKER_TRACE=1`) and a diagnostics-barrier watchdog
(`BEAM_SAVE_RACE_WAIT_DIAGNOSTICS_WATCHDOG_MS=10000`) so macOS/low-core stalls preserve useful
phase information in the daemon log.

## MCP Stdio Timeout Investigation

When investigating MCP stdio timeouts, prefer the focused descriptor-bound sync repro before
rerunning the full smoke suite:

```bash
lake build Beam.LSP:shared beam-daemon lean-beam-mcp
PYTHONDONTWRITEBYTECODE=1 python3 tests/test-mcp-stdio.py \
  --scenario progress-sync \
  --repro-runs 100 \
  --timeout 30 \
  --slow-threshold 5 \
  --server-trace
```

That scenario runs `lean_sync` with an explicit workspace descriptor and a progress token, then
checks the resulting progress notifications. On failure, the
timeout report includes the client label, pending request parameters, recent completed requests,
recent server requests received from `lean-beam-mcp`, recent notifications, runner CPU/platform
context, relevant CI and Lean thread env vars, the stderr tail, and a Beam/Lean process snapshot.

For the same-process concurrency contract, run:

```bash
lake build Beam.LSP:shared beam-daemon lean-beam-mcp
PYTHONDONTWRITEBYTECODE=1 python3 tests/test-mcp-stdio.py \
  --scenario concurrent-dispatch \
  --timeout 40
```

This scenario covers out-of-order tool responses, exact string/numeric request-ID separation,
duplicate active-ID suppression, repeated asynchronous request-ID reuse after terminal responses,
exact modern and legacy broker cancellation, per-request progress ordering, deterministic overlap
between a gated request in one workspace and a fast request in another, single-flight first use,
simultaneous cold first use of distinct roots, stateless multi-root isolation, protection of started
cache evictions with ordering on both sides of the global fence, lazy recreation, and EOF cancellation and
teardown. The full stdio suite also checks modern request-ID reuse, synchronous and workspace-control
closed-output teardown, and rejects a proof handle carried across an MCP process restart.
`run_output_limit_isolation` exceeds the 8 MiB response limit while another workspace executes;
only the oversized request receives an output-limit error, and the session remains usable.
`run_admission_overload` sends 40 calls while the first 32 are gated, requires eight individual busy
errors before releasing the gate, then checks all admitted results and a later protocol request.
`run_diagnostic_overflow` syncs 150 errors behind a blocked writer, resumes reading one message
every 20 ms, and requires a retained diagnostic prefix, an explicit omission count, and continued
session usability. `BeamTest.Broker.McpOutputTest` deterministically fills the separate rejection
reserve, verifies backpressure without session failure, and drains output to resume admission.
Complete rejection saturation intentionally delays stdin cancellation and EOF observation.
`run_blocked_stdout_eof_cleanup` holds stdout open and unread while a completed 512 KiB response
blocks its writer, with another completed response, a protocol reply, and a protocol error waiting
for delivery. It checks successful runtime close and Lean file-worker termination before stdout
reading resumes, both with and without a workspace eviction queued behind those responses. EOF
cancels that queued eviction. Reading then resumes to check terminal response order and successful
exit. The eviction case also queues an ordinary sync request whose elaboration would write a marker:
EOF must cancel it before execution, leaving no marker or response. A fresh MCP client then syncs
that module to check that the marker fixture actually executes.
`BeamTest.Broker.McpRuntimeLifetimeTest` additionally gates a started eviction after workspace
removal commits. EOF must begin teardown of another workspace before that gate opens; the eviction
retains its committed result, and its late cleanup cannot reopen the closed MCP session.
The test stays below full rejection saturation and does not require exit while stdout is blocked. The slow
Beam suite runs
`--scenario multi-toolchain-workspaces` after installing both fixture toolchains and verifies that
one MCP process keeps both project-specific Lean sessions active.

If this scheduler-sensitive timeout appears on an unrelated CI PR, copy the timeout headline and
diagnostic excerpt to [#110](https://github.com/leanprover/lean-beam/issues/110) so repeated
occurrences can be correlated in one place. Include the PR URL and branch, failing run URL, failing
job URL, job name, runner OS/arch, run attempt, commit SHA, failing test or scenario, relevant
request/progress or sentinel diagnostics from the log, and the rerun URL plus whether it passed or
reproduced.
The optional `--server-trace` flag enables opt-in `lean-beam-mcp` and broker trace lines in that
stderr tail without changing normal test stderr expectations. To look for scheduler-sensitive
behavior locally, prefer a low-core or CPU-contended run. On a large local machine, run CPU load in
one shell:

```bash
stress-ng --cpu 24 --timeout 90s --metrics-brief
```

Then run the focused scenario in another shell while the stressors are active.

For the scheduler-sensitive progress-smoke path that has reproduced timeouts locally, use the
parallel repro scenario while the stressors are active:

```bash
PYTHONDONTWRITEBYTECODE=1 python3 tests/test-mcp-stdio.py \
  --scenario progress-smoke-parallel \
  --parallel-workers 8 \
  --repro-runs 10 \
  --timeout 30 \
  --slow-threshold 5
```

Set `--server-trace` to add MCP/broker trace lines to the timeout dump, and set
`LEAN_BEAM_BROKER_WAIT_DIAGNOSTICS_WATCHDOG_MS=10000` to emit an opt-in broker trace if a
`waitForDiagnostics` barrier is still pending after that many milliseconds. The slow Beam suite
runs the stdio stress harness with `BEAM_MCP_STDIO_TIMEOUT` defaulting to 60 seconds, enables
`BEAM_MCP_SERVER_TRACE=1` for the stdio harness by default, and sets the diagnostics-barrier watchdog
to `BEAM_MCP_STDIO_WAIT_DIAGNOSTICS_WATCHDOG_MS=10000`. Set `BEAM_MCP_STDIO_SERVER_TRACE=0` only
when intentionally checking the quiet stderr path. Keep `--timeout 30` for local repro attempts
unless you are specifically checking the CI budget. Focused wrapper tests, including
`tests/test-beam-wrapper-daemon.sh`, consume a preconstructed `BEAM_TEST_INSTALLATION`; see
[the Beam test setup](#beam-surface).

The fast, installer, and native toolchain suites run `tests/lib/installed-mcp-smoke.py` against
their installed wrapper or relocated native executable. It reuses the external `McpClient` from
`tests/test-mcp-stdio.py`, starts separate servers for MCP `2026-07-28` and `2025-11-25`, and checks
discovery or initialization, an explicitly workspace-bound `lean_sync`, the missing-file error
path, and zero exit after stdin EOF. Valid sync progress need not have `done: true`; diagnostics
and artifact readiness have separate sync/save coverage. Quiet runs require empty stderr; the
native driver also repeats the check with server tracing enabled.

`python3 tests/test-installed-mcp-smoke.py` exercises that client over real fixture pipes. Cases
cover interleaved notifications, coalesced and fragmented responses, partial frames, malformed
response/progress fields, notification floods, stderr draining, early/nonzero exits, and stalled
EOF shutdown. A notification does not reset a request's deadline. These fixtures test the external
harness rather than embedding a second client or process supervisor in the MCP server.

`BEAM_MCP_SMOKE_TIMEOUT` sets each smoke request's response timeout (60 seconds by default), and
`BEAM_MCP_SMOKE_SHUTDOWN_TIMEOUT` sets the EOF wait (30 seconds by default). The suites run the
smoke client under `tests/lib/process_watchdog.py`, with `BEAM_MCP_SMOKE_WATCHDOG_SECONDS`
defaulting to 600 seconds. This external watchdog covers stalls beyond those individual waits,
including blocked I/O. The MCP protocol test executable has a separate 240-second external
watchdog configurable with `BEAM_MCP_PROTOCOL_TEST_WATCHDOG_SECONDS`.

The watchdog captures stdout/stderr in files and reads at most the final 1 MiB of each, so inherited
writers cannot keep output collection waiting for EOF. This bounds the returned strings, not disk
usage: the temporary capture files can grow while the command runs. On timeout it exits 124 after
cleanup, targeting only its owned POSIX process group or its Windows process tree through
[`taskkill /PID ... /T /F`](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/taskkill).
Process creation is outside the wait deadline; cleanup has separate five-second bounds for the
Windows tree-termination command and direct-child reaping. `python3 tests/test-process-watchdog.py`
checks successful logging, nonzero exit, bounded returned output, and timeout with inherited output,
a partial response, and actual descendant termination. The `native-toolchain (windows-latest)`
CI job runs this qualification before building the native distribution.

`python3 tests/test-runtime-boundary.py` checks the transitive imports of shared identity,
configuration, session, and MCP execution modules. It rejects dependencies on installation layout,
SDK discovery, managed bundle resolution, or application startup. The fast suite runs this guard.
`python3 tests/test-installation-construction.py` passes an owned cache-linked input through
`Construction.stageOutput`. It checks that the staged file has an independent inode and matching
bytes, and that changing it leaves the build output and cache alias intact. The installation staging
fixture also uses this production helper to copy its already-built outputs.
Its environment-policy check resolves the SDK once through the compiler named by `LEAN`, or
`lean` on `PATH` when `LEAN` is absent. Bare compiler names are resolved against the supplied
`PATH` before execution on both Windows and POSIX. Regression cases cover ordinary `PATH`
selection, failure for an unusable compiler on `PATH`, explicit selection despite that unusable
compiler, and failure without fallback when the explicit compiler is missing.
For a focused run, use `lake build beam-installation-construction-test`, then
`python3 tests/test-installation-construction.py`.
`python3 tests/test-installation-entrypoints.py` checks every embedded topic against its Markdown
source through the installed CLI and both MCP toolsets with an unavailable project SDK.
`python3 tests/test-skill-budget.py` limits both the [agent skill](../plugins/lean-beam/skills/lean-beam/SKILL.md)
and [embedded guide](workflow/guide.md) to 5,000 bytes each and other topics to 16,000 bytes each.
`McpProjectionTest` enforces character and serialized `tools/list` JSON byte budgets for both the
`full` and `core` MCP toolsets; both run in the fast suite.
`python3 tests/test-mcp-application.py` runs discovery from independent frontend payloads copied
from fresh and simulated cache-linked inputs. It retains the frontend's shared libraries but removes
the installation manifest and target runtimes, and points `BEAM_HOME` at a missing directory.
Discovery must succeed without recreating those paths. The simulated case models the hardlink
layout, not Lake's actual cache save/restore cycle. The test also checks rejection of the removed
`--lean-cmd`, `--lean-plugin`, and `--beam-cli` flags.
The CLI daemon test also exercises pure SDK admission: selector aliases, exact installation identity,
compiler/provenance mismatches, and payload changes. The native installation regression checks that
an existing owner remains stoppable with malformed provenance.

`bash tests/test-beam-wrapper-toolchain.sh` compares managed runtime configuration with and without
an inherited elan override, then starts an owner and runs an actual probe under that override.
It also checks that `doctor` names the same compiler as the bundle. The slow suite runs this slice.
`python3 tests/test-native-provenance.py` exercises the CMake installer with fixture artifacts and
version strings containing quotes, backslashes, Unicode, and control characters. It requires
CMake 3.21 or later and runs as part of native toolchain qualification.

The focused CLI daemon test also checks that a failed stderr evidence sink does not stop pipe
draining, that sink failure observation is synchronized, and that a pipe held open past leader exit
produces a bounded `pipeStillOpen` outcome rather than an unbounded task join.

The focused harness also accepts `no-progress-sync` to isolate whether a timeout depends on MCP
progress notifications or the underlying `lean_sync` / `waitForDiagnostics` path.

## Maintainer Surface

Run [tests/test-maintainer.sh](../tests/test-maintainer.sh) for local workflow helpers.
Its component checks are listed here for focused debugging, not as additional required commands:

- [tests/test-task-harness.sh](../tests/test-task-harness.sh)
- [tests/test-beam-lake-cache.py](../tests/test-beam-lake-cache.py)
- [tests/test-validate-defensive.sh](../tests/test-validate-defensive.sh)
- [tests/test-extended-ci.py](../tests/test-extended-ci.py): offline destination, revision, and CLI
  failure checks for the fork-CI helper

The fast suite also invokes the extended-CI, toolchain-compatibility ownership, and defensive-wrapper
checks. That overlap lets either suite check its own dependencies; running both repeats those checks.

Run these when the change touches [scripts/task-harness.sh](../scripts/task-harness.sh),
[scripts/with-beam-lake-cache](../scripts/with-beam-lake-cache),
[scripts/validate-defensive.sh](../scripts/validate-defensive.sh), or
[scripts/extended-ci.py](../scripts/extended-ci.py).

## CI Map

The GitHub Actions repository variable `BEAM_FULL_MACOS_CI` selects the macOS layout for pull
requests, `main` pushes, and manual runs:

- Unset or `false`: one combined `macos-platform` job, alongside the parallel Linux jobs.
- `true`: the full Linux and macOS job matrices; the combined macOS job is skipped.

Use the default combined mode in `leanprover/lean-beam`. Enable full mode in forks where the full
macOS matrix is desired. Repository names and actors do not select the policy.

In combined mode, macOS is skipped only when a pull request's checked-out merge has the exact
base and head parents from its event, and every changed path is a regular, non-executable Markdown
file in `docs/` or the root `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`,
and `AGENTS.md`. One exception is `docs/workflow/`. Its pages are embedded build
inputs, so changes there run macOS and trigger Lean Nightly on pull requests.
Additions and deletions are checked too. Renaming source to Markdown still runs macOS.
Unknown paths, symlinks, mode changes, an empty change list, unavailable Git history, and
invalid event metadata retain exhaustive macOS coverage. Main pushes, manual runs, and full matrix mode
always retain their existing macOS coverage. All Linux checks, including fast-suite Markdown link
and skill-budget checks, still run for documentation changes.

The `toolchains` job exports this decision through [scripts/ci-macos.py](../scripts/ci-macos.py).
A failed job or missing decision also retains exhaustive combined macOS coverage. Its checkout uses
`fetch-depth: 2` to include both PR merge parents. Run
`python3 tests/test-ci-macos.py` for the Git history, path, rename, file-kind, and fallback cases.

The combined `macos-platform` job has two profiles. Verified product source PRs use the
representative `platform` profile. Main pushes, manual runs, CI/test-orchestration changes, build or
toolchain configuration changes, and uncertain classifications use the exhaustive `full` profile.
Ordinary Lean regression modules and LSP fixtures can accompany product changes without forcing
`full`. So can the fixed `PLATFORM_TEST_LEAVES` allowlist in `scripts/ci-macos.py`: these leaves
are already executed completely by the platform driver, Slow, or native qualification. Suite
scripts, test runners, build files, coverage configuration, and unknown tests still select `full`.
The helper-lifetime test also stays `full`: its native variant omits the source-only Git-dependency
cases. Full matrix mode remains exhaustive for PRs too.

| Family | macOS product PR (`platform`) | macOS `full` profile |
| --- | --- | --- |
| Native processes and filesystems | Native qualification owns portable filesystem/privacy, backend, transport, transaction/publication, prune-lock, manifest, staging, and lookup checks. [test-macos-platform.sh](../tests/test-macos-platform.sh) adds standalone CLI session lifecycle, installed entrypoints, and complete prune guards | Complete fast suite and native qualification |
| Lean plugin | Complete LSP suite | Complete LSP suite |
| MCP clients | Existing conformance, official SDK, and modern alpha checks | Same checks |
| Wrapper and stdio lifecycle | All slow-suite scenarios, with one stdio iteration and one restart cycle | All slow-suite scenarios, with four stdio iterations and three restart cycles |
| Installation | The slow suite's real pinned/saved-project toolchain construction and loading, focused shell publication checks, native staging and prune guards | Complete installer suite, including all validated SDKs, agent/configuration cases, independent cold rebuilds, and construction/qualification failures |
| Native distribution and save | Complete pinned native installation/relocation qualification, including save/replay and installed CLI/MCP; slow save/checkpoint cases also run | Same qualification plus full fast and installer coverage |

Pure Lean unit/model matrices and the exhaustive installer permutations stay in every Linux PR
run and in macOS `full` runs. The representative profile reduces repeated cross-platform work;
it does not replace exhaustive macOS qualification for release preparation. Use a main/manual
run or the full fork matrix when that qualification is required.

The job shares Lean setup and incremental build outputs; each suite keeps its own temporary
projects and homes. Independent test steps continue after another test fails, while a failed step
still fails the job. The job has a 120-minute timeout.
In the representative profile, portable source checks run once through native qualification;
the supplemental driver keeps its three distinct standalone checks. Native qualification still
warms the ordinary build and verifies native/standalone isolation before installing and relocating
the SDK. Standalone Fast and native qualification remain self-contained, so the full profile
retains their overlapping checks.

Each layout runs shell lint once per operating system, separately from the slow suite. The slow
suite owns the MCP stdio harness, defaulting to four iterations and three restart cycles; the fast
suite retains protocol, projection, HTTP bridge, and installed stdio smoke coverage. `test-lsp.sh` builds its own prerequisites, so the
workflow does not run a separate build before it. The local aggregate and default defensive
validation commands also run shell lint once before their product suites.
`BEAM_MCP_STDIO_ITERATIONS` and `BEAM_MCP_STDIO_RESTART_CYCLES` select repetitions; the workflow
sets both to one only for the verified macOS PR platform profile. Both counts must be positive;
zero or negative values fail before any scenario starts. Timeouts and scenario assertions are unchanged.

Fast prints labeled elapsed times for its preflight commands, runtime/fixture build, individual
test commands, and installed CLI/MCP contract checks. `run_quiet_step` in
[ci-steps.sh](../tests/lib/ci-steps.sh) keeps successful command output compact while leaving its
timing visible. A failed command prints its captured output and preserves its exit status;
[test-ci-steps.py](../tests/test-ci-steps.py) checks failure propagation and caller cleanup.
The straight-line installed-contract and installer-admission blocks print a start marker and a
completion time on success; their existing immediate failure behavior is preserved.
Shell timings use the wall clock at one-second resolution, so `0s` can represent a short command.
The Python construction timings use a monotonic clock and report seconds to three decimal places. Treat these as
phase-level observations rather than precision benchmarks.

The installer also labels each real two-target installation attempt: two independent cache-disabled
constructions, the later build/qualification failure cases, and the fixture-cached additive-update
cases. These times cover the installer invocation, including source builds and qualification. They
are nested inside the outer construction-test timing, so do not add both levels when calculating
suite totals. Use these phase boundaries to investigate repeated setup before changing cache or
isolation policy.

Linux retains the separate parallel jobs and the exact toolchain compatibility matrix in both
modes. The combined macOS job runs toolchain qualification once at the repository-pinned Lean
version. Full mode runs the complete per-version macOS compatibility matrix.
The exhaustive installer suite still prebuilds every toolchain in `validated-lean-toolchains`.
Native toolchain jobs retain Linux x86_64/aarch64 and Windows coverage in both modes. Full mode
also runs native macOS x86_64/aarch64 jobs.

The Linux `toolchains` job runs [scripts/ci-toolchains.py](../scripts/ci-toolchains.py) to validate
the registries and publish the JSON array consumed by `beam-toolchain-compat`. Invalid, empty,
duplicate, or policy-inconsistent registries fail that job before a matrix is published. The helper
uses only Python's standard library and can be run locally with `python3 scripts/ci-toolchains.py`.
It writes one compact JSON array to stdout on success, or diagnostics to stderr with a nonzero exit
status on failure. Release selection remains a maintainer decision; this offline helper checks the
committed policy.
[tests/test-toolchain-ci-matrix.py](../tests/test-toolchain-ci-matrix.py) checks generation and
rejection behavior using fixed synthetic policy cases, plus an integration check of the checked-in
registries, without parsing workflow YAML.

The variable belongs to the repository running the workflow. A fork-originated PR running in
`leanprover/lean-beam` therefore uses the upstream repository's setting. To enable full mode in a
fork and request a run for a branch, replace `OWNER/REPO` with that fork's repository:

```bash
gh variable set BEAM_FULL_MACOS_CI --repo OWNER/REPO --body true
gh workflow run ci.yml --repo OWNER/REPO --ref BRANCH
```

The current GitHub Actions workflow maps to the testing surfaces like this:

- `toolchains`: registry validation and compatibility-matrix generation as described above
- `macos-platform`: the combined macOS job described above
- `native-toolchain`: [tests/test-native-toolchain.py](../tests/test-native-toolchain.py), including
  execution of the portable `beam-backend-process-test` and `beam-transport-test` on every native
  platform, including Windows
- `lsp`: [tests/test-lsp.sh](../tests/test-lsp.sh)
- `beam-fast`: [tests/test-beam-fast.sh](../tests/test-beam-fast.sh)
  also executes `beam-backend-process-test`. Run it alone with
  `lake build beam-backend-process-test` followed by `.lake/build/bin/beam-backend-process-test`
  (`.exe` on Windows). Its controlled process operations require no POSIX commands or real PIDs.
  The framing, refill and TCP cancellation tests run with
  `lake build beam-transport-test` followed by `.lake/build/bin/beam-transport-test`
  (`.exe` on Windows); both Fast and native qualification execute them under a 30-second watchdog.
- `mcp-conformance`: [tests/test-mcp-conformance.sh](../tests/test-mcp-conformance.sh)
- `mcp-modern`: [tests/test-mcp-modern-sdk.sh](../tests/test-mcp-modern-sdk.sh) followed by
  [tests/test-mcp-modern-conformance.sh](../tests/test-mcp-modern-conformance.sh)
- `beam-slow`: [tests/test-beam-slow.sh](../tests/test-beam-slow.sh)
- `beam-install`: [tests/test-beam-install.sh](../tests/test-beam-install.sh)
- `beam-toolchain-compat`: [tests/test-beam-toolchain-compat.sh](../tests/test-beam-toolchain-compat.sh)
  `<toolchain>` for the latest stable point of each supported stable line plus the pinned RC before
  its stable release, on Linux and in full
  macOS mode. Combined macOS mode qualifies the repository-pinned version.
  Other RCs and superseded stable points qualify locally instead of receiving dedicated CI jobs.
- `shell-lint`: [scripts/lint-shell.sh](../scripts/lint-shell.sh),
  [tests/test-task-harness.sh](../tests/test-task-harness.sh), and
  [tests/test-beam-lake-cache.py](../tests/test-beam-lake-cache.py)

## Extended Fork CI

For macOS-sensitive changes that need the complete per-version and per-suite matrix, maintainers
and Codex can request CI on the dedicated [test fork](https://github.com/ejgallego/lean-beam-ci-macos):

```bash
# Run from a clean, committed task worktree. Requires authenticated gh and SSH push access.
python3 scripts/extended-ci.py --wait
```

[scripts/extended-ci.py](../scripts/extended-ci.py) verifies the fork's exact repository name,
upstream relationship, active `ci.yml` workflow, and `BEAM_FULL_MACOS_CI=true` setting. It pushes
`HEAD` to `extended-ci/<full-commit-sha>`, dispatches CI there, and prints the commit and run URL.
It preserves local remotes and the fork's default branch. Existing runs for the same revision are
reused; failed runs must be rerun explicitly through GitHub. Without `--wait`, the command returns
after finding the run. With `--wait`, it exits unsuccessfully if CI fails.

Use `--repo OWNER/REPO` for another fork configured as above. That fork must already have an
enabled `ci.yml` supporting `workflow_dispatch` on its default branch. Redirects are rejected:
`ejgallego/lean-beam` redirects to upstream and must not be used as a testing fork.

For a fork that already has the workflow on its default branch, the one-time configuration is:

```bash
gh variable set BEAM_FULL_MACOS_CI --repo OWNER/REPO --body true
gh workflow enable ci.yml --repo OWNER/REPO
```

If GitHub disables workflows on a newly created fork, enable them in that fork's Actions tab first,
as described in [GitHub's fork workflow guidance](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflows-in-forked-repositories).

To inspect or retry a failed run, use its numeric ID from the reported run URL:

```bash
gh run view RUN_ID --repo OWNER/REPO --log-failed
gh run rerun RUN_ID --repo OWNER/REPO --failed
```

Compare the reported commit with the PR head before marking a PR ready. Changes made afterward
need another run. Share the run URL in review coordination; routine results belong in CI rather
than in the public PR description. A fork run is additional evidence and does not replace required
upstream PR checks.

## Coverage Gaps

The main current gaps are:

- search-style LSP coverage is correctness-heavy, but not yet a larger benchmark-style workload with much deeper branching pressure
