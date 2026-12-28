#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Compare Lake replay with batch builds after unchanged and edited checkpoints (#466)."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

Case = runpy.run_path(str(Path(__file__).with_name("test-save-import-basis.py")))["Case"]
REPO = Path(__file__).resolve().parents[1]
RUNTIME_ONLY = ("B", "Mixed", "MetaAllHidden", "HiddenMetaAll", "PrivateMetaAll", "MetaPrivate")
FULL_LEAN = ("Runtime", "AllPrivate", "DirectAll", "Revisit", "Plain")
NATIVE = RUNTIME_ONLY + FULL_LEAN
METRIC_MODULES = ("Repro.Q", "Repro.ModuleQ")
MODULES = [f"Repro.{name}" for name in NATIVE] + ["Repro.W", *METRIC_MODULES]
LAKEFILE = """name = "repro"
defaultTargets = ["Repro"]

[[require]]
name = "dep"
path = "dep"

[[lean_lib]]
name = "Repro"

[[lean_exe]]
name = "runB"
root = "RunB"

[[lean_exe]]
name = "runRuntime"
root = "RunRuntime"
"""
Q_PREFIX = """import Repro.Metric
theorem succ_nonzero (n : Nat) : Nat.succ n ≠ 0 := by
  exact Nat.succ_ne_zero n
"""
FILES = {
    "dep/lakefile.toml": 'name = "dep"\n[[lean_lib]]\nname = "Leaf"\n',
    "dep/Leaf.lean": "theorem leaf : True := sorry\n",
    "Repro.lean": "module\npublic import Repro.B\npublic import Repro.W\n",
    "Repro/A.lean": "module\nmeta import Lean\npublic def a : Nat := 1\n",
    "Repro/B.lean": "module\npublic import Repro.A\npublic def b : Nat := a + 1\n",
    # The hidden path through A and the visible meta path meet at Lean.
    "Repro/Mixed.lean": "module\nmeta import Lean\nimport Repro.A\npublic def mixed := a\n",
    "Repro/UsesLean.lean": "module\npublic import Lean\n",
    # Following a meta import through an import-all edge still makes ordinary descendants
    # compile-time only. The other path loads Lean's IR solely in the server.
    "Repro/MetaAllHidden.lean": "module\nmeta import all Repro.UsesLean\nimport Repro.A\npublic def m := 1\n",
    "Repro/HiddenMetaAll.lean": "module\nimport Repro.A\nmeta import all Repro.UsesLean\npublic def n := 1\n",
    "Repro/Private.lean": "module\nimport Lean\n",
    "Repro/PrivateMetaAll.lean": "module\nmeta import all Repro.Private\nimport Repro.A\npublic def p := 1\n",
    "Repro/MetaPrivate.lean": "module\nmeta import Repro.Private\npublic def h := 1\n",
    # Positive controls. Direct meta import all loads Lean itself in both phases.
    "Repro/DirectAll.lean": "module\nmeta import all Lean\npublic def d := 1\n",
    "Repro/AllPrivate.lean": "module\nimport all Repro.Private\nimport Repro.A\npublic def t := 1\n",
    "Repro/Runtime.lean": "module\nmeta import Lean\nimport Repro.UsesLean\npublic def r := Lean.Name.toString `Repro.Runtime\n",
    # On the second visit, propagate the incoming path, not the merged meta requirement.
    "Repro/Revisit.lean": "module\nmeta import Repro.Private\nimport all Repro.Private\npublic def v := 1\n",
    "Repro/Plain.lean": "import Lean\ndef plain := 1\n",
    "RunB.lean": "module\nimport Repro.B\npublic def main : IO Unit := IO.println b\n",
    "RunRuntime.lean": "module\nimport Repro.Runtime\npublic def main : IO Unit := IO.println r\n",
    "Repro/W.lean": """module
public theorem w (n : Nat) : n = n := sorry
public def u (n m : Nat) : Nat := n
""",
    # A recorded metric without any lint warnings isolates the two persistent extensions.
    "Repro/Metric.lean": """module
public import Lean
open Lean Lean.Linter Lean.Elab.Command
def countDecl : Linter where
  run stx := do
    if stx.getKind == ``Lean.Parser.Command.declaration then
      logCodeQualityEntry { name := "countDecl", source := .module (← getMainModule), value := .scalar 1.0 }
initialize addLinter countDecl

elab "#checkpoint_messages" : command => do
  let msg : Message := {
    fileName := (← read).fileName, pos := ⟨1, 0⟩, severity := .warning, data := "already reported"
  }
  let log := (MessageLog.empty.add msg).markAllReported
  let log := log.add {msg with isSilent := true, data := "silent"}
  let log := log.add {msg with severity := .information, data := "visible child\\ncontinued"}
  let diagnostics ← Language.Snapshot.Diagnostics.ofMessageLog log
  logSnapshotTask <| Language.SnapshotTask.finished none (.mk { diagnostics } #[])
""",
    "Repro/ModuleQ.lean": "module\nmeta import Repro.Metric\npublic def item := 1\n",
    "Repro/Q.lean": Q_PREFIX + """#check succ_nonzero
#checkpoint_messages
""",
}


