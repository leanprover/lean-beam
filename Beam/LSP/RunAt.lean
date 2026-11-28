/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean.Server.FileWorker.RequestHandling
import Lean.Server.Requests
import Beam.LSP.Lib.Goal
import Beam.LSP.Lib.Placeholder
import Beam.LSP.Lib.Request
import Beam.LSP.RunAt.Profile
import Beam.LSP.RunAt.Handles

open Lean
open Lean.Elab
open Lean.Server
open Lean.Server.RequestM
open Beam.LSP.Lib

/-
The speculative execution request family.

This module owns the public `$/lean/runAt` method plus the related handle continuation methods
`$/lean/runWith` and `$/lean/releaseHandle`.

Execution invariants (a probe is the Lean text supplied by the current request):

- The document position selects a semantic starting state. Tactic probes parse and elaborate
  relative to `text` alone; command probes parse and elaborate `text` after a normalized shadow
  prefix of the preceding document (and any prior command-handle steps) so parser offsets,
  `fileMap`, and `cmdPos` agree while preserving the document's module header for file-level
  linters such as `linter.style.header`. Both use the parser's `<runAt>` file name.
- Every execution installs fresh source context and cancellation, including `runWith` from a
  handle created with different text. These are updates to derived state; elaboration must not
  mutate the real document or another request's state.
- Artifact collection follows Lean's reset boundaries: `elabCommandTopLevel` resets command
  messages, while tactic messages and traces require before/after deltas. Child command snapshot
  diagnostics are collected once, then their tasks are removed from stored continuation state.

Suggestion range, continuation failure/reuse, and document isolation regressions live in
`BeamTest.LSP.Requests.RunAt.SuggestionTest`; see `docs/TESTING.md` for their assertions.
-/
namespace Beam.LSP.RunAt

/--
JSON-RPC method name for the standalone `runAt` request.

This is the only public entry point. Backend selection remains internal:

- placeholder execution at an unfilled `sorry`, `_`, or `?x` term
- proof/tactic execution when a proof basis can be recovered at the given position
- command execution otherwise
-/
def method : String := "$/lean/runAt"

/-- JSON-RPC method name for follow-up execution from a stored handle. -/
def runWithMethod : String := "$/lean/runWith"

/-- JSON-RPC method name for explicit follow-up handle release. -/
def releaseHandleMethod : String := "$/lean/releaseHandle"

/--
Public request payload for `$/lean/runAt`.

Current request semantics:

- the request is identified by versioned `textDocument`, `position`, and `text`
- `textDocument.version` is required and must match the current open document version
- callers do not choose command vs tactic mode
- command-mode `text` is one Lean command, not a top-level command sequence
- proof-mode `text` is one tactic block
- at an unfilled placeholder (a `sorry`, `_`, or `?x` term that the command left open), proof-mode
  `text` runs against a goal with the placeholder's expected type and local context, like the
  tactics of a `by ...` block there
- a successful probe checks the text against its goal only: it does not elaborate the rest of the
  enclosing declaration or run Lean's termination checking, so text that uses the declaration being
  proved can succeed although the same edit fails
- `position` uses Lean/LSP `Position` semantics against the matching document version
- proof execution uses Lean's cursor-selected before/after tactic state; the tactic's start
  selects its before-state, while positions inside it may select its after-state
- positions outside the document are invalid request parameters
- request-level failures are reported as transport errors rather than as `Result`
-/
structure Params where
  textDocument : Lean.Lsp.VersionedTextDocumentIdentifier
  position : Lean.Lsp.Position
  text : String
  profile? : Option Bool := none
  storeHandle? : Option Bool := none
  deriving FromJson, ToJson

instance : Lean.Lsp.FileSource Params where
  fileSource p := p.textDocument.uri

/-- Request payload for `$/lean/runWith`. -/
structure RunWithParams where
  textDocument : Lean.Lsp.TextDocumentIdentifier
  handle : Handle
  text : String
  profile? : Option Bool := none
  storeHandle? : Option Bool := none
  linear? : Option Bool := none
  deriving FromJson, ToJson

instance : Lean.Lsp.FileSource RunWithParams where
  fileSource p := p.textDocument.uri

/-- Request payload for `$/lean/releaseHandle`. -/
structure ReleaseHandleParams where
  textDocument : Lean.Lsp.TextDocumentIdentifier
  handle : Handle
  deriving FromJson, ToJson

instance : Lean.Lsp.FileSource ReleaseHandleParams where
  fileSource p := p.textDocument.uri

