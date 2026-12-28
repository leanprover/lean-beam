# Lean Beam Agent Plugin

Check Lean 4 proofs, inspect live proof states, run isolated speculative tactic probes (`lean_run_at`),
and checkpoint edited Lean modules through Beam without rebuilding the whole project.

This plugin installs the `lean-beam` skill and registers the local `lean-beam-mcp` stdio server
for Codex, Claude Code, and Antigravity (`agy`). The skill tells the agent how to read the workflow
guide from the connected server or selected CLI.

## Prerequisites

If your project's Lean SDK includes Beam, skip the standalone installer. With Elan 4.3.0 or newer,
put its proxies (normally `~/.elan/bin`) first on your client's `PATH`. Start Codex or Claude Code
from the project. For [Antigravity](#antigravity-agy), select the SDK explicitly.

```bash
elan which lean-beam-mcp  # check the project's SDK
command -v lean-beam-mcp  # check the command on PATH
```

Even older Elan versions can find the SDK binary with `elan which`. For proxy dispatch,
`command -v` must point to Elan's proxy (normally `~/.elan/bin/lean-beam-mcp`). If it finds
a standalone server or nothing, check `elan --version` and the client's `PATH` order.

For a standalone installation on Linux or macOS, clone
[leanprover/lean-beam](https://github.com/leanprover/lean-beam), run `./scripts/install-beam.sh`,
skip agent registration and put the wrapper directory (normally `~/.local/bin`) first on `PATH`.

In either case, check the server from the project in the client's launch environment.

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
plugin directory. When using Elan proxies, set `ELAN_TOOLCHAIN` for the client process to
the project's toolchain name. This also selects the SDK for `lean` and `lake` in shells that
inherit the variable.

To pin only the server, disable or uninstall the plugin first. Then
[register the SDK's absolute server path](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md#antigravity-agy)
and [install the skill manually](https://github.com/leanprover/lean-beam/blob/main/docs/SETUP.md#install-the-lean-skill-manually).
Keep only one Beam server enabled.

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
