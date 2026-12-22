/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean
import Beam.LSP.Save
import Beam.Broker.LakeSave
import Beam.Broker.Protocol
import Beam.Path

open Lean
open Lean.Lsp

namespace Beam.Broker

def isIncompleteBarrierMessage (message : String) : Bool :=
  message.contains "Failed to build module dependencies." ||
    message.contains "error: target is out-of-date and needs to be rebuilt" ||
    message.contains "Imports are out of date and should be rebuilt"

def isIncompleteBarrierDiagnostic (diagnostic : Diagnostic) : Bool :=
  isIncompleteBarrierMessage diagnostic.message

private def isFileWorkerSetupProgressRange (range : Range) : Bool :=
  range.start.line == 0 &&
    range.start.character == 0 &&
    range.«end».line == 1 &&
    range.«end».character == 0

private def lakeBuildMonitorPrefixes : Array String :=
  #["✔ [", "✖ [", "⚠ [", "ℹ ["]

private def lakeBuildMonitorVerbs : Array String :=
  #[
    "Ran", "Running",
    "Reused", "Reusing",
    "Replayed", "Replaying",
    "Unpacked", "Unpacking",
    "Fetched", "Fetching",
    "Built", "Building"
  ]

private def isLakeBuildMonitorLine (message : String) : Bool :=
  let line := message.trimAscii.toString
  lakeBuildMonitorPrefixes.any (fun linePrefix => line.startsWith linePrefix) &&
    lakeBuildMonitorVerbs.any (fun verb => line.contains s!" {verb} ")

/--
Best-effort recognizer for Lean file-worker `lake setup-file` progress.

Lean currently exposes this as ordinary information diagnostics, so Beam has to match the
temporary diagnostic envelope and Lake build-monitor line shape. Keep this narrow until Lean
exposes typed setup/build progress.
-/
private def isLakeSetupFileProgress
    (severity? : Option DiagnosticSeverity)
    (range : Range)
    (message : String) : Bool :=
  match severity? with
  | some .information =>
      isFileWorkerSetupProgressRange range &&
        isLakeBuildMonitorLine message
  | _ =>
      false

def isLakeSetupFileProgressDiagnostic (diagnostic : Diagnostic) : Bool :=
  isLakeSetupFileProgress diagnostic.severity? diagnostic.range diagnostic.message

def isLakeSetupFileProgressStreamDiagnostic (diagnostic : StreamDiagnostic) : Bool :=
  isLakeSetupFileProgress diagnostic.severity? diagnostic.range diagnostic.message

def isLakeSetupFileProgressSyncDiagnostic (diagnostic : SyncDiagnostic) : Bool :=
  isLakeSetupFileProgress diagnostic.severity? diagnostic.range diagnostic.message

def effectiveSyncDiagnosticSeverity (diagnostic : Diagnostic) :
    Option DiagnosticSeverity :=
  if isIncompleteBarrierDiagnostic diagnostic then
    some .error
  else
    diagnostic.severity?

def isSyncErrorDiagnostic (diagnostic : Diagnostic) : Bool :=
  match effectiveSyncDiagnosticSeverity diagnostic with
  | some .error => true
  | _ => false

def filterSyncDiagnostics (diagnosticScope : DiagnosticScope) (diagnostics : Array Diagnostic) :
    Array Diagnostic :=
  let diagnostics := Beam.LSP.Lib.userVisibleDiagnostics diagnostics
  if diagnosticScope == .all then
    diagnostics
  else
    let completionBlocking := diagnostics.filter isIncompleteBarrierDiagnostic
    if !completionBlocking.isEmpty then
      completionBlocking
    else
      diagnostics.filter fun diagnostic =>
        isSyncErrorDiagnostic diagnostic ||
          isLakeSetupFileProgressDiagnostic diagnostic

def diagnosticDisplayPath (root : System.FilePath) (uri : DocumentUri) : String :=
  match System.Uri.fileUriToPath? uri with
  | some path => Beam.pathRelativeToRootOrSelf root path
  | none =>
      uri

def streamDiagnosticOfDiagnostic
    (root : System.FilePath)
    (uri : DocumentUri)
    (version? : Option Int)
    (diagnostic : Diagnostic) : StreamDiagnostic := {
  path := diagnosticDisplayPath root uri
  uri
  version?
  severity? := effectiveSyncDiagnosticSeverity diagnostic
  range := diagnostic.fullRange
  message := diagnostic.message
  completionBlocking := isIncompleteBarrierDiagnostic diagnostic
}

def syncErrorCount (diagnostics : Array Diagnostic) : Nat :=
  diagnostics.foldl (init := 0) fun count diagnostic =>
    if isSyncErrorDiagnostic diagnostic then
      count + 1
    else
      count

/-- One producer-classified diagnostic carried inside `SyncSaveReadiness`. -/
structure SyncReadinessDiagnostic where
  diagnostic : SyncDiagnostic
  /-- Silent save-blocking errors stay in `items` and `blockingErrorCount` while excluded from visible counts. -/
  silent : Bool := false
  deriving Inhabited, BEq, Repr

structure SyncSaveReadiness where
  /-- Original worker diagnostics (`collectCurrentDiagnostics`) for barrier/stale-import checks. -/
  currentDiagnostics : Array Diagnostic := #[]
  /-- Unified producer-classified diagnostics (`stickyDiags` + snapshot `msgLog.unreported`). -/
  diagnostics : Array SyncReadinessDiagnostic := #[]
  saveReady : Bool := true
  saveReadyReason : String := "ok"
  saveReadyMessage? : Option String := none
  blockingEvidenceInferred : Bool := false
  blockingCommandMessages : Array SyncBlockingCommandMessage := #[]
  deriving Inhabited