/-- A user-visible message emitted by isolated execution. -/
structure Message where
  severity : Lean.MessageSeverity
  text : String
  deriving FromJson, ToJson

/--
Typed success payload for `$/lean/runAt`.

Current frozen response semantics:

- request-level failures are not encoded here; they are transport errors
- `success = true` iff execution completes without any error-severity messages
- semantic Lean failures stay in this payload through `messages`
- command-mode proof-body diagnostics from the probed theorem are part of execution
- command-mode top-level command sequences fail here with a `runAtSupportsOneCommandOnly` message
- no backend tag is exposed in the public payload
- no extra status enum is exposed beyond `success`
- `handle?` is present only when requested and execution produced reusable follow-up state
- `profile?` is present only when explicitly requested and execution reached Lean elaboration
- `proofState?` is present only for proof-oriented execution
- proof goals are structured into target, hypotheses, and optional case name
- solved proof states use `proofState.goals = #[]`
- `traces` stays as a plain array; empty traces are represented as `#[]`
- positions outside the document produce transport `invalidParams`
- in-document positions with no usable command/proof snapshot may also produce transport `invalidParams`
- in-document whitespace/comment positions may still resolve to a nearby execution basis
- editing a document while a request is pending may produce transport `contentModified`
- stale pending requests may produce transport `contentModified`
- explicit cancellation may produce transport `requestCancelled`
- cancellation is cooperative inside isolated execution; prompt `requestCancelled` depends on inner
  elaboration polling Lean interruption
-/
structure Result where
  success : Bool := true
  messages : Array Message := #[]
  traces : Array String := #[]
  profile? : Option Profile.Result := none
  handle? : Option Handle := none
  proofState? : Option ProofState := none
  deriving FromJson, ToJson

def mkMessage (severity : MessageSeverity) (text : String) : Message :=
  { severity, text }

def trimOutput (text : String) : String :=
  text.trimAscii.toString

def outputMessage? (output : String) : Option Message :=
  let output := trimOutput output
  if output.isEmpty then none else some <| mkMessage .information output

def errorResult (message : String) (proofState? : Option ProofState := none) : Result :=
  {
    success := false
    messages := #[mkMessage .error message]
    proofState?
  }

def messagesToProtocol (messages : List Lean.Message) : IO (Array Message) := do
  messages.toArray.filter (! ·.isSilent) |>.mapM fun message => do
    return mkMessage message.severity (← message.data.toString)

def tracesToStrings (traces : List TraceElem) : IO (Array String) := do
  traces.toArray.mapM fun trace => do
    return (← trace.msg.toString)

structure ExecutionArtifacts where
  messages : Array Message
  traces : Array String
  hasErrors : Bool

