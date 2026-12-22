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

private def publicItemsArrayBytes (items : Array SyncDiagnostic) : Nat :=
  (Json.arr (items.map syncDiagnosticPublicJson)).compress.utf8ByteSize

private def checkMaxItemsBytesPrioritizesBlockers : IO Unit := do
  let info := diagnostic 0 0 1 (some .information) (String.ofList (List.replicate 400 'i'))
  let warning1 := diagnostic 1 0 1 (some .warning) (String.ofList (List.replicate 400 'w'))
  let stickyErr := diagnostic 2 0 1 (some .error) (String.ofList (List.replicate 400 'e'))
  let blocker := diagnostic 3 0 1 (some .error) (String.ofList (List.replicate 400 'b'))
  let warning2 := diagnostic 4 0 1 (some .warning) (String.ofList (List.replicate 400 'x'))
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[info, warning1, stickyErr, blocker, warning2]
    diagnostics := #[
      readinessDiag info,
      readinessDiag warning1,
      readinessDiag stickyErr,
      readinessDiag blocker (saveBlocking := true),
      readinessDiag warning2
    ]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let cap := publicItemsArrayBytes #[
    (readinessDiag stickyErr).diagnostic,
    (readinessDiag blocker (saveBlocking := true)).diagnostic,
    (readinessDiag warning1).diagnostic
  ]
  let result := mkSyncFileResult "Demo.lean" 10 .all readiness (maxItemsBytes? := some cap)

  require "maxItemsBytes enforces exact 4-tier priority (blockers > errors > warnings > info) in source order"
    (result.diagnostics.items.size == 3 &&
      result.diagnostics.omitted == 2 &&
      result.diagnostics.items.map (·.message) == #[warning1.message, stickyErr.message, blocker.message] &&
      result.diagnostics.items.all (fun d => !d.truncated) &&
      publicItemsArrayBytes result.diagnostics.items <= cap &&
      result.diagnostics.counts.total == 5)

private def checkOversizedSingleBlockerRetainsTruncatedPreview : IO Unit := do
  let hugeMessage :=
    "unsolved goals\n" ++ String.ofList (List.replicate 4000 'z') ++ "\n⊢ tail_marker"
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
  require "oversized blocker is not displaced by a short warning and keeps single-truncated preview"
    (result.diagnostics.items.size == 1 &&
      result.diagnostics.omitted == 1 &&
      result.readiness.blockingErrorCount == 1 &&
      kept.saveBlocking &&
      kept.truncated &&
      kept.range == blocker.fullRange &&
      kept.message.startsWith "unsolved goals\n" &&
      kept.message.endsWith "\n⊢ tail_marker" &&
      (kept.message.splitOn "… [truncated]").length == 2 &&
      publicItemsArrayBytes result.diagnostics.items <= cap)

  -- Verify single truncation directly from original text (no double truncation):
  -- With maxMessageBytes=200 (inner=198 >= 23+128), per-item 70/30 clipping keeps only 122 head
  -- bytes; with total preview message budget=150 (inner=148 < 23+128 -> head-only), fitting from
  -- the original keeps 148 - 17 = 131 head bytes + one marker, proving it did not re-clip the
  -- 200-byte version.
  let distinctHead :=
    String.ofList ((List.range 260).map fun idx => Char.ofNat ('a'.toNat + (idx % 26)))
  let antiDoubleDiag := diagnostic 0 0 1 (some .error) distinctHead
  let antiDoubleBlocker := (readinessDiag antiDoubleDiag (saveBlocking := true)).diagnostic
  let skeletonBytes :=
    (syncDiagnosticPublicJson { antiDoubleBlocker with message := "", truncated := true }).compress.utf8ByteSize
  let previewCap := skeletonBytes + 150
  let antiDoubleReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[antiDoubleDiag]
    diagnostics := #[readinessDiag antiDoubleDiag (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let antiDoubleResult :=
    mkSyncFileResult "Demo.lean" 11 .errors antiDoubleReadiness
      (maxItemsBytes? := some previewCap) (maxMessageBytes? := some 200)
  let some antiDoubleKept := antiDoubleResult.diagnostics.items[0]?
    | throw <| IO.userError "anti-double-truncation preview missing"
  let expectedHead131 := String.ofList ((List.range 131).map fun idx => Char.ofNat ('a'.toNat + (idx % 26)))
  require "oversized blocker preview clips from original message once rather than double-truncating"
    (antiDoubleKept.truncated &&
      antiDoubleKept.message == expectedHead131 ++ "\n… [truncated]" &&
      (antiDoubleKept.message.splitOn "… [truncated]").length == 2 &&
      publicItemsArrayBytes antiDoubleResult.diagnostics.items <= previewCap)

  -- Without blockers, an oversized warning does not displace shorter warnings that fit.
  let hugeWarning := diagnostic 0 0 3 (some .warning) (String.ofList (List.replicate 1800 'w'))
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
      warningOnlyResult.diagnostics.items.all (fun d => !d.truncated) &&
      warningOnlyResult.diagnostics.omitted == 1 &&
      publicItemsArrayBytes warningOnlyResult.diagnostics.items <= 500)

