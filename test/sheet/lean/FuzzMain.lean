import Checks
import Cairn.Fuzz.Collect
import Cairn.Fuzz.Main

def targets : List Cairn.Fuzz.Target := fuzz_targets%

def main (args : List String) : IO UInt32 := Cairn.Fuzz.main targets args
