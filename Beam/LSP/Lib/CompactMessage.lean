/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean
import Beam.LSP.Lib.Goal

open Lean

namespace Beam.LSP.Lib

/-- Default JSON-encoded byte budget (including enclosing quotes) for a single structurally
compressed diagnostic message, matching the broker's Layer-1 per-message wire cap. -/
def compactDiagnosticMessageBytes : Nat :=
  2 * 1024

private def headTailMarker : String := "\n… [truncated] …\n"
private def headOnlyMarker : String := "\n… [truncated]"
private def maxFlattenNodes : Nat := 2048
private def maxIndentSpaces : Nat := 64
private def maxSiblingScanChars : Nat := 16384
private def maxSiblingSegmentDistance : Nat := 8

/-- Derive ASCII JSON-escape widths once from Lean's serializer. -/
private def asciiJsonStringBytes : Array Nat :=
  (Array.range 128).map fun code =>
    (Json.str (String.singleton (Char.ofNat code))).compress.utf8ByteSize - 2

private def charJsonContentBytes (ch : Char) : Nat :=
  if ch.toNat < 128 then asciiJsonStringBytes[ch.toNat]!
  else if ch.toNat < 2048 then 2
  else if ch.toNat < 65536 then 3
  else 4

def stringJsonContentBytes (text : String) : Nat := Id.run do
  let mut bytes := 0
  for ch in text do
    bytes := bytes + charJsonContentBytes ch
  return bytes

def fitsJsonStringBytes (text : String) (maxJsonBytes : Nat) : Bool := Id.run do
  if maxJsonBytes < 2 then return false
  let innerLimit := maxJsonBytes - 2
  let mut used := 0
  for ch in text do
    used := used + charJsonContentBytes ch
    if used > innerLimit then return false
  return true

private def headTailMarkerBytes : Nat := stringJsonContentBytes headTailMarker
private def headOnlyMarkerBytes : Nat := stringJsonContentBytes headOnlyMarker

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

/-- Fallback 70/30 head+tail clip guaranteed to fit within `maxContentBytes` of JSON content. -/
private def clipHeadTailContent (text : String) (maxContentBytes : Nat) : String :=
  if stringJsonContentBytes text <= maxContentBytes then
    text
  else if maxContentBytes >= headTailMarkerBytes + 96 then
    let avail := maxContentBytes - headTailMarkerBytes
    let headB := (avail * 7) / 10
    let tailB := avail - headB
    takeJsonPrefix text headB ++ headTailMarker ++ takeJsonSuffix text tailB
  else if maxContentBytes >= headOnlyMarkerBytes then
    takeJsonPrefix text (maxContentBytes - headOnlyMarkerBytes) ++ headOnlyMarker
  else
    takeJsonPrefix text maxContentBytes

private def clipHeadOnlyContent (text : String) (maxContentBytes : Nat) : String :=
  if stringJsonContentBytes text <= maxContentBytes then
    text
  else if maxContentBytes >= headOnlyMarkerBytes then
    takeJsonPrefix text (maxContentBytes - headOnlyMarkerBytes) ++ headOnlyMarker
  else
    takeJsonPrefix text maxContentBytes

private def spaces (n : Nat) : String :=
  String.ofList (List.replicate (min n maxIndentSpaces) ' ')

/-- Indent continuation newlines inside `text` by `indent` spaces to mirror `Std.Format.nest`. -/
private def indentNewlines (indent : Nat) (text : String) : String :=
  let clamped := min indent maxIndentSpaces
  if clamped == 0 then
    text
  else
    text.replace "\n" ("\n" ++ spaces clamped)

private def firstLine (text : String) : String :=
  match text.splitOn "\n" with
  | head :: _ => head
  | [] => ""

/-- Typed structural segments flattened from Lean's `MessageData` AST (zero English-phrase scraping).
Goals defer structured hypothesis extraction until allocation proves compression is needed, and
multi-child traces avoid formatting huge children before Stage-A collapsing. -/
private inductive Segment where
  | prose (text : String)
  | expr (indent : Nat) (text : String)
  | goal (indent : Nat) (ctx? : Option MessageDataContext) (naming? : Option NamingContext)
      (mvarId : MVarId) (fallbackText : String)
  | trace (indent : Nat) (cls : Name) (header : String) (childCount : Nat) (compactText : String)
      (fullText? : Option String)
  deriving Inhabited

