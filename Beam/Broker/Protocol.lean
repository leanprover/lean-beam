/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean
import Beam.JsonFields
import Beam.LSP.Todo
import Beam.Workspace.Protocol
import Beam.WorkspaceOutput.Types

open Lean

namespace Beam.Broker

abbrev WorkspaceId := Beam.Workspace.WorkspaceId

/-- Identity of one wrapper-owned daemon generation. -/
structure DaemonIdentity where
  daemonId : String
  configHash : String
  deriving BEq, Repr, FromJson, ToJson

def serverHelloSchemaVersion : Nat :=
  1

/-- Identity greeting emitted by a wrapper daemon before it accepts one request connection. -/
structure ServerHello where
  schemaVersion : Nat
  identity : DaemonIdentity
  deriving Repr, FromJson, ToJson

def ServerHello.current (identity : DaemonIdentity) : ServerHello := {
  schemaVersion := serverHelloSchemaVersion
  identity
}

def ServerHello.decode
    (expectedIdentity : DaemonIdentity)
    (msg : String) : Except String Unit := do
  let json ←
    match Json.parse msg with
    | .ok json => pure json
    | .error err => throw s!"invalid Beam daemon greeting json: {err}"
  let hello ←
    match fromJson? (α := ServerHello) json with
    | .ok hello => pure hello
    | .error err => throw s!"invalid Beam daemon greeting payload: {err}"
  unless hello.schemaVersion == serverHelloSchemaVersion do
    throw s!"unsupported Beam daemon greeting schema {hello.schemaVersion}"
  unless hello.identity == expectedIdentity do
    throw "Beam daemon greeting identity does not match the selected session"

instance : Repr Lsp.DiagnosticSeverity where
  reprPrec severity _ :=
    match severity with
    | .error => "error"
    | .warning => "warning"
    | .information => "information"
    | .hint => "hint"

inductive Op where
  | ensure
  | openDocs
  | cancel
  | updateFile
  | syncFile
  | refreshFile
  | close
  | runAt
  | hover
  | signatureHelp
  | definition
  | references
  | documentSymbols
  | workspaceSymbols
  | codeActionResolve
  | saveOlean
  | goals
  | todo
  | runWith
  | release
  | initWorkspace
  | listWorkspaces
  | dropWorkspace
  | stats
  | shutdown
  deriving Inhabited, BEq, Repr

def Op.all : Array Op := #[
  .ensure, .openDocs, .cancel, .updateFile, .syncFile, .refreshFile, .close, .runAt,
  .hover, .signatureHelp, .definition, .references, .documentSymbols, .workspaceSymbols,
  .codeActionResolve, .saveOlean, .goals, .todo, .runWith, .release, .initWorkspace,
  .listWorkspaces, .dropWorkspace, .stats, .shutdown
]

def Op.key : Op → String
  | .ensure => "ensure"
  | .openDocs => "open_docs"
  | .cancel => "cancel"
  | .updateFile => "update_file"
  | .syncFile => "sync_file"
  | .refreshFile => "refresh_file"
  | .close => "close"
  | .runAt => "run_at"
  | .hover => "hover"
  | .signatureHelp => "signature_help"
  | .definition => "definition"
  | .references => "references"
  | .documentSymbols => "document_symbols"
  | .workspaceSymbols => "workspace_symbols"
  | .codeActionResolve => "code_action_resolve"
  | .saveOlean => "save_olean"
  | .goals => "goals"
  | .todo => "todo"
  | .runWith => "run_with"
  | .release => "release"
  | .initWorkspace => "init_workspace"
  | .listWorkspaces => "list_workspaces"
  | .dropWorkspace => "drop_workspace"
  | .stats => "stats"
  | .shutdown => "shutdown"

instance : ToJson Op where
  toJson op := toJson op.key

instance : FromJson Op where
  fromJson?
    | .str "ensure" => .ok .ensure
    | .str "open_docs" => .ok .openDocs
    | .str "cancel" => .ok .cancel
    | .str "update_file" => .ok .updateFile
    | .str "sync_file" => .ok .syncFile
    | .str "refresh_file" => .ok .refreshFile
    | .str "close" => .ok .close
    | .str "run_at" => .ok .runAt
    | .str "hover" => .ok .hover
    | .str "signature_help" => .ok .signatureHelp
    | .str "definition" => .ok .definition
    | .str "references" => .ok .references
    | .str "document_symbols" => .ok .documentSymbols
    | .str "workspace_symbols" => .ok .workspaceSymbols
    | .str "code_action_resolve" => .ok .codeActionResolve
    | .str "save_olean" => .ok .saveOlean
    | .str "goals" => .ok .goals
    | .str "todo" => .ok .todo
    | .str "run_with" => .ok .runWith
    | .str "release" => .ok .release
    | .str "init_workspace" => .ok .initWorkspace
    | .str "list_workspaces" => .ok .listWorkspaces
    | .str "drop_workspace" => .ok .dropWorkspace
    | .str "stats" => .ok .stats
    | .str "shutdown" => .ok .shutdown
    | j => .error s!"expected Beam daemon op, got {j.compress}"

inductive GoalMode where
  | before
  | after
  deriving Inhabited, BEq, Repr

def GoalMode.key : GoalMode → String
  | .before => "before"
  | .after => "after"

instance : ToJson GoalMode where
  toJson mode := toJson mode.key

instance : FromJson GoalMode where
  fromJson?
    | .str "before" => .ok .before
    | .str "after" => .ok .after
    | j => .error s!"expected goal mode 'before' or 'after', got {j.compress}"

structure Handle where
  workspaceId : WorkspaceId
  epoch : Nat
  session : String
  raw : Json
  deriving Inhabited, ToJson

instance : FromJson Handle where
  fromJson? json := do
    requireOnlyJsonFields "broker handle" #["workspaceId", "epoch", "session", "raw"] json
    pure {
      workspaceId := ← json.getObjValAs? WorkspaceId "workspaceId"
      epoch := ← json.getObjValAs? Nat "epoch"
      session := ← json.getObjValAs? String "session"
      raw := ← json.getObjVal? "raw"
    }

/-- Select which user-facing Lean diagnostic severities a request may display. -/
inductive DiagnosticScope where
  | errors
  | all
  deriving Inhabited, BEq, Repr