private def syncReadinessDiagnosticOfResult
    (diagnostic : Beam.LSP.Save.SaveDiagnostic) : SyncReadinessDiagnostic := {
  diagnostic := {
    range := diagnostic.range
    severity? := diagnostic.severity?
    message := diagnostic.message
    saveBlocking := diagnostic.saveBlocking
    completionBlocking := diagnostic.completionBlocking
    truncated := diagnostic.truncated
  }
  silent := diagnostic.silent
}

private def syncBlockingCommandMessageOfResult
    (message : Beam.LSP.Save.SaveBlockingCommandMessage) : SyncBlockingCommandMessage := {
  message := message.message
  saveBlocking := message.saveBlocking
  completionBlocking := message.completionBlocking
}

def syncSaveReadinessOfResult
    (result : Beam.LSP.Save.SaveReadinessResult) : SyncSaveReadiness :=
  {
    currentDiagnostics := result.currentDiagnostics
    diagnostics := result.diagnostics.map syncReadinessDiagnosticOfResult
    saveReady := result.saveReady
    saveReadyReason := result.saveReadyReason
    saveReadyMessage? := result.saveReadyMessage?
    blockingEvidenceInferred := result.blockingEvidenceInferred
    blockingCommandMessages := result.blockingCommandMessages.map syncBlockingCommandMessageOfResult
  }

def syncDiagnosticOfDiagnostic
    (saveBlocking completionBlocking : Bool)
    (diagnostic : Diagnostic) : SyncDiagnostic := {
  range := diagnostic.fullRange
  severity? := effectiveSyncDiagnosticSeverity diagnostic
  message := diagnostic.message
  saveBlocking
  completionBlocking
}

def completionBlockingDiagnostics (diagnostics : Array Diagnostic) : Array SyncDiagnostic :=
  diagnostics.filterMap fun diagnostic =>
    if isIncompleteBarrierDiagnostic diagnostic then
      some <| syncDiagnosticOfDiagnostic false true diagnostic
    else
      none

def saveBlockingFallbackDiagnostics (diagnostics : Array Diagnostic) : Array SyncReadinessDiagnostic :=
  (Beam.LSP.Lib.userVisibleDiagnostics diagnostics).filterMap fun diagnostic =>
    if isSyncErrorDiagnostic diagnostic then
      some { diagnostic := syncDiagnosticOfDiagnostic true false diagnostic, silent := false }
    else
      none

def normalizeSyncSaveReadiness
    (readiness : SyncSaveReadiness) : SyncSaveReadiness :=
  if readiness.saveReady ||
      readiness.diagnostics.any (·.diagnostic.saveBlocking) ||
      !readiness.blockingCommandMessages.isEmpty then
    readiness
  else
    let isEffectiveError (entry : SyncReadinessDiagnostic) : Bool :=
      entry.diagnostic.severity? == some .error ||
        isIncompleteBarrierMessage entry.diagnostic.message
    let hasError := readiness.diagnostics.any isEffectiveError
    if hasError then
      {
        readiness with
        diagnostics := readiness.diagnostics.map fun entry =>
          if isEffectiveError entry then
            { entry with diagnostic := {
                entry.diagnostic with
                severity? := some .error
                saveBlocking := true
              } }
          else
            entry
        blockingEvidenceInferred := true
      }
    else
      let fallback := saveBlockingFallbackDiagnostics readiness.currentDiagnostics
      if fallback.isEmpty then
        readiness
      else
        {
          readiness with
          diagnostics := readiness.diagnostics ++ fallback
          blockingEvidenceInferred := true
        }

def diagnosticsIndicateIncompleteBarrier (diagnostics : Array Diagnostic) : Bool :=
  diagnostics.any isIncompleteBarrierDiagnostic

def incompleteBarrierProgress (progress? : Option SyncFileProgress := none) : SyncFileProgress :=
  match progress? with
  | some progress => { progress with done := false }
  | none => { done := false }

def syncBarrierIncompleteMessage
    (uri : DocumentUri)
    (version : Nat) : String :=
  s!"Lean diagnostics barrier did not complete for {uri} at version {version}. " ++
    "Follow recovery_plan in order; stop if a step fails. After refresh succeeds, inspect its " ++
    "diagnostics and save readiness before continuing. If a save is unsupported or the barrier remains " ++
    "incomplete, stop retrying and inspect upstream diagnostics and configuration. " ++
    externalLakeBuildProcedure

def leanSaveResult
    (spec : LeanSaveSpec)
    (sourceHash : Lake.Hash)
    (sync : SyncFileResult) : SaveOleanResult := {
  module := spec.moduleName
  sourceHash := sourceHash.toString
  olean := spec.oleanPath.toString
  ilean := spec.ileanPath.toString
  c := spec.cPath.toString
  trace := spec.tracePath.toString
  oleanServer? := spec.oleanServerPath?.map (·.toString)
  oleanPrivate? := spec.oleanPrivatePath?.map (·.toString)
  ir? := spec.irPath?.map (·.toString)
  irSig? := spec.irSigPath?.map (·.toString)
  bc? := spec.bcPath?.map (·.toString)
  sync
}

end Beam.Broker
