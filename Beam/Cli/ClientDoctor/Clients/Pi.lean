/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Beam.Cli.ClientDoctor.Shared

namespace Beam.Cli.ClientDoctor.Clients.Pi

open Lean
open Beam.Cli.ClientDoctor

/-- Only classify package sources whose cached manifest makes skill discovery unambiguous.
    Unavailable packages and filters remain unknown; never ask npm or Pi to resolve them. -/
def inspectSettings (context : Context) (source : ConfigSource) (value : Json)
    (report : ClientReport) (inspectPackages : Bool) : IO ClientReport := do
  let mut report := report
  for key in ["skills", "packages"] do
    if let some setting := field? value key then
      let .ok values := setting.getArr?
        | return add report .skill "settings.invalid" .error "Skill/package sources must be arrays."
            source.path.toString key
      let mut unresolved := false
      for item in values do
        if key == "skills" then
          unresolved := true
          continue
        -- An explicit empty resource filter disables skill collection for this package.
        if field? item "skills" == some (.arr #[]) && field? item "autoload" != some (.bool false) &&
            ((field? item "source").bind (·.getStr?.toOption)).any (!·.isEmpty) then
          continue
        let some spec := item.getStr?.toOption
          | unresolved := true; continue
        let mut package? : Option System.FilePath := none
        if spec.startsWith "npm:" then
          let raw := (spec.drop 4).toString
          let parts := raw.splitOn "@"
          let name := if raw.startsWith "@" then "@" ++ (parts[1]?.getD "") else parts[0]?.getD ""
          let segments := name.splitOn "/"
          if !name.isEmpty && !segments.any (fun part => part.isEmpty || part == "." || part == "..") &&
              ((name.startsWith "@" && segments.length == 2) || (!name.startsWith "@" && segments.length == 1)) then
            let base := if source.conditional then context.workspace / ".pi"
              else clientHome context .pi
            package? := some (base / "npm" / "node_modules" / name)
        else if spec.startsWith "./" || spec.startsWith "../" || (System.FilePath.mk spec).isAbsolute then
          let path := System.FilePath.mk spec
          package? := some (if path.isAbsolute then path else source.path.parent.getD context.workspace / path)
        let some package := package? | unresolved := true; continue
        if !inspectPackages then unresolved := true; continue
        let manifestPath := package / "package.json"
        let contents ← readFile manifestPath
        let state := match contents with
          | .text _ => Status.ok
          | .missing => .notConfigured
          | _ => .unknown
        report := { report with sources := report.sources.push {
          path := manifestPath.toString, role := .packageManifest, state } }
        match contents with
        | .text text =>
            let .ok manifest := Json.parse text | unresolved := true; continue
            let some pi := field? manifest "pi" | unresolved := true; continue
            let .ok _ := object pi | unresolved := true; continue
            if (field? pi "skills").isSome && field? pi "skills" != some (.arr #[]) then
              unresolved := true
        | _ => unresolved := true
      if unresolved then
        report := add report .skill "skills.customSources" .unknown
          "Additional Pi skill sources or uncached packages need review; package code was not run."
          source.path.toString key
          "Review the skills/packages setting in Pi. Doctor checks standard Lean skill locations only."
      else if !values.isEmpty then
        report := add report .general "pi.packages" .ok
          "Cached package manifests or explicit filters declare no additional skills."
          source.path.toString key
  return report

end Beam.Cli.ClientDoctor.Clients.Pi