def DiagnosticScope.key : DiagnosticScope → String
  | .errors => "errors"
  | .all => "all"

instance : ToJson DiagnosticScope where
  toJson scope := toJson scope.key

instance : FromJson DiagnosticScope where
  fromJson?
    | .str "errors" => .ok .errors
    | .str "all" => .ok .all
    | json => .error s!"expected diagnostic scope 'errors' or 'all', got {json.compress}"

/-!
Broker requests keep routing and correlation in one small envelope. Operation-specific data lives in
`RequestPayload`, so a typed request cannot carry fields owned by another operation. The JSON codec
below deliberately keeps the wire shape flat.
-/

structure RequestFile where
  path : String

structure RequestVersionedFile extends RequestFile where
  version : Nat

structure RequestPosition extends RequestVersionedFile where
  line : Nat
  character : Nat

structure SyncFileRequest extends RequestFile where
  diagnostics? : Option DiagnosticScope := none

structure CloseRequest extends RequestFile where
  diagnostics? : Option DiagnosticScope := none
  saveArtifacts? : Option Bool := none

structure RunAtRequest extends RequestPosition where
  text : String
  storeHandle? : Option Bool := none
  profile? : Option Bool := none

structure ReferencesRequest extends RequestPosition where
  includeDeclaration? : Option Bool := none

structure WorkspaceSymbolsRequest where
  query : String

structure CodeActionResolveRequest extends RequestVersionedFile where
  codeAction : Lsp.CodeAction

structure SaveOleanRequest extends RequestFile where
  diagnostics? : Option DiagnosticScope := none

structure GoalsRequest extends RequestPosition where
  mode? : Option GoalMode := none

structure TodoRequest extends RequestVersionedFile where
  /-- The whole document when omitted. -/
  range? : Option Lsp.Range := none
  kinds? : Option (Array Beam.LSP.Todo.TodoKind) := none

structure RunWithRequest where
  path : String
  text : String
  storeHandle? : Option Bool := none
  linear? : Option Bool := none
  profile? : Option Bool := none
  handle : Handle

structure ReleaseRequest where
  path : String
  handle : Handle

structure InitWorkspaceRequest where
  workspaceMode? : Option Beam.Workspace.InitMode := none
  root : String

/-- The fields owned by exactly one broker operation. -/
inductive RequestPayload where
  | ensure
  | openDocs
  | cancel (cancelRequestId : String)
  | updateFile (request : RequestFile)
  | syncFile (request : SyncFileRequest)
  | refreshFile (request : SyncFileRequest)
  | close (request : CloseRequest)
  | runAt (request : RunAtRequest)
  | hover (request : RequestPosition)
  | signatureHelp (request : RequestPosition)
  | definition (request : RequestPosition)
  | references (request : ReferencesRequest)
  | documentSymbols (request : RequestVersionedFile)
  | workspaceSymbols (request : WorkspaceSymbolsRequest)
  | codeActionResolve (request : CodeActionResolveRequest)
  | saveOlean (request : SaveOleanRequest)
  | goals (request : GoalsRequest)
  | todo (request : TodoRequest)
  | runWith (request : RunWithRequest)
  | release (request : ReleaseRequest)
  | initWorkspace (request : InitWorkspaceRequest)
  | listWorkspaces
  | dropWorkspace
  | stats
  | shutdown

structure Request where
  payload : RequestPayload
  workspaceId? : Option WorkspaceId := none
  clientRequestId? : Option String := none
  daemonCapability? : Option String := none

/-- Every operation that can synchronize or close a document shares its admission boundary. -/
def RequestPayload.documentPath? : RequestPayload → Option String
  | .updateFile r => some r.path
  | .syncFile r => some r.path
  | .refreshFile r => some r.path
  | .close r => some r.path
  | .runAt r => some r.path
  | .hover r => some r.path
  | .signatureHelp r => some r.path
  | .definition r => some r.path
  | .references r => some r.path
  | .documentSymbols r => some r.path
  | .codeActionResolve r => some r.path
  | .saveOlean r => some r.path
  | .goals r => some r.path
  | .todo r => some r.path
  | .runWith r => some r.path
  | .release r => some r.path
  | .ensure | .openDocs | .cancel _ | .workspaceSymbols _ | .initWorkspace _
  | .listWorkspaces | .dropWorkspace | .stats | .shutdown => none

def RequestPayload.op : RequestPayload → Op
  | .ensure => .ensure
  | .openDocs => .openDocs
  | .cancel _ => .cancel
  | .updateFile _ => .updateFile
  | .syncFile _ => .syncFile
  | .refreshFile _ => .refreshFile
  | .close _ => .close
  | .runAt _ => .runAt
  | .hover _ => .hover
  | .signatureHelp _ => .signatureHelp
  | .definition _ => .definition
  | .references _ => .references
  | .documentSymbols _ => .documentSymbols
  | .workspaceSymbols _ => .workspaceSymbols
  | .codeActionResolve _ => .codeActionResolve
  | .saveOlean _ => .saveOlean
  | .goals _ => .goals
  | .todo _ => .todo
  | .runWith _ => .runWith
  | .release _ => .release
  | .initWorkspace _ => .initWorkspace
  | .listWorkspaces => .listWorkspaces
  | .dropWorkspace => .dropWorkspace
  | .stats => .stats
  | .shutdown => .shutdown

def Request.op (request : Request) : Op :=
  request.payload.op

def Request.ensure : Request :=
  { payload := .ensure }

def Request.openDocs : Request :=
  { payload := .openDocs }

def Request.cancel (cancelRequestId : String) : Request :=
  { payload := .cancel cancelRequestId }

def Request.listWorkspaces : Request :=
  { payload := .listWorkspaces }

def Request.dropWorkspace : Request :=
  { payload := .dropWorkspace }

def Request.stats : Request :=
  { payload := .stats }

def Request.shutdown : Request :=
  { payload := .shutdown }

inductive WorkspaceScope where
  | none
  | optional
  | required
  deriving BEq, Repr

