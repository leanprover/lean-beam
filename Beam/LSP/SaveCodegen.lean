/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

module

public import Lean.Environment
import all Lean.Environment
import Lean.Compiler.LCNF.EmitUtil

namespace Beam.LSP.Save
open Lean

/-- The subset of Lean.importModulesCore's batch import state needed for initializer
selection. Server-only IR can otherwise turn a compile-time import into a runtime one.
In particular, `meta import all` makes the named module available in both phases, but
its ordinary imports still inherit the transitive compile-time requirement. -/
private structure BatchImport where
  importAll : Bool := true
  isExported : Bool := true
  hasData : Bool := true
  needsIRTrans : Bool := false
  runtime : Bool := true
  deriving BEq

private def BatchImport.follow (parent : BatchImport) (i : Import) : BatchImport :=
  let hasData := parent.hasData && (parent.importAll || i.isExported)
  let importAll := parent.importAll && i.importAll
  let needsIRTrans := parent.needsIRTrans || (hasData && i.isMeta)
  { importAll, hasData, needsIRTrans, isExported := parent.isExported && i.isExported
    runtime := importAll || !needsIRTrans }

private def BatchImport.merge (a b : BatchImport) : BatchImport := {
  importAll := a.importAll || b.importAll
  isExported := a.isExported || b.isExported
  hasData := a.hasData || b.hasData
  needsIRTrans := a.needsIRTrans || b.needsIRTrans
  runtime := a.runtime || b.runtime
}

/-- Keep Lean's depth-first import order. As in importModulesCore, revisit children
when a module gains information, propagating the incoming path's flags down that path. -/
private def importsLeanAtRuntime (env : Environment) : Bool := Id.run do
  let mut pending : List (Import × BatchImport) := env.imports.toList.map (·, {})
  let mut seen : Std.HashMap Name BatchImport := {}
  while let (i, parent) :: rest := pending do
    pending := rest
    let path := parent.follow i
    unless path.hasData || path.needsIRTrans || path.importAll do continue
    if path.runtime && Name.isPrefixOf `Lean i.module then return true
    let mut merged := path
    if let some previous := seen[i.module]? then
      merged := previous.merge path
      if merged == previous then continue
    seen := seen.insert i.module merged
    -- Preserve the emitter's conservative choice if an import cannot be classified.
    let some idx := env.getModuleIdx? i.module | return true
    pending := env.header.moduleData[idx]!.imports.foldr (fun child acc => (child, path) :: acc) pending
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
