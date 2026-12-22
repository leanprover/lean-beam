/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean.Compiler
import Lean.Shell
import Lean.Server.FileWorker.RequestHandling
import Lean.Server.Requests
import Beam.LSP.Lib.CompactMessage
import Beam.LSP.Lib.Diagnostics
import Beam.LSP.Lib.Request
import Beam.LSP.Lib.ExternalBuild

open Lean
open Lean.Elab
open Lean.Server
open Lean.Server.RequestM
open Beam.LSP.Lib

/-
Internal save/readiness LSP extensions used by the Beam broker.

This family owns the worker-side artifact serialization and readiness checks; it shares only
request cancellation/version helpers and worker diagnostics.
-/
namespace Beam.LSP.Save

/--
Internal broker-only request for saving the current elaborated document state to
the supplied private artifact destinations. The broker alone promotes canonical Lake outputs.

This underpins the supported `save after sync` path. It is not part of the public
`runAt` API.
-/
def saveArtifactsMethod : String := "$/beam/saveArtifacts"

/--
Internal broker-only request for checking whether the current elaborated document
state is ready for artifact save.

Broker sync/save paths consume this metadata from `$/beam/waitForDiagnostics`; this request remains
a direct request-surface check for the current worker snapshot. It is not part of the public `runAt`
API.
-/
def saveReadinessMethod : String := "$/beam/saveReadiness"

/-- Supplied private companion destinations required when saving a `module` environment. -/
structure ModuleArtifactPaths where
  oleanServerFile : String
  oleanPrivateFile : String
  irFile : String
  irSigFile : String
  deriving FromJson, Repr, ToJson

/-- Internal request payload for artifact serialization from the current worker snapshot.
The broker supplies per-attempt private destinations and alone promotes canonical Lake outputs. -/
structure SaveArtifactsParams where
  textDocument : Lean.Lsp.TextDocumentIdentifier
  expectedVersion : Nat
  expectedTextHash : UInt64
  oleanFile : String
  moduleArtifacts? : Option ModuleArtifactPaths := none
  ileanFile : String
  cFile : String
  bcFile? : Option String := none
  deriving FromJson, ToJson

instance : Lean.Lsp.FileSource SaveArtifactsParams where
  fileSource p := p.textDocument.uri

/-- Internal request payload for save-readiness checks from the current worker snapshot. -/
structure SaveReadinessParams where
  textDocument : Lean.Lsp.TextDocumentIdentifier
  expectedVersion : Nat
  expectedTextHash : UInt64
  deriving FromJson, ToJson

instance : Lean.Lsp.FileSource SaveReadinessParams where
  fileSource p := p.textDocument.uri

/-- Internal success payload for artifact serialization. -/
structure SaveArtifactsResult where
  written : Bool := true
  version : Nat
  textHash : UInt64
  deriving FromJson, ToJson

/--
Acknowledgement that the save handler and its cleanup have finished. A failure may follow private
serialization; it does not assert rollback. Routing and owner-loss errors use JSON-RPC errors instead.
-/
inductive SaveArtifactsCompletion where
  | success (result : SaveArtifactsResult)
  | failure (code : JsonRpc.ErrorCode) (message : String)
  deriving FromJson, ToJson

/-- Diagnostic collected from the Lean worker or snapshot tree, tagged with save-readiness participation. -/
structure SaveDiagnostic where
  range : Lean.Lsp.Range
  severity? : Option Lean.Lsp.DiagnosticSeverity := none
  message : String
  saveBlocking : Bool := false
  completionBlocking : Bool := false
  /-- Silent save-blocking errors remain in blocking evidence while excluded from visible counts. -/
  silent : Bool := false
  /-- True when the worker structurally compressed `message` under the per-diagnostic wire budget. -/
  truncated : Bool := false
  deriving Inhabited, FromJson, ToJson

/-- Frontend command-message evidence for an error that participates in save-readiness. -/
structure SaveBlockingCommandMessage where
  message : String
  saveBlocking : Bool := true
  completionBlocking : Bool := false
  deriving FromJson, ToJson

private def optionalField? [FromJson α] (json : Json) (field : String) : Except String (Option α) := do
  match json.getObjVal? field with
  | .ok value =>
      match fromJson? value with
      | .ok decoded => pure (some decoded)
      | .error err => throw s!"invalid '{field}': {err}"
  | .error _ =>
      pure none

