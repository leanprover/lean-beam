/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Lake.Toml.Grammar
import Lake.Toml.Load
import Lean.Data.Json

namespace Beam.Install.ClientConfig

open Lean Lake.Toml

private def readToml (path text : String) : IO Table := do
  match ← (loadToml (Parser.mkInputContext text path (normalizeLineEndings := false))).toBaseIO with
  | .ok table => return table
  | .error _ => throw <| IO.userError s!"refusing to edit invalid TOML at {path}"

private def sourceRange (ref : Syntax) : IO Syntax.Range := do
  let some range := ref.getRange? |
    throw <| IO.userError "missing TOML source range"
  return range

private def nextLine (text : String) (pos : String.Pos.Raw) : String.Pos.Raw := Id.run do
  let mut pos := pos
  while !pos.atEnd text do
    let c := pos.get text
    pos := pos.next text
    if c == '\n' then
      break
  return pos

private def replaceRange (text : String) (range : Syntax.Range) (replacement : String) : String :=
  String.Pos.Raw.extract text 0 range.start ++ replacement ++
    String.Pos.Raw.extract text range.stop text.rawEndPos

private def lineEnding (text : String) : String :=
  if (text.splitOn "\r\n").length > 1 then "\r\n" else "\n"

private def writeStdout (text : String) : IO Unit := do
  let stdout ← IO.getStdout
  stdout.putStr text
  stdout.flush

private partial def collectStdTables (stx : Syntax) (acc : Array Syntax) : Array Syntax :=
  let acc := if stx.isOfKind `Lake.Toml.stdTable then acc.push stx else acc
  stx.getArgs.foldl (fun acc child => collectStdTables child acc) acc

private def isCodexTargetHeader (table : Table) : Bool :=
  match table.find? `mcp_servers with
  | some (.table _ servers) =>
      match servers.find? (Name.mkSimple "lean-beam") with
      | some (.table _ server) => server.items.isEmpty
      | _ => false
  | _ => false

/-- Locate the explicit `[mcp_servers.lean-beam]` standard table header in the TOML CST so
    preceding subtables like `[mcp_servers.lean-beam.env]` cannot steal the insertion point. -/
private def findCodexHeaderRange (path text : String) : IO (Option Syntax.Range) := do
  let env ← mkEmptyEnvironment
  let ictx := Parser.mkInputContext text path (normalizeLineEndings := false)
  let s := toml.fn.run ictx { env, options := {} } {} (Parser.mkParserState ictx.inputString)
  if s.errorMsg.isSome || !ictx.atEnd s.pos then
    return none
  for header in collectStdTables s.stxStack.back #[] do
    let some range := header.getRange? | continue
    let slice := String.Pos.Raw.extract text range.start range.stop
    match ← (loadToml (Parser.mkInputContext slice path (normalizeLineEndings := false))).toBaseIO with
    | .ok table =>
        if isCodexTargetHeader table then
          return some range
    | .error _ => pure ()
  return none

def codexParallelTools (path snapshot : String) : IO Unit := do
  if snapshot == "-" then
    throw <| IO.userError s!"Codex MCP config disappeared during registration at {path}"
  let text ← IO.FS.readFile snapshot
  let config ← readToml path text
  let some (.table _ servers) := config.find? `mcp_servers |
    throw <| IO.userError s!"Codex MCP config lacks the lean-beam server table at {path}"
  let some (.table _ server) := servers.find? (Name.mkSimple "lean-beam") |
    throw <| IO.userError s!"Codex MCP config lacks the lean-beam server table at {path}"
  let some headerRange ← findCodexHeaderRange path text |
    throw <| IO.userError s!"Codex MCP config must use a standard table for lean-beam at {path}"
  let updated ← match server.find? `supports_parallel_tool_calls with
    | some (.boolean ref _) => pure <| replaceRange text (← sourceRange ref) "true"
    | some _ =>
      throw <| IO.userError s!"Codex lean-beam supports_parallel_tool_calls must be a boolean at {path}"
    | none =>
      let pos := nextLine text headerRange.stop
      let eol := lineEnding text
      let separator := if (pos.prev text).get text == '\n' then "" else eol
      pure <| replaceRange text ⟨pos, pos⟩ (separator ++ "supports_parallel_tool_calls = true" ++ eol)
  discard <| readToml path updated
  writeStdout updated

def claudeUserRegistration (path : String) : IO Unit := do
  let text ← IO.FS.readFile path
  let registration : Except String Bool := do
    let config ← (← Json.parse text).getObj?
    match config.get? "mcpServers" with
    | none => return false
    | some servers => return (← servers.getObj?).contains "lean-beam"
  match registration with
  | .ok present => IO.println (if present then "present" else "absent")
  | .error _ => throw <| IO.userError s!"refusing to edit invalid Claude Code MCP config at {path}"

end Beam.Install.ClientConfig