private def Segment.currentText : Segment → String
  | .prose text => text
  | .expr _ text => text
  | .goal _ _ _ _ fallback => fallback
  | .trace _ _ _ _ compact full? => full?.getD compact

private def Segment.isProse : Segment → Bool
  | .prose _ => true
  | _ => false

private def pushSegment (acc : Array Segment) (seg : Segment) : Array Segment :=
  match seg with
  | .prose "" => acc
  | .prose text =>
      match acc.back? with
      | some (.prose prev) => acc.pop.push (.prose (prev ++ text))
      | _ => acc.push (.prose text)
  | other => acc.push other

private def defaultNamingContext : NamingContext :=
  { currNamespace := Name.anonymous, openDecls := [] }

private def goalOfMessageContext?
    (ctx : MessageDataContext)
    (naming? : Option NamingContext)
    (mvarId : MVarId) : BaseIO (Option Goal) := do
  let naming := naming?.getD defaultNamingContext
  let coreCtx : Core.Context := {
    fileName := "<beam-compact-message>"
    fileMap := default
    options := ctx.opts
    currNamespace := naming.currNamespace
    openDecls := naming.openDecls
  }
  let coreState : Core.State := { env := ctx.env }
  let metaCtx : Meta.Context := { lctx := ctx.lctx }
  let metaState : Meta.State := { mctx := ctx.mctx }
  match ← ((goalOfMVarId mvarId).run metaCtx metaState |>.run coreCtx coreState).toBaseIO with
  | .ok ((goal, _), _) => pure (some goal)
  | .error _ => pure none

private def formatWithContexts
    (ctx? : Option MessageDataContext)
    (naming? : Option NamingContext)
    (md : MessageData) : BaseIO String := do
  let md := match ctx? with | some ctx => MessageData.withContext ctx md | none => md
  let md := match naming? with | some n => MessageData.withNamingContext n md | none => md
  md.toString

private def renderTraceCompact (indent : Nat) (cls : Name) (header : String) (childCount : Nat) : String :=
  let pad := spaces indent
  let clsPrefix := if cls.isAnonymous then "" else s!"[{cls}] "
  let hdrLine := (firstLine header).trimAscii.toString
  let head :=
    if clsPrefix.isEmpty && hdrLine.isEmpty then
      "trace"
    else
      s!"{clsPrefix}{hdrLine}"
  if childCount > 0 then
    s!"{head}\n{pad}  … [{childCount} trace children omitted]"
  else
    head

private structure FlattenFrame where
  indent : Nat
  ctx? : Option MessageDataContext
  naming? : Option NamingContext
  md : MessageData

/-- Safely extract plain text for a trace header using the same bounded iterative traversal and
guarded `.ofLazy` handling so a malformed lazy callback inside a trace header can never panic. -/
private def safeExtractTraceHeader?
    (ctx? : Option MessageDataContext)
    (naming? : Option NamingContext)
    (hdr : MessageData) : BaseIO (Option String) := do
  let mut stack : List FlattenFrame := [{ indent := 0, ctx?, naming?, md := hdr }]
  let mut parts : Array String := #[]
  let mut visited := 0
  while !stack.isEmpty do
    let frame :: rest := stack | break
    stack := rest
    visited := visited + 1
    if visited > 128 then
      return none
    match frame.md with
    | .ofFormatWithInfos fwi =>
        parts := parts.push fwi.fmt.pretty
    | .ofGoal _ =>
        parts := parts.push "<goal>"
    | .ofWidget _ alt | .group alt | .tagged _ alt | .ofOriginatingSyntax _ alt | .nest _ alt =>
        stack := { frame with md := alt } :: stack
    | .withContext ctx md =>
        stack := { frame with ctx? := some ctx, md } :: stack
    | .withNamingContext naming md =>
        stack := { frame with naming? := some naming, md } :: stack
    | .compose a b =>
        stack := { frame with md := a } :: { frame with md := b } :: stack
    | .trace td innerHdr _ =>
        parts := parts.push (if td.cls.isAnonymous then "" else s!"[{td.cls}] ")
        stack := { frame with md := innerHdr } :: stack
    | .ofLazy fn _ =>
        let ppCtx? : Option PPContext := frame.ctx?.map fun c =>
          MessageData.mkPPContext (frame.naming?.getD defaultNamingContext) c
        let dyn ← fn ppCtx?
        match dyn.get? MessageData with
        | some inner => stack := { frame with md := inner } :: stack
        | none => return none
  return some (String.join parts.toList)

