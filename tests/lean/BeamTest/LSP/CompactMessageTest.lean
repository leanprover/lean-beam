/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Beam.LSP.Lib.CompactMessage
import Beam.LSP.Save
import Lean

open Lean
open Beam.LSP.Lib

namespace BeamTest.LSP.CompactMessageTest

private def require (label : String) (cond : Bool) (detail : String := "") : IO Unit := do
  unless cond do
    let suffix := if detail.isEmpty then "" else s!": {detail}"
    throw <| IO.userError s!"FAIL [{label}]{suffix}"

private def jsonBytes (s : String) : Nat :=
  (Json.str s).compress.utf8ByteSize

private def elaborateMessages (env : Environment) (code : String) : IO (Array Message) := do
  let inputCtx := Parser.mkInputContext code "<compact-message-test>"
  let parserState : Parser.ModuleParserState := {}
  let cmdState := Elab.Command.mkState env {} {}
  let frontState ← Elab.IO.processCommands inputCtx parserState cmdState
  pure frontState.commandState.messages.toArray

private def firstErrorMessage (msgs : Array Message) : IO Message := do
  for msg in msgs do
    if msg.severity == .error then
      return msg
  throw <| IO.userError s!"expected at least one error message, got {msgs.size}"

private def requireSomeCompact
    (label : String)
    (md : MessageData)
    (plainFallback : String)
    (maxJsonBytes : Nat := compactDiagnosticMessageBytes) : IO (String × Bool) := do
  match ← renderCompactMessageData md plainFallback maxJsonBytes with
  | some res => pure res
  | none => throw <| IO.userError s!"FAIL [{label}]: unexpected none for budget {maxJsonBytes}"

private def makeLongArgs (pfx : String) (count : Nat) : String × String :=
  let decls := String.intercalate "\n" <|
    (List.range count).map fun i => s!"axiom {pfx}_{i} : Nat"
  let args := String.intercalate " " <|
    (List.range count).map fun i => s!"({pfx}_{i} + {pfx}_{(i + 1) % count})"
  (decls, args)

private def checkPassthroughAndExactBoundaries (env : Environment) : IO Unit := do
  let msgs ← elaborateMessages env "def badSmall : Nat := \"oops\"\n"
  let msg ← firstErrorMessage msgs
  let plain ← msg.data.toString
  let (rendered, truncated) ← requireSomeCompact "small passthrough" msg.data plain
  require "small message passes through verbatim" (rendered == plain && !truncated)

  -- Impossible budgets (0 and 1) must return `none` since even `""` requires 2 JSON bytes.
  for tiny in #[0, 1] do
    let res ← renderCompactMessageData msg.data plain tiny
    require s!"budget {tiny} returns none" res.isNone

  -- Tight budgets 2..256 and exact 2047/2048/2049 boundaries on mixed UTF-8 + escapes.
  let tricky := String.ofList (List.replicate 300 '⊢') ++ "\"quoted\\slash\n\t" ++ String.ofList (List.replicate 400 'α')
  let trickyMd := MessageData.ofFormat (Std.Format.text tricky)
  for cap in #[2, 10, 32, 128, 256] do
    let (out, trunc) ← requireSomeCompact s!"tight cap {cap}" trickyMd tricky cap
    require s!"tight cap {cap} obeys exact JSON byte bound"
      (trunc && jsonBytes out <= cap) s!"bytes={jsonBytes out} > {cap}"

  -- Exact 2047 / 2048 / 2049 ASCII boundaries (JSON quotes add 2 bytes).
  let s2046 := String.ofList (List.replicate 2046 'a') -- 2048 JSON bytes exact
  let (outExact, truncExact) ← requireSomeCompact "exact 2048" (MessageData.ofFormat (Std.Format.text s2046)) s2046 2048
  require "2048 JSON bytes passes through verbatim" (!truncExact && outExact == s2046)
  let s2047 := String.ofList (List.replicate 2047 'a') -- 2049 JSON bytes -> must truncate
  let (outOver, truncOver) ← requireSomeCompact "over 2049" (MessageData.ofFormat (Std.Format.text s2047)) s2047 2048
  require "2049 JSON bytes truncates to <= 2048" (truncOver && jsonBytes outOver <= 2048)

private def checkHugeTypeMismatchHeadMiddleTail (env : Environment) : IO Unit := do
  let (declsA, argsA) := makeLongArgs "param_alpha_descriptor" 16
  let (declsB, argsB) := makeLongArgs "param_omega_descriptor" 16
  let binders16 := String.intercalate " " ((List.range 16).map fun i => s!"a{i}")
  let binders16b := String.intercalate " " ((List.range 16).map fun i => s!"b{i}")

  -- 1. Head diff
  let headCode := s!"