def metric_entries(output):
    # Lake prints a stream of pretty-printed JSON values, one per entry.
    decoder = json.JSONDecoder()
    entries = []
    remaining = output.strip()
    while remaining:
        entry, end = decoder.raw_decode(remaining)
        entries.append(entry)
        remaining = remaining[end:].lstrip()
    return entries


def count_decl(module):
    return {"name": "countDecl", "source": {"module": {"name": module}},
            "value": {"scalar": {"value": 1}}}


def replay_log(case, module):
    path = case.root / ".lake/build/lib/lean" / (module.replace(".", "/") + ".trace")
    # Batch traces also include a trace-level compiler invocation. Beam never ran it.
    return [entry for entry in json.loads(path.read_text())["log"] if entry["level"] != "trace"]


def observe(case):
    # A silent rebuild would hide the bug. Check the actual replay before running lint.
    replay = case.lake_run("build", "--no-build", *MODULES)
    messages = (replay.stdout + replay.stderr).splitlines()
    logs = {module: replay_log(case, module) for module in MODULES}
    wfail = case.lake_run("build", "--no-build", "--wfail", "Repro.W", check=False)
    lint = case.lake_run("lint", "--builtin-only", "Repro.W", check=False)
    metrics = {module: metric_entries(case.lake_run("lint", "--code-quality", module).stdout)
               for module in METRIC_MODULES}
    initializers = {}
    artifacts = {}
    build = case.root / ".lake/build"
    for name in NATIVE:
        source = (build / f"ir/Repro/{name}.c").read_bytes()
        ilean = (build / f"lib/lean/Repro/{name}.ilean").read_bytes()
        artifacts[f"{name}.c"] = hashlib.sha256(source).hexdigest()
        artifacts[f"{name}.ilean"] = hashlib.sha256(ilean).hexdigest()
        initializers[name] = [line.strip() for line in source.decode().splitlines()
                              if line.strip().startswith(("lean_initialize(", "lean_initialize_runtime_module("))]
    return {
        "logs": logs,
        "warnings": sorted(line for line in messages if line.startswith("warning:")),
        "info": [line for line in messages if line.startswith("info:")],
        "wfail": wfail.returncode,
        "lint": (lint.returncode, "unusedVariables" in lint.stdout + lint.stderr),
        "metrics": metrics,
        "artifacts": artifacts,
        "initializers": initializers,
    }


def compare(case, saved):
    # Positive control in this disposable project only. Rebuild the same sources from scratch.
    for module in MODULES:
        (case.root / ".lake/build/lib/lean" / (module.replace(".", "/") + ".trace")).unlink()
    case.lake_run("build", *MODULES)
    rebuilt = observe(case)
    differences = [f"{key}: batch {value!r}, saved {saved[key]!r}"
                   for key, value in rebuilt.items() if saved[key] != value]
    if differences:
        raise AssertionError("checkpoint changed Lake results after save\n" + "\n".join(differences))
    return rebuilt


