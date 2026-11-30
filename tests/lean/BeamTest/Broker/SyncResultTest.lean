/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Broker.SyncResult
import BeamTest.Broker.JsonAssert
import Lean

open Lean
open Lean.Lsp
open Beam.Broker
open BeamTest.Broker.JsonAssert

namespace BeamTest.Broker.SyncResultTest

private def lspPos (line character : Nat) : Lsp.Position :=
  { line, character }

private def lspRange (line startCharacter endCharacter : Nat) : Lsp.Range :=
  { start := lspPos line startCharacter, «end» := lspPos line endCharacter }

private def diagnostic
    (line startCharacter endCharacter : Nat)
    (severity? : Option DiagnosticSeverity)
    (message : String) : Diagnostic :=
  let range := lspRange line startCharacter endCharacter
  {
    range
    fullRange? := some range
    severity?
    message
  }

private def readinessDiag
    (diagnostic : Diagnostic)
    (saveBlocking : Bool := false)
    (completionBlocking : Bool := false)
    (silent : Bool := false) : SyncReadinessDiagnostic := {
  diagnostic := {
    range := diagnostic.fullRange
    severity? := effectiveSyncDiagnosticSeverity diagnostic
    message := diagnostic.message
    saveBlocking
    completionBlocking
  }
  silent
}

private def commandEvidence (message : String) : SyncBlockingCommandMessage := {
  message
  saveBlocking := true
  completionBlocking := false
}

private def checkFirstSyncResult : IO Unit := do
  let warning := diagnostic 0 0 1 (some .warning) "warning only"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[warning]
    diagnostics := #[readinessDiag warning]
    saveReady := true
    saveReadyReason := "ok"
  }
  let result := mkSyncFileResult "Demo.lean" 1 .errors readiness

  require "first sync path and version" (result.path == "Demo.lean" && result.version == 1)
  require "first sync records warning count"
    (result.diagnostics.counts.warning == 1 && result.diagnostics.counts.total == 1)
  require "first sync with errors scope omits non-blocking warning items"
    (result.diagnostics.items.isEmpty && result.diagnostics.omitted == 0)
  require "first sync readiness is current verdict"
    (result.readiness.saveReady && result.readiness.reason == "ok" &&
      !result.readiness.blockingEvidenceInferred)

private def checkCurrentCountsAndReadinessEvidence : IO Unit := do
  let duplicate := diagnostic 0 0 1 (some .warning) "duplicated warning"
  let added := diagnostic 1 0 1 (some .error) "new error"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[duplicate, duplicate, added]
    diagnostics := #[readinessDiag duplicate, readinessDiag duplicate, readinessDiag added (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
    blockingCommandMessages := #[commandEvidence "new error"]
  }
  let result := mkSyncFileResult "Demo.lean" 3 .errors readiness

  require "duplicate diagnostic current counts"
    (result.diagnostics.counts.warning == 2 &&
      result.diagnostics.counts.error == 1 &&
      result.diagnostics.counts.total == 3)
  require "readiness current verdict reflects blocking evidence"
    (result.readiness.blockingErrorCount == 1 &&
      result.diagnostics.items.size == 1 &&
      result.diagnostics.items[0]?.map (·.saveBlocking) == some true &&
      result.readiness.blockingMessages.size == 1 &&
      !result.readiness.saveReady &&
      !result.readiness.blockingEvidenceInferred)

private def checkEffectiveSeverityCounts : IO Unit := do
  let message := "Failed to build module dependencies."
  let currentDiagnostic := diagnostic 0 0 1 (some .information) message
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[currentDiagnostic]
    diagnostics := #[readinessDiag currentDiagnostic (saveBlocking := true) (completionBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let result := mkSyncFileResult "Demo.lean" 5 .errors readiness

  require "effective severity counts incomplete-barrier diagnostic as error"
    (result.diagnostics.counts.error == 1 &&
      result.diagnostics.counts.unknown == 0)

private def checkDiagnosticErrorsDoNotOverrideReadiness : IO Unit := do
  let interactiveDiagnostic := diagnostic 0 0 1 (some .error) "interactive-only diagnostic"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[interactiveDiagnostic]
    diagnostics := #[readinessDiag interactiveDiagnostic]
    saveReady := true
    saveReadyReason := "ok"
  }
  let result := mkSyncFileResult "Demo.lean" 6 .errors readiness

  require "diagnostic severity counts report current Lean diagnostics"
    (result.diagnostics.counts.error == 1 &&
      result.diagnostics.counts.total == 1)
  require "diagnostics do not override Lean save-readiness"
    (result.readiness.blockingErrorCount == 0 &&
      result.readiness.saveReady &&
      result.readiness.reason == "ok" &&
      !result.readiness.blockingEvidenceInferred)
  require "result keeps non-blocking error visible without synthesizing save-blocking evidence"
    (result.diagnostics.items.size == 1 &&
      result.diagnostics.items[0]?.map (·.saveBlocking) == some false &&
      result.readiness.blockingMessages.isEmpty)

