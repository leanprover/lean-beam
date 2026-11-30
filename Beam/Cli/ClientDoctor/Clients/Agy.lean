/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared
import Beam.Config.Agy

namespace Beam.Cli.ClientDoctor.Clients.Agy

open Lean
open Beam.Config
open Beam.Cli.ClientDoctor

def extractEntries (source : ConfigSource) (value : Json) : Except Unit (Array Entry) := do
  let _ ← object value
  match field? value "mcpServers" with
  | none => return #[]
  | some servers => namedEntries source "mcpServers" servers

def decodeLaunch (value : Json) : Except Unit (String × Array String) := do
  let launch ← (Agy.validateEntry value).mapError (fun _ => ())
  let some command := launch.command? | throw ()
  return (command, launch.args)

/-- Surface Antigravity JSON manifests and Beam-bearing plugin directories without claiming full plugin evaluation. -/
def inspectCustomLayers (context : Context) (dirs : Array System.FilePath)
    (report : ClientReport) : IO ClientReport := do
  let mut report := report
  for root in agyCustomizationRoots context dirs do
    let skillsConfig := root / "skills.json"
    let skillsPresent ← try
        pure ((← Beam.observeEntry skillsConfig) != .absent)
      catch _ => pure false
    if skillsPresent then
      report := { report with discovered := true }
      report := add report .skill "agy.skillsConfig" .unknown
        "Antigravity skills.json may declare additional or filtered skill sources; doctor checks standard skill directories only."
        skillsConfig.toString
        (remediation? := some "Review skills.json if your Lean skill is registered outside standard skills/ directories.")
    let pluginsConfig := root / "plugins.json"
    let pluginsConfigPresent ← try
        pure ((← Beam.observeEntry pluginsConfig) != .absent)
      catch _ => pure false
    if pluginsConfigPresent then
      report := { report with discovered := true, skill := report.skill.observe .unknown }
      report := add report .mcp "agy.pluginsConfig" .unknown
        "Antigravity plugins.json may declare plugins providing MCP servers or skills; doctor inspects mcp_config.json and standard skill directories only."
        pluginsConfig.toString
        (remediation? := some "Review plugins.json and config.json plugin enablement if Beam is configured through a plugin.")
    let pluginsDir := root / "plugins"
    let pluginsEntries? ← try
        if (← pluginsDir.metadata).type == .dir then pure (some (← pluginsDir.readDir))
        else pure (some #[])
      catch
      | .noFileOrDirectory .. | .inappropriateType .. =>
          if ← isAbsentEntry pluginsDir then pure (some #[]) else pure none
      | _ => pure none
    match pluginsEntries? with
    | none =>
        report := { report with discovered := true, skill := report.skill.observe .unknown }
        report := add report .mcp "agy.pluginLayer" .unknown
          "Antigravity plugins/ directory could not be read; plugin MCP servers and skills are not verified."
          pluginsDir.toString
          (remediation? := some "Check permissions on plugins/ or review plugin status via `agy plugin list`.")
    | some pluginEntries =>
      for entry in pluginEntries do
        let pluginDir := entry.path
        let isDir ← try pure ((← pluginDir.metadata).type == .dir) catch _ => pure false
        if !isDir then continue
        let pluginSkill := pluginDir / "skills" / "lean-beam" / "SKILL.md"
        let hasBeamSkill ← try
            pure ((← Beam.observeEntry pluginSkill) != .absent)
          catch _ => pure false
        let pluginMcp := pluginDir / "mcp_config.json"
        let hasBeamMcp ← match ← readFile pluginMcp with
          | .text text =>
              match parseAgyConfig text with
              | .ok value =>
                  let pluginSource : ConfigSource := { path := pluginMcp, format := .json }
                  pure (match extractEntries pluginSource value with
                    | .ok parsed => !(retainBeamAliases .agy parsed).isEmpty
                    | .error () => mentionsBeam value)
              | .error _ => pure (hasBeamSkill || entry.fileName.contains "lean-beam")
          | .missing => pure false
          | _ => pure (hasBeamSkill || entry.fileName.contains "lean-beam")
        if hasBeamSkill || hasBeamMcp then
          report := { report with discovered := true }
          if hasBeamMcp && hasBeamSkill then
            report := { report with skill := report.skill.observe .unknown }
          let area := if hasBeamMcp then CheckArea.mcp else .skill
          report := add report area "agy.pluginLayer" .unknown
            "A Beam plugin layer was found under plugins/; plugin enablement and config.json overrides are not verified."
            pluginDir.toString
            (remediation? := some "Review plugin status via `agy plugin list` or check config.json.")
  return report

def mcpSetupAction (context : Context) : IO String := do
  if !((context.env? "BEAM_AGY_HOME").getD "").isEmpty then
    let path := clientHome context .agy / "mcp_config.json"
    let path ← try Beam.resolvePathForCreation path catch _ => pure path
    return s!"add the documented `mcpServers.lean-beam` entry to `{path}`"
  else
    return "run `agy mcp add lean-beam -- \"/absolute/path/to/lean-beam-mcp\"` or add the documented `mcpServers.lean-beam` entry to `~/.gemini/config/mcp_config.json`"

end Beam.Cli.ClientDoctor.Clients.Agy
