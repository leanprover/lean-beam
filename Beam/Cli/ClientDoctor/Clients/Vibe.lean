/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared

namespace Beam.Cli.ClientDoctor.Clients.Vibe

open Lean
open Beam.Cli.ClientDoctor

def extractEntries (source : ConfigSource) (value : Json) : Except Unit (Array Entry) := do
  match field? value "mcp_servers" with
  | none => return #[]
  | some servers =>
      let values ← servers.getArr? |>.mapError (fun _ => ())
      let mut result := #[]
      for entry in values do
        let _ ← object entry
        let name := (field? entry "name").bind (·.getStr?.toOption) |>.getD ""
        if isBeam .vibe name entry then
          result := result.push {
            source := source.path.toString
            key := s!"mcp_servers[{name}]"
            name
            value := entry
            conditional := source.conditional
          }
      return result

/-- Vibe replaces non-ASCII identifier characters, trims separators, then limits the name.
    https://github.com/mistralai/mistral-vibe/blob/v3.0.3/vibe/core/config/models.py#L212-L254 -/
def alias (name : String) : String :=
  let chars := name.toList.map fun ch =>
    if (ch.toNat < 128 && ch.isAlphanum) || ch == '_' || ch == '-' then ch else '_'
  let trim := fun ch => ch == '_' || ch == '-'
  String.ofList <| (((chars.dropWhile trim).reverse.dropWhile trim).reverse.take 256)

def decodeLaunch (value : Json) : Except Unit (String × Array String) := do
  let (command, args) ← decodeStandardLaunch .vibe value
  let some rawName := field? value "name" | throw ()
  let name ← string rawName
  if (alias name).isEmpty then throw ()
  return (command, args)

def inspectEnableMcpPolicy (policies : Array PolicySetting) (policy : PolicySetting)
    (entries : Array Entry) (report : ClientReport) (sourcesComplete : Bool) : ClientReport :=
  if entries.isEmpty || policy.value == .bool true then report
  else
    let certain := sourcesComplete && !policy.conditional &&
      (policies.filter (·.key == "enable_mcp")).size == 1 && policy.value == .bool false
    add report .mcp (if certain then "mcp.disabled" else "policy.notEvaluated")
      (if certain then .error else .unknown)
      (if certain then "Vibe's MCP integration is explicitly disabled by enable_mcp."
       else "Vibe's enable_mcp setting could not be verified.") policy.source policy.key
      (if certain then "Set enable_mcp = true if you intend to use Beam through MCP."
       else "Review enable_mcp in the inspected Vibe configurations.")

def hasDuplicateEntry (entries : Array Entry) : Bool :=
  entries.size > 1 && entries.any fun entry =>
    (entries.filter fun other => other.source == entry.source &&
      field? other.value "name" == field? entry.value "name").size > 1

/-- Vibe splits string commands (POSIX shlex; Windows preserves backslashes).
    https://github.com/mistralai/mistral-vibe/blob/v3.0.3/vibe/core/config/models.py#L440-L470 -/
def needsCommandSplitting (value : Json) (command : String) : Bool :=
  (field? value "command").any (·.getStr?.isOk) &&
    (command.any Char.isWhitespace || command.contains "\"" || command.contains "'" ||
      (!System.Platform.isWindows && command.contains "\\"))

def mcpSetupAction : String :=
  "add the documented `[[mcp_servers]]` entry to your Vibe configuration"

end Beam.Cli.ClientDoctor.Clients.Vibe