private def checkSaveBlockingEvidenceProjection : IO Unit := do
  let multilineMessage := "unsolved goals\nx y : Nat\n⊢ x = y"
  let blockingDiagnostic := diagnostic 0 0 1 (some .error) multilineMessage
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[blockingDiagnostic]
    diagnostics := #[readinessDiag blockingDiagnostic (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
    blockingCommandMessages := #[commandEvidence "save-blocking command message"]
  }
  let result := mkSyncFileResult "Demo.lean" 7 .errors readiness

  require "save-blocking evidence appears in unified diagnostics.items"
    (result.diagnostics.items.size == 1 &&
      result.diagnostics.items[0]?.map (·.saveBlocking) == some true &&
      result.diagnostics.items[0]?.map (·.message) == some multilineMessage &&
      result.readiness.blockingMessages.size == 1 &&
      result.readiness.blockingMessages[0]?.map (·.saveBlocking) == some true)

private def checkSelectorMatrixAndLakeProgressExclusion : IO Unit := do
  let saveBlocker := diagnostic 1 0 4 (some .error) "type mismatch"
  let silentBlocker := diagnostic 2 0 4 (some .error) "silent blocker"
  let stickyError := diagnostic 3 0 4 (some .error) "sticky error"
  let warning := diagnostic 4 0 4 (some .warning) "unused variable"
  let info := diagnostic 5 0 4 (some .information) "Nat : Type"
  let lakeSetup : Diagnostic := {
    range := { start := lspPos 0 0, «end» := lspPos 1 0 }
    fullRange? := some { start := lspPos 0 0, «end» := lspPos 1 0 }
    severity? := some .information
    message := "✔ [1/2] Building Demo.Dep (0.3s)\n"
  }
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[saveBlocker, stickyError, warning, info, lakeSetup]
    diagnostics := #[
      readinessDiag saveBlocker (saveBlocking := true),
      readinessDiag silentBlocker (saveBlocking := true) (silent := true),
      readinessDiag stickyError (saveBlocking := false),
      readinessDiag warning,
      readinessDiag info,
      readinessDiag lakeSetup
    ]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let errorsResult := mkSyncFileResult "Demo.lean" 8 .errors readiness
  let allResult := mkSyncFileResult "Demo.lean" 8 .all readiness

  require "counts are invariant across diagnostics=errors and diagnostics=all"
    (errorsResult.diagnostics.counts == allResult.diagnostics.counts)
  require "visible counts exclude silent blockers"
    (errorsResult.diagnostics.counts.error == 2 &&
      errorsResult.diagnostics.counts.warning == 1 &&
      errorsResult.diagnostics.counts.information == 2 &&
      errorsResult.diagnostics.counts.total == 5)
  require "blockingErrorCount includes silent blockers"
    (errorsResult.readiness.blockingErrorCount == 2 &&
      allResult.readiness.blockingErrorCount == 2)
  require "diagnostics=errors keeps blockers and errors and excludes warnings/info/Lake setup"
    (errorsResult.diagnostics.items.map (·.message) ==
      #["type mismatch", "silent blocker", "sticky error"])
  require "diagnostics=all includes warnings and info while excluding Lake setup progress"
    (allResult.diagnostics.items.map (·.message) ==
      #["type mismatch", "silent blocker", "sticky error", "unused variable", "Nat : Type"])

private def checkWholesaleFallbackInferredEvidence : IO Unit := do
  let stickyError := diagnostic 2 0 5 (some .error) "inferred blocker"
  let warning := diagnostic 3 0 5 (some .warning) "non-blocking warning"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[stickyError, warning]
    diagnostics := #[readinessDiag stickyError, readinessDiag warning]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let result := mkSyncFileResult "Demo.lean" 9 .all readiness

  require "wholesale fallback promotes error diagnostics and marks blockingEvidenceInferred"
    (!result.readiness.saveReady &&
      result.readiness.blockingEvidenceInferred &&
      result.readiness.blockingErrorCount == 1 &&
      result.diagnostics.items.size == 2 &&
      result.diagnostics.items[0]?.map (·.saveBlocking) == some true &&
      result.diagnostics.items[1]?.map (·.saveBlocking) == some false)

private def checkMaxItemsBytesPrioritizesBlockers : IO Unit := do
  let warning1 := diagnostic 0 0 1 (some .warning) (String.ofList (List.replicate 400 'w'))
  let stickyErr := diagnostic 1 0 1 (some .error) (String.ofList (List.replicate 400 'e'))
  let blocker := diagnostic 2 0 1 (some .error) (String.ofList (List.replicate 400 'b'))
  let warning2 := diagnostic 3 0 1 (some .warning) (String.ofList (List.replicate 400 'x'))
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[warning1, stickyErr, blocker, warning2]
    diagnostics := #[
      readinessDiag warning1,
      readinessDiag stickyErr,
      readinessDiag blocker (saveBlocking := true),
      readinessDiag warning2
    ]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let blockerBytes := (toJson (readinessDiag blocker (saveBlocking := true)).diagnostic).compress.utf8ByteSize
  let stickyBytes := (toJson (readinessDiag stickyErr).diagnostic).compress.utf8ByteSize
  let cap := blockerBytes + stickyBytes + 16
  let result := mkSyncFileResult "Demo.lean" 10 .all readiness (maxItemsBytes? := some cap)

  require "maxItemsBytes retains blocker and error in source order and omits warnings"
    (result.diagnostics.items.size == 2 &&
      result.diagnostics.omitted == 2 &&
      result.diagnostics.items[0]?.map (·.message) == some stickyErr.message &&
      result.diagnostics.items[1]?.map (·.message) == some blocker.message &&
      result.diagnostics.counts.total == 4)

private def checkOversizedSingleBlockerRetainsTruncatedPreview : IO Unit := do
  let hugeMessage := String.ofList (List.replicate 2000 'z')
  let blocker := diagnostic 4 2 9 (some .error) hugeMessage
  let smallWarning := diagnostic 1 0 3 (some .warning) "short warning"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[smallWarning, blocker]
    diagnostics := #[readinessDiag smallWarning, readinessDiag blocker (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let cap := 400
  let result := mkSyncFileResult "Demo.lean" 11 .all readiness (maxItemsBytes? := some cap)
  let some kept := result.diagnostics.items[0]?
    | throw <| IO.userError "oversized single blocker must retain a located preview"
  let encodedBytes := (toJson kept).compress.utf8ByteSize + 3
  require "oversized blocker is not displaced by a short warning and keeps located truncated preview"
    (result.diagnostics.items.size == 1 &&
      result.diagnostics.omitted == 1 &&
      result.readiness.blockingErrorCount == 1 &&
      kept.saveBlocking &&
      kept.range == blocker.fullRange &&
      kept.message.contains "… [truncated]" &&
      encodedBytes <= cap)

  -- Without blockers, an oversized warning does not displace shorter warnings that fit.
  let hugeWarning := diagnostic 0 0 3 (some .warning) hugeMessage
  let shortWarning1 := diagnostic 2 0 3 (some .warning) "first short warning"
  let shortWarning2 := diagnostic 3 0 3 (some .warning) "second short warning"
  let warningOnlyReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[hugeWarning, shortWarning1, shortWarning2]
    diagnostics := #[readinessDiag hugeWarning, readinessDiag shortWarning1, readinessDiag shortWarning2]
    saveReady := true
    saveReadyReason := "ok"
  }
  let warningOnlyResult :=
    mkSyncFileResult "Demo.lean" 11 .all warningOnlyReadiness (maxItemsBytes? := some 500)
  require "warning-only cap keeps fitting shorter warnings instead of truncating one giant warning"
    (warningOnlyResult.diagnostics.items.map (·.message) == #["first short warning", "second short warning"] &&
      warningOnlyResult.diagnostics.omitted == 1)

