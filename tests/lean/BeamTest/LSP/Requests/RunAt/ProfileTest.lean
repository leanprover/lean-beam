/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import BeamTest.LSP.Requests.Support
import BeamTest.LSP.Requests.RunAt.ProfileCostlyTest
import BeamTest.LSP.Requests.RunAt.ProfileContractsTest
import BeamTest.LSP.Requests.RunAt.ProfileSummaryTest

open Lean
open BeamTest.LSP.Scenario
open BeamTest.LSP.Requests.Support

namespace BeamTest.LSP.Requests.RunAt.ProfileTest

private def require (condition : Bool) (message : String) : IO Unit :=
  unless condition do throw <| IO.userError message

private def profileOf (result : Beam.LSP.RunAt.Result) : ScenarioM Beam.LSP.RunAt.Profile.Result := do
  let some profile := result.profile?
    | throw <| IO.userError s!"missing profile: {(toJson result).compress}"
  require (profile.elapsedNs > 0) "profile elapsed time must be positive"
  require (profile.spans.size <= Beam.LSP.RunAt.Profile.maxSpans) "profile exceeded span bound"
  require (!profile.truncated) "small profile unexpectedly hit a projection bound"
  require (profile.spans.all fun span => span.label?.all (·.length <= Beam.LSP.RunAt.Profile.maxLabelChars))
    "summary label exceeded its output bound"
  require (profile.initialThresholdMs == 1) "initial profiling threshold changed"
  for i in [:profile.spans.size] do
    let span := profile.spans[i]!
    require (span.startNs <= span.stopNs) "span stops before it starts"
    require (span.stopNs <= profile.elapsedNs)
      "span exceeds execution interval"
    if let some parent := span.parent? then
      require (parent < i) "span parent must precede child"
      require (profile.spans[parent]!.thread == span.thread) "parent crosses execution threads"
  return profile

private def hasCategory (profile : Beam.LSP.RunAt.Profile.Result) (category : String) : Bool :=
  profile.spans.any (·.category == category)

private def awaitResult (request : ReqHandle) : ScenarioM Beam.LSP.RunAt.Result := do
  let result : Beam.LSP.RunAt.Result ← awaitResponseAs request
  if let some profile := result.profile? then ProfileInvariants.checkResult profile
  return result

