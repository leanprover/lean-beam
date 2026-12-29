#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Check that Lake's -M reaches Beam file workers and optionally exercise the kernel limit (#459)."""

import argparse
import json
from pathlib import Path
import runpy
import tempfile

Case = runpy.run_path(str(Path(__file__).with_name("test-save-import-basis.py")))["Case"]
SMALL = "theorem small : True := by trivial\n"
# Finite even if the worker loses the limit. The same proof must succeed with more headroom.
BOUNDED = """set_option maxHeartbeats 1000000 in
theorem bounded : (List.range 80000).foldl (· + ·) 0 = 3199960000 := by
  decide +kernel
"""


def prepare(case, limit):
    case.env["LEAN_NUM_THREADS"] = "2"
    case.project({"W.lean": SMALL}, lakefile=f'''name = "w"
moreGlobalServerArgs = ["-M{limit}"]
[[lean_lib]]
name = "W"
''')


def check_forwarding(case, exercise_limit):
    limit = 4096
    prepare(case, limit)
    # Only the worker should elaborate this file. Batch Lean does not inherit server arguments.
    case.write({"Limit.lean": f"""import Lean
open Lean
run_cmd do
  let limit := (← getOptions).get `max_memory (0 : Nat)
  unless limit == {limit} do throwError "unexpected worker memory limit: {{limit}}"
"""})
    with case.owner():
        result = case.ok("sync", "Limit.lean")
        assert result["readiness"]["save_ready"], result
        if exercise_limit:
            case.ok("close", "Limit.lean")
            case.write({"Bounded.lean": BOUNDED})
            result = case.ok("sync", "Bounded.lean")
            assert result["readiness"]["save_ready"], result


def check_recovery(case):
    prepare(case, 768)
    case.write({"Bounded.lean": BOUNDED})
    with case.owner():
        assert case.ok("sync", "W.lean")["readiness"]["save_ready"]
        result = case.ok("sync", "Bounded.lean")
        assert not result["readiness"]["save_ready"], result
        assert any(item["severity"] == "error" and "excessive memory consumption" in item["message"]
                   for item in result["diagnostics"]["items"]), result
        # A limit diagnostic must leave the session usable, including after a source edit.
        assert case.ok("sync", "W.lean")["readiness"]["save_ready"]
        case.write({"Bounded.lean": SMALL})
        assert case.ok("sync", "Bounded.lean")["readiness"]["save_ready"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--installation", type=Path, required=True)
    parser.add_argument("--toolchain", required=True)
    parser.add_argument("--exercise-limit", action="store_true",
                        help="also run a finite proof calibrated on Linux x86_64")
    args = parser.parse_args()
    installation = args.installation.resolve(strict=True)
    manifest = json.loads((installation / "manifest.json").read_text())
    target, = [t for t in manifest["components"]["targets"] if t["toolchain"] == args.toolchain]
    with tempfile.TemporaryDirectory(prefix="beam-worker-limit-") as tmp:
        base = Path(tmp).resolve()
        check_forwarding(Case(base, "normal", installation, target), args.exercise_limit)
        if args.exercise_limit:
            check_recovery(Case(base, "restricted", installation, target))


if __name__ == "__main__":
    main()