/-- Iteratively flatten `MessageData` with bounded stack/node count and safe `.ofLazy` handling.
Returns `none` if traversal limits are exceeded or an `.ofLazy` callback yields a non-`MessageData`
dynamic (preventing `MessageData.formatAux` panics and falling back cleanly to clipping `plain`). -/
private def flattenMessageData (root : MessageData) : BaseIO (Option (Array Segment)) := do
  let mut stack : List FlattenFrame := [{ indent := 0, ctx? := none, naming? := none, md := root }]
  let mut acc : Array Segment := #[]
  let mut visited := 0
  while !stack.isEmpty do
    let frame :: rest := stack | break
    stack := rest
    visited := visited + 1
    if visited > maxFlattenNodes then
      return none
    let indent := min frame.indent maxIndentSpaces
    match frame.md with
    | .ofFormatWithInfos fwi =>
        let rendered := indentNewlines indent fwi.fmt.pretty
        if fwi.infos.isEmpty then
          acc := pushSegment acc (.prose rendered)
        else
          acc := pushSegment acc (.expr indent rendered)
    | .ofGoal mvarId =>
        let fallback ← formatWithContexts frame.ctx? frame.naming? (.ofGoal mvarId)
        acc := pushSegment acc
          (.goal indent frame.ctx? frame.naming? mvarId (indentNewlines indent fallback))
    | .ofWidget _ alt =>
        stack := { frame with md := alt } :: stack
    | .withContext ctx md =>
        stack := { frame with ctx? := some ctx, md } :: stack
    | .withNamingContext naming md =>
        stack := { frame with naming? := some naming, md } :: stack
    | .nest n md =>
        stack := { frame with indent := min (indent + n) maxIndentSpaces, md } :: stack
    | .group md =>
        stack := { frame with md } :: stack
    | .compose a b =>
        stack := { frame with md := a } :: { frame with md := b } :: stack
    | .tagged _ md =>
        stack := { frame with md } :: stack
    | .ofOriginatingSyntax _ md =>
        stack := { frame with md } :: stack
    | .trace td hdr children =>
        let some hdrText ← safeExtractTraceHeader? frame.ctx? frame.naming? hdr
          | return none
        let compact := renderTraceCompact indent td.cls hdrText children.size
        -- Defer formatting multi-child trace subtrees; Stage A collapses them directly.
        let full? :=
          if children.isEmpty then
            some (indentNewlines indent compact)
          else
            none
        acc := pushSegment acc (.trace indent td.cls hdrText children.size compact full?)
    | .ofLazy fn _ =>
        let ppCtx? : Option PPContext := frame.ctx?.map fun c =>
          MessageData.mkPPContext (frame.naming?.getD defaultNamingContext) c
        let dyn ← fn ppCtx?
        match dyn.get? MessageData with
        | some inner =>
            stack := { frame with md := inner } :: stack
        | none =>
            -- Never re-invoke `MessageData.format` on an unexpected lazy `Dynamic`, which can panic.
            return none
  return some acc

private def toBoundedChars (s : String) (maxChars : Nat := maxSiblingScanChars) : Array Char × Bool := Id.run do
  let mut out : Array Char := #[]
  let mut pos : s.Pos := s.startPos
  while out.size < maxChars do
    let some ch := pos.get? | return (out, false)
    out := out.push ch
    let some nextPos := pos.next? | return (out, false)
    pos := nextPos
  return (out, pos.get?.isSome)

