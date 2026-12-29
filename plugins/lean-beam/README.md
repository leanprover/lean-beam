# Lean Beam Agent Plugin

Check Lean 4 proofs, inspect live proof states, run isolated speculative tactic probes (`lean_run_at`),
and checkpoint edited Lean modules through Beam without rebuilding the whole project.

This plugin installs the `lean-beam` skill and registers the local `lean-beam-mcp` stdio server
for Codex, Claude Code, and Antigravity (`agy`). The skill tells the agent how to read the workflow
guide from the connected server or selected CLI.

## Prerequisites

Install Beam first so `lean-beam-mcp` is available on the `PATH` seen by your client:

- **Bundled with Lean (Elan):** select a Lean toolchain that includes Beam.
- **Standalone checkout installer (Linux / macOS):** clone
  [leanprover/lean-beam](https://github.com/leanprover/lean-beam) and run `./scripts/install-beam.sh`
  (choose `none` at the agent prompt if you want binaries only without duplicate manual client
  registration), then ensure `~/.local/bin` is on `PATH`.

Verify in the environment used to start your client:

```bash
lean-beam-mcp --version
```

This checks which server the shell would start. Some bundled builds report Beam `0.2.0`
and lack `beam_skill`. Updating the plugin alone cannot add the guide to an older server.
[Verify the plugin](#verify-the-plugin) on the actual connection after installation.

## Install

### Claude Code

```text
/plugin install lean-beam --marketplace leanprover/lean-beam
```

Or add the marketplace and install in two steps:

```text
/plugin marketplace add leanprover/lean-beam
/plugin install lean-beam@lean-beam
```

To upgrade an existing installation, update the marketplace and plugin, then restart Claude Code
to load the new skill. The plugin version is independent of the Beam executable version.

```bash
claude plugin marketplace update lean-beam
claude plugin update lean-beam@lean-beam
```

### Codex

```bash
codex plugin marketplace add leanprover/lean-beam
codex plugin add lean-beam@lean-beam
```

### Antigravity (`agy`)

```bash
agy plugin install https://github.com/leanprover/lean-beam/tree/main/plugins/lean-beam
```

Inspect installed plugins with `agy plugin list`. Antigravity launches the MCP server from the
plugin directory. If you rely on Elan to select a bundled SDK, set `ELAN_TOOLCHAIN` before
starting the client or use manual MCP registration.

## Verify the plugin

Open a new session in a Lean project. Call `beam_version` on the connected server and confirm
the expected installation. Call `beam_skill` with `{}` to read its guide. If a successful
tool listing omits `beam_skill`, follow the [older build instructions](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md#read-the-guide-from-beam).
A busy response (`-32024`) leaves tool availability unknown. Finally, call `lean_sync` on a
project file to check the selected Lean runtime.

In Claude Code, `claude mcp list` skips the connection check for
untrusted folders. Review the project trust prompt in Claude Code before retrying.

## Avoiding Duplicate Registrations

Before enabling this plugin, remove or disable any manual `lean-beam` MCP server registration and
any separately copied `lean-beam` skill directory so your client does not load duplicate servers or
skills. Uninstalling the plugin leaves your Beam binaries and Lean projects intact.

## More Information

For full setup, bundled vs. standalone toolchain selection, sandbox permissions, and troubleshooting,
see the [Lean Beam Setup Guide](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md).
