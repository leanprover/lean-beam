/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean
import Beam.Broker.DocumentState
import Beam.Broker.Protocol
import Beam.Broker.SyncSaveSupport

open Lean
open Lean.Lsp

namespace Beam.Broker

/-- Default compact public JSON byte budget for `diagnostics.items` across `sync`, `refresh`,
`save`, and `close_save` (including failed-save `error.data.sync`). -/
def syncMaxDiagnosticBytes : Nat :=
  16 * 1024

/-- Default JSON-encoded byte budget (including enclosing quotes) for a single diagnostic's
`message` string so one verbose error or trace dump cannot starve sibling diagnostics. -/
def syncMaxDiagnosticMessageBytes : Nat :=
  2 * 1024

private def visibleDiagnosticCounts (diagnostics : Array SyncReadinessDiagnostic) : SyncDiagnosticCounts :=
  diagnostics.foldl (init := {}) fun counts entry =>
    if entry.silent then
      counts
    else
      match entry.diagnostic.severity? with
      | some .error => { counts with error := counts.error + 1 }
      | some .warning => { counts with warning := counts.warning + 1 }
      | some .information => { counts with information := counts.information + 1 }
      | some .hint => { counts with hint := counts.hint + 1 }
      | none => { counts with unknown := counts.unknown + 1 }

/-- Select unified diagnostics for `diagnostics.items`, excluding Lake setup-file progress lines
from final results while retaining every blocker (including silent save-blocking errors) as
eligible highest-priority entries. -/
private def selectSyncDiagnosticItems
    (scope : DiagnosticScope)
    (diagnostics : Array SyncReadinessDiagnostic) : Array SyncDiagnostic :=
  diagnostics.filterMap fun entry =>
    let diag := entry.diagnostic
    if diag.saveBlocking || diag.completionBlocking then
      some diag
    else if entry.silent || isLakeSetupFileProgressSyncDiagnostic diag then
      none
    else if scope == .all || diag.severity? == some .error then
      some diag
    else
      none

/-- Four priority tiers when packing `diagnostics.items` under budget:
0: blockers (`completionBlocking` or `saveBlocking`),
1: non-blocking errors,
2: warnings,
3: information / hint / unknown. -/
private def syncDiagnosticPriority (diag : SyncDiagnostic) : Nat :=
  if diag.completionBlocking || diag.saveBlocking then 0
  else if diag.severity? == some .error then 1
  else if diag.severity? == some .warning then 2
  else 3

/-- Derive ASCII JSON-escape widths once from Lean's serializer, matching `StdioOutput`. -/
private def asciiJsonStringBytes : Array Nat :=
  (Array.range 128).map fun code =>
    (Json.str (String.singleton (Char.ofNat code))).compress.utf8ByteSize - 2

private def charJsonContentBytes (ch : Char) : Nat :=
  if ch.toNat < 128 then asciiJsonStringBytes[ch.toNat]!
  else if ch.toNat < 2048 then 2
  else if ch.toNat < 65536 then 3
  else 4

private def stringJsonContentBytes (text : String) : Nat := Id.run do
  let mut bytes := 0
  for ch in text do
    bytes := bytes + charJsonContentBytes ch
  return bytes

/-- O(`maxJsonBytes`) check whether `Json.str text` fits within `maxJsonBytes` (including quotes). -/
private def fitsJsonStringBytes (text : String) (maxJsonBytes : Nat) : Bool := Id.run do
  if maxJsonBytes < 2 then return false
  let innerLimit := maxJsonBytes - 2
  let mut used := 0
  for ch in text do
    used := used + charJsonContentBytes ch
    if used > innerLimit then return false
  return true

/-- O(`budget`) prefix extraction at UTF-8 scalar boundaries. -/
private def takeJsonPrefix (s : String) (budget : Nat) : String := Id.run do
  let mut pos : s.Pos := s.startPos
  let mut used := 0
  while true do
    let some ch := pos.get? | break
    let w := charJsonContentBytes ch
    if used + w > budget then break
    let some nextPos := pos.next? | break
    used := used + w
    pos := nextPos
  return String.extract s.startPos pos

/-- O(`budget`) suffix extraction walking backward from `s.endPos` via `Pos.prev?`. -/
private def takeJsonSuffix (s : String) (budget : Nat) : String := Id.run do
  let mut pos : s.Pos := s.endPos
  let mut used := 0
  while true do
    let some prevPos := pos.prev? | break
    let some ch := prevPos.get? | break
    let w := charJsonContentBytes ch
    if used + w > budget then break
    used := used + w
    pos := prevPos
  return String.extract pos s.endPos

private def headTailMarker : String := "\n… [truncated] …\n"
private def headOnlyMarker : String := "\n… [truncated]"
private def headTailMarkerBytes : Nat := stringJsonContentBytes headTailMarker
private def headOnlyMarkerBytes : Nat := stringJsonContentBytes headOnlyMarker