private def commonPrefixChars (a b : Array Char) : Nat := Id.run do
  let limit := min a.size b.size
  let mut i := 0
  while i < limit && a[i]! == b[i]! do
    i := i + 1
  return i

private def commonSuffixChars (a b : Array Char) (prefixLen : Nat) : Nat := Id.run do
  let maxSuf := min (a.size - prefixLen) (b.size - prefixLen)
  let mut k := 0
  while k < maxSuf && a[a.size - 1 - k]! == b[b.size - 1 - k]! do
    k := k + 1
  return k

private def sliceChars (chars : Array Char) (start stop : Nat) : String :=
  String.ofList (chars.extract start stop).toList

/-- Choose a readable start index before `diffIdx` bounded in JSON-escaped bytes so multibyte
Unicode or escaped characters before `diffIdx` can never push the differing scalar out of the
available window budget `remBytes`. -/
private def windowStartBeforeBytes (chars : Array Char) (diffIdx : Nat) (remBytes : Nat) : Nat := Id.run do
  if diffIdx == 0 then return 0
  -- Reserve enough space for the differing scalar and following context before spending bytes on lookback.
  let diffCharBytes := if diffIdx < chars.size then charJsonContentBytes chars[diffIdx]! else 4
  let afterReserve := max (diffCharBytes + headOnlyMarkerBytes + 16) (min 96 (remBytes / 2))
  if remBytes <= afterReserve then
    return diffIdx
  let maxLookbackBytes := min 80 (remBytes - afterReserve)
  let mut used := 0
  let mut earliest := diffIdx
  let mut bestBoundary? : Option Nat := none
  let mut i := diffIdx
  while i > 0 do
    i := i - 1
    let ch := chars[i]!
    let w := charJsonContentBytes ch
    if used + w > maxLookbackBytes then
      break
    used := used + w
    earliest := i
    if ch == '\n' then
      -- Closest newline within lookback budget starts the window cleanly on the differing line.
      return i + 1
    if bestBoundary?.isNone && (ch == ' ' || ch == '(' || ch == '{') && used >= maxLookbackBytes / 2 then
      bestBoundary? := some i
  return bestBoundary?.getD earliest

/-- Render an oversized `.expr` segment within `budget` JSON content bytes, optionally using a
cached nearby sibling `.expr` partner to keep the divergence region visible without inspecting
English prose. -/
private def renderCompactExpr
    (text : String)
    (selfChars? : Option (Array Char × Bool))
    (partnerChars? : Option (Array Char))
    (budget : Nat) : String :=
  if stringJsonContentBytes text <= budget then
    text
  else
    match selfChars?, partnerChars? with
    | some (a, truncatedByScan), some b =>
        let lcp := commonPrefixChars a b
        let lcs := commonSuffixChars a b lcp
        let lcpBytes := stringJsonContentBytes (sliceChars a 0 lcp)
        -- Case 1: Differ near head (in JSON bytes) while sharing a long identical tail -> head-clip keeps the full diff.
        if lcpBytes < 64 && lcs >= 64 then
          clipHeadOnlyContent text budget
        -- Case 2: Share a long identical prefix (>= 64 chars or >= 64 JSON bytes) before diverging -> anchor head + diff window.
        else if (lcp >= 64 || lcpBytes >= 64) && lcp < min a.size b.size then
          if budget < headTailMarkerBytes + 140 then
            clipHeadTailContent text budget
          else
            let leadBudget := min 120 (budget / 5)
            let lead := takeJsonPrefix text leadBudget
            let rem := budget - stringJsonContentBytes lead - headTailMarkerBytes
            if rem < headOnlyMarkerBytes + 48 then
              clipHeadTailContent text budget
            else
              let winStart := windowStartBeforeBytes a lcp rem
              let preWinBytes := stringJsonContentBytes (sliceChars a 0 winStart)
              if preWinBytes <= leadBudget then
                clipHeadOnlyContent text budget
              else
                let tailSlice := sliceChars a winStart a.size
                if !truncatedByScan && stringJsonContentBytes tailSlice <= rem then
                  lead ++ headTailMarker ++ tailSlice
                else
                  let mid := takeJsonPrefix tailSlice (rem - headOnlyMarkerBytes) ++ headOnlyMarker
                  lead ++ headTailMarker ++ mid
        else
          clipHeadTailContent text budget
    | _, _ =>
        clipHeadTailContent text budget

