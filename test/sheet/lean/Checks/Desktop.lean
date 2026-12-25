import Worksheet

/-! Run through Cairn's v1 input boundary, hit map, keyboard focus and layout. No direct
machine actions or editor shortcuts around the runtime. -/

namespace Sheet.Desktop

open Cairn

/-- Exercise the entry field regularly even with 128 cell controls on screen. -/
def fuzz : Fuzz.Custom Model where
  weights _ r := if r.claim == 2 then 1 else 64
  edits _ _ := some <| Fuzz.Gen.elem [
    [.selectAll, .insert "120"], [.insert "-"], [.paste "600"],
    [.paste "27\t18\n4\t-3"], [.paste "1\t2\n3"], [.paste "1.5"],
    [.undo], [.redo], [.moveRight false], [.moveEnd false]]

namespace Tests
open Cairn.Runtime

abbrev Screen := Runtime.State Model

def launch : Screen := start app {} (app.minSize initial) 200

def send (rs : Screen) (es : Array Event) : Screen :=
  stepBytesWithMenuKeys app {} Frame.boundary rs (encodeEvents es)

def click (rs : Screen) (r : ControlRef) : Screen :=
  match find rs.laid r with
  | none => rs
  | some t =>
    let p := t.visible.center
    send rs #[.pointerMove p, .pointerDown p .primary 1 {}, .pointerUp p .primary {}]

def shows (rs : Screen) (text : String) : Bool :=
  (Frame.ofLaid rs.ui rs.laid).ax.any fun n => n.label == text && n.rect.nonempty

def selection (rs : Screen) : List Nat :=
  (Frame.ofLaid rs.ui rs.laid).ax.toList.filterMap fun n =>
    if n.selected then n.control.map (·.key) else none

-- All 128 keys and actual hit targets, including the two blank rows.
#guard (targets launch.laid).countP (·.ref.claim == 2) == 128
#guard (List.range 128).all fun i =>
  let ref : ControlRef := ⟨2, i + 1⟩
  (position ref.key).any (fun p => cellRef p == ref) &&
    (find launch.laid ref).any fun t =>
      t.visible == t.node.rect && hitRef launch.laid t.visible.center == some ref

def draft := send launch #[.insertText "3", .insertText "60"]
def edited := send draft #[.key .enter {}]
def before := click edited ⟨2, 44⟩ -- D6
def tsv := "145\t69\r\n188\t78\r\n"
def pasted := send before #[.paste tsv]
def refused := send pasted #[.paste "9\t8\n7"]
def command (rs : Screen) (r : ControlRef) := send rs #[.menuSelect 9 r]
def undone := command refused undoRef
def redone := send undone #[.redo]

/-- Compare the entire worksheet, including both selection corners. The redo stack
should gain one entry, so comparing the entire history to the old one would be wrong. -/
def restored (rs : Screen) : Bool :=
  rs.app.book.current == before.app.book.current && rs.app.book.past == before.app.book.past &&
    rs.app.book.future == [pasted.app.book.current] && rs.app.field == before.app.field &&
    rs.ui.focus == some editor && shows rs "$13,263" && selection rs == [44]

#guard shows launch "$13,231" && selection launch == [18]
#guard draft.app.field.textString == "360" && draft.app.book == initial.book
#guard edited.app.book.current.get ⟨2, 1⟩ == some 360 && shows edited "$13,263"
#guard before.app.book.current.selection == ⟨⟨5, 3⟩, ⟨5, 3⟩⟩ && selection before == [44] &&
  before.ui.focus == some editor && before.app.field.textString == "93"
#guard before.app.book.past.length == 1 && pasted.app.book.past == before.app.book.current :: before.app.book.past
#guard selection pasted == [44, 45, 52, 53] && shows pasted "Pasted D6:E7"
#guard pasted.app.book.current.get ⟨5, 3⟩ == some 145 && pasted.app.book.current.get ⟨5, 4⟩ == some 69 &&
  pasted.app.book.current.get ⟨6, 3⟩ == some 188 && pasted.app.book.current.get ⟨6, 4⟩ == some 78
