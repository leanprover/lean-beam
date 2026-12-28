/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

module

public import Lean.Elab.Frontend
import all Lean.Elab.Frontend

/-!
Keep the private lint collector here until Lean exposes frontend finalization for an existing snapshot (lean-beam#466).
-/
namespace Beam.LSP.Save
open Lean

/-- The completed snapshot tree and its preorder, shared within one request. Silent errors
still participate in readiness. Only the replay log excludes all silent messages. -/
public structure SaveSnapshot where
  initial : Language.Lean.InitialSnapshot
  tree : Language.SnapshotTree
  snaps : Array Language.Snapshot
  messages : Array Message

public def SaveSnapshot.collect (initial : Language.Lean.InitialSnapshot) : SaveSnapshot :=
  let tree := Language.toSnapshotTree initial
  let snaps := tree.getAll
  { initial, tree, snaps, messages := snaps.flatMap (·.diagnostics.msgLog.toArray) }

public def SaveSnapshot.replayMessages (snap : SaveSnapshot) : BaseIO (Array SerialMessage) :=
  snap.messages.filterMapM fun msg => do
    if msg.isSilent then return none
    return some (← msg.serialize)

/-- Preserve the batch frontend's syntax association, including nested and reported lints. -/
public def SaveSnapshot.checkpointEnvironment (snap : SaveSnapshot)
    (state : Elab.Command.State) (fileMap : FileMap) : BaseIO Environment := do
  -- As in runFrontend, waitForFinalCmdState? has already established header success.
  let tasks := Language.Lean.foldCmdSnaps? snap.initial #[]
    (· ++ ·.elabSnap.resultSnap.get.codeQualityEntryTasks) |>.getD #[]
  let mut env := state.env
  for task in tasks do
    env := Linter.codeQualityLogExt.modifyState env fun entries => entries ++ task.get
  Linter.recordLints fileMap env (Elab.collectCommandLints snap.tree none #[])

end Beam.LSP.Save