private def checkPerMessageHeadTailTruncationAndBoundaries : IO Unit := do
  -- 1. Head+tail 70/30 truncation preserves opening error header and closing goal target.
  let hugeGoalError :=
    "unsolved goals\ncase h\n" ++ String.ofList (List.replicate 4096 'a') ++ "\n⊢ final_goal_marker = 42"
  let goalDiag := diagnostic 2 0 10 (some .error) hugeGoalError
  let goalReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[goalDiag]
    diagnostics := #[readinessDiag goalDiag (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let goalResult := mkSyncFileResult "Demo.lean" 13 .errors goalReadiness
  let some keptGoal := goalResult.diagnostics.items[0]?
    | throw <| IO.userError "huge goal error missing"
  require "head+tail truncation sets truncated=true, bounds JSON message <= 2 KiB, and preserves head & tail"
    (goalResult.diagnostics.omitted == 0 &&
      keptGoal.truncated &&
      (Json.str keptGoal.message).compress.utf8ByteSize <= syncMaxDiagnosticMessageBytes &&
      keptGoal.message.startsWith "unsolved goals\ncase h\n" &&
      keptGoal.message.contains "\n… [truncated] …\n" &&
      keptGoal.message.endsWith "\n⊢ final_goal_marker = 42")

  -- 2. Exact boundary: 2046 ASCII chars -> 2048 JSON bytes (untouched); 2047 -> 2049 JSON bytes (truncated).
  let exactMsg := String.ofList (List.replicate (syncMaxDiagnosticMessageBytes - 2) 'x')
  let overMsg := String.ofList (List.replicate (syncMaxDiagnosticMessageBytes - 1) 'x')
  let exactDiag := diagnostic 0 0 1 (some .error) exactMsg
  let overDiag := diagnostic 1 0 1 (some .error) overMsg
  let boundaryReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[exactDiag, overDiag]
    diagnostics := #[readinessDiag exactDiag (saveBlocking := true), readinessDiag overDiag (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let boundaryResult := mkSyncFileResult "Demo.lean" 14 .errors boundaryReadiness
  let some exactItem := boundaryResult.diagnostics.items[0]?
    | throw <| IO.userError "exact-fit item missing"
  let some overItem := boundaryResult.diagnostics.items[1]?
    | throw <| IO.userError "one-byte-over item missing"
  require "exact 2 KiB JSON message is untouched with truncated=false"
    (!exactItem.truncated && exactItem.message == exactMsg)
  require "2 KiB + 1 byte JSON message is truncated to <= 2 KiB with truncated=true"
    (overItem.truncated &&
      (Json.str overItem.message).compress.utf8ByteSize <= syncMaxDiagnosticMessageBytes)

  -- 3. JSON-escaped control chars, multibyte UTF-8, and literal marker text.
  let markerText := "user note mentioning … [truncated] literally"
  let markerDiag := diagnostic 0 0 1 (some .warning) markerText
  let escapedChunk :=
    "\"\\/\n\r\t" ++ String.singleton (Char.ofNat 0) ++ String.singleton (Char.ofNat 0x1f) ++ "é⊢🔥"
  let escapedHuge :=
    "type mismatch: " ++ String.join (List.replicate 200 escapedChunk) ++ "\n⊢ 🔥_end"
  let escapedDiag := diagnostic 1 0 1 (some .error) escapedHuge
  let stressReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[markerDiag, escapedDiag]
    diagnostics := #[readinessDiag markerDiag, readinessDiag escapedDiag (saveBlocking := true)]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let stressResult := mkSyncFileResult "Demo.lean" 15 .all stressReadiness
  let some keptMarker := stressResult.diagnostics.items[0]?
    | throw <| IO.userError "literal marker diagnostic missing"
  let some keptEscaped := stressResult.diagnostics.items[1]?
    | throw <| IO.userError "escaped huge diagnostic missing"
  require "literal truncation marker in fitting message does not set truncated=true"
    (!keptMarker.truncated && keptMarker.message == markerText)
  let parsedEscaped ← expectOk "escaped public diagnostic parses back as JSON" <|
    Json.parse (syncDiagnosticPublicJson keptEscaped).compress
  let decodedEscapedMsg ← expectOk "escaped public diagnostic message decodes cleanly" <|
    parsedEscaped.getObjValAs? String "message"
  require "escaped control chars and multibyte UTF-8 stay strictly <= 2 KiB JSON bytes and round-trip"
    (keptEscaped.truncated &&
      (Json.str keptEscaped.message).compress.utf8ByteSize <= syncMaxDiagnosticMessageBytes &&
      keptEscaped.message.startsWith "type mismatch: " &&
      keptEscaped.message.endsWith "\n⊢ 🔥_end" &&
      decodedEscapedMsg == keptEscaped.message)

