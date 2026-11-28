/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Installation.Manifest
import Beam.Install.Checksum

open Lean Beam.Installation

namespace Beam.Install.Generation

/-- The complete record participates in the generation digest, with the digest itself blank. -/
def digest (hashes : Checksum.Context) (manifest : InstallManifest) :
    IO String :=
  hashes.textHash ((toJson { manifest with payloadHash := "" }).pretty ++ "\n")

def read (path : System.FilePath) (payload : String)
    (hashes : Checksum.Context) : IO InstallManifest := do
  let manifest ← readInstallManifest path
  unless manifest.payloadHash == payload && (← digest hashes manifest) == payload do
    throw <| IO.userError "installation manifest does not match its generation directory"
  pure manifest

/-- The installer's read-only preflight protocol. Check all selectors before emitting any. -/
def printTargets (path : System.FilePath) (payload : String) : IO Unit := do
  let manifest ← read path payload (← Checksum.select)
  let names := manifest.components.targets.map (·.toolchain)
  for name in names do
    if name.startsWith "-" || name == "." || name == ".." ||
        name.toList.any (fun c => c.isWhitespace || c.toNat < 32 || c == '\\' || c == ',') then
      throw <| IO.userError "installation manifest has an invalid toolchain name"
  for name in names do
    IO.println name

end Beam.Install.Generation