private def requiredField [FromJson α] (json : Json) (field : String) : Except String α := do
  let value ←
    match json.getObjVal? field with
    | .ok value => pure value
    | .error _ => throw s!"missing required '{field}'"
  match fromJson? value with
  | .ok decoded => pure decoded
  | .error err => throw s!"invalid '{field}': {err}"

/-- Internal success payload for save-readiness checks. -/
structure SaveReadinessResult where
  version : Nat
  textHash : UInt64 := 0
  /-- Original worker snapshot diagnostics (`collectCurrentDiagnostics`) for barrier/stale-import checks. -/
  currentDiagnostics : Array Lean.Lsp.Diagnostic := #[]
  /-- Unified producer-classified diagnostics (`stickyDiags` + snapshot `msgLog.unreported`)
  with consistent non-widget rendering for snapshot messages. -/
  diagnostics : Array SaveDiagnostic := #[]
  currentWarningCount : Nat := 0
  saveReady : Bool := true
  saveReadyReason : String := "ok"
  saveReadyMessage? : Option String := none
  blockingEvidenceInferred : Bool := false
  blockingCommandMessages : Array SaveBlockingCommandMessage := #[]
  deriving ToJson

instance : FromJson SaveReadinessResult where
  fromJson? json := do
    let version ← requiredField (α := Nat) json "version"
    let textHash ← requiredField (α := UInt64) json "textHash"
    let currentDiagnostics ←
      requiredField (α := Array Lean.Lsp.Diagnostic) json "currentDiagnostics"
    let diagnostics ←
      requiredField (α := Array SaveDiagnostic) json "diagnostics"
    let currentWarningCount ← requiredField (α := Nat) json "currentWarningCount"
    let saveReady ← requiredField (α := Bool) json "saveReady"
    let saveReadyReason ← requiredField (α := String) json "saveReadyReason"
    let saveReadyMessage? ← optionalField? (α := String) json "saveReadyMessage"
    let blockingEvidenceInferred? ← optionalField? (α := Bool) json "blockingEvidenceInferred"
    let blockingCommandMessages ←
      requiredField (α := Array SaveBlockingCommandMessage) json "blockingCommandMessages"
    pure {
      version
      textHash
      currentDiagnostics
      diagnostics
      currentWarningCount
      saveReady
      saveReadyReason
      saveReadyMessage?
      blockingEvidenceInferred := blockingEvidenceInferred?.getD false
      blockingCommandMessages
    }

def mkFilePath (path : String) : System.FilePath :=
  System.FilePath.mk path

def ensureParentDir (path : System.FilePath) : IO Unit := do
  if let some parent := path.parent then
    IO.FS.createDirAll parent

private def withTempSiblingDir
    (path : System.FilePath)
    (useDir : System.FilePath → IO α) : IO α := do
  ensureParentDir path
  let parent := path.parent.getD (System.FilePath.mk ".")
  let pid ← IO.Process.getPID
  let tmpDir := parent / s!".beam-save-tmp-{pid}-{← IO.monoNanosNow}"
  -- Acquire cleanup authority only for a directory created by this attempt.
  IO.FS.createDir tmpDir
  try
    useDir tmpDir
  finally
    if ← tmpDir.pathExists then
      IO.FS.removeDirAll tmpDir

private def validateArtifactPaths (targets : Array System.FilePath) : IO Unit := do
  let mut seen : Array String := #[]
  for target in targets do
    let path := target.toString
    if seen.contains path then
      throw <| IO.userError s!"duplicate artifact output path: {target}"
    seen := seen.push path

private structure ModuleArtifactTargets where
  oleanServerFile : System.FilePath
  oleanPrivateFile : System.FilePath
  irFile : System.FilePath
  irSigFile : System.FilePath

private def moduleArtifactFiles
    (env : Environment)
    (oleanFile : System.FilePath)
    (moduleTargets? : Option ModuleArtifactTargets) : IO (Array System.FilePath) := do
  let mut files := #[oleanFile]
  if env.header.isModule then
    let some targets := moduleTargets?
      | throw <| IO.userError
          "module artifact save requires oleanServerFile, oleanPrivateFile, irFile, and irSigFile"
    files := files.push targets.oleanServerFile
    files := files.push targets.oleanPrivateFile
    files := files.push targets.irFile
    files := files.push targets.irSigFile
  else
    unless moduleTargets?.isNone do
      throw <| IO.userError
        "non-module artifact save must not provide module companion output paths"
  pure files