private def formatGoalHyp (h : GoalHyp) : String :=
  let lhs := String.intercalate " " h.names.toList
  match h.value? with
  | some val => s!"{lhs} : {h.type} := {val}"
  | none => s!"{lhs} : {h.type}"

/-- Compact a single oversized `GoalHyp` bundle whose `names` list is long (e.g. 25 variables of
the same type grouped into one bundle) into `first … [K more] … last : type` when it fits. -/
private def compactHypBundle? (indent : Nat) (h : GoalHyp) (budget : Nat) : Option String :=
  if h.names.size <= 2 then
    none
  else
    let first := h.names[0]!
    let last := h.names[h.names.size - 1]!
    let omitted := h.names.size - 2
    let suffix := match h.value? with
      | some val => s!" : {h.type} := {val}"
      | none => s!" : {h.type}"
    let line := indentNewlines indent s!"{first} … [{omitted} more] … {last}{suffix}" ++ "\n"
    if stringJsonContentBytes line <= budget then
      some line
    else
      let compactLast := indentNewlines indent s!"… [{h.names.size - 1} more] … {last}{suffix}" ++ "\n"
      if stringJsonContentBytes compactLast <= budget then
        some compactLast
      else
        none

/-- Structurally compress a Lean goal within `budget` JSON content bytes, always prioritizing
`case <name>` and `⊢ <target>` and eliding middle hypotheses cleanly before touching the target.
Defers `goalOfMessageContext?` so goals that already fit incur zero extra `MetaM` work. -/
private def renderCompactGoal
    (indent : Nat)
    (ctx? : Option MessageDataContext)
    (naming? : Option NamingContext)
    (mvarId : MVarId)
    (fallback : String)
    (budget : Nat) : BaseIO String := do
  if stringJsonContentBytes fallback <= budget then
    return fallback
  let goal? ←
    match ctx? with
    | some ctx => goalOfMessageContext? ctx naming? mvarId
    | none => pure none
  match goal? with
  | none =>
      return clipHeadTailContent fallback budget
  | some g => return Id.run do
      let pad := spaces indent
      let caseLine :=
        match g.userName? with
        | some name => s!"case {name}\n{pad}"
        | none => ""
      let targetRaw := indentNewlines indent (s!"{g.goalPrefix}{g.target}")
      let caseBytes := stringJsonContentBytes caseLine
      let targetBytes := stringJsonContentBytes targetRaw
      -- If even case + target exceed budget, preserve case header and clip target cleanly.
      if caseBytes + targetBytes >= budget then
        if caseBytes + 64 < budget then
          return caseLine ++ clipHeadTailContent targetRaw (budget - caseBytes)
        else
          return clipHeadTailContent (caseLine ++ targetRaw) budget
      let hypsBudget := budget - caseBytes - targetBytes
      let hypLines := g.hyps.map fun h => indentNewlines indent (formatGoalHyp h) ++ s!"\n{pad}"
      let totalHypNames := g.hyps.foldl (init := 0) fun acc h => acc + max 1 h.names.size
      let totalHypBytes := hypLines.foldl (init := 0) fun acc s => acc + stringJsonContentBytes s
      if totalHypBytes <= hypsBudget then
        return caseLine ++ String.join hypLines.toList ++ targetRaw

      -- First try keeping the most recent hypotheses (bottom, closest to `⊢ target`).
      let markerEstimate := stringJsonContentBytes s!"… [{totalHypNames} hypotheses omitted] …\n{pad}"
      let availForHyps := if hypsBudget > markerEstimate then hypsBudget - markerEstimate else 0
      let mut suffixLines : Array String := #[]
      let mut suffixBytes := 0
      let mut keptFromBottom := 0
      let mut keptBottomNames := 0
      if availForHyps > 0 then
        for revIdx in [:hypLines.size] do
          let idx := hypLines.size - 1 - revIdx
          let line := hypLines[idx]!
          let b := stringJsonContentBytes line
          if suffixBytes + b <= availForHyps then
            suffixLines := suffixLines.push line
            suffixBytes := suffixBytes + b
            keptFromBottom := keptFromBottom + 1
            let nCount := match g.hyps[idx]? with | some h => max 1 h.names.size | none => 1
            keptBottomNames := keptBottomNames + nCount
          else
            break
      suffixLines := suffixLines.reverse

      -- If even the last hypothesis bundle didn't fit whole, try compacting its name list using the
      -- actual preceding omission marker size (0 bytes when it is the only bundle).
      if keptFromBottom == 0 then
        if let some lastHyp := g.hyps.back? then
          let omittedBefore := totalHypNames - max 1 lastHyp.names.size
          let omitLine :=
            if omittedBefore > 0 then s!"… [{omittedBefore} hypotheses omitted] …\n{pad}" else ""
          let omitBytes := stringJsonContentBytes omitLine
          if hypsBudget > omitBytes then
            if let some compactLine := compactHypBundle? indent lastHyp (hypsBudget - omitBytes) then
              let candidate := caseLine ++ omitLine ++ compactLine ++ pad ++ targetRaw
              if stringJsonContentBytes candidate <= budget then
                return candidate

      if hypsBudget <= markerEstimate + 24 then
        if g.hyps.isEmpty then
          return caseLine ++ targetRaw
        let marker := s!"… [{totalHypNames} hypotheses omitted] …\n{pad}"
        if stringJsonContentBytes marker <= hypsBudget then
          return caseLine ++ marker ++ targetRaw
        else
          return caseLine ++ targetRaw

      let remainingAfterSuffix := availForHyps - suffixBytes
      let mut prefixLines : Array String := #[]
      let mut keptFromTop := 0
      let mut keptTopNames := 0
      if keptFromBottom < hypLines.size then
        let maxTop := hypLines.size - keptFromBottom
        let mut topUsed := 0
        let topCap := min remainingAfterSuffix 240
        for idx in [:maxTop] do
          let line := hypLines[idx]!
          let b := stringJsonContentBytes line
          if topUsed + b <= topCap then
            prefixLines := prefixLines.push line
            topUsed := topUsed + b
            keptFromTop := keptFromTop + 1
            let nCount := match g.hyps[idx]? with | some h => max 1 h.names.size | none => 1
            keptTopNames := keptTopNames + nCount
          else
            break
      let omittedNames := totalHypNames - keptTopNames - keptBottomNames
      let omitLine :=
        if omittedNames > 0 then
          s!"… [{omittedNames} hypotheses omitted] …\n{pad}"
        else
          ""
      let candidate :=
        caseLine ++
        String.join prefixLines.toList ++
        omitLine ++
        String.join suffixLines.toList ++
        targetRaw
      if stringJsonContentBytes candidate <= budget then
        return candidate
      else
        return clipHeadTailContent candidate budget