def mkExecutionArtifacts
    (output : String)
    (messages : List Lean.Message)
    (traces : List TraceElem) : RequestM ExecutionArtifacts := do
  let mut protocolMessages ← messagesToProtocol messages
  if let some outputMessage := outputMessage? output then
    protocolMessages := protocolMessages.push outputMessage
  let protocolTraces ← tracesToStrings traces
  return {
    messages := protocolMessages
    traces := protocolTraces
    -- Match MessageLog.hasErrors and SnapshotTree.runAndReport: silence affects presentation,
    -- not failure. Use the final log, after enclosing commands have consumed or downgraded
    -- expected errors (for example, #guard_msgs and Verso documentation examples).
    hasErrors := messages.any (fun message => message.severity == .error)
  }

def mkExecutionResult
    (error? : Option String)
    (artifacts : ExecutionArtifacts)
    (proofState? : Option ProofState := none) : Result :=
  let failed := error?.isSome || artifacts.hasErrors
  let messages :=
    if failed && !artifacts.messages.any (fun message => message.severity == .error) then
      artifacts.messages.push <| mkMessage .error <|
        error?.getD "elaboration failed without visible diagnostics"
    else
      artifacts.messages
  { success := !failed, messages, traces := artifacts.traces, proofState? }

def withInnerCancelToken (k : IO.CancelToken → RequestM α) : RequestM α := do
  let rc ← readThe RequestContext
  let innerCancelTk ← IO.CancelToken.new
  let finished ← IO.Promise.new
  let finishedTask : ServerTask Bool :=
    finished.resultD () |>.asServerTask |>.mapCheap (fun _ => false)
  let cancelTasks :=
    rc.cancelTk.cancellationTasks.map (·.mapCheap (fun _ => true)) ++ [finishedTask]
  discard <| ServerTask.BaseIO.asTask do
    if ← ServerTask.waitAny cancelTasks then
      innerCancelTk.set
  try
    k innerCancelTk
  finally
    finished.resolve ()

/--
Run using the saved command state. `stx` must have been parsed from `fileMap`'s source with file
name `<runAt>`; `fallbackCmdPos` is the start offset of the speculative command inside that source.
-/
def runCommandElabMWithCancel
    (snap : Snapshots.Snapshot)
    (stx : Syntax)
    (fileMap : FileMap)
    (fallbackCmdPos : String.Pos.Raw)
    (cancelTk? : Option IO.CancelToken)
    (c : Elab.Command.CommandElabM α) : EIO Exception α := do
  let ctx : Command.Context := {
    cmdPos := stx.getPos? |>.getD fallbackCmdPos
    fileName := "<runAt>"
    fileMap
    snap? := none
    cancelTk?
  }
  c.run ctx |>.run' snap.cmdState

def noSnapshotFoundMessage (position : Lean.Lsp.Position) : String :=
  s!"position {position} is inside the document, but Lean has no command or tactic snapshot there; try a position inside a command or proof body, not a standalone comment, blank line, or declaration header"

def withRunAtSnapAtPos
    (position : Lean.Lsp.Position)
    (f : Snapshots.Snapshot → RequestM α) : RequestM (RequestTask α) := do
  let doc ← RequestM.readDoc
  let pos := doc.meta.text.lspPosToUtf8Pos position
  RequestM.withWaitFindSnap doc (fun snap => snap.endPos >= pos)
    (notFoundX := throw <| RequestError.invalidParams (noSnapshotFoundMessage position))
    (x := f)

private partial def finishedHeaderLevelNamesAt (snap : Language.DynamicSnapshot)
    (text : FileMap) (pos : String.Pos.Raw) : BaseIO (Option (List Name)) := do
  if let some defs := snap.toTyped? Elab.DefsParsedSnapshot then
    for defn in defs.defs do
      let some (some header) ← defn.headerProcessedSnap.get? | continue
      let some range := header.bodyStx.getRangeWithTrailing? | continue
      if text.rangeContainsHoverPos range pos (includeStop := true) then
        return some header.view.levelNames
  -- Commands such as `set_option ... in` are macro wrappers around the declaration.
  if let some expanded := snap.toTyped? Elab.Command.MacroExpandedSnapshot then
    for child in expanded.next do
      let some value ← child.get? | continue
      if let some levels ← finishedHeaderLevelNamesAt value text pos then
        return some levels
  return none

private def withProofScopeAtPos (position : Lean.Lsp.Position)
    (f : List Name → RequestM α) : RequestM (RequestTask α) := do
  let doc ← RequestM.readDoc
  let pos := doc.meta.text.lspPosToUtf8Pos position
  RequestM.bindTaskCostly
    (findParsedCommandAt doc pos) fun
    | none => throw <| RequestError.invalidParams (noSnapshotFoundMessage position)
    | some parsed => do
      let some commandStart := parsed.stx.getPos?
        | throw <| RequestError.invalidParams (noSnapshotFoundMessage position)
      let headerLevels ← do
        -- Read only finished header snapshots. A goal can be available while its body is still
        -- running, and explicit universe binders need not occur in the goal or local types.
        let some dynamicSnap ← parsed.elabSnap.elabSnap.get? | pure []
        let levels? ← finishedHeaderLevelNamesAt dynamicSnap doc.meta.text pos
        pure (levels?.getD [])
      -- The preceding parser state ends at this command's start. Its universe scope is
      -- available already; waiting for the containing command would block behind later tactics.
      RequestM.withWaitFindSnap doc (fun snap => snap.endPos >= commandStart)
        (notFoundX := throw <| RequestError.invalidParams (noSnapshotFoundMessage position))
        (x := fun snap => f (headerLevels ++ snap.cmdState.scopes.head!.levelNames))

def maybeAttachHandle
    (result : Result)
    (storeHandle : Bool)
    (state? : Option StoredHandleState) : RequestM Result := do
  if !storeHandle || !result.success then
    return result
  let some state := state?
    | return result
  return { result with handle? := some (← mintHandle state result.profile?.isSome) }

def runAtSupportsOneCommandOnlyCode : String :=
  "runAtSupportsOneCommandOnly"

private structure ParsedCommandInput where
  stx : Syntax
  fileMap : FileMap
  shadowSource : String
  offset : String.Pos.Raw
  normalizedText : String

private inductive CommandParseResult where
  | ok (parsed : ParsedCommandInput)
  | extraInput (err : String)
  | error (err : String)

/-- Ensure a non-empty command shadow prefix ends in `\n` so the probed command starts at column 0.
Do not re-normalize line endings here: `String.crlfToLf` is not idempotent on `\r\r\n`, so the file
worker's map and retained handle prefixes are kept verbatim and only incoming probe text is
normalized once. -/
private def ensureShadowPrefixNewline (prefixText : String) : String :=
  if prefixText.isEmpty || prefixText.endsWith "\n" then
    prefixText
  else
    prefixText ++ "\n"

private def commandShadowPrefixForDoc (doc : FileWorker.EditableDocument)
    (snap : Snapshots.Snapshot) : String :=
  -- `doc.meta.text.source` is the file worker's exact parser source that `snap.endPos` indexes.
  let source := doc.meta.text.source
  let endPos : String.Pos.Raw := ⟨min snap.endPos.byteIdx source.utf8ByteSize⟩
  ensureShadowPrefixNewline (String.Pos.Raw.extract source 0 endPos)

private def renderShadowParseErrors (normalizedText : String) (offset : String.Pos.Raw)
    (s : Parser.ParserState) : String := Id.run do
  let fileMap := normalizedText.toFileMap
  let mut errStr := ""
  for (pos, _stk, err) in s.allErrors do
    if !errStr.isEmpty then
      errStr := errStr ++ "\n"
    let relPos : String.Pos.Raw :=
      if pos.byteIdx >= offset.byteIdx then ⟨pos.byteIdx - offset.byteIdx⟩ else 0
    errStr := errStr ++ Lean.mkErrorStringWithPos "<runAt>" (fileMap.toPosition relPos) (toString err)
  return errStr

private def parseOneCommandText (env : Environment) (shadowPrefix text : String) :
    CommandParseResult :=
  let prefixText := ensureShadowPrefixNewline shadowPrefix
  let normalizedText := text.crlfToLf
  let combined := prefixText ++ normalizedText
  let offset : String.Pos.Raw := prefixText.rawEndPos
  let p := Parser.andthenFn Parser.whitespace (Parser.categoryParserFnImpl `command)
  let ictx := Parser.mkInputContext combined "<runAt>" (normalizeLineEndings := false)
  let initState := { Parser.mkParserState combined with pos := offset }
  let s := p.run ictx { env, options := {} } (Parser.getTokenTable env) initState
  if !s.allErrors.isEmpty then
    .error (renderShadowParseErrors normalizedText offset s)
  else if !ictx.atEnd s.pos then
    .extraInput (renderShadowParseErrors normalizedText offset (s.mkError "end of input"))
  else
    .ok {
      stx := s.stxStack.back
      fileMap := ictx.fileMap
      shadowSource := ictx.inputString
      offset
      normalizedText
    }

/--
Parse tactic probe text as the body of a `by` block. `tacticSeq` saves the position of the first
tactic, so a following line at that column starts a new tactic instead of continuing the previous
tactic's arguments; a bare `tactic` category parse has no saved position and would read
`funext a b⏎simp` as `funext a b simp`.
-/
private def parseTacticSeqText (env : Environment) (text : String) : Except String Syntax :=
  let ictx := Parser.mkInputContext text "<runAt>"
  let pmctx : Parser.ParserModuleContext := { env, options := {} }
  let tokens := Parser.getTokenTable env
  let leading := Parser.whitespace.run ictx pmctx tokens (Parser.mkParserState text)
  -- `tacticSeq` tries `{ ... }` first, so blank text would otherwise report "expected '{'".
  if leading.allErrors.isEmpty && ictx.atEnd leading.pos then
    .error ((leading.mkEOIError ["tactic"]).toErrorMsg ictx)
  else
  let s := Parser.Tactic.tacticSeq.fn.run ictx pmctx tokens leading
  if !s.allErrors.isEmpty then
    .error (s.toErrorMsg ictx)
  else if ictx.atEnd s.pos then
    .ok s.stxStack.back
  else
    .error ((s.mkError "end of input").toErrorMsg ictx)

private def oneCommandOnlyResult (err : String) : Result :=
  errorResult
    s!"{runAtSupportsOneCommandOnlyCode}: command-mode runAt accepts exactly one Lean command, not a top-level command sequence. Use a stored handle continuation for explicit speculative sequencing, or write the sequence to the file and sync it. Original parse error: {err}"

private def profileGuardMsgsError : RequestError :=
  RequestError.invalidParams
    "Profiling #guard_msgs is unsupported: Lean's profiler changes trace-to-message conversion and can change the assertion's verdict. Run this command without profiling from the document or an unprofiled handle."

/-- Inspect the elaborators that actually ran, including commands generated by macros. Quoted
syntax and strings that merely mention `#guard_msgs` are not executed assertions. -/
private def ranGuardMsgs (state : Command.State) : Bool :=
  state.infoState.trees.any fun tree =>
    (tree.findInfo? fun
      | .ofCommandInfo info => info.elaborator == ``Elab.Tactic.GuardMsgs.elabGuardMsgs
      | _ => false).isSome

-- With `Elab.async`, `elabCommandTopLevel` may return before nested work has produced its
-- diagnostics. Top-level theorem commands use this path for proof-body elaboration, so these
-- snapshot messages are part of the command-mode `runAt` result even though unrelated full-file
-- diagnostics remain out of scope.
private def collectSnapshotTaskArtifacts
    (tasks : Array (Language.SnapshotTask Language.SnapshotTree))
    (profile : Bool := false) :
    BaseIO (List Lean.Message × List TraceElem × Array TraceState) := do
  if tasks.isEmpty then
    return ([], [], #[])
  let tree := Language.SnapshotTree.mk { diagnostics := .empty } tasks
  let waitTask ← tree.waitAll
  -- Force every child snapshot before reading the tree; otherwise theorem proof failures can be
  -- hidden behind unfinished async tasks.
  let _ := waitTask.get
  let snapshots := tree.getAll
  let messages := snapshots.foldl (init := []) fun acc snapshot =>
    acc ++ snapshot.diagnostics.msgLog.toList
  let traces := if profile then [] else snapshots.foldl (init := []) fun acc snapshot =>
    acc ++ snapshot.traces.traces.toList
  let profileStates := if profile then snapshots.map (·.traces) else #[]
  return (messages, traces, profileStates)

def runCommandText (snap : Snapshots.Snapshot) (shadowPrefix text : String)
    (profile : Bool := false) :
    RequestM (Result × Option StoredHandleState) := do
  checkRequestCancelled
  withInnerCancelToken fun innerCancelTk => do
    let parsed ←
      match parseOneCommandText snap.env shadowPrefix text with
      | .ok parsed => pure parsed
      | .extraInput err => return (oneCommandOnlyResult err, none)
      | .error err => return (errorResult err, none)
    if profile && parsed.stx.isOfKind ``Lean.guardMsgsCmd then
      throw profileGuardMsgsError
    let startNs ← if profile then IO.monoNanosNow else pure 0
    let (output, response) ← IO.FS.withIsolatedStreams do
      EIO.toBaseIO do
        runCommandElabMWithCancel snap parsed.stx parsed.fileMap parsed.offset (some innerCancelTk) do
          -- The incoming snapshot can carry already-accounted-for async work from the saved file.
          -- A speculative command result should include only tasks spawned by this command.
          modify fun state => { state with snapshotTasks := #[] }
          if profile then
            let tid ← IO.getTID
            modify fun state => { state with
              traceState := { tid }
              scopes := state.scopes.map fun scope =>
                { scope with opts := Profile.options scope.opts }
            }
          let initialTraceCount := (← getTraces).size
          let mut interrupt? : Option Exception := none
          let error? ← try
            Elab.Command.elabCommandTopLevel parsed.stx
            pure none
          catch ex =>
            if ex.isInterrupt && !profile then
              throw ex
            if ex.isInterrupt then
              interrupt? := some ex
              pure none
            else
              pure (some (← ex.toMessageData.toString))
          let state ← get
          -- Lean resets command messages in `elabCommandTopLevel`, including for continuations.
          -- Traces accumulate instead, so only they use the incoming count here.
          let messages := state.messages.toList
          let traces ← if profile then pure [] else
            pure <| (← getTraces).toList.drop initialTraceCount
          let (snapshotMessages, snapshotTraces, profileStates) ←
            collectSnapshotTaskArtifacts state.snapshotTasks profile
          if let some ex := interrupt? then
            throw ex
          let profile? ← if profile then do
              let stopNs ← IO.monoNanosNow
              pure <| some (← Profile.collectWithLabels
                (Elab.Command.liftCoreM Core.checkInterrupted) startNs stopNs
                (#[state.traceState] ++ profileStates) parsed.normalizedText
                (shadow? := some (parsed.shadowSource, parsed.offset))
                (submittedByteSize := text.utf8ByteSize))
            else pure none
          let state := if profile then { state with
              scopes := Profile.restoreScopes snap.cmdState.scopes state.scopes
              traceState := snap.cmdState.traceState
            } else state
          return (
            error?,
            messages ++ snapshotMessages,
            traces ++ snapshotTraces,
            -- Completed snapshot tasks have been folded into the result. Do not leak them into a
            -- stored command handle, where a later `runWith` would report them again.
            { state with snapshotTasks := #[] }, profile?)
    let (error?, newMessages, newTraces, newState, profile?) ←
      match response with
      | .ok response => pure response
      | .error ex =>
          checkRequestCancelled
          throw <| RequestError.internalError (← ex.toMessageData.toString)
    -- A wrapper or macro can invoke #guard_msgs after parsing. Do not misreport an assertion
    -- changed by instrumentation as an ordinary Lean verdict. The command has already run;
    -- as with any probe, external effects are not rolled back.
    if profile && ranGuardMsgs newState then
      checkRequestCancelled
      throw profileGuardMsgsError
    let artifacts ← mkExecutionArtifacts output newMessages newTraces
    checkRequestCancelled
    let result := { mkExecutionResult error? artifacts with profile? }
    let nextHandle? :=
      if result.success then
        some <| StoredHandleState.command { snap with cmdState := newState }
          (ensureShadowPrefixNewline parsed.shadowSource)
      else
        none
    return (result, nextHandle?)

def proofStateOfSnapshot (snapshot : ProofSnapshot) : RequestM ProofState := do
  let (proofState, _) ← snapshot.runMetaM <| proofStateOfGoalList snapshot.tacticState.goals
  return proofState

private inductive TacticSnapshotDisposition where
  | keepAdvanced
  | restoreInitial

private def TacticSnapshotDisposition.proofState
    (disposition : TacticSnapshotDisposition)
    (initialProofState : ProofState)
    (advancedSnapshot : ProofSnapshot) : RequestM ProofState := do
  match disposition with
  | .keepAdvanced =>
      proofStateOfSnapshot advancedSnapshot
  | .restoreInitial =>
      pure initialProofState

private def TacticSnapshotDisposition.nextHandleState?
    (disposition : TacticSnapshotDisposition)
    (result : Result)
    (advancedSnapshot : ProofSnapshot) : Option StoredHandleState :=
  match disposition with
  | .keepAdvanced =>
      if result.success then
        some <| StoredHandleState.proof advancedSnapshot
      else
        none
  | .restoreInitial =>
      none

private structure TacticExecutionOutcome where
  disposition : TacticSnapshotDisposition
  error? : Option String
  messages : List Lean.Message
  traces : List TraceElem
  profileMessages : List Lean.Message := []
  profileStates : Array TraceState := #[]

private def collectNewTacticArtifacts
    (initialMsgCount : Nat)
    (initialTraceCount : Nat)
    (profile : Bool := false) : Elab.Tactic.TacticM (List Lean.Message × List TraceElem) := do
  let messages := (← Core.getMessageLog).toList.drop initialMsgCount
  let traces ← if profile then pure [] else pure <| (← getTraces).toList.drop initialTraceCount
  pure (messages, traces)

private def classifyTacticException
    (ex : Exception) : Elab.Tactic.TacticM String := do
  if ex.isInterrupt then
    throw ex
  match ex with
  | .internal id _ =>
      if !isAbortExceptionId id then
        throw ex
      -- Lean's elaboration-abort exceptions include failed term elaboration inside `run_tac`.
      -- Always retain the failure. Result construction prefers visible diagnostics over this
      -- fallback; hidden errors must not turn an aborted request into a successful result.
      pure "tactic aborted without visible diagnostics"
  | _ =>
      ex.toMessageData.toString

def runTacticText (snapshot : ProofSnapshot) (initialProofState : ProofState) (text : String)
    (profile : Bool := false) :
    RequestM (Result × Option StoredHandleState) := do
  checkRequestCancelled
  withInnerCancelToken fun innerCancelTk => do
    let snapshot := snapshot.withCancelToken (some innerCancelTk)
    -- InfoTree reconstruction supplies an empty map; a handle may instead retain an older probe's.
    -- Replace either with this execution's parser input before interpreting its syntax offsets.
    let snapshot := { snapshot with coreContext := {
      snapshot.coreContext with fileName := "<runAt>", fileMap := text.toFileMap } }
    let stx ←
      match parseTacticSeqText snapshot.coreState.env text with
      | .ok stx => pure stx
      | .error err => return (errorResult err (some initialProofState), none)
    let originalSnapshot := snapshot
    let snapshot ← if profile then do
        let tid ← IO.getTID
        let (profileContext, snapshot) ← snapshot.runCoreM <|
          withOptions Profile.options (read : CoreM Core.Context)
        pure { snapshot with
          coreContext := profileContext
          coreState := { snapshot.coreState with traceState := { tid }, snapshotTasks := #[] }
        }
      else pure snapshot
    let startNs ← if profile then IO.monoNanosNow else pure 0
    let (output, (outcome, proofSnapshot')) ←
      try
        IO.FS.withIsolatedStreams do
          let run : IO (TacticExecutionOutcome × ProofSnapshot) := snapshot.runTacticM do
            let saved ← Elab.Tactic.saveState
            let initialMsgCount := (← Core.getMessageLog).toList.length
            let initialTraceCount := (← getTraces).size
            -- At the outer probe boundary, resource limits are semantic failures too. Lean's
            -- runtime-aware catch retains diagnostics and propagates interrupts; explicitly
            -- restore the failed proof state rather than backtracking its messages.
            tryCatchRuntimeEx
              (do
                let initialGoals ← Elab.Tactic.getGoals
                Elab.Tactic.evalTactic stx
                Elab.Term.synthesizeSyntheticMVarsNoPostponing
                -- Lean lifts local recursive definitions and checks their termination when
                -- finalizing the enclosing declaration. A standalone tactic probe has no such
                -- finalization step, so it must not report these pending definitions as solved.
                unless (← Elab.Term.getLetRecsToLift).isEmpty do
                  throwError "Local recursive declarations are not supported in runAt tactics. Add the declaration to the document and sync before probing."
                -- While a declaration elaborates, Lean exposes it to its own body as an auxiliary
                -- local, and finalization checks every use for termination. A probe has no such
                -- step, so a use proves nothing about the edit; report it instead of success.
                let declName? ← Elab.Term.getDeclName?
                for goal in initialGoals do
                  let lctx := (← goal.getDecl).lctx
                  let value ← instantiateMVars (mkMVar goal)
                  let selfRef? := value.find? fun e =>
                    (e.isFVar && (lctx.find? e.fvarId!).any (·.isAuxDecl)) ||
                      (e.isConst && declName? == some e.constName!)
                  if let some ref := selfRef? then
                    let name := if ref.isFVar then (lctx.get! ref.fvarId!).userName else ref.constName!
                    throwError "This probe refers to `{name}`, the declaration it is inside. runAt cannot check termination for that reference, so its result does not show whether the edit elaborates. Make the edit and sync to check it."
                let (messages, traces) ← collectNewTacticArtifacts initialMsgCount initialTraceCount profile
                let (profileMessages, profileStates) ← if profile then do
                    let state ← getThe Core.State
                    let (messages, _, states) ← collectSnapshotTaskArtifacts state.snapshotTasks true
                    pure (messages, #[state.traceState] ++ states)
                  else pure ([], #[])
                return {
                  disposition := .keepAdvanced
                  error? := none
                  messages, traces, profileMessages, profileStates
                })
              (fun ex => do
                let (messages, traces) ← collectNewTacticArtifacts initialMsgCount initialTraceCount profile
                -- Settle snapshots still registered at this boundary before restoring failure
                -- state. Tasks already removed by tactic backtracking are not reachable here.
                let (profileMessages, profileStates) ← if profile then do
                    let state ← getThe Core.State
                    let (messages, _, states) ← collectSnapshotTaskArtifacts state.snapshotTasks true
                    pure (messages, #[state.traceState] ++ states)
                  else pure ([], #[])
                let error ← classifyTacticException ex
                saved.restore (restoreInfo := true)
                return {
                  disposition := .restoreInitial
                  error? := some error
                  messages, traces, profileMessages, profileStates
                })
          run
      catch ex =>
        checkRequestCancelled
        throw ex
    let (profile?, proofSnapshot') ← if profile then do
        let stopNs ← IO.monoNanosNow
        let result ← Profile.collectWithLabels checkRequestCancelled
          startNs stopNs outcome.profileStates text
        -- Restore the visible source, option, trace, and task context. Lean may retain profiling
        -- options in deferred declaration contexts inside the environment; handle continuations
        -- therefore remain profiled. The profile itself keeps only bounded value data.
        let restored := { proofSnapshot' with
          coreContext := originalSnapshot.coreContext
          coreState := { proofSnapshot'.coreState with
            traceState := originalSnapshot.coreState.traceState
            snapshotTasks := originalSnapshot.coreState.snapshotTasks
          }
        }
        pure (some result, restored)
      else pure (none, proofSnapshot')
    let artifacts ← mkExecutionArtifacts output (outcome.messages ++ outcome.profileMessages)
      (if profile then [] else outcome.traces)
    checkRequestCancelled
    let proofState ← outcome.disposition.proofState initialProofState proofSnapshot'
    let result := { mkExecutionResult outcome.error? artifacts (proofState? := some proofState) with profile? }
    let nextHandle? := outcome.disposition.nextHandleState? result proofSnapshot'
    return (result, nextHandle?)

/--
Run tactics in place of a placeholder. The placeholder becomes a fresh goal with its expected type
and local context, so the text works like the tactics of a `by ...` block there: `exact t` supplies
a term, and goals the tactics leave open remain for a stored handle.
-/
def runPlaceholderText (placeholder : Placeholder) (text : String) (levelNames : List Name)
    (profile : Bool := false) :
    RequestM (Result × Option StoredHandleState) := do
  let proofSnapshot ← ProofSnapshot.createWith placeholder.ctx
    (do pure [← placeholder.mkGoal]) (levelNames := levelNames)
  runTacticText proofSnapshot (← proofStateOfSnapshot proofSnapshot) text profile

def runTacticAtBasis (basis : GoalsAtResult) (text : String) (levelNames : List Name)
    (profile : Bool := false) :
    RequestM (Result × Option StoredHandleState) := do
  let ctxInfo := mkBasisCtxInfo basis
  let initialProofState ← basisProofState basis
  let proofSnapshot ← ProofSnapshot.create ctxInfo (basisGoals basis) (levelNames := levelNames)
  runTacticText proofSnapshot initialProofState text profile

def handleRunAt (p : Params) : RequestM (RequestTask Result) := do
  requireDocumentVersion p.textDocument
  syncHandleStoreForCurrentDoc
  validatePosition p.position
  checkRequestCancelled
  let storeHandle := p.storeHandle?.getD false
  -- A placeholder is more specific than the tactic that contains it.
  let placeholderTask ← findPlaceholderAt p.position
  RequestM.bindRequestTaskCostly placeholderTask <| fun
    | some placeholder =>
        withProofScopeAtPos p.position fun levelNames => do
          checkRequestCancelled
          let (result, state?) ← runPlaceholderText placeholder p.text levelNames (p.profile?.getD false)
          maybeAttachHandle result storeHandle state?
    | none => do
      let proofTask ← findProofBasisAt p.position
      RequestM.bindRequestTaskCostly proofTask <| fun
        | some basis =>
            withProofScopeAtPos p.position fun levelNames => do
              checkRequestCancelled
              let (result, state?) ← runTacticAtBasis basis p.text levelNames (p.profile?.getD false)
              maybeAttachHandle result storeHandle state?
        | none =>
            withRunAtSnapAtPos p.position fun snap => do
              checkRequestCancelled
              let doc ← RequestM.readDoc
              let shadowPrefix := commandShadowPrefixForDoc doc snap
              let (result, state?) ← runCommandText snap shadowPrefix p.text (p.profile?.getD false)
              maybeAttachHandle result storeHandle state?

def handleRunWith (p : RunWithParams) : RequestM (RequestTask Result) := do
  syncHandleStoreForCurrentDoc
  checkRequestCancelled
  withStoredHandle p.handle (p.linear?.getD false) (p.profile?.getD false) fun stored => do
    RequestM.asTask do
      checkRequestCancelled
      let (result, state?) ←
        match stored.state with
        | .command snapshot shadowPrefix =>
            runCommandText snapshot shadowPrefix p.text (p.profile?.getD false)
        | .proof snapshot =>
            let initialProofState ← proofStateOfSnapshot snapshot
            runTacticText snapshot initialProofState p.text (p.profile?.getD false)
      maybeAttachHandle result (p.storeHandle?.getD false) state?

def handleReleaseHandle (p : ReleaseHandleParams) : RequestM (RequestTask Json) := do
  syncHandleStoreForCurrentDoc
  releaseStoredHandle p.handle
  return RequestTask.pure Json.null

end Beam.LSP.RunAt
