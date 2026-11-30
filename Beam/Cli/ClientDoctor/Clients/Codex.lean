/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared

namespace Beam.Cli.ClientDoctor.Clients.Codex

open Lean
open Beam.Cli.ClientDoctor

def extractEntries (source : ConfigSource) (value : Json) : Except Unit (Array Entry) :=
  match field? value "mcp_servers" with
  | none => return #[]
  | some servers => namedEntries source "mcp_servers" servers

def inspectSettings (source : ConfigSource) (value : Json) (report : ClientReport) : ClientReport :=
  if (field? value "profile").isSome || ((field? value "profiles").any mentionsBeam) then
    add report .mcp "config.profile" .unknown
      "Profile selection may change this configuration; profile overrides are not evaluated."
      source.path.toString
  else report

def inspectEntryExtras (entry : Entry) (report : ClientReport) : ClientReport :=
  if field? entry.value "supports_parallel_tool_calls" != some (.bool true) then
    add report .mcp "codex.parallelCalls" .warning
      "supports_parallel_tool_calls is not true; Beam's documented Codex adapter recommends it for independent probes."
      entry.source (entry.key ++ ".supports_parallel_tool_calls")
  else report

def mcpSetupAction : String :=
  "run `codex mcp add lean-beam -- \"/absolute/path/to/lean-beam-mcp\"`"

end Beam.Cli.ClientDoctor.Clients.Codex
