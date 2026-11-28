/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Install.Agy
import Beam.Install.ClientConfig
import Beam.Install.Construction
import Beam.Installation.StandaloneLayout

private def readRetainedTargets (directory : System.FilePath) : IO (Array Beam.Installation.Target) := do
  let manifest ← Beam.Install.Generation.read (directory / "manifest.json") (directory.fileName.getD "")
    (← Beam.Install.Checksum.select)
  pure manifest.components.targets

/-- Maintainer/installer construction tool. Deliberately absent from the installed artifact set. -/
def main (args : List String) : IO Unit := do
  match args with
  | "construct" :: source :: frontendSdk :: root :: commit :: toolchains =>
      let downloads := (← IO.getEnv "BEAM_INSTALL_DOWNLOAD_TOOLCHAINS").getD "" |>.splitOn "\n"
      let retained ← match ← IO.getEnv "BEAM_INSTALL_RETAINED_GENERATION" with
        | none | some "" => pure #[]
        | some generation => readRetainedTargets generation
      let manifest ← Beam.Install.Construction.construct source frontendSdk root
        (if commit == "-" then none else some commit) toolchains downloads retained
      IO.println manifest.payloadHash
  | ["verify", root] =>
      discard <| Beam.Install.Construction.verify root
  | ["verify-installed", root] =>
      Beam.Installation.validateInstalledRuntimeForReuse root
      discard <| Beam.Install.Construction.verify root
  | ["generation-targets", path, payload] => Beam.Install.Generation.printTargets path payload
  | ["verify-retained-generation", directory] =>
      discard <| Beam.Install.Construction.fingerprintRetainedTargets (← readRetainedTargets directory)
  | ["layout"] => IO.println (Lean.toJson Beam.Installation.standaloneLayout).compress
  | "agy-mcp" :: args => Beam.Install.Agy.run args
  | ["codex-mcp", path, snapshot] => Beam.Install.ClientConfig.codexParallelTools path snapshot
  | ["claude-mcp", path] => Beam.Install.ClientConfig.claudeUserRegistration path
  | _ => throw <| IO.userError "usage: beam-install-runtime construct SOURCE FRONTEND-SDK STAGING SOURCE-COMMIT|- TARGET... | verify ROOT | verify-installed ROOT | generation-targets MANIFEST PAYLOAD | verify-retained-generation ROOT | layout | agy-mcp ... | codex-mcp CONFIG SNAPSHOT | claude-mcp CONFIG"
