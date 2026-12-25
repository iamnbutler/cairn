import Fixture

/-! The missing-write fault shared by the proof in Checks/Like.lean and the runtime
checks in Fixture/LikeMutant.lean. Either can run independently. -/

namespace Fixture.LikeMutant
open Cairn

/-- Change only the result of a dispatched Like. -/
def afterPress (change : Nat → State → List Effect → State × List Effect) : App State :=
  { app with update := fun s a =>
    let (s', es) := app.update s a
    match a with
    | .press ⟨21, k⟩ => change k s' es
    | _ => (s', es) }

/-- Keep the new state and discard the PUT. -/
def dropPut : App State := afterPress fun _ s _ => (s, [])

end Fixture.LikeMutant
