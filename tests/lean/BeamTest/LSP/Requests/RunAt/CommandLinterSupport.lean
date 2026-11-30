/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
Author: Emilio J. Gallego Arias
-/

import Lean

open Lean Elab Command Linter

namespace BeamTest.LSP.Requests.RunAt.CommandLinterSupport

register_option linter.style.header : Bool := {
  defValue := false
  descr := "test header linter matching Mathlib's allowedHeaderParser + cmdPos check"
}

register_option linter.style.longLine : Bool := {
  defValue := false
  descr := "test long-line linter matching Mathlib's stx substring + FileMap column check"
}

register_option linter.style.emptyLine : Bool := {
  defValue := false
  descr := "test empty-line linter matching Mathlib's stx substring check"
}

register_option linter.semanticProbe : Bool := {
  defValue := false
  descr := "test semantic linter that runs on command probes"
}

/-- Position-sensitive parser guard that succeeds on line 1 and fails on line > 1, used to verify
that command-mode parse failures are classified directly from the shadow parse state. -/
def shadowPosFailCheck : Parser.Parser :=
  { fn := fun c s =>
      if (c.fileMap.toPosition s.pos).line > 1 then
        s.mkError "shadow parser rejected line > 1"
      else
        s
    info := Parser.epsilonInfo }

@[combinator_formatter shadowPosFailCheck]
def shadowPosFailCheck.formatter : PrettyPrinter.Formatter := pure ()

@[combinator_parenthesizer shadowPosFailCheck]
def shadowPosFailCheck.parenthesizer : PrettyPrinter.Parenthesizer := pure ()

syntax "shadow_pos_fail" shadowPosFailCheck : command

private partial def skipHeaderOptions (source : String) (pos : String.Pos.Raw) : String.Pos.Raw :=
  -- Match pinned Mathlib's `allowedHeaderParser`: only selected header options are permitted
  -- before the module docstring (not arbitrary options like `warningAsError`).
  let s := Lean.ParseImports.whitespace source { pos }
  let rest := String.Pos.Raw.extract source s.pos source.rawEndPos
  if rest.startsWith "set_option linter.style.header " then
    let afterLine :=
      match rest.splitOn "\n" with
      | line :: _ => ⟨s.pos.byteIdx + line.utf8ByteSize⟩
      | [] => s.pos
    skipHeaderOptions source afterLine
  else
    s.pos

private def testHeaderLinter : Linter where
  run := withSetOptionIn fun stx => do
    unless getLinterValue linter.style.header (← getLinterOptions) do
      return
    if (← get).messages.hasErrors then
      return
    let map ← getFileMap
    let s := Lean.ParseImports.main map.source (Lean.ParseImports.whitespace map.source {})
    let firstCmdPos := skipHeaderOptions map.source s.pos
    unless (← read).cmdPos == firstCmdPos do
      return
    unless stx.isOfKind ``Parser.Command.moduleDoc do
      Linter.logLint linter.style.header stx m!"missing module docstring before probe"

private def testLongLineLinter : Linter where
  run := withSetOptionIn fun stx => do
    unless getLinterValue linter.style.longLine (← getLinterOptions) do
      return
    if (← get).messages.hasErrors then
      return
    let some sub := stx.getSubstring? | return
    let fm ← getFileMap
    if (sub.splitOn "\n").any (fun line => 100 < (fm.toPosition line.stopPos).column) then
      Linter.logLint linter.style.longLine stx m!"line exceeds 100 chars"

private def testEmptyLineLinter : Linter where
  run := withSetOptionIn fun stx => do
    unless getLinterValue linter.style.emptyLine (← getLinterOptions) do
      return
    if (← get).messages.hasErrors then
      return
    let some sub := stx.unsetTrailing.getSubstring? | return
    if (sub.toString.trimAsciiEnd.copy.splitOn "\n\n").length > 1 then
      Linter.logLint linter.style.emptyLine stx m!"empty line inside command"

private def testSemanticLinter : Linter where
  run := withSetOptionIn fun stx => do
    unless getLinterValue linter.semanticProbe (← getLinterOptions) do
      return
    if stx.prettyPrint.pretty.contains "triggerSemanticLinter" then
      Linter.logLint linter.semanticProbe stx m!"semantic probe lint"

initialize
  addLinter testHeaderLinter
  addLinter testLongLineLinter
  addLinter testEmptyLineLinter
  addLinter testSemanticLinter

end BeamTest.LSP.Requests.RunAt.CommandLinterSupport
