/-
Copyright (c) 2026 Lean FRO LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/

import Lean

namespace Beam.Skill

def defaultTopic := "guide"

/-- Both entrypoints serve the same closed set of build inputs. A topic is never a path. -/
private def pages : List (String × String) := [
  ("guide", include_str "../skills/lean-beam/references/guide.md"),
  ("anti-patterns", include_str "../skills/lean-beam/references/anti-patterns.md"),
  ("commit-speculative", include_str "../skills/lean-beam/references/commit-speculative.md"),
  ("feedback", include_str "../skills/lean-beam/references/feedback.md"),
  ("lean-run-at-semantics", include_str "../skills/lean-beam/references/lean-run-at-semantics.md"),
  ("mcts-search", include_str "../skills/lean-beam/references/mcts-search.md"),
  ("profiling", include_str "../skills/lean-beam/references/profiling.md"),
  ("setup-and-recovery", include_str "../skills/lean-beam/references/setup-and-recovery.md"),
  ("troubleshooting", include_str "../skills/lean-beam/references/troubleshooting.md"),
  ("trust-and-validation", include_str "../skills/lean-beam/references/trust-and-validation.md"),
  ("workflow-details", include_str "../skills/lean-beam/references/workflow-details.md")
]

def topics : List String := pages.map Prod.fst

def markdown? (topic : String) : Option String := pages.lookup topic

end Beam.Skill
