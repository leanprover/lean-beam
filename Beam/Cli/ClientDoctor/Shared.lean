/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Locations
import Beam.Installation.StandaloneLayout
import Beam.Path
import Beam.System

namespace Beam.Cli.ClientDoctor

open Lean
open Beam.Installation

def field? (value : Json) (key : String) : Option Json :=
  (value.getObjVal? key).toOption

def object (value : Json) : Except Unit (Array (String × Json)) :=
  (value.getObj?).map (·.toArray) |>.mapError (fun _ => ())

def string (value : Json) : Except Unit String :=
  value.getStr? |>.mapError (fun _ => ())

def strings (value : Json) : Except Unit (Array String) := do
  let values ← value.getArr? |>.mapError (fun _ => ())
  values.mapM string

def add (report : ClientReport) (area : CheckArea) (code : String) (status : Status)
    (message : String) (source? : Option String := none) (key? : Option String := none)
    (remediation? : Option String := none) : ClientReport :=
  { report with
    mcp := if area == .mcp then report.mcp.observe status else report.mcp
    skill := if area == .skill then report.skill.observe status else report.skill
    findings := report.findings.push { code, status, message, source?, key?, remediation? } }

inductive FileRead where
  | missing | unreadable | notFile | tooLarge | text (value : String)

/-- Distinguish an absent path (including one whose parent is a non-directory) from an existing
    broken leaf such as a dangling symlink or a symlink whose target crosses a regular file. -/
def isAbsentEntry (path : System.FilePath) : IO Bool := do
  try
    return (← Beam.observeEntry path) == .absent
  catch
  | .inappropriateType .. => return true
  | _ => return false

/-- Limit reads, accept ordinary symlinked dotfiles, and never open pipes or devices.
    A non-directory parent component (`ENOTDIR` / `.inappropriateType`) on a probed path
    means the target file does not exist, while an existing broken symlink stays unreadable. -/
def readFile (path : System.FilePath) : IO FileRead := do
  try
    let metadata ← path.metadata
    if metadata.type != .file then return .notFile
    let limit := 1024 * 1024
    if metadata.byteSize.toNat > limit then return .tooLarge
    let handle ← IO.FS.Handle.mk path .read
    let mut bytes := ByteArray.empty
    while bytes.size ≤ limit do
      let next ← handle.read (limit + 1 - bytes.size).toUSize
      if next.isEmpty then break
      bytes := bytes ++ next
    if bytes.size > limit then return .tooLarge
    match String.fromUTF8? bytes with
    | some text => return .text text
    | none => return .unreadable
  catch
  | .noFileOrDirectory .. | .inappropriateType .. =>
      -- A dangling or broken symlink is a broken configured file, rather than absent configuration.
      return if ← isAbsentEntry path then .missing else .unreadable
  | _ => return .unreadable

def readProblem (report : ClientReport) (path : String) (role : SourceRole)
    (area : CheckArea) (result : FileRead) (conditional := false) : ClientReport :=
  let state := match result with
    | .missing => Status.notConfigured
    | .notFile => .error
    | _ => .unknown
  let report := { report with
    sources := report.sources.push { path, role, conditional, state }
    discovered := report.discovered || state != .notConfigured }
  match result with
  | .missing => report
  | .tooLarge => add report area "file.tooLarge" .unknown
      "File exceeds the 1 MiB inspection limit." path
  | .notFile => add report area "file.notRegular" .error
      "Expected a regular file; this path is a directory or special file." path
  | _ => add report area "file.unreadable" .unknown
      "File cannot be read as UTF-8, or its symlink target is unavailable." path

inductive EntryScope where
  | user | project | local
  deriving BEq

def EntryScope.priority : EntryScope → Nat
  | .user => 0 | .project => 1 | .local => 2

structure Entry where
  source : String
  key : String
  name : String
  value : Json
  conditional : Bool
  scope : EntryScope := .user
  commandSource? : Option String := none

structure PolicySetting where
  source : String
  key : String
  value : Json
  area : CheckArea := .mcp
  conditional : Bool := false

/-- Key and boolean value that explicitly disables a client's local MCP server entry. -/
def Client.disabledSetting? : Client → Option (String × Bool)
  | .codex | .claude | .opencode => some ("enabled", false)
  | .vibe | .agy => some ("disabled", true)
  | .pi => none

def Client.transportKey? : Client → Option String
  | .vibe => some "transport"
  | .claude => some "type"
  | .codex | .agy | .opencode | .pi => none

def Client.configFormat : Client → Format
  | .codex | .vibe => .toml
  | .opencode => .jsonc
  | .claude | .pi | .agy => .json