/-- Adapt Lean's fixed companion names to the broker's independently supplied private paths. -/
private def writeModuleArtifacts
    (env : Environment)
    (oleanFile : System.FilePath)
    (moduleFiles : Array System.FilePath) : IO Unit := do
  withTempSiblingDir oleanFile fun tmpDir => do
    unless oleanFile.fileName.isSome do
      throw <| IO.userError s!"module artifact path has no file name: {oleanFile}"
    -- Lean appends companion and PID suffixes; do not inherit a long destination basename.
    let generatedOlean := tmpDir / "m.olean"
    Lean.writeModule env generatedOlean
    let generated :=
      if env.header.isModule then
        #[generatedOlean, generatedOlean.addExtension "server", generatedOlean.addExtension "private",
          generatedOlean.withExtension "ir", generatedOlean.withExtension "ir.sig"]
      else
        #[generatedOlean]
    unless generated.size == moduleFiles.size do
      throw <| IO.userError "internal module artifact path mismatch"
    for path in generated do
      unless ← path.pathExists do
        throw <| IO.userError s!"Lean did not write expected module artifact: {path}"
    for (path, target) in generated.zip moduleFiles do
      ensureParentDir target
      let contents ← IO.FS.readBinFile path
      IO.FS.withFile target .write fun handle => do
        handle.write contents
        handle.flush

private def writeIlean
    (doc : DocumentMeta)
    (headerStx : Syntax)
    (mainModule : Name)
    (trees : Array Elab.InfoTree)
    (ileanFile : System.FilePath) : IO Unit := do
  let references := Lean.Server.findModuleRefs doc.text trees (localVars := false)
  let (moduleRefs, decls) ← references.toLspModuleRefs
  let ilean : Lean.Server.Ilean := {
    module := mainModule
    directImports := Lean.Server.collectImports ⟨headerStx⟩
    references := moduleRefs
    decls
  }
  IO.FS.withFile ileanFile .write fun handle => do
    handle.putStr (Json.compress <| toJson ilean)
    -- Handle finalization cannot report buffered write failures.
    handle.flush

def singleLineText (text : String) : String :=
  let parts := text.splitOn "\n"
  let parts := parts.filterMap fun part =>
    let trimmed := part.trimAscii.toString
    if trimmed.isEmpty then none else some trimmed
  String.intercalate " " parts

def formatErrorDiagnostic (diagnostic : Lean.Widget.InteractiveDiagnostic) : String :=
  let line := diagnostic.range.start.line + 1
  let character := diagnostic.range.start.character + 1
  s!"{line}:{character}: {singleLineText diagnostic.message.stripTags}"

private def truncateSummaryItem (text : String) (maxChars : Nat := 512) : String :=
  if text.length <= maxChars then
    text
  else
    (text.take maxChars).toString ++ "..."

def summarizeErrorItems (items : Array String) (maxItems : Nat := 3) : String :=
  let limit := Nat.min maxItems items.size
  let shown := (items.extract 0 limit).map truncateSummaryItem
  let extra := items.size - shown.size
  let suffix := if extra > 0 then s!" (and {extra} more)" else ""
  s!"{String.intercalate " | " shown.toList}{suffix}"

def saveArtifactsErrorMessage
    (diagnosticErrors : Array Lean.Widget.InteractiveDiagnostic)
    (commandErrors : Array String) : String :=
  let detailParts : List String :=
    if !commandErrors.isEmpty then
      [s!"commandMessages: {summarizeErrorItems commandErrors}"]
    else
      [
        if !diagnosticErrors.isEmpty then
          some s!"diagnostics: {summarizeErrorItems (diagnosticErrors.map formatErrorDiagnostic)}"
        else
          none
      ].filterMap id
  if detailParts.isEmpty then
    "cannot save artifacts for a document with errors"
  else
    s!"cannot save artifacts for a document with errors; {String.intercalate "; " detailParts}"

def saveReadinessDocumentErrorsReason : String :=
  "documentErrors"

def saveReadinessNotElaboratedReason : String :=
  "documentDidNotElaborateSuccessfully"

private def currentDocumentTextHash (doc : Lean.Server.FileWorker.EditableDocument) : UInt64 :=
  hash doc.meta.text.source