/-- Exact water-filling allocation of `avail` bytes across `sizes`: small entries keep their exact
natural byte size, while oversized entries share the remaining budget evenly. -/
private def waterFillBudgets (sizes : Array Nat) (avail : Nat) : Array Nat := Id.run do
  let n := sizes.size
  if n == 0 then return #[]
  let mut fixed : Array Bool := Array.replicate n false
  let mut budgets : Array Nat := Array.replicate n 0
  let mut rem := avail
  let mut unfixed := n
  let mut changed := true
  while changed && unfixed > 0 do
    changed := false
    let share := rem / unfixed
    for i in [:n] do
      if !fixed[i]! && sizes[i]! <= share then
        fixed := fixed.set! i true
        budgets := budgets.set! i sizes[i]!
        rem := rem - sizes[i]!
        unfixed := unfixed - 1
        changed := true
  if unfixed > 0 then
    let share := rem / unfixed
    let mut extra := rem % unfixed
    for i in [:n] do
      if !fixed[i]! then
        let bonus := if extra > 0 then 1 else 0
        if extra > 0 then extra := extra - 1
        budgets := budgets.set! i (share + bonus)
  return budgets

/-- Pick the best nearby sibling `.expr` partner for index `idx` using pre-cached bounded char
arrays and a bounded segment window (`±maxSiblingSegmentDistance`) so sibling matching stays linear
even on diagnostics with 100+ expressions. -/
private def bestSiblingExprChars?
    (segments : Array Segment)
    (cachedChars : Array (Option (Array Char × Bool)))
    (idx : Nat)
    (selfText : String)
    (selfChars : Array Char) : Option (Array Char) := Id.run do
  let lo := if idx > maxSiblingSegmentDistance then idx - maxSiblingSegmentDistance else 0
  let hi := min segments.size (idx + maxSiblingSegmentDistance + 1)
  let mut best? : Option (Nat × Nat × Array Char) := none -- (score, dist, chars)
  for j in [lo:hi] do
    if j == idx then continue
    if let .expr _ other := segments[j]! then
      if other == selfText then continue
      if let some (otherChars, _) := cachedChars[j]! then
        let lcp := commonPrefixChars selfChars otherChars
        let lcs := commonSuffixChars selfChars otherChars lcp
        let score := max lcp lcs
        if score >= 64 then
          let dist := if idx >= j then idx - j else j - idx
          match best? with
          | none => best? := some (score, dist, otherChars)
          | some (bestScore, bestDist, _) =>
              if score > bestScore || (score == bestScore && dist < bestDist) then
                best? := some (score, dist, otherChars)
  return best?.map fun (_, _, chars) => chars

