/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.Broker.Protocol
import Beam.Broker.SyncResult
import BeamTest.Broker.TestUtil
import Lean

open Lean

namespace BeamTest.Broker.SaveStreamTest

open BeamTest.Broker.TestUtil

private def waitForSaveStreamBroker (label : String) (endpoint : Beam.Broker.Endpoint)
    (root : System.FilePath) (broker : IO.Process.Child nullBrokerStdio) : IO Unit := do
  try
    waitForBrokerReadyForRoot endpoint root
  catch error =>
    -- Failure reporting must not reap the child before the existing cleanup scope does.
    throw <| IO.userError
      s!"save-stream {label} startup failed (root={root}, daemonPid={broker.pid}): {error}"

private def expectNoTrackedLeanDoc (payload : Json) (path : String) : IO Unit := do
  let session ← IO.ofExcept <| payload.getObjVal? "session"
  let files ← IO.ofExcept <| session.getObjVal? "files"
  let .arr files := files
    | throw <| IO.userError s!"expected open_docs session.files array, got {files.compress}"
  for file in files do
    let trackedPath ← IO.ofExcept <| file.getObjValAs? String "path"
    if trackedPath == path then
      throw <| IO.userError s!"expected {path} to be closed, but it is still tracked in {(toJson files).compress}"

private def expectSyncVerdict
    (label : String)
    (payload : Json)
    (expectedVersion : Nat)
    (expectedSaveReady : Bool) : IO Beam.Broker.SyncFileResult := do
  let syncJson ← IO.ofExcept <| payload.getObjVal? "sync"
  let sync ← requireSyncFileResult label syncJson
  if sync.version != expectedVersion then
    throw <| IO.userError
      s!"expected {label} sync.version = {expectedVersion}, got {(toJson sync).compress}"
  if sync.readiness.saveReady != expectedSaveReady then
    throw <| IO.userError
      s!"expected {label} sync.readiness.saveReady = {expectedSaveReady}, got {(toJson sync).compress}"
  pure sync

private def expectErrorSyncVerdict
    (label : String)
    (error : Beam.Broker.Error)
    (expectedSaveReady : Bool) : IO Beam.Broker.SyncFileResult := do
  let some data := error.data?
    | throw <| IO.userError s!"expected {label} error.data.sync"
  let syncJson ← IO.ofExcept <| data.getObjVal? "sync"
  let sync ← requireSyncFileResult label syncJson
  if sync.readiness.saveReady != expectedSaveReady then
    throw <| IO.userError
      s!"expected {label} sync.readiness.saveReady = {expectedSaveReady}, got {(toJson sync).compress}"
  pure sync

private def checkCrlfSyncSaveReplay : IO Unit := do
  let endpoint ← freshTcpEndpoint
  let root ← mkTempProjectRoot "beam-crlf-save-replay"
  copySaveProjectFixture root
  let source := root / "SaveSmoke" / "B.lean"
  let crlf := "def bVal : Nat := 42\r\n"
  IO.FS.writeFile source crlf
  let broker ← spawnLeanBroker endpoint root
  try
    waitForSaveStreamBroker "CRLF replay" endpoint root broker
    discard <| expectOk (← runClient endpoint Beam.Broker.Request.ensure)
    let synced ← runClient endpoint { payload := .syncFile { path := "SaveSmoke/B.lean" } }
    let result ← requireSyncFileResult "CRLF sync" (← expectOk synced)
    unless result.readiness.saveReady && (← requireFileProgress "CRLF sync" synced).done do
      throw <| IO.userError s!"expected CRLF sync to complete and permit save: {(toJson result).compress}"
    discard <| expectOk (← runClient endpoint { payload := .saveOlean { path := "SaveSmoke/B.lean" } })
    unless (← IO.FS.readBinFile source) == crlf.toUTF8 do
      throw <| IO.userError "CRLF sync/save rewrote source bytes"
    let selected ← IO.Process.output {
      cmd := "lean"
      args := #["--print-prefix"]
      cwd := (← repoRoot).toString
    }
    unless selected.exitCode == 0 do
      throw <| IO.userError s!"failed to locate the test compiler: {selected.stderr}"
    let leanPrefix := System.FilePath.mk selected.stdout.trimAscii.toString
    let replay ← IO.Process.output {
      -- The copied fixture may declare an older release; replay must use the broker's compiler.
      cmd := (leanPrefix / "bin" / "lake").toString
      args := #["--no-cache", "-v", "build", "SaveSmoke.B"]
      cwd := root.toString
    }
    let output := replay.stdout ++ replay.stderr
    unless replay.exitCode == 0 && output.contains "Replayed SaveSmoke.B" &&
        !output.contains "Built SaveSmoke.B" do
      throw <| IO.userError s!"Lake did not replay the CRLF checkpoint:\n{output}"
    unless (← IO.FS.readBinFile source) == crlf.toUTF8 do
      throw <| IO.userError "Lake replay rewrote CRLF source bytes"
    discard <| expectOk (← runClient endpoint Beam.Broker.Request.shutdown)
  finally
    try broker.kill catch _ => pure ()
    discard <| broker.tryWait
    IO.FS.removeDirAll root