private def checkExpectedDocument
    (doc : Lean.Server.FileWorker.EditableDocument)
    (expectedVersion : Nat)
    (expectedTextHash : UInt64) : RequestM Unit := do
  unless doc.meta.version == expectedVersion do
    throw {
      RequestError.fileChanged with
      message :=
        s!"document version changed before artifact save: " ++
          s!"expected {expectedVersion}, got {doc.meta.version}"
    }
  let currentTextHash := currentDocumentTextHash doc
  unless currentTextHash == expectedTextHash do
    throw {
      RequestError.fileChanged with
      message :=
        s!"document text changed before artifact save: " ++
          s!"expected hash {expectedTextHash}, got {currentTextHash}"
    }

private def snapshotTreeMessageLog (snaps : Array Lean.Language.Snapshot) : MessageLog :=
  snaps.foldl (fun log snap => log ++ snap.diagnostics.msgLog) MessageLog.empty

private def messageSeverityCount (severity : MessageSeverity) (messages : Array Lean.Message) : Nat :=
  messages.foldl (init := 0) fun count msg =>
    if msg.severity == severity then count + 1 else count

private def commandErrorMessages (messages : Array Lean.Message) : RequestM (Array String) := do
  let mut commandErrors : Array String := #[]
  for msg in messages do
    if msg.severity == MessageSeverity.error then
      commandErrors := commandErrors.push (singleLineText (← msg.data.toString))
  pure commandErrors

private def saveDiagnosticOfInteractive
    (diagnostic : Lean.Widget.InteractiveDiagnostic)
    (saveBlocking : Bool := false)
    (silent : Bool := false)
    (messageOverride? : Option String := none)
    (truncated : Bool := false) : SaveDiagnostic :=
  let plain := Lean.Widget.InteractiveDiagnostic.toDiagnostic diagnostic
  {
    range := diagnostic.fullRange
    severity? := plain.severity?
    message := messageOverride?.getD plain.message
    saveBlocking
    completionBlocking := false
    silent
    truncated
  }

private def currentDiagnosticOfInteractive
    (diagnostic : Lean.Widget.InteractiveDiagnostic) : Lean.Lsp.Diagnostic :=
  let plain := Lean.Widget.InteractiveDiagnostic.toDiagnostic diagnostic
  { plain with fullRange? := some diagnostic.fullRange }

private def saveDiagnosticOfMessage
    (doc : Lean.Server.FileWorker.EditableDocument)
    (msg : Lean.Message)
    (saveBlocking : Bool)
    (silent : Bool) : RequestM SaveDiagnostic := do
  let diagnostic ← Lean.Widget.msgToInteractiveDiagnostic doc.meta.text msg false
  let plainDiag := Lean.Widget.InteractiveDiagnostic.toDiagnostic diagnostic
  let (message, truncated) ←
    match ← Beam.LSP.Lib.renderCompactMessageData msg.data plainDiag.message with
    | some result => pure result
    | none => pure (plainDiag.message, false)
  pure {
    range := diagnostic.fullRange
    severity? := plainDiag.severity?
    message
    saveBlocking
    completionBlocking := false
    silent
    truncated
  }

/-- Collect snapshot `msgLog.unreported` messages (matching `MessageLog.toArray`).
Unreported errors are always retained with `saveBlocking := true` (even when silent);
non-error messages are retained when user-visible with `saveBlocking := false`. -/
private def saveDiagnosticsOfMessages
    (doc : Lean.Server.FileWorker.EditableDocument)
    (messages : Array Lean.Message) : RequestM (Array SaveDiagnostic) := do
  let mut result := #[]
  for msg in messages do
    if msg.severity == MessageSeverity.error then
      result := result.push (← saveDiagnosticOfMessage doc msg (saveBlocking := true) (silent := msg.isSilent))
    else if !msg.isSilent then
      result := result.push (← saveDiagnosticOfMessage doc msg (saveBlocking := false) (silent := false))
  pure result

/-- Atomically copy both worker `currentDiagnostics` (`sticky ++ diags`) and `stickyDiags` under
one `diagnosticsMutex` acquisition so an intervening `appendStickyDiagnostic` cannot split them. -/
private def collectWorkerAndStickyDiagnostics
    (doc : Lean.Server.FileWorker.EditableDocument) :
    BaseIO (Array Lean.Widget.InteractiveDiagnostic × Array Lean.Widget.InteractiveDiagnostic) :=
  doc.toEditableDocumentCore.diagnosticsMutex.atomically do
    let ds ← get
    let sticky ← ds.stickyDiagsRef.get
    pure ((sticky ++ ds.diags).toArray, sticky.toArray)

private def saveBlockingCommandMessages
    (messages : Array String) : Array SaveBlockingCommandMessage :=
  messages.map fun message => {
    message
    saveBlocking := true
    completionBlocking := false
  }

