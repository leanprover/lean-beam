/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Installation.Components
import Beam.Install.Checksum

open Lean

namespace Beam.Installation

def installManifestSchemaVersion : Nat :=
  4

structure InstallManifest where
  schemaVersion : Nat
  payloadHash : String
  sourceCommit : Option String
  components : Beam.Installation.Components
  artifacts : Array Beam.Installation.Artifact
  deriving BEq, FromJson, ToJson

def parseInstallManifest (json : Json) : Except String InstallManifest := do
  let schema ← json.getObjValAs? Nat "schemaVersion"
  unless schema == installManifestSchemaVersion do
    throw s!"unsupported install manifest schemaVersion {schema}"
  let manifest : InstallManifest ← fromJson? json
  unless Beam.Installation.hexDigest 64 manifest.payloadHash do
    throw "install manifest payloadHash must be a SHA-256 digest"
  manifest.components.validate manifest.artifacts
  pure manifest

def readInstallManifest (path : System.FilePath) : IO InstallManifest := do
  let json ← IO.ofExcept <| Json.parse (← IO.FS.readFile path)
  IO.ofExcept <| parseInstallManifest json

/-- The complete record participates in the generation digest, with the digest itself blank. -/
def InstallManifest.generation (manifest : InstallManifest) (hashes : Beam.Install.Checksum.Context) :
    IO String :=
  hashes.textHash ((toJson { manifest with payloadHash := "" }).pretty ++ "\n")

def readGenerationManifest (path : System.FilePath) (payload : String)
    (hashes : Beam.Install.Checksum.Context) : IO InstallManifest := do
  let manifest ← readInstallManifest path
  unless manifest.payloadHash == payload && (← manifest.generation hashes) == payload do
    throw <| IO.userError "installation manifest does not match its generation directory"
  pure manifest

/-- The installer's read-only preflight protocol. Check all selectors before emitting any. -/
def printInstallManifestTargets (path : System.FilePath) (payload : String) : IO Unit := do
  let manifest ← readGenerationManifest path payload (← Beam.Install.Checksum.select)
  let names := manifest.components.targets.map (·.toolchain)
  for name in names do
    if name.startsWith "-" || name == "." || name == ".." ||
        name.toList.any (fun c => c.isWhitespace || c.toNat < 32 || c == '\\' || c == ',') then
      throw <| IO.userError "installation manifest has an invalid toolchain name"
  for name in names do
    IO.println name

end Beam.Installation