/-- Describe whether a broker operation is process-wide or resolves one workspace. -/
def Op.workspaceScope : Op → WorkspaceScope
  | .listWorkspaces | .shutdown => .none
  | .openDocs | .stats => .optional
  | .cancel
  | .ensure | .updateFile | .syncFile | .refreshFile | .close | .runAt | .hover
  | .signatureHelp | .definition | .references | .documentSymbols | .workspaceSymbols
  | .codeActionResolve | .saveOlean | .goals | .todo | .runWith | .release
  | .initWorkspace | .dropWorkspace => .required

/-- Whether an operation participates in active-request tracking and exact cancellation. -/
def Op.tracksActiveRequest : Op → Bool
  | .cancel | .shutdown => false
  | .ensure | .openDocs | .updateFile | .syncFile | .refreshFile | .close | .runAt | .hover
  | .signatureHelp | .definition | .references | .documentSymbols | .workspaceSymbols
  | .codeActionResolve | .saveOlean | .goals | .todo | .runWith | .release | .initWorkspace
  | .listWorkspaces | .dropWorkspace | .stats => true

/-- Whether an operation uses the workspace's Lean session. -/
def Op.usesSession : Op → Bool
  | .ensure | .updateFile | .syncFile | .refreshFile | .close | .runAt | .hover
  | .signatureHelp | .definition | .references | .documentSymbols | .workspaceSymbols
  | .codeActionResolve | .saveOlean | .goals | .todo | .runWith | .release => true
  | .openDocs | .cancel | .initWorkspace | .listWorkspaces | .dropWorkspace | .stats
  | .shutdown => false

