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

/-- Hard-limit safety cap for `diagnostics.items` inside committed `save` / `close_save` receipts
so warning-heavy `diagnostics: "all"` receipts cannot exceed broker (16 MiB) or MCP (8 MiB,
dual-encoded) output limits and replace a committed disk save with bare `outputLimit`. -/
def saveReceiptMaxDiagnosticBytes : Nat :=
  1024 * 1024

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
from final results while retaining every blocker (including silent save-blocking errors). -/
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

private def syncDiagnosticPriority (diag : SyncDiagnostic) : Nat :=
  if diag.completionBlocking || diag.saveBlocking then 0
  else if diag.severity? == some .error then 1
  else 2

private def truncateSyncMessage (maxJsonBytes : Nat) (message : String) : String :=
  let suffix := "\n… [truncated]"
  let suffixBytes := (Json.str suffix).compress.utf8ByteSize - 2
  if maxJsonBytes <= suffixBytes then
    "… [truncated]"
  else Id.run do
    let budget := maxJsonBytes - suffixBytes
    let mut out := ""
    let mut used := 0
    for ch in message do
      let charBytes := (Json.str (String.singleton ch)).compress.utf8ByteSize - 2
      if used + charBytes > budget then
        break
      out := out.push ch
      used := used + charBytes
    return out ++ suffix

private def fitOversizedDiagnostic (maxBytes : Nat) (item : SyncDiagnostic) : SyncDiagnostic :=
  let skeletonBytes := (toJson { item with message := "" }).compress.utf8ByteSize + 3
  let msgBudget := maxBytes - skeletonBytes
  { item with message := truncateSyncMessage msgBudget item.message }

private def applyMaxDiagnosticBytes
    (maxBytes? : Option Nat)
    (items : Array SyncDiagnostic) : Array SyncDiagnostic × Nat :=
  match maxBytes? with
  | none => (items, 0)
  | some maxBytes => Id.run do
      let mut totalBytes := 2
      for item in items do
        totalBytes := totalBytes + (toJson item).compress.utf8ByteSize + 1
      if totalBytes <= maxBytes then
        return (items, 0)
      -- Prioritize blockers, then errors, then remaining severities while preserving source order.
      let mut indexed : Array (Nat × SyncDiagnostic) := #[]
      for i in [:items.size] do
        indexed := indexed.push (i, items[i]!)
      let prioritized := indexed.qsort fun (i, a) (j, b) =>
        let pa := syncDiagnosticPriority a
        let pb := syncDiagnosticPriority b
        if pa != pb then pa < pb else i < j
      -- Never let a lower-priority warning displace an individually oversized top-priority blocker.
      if let some (_, first) := prioritized[0]? then
        if (first.saveBlocking || first.completionBlocking) &&
            (toJson first).compress.utf8ByteSize + 3 > maxBytes then
          return (#[fitOversizedDiagnostic maxBytes first], items.size - 1)
      let mut keptIndexed : Array (Nat × SyncDiagnostic) := #[]
      let mut usedBytes := 2
      for (idx, item) in prioritized do
        let itemBytes := (toJson item).compress.utf8ByteSize + 1
        if usedBytes + itemBytes <= maxBytes then
          keptIndexed := keptIndexed.push (idx, item)
          usedBytes := usedBytes + itemBytes
      let kept := (keptIndexed.qsort fun (i, _) (j, _) => i < j).map (·.2)
      return (kept, items.size - kept.size)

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
    (maxItemsBytes? : Option Nat := none) : SyncFileResult :=
  let readiness := normalizeSyncSaveReadiness readiness
  let selected := selectSyncDiagnosticItems diagnosticsScope readiness.diagnostics
  let (items, omitted) := applyMaxDiagnosticBytes maxItemsBytes? selected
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

end Beam.Broker