private def checkBrokerFallbackDeduplicatesInformationIncompleteBarrier : IO Unit := do
  let msg := "Failed to build module dependencies."
  let infoDiag := diagnostic 0 0 1 (some .information) msg
  let rawEntry : SyncReadinessDiagnostic := {
    diagnostic := {
      range := infoDiag.fullRange
      severity? := some .information
      message := msg
      saveBlocking := false
      completionBlocking := false
    }
    silent := false
  }
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[infoDiag]
    diagnostics := #[rawEntry]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let result := mkSyncFileResult "Demo.lean" 12 .all readiness
  require "broker fallback promotes information incomplete-barrier diagnostic in place without duplication"
    (result.readiness.blockingEvidenceInferred &&
      result.readiness.blockingErrorCount == 1 &&
      result.diagnostics.items.size == 1 &&
      result.diagnostics.items[0]?.map (·.severity?) == some (some .error) &&
      result.diagnostics.items[0]?.map (·.saveBlocking) == some true)

def main : IO Unit := do
  checkFirstSyncResult
  checkCurrentCountsAndReadinessEvidence
  checkEffectiveSeverityCounts
  checkDiagnosticErrorsDoNotOverrideReadiness
  checkSaveBlockingEvidenceProjection
  checkSelectorMatrixAndLakeProgressExclusion
  checkWholesaleFallbackInferredEvidence
  checkMaxItemsBytesPrioritizesBlockers
  checkOversizedSingleBlockerRetainsTruncatedPreview
  checkBrokerFallbackDeduplicatesInformationIncompleteBarrier

end BeamTest.Broker.SyncResultTest

def main := BeamTest.Broker.SyncResultTest.main
