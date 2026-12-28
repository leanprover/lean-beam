/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

module

public import Lean.Elab.Frontend
import all Lean.Elab.Frontend
import all Lean.Environment
import Lean.Compiler.LCNF.EmitUtil

/-!
The private Lean APIs needed between completed elaboration and artifact emission are confined
here until Lean exposes frontend finalization for an existing snapshot (lean-beam#466).
-/
namespace Beam.LSP.Save
open Lean

/-- Preserve the batch frontend's syntax association, including nested and reported lints. -/
public def checkpointEnvironment (snap : Language.Lean.InitialSnapshot)
    (state : Elab.Command.State) (fileMap : FileMap) : BaseIO Environment := do
  -- As in runFrontend, waitForFinalCmdState? has already established header success.
  let tasks := Language.Lean.foldCmdSnaps? snap #[]
    (· ++ ·.elabSnap.resultSnap.get.codeQualityEntryTasks) |>.getD #[]
  let mut env := state.env
  for task in tasks do
    env := Linter.codeQualityLogExt.modifyState env fun entries => entries ++ task.get
  Linter.recordLints fileMap env (Elab.collectCommandLints (Language.toSnapshotTree snap) none #[])

/-- Follow the runtime imports visible to batch elaboration. The server also loads IR down
private edges. Such an edge can turn an otherwise compile-time-only import into `.all` when
the two paths meet, so testing `hasData` on the merged entry alone is insufficient. -/
private def importsLeanAtRuntime (env : Environment) : Bool := Id.run do
  let mut pending := [(env.imports, true)]
  let mut seen : Std.HashSet (Name × Bool) := {}
  while let (imports, all) :: rest := pending do
    pending := rest
    for i in imports do
      unless all || i.isExported do continue
      let childAll := all && i.importAll
      if i.isMeta && !childAll then continue
      if Name.isPrefixOf `Lean i.module then return true
      if seen.contains (i.module, childAll) then continue
      seen := seen.insert (i.module, childAll)
      -- Preserve the emitter's conservative choice if an import cannot be classified.
      let some idx := env.getModuleIdx? i.module | return true
      pending := (env.header.moduleData[idx]!.imports, childAll) :: pending
  return false

/-- Only the emitters see this derived view. Keep module indices, the serialized environment
and the worker's own import graph intact. Both C and LLVM select their runtime initializer
with `usesModuleFrom`. Remove this adapter when Lean handles server-only IR there. -/
public def codegenEnvironment (env : Environment) : Environment :=
  if !env.header.isModule || !Compiler.LCNF.usesModuleFrom env `Lean ||
      importsLeanAtRuntime env then
    env
  else
    let modules := env.header.modules.map fun i =>
      if Name.isPrefixOf `Lean i.module then { i with irPhases := .comptime } else i
    env.modifyCheckedAsync fun k => { k with header.modules := modules }

end Beam.LSP.Save