-- The option can be scoped to a declaration and reset by EOF while compilation remains pending.
private def hasPostponedCompilation (env : Environment) : Bool :=
  !(Lean.Compiler.LCNF.postponedCompileDeclsExt.getState env).isEmpty

def saveReadinessDeferredCompilationReason : String := "deferredCompilation"

def deferredCompilationMessage : String :=
  s!"Beam cannot save deferred compilation from compiler.postponeCompile. {externalLakeBuildProcedure}"

private def deferredCompilationMessage? (state : Elab.Command.State) : Option String :=
  if state.scopes.head!.opts.getBool `compiler.postponeCompile false ||
      hasPostponedCompilation state.env then
    some deferredCompilationMessage
  else
    none

def collectSaveReadiness
    (doc : Lean.Server.FileWorker.EditableDocument) :
    RequestM
      (SaveReadinessResult ×
        Option Elab.Command.State ×
        Array Lean.Widget.InteractiveDiagnostic ×
        Array String) := do
  let (rawCurrent, rawSticky) ← collectWorkerAndStickyDiagnostics doc
  let diagnostics := Beam.LSP.Lib.userVisibleDiagnostics rawCurrent
  let diagnosticErrors := diagnostics.filter (fun diag => diag.severity? == some .error)
  let diagnosticWarnings := diagnostics.filter (fun diag => diag.severity? == some .warning)
  let stickyDiagnostics :=
    (Beam.LSP.Lib.userVisibleDiagnostics rawSticky).map fun diag =>
      saveDiagnosticOfInteractive diag (saveBlocking := false)
  -- Mirror Lean batch/Lake's current save-blocking message gate for the snapshot tree.
  let frontendLog := snapshotTreeMessageLog <| Lean.Language.toSnapshotTree doc.initSnap |>.getAll
  let frontendMessages := frontendLog.unreported.toArray
  let frontendErrorCount := messageSeverityCount MessageSeverity.error frontendMessages
  let frontendWarningCount := messageSeverityCount MessageSeverity.warning frontendMessages
  let commandErrors ← commandErrorMessages frontendMessages
  let snapshotDiagnostics ← saveDiagnosticsOfMessages doc frontendMessages
  let collectedDiagnostics := stickyDiagnostics ++ snapshotDiagnostics
  -- Each frontend error already has a located diagnostic above. Do not also return an
  -- unlocated copy of the same Message; command-only blockers are added separately below.
  let textHash := currentDocumentTextHash doc
  let some cmdState := Lean.Language.Lean.waitForFinalCmdState? doc.initSnap
    | let (fallbackDiagnostics, blockingEvidenceInferred) :=
        if frontendErrorCount == 0 then
          let hasError := collectedDiagnostics.any (·.severity? == some .error)
          if hasError then
            (collectedDiagnostics.map fun diag =>
              if diag.severity? == some .error then { diag with saveBlocking := true } else diag,
              true)
          else if !diagnosticErrors.isEmpty then
            (collectedDiagnostics ++
              diagnosticErrors.map (fun diag => saveDiagnosticOfInteractive diag (saveBlocking := true)),
              true)
          else
            (collectedDiagnostics, false)
        else
          (collectedDiagnostics, false)
      return ({
        version := doc.meta.version
        textHash
        currentDiagnostics := diagnostics.map currentDiagnosticOfInteractive
        diagnostics := fallbackDiagnostics
        currentWarningCount :=
          if frontendWarningCount == 0 then diagnosticWarnings.size else frontendWarningCount
        saveReady := false
        saveReadyReason := saveReadinessNotElaboratedReason
        saveReadyMessage? := some (saveArtifactsErrorMessage diagnosticErrors commandErrors)
        blockingEvidenceInferred
        : SaveReadinessResult
      }, none, diagnosticErrors, commandErrors)
  let deferredMessage? := deferredCompilationMessage? cmdState
  let saveReady := frontendErrorCount == 0 && deferredMessage?.isNone
  let readiness : SaveReadinessResult := {
    version := doc.meta.version
    textHash
    currentDiagnostics := diagnostics.map currentDiagnosticOfInteractive
    diagnostics := collectedDiagnostics
    currentWarningCount :=
      if frontendWarningCount == 0 then diagnosticWarnings.size else frontendWarningCount
    saveReady := saveReady
    saveReadyReason :=
      if frontendErrorCount != 0 then saveReadinessDocumentErrorsReason
      else if deferredMessage?.isSome then saveReadinessDeferredCompilationReason
      else "ok"
    saveReadyMessage? :=
      if frontendErrorCount != 0 then some (saveArtifactsErrorMessage diagnosticErrors commandErrors)
      else deferredMessage?
    blockingEvidenceInferred := false
    blockingCommandMessages := saveBlockingCommandMessages deferredMessage?.toArray
  }
  pure (readiness, some cmdState, diagnosticErrors, commandErrors)

def saveCurrentArtifacts
    (doc : Lean.Server.FileWorker.EditableDocument)
    (snaps : List Snapshots.Snapshot)
    (p : SaveArtifactsParams) : RequestM SaveArtifactsResult := do
  checkRequestCancelled
  checkExpectedDocument doc p.expectedVersion p.expectedTextHash
  let (readiness, cmdState?, diagnosticErrors, commandErrors) ← collectSaveReadiness doc
  unless readiness.saveReady do
    throw <| RequestError.invalidParams <| readiness.saveReadyMessage?.getD
      (saveArtifactsErrorMessage diagnosticErrors commandErrors)
  let some cmdState := cmdState?
    | throw <| RequestError.invalidParams "document did not elaborate successfully"
  let env := cmdState.env
  let mainModule := env.mainModule
  let oleanFile := mkFilePath p.oleanFile
  let moduleTargets? := p.moduleArtifacts?.map fun paths => ({
    oleanServerFile := mkFilePath paths.oleanServerFile
    oleanPrivateFile := mkFilePath paths.oleanPrivateFile
    irFile := mkFilePath paths.irFile
    irSigFile := mkFilePath paths.irSigFile
  } : ModuleArtifactTargets)
  let ileanFile := mkFilePath p.ileanFile
  let cFile := mkFilePath p.cFile
  let moduleFiles ← moduleArtifactFiles env oleanFile moduleTargets?
  let mut targetFiles := moduleFiles.push ileanFile |>.push cFile
  if let some bcFile := p.bcFile?.map mkFilePath then
    targetFiles := targetFiles.push bcFile
  validateArtifactPaths targetFiles
  let trees := snaps.toArray.map (·.infoTree)
  -- These are isolated private destinations. A failure may leave a partial family; canonical
  -- publication and recovery belong to the broker after this task acknowledges completion.
  writeModuleArtifacts env oleanFile moduleFiles
  ensureParentDir ileanFile
  writeIlean doc.meta doc.initSnap.stx mainModule trees ileanFile
  let cOutput ← (Lean.Compiler.LCNF.emitC mainModule).toIO'
    { fileName := "", fileMap := default }
    { env }
  ensureParentDir cFile
  IO.FS.withFile cFile .write fun handle => do
    handle.putStr cOutput
    handle.flush
  if let some bcFile := p.bcFile?.map mkFilePath then
    ensureParentDir bcFile
    Lean.IR.emitLLVM env mainModule bcFile.toString
  pure {
    written := true
    version := doc.meta.version
    textHash := currentDocumentTextHash doc
  }

def handleSaveArtifacts
    (p : SaveArtifactsParams) :
    RequestM (RequestTask SaveArtifactsCompletion) := do
  try
    let doc ← RequestM.readDoc
    checkExpectedDocument doc p.expectedVersion p.expectedTextHash
    let t := doc.reporter.bindCheap (fun _ => doc.cmdSnaps.waitAll)
    let task ← RequestM.mapTaskCostly t fun (snaps, _) => do
      saveCurrentArtifacts doc snaps p
    -- Map the terminal task outcome, after the module filename adapter has finished its cleanup.
    -- FileWorker may still replace this response with requestCancelled; that bare error does
    -- not acknowledge completion to the broker.
    pure <| task.mapCheap fun
      | .ok result => .ok (.success result)
      | .error error => .ok (.failure error.code error.message)
  catch error =>
    -- Construction has not launched artifact work when readDoc or basis validation rejects.
    pure <| RequestTask.pure (.failure error.code error.message)

def handleSaveReadiness
    (p : SaveReadinessParams) :
    RequestM (RequestTask SaveReadinessResult) := do
  let doc ← RequestM.readDoc
  checkExpectedDocument doc p.expectedVersion p.expectedTextHash
  let t := doc.reporter
  RequestM.mapTaskCostly t fun _ => do
    let (readiness, _, _, _) ← collectSaveReadiness doc
    pure readiness

end Beam.LSP.Save