/-- Structurally compress a Lean `MessageData` to fit within `maxJsonBytes` (JSON-encoded string
bytes, including enclosing quotes). Returns `none` when `maxJsonBytes < 2` (since even `""` requires
2 JSON bytes).

- Fast path: messages that already fit are returned verbatim with `truncated = false`.
- Slow path (oversized `> maxJsonBytes`): preserves Lean's `MessageData` AST structure without
  English-phrase scraping:
  1. Collapses multi-child `trace` subtrees first without eagerly formatting huge children.
  2. Allocates remaining budget across `expr` and `goal` segments via water-filling so small
     expressions remain verbatim while oversized segments share space fairly.
  3. Compresses oversized `ofGoal` nodes structurally, preserving `case <name>` and `⊢ <target>`
     while eliding middle hypotheses (deferring `MetaM` goal extraction until compression is needed).
  4. Windows oversized sibling `expr` nodes around their structural divergence point in bounded
     O(N) time (head-clip for shared-tail diffs, byte-aware anchored diff-window for shared-prefix
     middle/tail diffs, 70/30 otherwise).
  5. Enforces the exact JSON-encoded wire byte invariant unconditionally. -/
def renderCompactMessageData
    (md : MessageData)
    (plainFallback : String)
    (maxJsonBytes : Nat := compactDiagnosticMessageBytes) : BaseIO (Option (String × Bool)) := do
  if maxJsonBytes < 2 then
    return none
  let plain := plainFallback
  if fitsJsonStringBytes plain maxJsonBytes then
    return some (plain, false)
  let innerBudget := maxJsonBytes - 2
  let some segments ← flattenMessageData md
    | return some (clipHeadTailContent plain innerBudget, true)
  if segments.isEmpty then
    return some (clipHeadTailContent plain innerBudget, true)

  -- Stage A: Collapse multi-child / oversized trace subtrees first and re-check total fit.
  let collapsedSegments := segments.map fun
    | .trace _ _ _ childCount compact full? =>
        match full? with
        | some full =>
            if childCount == 0 && stringJsonContentBytes full <= 256 then
              .prose full
            else
              .prose compact
        | none => .prose compact
    | other => other
  let stageAText := String.join (collapsedSegments.toList.map Segment.currentText)
  if fitsJsonStringBytes stageAText maxJsonBytes then
    return some (stageAText, true)

  -- Stage B: Cap pathological prose segments so prose alone cannot starve expressions/goals,
  -- then water-fill the remaining budget across variable (expr / goal) segments.
  let proseCount := collapsedSegments.foldl (init := 0) fun c s => if s.isProse then c + 1 else c
  let varCount := collapsedSegments.size - proseCount
  let maxProseTotal :=
    if varCount == 0 then innerBudget
    else (innerBudget * 45) / 100
  let proseRawTotal := collapsedSegments.foldl (init := 0) fun acc s =>
    if s.isProse then acc + stringJsonContentBytes s.currentText else acc
  let proseClippedSegments : Array Segment :=
    if proseRawTotal <= maxProseTotal then
      collapsedSegments
    else
      let proseIndices := (Array.range collapsedSegments.size).filter fun i => collapsedSegments[i]!.isProse
      let proseSizes := proseIndices.map fun i => stringJsonContentBytes collapsedSegments[i]!.currentText
      let proseBudgets := waterFillBudgets proseSizes maxProseTotal
      Id.run do
        let mut out := collapsedSegments
        for k in [:proseIndices.size] do
          let idx := proseIndices[k]!
          let text := out[idx]!.currentText
          out := out.set! idx (.prose (clipHeadTailContent text proseBudgets[k]!))
        return out

  let actualProseBytes := proseClippedSegments.foldl (init := 0) fun acc s =>
    if s.isProse then acc + stringJsonContentBytes s.currentText else acc
  let varAvail := if innerBudget > actualProseBytes then innerBudget - actualProseBytes else 0
  let varIndices := (Array.range proseClippedSegments.size).filter fun i => !proseClippedSegments[i]!.isProse
  let varSizes := varIndices.map fun i => stringJsonContentBytes proseClippedSegments[i]!.currentText
  let varBudgets := waterFillBudgets varSizes varAvail

  let mut budgetByIdx : Array Nat := Array.replicate proseClippedSegments.size 0
  for k in [:varIndices.size] do
    budgetByIdx := budgetByIdx.set! varIndices[k]! varBudgets[k]!

  -- Cache bounded char arrays only when at least one `.expr` actually needs divergence windowing.
  let anyExprNeedsWindow := (Array.range proseClippedSegments.size).any fun i =>
    match proseClippedSegments[i]! with
    | .expr _ text =>
        let budget := budgetByIdx[i]!
        stringJsonContentBytes text > budget && budget >= headTailMarkerBytes + 140
    | _ => false
  let cachedExprChars : Array (Option (Array Char × Bool)) :=
    if !anyExprNeedsWindow then
      Array.replicate proseClippedSegments.size none
    else
      proseClippedSegments.map fun
        | .expr _ text => if text.length >= 32 then some (toBoundedChars text) else none
        | _ => none

  let mut pieces : Array String := #[]
  for i in [:proseClippedSegments.size] do
    match proseClippedSegments[i]! with
    | .prose text =>
        pieces := pieces.push text
    | .expr _ text =>
        let budget := budgetByIdx[i]!
        if stringJsonContentBytes text <= budget then
          pieces := pieces.push text
        else if budget < headTailMarkerBytes + 140 then
          pieces := pieces.push (clipHeadTailContent text budget)
        else
          let selfChars? := cachedExprChars[i]!
          let partnerChars? := selfChars?.bind fun (sc, _) =>
            bestSiblingExprChars? proseClippedSegments cachedExprChars i text sc
          pieces := pieces.push (renderCompactExpr text selfChars? partnerChars? budget)
    | .goal indent ctx? naming? mvarId fallback =>
        let budget := budgetByIdx[i]!
        pieces := pieces.push (← renderCompactGoal indent ctx? naming? mvarId fallback budget)
    | .trace _ _ _ _ compact full? =>
        let budget := budgetByIdx[i]!
        pieces := pieces.push (clipHeadTailContent (full?.getD compact) budget)

  let candidate := String.join pieces.toList
  if fitsJsonStringBytes candidate maxJsonBytes then
    return some (candidate, true)
  else
    return some (clipHeadTailContent candidate innerBudget, true)

end Beam.LSP.Lib
