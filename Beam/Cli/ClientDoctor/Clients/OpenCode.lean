/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared

namespace Beam.Cli.ClientDoctor.Clients.OpenCode

open Lean
open Beam.Cli.ClientDoctor

/-- A supported OpenCode source entry admitted before any cross-file merge. -/
structure SourceEntry where
  entry : Entry

def extractEntries (source : ConfigSource) (value : Json) : Except Unit (Array Entry) :=
  match field? value "mcp" with
  | none => return #[]
  | some servers => namedEntries source "mcp" servers

/-- Match OpenCode's ASCII tool namespace, including JS's two UTF-16 units for non-BMP characters.
    https://github.com/anomalyco/opencode/blob/v1.19.4/packages/opencode/src/mcp/catalog.ts -/
def alias (name : String) : String :=
  name.foldl (fun result ch =>
    if (ch.toNat < 128 && ch.isAlphanum) || ch == '_' || ch == '-' then result.push ch
    else result ++ (if ch.toNat > 65535 then "__" else "_")) ""

def collectPermissionPolicies (source : ConfigSource) (raw : Json) : Array PolicySetting := Id.run do
  let setting (key : String) (value : Json) (area : CheckArea := .mcp) : PolicySetting :=
    { source := source.path.toString, key, value, area, conditional := source.conditional }
  let mut result := #[]
  if raw.getStr?.isOk then
    result := result.push (setting "permission" raw .skill)
  else
    for name in ["skill", "*"] do
      if let some rule := field? raw name then
        result := result.push (setting ("permission." ++ name) rule .skill)
  let tools := match object raw with
    | .ok fields => Json.mkObj <| (fields.filter (·.1 != "skill")).toList
    | .error () => raw
  result := result.push (setting "permission" tools)
  return result

/-- Validate an OpenCode local source without requiring that its command can actually launch. -/
def decodeSource (value : Json) : Except Unit (Array String) := do
  unless field? value "type" == some (.str "local") do throw ()
  let some raw := field? value "command" | throw ()
  let command ← strings raw
  if let some enabled := field? value "enabled" then
    let _ ← enabled.getBool? |>.mapError (fun _ => ())
  if let some environment := field? value "environment" then
    for (_, setting) in ← object environment do
      let _ ← string setting
  if let some cwd := field? value "cwd" then
    let _ ← string cwd
  if let some timeout := field? value "timeout" then
    -- OpenCode consumes JavaScript numbers: integer value, not JSON decimal spelling.
    let number ← timeout.getNum? |>.mapError (fun _ => ())
    let ms := number.toFloat
    unless ms.isFinite && ms > 0 && ms == ms.floor do throw ()
  return command

def decodeLaunch (value : Json) : Except Unit (String × Array String) := do
  let command ← decodeSource value
  let some executable := command[0]? | throw ()
  return (executable, command.extract 1 command.size)

/-- OpenCode validates each source before merging; an enabled override discards other fields.
    https://github.com/anomalyco/opencode/blob/v1.19.4/packages/opencode/src/config/parse.ts -/
def prepareEntry (entry : Entry) (report : ClientReport) : Option SourceEntry × ClientReport := Id.run do
  let .ok _ := object entry.value
    | return (none, add report .mcp "config.entryShape" .unknown
        "A Beam server definition has an unsupported shape; expected a server object." entry.source entry.key)
  let value := entry.value
  -- Native conversion validates the whole native definition before falling back to V1.
  -- Do not approximate that conversion by synthesizing enabled from individual fields.
  let nativeTimeout := (field? value "timeout").any fun timeout =>
    match timeout with | .obj _ | .arr _ | .null => true | _ => false
  if #["disabled", "codemode", "oauth"].any (fun key => (field? value key).isSome) ||
      nativeTimeout || field? value "type" == some (.str "remote") then
    return (none, add report .mcp "config.sourceUnsupported" .unknown
      "This OpenCode entry uses settings doctor cannot verify."
      entry.source entry.key
      "Check this registration in OpenCode.")
  if (decodeSource value).isOk then return (some ⟨{ entry with value }⟩, report)
  if let some enabled := (field? entry.value "enabled").bind (·.getBool?.toOption) then
    return (some ⟨{ entry with value := Json.mkObj [("enabled", .bool enabled)] }⟩, report)
  return (none, add report .mcp "mcp.invalidEntry" .error
    "This OpenCode source must define a complete local server or an enabled boolean override."
    entry.source entry.key "Use type = local and a command array, or an enabled-only override.")

/-- OpenCode merges objects recursively; scalars and command arrays are replaced.
    Keep the command's source when a later layer only changes another field.
    https://opencode.ai/docs/config/#precedence-order -/
def mergeEntries (entries : Array SourceEntry) : Array Entry := Id.run do
  let mut result : Array Entry := #[]
  for source in entries do
    let entry := source.entry
    if let some index := result.findIdx? (·.key == entry.key) then
      let some previous := result[index]? | continue
      result := result.set! index { entry with
        value := mergeObjects previous.value entry.value
        commandSource? := if (field? entry.value "command").isSome then some entry.source
          else some (previous.commandSource?.getD previous.source) }
    else result := result.push entry
  return result

def isPartialOverride (value : Json) : Bool :=
  (field? value "command").isNone && (field? value "type").isNone &&
    (field? value "enabled").any (·.getBool?.isOk)

def mcpSetupAction : String :=
  "run `opencode mcp add` with name lean-beam, type local, and your installed MCP server's absolute path"

end Beam.Cli.ClientDoctor.Clients.OpenCode
