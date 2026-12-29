/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Install.Construction
import Beam.Cli.Installation
import Beam.Cli.Output

open Beam Beam.Cli Beam.Installation

private def require (condition : Bool) (message : String) : IO Unit :=
  unless condition do throw <| IO.userError message

private def write (root : System.FilePath) (relative text : String) : IO Unit := do
  let path := root / relative
  if let some parent := path.parent then IO.FS.createDirAll parent
  IO.FS.writeFile path text

private def accepted (installation : Installation) (project : System.FilePath) : IO Beam.Runtime.Description := do
  match ← installation.lookup project with
  | .ok reference => pure reference.description
  | .error error => throw <| IO.userError error.message

private def rejected (installation : Installation) (project : System.FilePath) : IO Unit := do
  match ← installation.lookup project with
  | .error _ => pure ()
  | .ok _ => throw <| IO.userError "unavailable or invalid installation unexpectedly admitted a runtime"

private def checkUnavailableContext (installation : Installation) (project : System.FilePath)
    (context : TargetInstallContext := .unrecognized) : IO Unit := do
  IO.FS.writeFile (project / "lean-toolchain") "foreign-alias\n"
  let .error (.unavailable target) ← installation.lookup project
    | throw <| IO.userError "expected a typed unavailable target"
  require (target.selected.path == project / "lean-toolchain" && target.selected.text == "foreign-alias")
    "lookup lost its selected file or text"
  require (target.retainedTargets == #["fixture-0", "fixture-1"])
    "lookup lost part of the installation's target set"
  require (target.installContext == context) "lookup guessed or lost its installation context"
  let .error failure ← (installation.runtime.resolve project).run
    | throw <| IO.userError "CLI admitted an unavailable target"
  require (failure.failure.error.code == "setupError") "target failure changed its CLI code"
  let publicJson := (prepareFailureResponse failure).json
  let data ← IO.ofExcept <| publicJson.getObjVal? "error" >>= (·.getObjVal? "data")
  require ((data.getObjValAs? String "selector_path").toOption == some (project / "lean-toolchain").toString)
    "public failure omitted the selecting path"
  require ((data.getObjValAs? String "selector_text").toOption == some "foreign-alias")
    "public failure omitted the requested selector"
  require ((data.getObjValAs? (Array String) "retained_targets").toOption == some target.retainedTargets)
    "public failure lost retained targets"
  require ((data.getObjVal? "projection_error").toOption.isNone) "target data failed its public schema"
  match target.remedy with
  | .install command _ =>
      let invocation : Beam.CommandInvocation := { executable := "bash", arguments := #["-c", command] }
      require (failure.remedyCommand? == some invocation &&
        (data.getObjValAs? Beam.CommandInvocation "remedy_command").toOption == some invocation)
        "CLI lost the copyable installer command"
      require (!failure.failure.error.message.endsWith ("\n" ++ command))
        "CLI embedded the separately rendered remedy in its explanation"
  | .manual _ =>
      require (failure.remedyCommand?.isNone && (data.getObjVal? "remedy_command").toOption.isNone)
        "CLI invented an installer command without a supported context"

private structure RemedyFixtureOutput where
  custom : String
  official : String
  installRoot : String
  deriving Lean.ToJson

private def checkUnsupportedOfficialGuidance (detail : String) : IO Unit := do
  require ((detail.splitOn "does not support official target").length > 1)
    "unsupported official target lost its explanation"
  require ((detail.splitOn "supports the project's existing Lean toolchain").length > 1 &&
    (detail.splitOn "leave the project's lean-toolchain and dependency pins unchanged").length > 1)
    "unsupported target guidance invited changing the project's toolchain or dependency pins"
  require ((detail.splitOn "select a supported exact target").length == 1)
    "unsupported target guidance suggested selecting another project toolchain"

private def remedyExample (directory : System.FilePath) : IO Unit := do
  let root := directory / "install root's"
  let target : UnavailableTarget := {
    selected := {
      path := directory / "project's/lean-toolchain"
      text := "requested'alias"
      command := directory / "sdk/bin/lean"
      installerToolchain? := some "requested'alias" }
    installationRoot := root / "versions" / String.ofList (List.replicate 64 'a')
    installContext := .current root
    retainedTargets := #["leanprover/lean4:v4.37.0", "retained'alias"]
    sourceCommit? := some (String.ofList (List.replicate 40 'b')) }
  let .install custom precondition := target.remedy
    | throw <| IO.userError "named targets did not produce an installer remedy"
  require ((precondition.splitOn "source checkout").length > 1) "remedy omitted its checkout precondition"
  let release := { target with selected.installerToolchain? := some "leanprover/lean4:v4.37.1" }
  let .install official _ := release.remedy
    | throw <| IO.userError "compatible release did not produce an installer remedy"
  for unsupported in ["leanprover/lean4:v4.33.1", "leanprover/lean4:stable", "alias with spaces",
      "-option", "alias,alias", ".", "..", "alias\\name"] do
    let bad := { target with selected.installerToolchain? := some unsupported }
    match bad.remedy with
    | .manual detail =>
        if unsupported.startsWith "leanprover/lean4:" then checkUnsupportedOfficialGuidance detail
    | .install .. => throw <| IO.userError "unsupported selector received an installer command"
  let unsupportedBundle := { target with
    installContext := .bundled
    selected.installerToolchain? := some "leanprover/lean4:v4.33.1" }
  match unsupportedBundle.remedy with
  | .manual detail => checkUnsupportedOfficialGuidance detail
  | .install .. => throw <| IO.userError "unsupported bundled target received an installer command"
  for manual in [{ target with installContext := .bundled },
      { target with installContext := .unrecognized },
      { target with installContext := .unconfirmed root },
      { target with selected.installerToolchain? := none },
      { target with retainedTargets := #["requested'alias"] }] do
    match manual.remedy with
    | .manual _ => pure ()
    | .install .. => throw <| IO.userError "unestablished installer context received a command"
  for (name, reason) in [("leanprover/lean4:v4.33.1", "does not support that Lean release"),
      ("alias with spaces", "valid custom Elan toolchain name"),
      ("/unregistered-sdk", "filesystem selector")] do
    let blocked := { release with retainedTargets := #["retained'alias", name] }
    let .manual detail := blocked.remedy
      | throw <| IO.userError "invalid retained target received an installer command"
    require (detail.contains s!"retained target '{name}'" && detail.contains reason)
      s!"missing retained target or failure reason in {detail}"
    require (!detail.contains "project's existing Lean toolchain")
      "retained target failure blamed the requested project toolchain"
  let output : RemedyFixtureOutput := { custom, official, installRoot := root.toString }
  IO.println (Lean.toJson output).compress

private def admitsControl (installation : Installation) (owner daemon : System.FilePath) : IO Bool := do
  let entry : Beam.Daemon.SessionDescriptor := {
    schemaVersion := Beam.Daemon.registrySchemaVersion
    lifecycle := .live, daemonId := "fixture", capability := "fixture"
    pid := 1, ownerPid := 1, port := 1
    workspace := {
      workspaceId := "fixture", root := owner.toString
      leanCmd := "unused", plugin := "unused", toolchain := "fixture", bundleId := "fixture"
    }
    configHash := "fixture", daemonBin := daemon.toString
    installationRoot := owner.toString, startedAt := "fixture"
  }
  match ← (installation.runtime.control .stop owner (owner / ".beam") entry).run with
  | .ok () => pure true
  | .error failure =>
      require (failure.failure.error.code == "sessionInstallationMismatch")
        "ownership admission must preserve the typed installation mismatch"
      pure false

private def stage (directory root : System.FilePath) (extraTarget := false) : IO InstallManifest := do
  let suffix := if System.Platform.isWindows then ".exe" else ""
  let mut targets := #[]
  for i in [:if extraTarget then 3 else 2] do
    let daemon := s!"runtimes/{i}/bin/daemon{suffix}"
    let plugin := s!"runtimes/{i}/plugin"
    write root daemon "fixture daemon must never be invoked during lookup"
    write root plugin "fixture plugin must never be loaded during lookup"
    let sdk := if i < 2 then s!"sdk-{i}" else "foreign"
    targets := targets.push {
      lean := (← Beam.resolveExistingPath (directory / sdk / "bin" / ("lean" ++ suffix))).toString
      daemon, plugin, toolchain := s!"fixture-{i}"
      compilerRevision := Lean.githash, leanVersion := "Lean fixture", lakeVersion := "Lake fixture"
    }
  let cli := "libexec/beam-cli" ++ suffix
  let mcp := "libexec/lean-beam-mcp" ++ suffix
  for path in [cli, mcp, "LICENSE"] do write root path s!"fixed bytes for {path}"
  Beam.Install.Construction.finalize root none {
    frontends := { cli, mcp, compilerRevision := Lean.githash }
    license := "LICENSE", targets
  }

private def linkCurrent (home current : System.FilePath) : IO Unit := do
  let out ← if System.Platform.isWindows then do
    let some python ← IO.getEnv "BEAM_TEST_PYTHON"
      | throw <| IO.userError "lookup fixture requires its driver's Python interpreter"
    -- Lean quotes every Windows argument, including cmd's builtin name. Python's
    -- command-line encoder preserves the mklink syntax already used by this fixture's driver.
    IO.Process.output {
      cmd := python
      args := #["-c", "import subprocess,sys; subprocess.run(['cmd','/d','/c','mklink','/J',*sys.argv[1:]],check=True)",
        current.toString, home.toString] }
  else IO.Process.output { cmd := "ln", args := #["-s", home.toString, current.toString] }
  unless out.exitCode == 0 do throw <| IO.userError s!"cannot create current fixture: {out.stderr}"

private def unlinkCurrent (current : System.FilePath) : IO Unit :=
  if System.Platform.isWindows then IO.FS.removeDir current else IO.FS.removeFile current

private def checkShadowedAlias (directory : System.FilePath) (phase : String) : IO Unit := do
  let suffix := if System.Platform.isWindows then ".exe" else ""
  let home := directory / s!"shadowed-alias-{phase}"
  discard <| stage directory home
  let installation ← Beam.Installation.openExecutable (home / ("libexec/beam-cli" ++ suffix)) .cli false
  let project := directory / "project"
  IO.FS.writeFile (project / "lean-toolchain") "leanprover/lean4:v4.36.0\n"
  match phase, ← installation.lookup project with
  | "absent", .ok reference | "removed", .ok reference =>
      let exact ← Beam.resolveExistingPath (directory / "sdk-0/bin" / ("lean" ++ suffix))
      require (Beam.sameCanonicalPath exact reference.description.command)
        "removing the alias did not restore the exact installed release"
  | "healthy", .error (.unavailable target) =>
      let foreign ← Beam.resolveExistingPath (directory / "foreign/bin" / ("lean" ++ suffix))
      require (Beam.sameCanonicalPath target.selected.command foreign) "healthy alias did not shadow the exact release"
      require (target.selected.path == project / "lean-toolchain" &&
        target.selected.text == "leanprover/lean4:v4.36.0" &&
        target.selected.installerToolchain? == some "v4.36.0")
        "unavailable shadowing alias lost the selecting file, text, or local link"
  | "missing-compiler", .error (.selection (.io _))
    | "nonfile-compiler", .error (.selection (.io _))
    | "dangling", .error (.selection (.io _)) => pure ()
  | "observation-error", .error (.selection (.io error)) =>
      match error with
      | .userError _ => throw <| IO.userError "alias observation error lost its typed I/O failure"
      | _ => pure ()
  | _, .ok _ => throw <| IO.userError s!"shadowing alias {phase} admitted the exact installed release"
  | _, .error error => throw <| IO.userError s!"unexpected shadowing alias {phase} failure: {error.message}"
  IO.println s!"shadowing alias transition passed: {phase}"

private def runFullFixture (directory : System.FilePath) : IO Unit := do
  let directory ← Beam.resolveExistingPath directory
  let suffix := if System.Platform.isWindows then ".exe" else ""
  let project := directory / "project"
  let g := directory / "installation-G"
  let h := directory / "installation-H"
  let record ← stage directory g
  let [first, secondTarget] := record.components.targets.toList
    | throw <| IO.userError "expected two fixture targets"
  let foreignRecord ← stage directory h
  require (record.payloadHash == foreignRecord.payloadHash) "fixture installations must have identical versions and bytes"
  let installation ← Beam.Installation.openExecutable (g / ("libexec/beam-cli" ++ suffix)) .cli false
  let other ← Beam.Installation.openExecutable (h / ("libexec/beam-cli" ++ suffix)) .cli false
  checkUnavailableContext installation project
  let installRoot := directory / "owned install's"
  let ownedHome := installRoot / "versions" / record.payloadHash
  let ownedRecord ← stage directory ownedHome
  require (ownedRecord.payloadHash == record.payloadHash) "fixture payload changed with its installation root"
  write installRoot ".lean-beam-install-root"
    s!"schema=1\nowner=lean-beam\nroot={installRoot}\n"
  let owned ← Beam.Installation.openExecutable (ownedHome / ("libexec/beam-cli" ++ suffix)) .cli false
  let current := installRoot / "current"
  checkUnavailableContext owned project (.unconfirmed installRoot)
  linkCurrent ownedHome current
  checkUnavailableContext owned project (.current installRoot)
  -- A valid successor adds a third target. An older bound process must not publish a
  -- recipe based on its two-target snapshot that would remove the successor's addition.
  let staging := directory / "successor staging"
  let successorRecord ← stage directory staging true
  let successor := installRoot / "versions" / successorRecord.payloadHash
  IO.FS.rename staging successor
  unlinkCurrent current
  linkCurrent successor current
  let successorBytes ← IO.FS.readFile (successor / "manifest.json")
  checkUnavailableContext owned project (.unconfirmed installRoot)
  let fresh ← Beam.Installation.openExecutable (successor / ("libexec/beam-cli" ++ suffix)) .cli false
  discard <| accepted fresh project
  require (Beam.sameCanonicalPath (← Beam.resolveExistingPath current) successor)
    "diagnosing the older generation changed current"
  require ((← IO.FS.readFile (successor / "manifest.json")) == successorBytes)
    "diagnosing the older generation changed its successor"
  unlinkCurrent current
  let missing := installRoot / "missing generation"
  IO.FS.createDirAll missing
  linkCurrent missing current
  IO.FS.removeDir missing
  checkUnavailableContext owned project (.unconfirmed installRoot)
  unlinkCurrent current
  IO.FS.writeFile current "not an installation directory"
  checkUnavailableContext owned project (.unconfirmed installRoot)
  IO.FS.removeFile current
  IO.println "current-generation recipes and superseded, missing, broken, and invalid current checks passed"
  let selector := fun text => IO.FS.writeFile (project / "lean-toolchain") (text ++ "\n")
  let selectors := ["absent", "valid-link", "dangling-link", "unreadable"] ++
    if System.Platform.isWindows then [] else ["fifo", "fifo-link"]
  for name in selectors do
    let selected ← Beam.Installation.LocalTarget.resolve (directory / "selectors" / name)
      (some (directory / "elan"))
    match name, selected with
    | "absent", .ok none => pure ()
    | "valid-link", .ok (some selected) =>
        require (selected.command.toString == first.lean) "selector symlink chose the wrong target"
    | "dangling-link", .error (.io _) | "unreadable", .error (.io _)
      | "fifo", .error (.io _) | "fifo-link", .error (.io _) => pure ()
    | _, _ => throw <| IO.userError s!"selector absence/error distinction failed: {name}"

  require (← Beam.pathIsLink (directory / "elan/toolchains/fixture-alias"))
    "real Elan link was not recognized"
  let nulPath := System.FilePath.mk <|
    (directory / "elan/toolchains/fixture-alias").toString ++ String.singleton (Char.ofNat 0)
  let nulRejected ← try Beam.pathIsLink nulPath *> pure false catch _ => pure true
  require nulRejected "link inspection accepted an embedded NUL"
  for ordinary in ["ordinary-local", "stable", "beta", "nightly", "lean-toolchain"] do
    require (!(← Beam.pathIsLink (directory / "elan/toolchains" / ordinary)))
      "an ordinary directory was mistaken for a local Elan link"
  selector "fixture-alias"
  let original ← accepted installation project
  require (original.command == first.lean) "local alias chose the wrong target"
  require (!original.sameRuntime (← accepted other project)) "independent installations shared a runtime identity"
  selector "../sdk-0"
  require (original.sameRuntime (← accepted installation project)) "project-relative alias changed the retained binding"
  selector "leanprover/lean4:v4.36.0"
  require (original.sameRuntime (← accepted installation project)) "exact installed descriptor changed the binding"
  selector "fixture-second"
  let second ← accepted installation project
  require (second.command == secondTarget.lean) "second target did not use its recorded runtime"
  require (!second.sameRuntime original) "different targets shared execution identity"

  -- The daemon is independently restricted to its own target, even within the same installation.
  let daemon ← Beam.Installation.openExecutable (g / first.daemon) .daemon false
  require (← admitsControl installation g (g / first.daemon))
    "standalone cleanup rejected its owning daemon"
  for foreign in [h, g / "independent-H", g / "runtimes/0"] do
    require (!(← admitsControl installation foreign (foreign / "bin/beam-daemon")))
      "standalone cleanup admitted an independent installation"
  rejected daemon project
  selector "fixture-alias"
  discard <| accepted daemon project
  let impostor ← Beam.Installation.openExecutable (g / first.daemon) .cli false
  rejected impostor project

  -- Bundled cleanup has the same exact-root rule without requiring provenance or a plugin.
  let native := directory / "bundled-G"
  let cli := "bin/lean-beam" ++ suffix
  let nativeDaemon := "bin/beam-daemon" ++ suffix
  write native cli "fixture frontend"
  let bundled ← Beam.Installation.openExecutable (native / cli) .cli true
  require (← admitsControl bundled native (native / nativeDaemon))
    "bundled cleanup required unavailable runtime metadata or artifacts"
  for foreign in [directory / "bundled-H", native / "independent-H", native / "runtimes/0"] do
    require (!(← admitsControl bundled foreign (foreign / nativeDaemon)))
      "bundled cleanup admitted an independent installation"

  for unavailable in ["foreign-alias", "ordinary-local", "stable", "beta", "nightly",
      "lean-toolchain", "missing-target"] do
    selector unavailable
    rejected installation project
  IO.FS.removeFile (project / "lean-toolchain")
  rejected installation project
  selector "fixture-alias"
  -- Changing a launcher pointer cannot retarget a process bound to concrete G.
  require (original.sameRuntime (← accepted installation project)) "process changed its concrete installation"
  let prior ← IO.FS.readFile (g / "manifest.json")
  let replacement := { record with sourceCommit := some "replacement" }
  IO.FS.writeFile (g / "manifest.json") ((Lean.toJson replacement).pretty ++ "\n")
  rejected installation project
  IO.FS.writeFile (g / "manifest.json") prior
  IO.FS.removeFile (g / secondTarget.plugin)
  rejected installation project
  -- A plausible target remains available in H; a broken G must never borrow it.
  discard <| accepted other project
  IO.println "exact lookup, aliases, target ownership, retained generation, and independent installation isolation passed"

private def checkRetainedRestoration (installation : Installation)
    (project compiler : System.FilePath) : IO Unit := do
  let original ← accepted installation project
  let parked := compiler.parent.getD compiler / "parked-lean-fixture"
  let suffix := if System.Platform.isWindows then ".exe" else ""
  IO.FS.rename compiler parked
  let during ← try
    let during ← Installation.openExecutable
      (installation.home / ("libexec/beam-cli" ++ suffix)) .cli false
    for retained in [installation, during] do
      discard <| retained.readIdentity { name := "retained-availability-fixture" }
      let .error (.selection (.io _)) ← retained.lookup project
        | throw <| IO.userError "retained installation admitted the missing selected compiler"
    pure during
  finally
    IO.FS.rename parked compiler
  for retained in [installation, during] do
    require (original.sameRuntime (← accepted retained project))
      "restoring the SDK did not recover the retained installation's exact runtime"
  IO.println "external availability passed: retained restoration"

private def checkExternalAvailability (directory : System.FilePath) (phase : String) : IO Unit := do
  let suffix := if System.Platform.isWindows then ".exe" else ""
  let home := directory / "external-availability"
  if phase == "stage" then discard <| stage directory home
  let installation ← Installation.openExecutable (home / ("libexec/beam-cli" ++ suffix)) .cli false
  let .ok observation ← installation.observe
    | throw <| IO.userError s!"unrelated external target blocked installation identity: {phase}"
  let identity := observation.identity { name := "availability-fixture" }
  require (identity.beamHome? == some home.toString) "identity lost its bound installation"
  let project := directory / "project"
  IO.FS.writeFile (project / "lean-toolchain") "fixture-alias\n"
  let healthy ← accepted installation project
  let expected ← Beam.resolveExistingPath (directory / "sdk-0" / "bin" / ("lean" ++ suffix))
  require (Beam.sameCanonicalPath expected healthy.command)
    s!"unavailable second target changed the surviving runtime: expected {expected}, got {healthy.command}"
  IO.FS.writeFile (project / "lean-toolchain") "fixture-second\n"
  if phase == "substituted" then
    let .error (.unavailable target) ← installation.lookup project
      | throw <| IO.userError "changed external link admitted an unrecorded compiler"
    require (Beam.sameCanonicalPath target.selected.command
      (← Beam.resolveExistingPath (directory / "foreign/bin" / ("lean" ++ suffix))))
      "changed external link lost its actual selected compiler"
  else if phase == "missing" || phase == "dangling" then
    let .error (.selection (.io _)) ← installation.lookup project
      | throw <| IO.userError "missing selected external compiler lost its typed selection failure"
    let .error failure ← (installation.runtime.resolve project).run
      | throw <| IO.userError "CLI admitted a missing selected external compiler"
    require (failure.failure.error.code == "setupError") "selected external failure became an internal error"
  else
    discard <| accepted installation project
    if phase == "restored" then
      checkRetainedRestoration installation project (directory / "sdk-1" / "bin" / ("lean" ++ suffix))
  IO.println s!"external availability passed: {phase}"

def main (args : List String) : IO Unit := do
  match args with
  | [directory] => runFullFixture directory
  | [directory, "remedy"] => remedyExample directory
  | [directory, "shadowed-alias", phase] =>
      checkShadowedAlias (← Beam.resolveExistingPath directory) phase
  | [directory, "external-availability", phase] =>
      checkExternalAvailability (← Beam.resolveExistingPath directory) phase
  | _ => throw <| IO.userError "expected owned fixture directory and optional shadowing-alias phase"