/-- Clip `message` so `(Json.str out).compress.utf8ByteSize <= maxJsonBytes`.
Uses a 70/30 head+tail split when budget allows so both opening error headers (`type mismatch`,
`unsolved goals`) and closing goal targets (`⊢ ...`) survive; falls back to head-only for small
preview budgets, and returns `none` when even quotes + marker cannot fit. -/
def truncateMessageToJsonBytes (maxJsonBytes : Nat) (message : String) :
    Option (String × Bool) :=
  if fitsJsonStringBytes message maxJsonBytes then
    some (message, false)
  else if maxJsonBytes < 2 then
    none
  else
    let innerBudget := maxJsonBytes - 2
    if innerBudget >= headTailMarkerBytes + 128 then
      let avail := innerBudget - headTailMarkerBytes
      let headBudget := (avail * 7) / 10
      let tailBudget := avail - headBudget
      let head := takeJsonPrefix message headBudget
      let tail := takeJsonSuffix message tailBudget
      some (head ++ headTailMarker ++ tail, true)
    else if innerBudget >= headOnlyMarkerBytes then
      let head := takeJsonPrefix message (innerBudget - headOnlyMarkerBytes)
      some (head ++ headOnlyMarker, true)
    else
      none

private def syncDiagnosticPublicBytes (item : SyncDiagnostic) : Nat :=
  (syncDiagnosticPublicJson item).compress.utf8ByteSize

private def capSingleMessage (maxMessageBytes? : Option Nat) (item : SyncDiagnostic) :
    Option SyncDiagnostic :=
  match maxMessageBytes? with
  | none => some item
  | some maxMessageBytes =>
      match truncateMessageToJsonBytes maxMessageBytes item.message with
      | some (message, wasTruncated) =>
          some { item with message, truncated := item.truncated || wasTruncated }
      | none => none

/-- Fit an individually oversized top-priority blocker directly from its original unclipped message
into `[item]` within `maxItemsBytes`. Returns `none` if even the bracketed skeleton + marker
cannot fit. -/
private def fitOversizedBlocker (maxItemsBytes : Nat) (original : SyncDiagnostic) :
    Option SyncDiagnostic :=
  let skeleton := { original with message := "", truncated := true }
  -- `syncDiagnosticPublicBytes skeleton` includes the empty `""` (2 bytes) for `message`.
  -- Array brackets `[` `]` add 2 bytes; we recover the 2 quote bytes into `msgJsonBudget`.
  let nonMessageBytes := syncDiagnosticPublicBytes skeleton + 2 - 2
  if maxItemsBytes <= nonMessageBytes then
    none
  else
    let msgJsonBudget := maxItemsBytes - nonMessageBytes
    match truncateMessageToJsonBytes msgJsonBudget original.message with
    | some (message, wasTruncated) =>
        let candidate : SyncDiagnostic := {
          original with
          message
          truncated := original.truncated || wasTruncated
        }
        if syncDiagnosticPublicBytes candidate + 2 <= maxItemsBytes then
          some candidate
        else
          none
    | none => none