def dependency_warnings(case):
    replay = case.lake_run("build", "--no-build", "Leaf")
    return [line for line in (replay.stdout + replay.stderr).splitlines() if line.startswith("warning:")]


def check(case):
    case.project(FILES, lakefile=LAKEFILE)
    # Lake reports names relative to the owning package, even from the workspace root.
    case.lake_run("build", "Leaf")
    package_log = dependency_warnings(case)
    assert len(package_log) == 1 and package_log[0].startswith("warning: Leaf.lean:"), package_log
    case.lake_run("build", *MODULES)
    batch = observe(case)
    assert len(batch["warnings"]) == 2 and any("sorry" in w for w in batch["warnings"]), batch
    assert len(batch["info"]) == 2 and "succ_nonzero" in batch["info"][0], batch
    assert "visible child" in batch["info"][1], batch
    assert batch["wfail"] == 1 and batch["lint"] == (1, True), batch
    assert batch["metrics"] == {m: [count_decl(m)] for m in METRIC_MODULES}, batch
    assert batch["logs"]["Repro.Q"][-1] == {
        "level": "info", "message": "Repro/Q.lean:1:0: visible child\ncontinued",
    }, batch
    for name in RUNTIME_ONLY:
        assert batch["initializers"][name] == ["lean_initialize_runtime_module();"], batch
    for name in FULL_LEAN:
        assert batch["initializers"][name] == ["lean_initialize();"], batch

    with case.owner():
        for module in MODULES:
            case.ok("close-save", module.replace(".", "/") + ".lean")
        case.ok("save", "dep/Leaf.lean")
    assert dependency_warnings(case) == package_log
    saved = observe(case)
    # Link and run consumers of both kinds of saved C output before the batch rebuild.
    for exe, expected in (("runB", "2"), ("runRuntime", "Repro.Runtime")):
        result = case.lake_run("-q", "exe", exe)
        assert result.stdout.strip() == expected, (exe, result.stdout, result.stderr)
    rebuilt = compare(case, saved)
    assert rebuilt == batch, (batch, rebuilt)

    # Replacing a checkpoint must drop the old warnings and info, and collect every
    # command's metric exactly once even when the document is saved twice.
    with case.owner():
        case.ok("sync", "Repro/W.lean")
        case.ok("sync", "Repro/Q.lean")
        # Keep the first declaration so the worker can reuse its metric after the edit.
        case.write({"Repro/W.lean": "module\npublic def u (n : Nat) : Nat := n\n",
                    "Repro/Q.lean": Q_PREFIX + "def second := 2\n#check second\n"})
        case.ok("close-save", "Repro/W.lean")
        case.ok("sync", "Repro/Q.lean")
        case.ok("save", "Repro/Q.lean")
        case.ok("close-save", "Repro/Q.lean")
    edited = compare(case, observe(case))
    assert not edited["warnings"] and edited["wfail"] == 0 and edited["lint"] == (0, False), edited
    assert len(edited["info"]) == 1 and "second" in edited["info"][0], edited
    assert edited["metrics"]["Repro.Q"] == [count_decl("Repro.Q")] * 2, edited


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--toolchain", default=(REPO / "lean-toolchain").read_text().strip())
    parser.add_argument("--installation", type=Path, default=os.getenv("BEAM_TEST_INSTALLATION"),
                        help="Beam installation (default: supplied toolchain's bundled Beam)")
    args = parser.parse_args()
    lean = Path(subprocess.check_output(["elan", "which", "lean"],
                                        env=dict(os.environ, ELAN_TOOLCHAIN=args.toolchain), text=True).strip())
    installation = (args.installation or lean.parents[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="beam-save-replay-") as tmp:
        case = Case(Path(tmp).resolve(), "replay", installation, {"lean": lean, "toolchain": args.toolchain})
        case.env["PATH"] = str(lean.parent) + os.pathsep + case.env["PATH"]
        check(case)


if __name__ == "__main__":
    main()
