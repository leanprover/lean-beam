# Setup

Beam has two installation paths:

- If your elan-installed Lean toolchain includes Beam, follow
  [Use Beam Bundled With Lean](#use-beam-bundled-with-lean).
- Otherwise, follow [Install Beam From This Checkout](#install-beam-from-this-checkout).

The checkout installer targets Linux and macOS. Windows native builds are experimental; official
elan Windows distribution is deferred pending the libuv investigation and fixes. See
[distribution status](STATUS.md#distribution).

Start here to install Beam, connect your agent, and verify the connection. The later sections cover
direct CLI use; [Maintenance and recovery](MAINTENANCE.md) covers an existing installation.
For editing and checkpoint workflows, use the [agent workflow](workflow/guide.md).
Exact tool and checkpoint behavior lives in
[MCP](MCP.md) and [Sync and diagnostics](SYNC_AND_DIAGNOSTICS.md).

You do not add Beam to the target project's `lakefile` or install a copy into each project.
Beam detects the project root from the current directory or `--root`.

Connect and verify:

| Task | Guide |
| --- | --- |
| Install the skill and MCP registration together | [Agent plugins for Codex, Claude Code, and Antigravity](#agent-plugins-codex-claude-code-and-antigravity) |
| Install agent skills or register MCP manually | [Manual skill setup](#install-the-lean-skill-manually) and [MCP setup](#mcp-setup) |
| Verify the connection | [MCP verification](#verify-the-mcp-server) or [CLI setup](#use-beam-from-a-lean-project) |
| Inspect local client configuration | [Client configuration checks](#inspect-client-configuration) |

Operating and maintenance tasks:

| Task | Guide |
| --- | --- |
| Use commands directly | [CLI workflow](#use-beam-from-a-lean-project) |
| Checkpoint dependencies and refresh importers | [Work across files](#work-across-files) |
| Run a batch build | [Batch builds and proof confirmation](#batch-builds-and-proof-confirmation) |
| Replace an installation or project toolchain | [Before an upgrade](MAINTENANCE.md#before-an-upgrade) and [toolchain changes](MAINTENANCE.md#changing-the-project-toolchain) |
| Diagnose a blocked session | [Sessions and recovery](MAINTENANCE.md#sessions-and-recovery) |
| Remove unused installed runtimes | [Prune old installed state](MAINTENANCE.md#prune-old-installed-state) |
| Configure sandbox or network permissions | [Sandbox and network permissions](#sandbox-and-network-permissions) |

## Sandbox and network permissions

Beam does not create an OS sandbox. Lean commands and project metaprograms can perform IO with
the permissions of the processes running them. Configure the actual CLI owner or MCP server and
its children when filesystem or network isolation is required.

| Integration | Permissions needed for Beam communication |
| --- | --- |
| CLI (`lean-beam serve` and attaching commands) | The daemon must bind and listen on IPv4 `127.0.0.1`; clients must connect to its OS-selected port, recorded in the session descriptor. Owner and clients need the same network namespace and access to the same writable session directory. |
| MCP stdio (`lean-beam-mcp`) | The client needs to launch the server and exchange stdin/stdout messages. The server creates its broker runtime directly and communicates with Lean/Lake children through pipes; it does not attach to the CLI daemon over TCP. |

For CLI IPC, permit local loopback bind/listen and connections to the selected daemon port. No
internet access or public network bind is needed for that communication. A writable session
directory alone does not make a daemon reachable across separate network namespaces. See
[sessions and recovery](MAINTENANCE.md#sessions-and-recovery) for private-directory requirements and selectors.

**Use the registered Beam MCP tools when each shell command runs in a separate network namespace.**
For CLI use, the owner and every attaching command must share a network namespace.

Claude Code's Bash sandbox on Linux and WSL2 is one such environment. A healthy `lean-beam serve`
owner is then unreachable from later commands: they report `sessionRecoveryRequired`, and `doctor`
reports that recovery is required.

**Do not run `recover` until you have independently confirmed that the matching owner, daemon,
and every other producer have stopped.** Connection refusal, `sessionRecoveryRequired`, and a
returned `error.data.remedy_command` do not establish this. If you cannot confirm shutdown, stop
and coordinate with the operator.

To move an existing session out of the sandbox, stop its foreground owner and confirm cleanup
before starting a replacement. In Claude Code, request an unsandboxed Bash retry with the Bash tool
parameter `dangerouslyDisableSandbox: true`. For repeated direct `lean-beam` calls, merge this into
your `.claude/settings.local.json`:

```json
{
  "sandbox": {
    "excludedCommands": ["lean-beam *"]
  }
}
```

The pattern matches direct `lean-beam` calls with arguments. Absolute paths and `elan run` need
matching patterns; a `cd` or redirect keeps the call sandboxed. Excluded commands have host
filesystem and network access and still follow Claude Code's permission policy. If that policy
disallows unsandboxed calls, use the registered MCP tools. See
[Claude Code's sandbox guidance](https://code.claude.com/docs/en/sandboxing#run-commands-outside-the-sandbox-with-excludedcommands).

A CLI request executes Lean in the existing owner's workers, with that owner's launch permissions.
Putting only the attaching CLI command in a sandbox does not constrain an owner launched outside
it. A sandbox applied to an agent's shell commands does not automatically sandbox an MCP server
launched separately by its client. Check how that client launches the server and which OS
restrictions apply to the server and its descendants. Beam's isolation between speculative
requests protects Lean elaboration state; it does not restrict Lean IO to the workspace.

Both integrations also need the project, installed toolchain, and required build/cache paths
available with suitable read or write access. Installation and Lake dependency fetching may
separately require internet access. For offline work, prepare toolchains and project dependencies
in advance; loopback permission does not provide those downloads. See
[offline setup](#slow-or-offline-installs) and the
[MCP security boundary](MCP.md#os-permissions-and-transport).

## Use Beam Bundled With Lean

If the project's SDK already includes Beam, start with the bundled commands.
For agent use, [check for the guide](#read-the-guide-from-beam). Some bundled builds
have working Lean tools but lack `beam_skill` and `lean-beam skill`.
For the [agent plugin](#agent-plugins-codex-claude-code-and-antigravity), put
[Elan's Beam proxies](https://github.com/leanprover/elan#beam-commands) (Elan 4.3.0 or newer)
on the client's `PATH` ahead of any standalone Beam. They live in `$ELAN_HOME/bin`
(default `~/.elan/bin`). Start Codex or Claude Code in the project. See the
[Antigravity launch instructions](#agent-plugins-codex-claude-code-and-antigravity) for that client.

On Linux or macOS, check both paths from the project root in the client's environment.

```bash
elan which lean-beam-mcp  # server inside the selected SDK
command -v lean-beam-mcp  # command found on PATH, normally the Elan proxy
```

Even older Elan versions can find the SDK binary with `elan which`. For proxy dispatch,
`command -v` must point to Elan's proxy (normally `~/.elan/bin/lean-beam-mcp`). If it finds
a standalone server or nothing, check `elan --version` and the client's `PATH` order.

For direct CLI use, resolve the executable once from that same directory.

```bash
BEAM="$(elan which lean-beam)" && "$BEAM" --version && "$BEAM" doctor
```

If lookup fails or selects the wrong SDK, check the project's `lean-toolchain`, directory
overrides and `ELAN_TOOLCHAIN`. Elan makes its selection before Beam sees `--root` or an MCP
workspace and may download a missing Lean toolchain. Beam itself never builds a missing runtime
on demand. If the SDK lacks Beam or its guide, [install standalone Beam](#install-beam-from-this-checkout)
for the project's toolchain. Leave the project pin intact.

Keep the same absolute CLI path for [project commands](#use-beam-from-a-lean-project) from
`serve` through `stop`. A bundled server stays on its launch SDK. Start a new server from the
other project to change SDKs. Beam rejects a different Lean installation even if its version
matches.

For a fixed SDK or without Elan proxies, use the SDK's `bin/lean-beam` directly and
[register its server manually](#installer-and-manual-mcp-registration) using the absolute
`bin/lean-beam-mcp` path. On Windows, use the corresponding `.exe` paths.

Update or repair Beam through the containing toolchain's distributor. Release builders use the
[native toolchain build/install interface](TOOLCHAIN_BUNDLING.md#build-and-install).

## Install Beam From This Checkout

The standalone installer runs from a Lean Beam source checkout. To install a specific
release, check out that tag first, then run the installer from the checkout root. After installation,
run the installed commands from the Lean project you want to work on.

Obtain a checkout with:

```bash
git clone https://github.com/leanprover/lean-beam.git
cd lean-beam
```

From a Lean Beam checkout, run one installer command that matches how you plan to use it:

```bash
./scripts/install-beam.sh            # interactive Lean version and coding agent selection
./scripts/install-beam.sh --codex    # wrappers plus Codex skills
./scripts/install-beam.sh --claude   # wrappers plus Claude Code skills
./scripts/install-beam.sh --pi       # wrappers plus Pi Agent skills
./scripts/install-beam.sh --opencode # wrappers plus OpenCode skills
./scripts/install-beam.sh --vibe     # wrappers plus Mistral Vibe skills
./scripts/install-beam.sh --agy      # wrappers plus Antigravity skills
./scripts/install-beam.sh --all-skills # wrappers plus every supported agent skill
```

Press Enter to build Beam for compatible Lean versions already installed through Elan, including
release candidates. To use a different set, enter the exact versions your projects use. Each
install replaces the complete selection unless you pass `--add-toolchain` or
`--add-custom-toolchain`.

After choosing Lean versions, use **Configure coding agents** to select agents by number or
enter short names such as `codex, pi`. The menu marks an agent as detected if its home directory
exists or its executable is on `PATH`. Press Enter to skip agent setup. Each selection installs
the Lean skill and sets up MCP where supported. Pi Agent gets the skill only. OpenCode and
Mistral Vibe get manual MCP instructions after installation. An agent-selection flag such as
`--codex` or `--claude-mcp` skips this menu and performs the requested actions.

The **Install Plan** lists the selected Lean versions and write locations before asking for
approval. Enter `change` to edit locations and review the updated plan. Antigravity config edits
have a separate diff preview and confirmation. For unattended installs, `--dont-ask` skips
confirmation while keeping the installer’s checks for Beam-owned paths and files.

The final **Agent Setup This Run** summary shows the agents configured or checked during that run.
Use `lean-beam doctor clients` to inspect current client setup and `./scripts/install-beam.sh --help`
for the available agent flags.

These forms install:

- `lean-beam`, `lean-beam-search`, and `lean-beam-mcp` into `~/.local/bin`
- an immutable runtime payload under `BEAM_INSTALL_ROOT`, default `~/.local/share/beam`
- one project runtime for each selected Lean toolchain

Each install rebuilds the runtime binaries from the current source checkout before staging the
immutable runtime payload and its provenance manifest. Stop existing owners and MCP servers before
upgrading, then restart clients against the new installation; changing a launcher does not retarget
an already-running process.

The installer includes the matching Lean/Lake shared libraries with Beam's commands and selected
project runtimes. No separate library setup is required.

The agent flags install the bundled Lean skill into the corresponding agent home. Rocq goal
probes and the Rocq skill are installed separately from the frozen [rocq-beam](https://github.com/ejgallego/rocq-beam) project.

The installer requires `elan` on `PATH`. Make sure `~/.local/bin` is on `PATH` before using the
installed wrappers directly.

## Choose Lean Versions

This section describes toolchain selection for checkout installations. Bundled Beam uses its
[containing Lean installation](#use-beam-bundled-with-lean).

The current supported Lean release window and default toolchain live in
[`compatible-lean-release-lines`](../compatible-lean-release-lines),
[`lean-toolchain`](../lean-toolchain), and [Compatibility Policy](COMPATIBILITY.md#current-targets),
including exact patch and release candidate versions. Beam builds a separate runtime for the exact
Lean version each project uses. For a project outside that window, use a Beam revision that
supports its existing toolchain. Keep the project's `lean-toolchain` and dependency pins unchanged
unless upgrading the project itself is the task.

The **Suggested Lean versions** list shows local compatible SDKs, the targets active in Beam,
and supported versions available to download. Press Enter at **Build Beam for** to use the
local compatible SDKs and active targets whose SDKs are still available. If two names resolve to
the same Lean compiler, the suggestion keeps the active name. For a different set, enter numbers
or exact versions such as `4.36.0` or `4.36.0-rc1`, separated by spaces or commas. You can use
`all` plus an exact version to include the default set and that version.

When Elan has no compatible local SDK, the plan lists the checkout's pinned SDK as a download.
Interactive installs ask for approval and unattended installs with `--dont-ask` proceed.
With a compatible SDK already present, the default uses local SDKs.

The install plan lists the **complete set** the new Beam installation will serve. After you
confirm, Elan can download missing official SDKs. Select every version you want to keep using.

If a version fails to build or pass its checks, the installer names it and shows how to retry
with the remaining versions. Your previous Beam installation stays active.

Removing an external Lean SDK does not remove its recorded Beam target. Other installed targets
and `--version` remain usable; selecting the removed SDK reports a setup error. Restore that exact
SDK or rerun the installer with the complete set of targets you want to retain. Missing files inside
the Beam installation itself still require repair or reinstallation.

For example, select two project toolchains in one invocation:

```bash
./scripts/install-beam.sh \
  --toolchain leanprover/lean4:v4.36.0 \
  --toolchain leanprover/lean4:v4.37.0
```

To add a version while keeping the active Beam targets:

```bash
./scripts/install-beam.sh --add-toolchain 4.38.0-rc1
```

Use `--add-custom-toolchain <name>` for an existing Elan link. Each retained SDK must still be
supported and match its recorded compiler path and revision. An invalid manifest or a change to
the active installation during setup also stops the install. Restore the SDKs or choose a complete
replacement set with `--toolchain` and `--custom-toolchain`. Adding a version builds a separate
immutable generation and reuses an identical verified generation when one already exists.

If you are working on Lean itself or another local Lean build through an elan-linked toolchain,
use `--custom-toolchain <toolchain>` to build and install Beam for that toolchain:

```bash
elan toolchain link lean4-dev /path/to/lean/build/release/stage1
./scripts/install-beam.sh --custom-toolchain lean4-dev
```

To retain other project targets too, include their `--toolchain` or `--custom-toolchain` flags
in that same invocation, including when reinstalling after a local Lean rebuild.

Custom toolchains are not validated release targets. The installer records each selected Lean
installation and its qualified matching runtime in the published component set. Before rebuilding
Lean or relinking a local toolchain, stop affected CLI owners and drop affected MCP workspaces,
then confirm their cleanup. After the rebuild or relink, rerun the installer and restart clients
against the new installation.
See [CUSTOM_TOOLCHAINS.md](CUSTOM_TOOLCHAINS.md) for the full model.

Each install builds its selected targets in fresh temporary workspaces inside its staging
directory. It copies each target's declared daemon, plugin, and shared libraries into staging,
rejects missing or linked outputs, qualifies the staged plugin, and checks the staged daemon's
compiler origin. After removing the temporary workspaces, it hashes the completed installation and
publishes its manifest. Beam keeps no construction cache between installs; Lake may reuse build
artifacts from its own cache (`~/.cache/lake` by default), which makes rebuilding an unchanged
target fast. Lake does not bound that cache's size. Failed setup removes its staging directory and
leaves the existing `current` installation unchanged.

Earlier Beam versions kept a construction cache under `BEAM_INSTALL_ROOT/state/install-bundles`.
Current installers neither read nor remove it. To reclaim that space, stop any running installer
and delete that directory yourself.

Normal execution can use only those constructed targets. To add a missing project target,
use `--add-toolchain` or `--add-custom-toolchain` as shown above. If a running client still uses
an older installation, check the active target set before reinstalling. Beam does not build
missing runtimes in projects, search other providers, or download a target during admission.

If you are unsure which runtime bundle is active or why a toolchain is rejected, use:

```bash
lean-beam doctor
```

## Use Beam From A Lean Project

Move to the Lean project you want to work on and check the resolved setup:

```bash
cd /path/to/lean/project
lean-beam doctor
```

Opening or syncing a Lean file can run Lake's dependency setup. If imported modules are stale, Lake
may build them before Lean elaborates the file. A request for one file can therefore consume
build-like CPU, memory, and time. Avoid overlapping this preparation with another heavy build when
resources are limited. Before an external build, establish completed session cleanup as described
in the [local batch-build procedure](workflow/workflow-details.md#before-a-local-batch-build).
Cancelling the client does not establish that dependency preparation has stopped.
For expensive elaboration, see [Limit Lean Worker Memory](#limit-lean-worker-memory).

Command positions use Lean/LSP coordinates: line and character are zero-based, and character counts
UTF-16 code units. To probe a tactic replacement, select its first character after indentation
to use its before-state. See [Position Semantics](workflow/workflow-details.md#position-semantics)
for the argument order and a before/after example.

`lean-beam doctor` inspects session state, recovery details, and recent daemon incident paths before
inspecting Lean setup. The default is a text report: success goes to stdout; a failure and its
partial session context go to stderr. Use `lean-beam doctor --json` for one JSON response on stdout,
with successful checks in `result.diagnostics` or failure context in `error.data.diagnostics`.
JSON mode does not repeat inspection failures on stderr. Pass `--root PATH` to inspect a
known directory after its Lean project markers disappear, and `--session-dir PATH` when the session
uses a separate control directory. Inspection preserves the session descriptor and incident files
and does not start a session or build a bundle.

Start one foreground owner for the wrapper session and keep it running. In another terminal or agent
process, ask questions against saved Lean files in that project:

```bash
# terminal/session 1
lean-beam serve

# terminal/session 2
if update_json="$(lean-beam update "Foo.lean")" &&
   version="$(printf '%s\n' "$update_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["version"])')"; then
  printf '%s\n' "$update_json"
  lean-beam hover "Foo.lean" "$version" 10 2
  lean-beam definition "Foo.lean" "$version" 10 2
  lean-beam goals before "Foo.lean" "$version" 10 2
  lean-beam run-at "Foo.lean" "$version" 10 2 "exact trivial"
else
  printf '%s\n' "$update_json"
fi
```

Replace `Foo.lean` and the coordinates with a saved file and position in your project.
The guard prints `update`'s reply in both cases and skips probes if `update` or version extraction
fails. Read its stderr diagnostic first.

The `python3` line extracts `result.version` for shell examples. You can also copy that version
number from the printed `lean-beam update` JSON.

Keep this owner running for the remaining CLI examples. When finished with Beam, interrupt the
foreground owner or run `lean-beam --root ROOT stop` through the same
installation and session selection. `stop` acknowledges a shutdown request; confirm completed
cleanup with the owner or supervisor before starting a replacement or an external build.

Beam reads the saved file on disk, not unsaved editor buffers. After a real source edit, save the
file normally and then update or sync that workspace module before trusting later probes:

```bash
lean-beam update "MyPkg/Sub/Module.lean"
lean-beam sync "MyPkg/Sub/Module.lean"
```

For multiline tactics at a tactic position, pass the text on stdin:

```bash
printf '%s\n' 'skip' 'skip' |
  lean-beam run-at "Foo.lean" "$version" 10 2 --stdin
```

Read those commands like this:

- `lean-beam update` opens or updates the broker's LSP mirror and returns the current document
  version without waiting for diagnostics
- `lean-beam run-at` tries speculative Lean text without editing the file
- `lean-beam sync` waits for diagnostics/readiness after a real saved edit
- `lean-beam refresh` reads saved source before reopening the tracked document for fresh diagnostics;
  see the [refresh contract](SYNC_AND_DIAGNOSTICS.md#command-model)
- `lean-beam save` checkpoints one synced workspace module; it does not validate downstream importers
- `lean-beam doctor` explains toolchain support and runtime bundle selection

Tactic probes through the CLI or MCP cannot introduce local `let rec` definitions, even valid ones.
Save the complete enclosing theorem or definition and sync to check it, then use the returned
version for later probes; edits invalidate existing handles. A speculative check of one complete
declaration at a command position uses Lean's normal termination checks. See the
[local recursion workflow](workflow/lean-run-at-semantics.md#5-introducing-local-recursion-in-a-tactic-probe).

Position and range probes are version-bound. Use the `version` returned by `lean-beam update` or
`lean-beam sync` for `run-at`, `hover`, `signature-help`, `definition`, `references`,
`document-symbols`, `goals`, and `todo`. Workspace symbol queries are workspace-scoped and do not
take a file version. If Beam reports `contentModified`, update or sync the file again and retry
with the accepted current version rather than guessing.

Useful follow-up commands:

```bash
lean-beam open-files
lean-beam refresh "MyPkg/Sub/Module.lean"
lean-beam save "MyPkg/Sub/Module.lean"
```

`lean-beam open-files` reports only documents tracked by the current project daemon. Each file's
`disk_status` is `matches_tracked`, `differs_from_tracked`, `missing`, or `unknown`, comparing the current
on-disk source with the broker's tracked text. `checkpointed` means this daemon recorded a successful
`lean-beam save` for that tracked version and the source still matches. It does not revalidate Lake
artifacts or predict whether another save will succeed; `lean-beam save` is authoritative for those
checks.

The `open-files` result contains `session.active` and `session.files`. The workspace result from
`lean-beam stats` also has a single `session` object, plus `metrics` for operation counters retained
across Lean server session restarts. Workspace identity and root appear on the enclosing result;
an active stats session adds only `epoch` and `open_doc_count` to `active`. Resetting or recreating the
workspace starts fresh counters, as does restarting the daemon.

The running Lean server and existing file workers are not guaranteed to pick up Lake workspace
configuration changes. After editing a lakefile, manifest, package override, `lean-toolchain`, Lean
options, plugins, or dynamic libraries, stop the original owner through its original installation
and session selection and confirm completed cleanup. Start the replacement owner with an
installation containing the project's selected target; a toolchain change may require a different
bundled installation. See [toolchain changes](MAINTENANCE.md#changing-the-project-toolchain).
`lean-beam refresh` reopens a file within the current server and is not sufficient for this case.

### Limit Lean Worker Memory

A single expensive kernel evaluation can keep consuming memory after the client stops waiting.
For a Lake project, you can pass Lean's `-M` memory limit through the root package's
`moreGlobalServerArgs`. For example, to request 4096 MiB per process, add this at the top
level of `lakefile.toml`, before any table headers.

```toml
moreGlobalServerArgs = ["-M4096"]
```

In a `lakefile.lean`, add `moreGlobalServerArgs := #["-M4096"]` to the existing
`package … where` declaration. Preserve any other arguments and use only one `-M` setting.
Restart the owning CLI session or MCP server after changing the configuration. Refreshing
one document keeps the original server settings.

Choose a value that leaves room for your project's imports and normal proofs. Beam adds
no default limit. Lean checks the limit periodically in the server and each file worker
separately. Several open files can exceed that amount in total. Other Lean clients using
the same Lake configuration can also pick up the setting.

A kernel memory error can arrive as a diagnostic even when `sync` succeeds. Check
`readiness.save_ready`, reduce the expensive computation and sync again. The limit gives
no deadline or hard ceiling on memory use. For a strict aggregate budget, use OS resource
controls around the session, including its child processes. See
[soft cancellation](STATUS.md#soft-cancellation).

### Work Across Files

Suppose `MyPkg/A.lean` imports `MyPkg/B.lean`, and both belong to the current Lake workspace.
After editing and saving `B.lean`, checkpoint it before refreshing an already-open `A.lean`.
Use the same CLI installation, root, and session selection throughout. The commands below run
from that project root. For bundled Beam, keep using the SDK's absolute CLI path.

Run each step separately and inspect its result before continuing. Stop if a step fails; do not
append a build command to bypass a failed save or refresh.

| Step | CLI | MCP |
| --- | --- | --- |
| Check the saved dependency and require `readiness.save_ready` | `lean-beam sync MyPkg/B.lean` | `lean_sync` with `path: "MyPkg/B.lean"` |
| Checkpoint that dependency | `lean-beam save MyPkg/B.lean` | `lean_save` with the same path |
| Reload the importer's saved source and imports | `lean-beam refresh MyPkg/A.lean` | `lean_refresh` with `path: "MyPkg/A.lean"` |

Every MCP call must use the same `workspace: {"root": "/absolute/path/to/project"}`. MCP saves and
refreshes must run through that server's tools; starting a CLI daemon does not repair its workspace.
After refresh succeeds, inspect the importer's diagnostics and readiness and use its returned
`version` for subsequent probes (`result.version` on CLI, `structuredContent.version` on MCP).
If you edit the importer too, save its source before refreshing it and checkpoint it when needed.

This updates the chosen modules; it does not validate every transitive importer. Apply the same
order to other affected files you intend to use. For full project evidence, follow the
[batch-build procedure](workflow/workflow-details.md#before-a-local-batch-build)
after confirmed cleanup. For a blocked barrier, follow the
[dependency recovery guidance](SYNC_AND_DIAGNOSTICS.md#failures-and-recovery) instead of
repeating probes against retained state.

### Batch Builds And Proof Confirmation

`lean-beam save` is an inner-loop development checkpoint from Lean's accepted server state. It
includes structured Lake options, dynamic libraries, and plugins already applied by the file worker
and avoids repeated module builds. Modules with batch-only `moreLeanArgs` fail with
`saveUnsupportedSetup`; move shared `-D` settings to `leanOptions`, or use `lake build` when the
arguments are intentionally batch-only, after stopping the session and confirming cleanup. A
successful checkpoint is normally sufficient for local development, so do not run a clean build
after every Beam loop. At the end of the development loop,
use a successful CI `lake build` from a clean checkout or clean Lake build directory as
batch-build evidence.

If no successful clean CI result is available, or when investigating code that may observe server
mode, use the [local batch-build procedure](workflow/workflow-details.md#before-a-local-batch-build)
once. It requires confirmation from the original owner or supervisor that the owner and all
producers completed cleanup before cleaning or building. If cleanup is pending, failed, or
unconfirmed, stop and coordinate.

This is a completion fallback, not a step after every Beam checkpoint. The exact checkpoint
contract and the distinction between the inner loop and batch builds live in
[SYNC_AND_DIAGNOSTICS.md](SYNC_AND_DIAGNOSTICS.md#development-checkpoints-and-batch-validation).

Independent proof confirmation needs a separate trusted challenge and checking environment; follow
[trust and proof confirmation](workflow/trust-and-validation.md).

Read the [Lean workflow guide](workflow/guide.md) with `lean-beam skill`.

### CLI Output And Lifecycle Reference

`lean-beam serve` is the only wrapper command that starts a project session. Its
loading notice goes to stderr. While preparation is pending, elapsed waiting messages appear at
five-second intervals and follow the normal progress setting: enabled on a terminal, forced with
`BEAM_PROGRESS=1` when stderr is
redirected, or disabled with `BEAM_PROGRESS=0`. These messages report liveness, not a percentage.
The running-session JSON appears on stdout only after preparation completes.

The helper forwards output from Lake configuration evaluation, dependency cloning, and save
preparation to CLI stderr while it runs. Lake logger entries use its normal `info` threshold;
trace entries such as raw git commands are hidden. Direct stdout/stderr fragments need no newline.
Dependency module builds use the existing diagnostic channel. Lean can buffer
`run_cmd` output as messages until the command returns; those messages appear when Lean releases
them. `BEAM_PROGRESS=0` disables Beam's elapsed waiting messages; it does not suppress Lake output.
Waiting reminders pause while output is arriving, resuming after five seconds of silence.
Pending text uses a 256 KiB buffer with at most 256 chunks. Bursts can exceed the capacity of the
daemon-to-CLI path even when stderr goes to a file. Beam drops the oldest pending text, prints
`beam: earlier workspace output omitted` on its own line, and skips the truncated line's remainder
through the next newline. Normal completion retains the bounded tail; cancellation discards
pending optional output. No transcript file is created.

The foreground owner handles Ctrl-C and, on POSIX, SIGTERM and SIGHUP from acquisition through
cleanup. A signal received during startup remains latched; repeated signals do not bypass cleanup.
Cancellation observed before readiness exits nonzero without publishing a running-session response.
These handlers override an inherited ignored SIGHUP, including from `nohup`. Shutdown is cooperative:
lock/readiness waits observe the stop when they return, and blocked synchronous output or filesystem
operations can delay cleanup. Attached commands handle the first Ctrl-C while awaiting a request;
another Ctrl-C can terminate a blocked client. Their TERM/HUP dispositions remain inherited, and
completed response output uses the default Ctrl-C action.

Help, version reporting, `doctor`, `status`, and `prune` can run without a live owner.
MCP clients do not need a separate holder; the stdio MCP process owns its runtime session.
For alternate session directories, status details, and abnormal-exit recovery, see
[Sessions And Recovery](MAINTENANCE.md#sessions-and-recovery).

Machine clients should pass an explicit `--root` and invoke the typed wrapper operations. Ordinary
operation failures print one `{ "ok": false, "error": { "code": "...", "message": "..." } }` response on
stdout and a concise diagnostic on stderr. Broker error codes, typed error details, and
`document_progress` are presented in the shared CLI/MCP output shape.
Local CLI codes include `setupError`, `brokerUnavailable`, `noLiveSession`,
`sessionRecoveryRequired`, `sessionShutdownUnconfirmed`, `sessionInstallationMismatch`,
`sessionUnresponsive`, and `internalError`.
Local argument echoes use bounded previews. `error.data.argument` identifies the field, an escaped
preview, and `omitted_chars`; individual argument previews retain at most 128 Unicode characters.
Generic usage-message previews retain at most 512 characters. CLI error diagnostics escape terminal
control characters. Local remedies appear in `error.data.remedy_command` as an object with `executable` and
`arguments`. Execute `[executable, *arguments]` directly with shell parsing disabled; retain the
argument order and exact values. `error.data.recovery_command` has the same shape for a conditional
recovery step. Neither value establishes that recovery is safe.

Execute only a command that matches the intended action, after independently satisfying any
`recovery_precondition` and cleanup requirements. `remedy_command` itself may select recovery;
its presence is not permission to recover. For example, in Python:

```python
# First establish the action's intent and any recovery/cleanup prerequisites.
command = error["data"]["remedy_command"]
subprocess.run([command["executable"], *command["arguments"]], check=True)
```

Terminal diagnostics derive a human command display from that object: POSIX shell syntax on
Linux/macOS and PowerShell syntax on Windows. Control-bearing values are escaped for display;
execute the JSON argument vector, not the escaped display. Standalone installer remedies explicitly
invoke Bash and remain subject to the checkout installer's platform requirements.
`sessionRecoveryRequired` includes the recorded `generation` when known, plus a
`recovery_precondition`: independently verify that the matching owner, daemon, and all other
producers have stopped.
An unavailable endpoint does not prove that they have stopped. Invalid descriptors require
operator diagnosis; no generation or recovery command is invented for them.
Their errors include `root`, `session_dir`, and `descriptor_path` in `error.data`, identifying the exact
record to preserve and, only after the cleanup prerequisite is established, archive as an operator.
When an attached command finds that the recorded session configuration differs from its required configuration,
`setupError` gives `stop` through the owning installation's absolute `bin/lean-beam` executable
(`lean-beam.exe` on Windows). `installation_root` identifies that installation; execute the exact
`remedy_command` rather than selecting another executable from `PATH`. `recovery_precondition`
requires waiting for every producer to stop before starting `serve` again. A configuration-hash
mismatch does not identify which setting changed. An attempted `stop` or `recover` from another
installation returns the typed `sessionInstallationMismatch` with the same attempted command and
generation through the owning installation. Recovery first checks the supplied generation against
the descriptor: a mismatch returns `invalidParams` (exit `2`) with the recorded `generation`,
without suggesting a command. The recorded generation is diagnostic context. Do not automatically
substitute it and retry: confirm the intended generation and independently verify that its owner,
daemon, and every other producer have stopped. A matching generation still requires the owning
installation before any endpoint probe or recovery mutation. If the owning installation's executable
was pruned, interrupt the original foreground owner or use its supervisor to finish cleanup.
Invalid descriptors give `sessionRecoveryRequired` when they block serving, attachment, or stop.
Explicit `recover` instead gives `setupError`: recovery cannot admit an undecodable record as an
owned generation. Both exit `1` and carry the same descriptor path and `recovery_precondition`;
neither code authorizes archiving it before producer settlement.
`doctor` retains structured failure data when it adds diagnostic lines.
Unexpected IO faults use `internalError`, rather than being classified as invalid arguments.

Broker frames have a 16 MiB encoded-body limit. A result rejected by this limit before writing
its frame returns `internalError` when the error reply fits; the shared session remains available.
This delivery failure carries `error.data.operation_may_have_completed: true`: it does not undo
effects such as a committed save. Initial-request read and validation failures carry no such claim.
Inspect the current state before retrying an operation that may have effects. Once writing a frame
has begun, a send failure instead closes that connection because another reply could corrupt it.

If a request send has begun and the CLI loses the reply, its existing error code is retained and
`error.data.operation_may_have_completed` is `true`. This includes partial-send interruption; it does
not establish producer settlement. Inspect the current state before deciding whether to issue a
new request. Beam does not automatically replay the operation or promise that repeating it is safe.
A rejected or missing generation greeting precedes sending the request and carries no such claim.
If a complete broker response was received before a stream callback failed, it is retained in
`error.data.operation_response` instead of being replaced by an unknown outcome. Its contained
broker response keeps its raw shape.

While waiting for a broker response, the CLI treats streamed progress, diagnostics, and Lake
output on stderr as best effort. If a write or flush fails, the CLI continues waiting and reports
the request outcome on stdout. It tries one warning if stderr becomes writable again; the display
failure alone does not cancel the request or change its exit status. A blocked write can still delay
completion, as described above.

The foreground `serve` owner's loading and serving notices use ordinary stderr writes. A failure
writing those notices can stop the owner; if readiness was already printed, it is not replaced by
another JSON response.

Final JSON output is required. If its write or flush fails, the CLI exits nonzero and does not append
a replacement JSON response: stdout may already contain part or all of the original response. This
output failure does not undo the operation. Inspect the current state before repeating a save.

| Exit status | Meaning |
| --- | --- |
| `0` | Completed command, explicit help, or version; inspect `result.success` for speculative Lean results. |
| `1` | Broker, setup, session recovery, transport, or unexpected internal failure. |
| `2` | Local argument/input error (`invalidParams`), with short relevant usage on stderr. Empty invocation is an error. |
| `3` | No live wrapper owner (`noLiveSession`); the error gives the exact `serve` command to keep running. |
| `130` | Request interruption (`requestCancelled`); this does not establish that the producer has stopped. |

`--text-file` and `--handle-file` must resolve to regular files; ordinary symlinks to regular files
are allowed. Directories, devices, FIFOs, and symlink loops observed during admission are local
input errors (exit `2`). This check inspects the named target before opening it; a concurrent path
replacement can still affect the later read. Use `--stdin` or the handle input `-` for streaming. These inputs read to EOF before broker request
handling starts. On POSIX, SIGINT during that input phase uses the inherited signal disposition
and can exit with shell status `130` without JSON. Structured `requestCancelled` responses apply
to the later broker-request phase.

A returned broker success remains success even if a signal arrives afterward. Once foreground
`serve` has printed readiness, cooperative owner shutdown exits successfully; a later owner fault
reports on stderr and exits nonzero without replacing that readiness response. Help, version,
`doctor` without `--json`, and `prune` use text, including errors on stderr. Check both the exit
status and the command's output contract. Use MCP for structured live progress and diagnostics;
Beam does not expose its raw port,
session capability, or generic broker request record as an installed client interface.

## Inspect Client Configuration

Inspect Beam's local client configuration without starting a client, MCP server, or Lean session:

```bash
lean-beam doctor clients
lean-beam doctor clients --verbose
lean-beam doctor clients codex --json
lean-beam --pretty doctor clients codex --json
lean-beam --root /path/to/workspace doctor clients claude
```

The supported client names are `codex`, `claude`, `pi`, `opencode`, `vibe`, and `agy`. With no name, the
command reports clients whose configuration or Lean skill files it finds. Selecting a client also
reports absent optional integrations. The workspace is the current directory or `--root`; it need
not be a Lean project. This command does not use `--session-dir`.

When a selected or discovered client is missing an integration, the summary shows a setup reminder
and a manual next step. Use `--verbose` or JSON for all inspected locations. Missing MCP registration
and a missing CLI skill remain optional, so these reminders alone return `0`. Choose the step for
the workflow you use.
If no client is discovered, select yours explicitly, for example
`lean-beam doctor clients codex --verbose`; the empty JSON report includes the same `remediation`.

Checks cover the listed local JSON, JSONC, or TOML files, Beam MCP launch fields, explicitly disabled
registrations, executable paths, POSIX execute bits, and recognizable standalone installation
metadata. A valid pinned installation remains independent of the install root's moving `current`
link. Windows execution permissions are unverified. Pi uses the CLI skill, so MCP is not applicable.
MCP and skills are independent optional integrations: finding a readable skill does not prove that
the running client loaded it.

Use one named client's `--config` option to inspect only that file:

```bash
lean-beam doctor clients opencode --config /path/to/opencode.jsonc --json
```

Relative paths resolve from the command's working directory. Other configuration layers and skills
are outside an explicit-file inspection; Pi package manifests are outside this scope too.
Otherwise, discovery follows the installer home overrides and standard workspace locations.
Known Claude local/project/user registrations and OpenCode local-file merges retain source paths;
ambiguous selection, trust/approval state, custom launchers, and unresolved overrides are unverified.
Overrides of a recognized server alias remain in scope. OpenCode source entries are checked before
merging; an invalid source cannot be repaired by fields inherited from another file. OpenCode's
native-format conversion (including `disabled` and object-valued timeouts) is unverified; doctor
checks local definitions using `type`, `command`, and `enabled`. Effective-setting checks require
all relevant files to be inspected: an unread overriding file cannot establish that an integration
is disabled. Vibe's `enable_mcp` switch contributes to MCP state. Skill restrictions contribute to
skill state independently of MCP registration.
Checked means the supported static checks passed within the reported scope. Relevant policy that
cannot be interpreted keeps the result unverified. For Vibe, use a command array to preserve paths
containing spaces; command strings that require argument splitting remain unverified.
Running clients, managed/cloud configuration, launch flags, and loaded tools are not inspected.

The default output summarizes actionable findings; `--verbose` includes individual checks and
inspected paths. Completed `--json` inspections emit one report with `kind: "clientInspection"`,
`workspace`, `scope`, and `clients`. Each client has separate `mcp` and `skill` states plus typed
`findings` with `code`, `status`, and an optional `remediation`. Exit status is `0` for completed
checks without errors or unknowns, `1` for known errors, and `2` for incomplete checks; errors take
precedence. Missing optional integrations alone return `0`. With `--json`, usage/setup failures use
the usual CLI error envelope (`ok: false` with `error`) instead of an inspection report, so an
incomplete report and invalid arguments remain distinguishable even when both exit `2`. Without
`--json`, usage/setup failures are text on stderr.

The global `--pretty` option indents JSON reports; place it before `doctor`. It does not select JSON
or change text and verbose reports.

Inspection does not edit configuration, repair installations, build, download, execute configured
commands, or create Beam state. Config/skill reads are limited to 1 MiB each. Reports show source
paths and keys, but omit raw file bodies, environment/argument values, and parser exception text.
Use the [actual-client MCP workflow](#mcp-setup) and version checks to verify a running integration;
exit `0` from static inspection does not establish connectivity or loaded tools.

## Read The Guide From Beam

A skill installed in an agent can outlive several Beam installations. Ask the executable you
will use for its own guide. To select a standalone CLI, use its absolute wrapper path (normally
`$HOME/.local/bin/lean-beam`) or put the wrapper directory first on `PATH`. Check with
`command -v lean-beam`. If an Elan proxy appears first, a bare command selects bundled Beam
and can fail even with a working standalone installation. Once selected, the executable can
print the guide without a Lean project or a running session.

```bash
lean-beam skill              # print the guide as Markdown
lean-beam skill --list       # one topic name per line, including guide
lean-beam skill profiling    # print a single topic
lean-beam skill --json       # CLI identity, default_topic, and topics, without the Markdown
```

For [bundled Beam](#use-beam-bundled-with-lean), run `"$BEAM" skill` using the path resolved above.
Topics are exact names. Unknown topics and invalid arguments exit nonzero with a diagnostic
on stderr. The JSON index requires a readable installation identity. Reading a page alone
does not verify that a workspace can start.

For MCP, call [`beam_skill`](MCP.md#public-tools) with `{}` on the connected server.
A CLI on the same machine can belong to another installation.

An agent can read the returned text immediately, even without a registered skill. Fetch it
again after changing executables or reconnecting. To switch an existing MCP server to a new
installation, restart the server and refresh the client's tool list.

If MCP discovery returns `-32024`, the server is busy. Wait for capacity and retry discovery.
If a successful `tools/list` omits `beam_skill`, check `beam_version` on that connection.
If the CLI rejects `skill` as unknown, check `lean-beam version` on that executable.
Beam builds with and without the guide can both report `0.2.0`. Updating a client plugin
alone cannot add a missing command to the CLI or server. Check for duplicate registrations
and stale executables, then upgrade the selected Beam installation. For bundled Beam,
follow the [toolchain instructions](#use-beam-bundled-with-lean). See
[Setup and identity](workflow/troubleshooting.md#setup-and-identity) for cleanup and recovery.

## Install The Lean Skill Manually

The installed skill tells an agent how to fetch the guide. Installing it is separate from
installing the native commands or registering MCP, including when Beam comes with Lean.

Before copying the skill, check that `lean-beam skill --list` includes `guide` on your selected
CLI or that a successful MCP tool listing includes `beam_skill` on your server.
For older builds, see [Read the guide from Beam](#read-the-guide-from-beam).

Copy the [Lean skill directory](../plugins/lean-beam/skills/lean-beam) from a Beam checkout.
It contains `SKILL.md` and `agents/openai.yaml`. The CLI and MCP server supply the workflow pages.
If you previously copied the skill manually, move the old directory outside your client's skill
search paths first. This keeps old reference pages out of the new install.
[Installer Locations And Overrides](#installer-locations-and-overrides) lists the Beam conventions
that the doctor checks.

For Codex on Linux or macOS, run these commands from the root of the checkout:

```bash
mkdir -p "$HOME/.agents/skills"
cp -R plugins/lean-beam/skills/lean-beam "$HOME/.agents/skills/"
```

On Windows, copy the same whole folder into your user's `.agents/skills` directory. Codex documents
these user and repository locations in [Where Codex loads local skills](https://learn.chatgpt.com/docs/build-skills#where-codex-loads-local-skills).
Open a new agent session and confirm that the client offers the skill. The doctor checks file
presence and readability; the client establishes whether it loaded the skill.

## MCP Setup

Use this section only when your editor or agent client speaks MCP. The ordinary `lean-beam` CLI
workflow does not require MCP.

### Agent plugins (Codex, Claude Code, and Antigravity)

The plugin installs a copy of the Lean skill and registers one local MCP server named
`lean-beam`. The client runs `lean-beam-mcp` from its `PATH`. The plugin does not install
Lean, download toolchains, build Beam, or run installation hooks. When using the standalone
installer for this setup, skip agent registration at the prompt.

For [bundled Beam](#use-beam-bundled-with-lean), check the Elan proxy and selected SDK as
described above. For a [standalone install](#install-beam-from-this-checkout), put its wrapper
directory first on the client's `PATH`. Check `lean-beam-mcp --version` from the Lean project
in the environment used to launch the client.

The plugin and the running server can come from different revisions. Use `beam_skill` on
the connected server for the [guide and topics](#read-the-guide-from-beam). If discovery
succeeds but omits that tool, check `beam_version` and follow
[Setup and identity](workflow/troubleshooting.md#setup-and-identity).
Ignore workflow pages left in older plugin caches.

Add the repository marketplace once in Codex:

```bash
codex plugin marketplace add leanprover/lean-beam
codex plugin add lean-beam@lean-beam
```

Or use `/plugin` to select Beam from the added marketplace.

In Claude Code (2.1.275+):

```text
/plugin install lean-beam --marketplace leanprover/lean-beam
```

Or add the marketplace and install in two steps:

```text
/plugin marketplace add leanprover/lean-beam
/plugin install lean-beam@lean-beam
```

For an existing Claude Code install, follow the
[plugin upgrade steps](../plugins/lean-beam/README.md#claude-code) and restart Claude Code.
The plugin can update its cached skill independently of the installed Beam runtime.

In Antigravity (`agy`):

```bash
agy plugin install https://github.com/leanprover/lean-beam/tree/main/plugins/lean-beam
```

Or from a local checkout, run `agy plugin install ./plugins/lean-beam`. Inspect installed plugins
with `agy plugin list`.

Open a new session from the Lean project and check the client's MCP status, then follow
[Verify the MCP server](#verify-the-mcp-server). Plugin skills and MCP servers may be namespaced by
the client (for example, Claude exposes this skill as `/lean-beam:lean-beam`, and Antigravity
namespaces plugin MCP servers under the plugin name). Installing from this repository does not list
Beam in any client's default public plugin directory.

Disable or remove an existing manual Beam MCP registration before enabling the plugin, and remove
any separately installed copy of the Lean skill if you want to avoid duplicate skill listings.
Uninstalling the plugin leaves the Beam binaries and your Lean projects in place.

In launch tests, Codex CLI `0.180.0` and Claude Code `2.1.358` started the server from the project
directory. One registration followed each project's `lean-toolchain` through Elan. Both clients
also preserved `ELAN_TOOLCHAIN` and `ELAN_HOME` (Codex uses `env_vars` in
`.codex-plugin/plugin.json`). Check for overrides if the selected SDK surprises you.
Claude Code skips plugin health checks in untrusted folders. If `claude mcp list` reports
`Not checked`, open the project in Claude Code and review the trust prompt.

**Antigravity CLI `1.5.32`** starts plugin servers in the installed plugin directory
(`~/.gemini/config/plugins/lean-beam`). Elan cannot see the project's `lean-toolchain` from
there. Choose one setup.

- **Plugin with Elan** — set `ELAN_TOOLCHAIN` for the client process to the project's toolchain
  name. This also selects the SDK for `lean` and `lake` in every shell that inherits the variable,
  even in other projects.
- **Plugin with standalone Beam** — put the standalone wrapper directory first on the client's
  `PATH` to serve multiple installed targets.
- **Manual setup** — disable or uninstall the plugin first. Then copy the
  [skill directory](#install-the-lean-skill-manually) to `~/.gemini/config/skills/lean-beam`
  and [register the SDK's absolute server path](#antigravity-agy). This pins only the server.

For Codex and Claude Code, `doctor clients` inspects manual client configuration and skill
locations and does not inventory installed plugins; use each client's plugin and MCP views. For
Antigravity, `doctor clients` reports Beam plugin layers under `plugins/` as unverified
(`agy.pluginLayer`); use `agy plugin list` to inspect plugin state. The Codex manifest adds
`supports_parallel_tool_calls = true`, matching the manual installer's concurrency setting without
passing a Codex-specific field to Claude or Antigravity.

See the [Codex plugin guide](https://developers.openai.com/plugins/build/plugins),
[Claude plugin guide](https://code.claude.com/docs/en/plugin-marketplaces), and
[Antigravity plugin guide](https://antigravity.google/docs/plugins) for plugin management.

### Installer and manual MCP registration

Both installation paths provide the experimental stdio MCP server as `lean-beam-mcp`.
The checkout installer can register its server automatically for Codex, Claude Code, or Antigravity
(`agy`).

Claude Code registration uses the CLI's user scope. If removing or adding the entry fails, the
installer restores the original user config. When `CLAUDE_CONFIG_DIR` is set, the installer
refuses registration before asking for write approval, even if `--claude-mcp-config` is supplied.
Unset `CLAUDE_CONFIG_DIR` to register in the selected `.claude.json`, or use the manual Claude Code
command below in the environment that selects your Claude Code home.

For Antigravity, the installer updates `~/.gemini/config/mcp_config.json` directly (see
[Antigravity (`agy`)](#antigravity-agy) below). For OpenCode and Mistral Vibe, the installer prints
the manual registration values (`opencode mcp add` or the `[[mcp_servers]]` TOML entry for
`~/.vibe/config.toml`) rather than editing their configs directly. Pi Agent does not support MCP;
install its skill with `--pi`. Codex registration sets `supports_parallel_tool_calls = true` on the
`lean-beam` server entry so Codex can keep independent Lean probes in flight concurrently.

The server prefers stateless MCP `2026-07-28` and also accepts the initialization-based
`2025-11-25` lifecycle while clients migrate. This is automatic: modern clients can discover the
server and attach protocol metadata to each call, while older supported clients initialize
normally. The workspace descriptor shown below is explicit in both cases.

These commands rerun the full installer, including runtime construction and complete toolchain
selection. Before using them for an existing installation, stop its owners and MCP servers and
confirm cleanup, and select every target you want to retain. To register an already installed
command without reinstalling, use the manual instructions below.

```bash
./scripts/install-beam.sh --codex-mcp
./scripts/install-beam.sh --claude-mcp
./scripts/install-beam.sh --opencode-mcp
./scripts/install-beam.sh --vibe-mcp
./scripts/install-beam.sh --agy-mcp
./scripts/install-beam.sh --all-mcp
```

Add `--mcp-toolset core` (for example `./scripts/install-beam.sh --codex-mcp --mcp-toolset core`) to
register the compact 12-tool authoring profile. The default `full` profile has 25 tools. See
[MCP runtime setup](MCP.md#runtime-setup).

For manual registration, replace `/absolute/path/to/lean-beam-mcp` below with one expanded path.

- **Follow the launch project** using the Elan proxy, normally `$HOME/.elan/bin/lean-beam-mcp`.
  This requires a client that starts the server in the project and passes the Elan environment.
- **Pin one SDK** using the path from `elan which lean-beam-mcp` in that project, or the SDK's
  `bin/lean-beam-mcp` directly (`lean-beam-mcp.exe` on Windows).
- **Use standalone Beam** through `$HOME/.local/bin/lean-beam-mcp` or your chosen wrapper path.

To change how many unfinished tool calls the server admits at once (default 32), append
`--max-unfinished-requests N` to the registered command; see
[MCP transport lifetime](MCP.md#transport-lifetime).
To expose only the compact authoring toolset and reduce per-turn schema
token overhead in clients that load all tool schemas eagerly, append `--toolset core`; see
[MCP runtime setup](MCP.md#runtime-setup).

```bash
codex mcp add lean-beam -- "/absolute/path/to/lean-beam-mcp"
claude mcp add --scope user lean-beam -- "/absolute/path/to/lean-beam-mcp"
agy mcp add lean-beam -- "/absolute/path/to/lean-beam-mcp"
opencode mcp add
```

### Verify The MCP Server

After registering the server, use your client's connected MCP tools to call `beam_version` and
check the running server's installation identity. Call `beam_skill` with `{}` to
[read the guide](#read-the-guide-from-beam), then call `lean_sync` for an existing Lean file.
Supply the absolute project root in `workspace` and the file path relative to that root,
as shown below. The project's Lean target must already belong to the installed component set.
A successful call verifies the configured client, stdio transport, runtime selection, and Lean
request path together. A successful `lean_sync` has completed its diagnostics barrier and sets
`document_progress.done` to `true`; Lean errors or restrictions on saving can remain. Inspect the
diagnostics and readiness separately.

For executable and installation identity, run:

```bash
"/absolute/path/to/lean-beam-mcp" --version
```

This reports identity and runtime paths without starting Lean or sending a tool request. It
identifies the newly launched executable, not an already-running server retained by the client;
use the connected `beam_version` result for that server.

### Workspaces And Server Identity

The following applies to every MCP client. Every workspace-bound tool call includes an explicit
local descriptor:

```json
{"workspace":{"root":"/absolute/path/to/lean/project"},"path":"Main.lean"}
```

The root must be an absolute path to an existing Lean/Lake project. No setup call is required: the
first ordinary Lean tool lazily creates or reuses the runtime for the canonical root. The same
server process can serve several roots because every relevant request identifies its own workspace.
There is no connection-wide current or default workspace.

Paths used to read or open documents, whether relative or absolute, must resolve inside that
workspace root. A path into
another project or a symlink that escapes the root fails with `invalidParams` before Beam reads its
contents or starts a document worker. Select a workspace containing the file instead; with the
wrapper, use `lean-beam --root /path/to/other/project sync Other.lean`. Ordinary Lean dependency imports and
navigation results can still refer to external sources.

To evict one cached runtime after project-configuration changes, call `lean_drop_workspace` with:

```json
{"workspace":{"root":"/absolute/path/to/lean/project"}}
```

Drop invalidates proof handles for that runtime. It does not select context for later calls; a later
request with the same descriptor recreates the runtime. Before that request, confirm cleanup with
the original server or supervisor; if cleanup failed or remains unconfirmed, stop and coordinate.
Retain the canonical `workspace` descriptor
when a Lean operation, non-confidential feedback result, or drop result echoes it; it can still evict
cached state after the project path or its Lean/Lake markers become unavailable. `beam_version`, `beam_skill`,
and `beam_stats` are process-wide and accept no descriptor. Exact tool and version semantics live in the
[MCP protocol notes](MCP.md#public-tools).

The executable remains bound to its concrete installation and recorded target set.

Use `lean-beam --version` for bug reports and CLI refresh checks, and `lean-beam-mcp --version` to
check the registered server's recorded identity. The MCP `beam_version` tool reports the running
process's installation generation and source revision as structured content. Installed identity
comes from its manifest rather than a surrounding Git checkout. Malformed or replaced records make
identity reporting fail; protocol discovery and recorded-owner cleanup remain available.

After reinstalling, restart owners and MCP clients to use the newly selected generation. Changing
the launcher's `current` link does not retarget a running process. Prior immutable installations
remain usable while intact; explicitly stop their clients before pruning them.

Use `lean-beam feedback-report --stdin` to create a local report when reporting setup or runtime
issues; Beam does not upload or submit it. See [FEEDBACK.md](FEEDBACK.md).

### Codex

Codex CLI `0.147.0` is Beam's validated target for this client-specific adapter; see the
[compatibility policy](COMPATIBILITY.md#current-targets). After manual Codex registration, edit the
generated `[mcp_servers.lean-beam]` table in `~/.codex/config.toml` so it contains:

```toml
[mcp_servers.lean-beam]
command = "/absolute/path/to/lean-beam-mcp"
supports_parallel_tool_calls = true
```

The installer performs this edit automatically. The setting allows concurrent calls; it does not
make dependent handle continuations safe to parallelize.

### Claude Code

Claude Code needs no corresponding per-server parallel setting: it can schedule MCP tools carrying
the read-only hint concurrently. Tool approval is a separate user policy, which the Beam installer
does not change. For example, users who want to auto-approve only two common read-only calls can add
this to `~/.claude/settings.json`:

```json
{
  "permissions": {
    "allow": [
      "mcp__lean-beam__lean_run_at",
      "mcp__lean-beam__lean_todo"
    ]
  }
}
```

Avoid a blanket `mcp__lean-beam__*` allow rule unless save, synchronization, feedback-bundle,
document-lifecycle, handle, and workspace-eviction calls should also run without approval.

### OpenCode

When `opencode mcp add` prompts for the server, use:

```text
name: lean-beam
type: local
command: /absolute/path/to/lean-beam-mcp
```

Beam leaves OpenCode MCP registration and permission policy manual and does not require an
additional Beam-specific parallel-call field. Because OpenCode's CLI and configuration shape vary
by release, follow the prompts shown by the installed client; Beam does not edit its MCP config.

### Mistral Vibe

To register with Mistral Vibe manually, remove any `mcp_servers = []` line from
`~/.vibe/config.toml`, then append this entry:

```toml
[[mcp_servers]]
name = "lean-beam"
transport = "stdio"
command = ["/absolute/path/to/lean-beam-mcp"]
args = []
tool_timeout_sec = 600
```

### Antigravity (`agy`)

`./scripts/install-beam.sh --agy --agy-mcp` installs the Antigravity skill and registers
`lean-beam-mcp` for the Antigravity app, IDE, and CLI. The installer atomically updates the
[global Antigravity MCP config](https://antigravity.google/docs/cli/mcp/)
at `~/.gemini/config/mcp_config.json`. The installer preserves other servers and user settings
such as environment variables, timeouts, and tool filters. It refuses invalid JSON, symlinked or
read-only config files, and existing `lean-beam` entries that are disabled or have conflicting
launch settings, such as a remote URL or unsupported arguments (only empty args or
`--toolset full|core` are accepted). The installer refuses JSON comments
and trailing commas because it cannot preserve them. Remove them or use `agy mcp add`.
`lean-beam doctor clients agy` can inspect JSONC with comments and trailing commas.

Before publishing the runtime, interactive installs show only changed keys in an existing
`mcpServers.lean-beam` entry, or the full new config for a missing or blank file. The installer
asks for approval when an edit is needed. An existing entry already matching the requested command,
`"disabled": false`, and toolset arguments is reported as already registered.

MCP stdio (`lean-beam-mcp`) is recommended in Antigravity so agent sessions avoid terminal-sandbox
loopback TCP restrictions. With Remote-SSH, install and configure Beam on the host running the
agent and use an executable path valid on that host.

Disable or uninstall the Beam plugin before adding a manual server to avoid duplicate registrations.
Run `agy mcp add lean-beam -- "/absolute/path/to/lean-beam-mcp"` or edit
the `lean-beam` entry under `mcpServers` in `~/.gemini/config/mcp_config.json`.

```json
{
  "mcpServers": {
    "lean-beam": {
      "command": "/absolute/path/to/lean-beam-mcp",
      "disabled": false
    }
  }
}
```

Global skills live under `~/.gemini/config/skills/lean-beam`, and workspace skills are discovered
under `.agents/skills/lean-beam` (as well as `.agent/`, `_agents/`, and `_agent/`). The doctor
also checks `mcp_config.json` in all four workspace customization roots. If `skills.json`,
`plugins.json`, or a Beam-referencing plugin under `plugins/` is present, `lean-beam doctor clients agy`
reports those layers as unverified rather than claiming full plugin evaluation.

## Before An Upgrade

Follow the [upgrade procedure](MAINTENANCE.md#before-an-upgrade) to stop existing sessions,
update Beam, and verify the replacement installation.

## Changing The Project Toolchain

Follow the [toolchain-change procedure](MAINTENANCE.md#changing-the-project-toolchain) to replace
sessions that retained the previous runtime.

## Sessions And Recovery

See [sessions and recovery](MAINTENANCE.md#sessions-and-recovery) for session states, private
session directories, and the prerequisites for recovering a retained descriptor.

## Prune Old Installed State

Follow [pruning and install-state recovery](MAINTENANCE.md#prune-old-installed-state) to inspect
old runtimes, establish that they are unused, and remove them safely.

## Installer Locations And Overrides

The checkout installer's default locations are listed below. Bundled commands live in the Lean
toolchain's `bin`; their [packaged layout](TOOLCHAIN_BUNDLING.md#installed-files-and-publication)
is managed by that toolchain's distributor.

| Purpose | Default | Override |
| --- | --- | --- |
| Command wrappers | `$HOME/.local/bin` | interactive `change`, or `BEAM_BIN_HOME` |
| Runtime root | `$HOME/.local/share/beam` | interactive `change`, or `BEAM_INSTALL_ROOT` |
| Source build output | `<repo>/.lake` | fixed by Lake for this checkout |
| Codex skill and MCP home | `$HOME/.codex` | interactive `change`, `CODEX_HOME`, or `--codex-home` |
| Codex MCP config | `$HOME/.codex/config.toml` | derived from the Codex home |
| Claude Code skill home | `$HOME/.claude` | interactive `change`, or `CLAUDE_HOME` |
| Claude Code MCP config | `$HOME/.claude.json` | interactive `change`, `BEAM_CLAUDE_MCP_CONFIG`, or `--claude-mcp-config` |
| Pi Agent skill home | `$HOME/.pi/agent` | interactive `change`, `PI_CODING_AGENT_DIR`, or `--pi-home` |
| OpenCode config directory | `${XDG_CONFIG_HOME:-$HOME/.config}/opencode` | interactive `change`, `OPENCODE_CONFIG_DIR`, or `--opencode-config-dir` |
| OpenCode skill home | `${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills` | derived from the OpenCode config directory |
| Mistral Vibe home | `$HOME/.vibe` | interactive `change`, `VIBE_HOME`, or `--vibe-home` |
| Mistral Vibe skill home | `$HOME/.vibe/skills` | derived from the Mistral Vibe home |
| Antigravity home | `$HOME` | interactive `change`, `BEAM_AGY_HOME`, or `--agy-home` |
| Antigravity skill home | `$HOME/.gemini/config/skills` | derived from the Antigravity home |
| Antigravity MCP config | `$HOME/.gemini/config/mcp_config.json` | derived from the Antigravity home |

For sandboxed config locations, pass the target paths explicitly:

```bash
./scripts/install-beam.sh --codex-mcp --codex-home /path/to/sandbox/.codex
./scripts/install-beam.sh --claude-mcp --claude-mcp-config /path/to/sandbox/.claude.json
./scripts/install-beam.sh --vibe --vibe-home /path/to/sandbox/.vibe
./scripts/install-beam.sh --agy-mcp --agy-home /path/to/sandbox
```

The same Codex, Claude, Mistral Vibe, and Antigravity overrides are available as `CODEX_HOME`,
`BEAM_CLAUDE_MCP_CONFIG`, `VIBE_HOME`, and `BEAM_AGY_HOME`. Interactive installs can also enter
`change` at the **Install Plan** confirmation.

## Slow Or Offline Installs

On a cold machine, first bundle builds may need network access to fetch dependencies. When
travelling or working on a slow connection, install the exact Lean toolchains you need into your
Elan cache ahead of time. For example:

```bash
elan toolchain install leanprover/lean4:v4.37.0
```

Then run the installer with `--toolchain <toolchain>` for each release you need.