private def checkMultiBlockerPreservationAndTotalBudget : IO Unit := do
  -- 5 huge 10 KiB blockers + 10 warnings: per-item cap lets all 5 blockers survive under 16 KiB.
  let mut diags : Array Diagnostic := #[]
  let mut entries : Array SyncReadinessDiagnostic := #[]
  for i in [:5] do
    let msg := s!"blocker #{i}\n" ++ String.ofList (List.replicate 10000 'b') ++ s!"\n⊢ goal_{i}"
    let d := diagnostic i 0 5 (some .error) msg
    diags := diags.push d
    entries := entries.push (readinessDiag d (saveBlocking := true))
  for i in [:10] do
    let d := diagnostic (10 + i) 0 5 (some .warning) s!"warning #{i}"
    diags := diags.push d
    entries := entries.push (readinessDiag d)
  let readiness5 : SyncSaveReadiness := {
    currentDiagnostics := diags
    diagnostics := entries
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let result5 := mkSyncFileResult "Demo.lean" 16 .all readiness5
  let keptBlockers5 := result5.diagnostics.items.filter (·.saveBlocking)
  require "per-item 2 KiB cap preserves all 5 huge blockers under 16 KiB total budget"
    (keptBlockers5.size == 5 &&
      keptBlockers5.all (·.truncated) &&
      publicItemsArrayBytes result5.diagnostics.items <= syncMaxDiagnosticBytes &&
      result5.diagnostics.counts.error == 5 &&
      result5.diagnostics.counts.warning == 10 &&
      result5.readiness.blockingErrorCount == 5)

  -- 20 huge 10 KiB blockers: total compact public JSON stays <= 16 KiB with exact omitted & counts.
  let mut manyDiags : Array Diagnostic := #[]
  let mut manyEntries : Array SyncReadinessDiagnostic := #[]
  for i in [:20] do
    let msg := s!"huge blocker #{i}\n" ++ String.ofList (List.replicate 10000 'e') ++ s!"\n⊢ goal_{i}"
    let d := diagnostic i 0 5 (some .error) msg
    manyDiags := manyDiags.push d
    manyEntries := manyEntries.push (readinessDiag d (saveBlocking := true))
  let readiness20 : SyncSaveReadiness := {
    currentDiagnostics := manyDiags
    diagnostics := manyEntries
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let result20 := mkSyncFileResult "Demo.lean" 17 .errors readiness20
  require "20 huge blockers stay <= 16 KiB public JSON with exact omitted and complete counts"
    (publicItemsArrayBytes result20.diagnostics.items <= syncMaxDiagnosticBytes &&
      result20.diagnostics.items.size >= 6 &&
      result20.diagnostics.items.size < 20 &&
      result20.diagnostics.omitted == 20 - result20.diagnostics.items.size &&
      result20.diagnostics.counts.error == 20 &&
      result20.readiness.blockingErrorCount == 20)

private def checkImpossiblePreviewBudgetOmitsSafely : IO Unit := do
  -- 1. Budgets below any object (including < 2 bytes for `[]`) omit cleanly without losing counts/readiness.
  let blocker := diagnostic 0 0 5 (some .error) "cannot fit in 20 bytes"
  let warning := diagnostic 1 0 5 (some .warning) "w"
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[blocker, warning]
    diagnostics := #[readinessDiag blocker (saveBlocking := true), readinessDiag warning]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  for tinyCap in #[20, 1, 0] do
    let result := mkSyncFileResult "Demo.lean" 18 .all readiness (maxItemsBytes? := some tinyCap)
    require s!"tiny budget {tinyCap} omits cleanly without losing counts/readiness"
      (result.diagnostics.items.isEmpty &&
        result.diagnostics.omitted == 2 &&
        result.diagnostics.counts.error == 1 &&
        result.diagnostics.counts.warning == 1 &&
        result.readiness.blockingErrorCount == 1 &&
        !result.readiness.saveReady)

  -- 2. When the top-priority blocker's preview skeleton + marker cannot fit, fall through to pack
  -- smaller later candidates that do fit within `maxItemsBytes`.
  let highLocBlocker := diagnostic 100000 100000 200000 (some .error) (String.ofList (List.replicate 500 'b'))
  let shortWarning := diagnostic 0 0 1 (some .warning) "ok"
  let shortWarningDiag := (readinessDiag shortWarning).diagnostic
  let exactWarningCap := publicItemsArrayBytes #[shortWarningDiag]
  let fallbackReadiness : SyncSaveReadiness := {
    currentDiagnostics := #[highLocBlocker, shortWarning]
    diagnostics := #[readinessDiag highLocBlocker (saveBlocking := true), readinessDiag shortWarning]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  let fallbackResult :=
    mkSyncFileResult "Demo.lean" 19 .all fallbackReadiness (maxItemsBytes? := some exactWarningCap)
  require "impossible blocker preview falls through to pack a shorter fitting warning"
    (fallbackResult.diagnostics.items.size == 1 &&
      fallbackResult.diagnostics.items[0]?.map (·.message) == some "ok" &&
      fallbackResult.diagnostics.omitted == 1 &&
      publicItemsArrayBytes fallbackResult.diagnostics.items <= exactWarningCap &&
      fallbackResult.diagnostics.counts.error == 1 &&
      fallbackResult.diagnostics.counts.warning == 1 &&
      fallbackResult.readiness.blockingErrorCount == 1 &&
      !fallbackResult.readiness.saveReady)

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

private def checkPreTruncatedWorkerBlockerReclipping : IO Unit := do
  -- Worker Layer-2 may already deliver a structurally compressed ~1.8 KiB blocker with `truncated := true`.
  -- Under a tighter aggregate cap, Layer-1 must deterministically re-clip it within budget and keep `truncated := true`.
  let preMsg := "unsolved goals\np0 … [23 more] … p24 : Nat\n" ++ String.ofList (List.replicate 900 'x') ++ "\n⊢ Goal = 42"
  let preDiag := diagnostic 10 0 10 (some .error) preMsg
  let entry : SyncReadinessDiagnostic := {
    diagnostic := {
      range := preDiag.fullRange
      severity? := some .error
      message := preMsg
      saveBlocking := true
      completionBlocking := false
      truncated := true
    }
    silent := false
  }
  let readiness : SyncSaveReadiness := {
    currentDiagnostics := #[preDiag]
    diagnostics := #[entry]
    saveReady := false
    saveReadyReason := "documentErrors"
  }
  -- 1. Default 16 KiB / 2 KiB caps preserve the pre-truncated worker message and `truncated := true`.
  let fullRes := mkSyncFileResult "Demo.lean" 20 .errors readiness
  require "default cap preserves pre-truncated worker message and truncated flag"
    (fullRes.diagnostics.items.size == 1 &&
      fullRes.diagnostics.items[0]?.map (·.message) == some preMsg &&
      fullRes.diagnostics.items[0]?.map (·.truncated) == some true)
  -- 2. Tighter aggregate cap (400 B) re-clips safely within budget while keeping `truncated := true`.
  let tightCap := 400
  let tightRes := mkSyncFileResult "Demo.lean" 21 .errors readiness (maxItemsBytes? := some tightCap)
  require "tight cap re-clips pre-truncated blocker within budget and preserves truncated flag"
    (tightRes.diagnostics.items.size == 1 &&
      tightRes.diagnostics.omitted == 0 &&
      publicItemsArrayBytes tightRes.diagnostics.items <= tightCap &&
      tightRes.diagnostics.items[0]?.map (·.truncated) == some true)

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
  checkPerMessageHeadTailTruncationAndBoundaries
  checkMultiBlockerPreservationAndTotalBudget
  checkImpossiblePreviewBudgetOmitsSafely
  checkBrokerFallbackDeduplicatesInformationIncompleteBarrier
  checkPreTruncatedWorkerBlockerReclipping

end BeamTest.Broker.SyncResultTest

def main := BeamTest.Broker.SyncResultTest.main
