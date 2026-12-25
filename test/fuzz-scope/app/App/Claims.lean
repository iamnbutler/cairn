import Cairn.Claims.Core
import Cairn.Claims.Elab

/-! The app's machine, in a module that ends in `Claims` like the dependency's.
This is the worked example for docs/proof-primer.md, checked by `make fuzz-scope`. -/

namespace App
open Cairn Cairn.Claims

-- Anonymous examples leave no theorem for the axiom audit, so reject warnings here.
set_option warningAsError true

structure State where
  n : Nat := 0

move ^1 bump (s : State) "Bump the app" where
  does "Bump."
  sees "The count goes up by exactly one."
  on press
    apply := { s with n := s.n + 1 }
    post s' := s'.n = s.n + 1
    sound := by intro s; rfl

def machine : Machine State := { init := { n := 1 }, moves := moves% }

-- Give .press and the projections their types. This unkeyed move ignores the key.
example (s : State) (k : Nat) :
    let a : Action := .press ⟨1, k⟩
    let result : State × List Effect := machine.update s a
    result.1.n = s.n + 1 := bump.press.sound s

example (s : State) (m : Msg) : machine.receive s m = (s, []) := rfl

-- Hold the postcondition fixed and vary only the proposed next state.
example (s : State) : bump.press.post s { n := s.n + 1 } := by
  simp only [bump.press.post]

/--
error: unsolved goals
s : State
⊢ s.n + 2 = s.n + 1
-/
#guard_msgs in
example (s : State) : bump.press.post s { n := s.n + 2 } := by
  simp only [bump.press.post]

-- The search can't synthesize a decision for an unbounded existential over Nat.
invariant ^3 proofOnly "Count stays positive" for machine where
  does "The count is at least one."
  holds s := ∃ k, 1 + k = s.n
  init := ⟨0, rfl⟩
  step := machine.preserves <|
    Move.all_cons (bump.preserves _ fun s _ => ⟨s.n, Nat.one_add _⟩) Move.all_nil

def countDec (start n : Nat) : Decidable (∃ k, start + k = n) :=
  decidable_of_iff (start ≤ n) ⟨Nat.le.dest, fun ⟨_, h⟩ => Nat.le.intro h⟩

invariant ^4 positive "Count stays positive" for machine where
  does "The count is at least one."
  holds s := ∃ k, 1 + k = s.n
  decidable st := countDec 1 st.n
  init := proofOnly.init
  step := proofOnly.step

example (s : State) : positive.check s = true ↔ positive.holds s :=
  @decide_eq_true_iff _ (countDec 1 s.n)

#guard positive.check { n := 1 } && !positive.check { n := 0 }

-- Starting at one, jumping straight to three keeps the invariant but breaks the move.
theorem tooFar : positive.holds { n := 3 } ∧ ¬bump.press.post machine.init { n := 3 } :=
  ⟨⟨2, rfl⟩, by unfold bump.press.post; decide⟩

-- As in Cairn.Claims.Tests, keep only the diagnostic, never the rejected declaration.
local elab "#reject " cmd:command : command =>
  Lean.withoutModifyingEnv (Lean.Elab.Command.elabCommand cmd)

/--
@ +4:18...33
error: Application type mismatch: The argument
  countDec 2 st.n
has type
  Decidable (∃ k, 2 + k = st.n)
but is expected to have type
  Decidable (holds st)
in the application
  @decide (holds st) (countDec 2 st.n)
-/
#guard_msgs (positions := true) in
#reject invariant ^5 wrong "Count stays positive" for machine where
  does "The count is at least one."
  holds s := ∃ k, 1 + k = s.n
  decidable st := countDec 2 st.n
  init := proofOnly.init
  step := proofOnly.step

end App