#guard pasted.app.book.current.total == 13457 && shows pasted "$13,457" &&
  shows pasted "1,977" && shows pasted "816"
#guard refused.app.book == pasted.app.book && shows refused "$13,457" &&
  shows refused "Nothing pasted. Every row needs the same number of cells."
#guard restored undone
-- Negative control. One cell to the right, with identical cells and grand total.
def shifted := click undone ⟨2, 45⟩
#guard shifted.app.book.current.cells == before.app.book.current.cells &&
  shows shifted "$13,263" && !restored shifted
#guard redone.app.book == pasted.app.book && shows redone "$13,457"
#guard (send redone #[.undo]).app.book == undone.app.book
#guard (command undone redoRef).app.book == pasted.app.book

-- A bad paste cannot clear redo. Neither keyboard navigation nor a cancelled draft writes.
def bad := send undone #[.paste "91\t92\n93\toops"]
#guard bad.app.book == undone.app.book && bad.app.notice == .rejectedPaste .invalidInteger
def edge := click bad ⟨2, 128⟩
def overflow := send edge #[.paste tsv]
#guard overflow.app.book == edge.app.book && overflow.app.notice == .rejectedPaste .overflow
def moved := send overflow #[.key .left {}, .key .up {}]
#guard selection moved == [119] && moved.app.book.future == undone.app.book.future
#guard selection (send moved #[.key .down {}, .key .right {}]) == [128]
#guard (send draft #[.paste "1\t2\n3"]).app.field == draft.app.field
#guard (send draft #[.undo, .redo]).app.field.textString == "360"
def invalid := send moved #[.insertText "1.25", .key .enter {}]
#guard invalid.app.notice == .invalidEdit && invalid.app.book == moved.app.book
#guard (send invalid #[.key .escape {}]).app == moved.app
def negative := send moved #[.insertText "-8", .key .enter {}]
#guard negative.app.book.current.get ⟨14, 6⟩ == some (-8) && negative.app.book.future.isEmpty

-- Repeated pastes in one input batch still obey the bound. The generated check
-- must distinguish a full pair of stacks from a single extra snapshot.
def repeated := send launch ((Array.range 33).map fun n => .paste (toString n))
#guard repeated.app.book.past.length == 32 && history.check repeated.app &&
  repeated.app.book.current.get ⟨2, 1⟩ == some 32
def full := { initial with book.past := List.replicate 31 opening, book.future := [opening] }
#guard history.check full && !history.check { full with book.future := [opening, opening] }

-- A stale sheet command must not undo a write through the active draft.
def typing := send pasted #[.insertText "7"]
def draftUndo := send typing #[.menuSelect 9 ⟨10, 0⟩]
#guard (send pasted #[.menuSelect 9 undoRef]).app == undone.app
#guard (send undone #[.menuSelect 9 redoRef]).app == redone.app
#guard (send typing #[.menuSelect 9 undoRef]).app == typing.app
#guard draftUndo.app == (send typing #[.undo]).app && draftUndo.app.book == pasted.app.book
#guard (send draftUndo #[.menuSelect 9 ⟨10, 1⟩]).app == (send draftUndo #[.redo]).app
#guard (send pasted #[.menuSelect 9 ⟨10, 0⟩]).app == pasted.app

def writable := send launch #[.clock {}, .reply 0 (.failed .notFound "new")]
def saving := send writable #[.menuSelect 9 saveRef]
#guard saving.app.doc.pending && saving.effects.contains (.request 1 (.writeFile fileName (Codec.encode opening)))
#guard (send writable #[.menuSelect 9 saveRef, .menuSelect 9 saveRef, .menuSelect 9 reopenRef]).app == saving.app
#guard (send saving #[.menuSelect 9 saveRef, .menuSelect 9 reopenRef]).effects.isEmpty

-- Menu keys are resolved in order, even within a single encoded batch.
def shortcut (c : Char) (shift := false) : Event :=
  .surface 9 (.key (.char c) { command := true, shift })

