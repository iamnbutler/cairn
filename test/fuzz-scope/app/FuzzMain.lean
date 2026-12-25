import App
import Dep
import Cairn.Fuzz.Collect
import Cairn.Fuzz.Main

/-! `lake exe fuzz`, as an app's: `Claims` is the app's machine, `fuzzdep/Claims` the
dependency's (cairn#221). -/

def targets : List Cairn.Fuzz.Target := fuzz_targets%

-- Discovery keeps both invariants and passes the generated function itself to the walk.
example : targets[0].invariants.map (fun i => (i.info.id, i.check)) =
    [(3, none), (4, some App.positive.check)] := rfl

def main (args : List String) : IO UInt32 := Cairn.Fuzz.main targets args