def toolFilterKeys (client : Client) : List String :=
  ["enabled_tools", "disabled_tools"] ++
    (if client == .agy then ["enabledTools", "disabledTools"] else [])

def isMcpExecutable (path : System.FilePath) : Bool :=
  path.fileName == some "lean-beam-mcp" ||
    (System.Platform.isWindows && path.fileName.any (·.toLower == "lean-beam-mcp.exe"))

def command? (client : Client) (value : Json) : Option String := do
  let command ← field? value "command"
  if client == .opencode || client == .vibe then
    (((command.getArr?).toOption.bind (·[0]?)).bind (·.getStr?.toOption)).orElse fun _ =>
      if client == .vibe then command.getStr?.toOption else none
  else command.getStr?.toOption

def isBeam (client : Client) (name : String) (value : Json) : Bool :=
  name == "lean-beam" || ((command? client value).any fun command =>
    isMcpExecutable (System.FilePath.mk command) ||
      (client == .vibe && command.contains "lean-beam-mcp"))

def namedEntries (source : ConfigSource)
    (keyPrefix : String) (value : Json) (localScope := false) : Except Unit (Array Entry) := do
  let values ← object value
  -- Retain named overrides until every source has established the Beam aliases.
  return values.map fun (name, value) => {
    source := source.path.toString
    key := s!"{keyPrefix}.{name}"
    name
    value
    conditional := source.conditional
    scope := if localScope then .local
      else if source.role == .projectConfig then .project else .user
  }

def retainBeamAliases (client : Client) (entries : Array Entry) : Array Entry :=
  let names := (entries.filter fun entry => isBeam client entry.name entry.value).map (·.name)
  entries.filter fun entry => names.contains entry.name

partial def mentionsBeam : Json → Bool
  | .str text => text.contains "lean-beam"
  | .arr values => values.any mentionsBeam
  | .obj values => values.toArray.any fun (key, value) =>
      key.contains "lean-beam" || mentionsBeam value
  | _ => false

/-- Recognize references anywhere in a skill setting or a policy rule's patterns. -/
partial def mentionsPattern (names : Array String) : Json → Bool
  | .str text => text.contains "*" || text.contains "?" || names.any (fun name => text.contains name)
  | .arr values => values.any (mentionsPattern names)
  | .obj values => values.toArray.any fun (key, value) =>
      mentionsPattern names (.str key) || mentionsPattern names value
  | _ => false

/-- Tool maps select a tool at the outer key; nested native-tool patterns are not MCP names.
    Preserve explicit Beam references recursively, including unfamiliar policy containers. -/
def toolPolicyMayApply (names : Array String) (value : Json) : Bool :=
  mentionsBeam value || match object value with
  | .ok fields => fields.any fun (key, rule) =>
      mentionsPattern names (.str key) ||
        (["allow", "deny", "ask"].contains key && mentionsPattern names rule)
  | .error () => mentionsPattern names value

partial def mergeObjects (earlier later : Json) : Json :=
  match object earlier, object later with
  | .ok left, .ok right => Json.mkObj <| (right.foldl (fun entries (key, value) =>
      let merged := match entries.find? (·.1 == key) with
        | some (_, previous) => mergeObjects previous value
        | none => value
      (entries.filter (·.1 != key)).push (key, merged)) left).toList
  | _, _ => later

