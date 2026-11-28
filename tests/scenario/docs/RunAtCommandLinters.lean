import BeamTest.LSP.Requests.RunAt.CommandLinterSupport

set_option linter.style.header true

/-! Module docstring for command-linter shadow-prefix regression tests. -/

set_option warningAsError true
set_option linter.style.longLine true
set_option linter.style.emptyLine true
set_option linter.semanticProbe true

def commandAnchor : Nat := 0 -- command