private def applyDiagnosticBounds
    (maxItemsBytes? : Option Nat)
    (maxMessageBytes? : Option Nat)
    (originals : Array SyncDiagnostic) : Array SyncDiagnostic × Nat := Id.run do
  -- First apply per-item message truncation, retaining original messages alongside for small-cap
  -- blocker preview without double truncation, and measuring each public item's byte size once.
  let mut prepared : Array (Nat × SyncDiagnostic × SyncDiagnostic × Nat) := #[]
  for i in [:originals.size] do
    let orig := originals[i]!
    if let some capped := capSingleMessage maxMessageBytes? orig then
      prepared := prepared.push (i, orig, capped, syncDiagnosticPublicBytes capped)
  let droppedByMessageCap := originals.size - prepared.size
  match maxItemsBytes? with
  | none =>
      return (prepared.map (fun (_, _, capped, _) => capped), droppedByMessageCap)
  | some maxBytes =>
      if prepared.isEmpty then
        return (#[], droppedByMessageCap)
      let mut totalBytes := 2
      for k in [:prepared.size] do
        let (_, _, _, itemBytes) := prepared[k]!
        totalBytes := totalBytes + (if k > 0 then 1 else 0) + itemBytes
      if totalBytes <= maxBytes then
        return (prepared.map (fun (_, _, capped, _) => capped), droppedByMessageCap)
      -- Prioritize blockers > errors > warnings > info/hint, breaking ties by producer index.
      let prioritized := prepared.qsort fun (i, _, a, _) (j, _, b, _) =>
        let pa := syncDiagnosticPriority a
        let pb := syncDiagnosticPriority b
        if pa != pb then pa < pb else i < j
      -- Never let a lower-priority item displace an individually oversized top-priority blocker
      -- when a located preview of that blocker can fit within `maxBytes`. If even the blocker's
      -- skeleton + truncation marker cannot fit, fall through so smaller fitting candidates can
      -- still be packed (and budgets < 2 naturally produce `#[]`).
      if let some (_, origFirst, cappedFirst, firstBytes) := prioritized[0]? then
        if (cappedFirst.saveBlocking || cappedFirst.completionBlocking) &&
            firstBytes + 2 > maxBytes then
          if let some preview := fitOversizedBlocker maxBytes origFirst then
            return (#[preview], originals.size - 1)
      let mut keptIndexed : Array (Nat × SyncDiagnostic) := #[]
      let mut usedBytes := 2
      for (idx, _, item, itemBytes) in prioritized do
        let sepBytes := if keptIndexed.isEmpty then 0 else 1
        if usedBytes + sepBytes + itemBytes <= maxBytes then
          keptIndexed := keptIndexed.push (idx, item)
          usedBytes := usedBytes + sepBytes + itemBytes
      let kept := (keptIndexed.qsort fun (i, _) (j, _) => i < j).map (·.2)
      return (kept, originals.size - kept.size)

/--
Compute `blockingErrorCount` from save-blocking evidence, falling back to diagnostic errors only
when a non-ready verdict did not provide evidence.
-/
private def blockingErrorCount
    (readiness : SyncSaveReadiness) : Nat :=
  if readiness.saveReady then
    0
  else
    let diagnosticCount :=
      readiness.diagnostics.foldl (init := 0) fun count entry =>
        if entry.diagnostic.saveBlocking then count + 1 else count
    let commandCount :=
      readiness.blockingCommandMessages.foldl (init := 0) fun count message =>
        if message.saveBlocking then count + 1 else count
    if diagnosticCount > 0 then
      diagnosticCount
    else if commandCount > 0 then
      commandCount
    else
      syncErrorCount readiness.currentDiagnostics

def syncResultReadiness
    (readiness : SyncSaveReadiness) : SyncResultReadiness :=
  {
    saveReady := readiness.saveReady
    reason := readiness.saveReadyReason
    blockingErrorCount := blockingErrorCount readiness
    blockingEvidenceInferred := readiness.blockingEvidenceInferred
    blockingMessages := readiness.blockingCommandMessages
  }

def mkSyncFileResult
    (path : String)
    (version : Nat)
    (diagnosticsScope : DiagnosticScope := .errors)
    (readiness : SyncSaveReadiness)
    (maxItemsBytes? : Option Nat := some syncMaxDiagnosticBytes)
    (maxMessageBytes? : Option Nat := some syncMaxDiagnosticMessageBytes) : SyncFileResult :=
  let readiness := normalizeSyncSaveReadiness readiness
  let selected := selectSyncDiagnosticItems diagnosticsScope readiness.diagnostics
  let (items, omitted) := applyDiagnosticBounds maxItemsBytes? maxMessageBytes? selected
  {
    path
    version
    diagnostics := {
      counts := visibleDiagnosticCounts readiness.diagnostics
      items
      omitted
    }
    readiness := syncResultReadiness readiness
  }

private def normalizeLexicalPath (path : System.FilePath) : System.FilePath :=
  let normalized := path.normalize
  let components := normalized.components
  match components with
  | [] => normalized
  | "" :: tail =>
      -- POSIX absolute path (`/a/b` -> `["", "a", "b"]`, `/` -> `["", ""]`).
      let stack := tail.foldl (init := ([] : List String)) fun acc seg =>
        if seg == "." || seg.isEmpty then
          acc
        else if seg == ".." then
          acc.dropLast
        else
          acc ++ [seg]
      if stack.isEmpty then
        System.mkFilePath ["", ""]
      else
        System.mkFilePath ("" :: stack)
  | head :: tail =>
      let isDriveRoot := head.endsWith ":" || head.endsWith "\\" || head.endsWith "/"
      let initStack : List String := if isDriveRoot then [head] else []
      let rest := if isDriveRoot then tail else components
      let stack := rest.foldl (init := initStack) fun acc seg =>
        if seg == "." || seg.isEmpty then
          acc
        else if seg == ".." then
          if isDriveRoot then
            if acc.length > 1 then acc.dropLast else acc
          else
            match acc.getLast? with
            | some last => if last != ".." then acc.dropLast else acc ++ [seg]
            | none => acc ++ [seg]
        else
          acc ++ [seg]
      System.mkFilePath stack

/-- Stably partition workspace-local LSP `SymbolInformation` entries before external/library entries
so downstream response bounds preserve project declarations ahead of imported stdlib matches. -/
def prioritizeWorkspaceSymbols (root : System.FilePath) (result : Json) : Json :=
  match result with
  | .arr items =>
      let normRoot := normalizeLexicalPath root
      let isLocal (item : Json) : Bool :=
        match item.getObjVal? "location" with
        | .ok loc =>
            match loc.getObjValAs? String "uri" with
            | .ok uri =>
                match System.Uri.fileUriToPath? uri with
                | some path => Beam.isCanonicalPathWithinRoot normRoot (normalizeLexicalPath path)
                | none => false
            | .error _ => false
        | .error _ => false
      let (localItems, otherItems) := items.foldl (init := (#[], #[])) fun (loc, oth) item =>
        if isLocal item then (loc.push item, oth) else (loc, oth.push item)
      .arr (localItems ++ otherItems)
  | other => other

end Beam.Broker
