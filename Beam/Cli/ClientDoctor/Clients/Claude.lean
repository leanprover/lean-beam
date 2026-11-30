/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared

namespace Beam.Cli.ClientDoctor.Clients.Claude

open Lean
open Beam.Cli.ClientDoctor

structure DisabledPolicy where
  source : String
  key : String
  names : Array String
  projectOnly : Bool

def extractEntries (context : Context) (source : ConfigSource)
    (value : Json) : Except Unit (Array Entry) := do
  let mut result := #[]
  if let some servers := field? value "mcpServers" then
    result ← namedEntries source "mcpServers" servers
  if let some projects := field? value "projects" then
    let _ ← object projects
    if let some project := field? projects context.workspace.toString then
      let _ ← object project
      if let some servers := field? project "mcpServers" then
        result := result ++ (← namedEntries source "projects.<workspace>.mcpServers" servers true)
  return result

private def isSkillRule (rule : Json) : Bool :=
  rule.getStr?.toOption.any fun text => text == "Skill" || text.startsWith "Skill("

/-- Only exclude simple exact names known to be unrelated; retain unfamiliar rule syntax. -/
private def skillRuleMayApply : Json → Bool
  | .str text =>
      if text.startsWith "Skill(" && text.endsWith ")" then
        let name := ((text.drop 6).toString.dropEnd 1).toString
        let simple := !name.isEmpty && name.all fun ch =>
          (ch.toNat < 128 && ch.isAlphanum) || ch == '_' || ch == '-'
        !simple || name.contains "lean-beam"
      else true
  | _ => true

/-- Route skill access rules before generic tool-policy inspection; no permissions are evaluated.
    https://code.claude.com/docs/en/skills#restrict-claudes-skill-access -/
def splitPermissions (value : Json) : Json × Json := Id.run do
  let .ok fields := object value | return (value, .arr #[])
  let mut tools := #[]
  let mut skills := #[]
  for (key, setting) in fields do
    if ["allow", "deny", "ask"].contains key then
      if let .ok rules := setting.getArr? then
        skills := skills ++ rules.filter (fun rule =>
          (isSkillRule rule || rule == .str "*") && skillRuleMayApply rule)
        tools := tools.push (key, .arr <| rules.filter (!isSkillRule ·))
        continue
    tools := tools.push (key, setting)
  return (Json.mkObj tools.toList, .arr skills)

def inspectSettings (context : Context) (source : ConfigSource) (value : Json)
    (report : ClientReport) : ClientReport :=
  match (field? value "projects").bind (·.getObj?.toOption) with
  | some projects =>
      if projects.toArray.any (fun (key, _) => key != context.workspace.toString &&
          (Beam.pathRelativeToRoot? (System.FilePath.mk key) context.workspace).isSome) then
        add report .mcp "config.projectContext" .unknown
          "The user config records an ancestor workspace. Local-scope selection may depend on the client's launch context; inspect that workspace with --root."
          source.path.toString
      else report
  | none => report

def collectDisabledPolicies (context : Context) (source : ConfigSource) (value : Json)
    (report : ClientReport) : ClientReport × Array DisabledPolicy := Id.run do
  let mut report := report
  let mut policies := #[]
  let project? := (field? value "projects").bind (field? · context.workspace.toString)
  for (keyPrefix, parent?) in #[("", some value), ("projects.<workspace>.", project?)] do
    if let some parent := parent? then
      for key in ["disabledMcpServers", "disabledMcpjsonServers"] do
        if let some setting := field? parent key then
          match strings setting with
          | .error () =>
              report := add report .mcp "config.policyShape" .unknown
                "A Claude disabled-server setting has an unsupported shape; expected an array of server names."
                source.path.toString (keyPrefix ++ key)
                "Review this setting against the installed client's configuration format."
          | .ok names =>
              policies := policies.push {
                source := source.path.toString
                key := keyPrefix ++ key
                names
                projectOnly := key == "disabledMcpjsonServers" }
  return (report, policies)

/-- Claude precedence is per name, local > project > user, with whole-entry replacement.
    Retain formerly recognized aliases if an override changes their shape or launcher.
    https://code.claude.com/docs/en/mcp#scope-hierarchy-and-precedence -/
def selectEntries (entries : Array Entry) : Array Entry :=
  entries.filter fun entry =>
    !(entries.any fun other => other.name == entry.name && other.scope.priority > entry.scope.priority)

def disabledPoliciesFor (policies : Array DisabledPolicy) (entry : Entry) : Array DisabledPolicy :=
  policies.filter fun policy => policy.names.contains entry.name &&
    (!policy.projectOnly || entry.scope == .project)

def mcpSetupAction : String :=
  "run `claude mcp add --scope user lean-beam -- \"/absolute/path/to/lean-beam-mcp\"`"

end Beam.Cli.ClientDoctor.Clients.Claude