private def checkUnsupportedSetupSyncVerdict : IO Unit := do
  let endpoint ← freshTcpEndpoint
  let root ← mkTempProjectRoot "beam-unsupported-save-setup"
  copySaveProjectFixture root
  IO.FS.writeFile (root / "lakefile.toml") <| String.intercalate "\n" [
    "name = \"SaveSmoke\"",
    "moreLeanArgs = [\"-Dweak.batchOnlySetup=true\"]",
    "[[lean_lib]]",
    "name = \"SaveSmoke\"",
    ""
  ]
  writeSaveWarningFile root "-- unsupported setup"
  let broker ← spawnLeanBroker endpoint root
  try
    waitForSaveStreamBroker "unsupported setup" endpoint root broker
    let requests : Array Beam.Broker.RequestPayload := #[
      .saveOlean { path := "SaveSmoke/B.lean", diagnostics? := some .all },
      .close {
        path := "SaveSmoke/B.lean"
        saveArtifacts? := some true
        diagnostics? := some .all
      }
    ]
    for payload in requests do
      let (response, _, _) ← runClientWithStream endpoint { payload }
      expectErrCode response "saveUnsupportedSetup"
      let some error := response.error?
        | throw <| IO.userError "expected unsupported save error"
      let verdict ← expectErrorSyncVerdict "unsupported save setup" error true
      unless verdict.diagnostics.counts.warning > 0 && verdict.diagnostics.counts.error == 0 do
        throw <| IO.userError s!"unsupported save lost sync diagnostics: {(toJson verdict).compress}"
      unless (← requireFileProgress "unsupported save setup" response).done do
        throw <| IO.userError "unsupported save lost completed progress"
      let some data := error.data?
        | throw <| IO.userError "unsupported save lost error data"
      unless (← IO.ofExcept <| data.getObjValAs? String "path") == "SaveSmoke/B.lean" &&
          (← IO.ofExcept <| data.getObjValAs? String "reason") ==
            "Lake module uses batch-only moreLeanArgs" do
        throw <| IO.userError s!"unsupported save lost helper failure data: {data.compress}"
      let opened ← expectOk (← runClient endpoint {
        Beam.Broker.Request.openDocs with workspaceId? := some testWorkspaceId
      })
      let session ← IO.ofExcept <| opened.getObjVal? "session"
      let files ← IO.ofExcept <| session.getObjValAs? (Array Json) "files"
      unless files.any (fun file =>
          match file.getObjValAs? String "path" with
          | .ok path => path == "SaveSmoke/B.lean"
          | .error _ => false) do
        throw <| IO.userError "unsupported save closed its document"
    discard <| expectOk (← runClient endpoint Beam.Broker.Request.shutdown)
  finally
    try broker.kill catch _ => pure ()
    discard <| broker.tryWait
    IO.FS.removeDirAll root