/-- Oversubscribed profiles must preserve later costly work, deterministic ties and ancestry. -/
def checkRetention : IO Unit := do
  let forced ← IO.mkRef false
  let label := MessageData.ofLazy (fun _ => do
    forced.set true
    pure <| Dynamic.mk (m!"unused")) (fun _ => false)
  let timed := fun cls start stop children => MessageData.trace
    { cls, startTime := start, stopTime := stop } label children
  let small := (Array.range (Beam.LSP.RunAt.Profile.maxSpans + 20)).map fun i =>
    MessageData.trace {cls := `small, tag := toString i, startTime := 1.1, stopTime := 1.18} label #[]
  -- A retained child keeps its enclosing same-thread span.
  let family := timed `parent 1.1 1.91 #[timed `largeChild 1.1 1.9 #[]]
  let root := timed `body 1.0 1.95 (small.push family)
  let traces := ({} : PersistentArray TraceElem).push {ref := .missing, msg := root}
  let late := ({} : PersistentArray TraceElem).push {ref := .missing, msg := timed `Kernel 1.7 1.95 #[]}
  let result := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{tid := 1, traces}, {tid := 2, traces := late}] ""
  ProfileInvariants.checkResult result
  require (result.truncated && result.spans.size == Beam.LSP.RunAt.Profile.maxSpans)
    "retention must respect the output cap and report omitted timed nodes"
  require (result.spans.any (·.category == "Kernel")) "late large root was starved"
  let some child := result.spans.find? (·.category == "largeChild")
    | throw <| IO.userError "large child was lost"
  let some parent := child.parent? | throw <| IO.userError "ancestor closure lost parent"
  require (result.spans[parent]!.category == "parent") "child was reparented incorrectly"
  let ties := result.spans.filter (·.category == "small")
  require (ties.map (·.tag) == (Array.range ties.size).map toString)
    "equal-duration retention must follow original order"
  for i in [:result.spans.size] do
    if let some parent := result.spans[i]!.parent? then
      require (parent < i && result.spans[parent]!.thread == result.spans[i]!.thread)
        "retention broke parent order or thread identity"
  -- Phase reservation competes with longer spans, includes ancestors and prefers the first tie.
  let phase := fun tag stop => MessageData.trace
    {cls := `Elab.def.maxSharing, tag, startTime := 1.5, stopTime := stop} label #[]
  let shortFamily := timed `phaseParent 1.5 1.51
    #[phase "shorter" 1.5005, phase "first" 1.501, phase "second" 1.501]
  let phaseResult := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{tid := 1, traces := ({} : PersistentArray TraceElem).push {
      ref := .missing, msg := timed `body 1.0 1.95 (small.push shortFamily)}}] ""
  ProfileInvariants.checkResult phaseResult
  require (phaseResult.truncated && phaseResult.spans.size == Beam.LSP.RunAt.Profile.maxSpans)
    "phase reservation must share the retained-span budget"
  let phaseIndices := (Beam.LSP.RunAt.Profile.select phaseResult.spans).phases
  let some index := phaseIndices.find? (fun i => phaseResult.spans[i]!.category == "Elab.def.maxSharing")
    | throw <| IO.userError "short phase missing from phase_spans under duration pressure"
  let reserved := phaseResult.spans[index]!
  require (reserved.tag == "first") "phase reservation must choose the largest, first equal observation"
  let some parent := reserved.parent? | throw <| IO.userError "phase reservation lost ancestor"
  let some ancestor := phaseResult.spans.findIdx? (·.category == "phaseParent")
    | throw <| IO.userError "low-ranked phaseParent was dropped"
  require (parent < index && parent == ancestor)
    "phase reservation must retain and reindex its ancestor"
  let phaseTies := phaseResult.spans.filter (·.category == "small")
  require (phaseTies.map (·.tag) == (Array.range phaseTies.size).map toString)
    "phase reservation changed duration-fill tie order"
  let wide := timed `body 1.0 1.95
    (Array.replicate (Beam.LSP.RunAt.Profile.maxVisited + 1) (m!"untimed"))
  let exhausted := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{tid := 1, traces := ({} : PersistentArray TraceElem).push {ref := .missing, msg := wide}},
      {tid := 2, traces := late}] ""
  ProfileInvariants.checkResult exhausted
  require (exhausted.truncated && exhausted.spans.any (·.category == "Kernel"))
    "visit exhaustion must remain truthful after reaching late roots"
  require (!(← forced.get)) "retention evaluated a lazy header"

def checkProjection : IO Unit := do
  let forced ← IO.mkRef false
  let label := MessageData.ofLazy (fun _ => do
    forced.set true
    pure <| Dynamic.mk (m!"expensive label")) (fun _ => false)
  let child : MessageData := .trace {
    cls := `child, startTime := 1.2, stopTime := 1.4, tag := "child"
  } label #[]
  let root : MessageData := .trace {
    cls := `root, startTime := 1.1, stopTime := 1.9, tag := "root"
  } label #[child]
  let state : TraceState := { tid := 7, traces := ({} : PersistentArray TraceElem).push { ref := .missing, msg := root } }
  let profile := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000 #[state] ""
  ProfileInvariants.checkResult profile
  require (profile.spans.size == 2 && profile.spans[1]!.parent? == some 0)
    "projection lost nested parent relation"
  require (profile.spans.all (·.thread == 7)) "projection lost thread identity"
  require (profile.spans.all (·.range?.isNone)) "projection invented a missing source location"
  require (!profile.truncated && profile.elapsedNs == 1_000_000_000) "unexpected projection summary"
  require (!(← forced.get)) "projection evaluated a lazy trace label"

  let wide : MessageData := .trace { cls := `root, startTime := 1.1, stopTime := 1.9 }
    label (Array.replicate (Beam.LSP.RunAt.Profile.maxSpans + 1) child)
  let bounded := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := ({} : PersistentArray TraceElem).push { ref := .missing, msg := wide } }] ""
  ProfileInvariants.checkResult bounded
  require (bounded.truncated && bounded.spans.size == Beam.LSP.RunAt.Profile.maxSpans)
    "wide profile exceeded response budget or omitted truncation"
  let deep := (List.range (Beam.LSP.RunAt.Profile.maxDepth + 1)).foldl (fun msg _ => .group msg) root
  let depthBounded := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := ({} : PersistentArray TraceElem).push { ref := .missing, msg := deep } }] ""
  ProfileInvariants.checkResult depthBounded
  require depthBounded.truncated "deep profile did not report truncation"
  let longLabels : MessageData := .trace {
    cls := Name.mkSimple ("".pushn 'c' 200), tag := "".pushn 't' 300
    startTime := 1.1, stopTime := 1.9
  } label #[]
  let clipped := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := ({} : PersistentArray TraceElem).push { ref := .missing, msg := longLabels } }] ""
  ProfileInvariants.checkResult clipped
  require (clipped.truncated && clipped.spans.size == 1 &&
      clipped.spans[0]!.category.length == 160 && clipped.spans[0]!.tag.length == 256)
    "label clipping was not bounded and reported independently of the span budget"
  let old : MessageData := .trace { cls := `inherited, startTime := 0.1, stopTime := 0.2 } label #[]
  let filtered := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := ({} : PersistentArray TraceElem).push { ref := .missing, msg := old } }] ""
  ProfileInvariants.checkResult filtered
  require filtered.spans.isEmpty "projection attributed pre-request work to the request"
  require (!(← forced.get)) "bounded projection evaluated lazy labels"

  -- Malformed and out-of-window intervals are dropped rather than leaking into a request's
  -- profile. A dropped node must not become a parent of its children.
  let badInterval : MessageData := .trace {
    cls := `reversed, startTime := 1.8, stopTime := 1.7
  } label #[child]
  let afterStop : MessageData := .trace {
    cls := `afterStop, startTime := 2.1, stopTime := 2.2
  } label #[]
  let mixed := ({} : PersistentArray TraceElem)
    |>.push { ref := .missing, msg := badInterval }
    |>.push { ref := .missing, msg := afterStop }
    |>.push { ref := .missing, msg := root }
  let intervalFiltered := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := mixed }] ""
  ProfileInvariants.checkResult intervalFiltered
  require (intervalFiltered.spans.map (·.category) == #["child", "root", "child"])
    "projection retained an invalid interval or discarded its valid child"
  require (intervalFiltered.spans[0]!.parent?.isNone &&
      intervalFiltered.spans[2]!.parent? == some 1)
    "an excluded interval changed the surviving parent relationships"
  require (!(← forced.get)) "interval filtering evaluated a lazy trace label"

  let mut manyTraces : PersistentArray TraceElem := {}
  for _ in [:Beam.LSP.RunAt.Profile.maxVisited + 1] do
    manyTraces := manyTraces.push { ref := .missing, msg := label }
  let visitBounded := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := manyTraces }] ""
  ProfileInvariants.checkResult visitBounded
  require (visitBounded.truncated && visitBounded.spans.isEmpty)
    "projection exceeded its visited-node budget"
  require (!(← forced.get)) "visited-node bounding evaluated a lazy trace label"

  -- Heartbeat values can accidentally lie inside a wall-clock interval. Their recorded options,
  -- not those numeric bounds, determine whether they may be presented as milliseconds.
  let env ← mkEmptyEnvironment
  let wallContext : MessageDataContext := { env, mctx := {}, lctx := {}, opts := {} }
  let heartbeatContext := { wallContext with
    opts := ({} : Options).setBool `trace.profiler.useHeartbeats true }
  let wallChild := MessageData.withContext wallContext child
  let heartbeatNode := MessageData.withContext heartbeatContext <|
    .trace { cls := `heartbeat, startTime := 1.1, stopTime := 1.9 } label #[wallChild]
  let clocks := ({} : PersistentArray TraceElem)
    |>.push { ref := .missing, msg := heartbeatNode }
    |>.push { ref := .missing, msg := .withContext wallContext root }
  let clockFiltered := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := clocks }] ""
  ProfileInvariants.checkResult clockFiltered
  require (clockFiltered.truncated && clockFiltered.spans.map (·.category) == #["child", "root", "child"])
    "projection interpreted heartbeat values as seconds or lost a wall-clock descendant"
  require (clockFiltered.spans[0]!.parent?.isNone && clockFiltered.spans[2]!.parent? == some 1)
    "an omitted clock scope changed retained parent relationships"
  require (!(← forced.get)) "clock filtering evaluated a lazy trace label"

  let original : Options := ({} : Options)
    |>.setBool `trace.profiler false
    |>.set `trace.profiler.threshold (7 : Nat)
    |>.setBool `trace.profiler.useHeartbeats true
    |>.set `trace.profiler.output ("original.profiler.output" : String)
    |>.setBool `trace.profiler.serve true
    |>.set `pp.width (41 : Nat)
  let changed := (Beam.LSP.RunAt.Profile.options original).set `pp.width (72 : Nat)
  let restored := Beam.LSP.RunAt.Profile.restoreOptions original changed
  require (!trace.profiler.get restored &&
      restored.get (α := Nat) `trace.profiler.threshold 0 == 7 &&
      restored.get (α := Bool) `trace.profiler.useHeartbeats false &&
      restored.get? (α := String) `trace.profiler.output == some "original.profiler.output" &&
      restored.get (α := Bool) `trace.profiler.serve false)
    "option restoration did not restore every profiler option"
  require (restored.get (α := Nat) `pp.width 0 == 72) "option restoration discarded command option changes"

  -- Command-mode shadow prefixes must rebase trace ranges back to snippet-relative UTF-16
  -- coordinates and reject syntax originating from the prefix or a foreign string.
  let shadowPrefix := "import Init\n/-! header -/\n"
  let snippet := "-- éα😀 tok\nexample : True := trivial"
  let shadow := shadowPrefix ++ snippet
  let offset := shadowPrefix.rawEndPos
  let mkOriginalRef (src : String) (start stop : String.Pos.Raw) (val : String) : Syntax :=
    let lead : Substring.Raw := { str := src, startPos := start, stopPos := start }
    let trail : Substring.Raw := { str := src, startPos := stop, stopPos := stop }
    Syntax.atom (.original lead start trail stop) val
  let tokOffset : String.Pos.Raw := ⟨offset.byteIdx + ("-- éα😀 ".utf8ByteSize)⟩
  let tokEnd : String.Pos.Raw := ⟨tokOffset.byteIdx + 3⟩
  let exOffset : String.Pos.Raw := ⟨offset.byteIdx + ("-- éα😀 tok\n".utf8ByteSize)⟩
  let exEnd : String.Pos.Raw := ⟨exOffset.byteIdx + 7⟩
  let foreignSrc := String.ofList (List.replicate shadow.utf8ByteSize 'x')
  let shadowTraces := ({} : PersistentArray TraceElem)
    |>.push { ref := mkOriginalRef shadow tokOffset tokEnd "tok", msg := root }
    |>.push { ref := mkOriginalRef shadow exOffset exEnd "example", msg := root }
    |>.push { ref := mkOriginalRef shadow ⟨7⟩ ⟨11⟩ "Init", msg := root }
    |>.push { ref := mkOriginalRef foreignSrc tokOffset tokEnd "tok", msg := root }
  let shadowProjected := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := shadowTraces }] snippet (shadow? := some (shadow, offset))
  -- `"-- éα😀 "` is 8 UTF-16 code units (`-`, `-`, ` `, `é`, `α`, surrogate pair for `😀`, ` `).
  let expectedTokRange : Lean.Lsp.Range :=
    { start := { line := 0, character := 8 }, «end» := { line := 0, character := 11 } }
  let expectedExRange : Lean.Lsp.Range :=
    { start := { line := 1, character := 0 }, «end» := { line := 1, character := 7 } }
  let rootSpans := shadowProjected.spans.filter (·.category == "root")
  require (rootSpans.size == 4) "shadow projection lost expected root spans"
  require (rootSpans[0]!.range? == some expectedTokRange)
    s!"shadow projection failed UTF-16 rebasing: got {repr rootSpans[0]!.range?}"
  require (rootSpans[1]!.range? == some expectedExRange)
    s!"shadow projection failed line rebasing: got {repr rootSpans[1]!.range?}"
  require (rootSpans[2]!.range?.isNone)
    "shadow projection leaked a span from the document prefix"
  require (rootSpans[3]!.range?.isNone)
    "shadow projection accepted a span from a foreign string"

  -- Large shadows (> 8192 bytes) keep ranges matching the full shadow source and reject
  -- equal-length foreign sources that happen to share the trailing `\n` + probe suffix.
  let largePrefixA := "-- " ++ String.ofList (List.replicate 9000 'a') ++ "\n"
  let largePrefixB := "-- " ++ String.ofList (List.replicate 9000 'b') ++ "\n"
  let largeShadow := largePrefixA ++ snippet
  let collidingForeign := largePrefixB ++ snippet
  let largeOffset := largePrefixA.rawEndPos
  let largeTokOffset : String.Pos.Raw := ⟨largeOffset.byteIdx + ("-- éα😀 ".utf8ByteSize)⟩
  let largeTokEnd : String.Pos.Raw := ⟨largeTokOffset.byteIdx + 3⟩
  let largeTraces := ({} : PersistentArray TraceElem)
    |>.push { ref := mkOriginalRef largeShadow largeTokOffset largeTokEnd "tok", msg := root }
    |>.push { ref := mkOriginalRef collidingForeign largeTokOffset largeTokEnd "tok", msg := root }
  let largeProjected := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := largeTraces }] snippet (shadow? := some (largeShadow, largeOffset))
  let largeRootSpans := largeProjected.spans.filter (·.category == "root")
  require (largeRootSpans.size == 2) "large shadow projection lost expected spans"
  require (largeRootSpans[0]!.range? == some expectedTokRange)
    s!"genuine large shadow lost snippet range: got {repr largeRootSpans[0]!.range?}"
  require (largeRootSpans[1]!.range?.isNone)
    "large shadow accepted a range from a colliding foreign source"

  -- The 8192-byte snippet limit applies to the submitted text before CRLF normalization.
  let crlfOverLimitSubmitted := String.ofList (List.replicate 8190 'a') ++ "\r\n\r\n"
  let crlfNormalized := crlfOverLimitSubmitted.crlfToLf
  require (crlfOverLimitSubmitted.utf8ByteSize == 8194 && crlfNormalized.utf8ByteSize == 8192)
    "unexpected CRLF limit fixture sizes"
  let overLimitShadow := shadowPrefix ++ crlfNormalized
  let overLimitTrace := ({} : PersistentArray TraceElem).push
    { ref := mkOriginalRef overLimitShadow offset ⟨offset.byteIdx + 4⟩ "aaaa", msg := root }
  let overLimitProjected := Beam.LSP.RunAt.Profile.collect 1000000000 2000000000
    #[{ state with traces := overLimitTrace }] crlfNormalized
    (shadow? := some (overLimitShadow, offset))
    (submittedByteSize := crlfOverLimitSubmitted.utf8ByteSize)
  let overLimitRoots := overLimitProjected.spans.filter (·.category == "root")
  require (overLimitRoots.size == 1 && overLimitRoots[0]!.range?.isNone)
    "snippet byte limit was not enforced before CRLF normalization"

