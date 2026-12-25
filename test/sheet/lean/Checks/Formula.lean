import Sheet.Formula

/-! Real editor strings through the production parser and recalculation path. -/

namespace Sheet.Checks.Formula
open Sheet.Formula

def a1 : Pos := ⟨0, 0⟩
def b1 : Pos := ⟨0, 1⟩
def c1 : Pos := ⟨0, 2⟩

def source (input : String) (p : Pos) : String :=
  if p == a1 then input
  else if p == b1 then "= A1 / 3"
  else if p == c1 then "=sum(A1:B1, B1)"
  else ""

#guard ((recalc (source "1")).get c1).display == "5/3"
#guard ((recalc (source "=C1")).get b1) == .error .cycle
#guard ((recalc (source "-6")).get c1).display == "-10"

end Sheet.Checks.Formula
