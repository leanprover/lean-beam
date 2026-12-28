#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Compare Lake replay before and after a Beam checkpoint of unchanged sources (#466)."""

import argparse
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

Case = runpy.run_path(str(Path(__file__).with_name("test-save-import-basis.py")))["Case"]
REPO = Path(__file__).resolve().parents[1]
MODULES = ("Repro.B", "Repro.W", "Repro.Q")
FILES = {
    "Repro.lean": "module\npublic import Repro.B\npublic import Repro.W\n",
    "Repro/A.lean": "module\nmeta import Lean\npublic def a : Nat := 1\n",
    "Repro/B.lean": "module\npublic import Repro.A\npublic def b : Nat := a + 1\n",
    "Repro/W.lean": """module
public theorem w (n : Nat) : n = n := sorry
public def u (n m : Nat) : Nat := n
""",
    # A recorded metric without any lint warnings isolates the two persistent extensions.
    "Repro/Metric.lean": """import Lean
open Lean Lean.Linter Lean.Elab.Command
def countDecl : Linter where
  run stx := do
    if stx.getKind == ``Lean.Parser.Command.declaration then
      logCodeQualityEntry { name := "countDecl", source := .module (← getMainModule), value := .scalar 1.0 }
initialize addLinter countDecl
""",
    "Repro/Q.lean": """import Repro.Metric
theorem succ_nonzero (n : Nat) : Nat.succ n ≠ 0 := by
  exact Nat.succ_ne_zero n
#check succ_nonzero
""",
}


def observe(case):
    # A silent rebuild would hide the bug. Check the actual replay before running lint.
    replay = case.lake_run("build", "--no-build", *MODULES)
    messages = (replay.stdout + replay.stderr).splitlines()
    wfail = case.lake_run("build", "--no-build", "--wfail", "Repro.W", check=False)
    lint = case.lake_run("lint", "--builtin-only", "Repro.W", check=False)
    quality = case.lake_run("lint", "--code-quality", "Repro.Q")
    c = (case.root / ".lake/build/ir/Repro/B.c").read_text()
    return {
        "warnings": sorted(line for line in messages if line.startswith("warning:")),
        "info": [line for line in messages if line.startswith("info:")],
        "wfail": wfail.returncode,
        "lint": (lint.returncode, "unusedVariables" in lint.stdout + lint.stderr),
        "metric": quality.stdout.count('"countDecl"'),
        "initializer": [line.strip() for line in c.splitlines() if line.strip().startswith("lean_initialize(")
                        or line.strip().startswith("lean_initialize_runtime_module(")],
    }


def check(case):
    case.project(FILES, lakefile='name = "repro"\ndefaultTargets = ["Repro"]\n[[lean_lib]]\nname = "Repro"\n')
    case.lake_run("build", *MODULES)
    batch = observe(case)
    assert len(batch["warnings"]) == 2 and any("sorry" in w for w in batch["warnings"]), batch
    assert len(batch["info"]) == 1 and "succ_nonzero" in batch["info"][0], batch
    assert batch["wfail"] == 1 and batch["lint"] == (1, True), batch
    assert batch["metric"] == 1 and batch["initializer"] == ["lean_initialize_runtime_module();"], batch

    with case.owner():
        for module in MODULES:
            case.ok("save", module.replace(".", "/") + ".lean")
    saved = observe(case)

    # Positive control in this disposable project only. Rebuilding restores the same evidence.
    for module in MODULES:
        (case.root / ".lake/build/lib/lean" / (module.replace(".", "/") + ".trace")).unlink()
    case.lake_run("build", *MODULES)
    rebuilt = observe(case)
    assert rebuilt == batch, (batch, rebuilt)
    differences = [f"{key}: batch {value!r}, saved {saved[key]!r}"
                   for key, value in batch.items() if saved[key] != value]
    if differences:
        raise AssertionError("checkpoint changed Lake results after save\n" + "\n".join(differences))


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