def main : IO Unit := do
  checkUnsupportedSetupSyncVerdict
  checkCrlfSyncSaveReplay
  let endpoint ← freshTcpEndpoint
  let root ← mkTempProjectRoot "beam-daemon-save-stream"
  copySaveProjectFixture root
  let broker ← spawnLeanBroker endpoint root
  try
    waitForSaveStreamBroker "save and close" endpoint root broker
    discard <| expectOk (← runClient endpoint Beam.Broker.Request.ensure)

    writeSaveWarningFile root "-- default warning-only save"
    let (defaultResp, defaultProgress, defaultDiagnostics) ← runClientWithStream endpoint {
      payload := .saveOlean { path := "SaveSmoke/B.lean" }
    }
    let defaultPayload ← expectOk defaultResp
    let defaultVersion ← IO.ofExcept <| defaultPayload.getObjValAs? Nat "version"
    if defaultVersion != 1 then
      throw <| IO.userError s!"expected default save_olean version 1, got {defaultVersion}"
    let defaultSyncVerdict ← expectSyncVerdict "default save_olean" defaultPayload defaultVersion true
    if defaultSyncVerdict.readiness.blockingErrorCount != 0 ||
        !defaultSyncVerdict.diagnostics.items.isEmpty then
      throw <| IO.userError
        s!"expected default save_olean sync verdict to be clean without warning items, got {(toJson defaultSyncVerdict).compress}"
    let defaultTop := ← requireFileProgress "default save_olean" defaultResp
    if !defaultTop.done then
      throw <| IO.userError s!"expected default save_olean top-level fileProgress.done = true, got {(toJson defaultTop).compress}"
    let some defaultLast := defaultProgress.back?
      | throw <| IO.userError "expected default save_olean to stream fileProgress events"
    if !defaultLast.done then
      throw <| IO.userError s!"expected default save_olean streamed progress to finish, got {(toJson defaultLast).compress}"
    unless defaultDiagnostics.isEmpty do
      throw <| IO.userError s!"expected default save_olean to suppress warning diagnostics, got {(toJson defaultDiagnostics).compress}"

    writeSaveWarningFile root "-- full warning-only save"
    let (fullResp, fullProgress, streamedDiagnostics) ← runClientWithStream endpoint {
      payload := .saveOlean {
        path := "SaveSmoke/B.lean"
        diagnostics? := some .all
      }
    }
    let fullPayload ← expectOk fullResp
    let fullVersion ← IO.ofExcept <| fullPayload.getObjValAs? Nat "version"
    if fullVersion != 2 then
      throw <| IO.userError s!"expected full save_olean version 2 after a fresh edit, got {fullVersion}"
    let fullSyncVerdict ← expectSyncVerdict "full save_olean" fullPayload fullVersion true
    if fullSyncVerdict.readiness.blockingErrorCount != 0 ||
        fullSyncVerdict.diagnostics.counts.warning == 0 ||
        !fullSyncVerdict.diagnostics.items.any (·.severity? == some .warning) then
      throw <| IO.userError
        s!"expected full save_olean sync verdict to preserve warning-only verdict and items, got {(toJson fullSyncVerdict).compress}"
    let fullTop := ← requireFileProgress "full save_olean" fullResp
    if !fullTop.done then
      throw <| IO.userError s!"expected full save_olean top-level fileProgress.done = true, got {(toJson fullTop).compress}"
    let some fullLast := fullProgress.back?
      | throw <| IO.userError "expected full save_olean to stream fileProgress events"
    if !fullLast.done then
      throw <| IO.userError s!"expected full save_olean streamed progress to finish, got {(toJson fullLast).compress}"
    if streamedDiagnostics.isEmpty then
      throw <| IO.userError "expected full save_olean to stream diagnostics"
    expectNonErrorDiagnosticsForPath "full save_olean" "SaveSmoke/B.lean" streamedDiagnostics
    expectWarningDiagnosticPresent "full save_olean" streamedDiagnostics

    let (repeatResp, repeatProgress, repeatDiagnostics) ← runClientWithStream endpoint {
      payload := .saveOlean {
        path := "SaveSmoke/B.lean"
        diagnostics? := some .all
      }
    }
    let repeatPayload ← expectOk repeatResp
    let repeatVersion ← IO.ofExcept <| repeatPayload.getObjValAs? Nat "version"
    if repeatVersion != 2 then
      throw <| IO.userError s!"expected unchanged full save_olean version 2, got {repeatVersion}"
    let repeatSyncVerdict ← expectSyncVerdict "unchanged full save_olean" repeatPayload repeatVersion true
    unless repeatSyncVerdict.diagnostics.items.any (·.severity? == some .warning) do
      throw <| IO.userError
        s!"expected unchanged full save_olean sync verdict to retain warning items, got {(toJson repeatSyncVerdict).compress}"
    let repeatTop := ← requireFileProgress "unchanged full save_olean" repeatResp
    if !repeatTop.done then
      throw <| IO.userError
        s!"expected unchanged full save_olean top-level fileProgress.done = true, got {(toJson repeatTop).compress}"
    if let some repeatLast := repeatProgress.back? then
      if !repeatLast.done then
        throw <| IO.userError
          s!"expected unchanged full save_olean streamed progress to finish, got {(toJson repeatLast).compress}"
    unless repeatDiagnostics.isEmpty do
      throw <| IO.userError
        s!"expected unchanged full save_olean to avoid replaying stale diagnostics, got {(toJson repeatDiagnostics).compress}"

    IO.FS.writeFile (root / "SaveSmoke" / "B.lean") <| String.intercalate "\n" [
      "def bVal : Nat := 1",
      "",
      "def brokenSave : Nat := \"oops\""
    ] ++ "\n"
    let (errorResp, _errorProgress, errorDiagnostics) ← runClientWithStream endpoint {
      payload := .saveOlean {
        path := "SaveSmoke/B.lean"
        diagnostics? := some .all
      }
    }
    expectErrCode errorResp "invalidParams"
    let some error := errorResp.error?
      | throw <| IO.userError s!"expected save_olean error payload, got {(toJson errorResp).compress}"
    if !error.message.contains "cannot save artifacts for a document with errors;" then
      throw <| IO.userError
        s!"expected save_olean error to explain artifact rejection, got {error.message}"
    if !error.message.contains "commandMessages:" then
      throw <| IO.userError
        s!"expected save_olean error to include command-message details, got {error.message}"
    let errorSyncVerdict ← expectErrorSyncVerdict "save_olean document error" error false
    if errorSyncVerdict.readiness.blockingErrorCount == 0 then
      throw <| IO.userError
        s!"expected save_olean error sync verdict to describe document errors, got {(toJson errorSyncVerdict).compress}"
    let errorSaveBlockers := errorSyncVerdict.diagnostics.items.filter (·.saveBlocking)
    if errorSaveBlockers.isEmpty &&
        errorSyncVerdict.readiness.blockingMessages.isEmpty then
      throw <| IO.userError
        s!"expected save_olean error sync verdict to include save-blocking evidence, got {(toJson errorSyncVerdict).compress}"
    unless errorSyncVerdict.readiness.blockingMessages.all (·.saveBlocking) do
      throw <| IO.userError
        s!"expected save_olean error sync verdict blocking messages to be flagged saveBlocking, got {(toJson errorSyncVerdict).compress}"
    unless errorDiagnostics.any (fun diagnostic =>
      diagnostic.path == "SaveSmoke/B.lean" && diagnostic.severity? == some .error) do
      throw <| IO.userError
        s!"expected save_olean error stream to include an error diagnostic for SaveSmoke/B.lean, got {(toJson errorDiagnostics).compress}"

    writeSaveWarningFile root "-- full close-save"
    let (closeResp, closeProgress, closeDiagnostics) ← runClientWithStream endpoint {
      payload := .close {
        path := "SaveSmoke/B.lean"
        saveArtifacts? := some true
        diagnostics? := some .all
      }
    }
    let closePayload ← expectOk closeResp
    let closeClosed ← IO.ofExcept <| closePayload.getObjValAs? Bool "closed"
    if !closeClosed then
      throw <| IO.userError s!"expected close-save payload to report closed = true, got {closePayload.compress}"
    let savedPayload ← IO.ofExcept <| closePayload.getObjVal? "saved"
    let closeVersion ← IO.ofExcept <| savedPayload.getObjValAs? Nat "version"
    if closeVersion != 4 then
      throw <| IO.userError s!"expected close-save saved version 4 after a fresh edit, got {closeVersion}"
    let closeSyncVerdict ← expectSyncVerdict "full close-save" savedPayload closeVersion true
    if closeSyncVerdict.readiness.blockingErrorCount != 0 ||
        closeSyncVerdict.diagnostics.counts.warning == 0 ||
        !closeSyncVerdict.diagnostics.items.any (·.severity? == some .warning) then
      throw <| IO.userError
        s!"expected full close-save sync verdict to preserve warning-only verdict and items, got {(toJson closeSyncVerdict).compress}"
    let closeTop := ← requireFileProgress "full close-save" closeResp
    if !closeTop.done then
      throw <| IO.userError s!"expected full close-save top-level fileProgress.done = true, got {(toJson closeTop).compress}"
    let some closeLast := closeProgress.back?
      | throw <| IO.userError "expected full close-save to stream fileProgress events"
    if !closeLast.done then
      throw <| IO.userError
        s!"expected full close-save streamed progress to finish, got {(toJson closeLast).compress}"
    if closeDiagnostics.isEmpty then
      throw <| IO.userError "expected full close-save to stream diagnostics"
    expectNonErrorDiagnosticsForPath "full close-save" "SaveSmoke/B.lean" closeDiagnostics
    expectWarningDiagnosticPresent "full close-save" closeDiagnostics

    let openDocsPayload ← expectOk <| ← runClient endpoint {
      Beam.Broker.Request.openDocs with
      workspaceId? := some testWorkspaceId
    }
    expectNoTrackedLeanDoc openDocsPayload "SaveSmoke/B.lean"

    -- Exercise default 16 KiB / 2 KiB diagnostic payload bounds across real save, refused save,
    -- and close-save paths.
    let pad180 := String.ofList (List.replicate 180 'a')
    let writeOverBudgetWarnings (tag : String) (withHugeError : Bool) : IO Unit := do
      let mut lines : Array String := #[
        s!"-- {tag}",
        "def bVal : Nat := 1",
        "def final_goal_marker : Nat := 0"
      ]
      for i in [:35] do
        lines := lines.push s!"def warn_{i} (unused_w{i}_{pad180} : Nat) : Nat := 0"
      if withHugeError then
        lines := lines.push "set_option linter.unusedVariables false in"
        lines := lines.push "theorem huge_err"
        for i in [:25] do
          lines := lines.push s!"    (p{i}_{pad180} : Nat)"
        lines := lines.push "    : final_goal_marker = 42 := by"
        lines := lines.push "  skip"
      IO.FS.writeFile (root / "SaveSmoke" / "B.lean") (String.intercalate "\n" lines.toList ++ "\n")
    let publicItemsBytes (items : Array Beam.Broker.SyncDiagnostic) : Nat :=
      (Json.arr (items.map Beam.Broker.syncDiagnosticPublicJson)).compress.utf8ByteSize

    writeOverBudgetWarnings "bounded save" false
    let boundedSavePayload ← expectOk <| ← runClient endpoint {
      payload := .saveOlean { path := "SaveSmoke/B.lean", diagnostics? := some .all }
    }
    let boundedSaveVersion ← IO.ofExcept <| boundedSavePayload.getObjValAs? Nat "version"
    let boundedSaveSync ← expectSyncVerdict "bounded save_olean" boundedSavePayload boundedSaveVersion true
    if publicItemsBytes boundedSaveSync.diagnostics.items > Beam.Broker.syncMaxDiagnosticBytes ||
        boundedSaveSync.diagnostics.counts.warning != 35 ||
        boundedSaveSync.diagnostics.counts.error != 0 ||
        boundedSaveSync.diagnostics.omitted == 0 ||
        boundedSaveSync.diagnostics.items.size + boundedSaveSync.diagnostics.omitted != 35 then
      throw <| IO.userError
        s!"expected bounded save_olean receipt <= 16 KiB with exact omitted and 35 warnings, got {(toJson boundedSaveSync).compress}"

    writeOverBudgetWarnings "bounded refused save" true
    let boundedRefusedResp ← runClient endpoint {
      payload := .saveOlean { path := "SaveSmoke/B.lean", diagnostics? := some .all }
    }
    expectErrCode boundedRefusedResp "invalidParams"
    let some boundedRefusedErr := boundedRefusedResp.error?
      | throw <| IO.userError "bounded refused save missing error payload"
    let boundedRefusedSync ← expectErrorSyncVerdict "bounded refused save_olean" boundedRefusedErr false
    let some refusedBlocker := boundedRefusedSync.diagnostics.items.find? (·.saveBlocking)
      | throw <| IO.userError "bounded refused save lost the save-blocking error"
    if publicItemsBytes boundedRefusedSync.diagnostics.items > Beam.Broker.syncMaxDiagnosticBytes ||
        boundedRefusedSync.diagnostics.counts.error != 1 ||
        boundedRefusedSync.diagnostics.counts.warning != 35 ||
        boundedRefusedSync.diagnostics.omitted == 0 ||
        boundedRefusedSync.diagnostics.items.size + boundedRefusedSync.diagnostics.omitted != 36 ||
        !refusedBlocker.truncated ||
        (Json.str refusedBlocker.message).compress.utf8ByteSize > Beam.Broker.syncMaxDiagnosticMessageBytes ||
        !refusedBlocker.message.startsWith "unsolved goals\n" ||
        !refusedBlocker.message.contains "… [23 more] …" ||
        !refusedBlocker.message.contains "p0_" ||
        !refusedBlocker.message.contains "p24_" ||
        !refusedBlocker.message.endsWith "⊢ final_goal_marker = 42" then
      throw <| IO.userError
        s!"expected bounded refused save_olean error.data.sync <= 16 KiB with truncated head+tail blocker, got {(toJson boundedRefusedSync).compress}"

    writeOverBudgetWarnings "bounded close-save" false
    let boundedClosePayload ← expectOk <| ← runClient endpoint {
      payload := .close {
        path := "SaveSmoke/B.lean"
        saveArtifacts? := some true
        diagnostics? := some .all
      }
    }
    let boundedCloseClosed ← IO.ofExcept <| boundedClosePayload.getObjValAs? Bool "closed"
    if !boundedCloseClosed then
      throw <| IO.userError s!"expected bounded close-save closed = true, got {boundedClosePayload.compress}"
    let boundedCloseSaved ← IO.ofExcept <| boundedClosePayload.getObjVal? "saved"
    let boundedCloseVersion ← IO.ofExcept <| boundedCloseSaved.getObjValAs? Nat "version"
    let boundedCloseSync ← expectSyncVerdict "bounded close-save" boundedCloseSaved boundedCloseVersion true
    if publicItemsBytes boundedCloseSync.diagnostics.items > Beam.Broker.syncMaxDiagnosticBytes ||
        boundedCloseSync.diagnostics.counts.warning != 35 ||
        boundedCloseSync.diagnostics.counts.error != 0 ||
        boundedCloseSync.diagnostics.omitted == 0 ||
        boundedCloseSync.diagnostics.items.size + boundedCloseSync.diagnostics.omitted != 35 then
      throw <| IO.userError
        s!"expected bounded close-save receipt <= 16 KiB with exact omitted and 35 warnings, got {(toJson boundedCloseSync).compress}"
    let openDocsAfterBoundedClose ← expectOk <| ← runClient endpoint {
      Beam.Broker.Request.openDocs with
      workspaceId? := some testWorkspaceId
    }
    expectNoTrackedLeanDoc openDocsAfterBoundedClose "SaveSmoke/B.lean"

    discard <| expectOk (← runClient endpoint Beam.Broker.Request.shutdown)
  finally
    try
      broker.kill
    catch _ =>
      pure ()
    discard <| broker.tryWait
    try
      IO.FS.removeDirAll root
    catch _ =>
      pure ()

end BeamTest.Broker.SaveStreamTest
