/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Clients.Agy
import Beam.Cli.ClientDoctor.Clients.Claude
import Beam.Cli.ClientDoctor.Clients.Codex
import Beam.Cli.ClientDoctor.Clients.OpenCode
import Beam.Cli.ClientDoctor.Clients.Pi
import Beam.Cli.ClientDoctor.Clients.Vibe
import Beam.Cli.ClientDoctor.Shared
import Beam.Config.Agy

namespace Beam.Cli.ClientDoctor

open Lean
open Beam.Config
open Beam.Cli.ClientDoctor.Clients

private def entries (context : Context) (client : Client) (source : ConfigSource)
    (value : Json) : Except Unit (Array Entry) := do
  let _ ← object value
  if source.settingsOnly then return #[]
  match client with
  | .pi => return #[]
  | .codex => Codex.extractEntries source value
  | .opencode => OpenCode.extractEntries source value
  | .claude => Claude.extractEntries context source value
  | .vibe => Vibe.extractEntries source value
  | .agy => Agy.extractEntries source value

private def collectPolicies (client : Client) (source : ConfigSource) (value : Json) : Array PolicySetting := Id.run do
  let setting (key : String) (value : Json) (area : CheckArea := .mcp) : PolicySetting :=
    { source := source.path.toString, key, value, area, conditional := source.conditional }
  let mut result := #[]
  for key in ["permissions", "permission", "tools"] ++ toolFilterKeys client ++ ["skills"] do
    if client == .pi && key == "skills" then continue
    let some raw := field? value key | continue
    if key == "skills" then
      result := result.push (setting key raw .skill)
    else if client == .claude && key == "permissions" then
      let (tools, skills) := Claude.splitPermissions raw
      result := result.push (setting key tools)
      if skills != .arr #[] then result := result.push (setting key skills .skill)
    else if client == .opencode && key == "permission" then
      result := result ++ OpenCode.collectPermissionPolicies source raw
    else result := result.push (setting key raw)
  if client == .claude then
    if let some overrides := field? value "skillOverrides" then
      result := result.push (setting "skillOverrides" overrides .skill)
  if client == .vibe then
    if let some enabled := field? value "enable_mcp" then
      result := result.push (setting "enable_mcp" enabled)
  return result