def checkProofs : ScenarioM Unit := do
  let doc ← openDoc "tests/scenario/docs/ProfileProof.lean"
  syncDoc doc
  let complete ← sendRunAt doc {
    line := 25, character := 2, text := "profile_left; profile_right; trivial", profile := true
  }
  let result ← awaitResult complete
  require (result.success && result.proofState?.any (·.goals.isEmpty)) "whole proof did not solve"
  let profile ← profileOf result
  require (profile.spans.any (·.label?.isSome)) "profile summary did not render a selected header"
  require (hasCategory profile "beam.profile.left" && hasCategory profile "beam.profile.right")
    "whole proof must include both tactic phases"
  require (result.traces.isEmpty) "profile should not pretty-print the trace tree"

  let multiline ← sendRunAt doc {
    line := 25, character := 2
    text := "-- a complete proof block\nprofile_left\nhave h : True ∧ True := by\n  constructor\n  · trivial\n  · trivial\nprofile_right\nexact h.1"
    profile := true
  }
  let multilineResult ← awaitResult multiline
  require (multilineResult.success && multilineResult.proofState?.any (·.goals.isEmpty))
    "multiline proof with nested goals failed"

  let failed ← sendRunAt doc {
    line := 25, character := 2, text := "profile_left; exact (0 : Nat)", profile := true,
    storeHandle := true
  }
  let failure ← awaitResult failed
  require (!failure.success && failure.handle?.isNone &&
      failure.messages.any (·.severity == .error)) "expected semantic proof failure with rollback"
  require (failure.proofState?.map (·.goals.map (·.target)) == some #["True"])
    "profiled failure did not restore the original goal"
  let failureProfile ← profileOf failure
  require (hasCategory failureProfile "beam.profile.left") "failure lost execution evidence on rollback"

  let left ← sendRunAt doc {
    line := 25, character := 2, text := "profile_left; trivial", profile := true
  }
  let right ← sendRunAt doc {
    line := 25, character := 2, text := "profile_right; trivial", profile := true
  }
  let ordinary ← sendRunAt doc {
    line := 25, character := 2, text := "profile_check_off; profile_left; trivial"
  }
  let leftProfile ← profileOf (← awaitResult left)
  let rightProfile ← profileOf (← awaitResult right)
  let ordinaryResult ← awaitResult ordinary
  require (hasCategory leftProfile "beam.profile.left" && !hasCategory leftProfile "beam.profile.right")
    "concurrent right probe leaked into left profile"
  require (hasCategory rightProfile "beam.profile.right" && !hasCategory rightProfile "beam.profile.left")
    "concurrent left probe leaked into right profile"
  require (ordinaryResult.success && ordinaryResult.profile?.isNone)
    "concurrent profiling attached profiler output to the ordinary request"

  -- Exercise real tactic elaboration in a multi-step proof, in addition to synthetic timed scopes.
  let realProof ← sendRunAt doc {
    line := 25, character := 2
    text := "have h : (1 : Nat) + 1 = 2 := by decide\nhave hp : True := trivial\nexact hp"
    profile := true
  }
  let realResult ← awaitResult realProof
  require (realResult.success && realResult.proofState?.any (·.goals.isEmpty))
    "profiled multi-tactic proof did not solve the goal"
  discard <| profileOf realResult

  -- The instrumentation option must not change behavior at a term placeholder.
  let placeholderUnprofiled ← sendRunAt doc {
    line := 35, character := 10, text := "exact 1"
  }
  let placeholderProfiled ← sendRunAt doc {
    line := 35, character := 10, text := "exact 1", profile := true
  }
  let plainHoleResult ← awaitResult placeholderUnprofiled
  let profiledHoleResult ← awaitResult placeholderProfiled
  require (plainHoleResult.success && profiledHoleResult.success &&
      plainHoleResult.proofState?.map (·.goals.map (·.target)) ==
        profiledHoleResult.proofState?.map (·.goals.map (·.target)))
    "profiling changed the proof state selected at a term placeholder"
  discard <| profileOf profiledHoleResult

  let mint ← sendRunAt doc {
    line := 25, character := 2, text := "profile_left", profile := true, storeHandle := true
  }
  let minted ← awaitResult mint
  let some handle := minted.handle? | throw <| IO.userError "missing profiled proof handle"
  let failedContinuation ← runWithHandle doc handle {
    text := "profile_right; exact (0 : Nat)", profile := true, storeHandle := true
  }
  let failedResult ← awaitResult failedContinuation
  require (!failedResult.success && failedResult.handle?.isNone &&
      failedResult.proofState?.map (·.goals.map (·.target)) == some #["True"])
    "failed profiled continuation did not roll back"
  require (hasCategory (← profileOf failedResult) "beam.profile.right")
    "failed profiled continuation lost timing evidence"
  for linear in [false, true] do
    ProfileContractsTest.expectProfileRequired <| ← runWithHandle doc handle {
      text := "profile_check_off; trivial", linear }
  let next ← runWithHandle doc handle { text := "profile_right; trivial", profile := true }
  let nextProfile ← profileOf (← awaitResult next)
  require (hasCategory nextProfile "beam.profile.right" && !hasCategory nextProfile "beam.profile.left")
    "profiled continuation reported parent work"

  let plainRoot ← sendRunAt doc {
    line := 25, character := 2, text := "profile_check_off; trivial"
  }
  let plainRootResult ← awaitResult plainRoot
  require (plainRootResult.success && plainRootResult.profile?.isNone) "real proof state was modified"
  let parseFailure ← sendRunAt doc { line := 25, character := 2, text := "(", profile := true }
  let parsed ← awaitResult parseFailure
  require (!parsed.success && parsed.profile?.isNone) "parse failure must not claim execution evidence"
  closeDoc doc

def checkSourceOptions : ScenarioM Unit := do
  let doc ← openDoc "tests/scenario/docs/ProfileProof.lean"
  syncDoc doc
  for (option, value) in [
      ("trace.profiler.threshold", "1000"),
      ("trace.profiler", "false"),
      ("trace.profiler.useHeartbeats", "true")] do
    -- Exercise actual Lean option scopes on both tactic and asynchronous command producers.
    for command in [false, true] do
      let body := s!"set_option {option} {value} in\n  profile_left\nprofile_right\ntrivial"
      let text := if command then
          s!"set_option {option} {value} in\nexample : True := by profile_left; trivial"
        else body
      let result ← awaitResult <| ← sendRunAt doc {
        line := if command then 22 else 25, character := if command then 0 else 2
        text, profile := true, storeHandle := true
      }
      require result.success s!"source option changed probe result: {option}"
      let some profile := result.profile? | throw <| IO.userError "source option lost wall-clock total"
      require (profile.elapsedNs > 0 && profile.initialThresholdMs == 1)
        "source option changed initial settings or independent wall-clock total"
      require (!hasCategory profile "beam.profile.left")
        "source-suppressed or heartbeat scope was presented as wall-clock timing"
      if !command then
        require (hasCategory profile "beam.profile.right") "source scope leaked into later timing"
      let some handle := result.handle? | throw <| IO.userError "missing option-scope continuation"
      let text := if command then "profile_check_command" else "profile_check_off"
      ProfileContractsTest.expectProfileRequired <| ← runWithHandle doc handle { text }
      let continued ← awaitResult <| ← runWithHandle doc handle {
        text := if command then "#check Nat" else "profile_right"
        profile := true
      }
      require (continued.success && continued.profile?.isSome && continued.traces.isEmpty)
        "profiled continuation was unavailable after a rejected unprofiled call"
      if !command then
        require (hasCategory (← profileOf continued) "beam.profile.right")
          "source option suppressed the next request's profiling"
      releaseHandle doc handle
  closeDoc doc

def checkCommands : ScenarioM Unit := do
  let doc ← openDoc "tests/scenario/docs/ProfileProof.lean"
  syncDoc doc
  -- Re-elaborate the declaration already present in the synced file at its start position.
  -- The preceding snapshot must not include that declaration or unrelated later work.
  let existing ← sendRunAt doc {
    line := 27, character := 0
    text := "theorem existingProfiledDeclaration : True ∧ True := by\n  constructor\n  · profile_left\n    trivial\n  · profile_right\n    trivial"
    profile := true
  }
  let existingResult ← awaitResult existing
  require existingResult.success "profiling an existing declaration used the wrong snapshot"
  let existingProfile ← profileOf existingResult
  require (hasCategory existingProfile "beam.profile.left" && hasCategory existingProfile "beam.profile.right")
    "existing declaration omitted part of its tactic breakdown"
  let theoremReq ← sendRunAt doc {
    line := 22, character := 0
    text := "theorem profiledWholeTheorem : True := by\n  profile_left\n  profile_right\n  trivial"
    profile := true, storeHandle := true
  }
  let result ← awaitResult theoremReq
  require result.success "whole theorem profiling failed"
  let profile ← profileOf result
  require (hasCategory profile "beam.profile.left" && hasCategory profile "beam.profile.right")
    "whole theorem omitted asynchronous proof body"
  require (profile.spans.any (·.range?.isSome))
    "shadow-prefixed command probe dropped all snippet ranges"
  require (profile.spans.all fun span =>
      span.range?.all (fun r => r.start.line < 4 && r.end.line < 4))
    "shadow-prefixed command probe leaked document-relative line numbers into profile ranges"
  let some handle := result.handle? | throw <| IO.userError "missing command handle"
  let check ← runWithHandle doc handle { text := "profile_check_command" }
  ProfileContractsTest.expectProfileRequired check
  let continued ← runWithHandle doc handle {
    text := "example : True := by profile_right; trivial", profile := true
  }
  let continuationProfile ← profileOf (← awaitResult continued)
  require (!hasCategory continuationProfile "beam.profile.left") "command handle retained old task traces"
  let failed ← sendRunAt doc {
    line := 22, character := 0
    text := "theorem profiledFailedTheorem : False := by\n  profile_left\n  trivial"
    profile := true, storeHandle := true
  }
  let failure ← awaitResult failed
  require (!failure.success && failure.handle?.isNone) "expected failed async theorem with rollback"
  require (hasCategory (← profileOf failure) "beam.profile.left") "failed theorem lost async profile"
  let source ← IO.FS.readFile "tests/scenario/docs/ProfileProof.lean"
  let some (_, annotatedLine) := source.splitOn "\n" |>.zipIdx |>.find? (fun (text, _) =>
      text.startsWith "/-- Profiling includes this documentation")
    | throw <| IO.userError "missing annotated declaration start"
  let annotated ← awaitResult <| ← sendRunAt doc {
    line := annotatedLine, character := 0
    text := "/-- Profiling includes this documentation and attribute when the full command is submitted. -/\n@[simp]\ntheorem profiledAnnotatedDeclaration (n : Nat) : n + 0 = n := by\n  rfl"
    profile := true
  }
  require annotated.success "profiling a documented/attributed declaration used the wrong snapshot"
  let _ ← profileOf annotated

  -- End-to-end large-shadow (> 8,192 bytes) profiled command + handle continuation:
  -- verifies real parser/elaborator preserve shadow provenance and snippet-relative ranges.
  let padLine := "-- " ++ String.ofList (List.replicate 80 'p') ++ "\n"
  let padCount := 120
  let largePad := String.join (List.replicate padCount padLine)
  require (largePad.utf8ByteSize > 8192) "large-shadow integration padding must exceed 8,192 bytes"
  changeDoc doc { line := 22, character := 0, insert := largePad }
  syncDoc doc
  let largeReq ← sendRunAt doc {
    line := 22 + padCount, character := 0
    text := "theorem largeShadowProfiled : True := by\n  profile_left\n  profile_right\n  trivial"
    profile := true, storeHandle := true
  }
  let largeResult ← awaitResult largeReq
  require largeResult.success "large-shadow profiled command failed"
  let largeProfile ← profileOf largeResult
  require (hasCategory largeProfile "beam.profile.left" && hasCategory largeProfile "beam.profile.right")
    "large-shadow profiled command omitted tactic breakdown"
  require (largeProfile.spans.any (·.range?.isSome))
    "large-shadow profiled command dropped all snippet ranges"
  require (largeProfile.spans.all fun span =>
      span.range?.all (fun r => r.start.line < 4 && r.end.line < 4))
    "large-shadow profiled command leaked document-relative lines into profile ranges"
  let some largeHandle := largeResult.handle?
    | throw <| IO.userError "missing handle from large-shadow profiled command"
  let largeCont ← runWithHandle doc largeHandle {
    text := "example : True := by\n  profile_right\n  trivial"
    profile := true
  }
  let largeContResult ← awaitResult largeCont
  require largeContResult.success "large-shadow profiled handle continuation failed"
  let largeContProfile ← profileOf largeContResult
  require (hasCategory largeContProfile "beam.profile.right" && !hasCategory largeContProfile "beam.profile.left")
    "large-shadow handle continuation reported unexpected tactic categories"
  require (largeContProfile.spans.any (·.range?.isSome))
    "large-shadow handle continuation dropped all snippet ranges"
  require (largeContProfile.spans.all fun span =>
      span.range?.all (fun r => r.start.line < 3 && r.end.line < 3))
    "large-shadow handle continuation leaked shadow-relative lines into profile ranges"
  releaseHandle doc largeHandle
  closeDoc doc

def checkCancellationAndStaleness : ScenarioM Unit := do
  let doc ← openDoc "tests/scenario/docs/SlowPoll.lean"
  syncDoc doc
  let request ← sendRunAt doc { line := 28, character := 2, text := "poll_sleep_tac", profile := true }
  IO.sleep 100
  cancelReq request
  expectErrorContains request <| Json.mkObj [("code", toJson "requestCancelled")]
  let survivor ← sendRunAt doc { line := 28, character := 2, text := "custom_trivial", profile := true }
  require (← awaitResult survivor).success "cancelled profile affected the next probe"
  let theoremRequest ← sendRunAt doc {
    line := 25, character := 0
    text := "example : True := by poll_sleep_tac", profile := true
  }
  IO.sleep 100
  cancelReq theoremRequest
  expectErrorContains theoremRequest <| Json.mkObj [("code", toJson "requestCancelled")]
  let theoremSurvivor ← sendRunAt doc {
    line := 25, character := 0, text := "example : True := by trivial", profile := true
  }
  require (← awaitResult theoremSurvivor).success "cancelled async profile affected the next theorem"
  let stale ← sendRunAt doc { line := 28, character := 2, text := "poll_sleep_tac", profile := true }
  IO.sleep 100
  changeDoc doc { line := 0, character := 0, insert := "\n" }
  expectContentModified stale
  closeDoc doc

def run : ScenarioM Unit := do
  ProfileInvariants.checkMalformed
  checkProjection
  checkRetention
  ProfileCostlyTest.run
  ProfileContractsTest.run
  ProfileSummaryTest.run
  checkProofs
  checkSourceOptions
  checkCommands
  checkCancellationAndStaleness

end BeamTest.LSP.Requests.RunAt.ProfileTest