#guard (send pasted #[.insertText "6", shortcut 'z']).app == (send pasted #[.insertText "6", .undo]).app
#guard (send pasted #[shortcut 'z', shortcut 'z' true]).app.book == pasted.app.book
def quickSave := send writable #[.insertText "6", .key .enter {}, shortcut 's', shortcut 's']
#guard quickSave.app.book.current.get ⟨2, 1⟩ == some 6 && quickSave.app.doc.pending &&
  quickSave.app.nextReq == 2 &&
  quickSave.effects == #[.focus editor, .request 1 (.writeFile fileName (Codec.encode quickSave.app.book.current))]
#guard (send writable #[shortcut 's' true]).app == writable.app
#guard (send saving #[shortcut 's']).app == saving.app
#guard (stepBytes app {} Frame.boundary writable (encodeEvents #[shortcut 's'])).app == writable.app

def menuSave : MenuItem := .button saveRef "Save" true (some { key := .char 's' })
def ambiguous : MenuItem := .button undoRef "Other" false (some { key := .char 'S' })
def ignored (surfaces : List Shown) : Bool :=
  let result := send { writable with surfaces } #[shortcut 's']
  result.app == writable.app && result.effects.isEmpty

#guard ignored [] && ignored [.bar 11 [menuSave]] && ignored [.bar 9 []]
#guard ignored [.bar 9 [menuSave, ambiguous]] && ignored [.bar 9 [menuSave, .button saveRef "Again"]]
#guard ignored [.bar 9 [menuSave], .bar 9 []] && ignored [.bar 9 [menuSave], .window 9 "Window" ⟨1, 1⟩]
#guard ignored [.status 9 (some { symbol := "star", label := "Status", control := undoRef, menu := [menuSave] })]

-- The canvas has no second route around draft-sensitive commands.
#guard [undoRef, redoRef, saveRef, reopenRef].all fun r =>
  (find pasted.laid r).isNone && (find saving.laid r).isNone
#guard !shows pasted "Bakery sales" && !shows pasted "Dirty · Keep open"

def panel : ControlRef := ⟨11, 0⟩
def lines : ControlRef := ⟨12, 0⟩
def withoutLines := click pasted lines
def closed := command withoutLines panel
def toggle : Event := .surface 9 (.key (.char 'i') { command := true, option := true })
def opened := send closed #[toggle]
#guard shows pasted "Inspector" && shows pasted "$480" && shows pasted "$69" && shows pasted "$188"
#guard (find pasted.laid lines).isSome && (find closed.laid lines).isNone && !shows closed "Inspector"
#guard withoutLines.app != pasted.app && withoutLines.app.book == pasted.app.book &&
  withoutLines.app.doc == pasted.app.doc && withoutLines.ui.focus == some editor
#guard closed.app != withoutLines.app && opened.app == withoutLines.app &&
  (click opened lines).app == pasted.app && (send pasted #[shortcut 'i']).app == pasted.app
def draftLines := click typing lines
def draftClosed := send draftLines #[toggle]
def draftOpen := command draftClosed panel
#guard !draftLines.app.gridlines && draftLines.app.field == typing.app.field && !draftClosed.app.inspector
#guard draftOpen.app == draftLines.app && (click draftOpen lines).app == typing.app
#guard [draftLines, draftClosed, draftOpen].all fun rs =>
  rs.ui.focus == some editor && rs.app.editing && rs.app.book == typing.app.book &&
  rs.app.doc == typing.app.doc && rs.app.field == typing.app.field
#guard (send draftClosed #[.menuSelect 9 undoRef]).app == draftClosed.app
#guard (send draftOpen #[shortcut 'z']).app == { draftUndo.app with gridlines := false }
#guard (command closed lines).app == closed.app
#guard summary pasted.app.book.current == { count := 4, sum := 480, low := some 69, high := some 188 }
#guard summary edge.app.book.current == {} && shows edge "—"
#guard summary (choose initial 7).book.current == { count := 1, sum := 0, low := some 0, high := some 0 }

end Tests
end Sheet.Desktop