private def inspectPolicies (client : Client) (policies : Array PolicySetting) (entries : Array Entry)
    (report : ClientReport) (sourcesComplete : Bool) : ClientReport := Id.run do
  let mut report := report
  let aliases := entries.map (·.name)
  let names := #["lean-beam"] ++ aliases ++
    (if client == .opencode then aliases.map OpenCode.alias
     else if client == .vibe then aliases.map Vibe.alias else #[])
  for policy in policies do
    if let .skill := policy.area then
      if (client == .claude && policy.key == "permissions") ||
          policy.value.getStr?.isOk || mentionsPattern #["lean-beam"] policy.value then
        report := add report .skill "policy.notEvaluated" .unknown
          "Skill permissions may restrict Beam; review them in your client."
          policy.source policy.key
      continue
    if client == .vibe && policy.key == "enable_mcp" then
      report := Vibe.inspectEnableMcpPolicy policies policy entries report sourcesComplete
      continue
    let value := policy.value
    let allowList := client == .vibe && policy.key == "enabled_tools" &&
      (value.getArr?.toOption.any (!·.isEmpty))
    if (!entries.isEmpty || mentionsBeam value) &&
        (allowList || value.getStr?.isOk || toolPolicyMayApply names value) then
      report := add report .mcp "policy.notEvaluated" .unknown
        "Tool permissions may restrict Beam; review them in your client."
        policy.source policy.key
  return report

private def inspectSettings (context : Context) (client : Client) (source : ConfigSource)
    (value : Json) (report : ClientReport) : ClientReport :=
  match client with
  | .codex => Codex.inspectSettings source value report
  | .claude => Claude.inspectSettings context source value report
  | .opencode | .vibe | .pi | .agy => report

private def decodeLaunch (client : Client) (value : Json) : Except Unit (String × Array String) :=
  match client with
  | .agy => Agy.decodeLaunch value
  | .opencode => OpenCode.decodeLaunch value
  | .vibe => Vibe.decodeLaunch value
  | .codex | .claude | .pi => decodeStandardLaunch client value

private def inspectEntry (client : Client) (entry : Entry)
    (report : ClientReport) (checkLaunch : Bool) : IO ClientReport := do
  let value := entry.value
  let mut report := report
  if client != .agy && !(object value).isOk then
    return add report .mcp "config.entryShape" .unknown
      "A Beam server definition has an unsupported shape; expected a server object."
      entry.source entry.key
      "Review this definition against the installed client's MCP configuration format."
  -- Overrides may legally provide only some fields. Validate launches only after selection.
  if !checkLaunch then
    return add report .mcp "mcp.definition" .ok
      "A Beam registration was found; its launch settings were not verified."
      entry.source entry.key
  if client.disabledSetting?.any (fun (key, flag) => field? value key == some (.bool flag)) then
    return add report .mcp "mcp.disabled" .error
      "Beam's MCP registration is explicitly disabled." entry.source entry.key
      "Enable the registration in this client if you intend to use Beam through MCP."
  if client == .opencode && OpenCode.isPartialOverride value then
    return add report .mcp "config.partial" .unknown
      "This OpenCode entry only overrides an inherited server; its base definition is outside the inspected files."
      entry.source entry.key
      "Provide the complete local server definition to verify its launch command."
  match decodeLaunch client value with
  | .error () =>
      return add report .mcp "mcp.invalidEntry" .error
        "Beam's local MCP entry has missing or incorrectly typed launch fields, or a non-stdio transport."
        entry.source entry.key
        (if client == .opencode then "Use type = local and a non-empty command array of strings."
         else if client == .vibe then "Provide name, transport = stdio, and a command string or non-empty string array; args must be a string array."
         else "Provide a command string for stdio; args must be an array of strings.")
  | .ok (command, args) =>
      report := add report .mcp "mcp.entry" .ok "Beam's local MCP launch fields have valid types." entry.source entry.key
      if client == .codex then
        report := Codex.inspectEntryExtras entry report
      for key in toolFilterKeys client ++ ["env", "environment", "cwd"] do
        if (field? value key).any (fun setting => setting != Json.mkObj [] && setting != .arr #[]) then
          report := add report .mcp "launch.overrides" .unknown
            "Tool filters, environment, or working-directory overrides are configured; their effect is not verified."
            entry.source (entry.key ++ "." ++ key)
      if !args.isEmpty &&
          !(isMcpExecutable (System.FilePath.mk command) && Beam.Config.Agy.isSupportedToolsetArgs args) then
        report := add report .mcp "launch.arguments" .unknown
          "Additional launch arguments are configured; their behavior is not verified." entry.source entry.key
      if client == .vibe && Vibe.needsCommandSplitting value command then
        return add report .mcp "launch.commandSyntax" .unknown
          "Vibe's command string requires argument splitting; its executable was not verified."
          entry.source entry.key
          "Use a command array with the executable path as its first element."
      inspectExecutable { entry with source := entry.commandSource?.getD entry.source } command report

private def mcpSetupRemediation? (context : Context) (client : Client)
    (explicitConfig : Bool) : IO (Option String) := do
  let action? ← match client with
    | .codex => pure (some Codex.mcpSetupAction)
    | .claude => pure (some Claude.mcpSetupAction)
    | .opencode => pure (some OpenCode.mcpSetupAction)
    | .vibe => pure (some Vibe.mcpSetupAction)
    | .agy => pure (some (← Agy.mcpSetupAction context))
    | .pi => pure none
  return action?.map fun action =>
    if explicitConfig then
      s!"Add the client-specific Beam MCP registration to this file if needed. Setup: {setupGuideUrl}#mcp-setup."
    else
      s!"For MCP use, {action}. Setup: {setupGuideUrl}#mcp-setup."

def inspectClient (context : Context) (client : Client) (dirs : Array System.FilePath)
    (configOverride? : Option System.FilePath := none) : IO ClientReport := do
  let context ← if client == .agy then
      pure { context with userHome := ← physicalUserHome context }
    else pure context
  let dirs ← if client == .agy && configOverride?.isNone then workspaceDirectories context (agy := true)
    else pure dirs
  let mut plan := locations context client dirs
  if client == .vibe && configOverride?.isNone && (clientHome context .vibe).isAbsolute then
    if let some path ← vibeProjectConfig? context then
      if !plan.configs.any (·.path == path) then
        plan := { plan with configs := plan.configs.push {
          path, format := .toml, role := .projectConfig, conditional := true } }
  if let some path := configOverride? then
    let source : ConfigSource := {
      path
      format := client.configFormat
      role := .explicitConfig
      settingsOnly := client == .pi
    }
    plan := { plan with configs := #[source], skills := #[] }
  let mut report : ClientReport := {
    client
    mcp := if client == .pi then .notApplicable else .notConfigured
    skill := if configOverride?.isSome then .outOfScope else .notConfigured }
  let configArea := if client == .pi then CheckArea.skill else .mcp
  if !(clientHome context client).isAbsolute && configOverride?.isNone then
    return add { report with
      discovered := true
      mcp := if client == .pi then .notApplicable else .unverified
      skill := .unverified } .general "location.relative" .error
      "The client home override must be an absolute path. No client files were inspected."
  if client == .claude && (context.env? "CLAUDE_CONFIG_DIR").isSome && configOverride?.isNone then
    report := add { report with discovered := true } .mcp "config.clientHome" .unknown
      "CLAUDE_CONFIG_DIR selects a client home outside the installer's location conventions. Use --config to inspect its MCP config explicitly."
  let mut found : Array Entry := #[]
  let mut policies : Array Claude.DisabledPolicy := #[]
  let mut toolPolicies : Array PolicySetting := #[]
  let mut conditional := false
  -- Absence is inspected; unread or undecodable layers cannot establish effective settings.
  let mut sourcesComplete := true
  let mut opencodeProjects := 0
  let mut opencodeDirectories := 0
  for source in plan.configs do
    if !source.path.isAbsolute then
      sourcesComplete := false
      report := add { report with discovered := true } configArea "location.relative" .unknown
        "A config override is relative; it was not resolved against an assumed client launch directory."
      continue
    match ← readFile source.path with
    | .text text =>
        report := { report with
          discovered := true
          sources := report.sources.push { path := source.path.toString, role := source.role, conditional := source.conditional, state := .ok } }
        let parsed ← if client == .agy then pure (parseAgyConfig text)
          else parseConfig source.format text
        match parsed with
        | .error () =>
            sourcesComplete := false
            report := add report configArea "config.syntax" .error
              "Configuration is not valid JSON/TOML for this client; source text is omitted." source.path.toString
        | .ok value =>
            toolPolicies := toolPolicies ++ collectPolicies client source value
            report := inspectSettings context client source value report
            if client == .claude then
              let (updated, collected) := Claude.collectDisabledPolicies context source value report
              report := updated
              policies := policies ++ collected
            match entries context client source value with
            | .error () =>
                sourcesComplete := false
                report := add report configArea "config.shape" .unknown
                  (if client == .pi then "Configuration has an unsupported shape; expected a settings object."
                   else "Configuration has an unsupported shape; expected a config object and the client's MCP server container.")
                  source.path.toString none
                  "Review this file against the installed client's configuration format."
            | .ok selected =>
                found := found ++ selected
                if client == .opencode && (field? value "mcp").isSome then
                  if source.role == .projectConfig then
                    opencodeProjects := opencodeProjects + 1
                  if source.role == .projectDirectory then
                    opencodeDirectories := opencodeDirectories + 1
                -- A Vibe project config may replace the server collection even with an empty array.
                conditional := conditional || (source.conditional &&
                  (!selected.isEmpty || (client == .vibe && (field? value "mcp_servers").isSome)))
                if client == .pi then report ← Pi.inspectSettings context source value report configOverride?.isNone
    | other =>
        match other with
        | .missing => pure ()
        | _ => sourcesComplete := false
        report := readProblem report source.path.toString source.role configArea other source.conditional
        if configOverride?.isSome then report := { report with discovered := true }
        if configOverride?.isSome then
          if let .missing := other then
            report := add report configArea "config.missing" .error
              "The explicitly selected config file does not exist." source.path.toString
  let inlineOverride := client == .opencode && configOverride?.isNone &&
    (context.env? "OPENCODE_CONFIG_CONTENT").isSome
  if inlineOverride then
    report := { report with discovered := true }
    report := add report .mcp "config.inlineOverride" .unknown
      "OPENCODE_CONFIG_CONTENT is set; its value and effects are not inspected."
  found := retainBeamAliases client found
  if client == .codex then conditional := found.any (·.conditional)
  if client == .vibe && Vibe.hasDuplicateEntry found then
    report := add report .mcp "mcp.duplicate" .error
      "More than one Beam server entry is defined in the same Vibe config."
  let mut sourceEntriesAdmitted := true
  if client == .opencode then
    let mut prepared := #[]
    for entry in found do
      let (entry?, updated) := OpenCode.prepareEntry entry report
      report := updated
      if let some entry := entry? then prepared := prepared.push entry
    sourceEntriesAdmitted := prepared.size == found.size
    found := OpenCode.mergeEntries prepared
    conditional := !found.isEmpty && (opencodeProjects > 1 || opencodeDirectories > 1)
  let selected := if client == .claude then Claude.selectEntries found else found
  report := inspectPolicies client toolPolicies selected report sourcesComplete
  let selectionConditional := if client == .claude then
      selected.any fun entry => entry.conditional || (selected.filter (·.name == entry.name)).size > 1
    else conditional
  let checkLaunch := (selected.size == 1 || client == .opencode) && !selectionConditional &&
    !inlineOverride && sourceEntriesAdmitted && sourcesComplete
  if (selected.size > 1 && client != .opencode && client != .claude) || selectionConditional then
    report := add report .mcp "config.layers" .unknown
      "Beam has multiple registrations or settings that depend on client trust."
      (remediation? := some "Check which Beam registration your client uses.")
  for entry in selected do
    if client == .claude then
      let disabled := Claude.disabledPoliciesFor policies entry
      if !disabled.isEmpty && sourcesComplete then
        for policy in disabled do
          report := add report .mcp "mcp.disabled" .error
            s!"Beam server {(toJson entry.name).compress} is explicitly disabled for the selected scope."
            policy.source policy.key
            "Remove this server's name from the disabled list if you intend to use it through MCP."
        continue
    let checkEntry := if client == .claude then
        sourcesComplete && !entry.conditional && (selected.filter (·.name == entry.name)).size == 1
      else checkLaunch
    report ← inspectEntry client entry report checkEntry
  if client == .agy && configOverride?.isNone then
    report ← Agy.inspectCustomLayers context dirs report
  if selected.isEmpty && (report.mcp == .notConfigured || report.mcp == .notApplicable) then
    report := add report .general (if client == .pi then "mcp.notApplicable" else "mcp.notConfigured") .notConfigured
      (if client == .pi then "Beam uses Pi's CLI skill; no native Pi MCP configuration is inspected."
       else "No Beam MCP registration found. Optional for CLI/skill use.")
      (remediation? := ← mcpSetupRemediation? context client configOverride?.isSome)
  for path in plan.skills do report ← inspectSkill path report
  if report.skill == .notConfigured && configOverride?.isNone then
    report := add report .general "skill.notConfigured" .notConfigured
      (if client == .pi then "No Lean skill found for Pi's CLI workflow."
       else "No Lean skill found. Optional for MCP use.")
      (remediation? := some s!"For agent CLI use, install the complete skills/lean-beam directory, including references. Setup: {setupGuideUrl}#install-the-lean-skill-manually.")
  return report

end Beam.Cli.ClientDoctor