noncomputable section
inductive Mode where | alpha | beta | gamma | delta
structure PayloadHead (tag : Mode) ({binders16} {binders16b} : Nat) where val : Nat
{declsA}
{declsB}
axiom vHead : PayloadHead .alpha {argsA} {argsB}
axiom fHead : PayloadHead .gamma {argsA} {argsB} → Nat
def badHead : Nat := fHead vHead
"
  let msgH ← firstErrorMessage (← elaborateMessages env headCode)
  let plainH ← msgH.data.toString
  require "head mismatch fixture exceeds 2 KiB" (jsonBytes plainH > compactDiagnosticMessageBytes)
  let (outH, truncH) ← requireSomeCompact "head mismatch" msgH.data plainH
  require "head mismatch truncated and within 2 KiB"
    (truncH && jsonBytes outH <= compactDiagnosticMessageBytes) s!"bytes={jsonBytes outH}"
  require "head mismatch retains both Mode.alpha and Mode.gamma"
    (outH.contains "Mode.alpha" && outH.contains "Mode.gamma") outH

  -- 2. Middle diff
  let midCode := s!"
noncomputable section
inductive Mode where | alpha | beta | gamma | delta
structure PayloadMid ({binders16} : Nat) (tag : Mode) ({binders16b} : Nat) where val : Nat
{declsA}
{declsB}
axiom vMid : PayloadMid {argsA} .alpha {argsB}
axiom fMid : PayloadMid {argsA} .delta {argsB} → Nat
def badMid : Nat := fMid vMid
"
  let msgM ← firstErrorMessage (← elaborateMessages env midCode)
  let plainM ← msgM.data.toString
  require "middle mismatch fixture exceeds 2 KiB" (jsonBytes plainM > compactDiagnosticMessageBytes)
  let (outM, truncM) ← requireSomeCompact "mid mismatch" msgM.data plainM
  require "middle mismatch truncated and within 2 KiB"
    (truncM && jsonBytes outM <= compactDiagnosticMessageBytes) s!"bytes={jsonBytes outM}"
  require "middle mismatch retains outer head and both Mode.alpha / Mode.delta"
    (outM.contains "PayloadMid" && outM.contains "Mode.alpha" && outM.contains "Mode.delta") outM

  -- 3. Tail diff
  let tailCode := s!"
noncomputable section
inductive Mode where | alpha | beta | gamma | delta
structure PayloadTail ({binders16} {binders16b} : Nat) (tag : Mode) where val : Nat
{declsA}
{declsB}
axiom vTail : PayloadTail {argsA} {argsB} .alpha
axiom fTail : PayloadTail {argsA} {argsB} .beta → Nat
def badTail : Nat := fTail vTail
"
  let msgT ← firstErrorMessage (← elaborateMessages env tailCode)
  let plainT ← msgT.data.toString
  require "tail mismatch fixture exceeds 2 KiB" (jsonBytes plainT > compactDiagnosticMessageBytes)
  let (outT, truncT) ← requireSomeCompact "tail mismatch" msgT.data plainT
  require "tail mismatch truncated and within 2 KiB"
    (truncT && jsonBytes outT <= compactDiagnosticMessageBytes) s!"bytes={jsonBytes outT}"
  require "tail mismatch retains outer head and both Mode.alpha / Mode.beta"
    (outT.contains "PayloadTail" && outT.contains "Mode.alpha" && outT.contains "Mode.beta") outT

private def checkHugeUnsolvedGoalsPreservesCaseAndTarget (env : Environment) : IO Unit := do
  let pad := String.ofList (List.replicate 140 'a')
  let hypBinders := String.intercalate " " <|
    (List.range 24).map fun i => s!"(ctx_{i}_{pad} : Nat)"
  let hypNames := String.intercalate " " <|
    (List.range 24).map fun i => s!"ctx_{i}_{pad}"
  let code := s!"
inductive GoalKind where | alpha | epsilon
axiom GoalProp : GoalKind → Prop
axiom Target : Prop
axiom introBig : (∀ {hypBinders}, GoalProp .epsilon) → Target
set_option linter.unusedVariables false in
theorem badGoal : Target := by
  apply introBig
  intro {hypNames}
"
  let msg ← firstErrorMessage (← elaborateMessages env code)
  let plain ← msg.data.toString
  require "unsolved goals fixture exceeds 2 KiB" (jsonBytes plain > compactDiagnosticMessageBytes)
  let (out, trunc) ← requireSomeCompact "unsolved goals" msg.data plain
  require "unsolved goals truncated and within 2 KiB"
    (trunc && jsonBytes out <= compactDiagnosticMessageBytes) s!"bytes={jsonBytes out}"
  require "unsolved goals compacts single grouped bundle and preserves first/last + target"
    (out.contains "⊢ GoalProp GoalKind.epsilon" &&
      out.contains "… [22 more] …" &&
      out.contains "ctx_0_" &&
      out.contains "ctx_23_")
    out