def decodeStandardLaunch (client : Client) (value : Json) : Except Unit (String × Array String) := do
  let _ ← object value
  if let some (key, _) := client.disabledSetting? then
    if let some setting := field? value key then
      let _ ← setting.getBool? |>.mapError (fun _ => ())
  let (command, commandArgs) ← if client == .vibe &&
      (field? value "command").any (·.getArr?.isOk) then do
    let some raw := field? value "command" | throw ()
    let values ← strings raw
    let some command := values[0]? | throw ()
    pure (command, values.extract 1 values.size)
  else do
    let some raw := field? value "command" | throw ()
    let command ← string raw
    pure (command, #[])
  let args ← match field? value "args" with
    | none => pure #[]
    | some args => strings args
  let args := commandArgs ++ args
  for key in ["env", "environment"] do
    if let some env := field? value key then
      for (_, setting) in ← object env do
        let _ ← string setting
  match client.transportKey? with
  | some transportKey =>
      if let some transport := field? value transportKey then
        let transport ← string transport
        unless transport == "stdio" do throw ()
      else if client == .vibe then throw ()
  | none => pure ()
  if (field? value "url").isSome then throw ()
  if let some parallel := field? value "supports_parallel_tool_calls" then
    let _ ← parallel.getBool? |>.mapError (fun _ => ())
  return (command, args)

def inspectRuntime (path : System.FilePath) (entry : Entry)
    (report : ClientReport) : IO ClientReport := do
  let home := (path.parent.getD path).parent.getD path
  let some location := installedRuntimeLocation? home
    | return report
  try
    for path in [location.installRoot / ".lean-beam-install-root", home / "manifest.json"] do
      match ← readFile path with
      | .text _ => pure ()
      | .missing | .notFile =>
          return add report .mcp "runtime.invalid" .error
            "The configured installed runtime has missing or non-regular installation metadata." entry.source entry.key
      | _ =>
          return add report .mcp "runtime.unreadable" .unknown
            "Installed runtime metadata could not be read within the inspection limit." entry.source entry.key
    match ← checkInstallRootMarker location.installRoot with
    | .error _ =>
        return add report .mcp "runtime.invalid" .error
          "The configured installed runtime has an invalid or missing ownership marker." entry.source entry.key
    | .ok () => pure ()
    match ← resolveRuntimeHome home with
    | .invalidInstalled _ | .source _ =>
        return add report .mcp "runtime.invalid" .error
          "The configured installed runtime has invalid installation metadata." entry.source entry.key
    | .installed _ =>
        return add report .mcp "runtime.metadata" .ok
          "The executable has recognized standalone installation metadata; runtime behavior was not tested."
          entry.source entry.key
  catch _ =>
    return add report .mcp "runtime.unreadable" .unknown
      "Installed runtime metadata could not be inspected." entry.source entry.key

def inspectExecutable (entry : Entry) (command : String)
    (report : ClientReport) : IO ClientReport := do
  if command.isEmpty then
    return add report .mcp "launch.empty" .error
      "The launch command is empty." entry.source entry.key
  if command.contains "$" || command.contains "{" || command.startsWith "~" then
    return add report .mcp "launch.expansion" .unknown
      "The launch command requires client-specific expansion; it was not evaluated." entry.source entry.key
  let path := System.FilePath.mk command
  if !path.isAbsolute then
    let message := if path.components.length > 1 then
      "The command depends on the client's working directory; it was not resolved."
    else "The command depends on the client's PATH; it was not resolved."
    return add report .mcp "launch.relative" .unknown message entry.source entry.key
      "Use an absolute path to the installed lean-beam-mcp wrapper for predictable launches."
  try
    -- Inspect before realPath: Lean can collapse permission and resolution failures into ENOENT.
    let metadata ← path.metadata
    if metadata.type != .file then
      return add report .mcp "launch.notFile" .error
        "The configured executable is not a regular file." entry.source entry.key
    let resolved ← Beam.resolveExistingPath path
    let executeBits ← Beam.fileExecuteBits resolved
    if executeBits == some false then
      return add report .mcp "launch.notExecutable" .error
        "The configured executable has no execute permission bits." entry.source entry.key
    let mut report := add report .mcp "launch.file" .ok
      "The configured executable exists as a regular file; it was not run." entry.source entry.key
    if executeBits.isNone then
      report := add report .mcp "launch.permissions" .unknown
        "Execution permissions are not checked on this platform." entry.source entry.key
    if !isMcpExecutable path then
      return add report .mcp "launch.custom" .unknown
        "A custom launcher is configured; its behavior is not inspected." entry.source entry.key
    inspectRuntime resolved entry report
  catch
  | .noFileOrDirectory .. | .inappropriateType .. =>
      return add report .mcp "launch.missing" .error
        "The configured executable or a symlink target does not exist." entry.source entry.key
        "Update the registration to an existing installed lean-beam-mcp wrapper."
  | .invalidArgument .. =>
      return add report .mcp "launch.unresolved" .error
        "The configured executable path cannot be resolved." entry.source entry.key
  | _ =>
      return add report .mcp "launch.unreadable" .unknown
        "The configured executable could not be inspected." entry.source entry.key

def inspectSkill (path : System.FilePath) (report : ClientReport) : IO ClientReport := do
  let result ← readFile path
  match result with
  | .text text =>
      let report := { report with
        discovered := true
        sources := report.sources.push { path := path.toString, role := .leanSkill, state := .ok } }
      if text.trimAscii.isEmpty then
        return add report .skill "skill.empty" .error "The Lean skill file is empty." path.toString
      -- Presence/readability is useful without pretending to implement each client's skill loader.
      return add report .skill "skill.readable" .ok
        "A non-empty Lean skill file is present and readable; client loading and custom skill sources are not verified." path.toString
  | other => return readProblem report path.toString .leanSkill .skill other

end Beam.Cli.ClientDoctor