private def Op.requestFields (op : Op) : Array String :=
  #["clientRequestId", "daemonCapability"] ++
  (match op.workspaceScope with
  | .none => #[]
  | .optional | .required => #["workspaceId"]) ++
  match op with
  | .ensure | .openDocs | .stats => #[]
  | .cancel => #["cancelRequestId"]
  | .updateFile => #["path"]
  | .syncFile | .refreshFile =>
      #["path", "diagnostics"]
  | .close => #["path", "diagnostics", "saveArtifacts"]
  | .runAt =>
      #["path", "version", "line", "character", "text", "storeHandle", "profile"]
  | .hover | .signatureHelp | .definition =>
      #["path", "version", "line", "character"]
  | .references =>
      #["path", "version", "line", "character", "includeDeclaration"]
  | .documentSymbols => #["path", "version"]
  | .workspaceSymbols => #["query"]
  | .codeActionResolve => #["path", "version", "codeAction"]
  | .saveOlean => #["path", "diagnostics"]
  | .goals => #["path", "version", "line", "character", "mode"]
  | .todo =>
      #["path", "version", "range", "kinds"]
  | .runWith =>
      #["path", "text", "storeHandle", "linear", "profile", "handle"]
  | .release => #["path", "handle"]
  | .initWorkspace =>
      #["workspaceMode", "root"]
  | .dropWorkspace => #[]
  | .listWorkspaces | .shutdown => #[]

private def optionalJsonField [ToJson α] (name : String) : Option α → List (String × Json)
  | some value => [(name, toJson value)]
  | none => []

private def RequestFile.jsonFields (request : RequestFile) : List (String × Json) :=
  [("path", toJson request.path)]

private def RequestVersionedFile.jsonFields
    (request : RequestVersionedFile) : List (String × Json) :=
  request.toRequestFile.jsonFields ++ [("version", toJson request.version)]

private def RequestPosition.jsonFields (request : RequestPosition) : List (String × Json) :=
  request.toRequestVersionedFile.jsonFields ++ [
    ("line", toJson request.line),
    ("character", toJson request.character)
  ]

private def RequestPayload.jsonFields : RequestPayload → List (String × Json)
  | .ensure => []
  | .openDocs => []
  | .cancel cancelRequestId => [("cancelRequestId", toJson cancelRequestId)]
  | .updateFile request => request.jsonFields
  | .syncFile request | .refreshFile request =>
      request.toRequestFile.jsonFields ++
      optionalJsonField "diagnostics" request.diagnostics?
  | .close request =>
      request.toRequestFile.jsonFields ++
      optionalJsonField "diagnostics" request.diagnostics? ++
      optionalJsonField "saveArtifacts" request.saveArtifacts?
  | .runAt request =>
      request.toRequestPosition.jsonFields ++
      [("text", toJson request.text)] ++
      optionalJsonField "storeHandle" request.storeHandle? ++
      optionalJsonField "profile" request.profile?
  | .hover request | .signatureHelp request | .definition request =>
      request.jsonFields
  | .references request =>
      request.toRequestPosition.jsonFields ++
      optionalJsonField "includeDeclaration" request.includeDeclaration?
  | .documentSymbols request => request.jsonFields
  | .workspaceSymbols request =>
      [("query", toJson request.query)]
  | .codeActionResolve request =>
      request.toRequestVersionedFile.jsonFields ++ [("codeAction", toJson request.codeAction)]
  | .saveOlean request =>
      request.toRequestFile.jsonFields ++
      optionalJsonField "diagnostics" request.diagnostics?
  | .goals request =>
      request.toRequestPosition.jsonFields ++
      optionalJsonField "mode" request.mode?
  | .todo request =>
      request.toRequestVersionedFile.jsonFields ++
      optionalJsonField "range" request.range? ++
      optionalJsonField "kinds" request.kinds?
  | .runWith request =>
      [("path", toJson request.path), ("text", toJson request.text)] ++
      optionalJsonField "storeHandle" request.storeHandle? ++
      optionalJsonField "linear" request.linear? ++
      optionalJsonField "profile" request.profile? ++
      [("handle", toJson request.handle)]
  | .release request =>
      [("path", toJson request.path), ("handle", toJson request.handle)]
  | .initWorkspace request =>
      optionalJsonField "workspaceMode" request.workspaceMode? ++
      [("root", toJson request.root)]
  | .stats | .listWorkspaces | .dropWorkspace | .shutdown => []

def Request.handle? (request : Request) : Option Handle :=
  match request.payload with
  | .runWith value => some value.handle
  | .release value => some value.handle
  | _ => none

instance : ToJson Request where
  toJson req := Json.mkObj <|
    [("op", toJson req.op)] ++
    optionalJsonField "workspaceId" req.workspaceId? ++
    optionalJsonField "clientRequestId" req.clientRequestId? ++
    optionalJsonField "daemonCapability" req.daemonCapability? ++
    req.payload.jsonFields

private def requireRequestJsonFields (op : Op) : Json → Except String Unit
  | .obj fields =>
      let allowed := #["op"] ++ op.requestFields
      let unexpected := fields.foldl (init := #[]) fun unexpected field _ =>
        if allowed.contains field then unexpected else unexpected.push field
      unless unexpected.isEmpty do
        throw s!"broker op '{op.key}' accepts no undeclared or unrelated fields: {String.intercalate ", " unexpected.toList}"
  | other => throw s!"broker request must be an object, got {other.compress}"

/-- Validate the few routing invariants that remain in the common request envelope. -/
def Request.validateFields (req : Request) : Except String Unit := do
  if req.op.workspaceScope == .none && req.workspaceId?.isSome then
    throw s!"broker op '{req.op.key}' accepts no unrelated field 'workspaceId'"
  if let some workspaceId := req.workspaceId? then
    if let some handle := req.handle? then
      if workspaceId != handle.workspaceId then
        throw s!"request workspace '{workspaceId}' does not match handle workspace '{handle.workspaceId}'"

private def optionalField? [FromJson α] (j : Json) (field : String) : Except String (Option α) := do
  match j.getObjVal? field with
  | .ok value =>
      match fromJson? value with
      | .ok decoded => pure (some decoded)
      | .error err => throw s!"invalid '{field}': {err}"
  | .error _ =>
      pure none

private def decodeRequestFile
    (j : Json) : Except String RequestFile := do
  pure {
    path := ← requiredField j "path"
  }

private def decodeRequestVersionedFile
    (j : Json) : Except String RequestVersionedFile := do
  let target ← decodeRequestFile j
  pure {
    toRequestFile := target
    version := ← requiredField j "version"
  }

private def decodeRequestPosition
    (j : Json) : Except String RequestPosition := do
  let target ← decodeRequestVersionedFile j
  pure {
    toRequestVersionedFile := target
    line := ← requiredField j "line"
    character := ← requiredField j "character"
  }

instance : FromJson Request where
  fromJson? j := do
    let op ← j.getObjValAs? Op "op"
    requireRequestJsonFields op j
    let payload ←
      match op with
      | .ensure => pure .ensure
      | .openDocs => pure .openDocs
      | .cancel => pure <| .cancel (← requiredField j "cancelRequestId")
      | .updateFile => .updateFile <$> decodeRequestFile j
      | .syncFile | .refreshFile => do
          let target ← decodeRequestFile j
          let request : SyncFileRequest := {
            toRequestFile := target
            diagnostics? := ← optionalField? (α := DiagnosticScope) j "diagnostics"
          }
          pure <| if op == .syncFile then .syncFile request else .refreshFile request
      | .close => do
          let target ← decodeRequestFile j
          pure <| .close {
            toRequestFile := target
            diagnostics? := ← optionalField? (α := DiagnosticScope) j "diagnostics"
            saveArtifacts? := ← optionalField? (α := Bool) j "saveArtifacts"
          }
      | .runAt => do
          let target ← decodeRequestPosition j
          pure <| .runAt {
            toRequestPosition := target
            text := ← requiredField j "text"
            storeHandle? := ← optionalField? (α := Bool) j "storeHandle"
            profile? := ← optionalField? (α := Bool) j "profile"
          }
      | .hover | .signatureHelp | .definition => do
          let target ← decodeRequestPosition j
          pure <|
            if op == .hover then .hover target
            else if op == .signatureHelp then .signatureHelp target
            else .definition target
      | .references => do
          let target ← decodeRequestPosition j
          pure <| .references {
            toRequestPosition := target
            includeDeclaration? := ← optionalField? (α := Bool) j "includeDeclaration"
          }
      | .documentSymbols => .documentSymbols <$> decodeRequestVersionedFile j
      | .workspaceSymbols =>
          pure <| .workspaceSymbols {
            query := ← requiredField j "query"
          }
      | .codeActionResolve => do
          let target ← decodeRequestVersionedFile j
          pure <| .codeActionResolve {
            toRequestVersionedFile := target
            codeAction := ← requiredField j "codeAction"
          }
      | .saveOlean => do
          let target ← decodeRequestFile j
          pure <| .saveOlean {
            toRequestFile := target
            diagnostics? := ← optionalField? (α := DiagnosticScope) j "diagnostics"
          }
      | .goals => do
          let target ← decodeRequestPosition j
          pure <| .goals {
            toRequestPosition := target
            mode? := ← optionalField? (α := GoalMode) j "mode"
          }
      | .todo => do
          let target ← decodeRequestVersionedFile j
          pure <| .todo {
            toRequestVersionedFile := target
            range? := ← optionalField? (α := Lsp.Range) j "range"
            kinds? := ← optionalField? (α := Array Beam.LSP.Todo.TodoKind) j "kinds"
          }
      | .runWith => do
          let handle ← requiredField j "handle"
          pure <| .runWith {
            path := ← requiredField j "path"
            text := ← requiredField j "text"
            storeHandle? := ← optionalField? (α := Bool) j "storeHandle"
            linear? := ← optionalField? (α := Bool) j "linear"
            profile? := ← optionalField? (α := Bool) j "profile"
            handle
          }
      | .release => do
          let handle ← requiredField j "handle"
          pure <| .release {
            path := ← requiredField j "path"
            handle
          }
      | .initWorkspace =>
          pure <| .initWorkspace {
            workspaceMode? := ← optionalField? (α := Beam.Workspace.InitMode) j "workspaceMode"
            root := ← requiredField j "root"
          }
      | .listWorkspaces => pure .listWorkspaces
      | .dropWorkspace => pure .dropWorkspace
      | .stats => pure .stats
      | .shutdown => pure .shutdown
    let request : Request := {
      payload
      workspaceId? := ← optionalField? (α := WorkspaceId) j "workspaceId"
      clientRequestId? := ← optionalField? (α := String) j "clientRequestId"
      daemonCapability? := ← optionalField? (α := String) j "daemonCapability"
    }
    request.validateFields
    pure request

structure Error where
  code : String
  message : String := ""
  data? : Option Json := none
  deriving Inhabited, FromJson, ToJson

structure SyncFileProgress where
  updates : Nat := 0
  done : Bool := true
  /-- Earliest one-based line in Lean's current processing ranges, when any range is active. -/
  rangeStartLine? : Option Nat := none
  /-- One-based upper line bound from Lean's processing ranges; not the source file line count. -/
  rangeEndLine? : Option Nat := none
  deriving Inhabited, FromJson, ToJson, BEq, Repr

namespace SyncFileProgress

def rangeText? (progress : SyncFileProgress) : Option String :=
  match progress.rangeStartLine?, progress.rangeEndLine? with
  | some startLine, some endLine => some s!"range={startLine}..{endLine}"
  | some startLine, none => some s!"rangeStartLine={startLine}"
  | none, some endLine => some s!"rangeEndLine={endLine}"
  | none, none => none

def displayDetails (progress : SyncFileProgress) (includeDoneTrue : Bool := true) : String :=
  let rangePrefix :=
    match progress.rangeText? with
    | some text => text ++ " "
    | none => ""
  let doneSuffix :=
    if progress.done then
      if includeDoneTrue then
        " done=true"
      else
        ""
    else
      " done=false"
  s!"{rangePrefix}updates={progress.updates}{doneSuffix}"

end SyncFileProgress

structure SyncDiagnosticCounts where
  error : Nat := 0
  warning : Nat := 0
  information : Nat := 0
  hint : Nat := 0
  unknown : Nat := 0
  deriving Inhabited, BEq, Repr

def SyncDiagnosticCounts.total (counts : SyncDiagnosticCounts) : Nat :=
  counts.error + counts.warning + counts.information + counts.hint + counts.unknown

instance : ToJson SyncDiagnosticCounts where
  toJson counts := Json.mkObj [
    ("error", toJson counts.error),
    ("warning", toJson counts.warning),
    ("information", toJson counts.information),
    ("hint", toJson counts.hint),
    ("unknown", toJson counts.unknown),
    ("total", toJson counts.total)
  ]

instance : FromJson SyncDiagnosticCounts where
  fromJson? json := do
    requireOnlyJsonFields "sync diagnostic counts"
      #["error", "warning", "information", "hint", "unknown", "total"] json
    let errorCount ← json.getObjValAs? Nat "error"
    let warning ← json.getObjValAs? Nat "warning"
    let information ← json.getObjValAs? Nat "information"
    let hint ← json.getObjValAs? Nat "hint"
    let unknown ← json.getObjValAs? Nat "unknown"
    let total ← json.getObjValAs? Nat "total"
    let severityTotal := errorCount + warning + information + hint + unknown
    unless total == severityTotal do
      throw s!"sync diagnostic count total {total} does not match severity sum {severityTotal}"
    pure {
      error := errorCount
      warning
      information
      hint
      unknown
    }

def diagnosticSeverityName : Option Lsp.DiagnosticSeverity → String
  | some .error => "error"
  | some .warning => "warning"
  | some .information => "information"
  | some .hint => "hint"
  | none => "unknown"

/-- Same-document diagnostic entry used in `diagnostics.items` and completion-blocker payloads. -/
structure SyncDiagnostic where
  range : Lsp.Range
  severity? : Option Lsp.DiagnosticSeverity := none
  message : String
  saveBlocking : Bool := false
  completionBlocking : Bool := false
  /-- True when `message` was clipped to stay within the per-diagnostic or per-call byte budget. -/
  truncated : Bool := false
  deriving Inhabited, BEq, Repr

instance : ToJson SyncDiagnostic where
  toJson diag :=
    Json.mkObj <|
      [("range", toJson diag.range)] ++
      (match diag.severity? with
      | some severity => [("severity", toJson severity)]
      | none => []) ++
      [
        ("message", toJson diag.message),
        ("saveBlocking", toJson diag.saveBlocking),
        ("completionBlocking", toJson diag.completionBlocking)
      ] ++
      (if diag.truncated then [("truncated", toJson true)] else [])

/-- Public CLI/MCP compact JSON encoding of `SyncDiagnostic`, shared by byte budgeting and output projection. -/
def syncDiagnosticPublicJson (diag : SyncDiagnostic) : Json :=
  Json.mkObj <|
    [
      ("range", toJson diag.range),
      ("severity", toJson <| diagnosticSeverityName diag.severity?),
      ("message", toJson diag.message),
      ("save_blocking", toJson diag.saveBlocking),
      ("completion_blocking", toJson diag.completionBlocking)
    ] ++
    (if diag.truncated then [("truncated", toJson true)] else [])

instance : FromJson SyncDiagnostic where
  fromJson? json := do
    requireOnlyJsonFields "sync diagnostic"
      #["range", "severity", "message", "saveBlocking", "completionBlocking", "truncated"] json
    let range ← json.getObjValAs? Lsp.Range "range"
    let severity? ← optionalField? (α := Lsp.DiagnosticSeverity) json "severity"
    let message ← json.getObjValAs? String "message"
    let saveBlocking? ← optionalField? (α := Bool) json "saveBlocking"
    let completionBlocking? ← optionalField? (α := Bool) json "completionBlocking"
    let truncated? ← optionalField? (α := Bool) json "truncated"
    pure {
      range
      severity?
      message
      saveBlocking := saveBlocking?.getD false
      completionBlocking := completionBlocking?.getD false
      truncated := truncated?.getD false
    }

structure SyncBlockingCommandMessage where
  message : String
  saveBlocking : Bool := true
  completionBlocking : Bool := false
  deriving Inhabited, ToJson, BEq, Repr

instance : FromJson SyncBlockingCommandMessage where
  fromJson? json := do
    requireOnlyJsonFields "sync blocking message"
      #["message", "saveBlocking", "completionBlocking"] json
    let message ← json.getObjValAs? String "message"
    let saveBlocking? ← optionalField? (α := Bool) json "saveBlocking"
    let completionBlocking? ← optionalField? (α := Bool) json "completionBlocking"
    pure {
      message
      saveBlocking := saveBlocking?.getD true
      completionBlocking := completionBlocking?.getD false
    }

structure SyncResultReadiness where
  saveReady : Bool := true
  reason : String := "ok"
  /-- Number of save-blocking errors, including command messages that have no diagnostic. -/
  blockingErrorCount : Nat := 0
  /-- True only when Lean denied readiness without identifying specific blockers and Beam inferred
  fallback evidence from error diagnostics. -/
  blockingEvidenceInferred : Bool := false
  blockingMessages : Array SyncBlockingCommandMessage := #[]
  deriving Inhabited, BEq, Repr

instance : ToJson SyncResultReadiness where
  toJson readiness :=
    Json.mkObj <|
      [
        ("saveReady", toJson readiness.saveReady),
        ("reason", toJson readiness.reason),
        ("blockingErrorCount", toJson readiness.blockingErrorCount)
      ] ++
      (if readiness.blockingEvidenceInferred then
        [("blockingEvidenceInferred", toJson true)]
      else []) ++
      [("blockingMessages", toJson readiness.blockingMessages)]

instance : FromJson SyncResultReadiness where
  fromJson? json := do
    requireOnlyJsonFields "sync readiness"
      #["saveReady", "reason", "blockingErrorCount", "blockingEvidenceInferred", "blockingMessages"]
      json
    let saveReady ← json.getObjValAs? Bool "saveReady"
    let reason ← json.getObjValAs? String "reason"
    let blockingErrorCount ← json.getObjValAs? Nat "blockingErrorCount"
    let blockingEvidenceInferred? ← optionalField? (α := Bool) json "blockingEvidenceInferred"
    let blockingMessages ←
      json.getObjValAs? (Array SyncBlockingCommandMessage) "blockingMessages"
    pure {
      saveReady
      reason
      blockingErrorCount
      blockingEvidenceInferred := blockingEvidenceInferred?.getD false
      blockingMessages
    }

structure StreamDiagnostic where
  path : String
  uri : String
  version? : Option Int := none
  severity? : Option Lsp.DiagnosticSeverity := none
  range : Lsp.Range
  message : String
  saveBlocking? : Option Bool := none
  completionBlocking : Bool := false
  deriving Inhabited, ToJson

instance : FromJson StreamDiagnostic where
  fromJson? json := do
    requireOnlyJsonFields "stream diagnostic"
      #[
        "path", "uri", "version", "severity", "range", "message", "saveBlocking",
        "completionBlocking"
      ] json
    let path ← json.getObjValAs? String "path"
    let uri ← json.getObjValAs? String "uri"
    let version? ← optionalField? (α := Int) json "version"
    let severity? ← optionalField? (α := Lsp.DiagnosticSeverity) json "severity"
    let range ← json.getObjValAs? Lsp.Range "range"
    let message ← json.getObjValAs? String "message"
    let saveBlocking? ← optionalField? (α := Bool) json "saveBlocking"
    let completionBlocking? ← optionalField? (α := Bool) json "completionBlocking"
    pure {
      path
      uri
      version?
      severity?
      range
      message
      saveBlocking?
      completionBlocking := completionBlocking?.getD false
    }

structure SyncResultDiagnostics where
  counts : SyncDiagnosticCounts := {}
  items : Array SyncDiagnostic := #[]
  /-- Count of selected diagnostics omitted to keep `diagnostics.items` within its byte budget
  (or omitted under MCP save-receipt stdout backpressure). -/
  omitted : Nat := 0
  deriving Inhabited, BEq, Repr

instance : ToJson SyncResultDiagnostics where
  toJson diagnostics :=
    Json.mkObj <|
      [
        ("counts", toJson diagnostics.counts),
        ("items", toJson diagnostics.items)
      ] ++
      (if diagnostics.omitted > 0 then [("omitted", toJson diagnostics.omitted)] else [])

instance : FromJson SyncResultDiagnostics where
  fromJson? json := do
    requireOnlyJsonFields "sync diagnostics" #["counts", "items", "omitted"] json
    let counts ← json.getObjValAs? SyncDiagnosticCounts "counts"
    let items ← json.getObjValAs? (Array SyncDiagnostic) "items"
    let omitted? ← optionalField? (α := Nat) json "omitted"
    pure { counts, items, omitted := omitted?.getD 0 }

structure SyncFileResult where
  path : String
  version : Nat
  diagnostics : SyncResultDiagnostics := {}
  readiness : SyncResultReadiness := {}
  deriving Inhabited

structure UpdateFileResult where
  version : Nat
  changed : Bool := false
  deriving Inhabited, FromJson, ToJson, BEq, Repr

structure CancelResult where
  /-- Whether a matching active request was marked for cancellation.
  This acknowledgement does not establish execution or cleanup settlement;
  see the [soft cancellation contract](../../docs/STATUS.md#soft-cancellation). -/
  cancelled : Bool
  deriving FromJson, ToJson

structure CodeActionResolveResult where
  version : Nat
  codeAction : Lsp.CodeAction
  deriving FromJson, ToJson

instance : ToJson SyncFileResult where
  toJson result :=
    Json.mkObj <|
      [
        ("path", toJson result.path),
        ("version", toJson result.version),
        ("diagnostics", toJson result.diagnostics),
        ("readiness", toJson result.readiness)
      ]

instance : FromJson SyncFileResult where
  fromJson? json := do
    requireOnlyJsonFields "sync result" #["path", "version", "diagnostics", "readiness"] json
    let path ← json.getObjValAs? String "path"
    let version ← json.getObjValAs? Nat "version"
    let diagnostics ← json.getObjValAs? SyncResultDiagnostics "diagnostics"
    let readiness ← json.getObjValAs? SyncResultReadiness "readiness"
    pure {
      path
      version
      diagnostics
      readiness
    }

/-- Stable broker result for a successfully published Lean checkpoint. -/
structure SaveOleanResult where
  module : String
  sourceHash : String
  olean : String
  ilean : String
  c : String
  trace : String
  oleanServer? : Option String := none
  oleanPrivate? : Option String := none
  ir? : Option String := none
  irSig? : Option String := none
  bc? : Option String := none
  sync : SyncFileResult
  deriving Inhabited

def SaveOleanResult.path (result : SaveOleanResult) : String :=
  result.sync.path

def SaveOleanResult.version (result : SaveOleanResult) : Nat :=
  result.sync.version

instance : ToJson SaveOleanResult where
  toJson result :=
    Json.mkObj <|
      [
        ("path", toJson result.path),
        ("module", toJson result.module),
        ("version", toJson result.version),
        ("sourceHash", toJson result.sourceHash),
        ("olean", toJson result.olean),
        ("ilean", toJson result.ilean),
        ("c", toJson result.c),
        ("trace", toJson result.trace)
      ] ++
      (match result.oleanServer? with
      | some path => [("oleanServer", toJson path)]
      | none => []) ++
      (match result.oleanPrivate? with
      | some path => [("oleanPrivate", toJson path)]
      | none => []) ++
      (match result.ir? with
      | some path => [("ir", toJson path)]
      | none => []) ++
      (match result.irSig? with
      | some path => [("irSig", toJson path)]
      | none => []) ++
      (match result.bc? with
      | some path => [("bc", toJson path)]
      | none => []) ++
      [("sync", toJson result.sync)]

instance : FromJson SaveOleanResult where
  fromJson? json := do
    requireOnlyJsonFields "save result" #[
      "path", "module", "version", "sourceHash", "olean", "ilean", "c", "trace",
      "oleanServer", "oleanPrivate", "ir", "irSig", "bc", "sync"
    ] json
    let path ← json.getObjValAs? String "path"
    let module ← json.getObjValAs? String "module"
    let version ← json.getObjValAs? Nat "version"
    let sourceHash ← json.getObjValAs? String "sourceHash"
    let olean ← json.getObjValAs? String "olean"
    let ilean ← json.getObjValAs? String "ilean"
    let c ← json.getObjValAs? String "c"
    let trace ← json.getObjValAs? String "trace"
    let oleanServer? ← optionalField? (α := String) json "oleanServer"
    let oleanPrivate? ← optionalField? (α := String) json "oleanPrivate"
    let ir? ← optionalField? (α := String) json "ir"
    let irSig? ← optionalField? (α := String) json "irSig"
    let bc? ← optionalField? (α := String) json "bc"
    let sync ← json.getObjValAs? SyncFileResult "sync"
    unless path == sync.path do
      throw s!"save result path '{path}' does not match sync path '{sync.path}'"
    unless version == sync.version do
      throw s!"save result version {version} does not match sync version {sync.version}"
    pure {
      module
      sourceHash
      olean
      ilean
      c
      trace
      oleanServer?
      oleanPrivate?
      ir?
      irSig?
      bc?
      sync
    }

/-- Stable broker result for an artifact save followed by closing the mirrored document. -/
structure CloseSaveResult where
  saved : SaveOleanResult
  deriving Inhabited

def CloseSaveResult.closed (_ : CloseSaveResult) : Bool :=
  true

instance : ToJson CloseSaveResult where
  toJson result := Json.mkObj [
    ("closed", toJson result.closed),
    ("saved", toJson result.saved)
  ]

instance : FromJson CloseSaveResult where
  fromJson? json := do
    requireOnlyJsonFields "close-save result" #["closed", "saved"] json
    let closed ← json.getObjValAs? Bool "closed"
    let saved ← json.getObjValAs? SaveOleanResult "saved"
    unless closed do
      throw "close-save result requires 'closed' to be true"
    pure { saved }

/-- A committed checkpoint whose requested close was refused because the document changed. -/
structure SaveFinalizationStaleData where
  saved : SaveOleanResult
  currentVersion? : Option Nat := none

instance : ToJson SaveFinalizationStaleData where
  toJson data := Json.mkObj <|
    [("reason", toJson "savedDocumentChanged"), ("closed", toJson false),
     ("saved", toJson data.saved)] ++ optionalJsonField "currentVersion" data.currentVersion?

/-- Retain committed evidence and arbitrary original data without duplicating the outer error. -/
structure SaveFinalizationFailureData where
  saved : SaveOleanResult
  originalData? : Option Json := none
  deriving ToJson

/-- A broker failure together with observations collected before the request failed. -/
structure ResponseFailure where
  error : Error
  fileProgress? : Option SyncFileProgress := none
  deriving Inhabited

/-- A successful broker payload or a typed broker failure. -/
inductive Response where
  | successResult (result : Json) (fileProgress? : Option SyncFileProgress)
  | errorResult (failure : ResponseFailure)
  deriving Inhabited

def Response.ok : Response → Bool
  | .successResult .. => true
  | .errorResult .. => false

def Response.result? : Response → Option Json
  | .successResult result .. => some result
  | .errorResult .. => none

def Response.error? : Response → Option Error
  | .successResult .. => none
  | .errorResult failure => some failure.error

def Response.fileProgress? : Response → Option SyncFileProgress
  | .successResult _ fileProgress? => fileProgress?
  | .errorResult failure => failure.fileProgress?

instance : ToJson Response where
  toJson resp :=
    let payloadFields :=
      match resp with
      | .successResult result _ => [("ok", toJson true), ("result", result)]
      | .errorResult failure => [("ok", toJson false), ("error", toJson failure.error)]
    Json.mkObj <| payloadFields ++
      (match resp.fileProgress? with
      | some progress => [("fileProgress", toJson progress)]
      | none => [])

instance : FromJson Response where
  fromJson? j := do
    requireOnlyJsonFields "Beam daemon response"
      #["ok", "result", "error", "fileProgress"] j
    let result? ← optionalField? (α := Json) j "result"
    let error? ← optionalField? (α := Error) j "error"
    let fileProgress? ← optionalField? (α := SyncFileProgress) j "fileProgress"
    let ok ← j.getObjValAs? Bool "ok"
    if ok then
      match result?, error? with
      | some result, none => pure <| .successResult result fileProgress?
      | _, some _ => throw "invalid Beam daemon response: ok=true must not include 'error'"
      | none, none => throw "invalid Beam daemon response: ok=true must include 'result'"
    else
      match result?, error? with
      | none, some error => pure <| .errorResult { error, fileProgress? }
      | some _, _ => throw "invalid Beam daemon response: ok=false must not include 'result'"
      | none, none => throw "invalid Beam daemon response: ok=false must include 'error'"

def syncBarrierIncompleteCode : String :=
  "syncBarrierIncomplete"

def saveTraceStaleCode : String :=
  "saveTraceStale"

def saveImportsChangedCode : String :=
  "saveImportsChanged"

def saveUnsupportedSetupCode : String :=
  "saveUnsupportedSetup"

def saveTargetNotModuleCode : String :=
  "saveTargetNotModule"

instance : ToJson Beam.WorkspaceOutput.Source where
  toJson
    | .stdout => toJson "stdout"
    | .stderr => toJson "stderr"

instance : FromJson Beam.WorkspaceOutput.Source where
  fromJson?
    | .str "stdout" => .ok .stdout
    | .str "stderr" => .ok .stderr
    | _ => .error "workspace output source must be stdout or stderr"

instance : ToJson Beam.WorkspaceOutput.Chunk where
  toJson chunk := Json.mkObj [
    ("source", toJson chunk.source), ("text", toJson chunk.text),
    ("omittedBefore", toJson chunk.omittedBefore)]

instance : FromJson Beam.WorkspaceOutput.Chunk where
  fromJson? json := do
    requireOnlyJsonFields "workspace output" #["source", "text", "omittedBefore"] json
    let source ← requiredField json "source"
    let text : String ← requiredField json "text"
    let omittedBefore ← requiredField json "omittedBefore"
    unless !text.isEmpty && text.utf8ByteSize ≤ Beam.WorkspaceOutput.chunkLimit do
      throw "workspace output text must contain 1 to 8192 UTF-8 bytes"
    return { source, text, omittedBefore }

private inductive StreamKind where
  | response
  | fileProgress
  | diagnostic
  | workspaceOutput

private def StreamKind.key : StreamKind → String
  | .response => "response"
  | .fileProgress => "fileProgress"
  | .diagnostic => "diagnostic"
  | .workspaceOutput => "workspaceOutput"

private instance : ToJson StreamKind where
  toJson kind := toJson kind.key

private instance : FromJson StreamKind where
  fromJson?
    | .str "response" => .ok .response
    | .str "fileProgress" => .ok .fileProgress
    | .str "diagnostic" => .ok .diagnostic
    | .str "workspaceOutput" => .ok .workspaceOutput
    | j => .error s!"expected Beam daemon stream kind, got {j.compress}"

/-- One decoded broker stream event with exactly the payload selected by its wire `kind`. -/
inductive StreamMessage where
  | response (clientRequestId? : Option String) (response : Response)
  | fileProgress (clientRequestId? : Option String) (progress : SyncFileProgress)
  | diagnostic (clientRequestId? : Option String) (diagnostic : StreamDiagnostic)
  | workspaceOutput (clientRequestId? : Option String) (chunk : Beam.WorkspaceOutput.Chunk)
  deriving Inhabited

def StreamMessage.clientRequestId? : StreamMessage → Option String
  | .response clientRequestId? _
  | .fileProgress clientRequestId? _
  | .diagnostic clientRequestId? _
  | .workspaceOutput clientRequestId? _ => clientRequestId?

instance : ToJson StreamMessage where
  toJson
    | .response clientRequestId? resp =>
        Json.mkObj <| [
          ("kind", toJson StreamKind.response),
          ("payload", toJson resp)
        ] ++ optionalJsonField "clientRequestId" clientRequestId?
    | .fileProgress clientRequestId? progress =>
        Json.mkObj <| [
          ("kind", toJson StreamKind.fileProgress),
          ("payload", toJson progress)
        ] ++ optionalJsonField "clientRequestId" clientRequestId?
    | .diagnostic clientRequestId? streamDiagnostic =>
        Json.mkObj <| [
          ("kind", toJson StreamKind.diagnostic),
          ("payload", toJson streamDiagnostic)
        ] ++ optionalJsonField "clientRequestId" clientRequestId?

    | .workspaceOutput clientRequestId? chunk =>
        Json.mkObj <| [
          ("kind", toJson StreamKind.workspaceOutput),
          ("payload", toJson chunk)
        ] ++ optionalJsonField "clientRequestId" clientRequestId?

private def decodeStreamPayload [FromJson α]
    (kind : StreamKind)
    (payload : Json) : Except String α :=
  (fromJson? payload).mapError fun err =>
    s!"invalid Beam {kind.key} stream payload: {err}"

instance : FromJson StreamMessage where
  fromJson? json := do
    requireOnlyJsonFields "Beam stream message"
      #["kind", "payload", "clientRequestId"] json
    let kind ← json.getObjValAs? StreamKind "kind"
    let payload ← json.getObjVal? "payload"
    let clientRequestId? ← optionalField? (α := String) json "clientRequestId"
    match kind with
    | .response =>
        pure <| .response clientRequestId? (← decodeStreamPayload kind payload)
    | .fileProgress =>
        pure <| .fileProgress clientRequestId? (← decodeStreamPayload kind payload)
    | .diagnostic =>
        pure <| .diagnostic clientRequestId? (← decodeStreamPayload kind payload)
    | .workspaceOutput =>
        pure <| .workspaceOutput clientRequestId? (← decodeStreamPayload kind payload)

def Response.success (result : Json) : Response :=
  .successResult result none

def ResponseFailure.toResponse (failure : ResponseFailure) : Response :=
  .errorResult failure

def Response.withFileProgress
    (resp : Response)
    (fileProgress : SyncFileProgress) : Response :=
  match resp with
  | .successResult result _ =>
      .successResult result (some fileProgress)
  | .errorResult failure =>
      .errorResult { failure with fileProgress? := some fileProgress }

def Response.withOptionalFileProgress
    (resp : Response)
    (fileProgress? : Option SyncFileProgress) : Response :=
  match fileProgress? with
  | some fileProgress => resp.withFileProgress fileProgress
  | none => resp

def ResponseFailure.withOptionalFileProgress
    (failure : ResponseFailure)
    (fileProgress? : Option SyncFileProgress) : ResponseFailure :=
  match fileProgress? with
  | some fileProgress => { failure with fileProgress? := some fileProgress }
  | none => failure

def Request.resolvedWorkspaceId? (req : Request) : Option WorkspaceId :=
  match req.handle?, req.workspaceId? with
  | some handle, _ => some handle.workspaceId
  | none, some workspaceId => some workspaceId
  | none, none => none

def Request.requireWorkspaceId (req : Request) : Except String WorkspaceId := do
  let some workspaceId := req.resolvedWorkspaceId?
    | throw "workspaceId is required"
  unless Beam.Workspace.validWorkspaceId workspaceId do
    throw "workspaceId must be non-empty"
  pure workspaceId

end Beam.Broker