private structure DummyDyn where
  val : Nat
  deriving TypeName

private def checkStressBoundsMalformedLazyAndUnicodeWindow : IO Unit := do
  -- 1. Adversarial prose-only message mimicking `has type ... but is expected to have type`
  let filler := String.ofList (List.replicate 1800 'q')
  let advText := s!"User doc error: \"has type\\n  {filler}\\nbut is expected to have type\\n  {filler}\""
  let advMd := MessageData.ofFormat (Std.Format.text advText)
  let (advOut, advTrunc) ← requireSomeCompact "adversarial prose" advMd advText
  require "adversarial prose truncated and strictly bounded"
    (advTrunc && jsonBytes advOut <= compactDiagnosticMessageBytes) s!"bytes={jsonBytes advOut}"

  -- 2. Huge trace subtree collapses children cleanly without formatting all children
  let children := (Array.range 60).map fun i =>
    MessageData.ofFormat (Std.Format.text s!"step {i}: {String.ofList (List.replicate 80 't')}")
  let traceMd := MessageData.trace { cls := `Meta.Tactic.simp } (MessageData.ofFormat (Std.Format.text "simp root")) children
  let (trOut, trTrunc) ← requireSomeCompact "huge trace" traceMd (← traceMd.toString)
  require "huge trace collapses within 2 KiB and records omitted children"
    (trTrunc && jsonBytes trOut <= compactDiagnosticMessageBytes && trOut.contains "60 trace children omitted")
    trOut

  -- 3. Malformed `.ofLazy` returning non-MessageData Dynamic must NOT panic.
  let badLazy := MessageData.ofLazy (fun _ => pure (Dynamic.mk (DummyDyn.mk 42))) (fun _ => false)
  let longPlain := "fallback-head " ++ String.ofList (List.replicate 2500 'z') ++ " fallback-tail"
  let (lazyOut, lazyTrunc) ← requireSomeCompact "malformed lazy" badLazy longPlain 2048
  require "malformed lazy falls back to clipping plain without panic"
    (lazyTrunc && jsonBytes lazyOut <= 2048 && lazyOut.startsWith "fallback-head " && lazyOut.endsWith " fallback-tail")
    lazyOut

  -- 3b. Malformed `.ofLazy` inside a `trace` header must NOT panic.
  let badTraceHdr := MessageData.trace { cls := `Meta.Tactic.simp } badLazy #[]
  let (badTrOut, badTrTrunc) ← requireSomeCompact "malformed lazy trace header" badTraceHdr longPlain 2048
  require "malformed lazy trace header falls back to clipping plain without panic"
    (badTrTrunc && jsonBytes badTrOut <= 2048 && badTrOut.startsWith "fallback-head ")
    badTrOut

  -- 4. Deep left-associated compose (> 3000 nodes) + huge nest (10000) stays bounded and stack-safe.
  let mut deep := MessageData.ofFormat (Std.Format.text "leaf0")
  for i in [:3000] do
    deep := MessageData.compose deep (MessageData.ofFormat (Std.Format.text s!" n{i}"))
  let deepNested := MessageData.nest 10000 deep
  let deepPlain := "deep-head " ++ String.ofList (List.replicate 2500 'd') ++ " deep-tail"
  let (deepOut, deepTrunc) ← requireSomeCompact "deep compose" deepNested deepPlain 2048
  require "deep compose + huge nest falls back cleanly within 2 KiB"
    (deepTrunc && jsonBytes deepOut <= 2048) s!"bytes={jsonBytes deepOut}"

  -- 5. 100+ oversized `.expr` siblings (> 100 KiB total) stay fast and bounded even when budget
  -- allows entering sibling divergence windowing (`budget >= 200` per sibling).
  let mkExprSeg (tag : Nat) : MessageData :=
    let text := s!"SharedPrefixExpression_{String.ofList (List.replicate 900 'k')}_branch_{tag}"
    MessageData.ofFormatWithInfos { fmt := Std.Format.text text, infos := Std.TreeMap.empty.insert 0 (Elab.Info.ofCustomInfo { stx := .missing, value := Dynamic.mk (DummyDyn.mk 0) }) }
  let mut many := MessageData.ofFormat (Std.Format.text "many exprs:\n")
  for i in [:120] do
    many := MessageData.compose many (MessageData.compose (mkExprSeg i) (MessageData.ofFormat (Std.Format.text "\n")))
  let manyPlain ← many.toString
  let (manyOut, manyTrunc) ← requireSomeCompact "120 expr siblings" many manyPlain 2048
  require "120 oversized expr siblings complete cleanly within 2 KiB"
    (manyTrunc && jsonBytes manyOut <= 2048) s!"bytes={jsonBytes manyOut}"
  let (manyWinOut, manyWinTrunc) ← requireSomeCompact "120 expr siblings windowed" many manyPlain 32000
  require "120 oversized expr siblings with large budget exercise sibling windowing cleanly"
    (manyWinTrunc && jsonBytes manyWinOut <= 32000 && manyWinOut.contains "_branch_0")
    s!"bytes={jsonBytes manyWinOut}"

  -- 6. Multibyte 4-byte emoji divergence window under a tight 402-byte total budget (both 72 and 63 emoji + shared 100-ASCII tail).
  let infoMap := Std.TreeMap.empty.insert 0 (Elab.Info.ofCustomInfo { stx := .missing, value := Dynamic.mk (DummyDyn.mk 0) })
  for (emojiCount, tailLen) in #[(72, 40), (63, 100)] do
    let emojiPre := String.ofList (List.replicate emojiCount '😀')
    let em1 := emojiPre ++ "X" ++ String.ofList (List.replicate tailLen 'z')
    let em2 := emojiPre ++ "Y" ++ String.ofList (List.replicate tailLen 'z')
    let emojiMd :=
      MessageData.compose (MessageData.ofFormatWithInfos { fmt := Std.Format.text em1, infos := infoMap }) <|
      MessageData.compose (MessageData.ofFormat (Std.Format.text "\n")) <|
      MessageData.ofFormatWithInfos { fmt := Std.Format.text em2, infos := infoMap }
    let (emOut, emTrunc) ← requireSomeCompact s!"emoji {emojiCount} diff window" emojiMd (em1 ++ "\n" ++ em2) 402
    require s!"emoji {emojiCount} tight diff window fits <= 402 and retains BOTH X and Y"
      (emTrunc && jsonBytes emOut <= 402 && emOut.contains "X" && emOut.contains "Y")
      emOut

  -- 6b. Expression exceeding maxSiblingScanChars (16,384) still emits a trailing truncation marker.
  let longPre := String.ofList (List.replicate 16370 'a')
  let longTail := String.ofList (List.replicate 200 't')
  let big1 := longPre ++ "LEFT_MARK" ++ longTail
  let big2 := longPre ++ "RIGHT_MARK" ++ longTail
  let bigMd :=
    MessageData.compose (MessageData.ofFormatWithInfos { fmt := Std.Format.text big1, infos := infoMap }) <|
    MessageData.compose (MessageData.ofFormat (Std.Format.text "\n")) <|
    MessageData.ofFormatWithInfos { fmt := Std.Format.text big2, infos := infoMap }
  let (bigOut, bigTrunc) ← requireSomeCompact "16k+ char cache tail marker" bigMd (big1 ++ "\n" ++ big2) 1200
  require "16k+ char cache preserves markers and emits trailing truncation marker"
    (bigTrunc && jsonBytes bigOut <= 1200 && bigOut.contains "LEFT_MARK" && bigOut.contains "RIGHT_MARK" &&
      bigOut.endsWith "… [truncated]")
    bigOut

  -- 7. `SaveDiagnostic` JSON round-trip for both `truncated = false` and `truncated = true`.
  for flag in #[false, true] do
    let sd : Beam.LSP.Save.SaveDiagnostic := {
      range := { start := { line := 1, character := 0 }, «end» := { line := 1, character := 5 } }
      severity? := some .error
      message := "sample"
      saveBlocking := true
      completionBlocking := false
      silent := false
      truncated := flag
    }
    let decoded ← match fromJson? (α := Beam.LSP.Save.SaveDiagnostic) (toJson sd) with
      | .ok v => pure v
      | .error err => throw <| IO.userError s!"SaveDiagnostic round-trip decode failed: {err}"
    require s!"SaveDiagnostic round-trip preserves truncated={flag}"
      (decoded.truncated == flag && decoded.message == "sample" && decoded.saveBlocking)

unsafe def main : IO Unit := do
  enableInitializersExecution
  initSearchPath (← findSysroot)
  let env ← importModules #[{ module := `Init }] {} (loadExts := true)
  checkPassthroughAndExactBoundaries env
  checkHugeTypeMismatchHeadMiddleTail env
  checkHugeUnsolvedGoalsPreservesCaseAndTarget env
  checkStressBoundsMalformedLazyAndUnicodeWindow
  IO.println "CompactMessageTest: all checks passed"

end BeamTest.LSP.CompactMessageTest

unsafe def main := BeamTest.LSP.CompactMessageTest.main
