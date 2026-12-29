#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Keep the always-loaded skill body and each embedded workflow page concise."""

from pathlib import Path
import sys


REPO = Path(__file__).resolve().parents[1]
SKILL = REPO / "plugins/lean-beam/skills/lean-beam/SKILL.md"
WORKFLOW_DIR = REPO / "docs/workflow"
# Agents load the whole body whenever the skill triggers. Raising this needs a reason; prefer
# moving detail to focused files under docs/workflow/ instead.
SKILL_BUDGET_BYTES = 5_000
# Keep individual on-demand references bounded so opening one topic does not bloat session context.
REFERENCE_BUDGET_BYTES = 16_000


def main() -> int:
    failed = False
    size = len(SKILL.read_bytes())
    if size > SKILL_BUDGET_BYTES:
        print(
            f"{SKILL.relative_to(REPO)} is {size} bytes, over its {SKILL_BUDGET_BYTES}-byte budget; "
            "move detail into docs/workflow/",
            file=sys.stderr,
        )
        failed = True
    if not (WORKFLOW_DIR / "guide.md").is_file():
        print("Missing docs/workflow/guide.md", file=sys.stderr)
        return 1
    for ref in sorted(WORKFLOW_DIR.glob("*.md")):
        ref_size = len(ref.read_bytes())
        budget = SKILL_BUDGET_BYTES if ref.name == "guide.md" else REFERENCE_BUDGET_BYTES
        if ref_size > budget:
            print(
                f"{ref.relative_to(REPO)} is {ref_size} bytes, over its {budget}-byte budget; "
                "split or tighten the reference",
                file=sys.stderr,
            )
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
