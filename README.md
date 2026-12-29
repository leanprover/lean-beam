# Lean Beam

Lean Beam gives AI agents and other tools an efficient way to work with Lean projects. It exposes
Lean language-server extensions through a [`lean-beam` CLI](docs/SETUP.md#use-beam-from-a-lean-project)
and an [MCP server](docs/SETUP.md#mcp-setup), keeping Lean's module context available across requests.

Beam supports:

- **Speculative execution:** try commands and tactics in a file's context without changing its
  source, using [`runAt`](docs/STATUS.md#core-lean-surface). Independent attempts can run concurrently.
- **Multi-file work:** [checkpoint edited dependencies and refresh their importers](docs/SETUP.md#work-across-files)
  so later files can use their changes.
- **Saving from the running Lean context:** [`save`](docs/SYNC_AND_DIAGNOSTICS.md#command-model)
  writes a module checkpoint from the state already checked by the Lean server, without batch
  re-elaboration.
- **Diagnostics and pending work:** [`sync`](docs/SYNC_AND_DIAGNOSTICS.md#command-model) waits for
  current diagnostics and readiness; [`todo`](docs/STATUS.md#core-lean-surface) finds sorries, holes,
  diagnostics, code actions, and incomplete proofs.
- **Inspection and navigation:** proof goals, hover and signature help, definitions, references,
  and document/workspace symbols.

We have found Beam useful for proof repair, proof search experiments, proof translation and porting,
autoformalization experiments, and regular AI-assisted Lean editing.

Beam is implemented in Lean. CLI and MCP share broker code and typed operations, while each owns
its transport and runtime lifetime:

```mermaid
flowchart TB
  subgraph level1["Level 1: agents and tools"]
    direction LR
    cli["CLI / shell / agent"]
    mcp["MCP client / agent"]
  end

  subgraph level2["Level 2: Beam runtime paths"]
    direction LR
    subgraph cliOwner["CLI lifetime"]
      direction TB
      cliAdapter["lean-beam<br/>foreground owner + private daemon"]
      cliRuntime["ServerRuntime<br/>single workspace"]
      cliAdapter --> cliRuntime
    end
    shared["shared typed operations<br/>admission + dispatch"]
    subgraph mcpOwner["MCP lifetime"]
      direction TB
      mcpAdapter["lean-beam-mcp<br/>multiplexed stdio"]
      mcpRuntime["ServerRuntime<br/>lazy multi-workspace"]
      mcpAdapter --> mcpRuntime
    end
  end

  subgraph level3["Level 3: Lean instances"]
    backends["one or more workspace backends<br/>Lean LSP + Beam plugin"]
  end

  cli --> cliAdapter
  mcp --> mcpAdapter
  cliRuntime -. uses .-> shared
  mcpRuntime -. uses .-> shared
  cliRuntime -- Beam requests --> backends
  mcpRuntime -- Beam requests --> backends
```

CLI clients use the project daemon owned by a foreground `lean-beam serve` process. An MCP client
launches `lean-beam-mcp`, which manages its workspace sessions directly; it does not attach to the
CLI daemon.

Beam is beta software, and its interfaces may change. See [Status](docs/STATUS.md) for current
capabilities and limitations, and [Compatibility](docs/COMPATIBILITY.md) for supported targets.

## Install and connect your agent

If your project's Lean toolchain includes Beam and its [workflow guide](docs/SETUP.md#read-the-guide-from-beam),
**skip the standalone installer**. With Elan
4.3.0 or newer, put Elan's proxies first on your client's `PATH` and follow
[bundled Beam setup](docs/SETUP.md#use-beam-bundled-with-lean). Start Codex or Claude Code
from the Lean project. [Antigravity needs an explicit SDK selection](docs/SETUP.md#agent-plugins-codex-claude-code-and-antigravity)
when using the proxies.

If the SDK lacks Beam or its guide, or you need one server for multiple SDKs, use the
[standalone installer](docs/SETUP.md#install-beam-from-this-checkout) on Linux or macOS with
`elan` on `PATH`.

Windows support is [experimental](docs/STATUS.md#distribution). Native builds and CI do not
establish an official elan Windows distribution path; that distribution is deferred pending the
libuv investigation and fixes.

Before updating an existing installation, follow [the upgrade guide](docs/MAINTENANCE.md#before-an-upgrade).

For Codex, Claude Code, and Antigravity (`agy`), the
[agent plugin](docs/SETUP.md#agent-plugins-codex-claude-code-and-antigravity) packages the Lean
skill and MCP registration together. Install the plugin once per client and make sure
`lean-beam-mcp` is on the client's `PATH`. With a standalone install, skip agent setup at the
installer prompt to avoid duplicate registrations.

Bundled binaries do not install an agent skill. For bundled Beam without a plugin, install the
[Lean agent skill](docs/SETUP.md#install-the-lean-skill-manually) manually. It tells the agent
how to read the workflow guide from the selected CLI or connected server. To use MCP, register
that toolchain's `bin/lean-beam-mcp` with your client. See [MCP setup](docs/SETUP.md#mcp-setup).

For a standalone installation without the plugin, run one of these commands from the root of
a Beam checkout. The Codex and Claude commands install the skill and register MCP together.
Pi uses the CLI skill.

```bash
./scripts/install-beam.sh --codex --codex-mcp
./scripts/install-beam.sh --claude --claude-mcp
./scripts/install-beam.sh --pi # CLI skill only
```

At the toolchain prompt, select the Lean versions used by your projects. The default uses compatible
SDKs already installed through Elan and keeps active Beam targets whose SDKs are still available.
When no compatible SDK is installed, the plan shows the checkout's pinned SDK as a download.

The standalone installer puts commands in `~/.local/bin`; make sure that directory is on `PATH`.
Beam is installed once for your agent tools; you do not add it to each project's lakefile.
For OpenCode, Mistral Vibe, Antigravity, manual MCP registration, additional toolchains, and offline setup, use
[the setup guide](docs/SETUP.md). Toolchains are selected when installing; runtime requests do not
build missing Beam components.

### Verify the connection

Restart your agent client after installation or a registration change so it reloads its server
configuration. In a new agent session, confirm that the Lean skill is available.
[Client configuration checks](docs/SETUP.md#inspect-client-configuration) can
diagnose missing files but cannot prove that a running client loaded the skill.
From the Lean project, use `lean-beam --version` and `lean-beam doctor` to
inspect the selected installation and project setup. For bundled Beam, use the SDK's
[absolute executable path](docs/SETUP.md#use-beam-bundled-with-lean) throughout.

Read the workflow guide directly with `lean-beam skill` or call `beam_skill` with `{}` on your
connected MCP server. Neither requires a project session. See [guide and topic selection](docs/SETUP.md#read-the-guide-from-beam).

For MCP, use the client's connected tools to call `beam_version`, then `lean_sync` for an existing
Lean file with its absolute workspace root. The first identifies the running server; the second
checks the client-to-Lean request path. See [MCP verification](docs/SETUP.md#verify-the-mcp-server)
for details. A running server retains its original installation even after a launcher is updated;
checking a newly launched command does not establish which version an existing client is using.

## Documentation

Setup and workflows:

- [Setup](docs/SETUP.md): install Beam, connect an agent, and verify the connection.
- [Agent workflow](docs/workflow/guide.md): editing, speculative checks, and module checkpoints;
  [workflow details](docs/workflow/workflow-details.md) cover the detailed procedures.
- [Maintenance and recovery](docs/MAINTENANCE.md): upgrades, toolchain changes,
  sessions, and pruning.
- [Trust and proof confirmation](docs/workflow/trust-and-validation.md): checkpoints,
  batch builds, and independent proof confirmation.

Reference:

- [MCP](docs/MCP.md) and [Sync and diagnostics](docs/SYNC_AND_DIAGNOSTICS.md): exact behavior,
  result fields, errors, and guarantees.
- [Status](docs/STATUS.md), [Compatibility](docs/COMPATIBILITY.md), and
  [custom toolchains](docs/CUSTOM_TOOLCHAINS.md): capabilities, limitations, and supported targets.
- [Changelog](CHANGELOG.md): release changes.

Contributing:

- [Contributing](CONTRIBUTING.md) and [agent instructions](AGENTS.md): repository workflow.
- [Development](docs/DEVELOPMENT.md): architecture and maintainer guidance.
- [Toolchain bundling](docs/TOOLCHAIN_BUNDLING.md): native runtime construction and distribution.
- [Testing](docs/TESTING.md): suites and coverage.

Beam is for non-adversarial development. Speculative requests isolate Lean elaboration state;
they do not provide an OS sandbox for Lean IO. See
[sandbox permissions](docs/SETUP.md#sandbox-and-network-permissions).

Rocq goal probes and the Rocq agent skill live in the separate, frozen
[rocq-beam](https://github.com/ejgallego/rocq-beam) project.

## Help and feedback

Bug reports, design feedback, and documentation improvements are welcome through
[GitHub issues](https://github.com/leanprover/lean-beam/issues) or
[Lean Zulip](https://leanprover.zulipchat.com).

For a structured bug report, use `lean-beam feedback-report --stdin` as described in the
[feedback guide](docs/FEEDBACK.md). Beam returns the report locally. Review it before sharing;
for a non-public workspace, set `"confidential": true` in the input and share only privately.

## License

Apache-2.0. See [LICENSE](LICENSE).
