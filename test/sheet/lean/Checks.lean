import Sheet
import Checks.Document
import Checks.Recovery
import Checks.Codec
import Checks.Desktop
import Checks.Grid
import Checks.Formula
import Checks.FormulaBar
import Checks.Save
import Checks.Requests
import Checks.Replay
import Checks.Workbook
import Checks.Live
import Checks.Objects

/-! App-facing examples and a reference calculation, run by `lake build`. -/

namespace Sheet.Checks

def step (s : State) (a : Action) : State := (update s a).state

def positions : List Pos :=
  (List.finRange rowCount).flatMap fun r => (List.finRange colCount).map fun c => ⟨r, c⟩

/-- Independent of the vector fold. Read cells by address, drop blanks and sum by column. -/
def referenceTotal (w : Worksheet) : Int :=
  ((List.finRange colCount).map fun c =>
    ((List.finRange rowCount).filterMap fun r => w.get ⟨r, c⟩).sum).sum

-- Cash drawer in cents. Keep the opening float in A1 and replace an estimate in G15.
def seed : State := [
    .edit "2950", .select ⟨14, 6⟩ ⟨14, 6⟩, .edit "400", .select ⟨15, 6⟩ ⟨14, 6⟩
  ].foldl step ({} : State)

-- Two shifts, each with sales and refunds. G15:H16 reaches both edges exactly.
def takings := "12500\t-750\r\n8400\t-200\r\n"
def posted := step seed (.paste takings)
def restored := step posted .undo

#guard seed.current.total == 3350
#guard seed.current.selection.origin == (⟨14, 6⟩ : Pos)
#guard seed.current.selection.contains ⟨15, 6⟩
#guard !seed.current.selection.contains ⟨14, 7⟩
#guard (update seed (.paste takings)).error == none
#guard posted.current.selection == (⟨⟨14, 6⟩, ⟨15, 7⟩⟩ : Selection)
#guard posted.current.get ⟨0, 0⟩ == some 2950
#guard posted.current.get ⟨14, 6⟩ == some 12500
#guard posted.current.get ⟨14, 7⟩ == some (-750)
#guard posted.current.get ⟨15, 6⟩ == some 8400
#guard posted.current.get ⟨15, 7⟩ == some (-200)
#guard posted.current.total == 22900
#guard restored.current == seed.current && restored.past == seed.past
#guard step restored .redo == posted
#guard (step (step posted (.select ⟨0, 0⟩ ⟨0, 0⟩)) .undo).current == seed.current

-- A single edit of the selected block changes just its top-left cell.
def corrected := step posted (.edit "12000")
#guard corrected.current.total == 22400
#guard corrected.current.selection == (⟨⟨14, 6⟩, ⟨14, 6⟩⟩ : Selection)
#guard (step corrected .undo).current == posted.current
#guard (step restored (.edit "0")).future.isEmpty

-- These failures must preserve a nonempty redo stack as well as the sheet and undo stack.
#guard (["", "-", "3.50", "2\t3", "1_000", " 7", "5\n", "=A1"] : List String).all fun bad =>
  update restored (.edit bad) == ⟨restored, some .invalidInteger⟩
#guard (["", "1\t\n", "1\t2\n3\t4.5", "1\n\n", "1\n\n3"] : List String).all fun bad =>
  update restored (.paste bad) == ⟨restored, some .invalidInteger⟩
#guard (["1\t2\n3", "1\n2\t3"] : List String).all fun bad =>
  update restored (.paste bad) == ⟨restored, some .jagged⟩
#guard (step restored .redo).current.total == 22900
#guard Pos.ofNat? 16 0 == none && Pos.ofNat? 0 8 == none
#guard Pos.ofNat? 15 7 == some ⟨15, 7⟩
#guard step {} .undo == {} && step {} .redo == {}

-- Crossing the machine integer range and cancelling exactly. Blank and zero stay distinct.
def large := step {} (.paste "18446744073709551617\t0\n-18446744073709551616\t-02")
#guard large.current.total == -1
#guard large.current.get ⟨0, 0⟩ == some 18446744073709551617
#guard large.current.get ⟨0, 1⟩ == some 0 && large.current.get ⟨0, 2⟩ == none
#guard [seed, posted, restored, corrected, large].all fun s =>
  s.current.total == referenceTotal s.current

/-- Try the paste at every origin. Compare the entire grid to four explicit offsets on
success, or the entire state (both stacks included) on overflow. -/
def checkAt (o : Pos) (paste : State → Result) : Bool :=
  let before := step restored (.select o o)
  let result := paste before
  match Pos.ofNat? (o.row.val + 1) (o.col.val + 1) with
  | none => result == ⟨before, some .overflow⟩
  | some last =>
    let w := result.state.current
    result.error == none && w.selection == ⟨o, last⟩ &&
    (step result.state .undo).current == before.current &&
    w.total == referenceTotal w &&
    positions.all fun p =>
      w.get p == (if p == o then some 12500
        else if p == ⟨o.row, last.col⟩ then some (-750)
        else if p == ⟨last.row, o.col⟩ then some 8400
        else if p == last then some (-200)
        else before.current.get p)

def pasteTakings (s : State) := update s (.paste takings)
#guard positions.length == 128
#guard positions.all fun o => checkAt o pasteTakings

-- Negative control at H15. A broken paste reports overflow but writes the first column.
-- Preserve the old selection and history so only comparing the cells will catch it.
def clipped (s : State) : Result :=
  let partialWrite := step s (.paste "12500\n8400")
  ⟨{ s with current.cells := partialWrite.current.cells }, some .overflow⟩

#guard checkAt ⟨14, 7⟩ pasteTakings
#guard !checkAt ⟨14, 7⟩ clipped

end Sheet.Checks
