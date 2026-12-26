import Worksheet.Interaction

/-! Run through Cairn's v1 input boundary, hit map, keyboard focus and layout. No direct
machine actions or editor shortcuts around the runtime. -/

namespace Sheet.Desktop

open Cairn

/-- A native history slot names exactly one of two moves, even when both have
history. Check the frame menu for the correct ref and validation on every state. -/
def historySlot (items : List MenuItem) (s : Model) (redo : Bool) : Bool :=
  let sheet := scopedRef s (if redo then redoRef else undoRef)
  let draft : ControlRef := scopedRef s ⟨38, if redo then 1 else 0⟩
  let typing := !(if redo then s.field.redoStack else s.field.undoStack).isEmpty
  let available := if redo then canRedo s else canUndo s
  let cancel := !redo && s.reuse.isSome && s.field.undoStack.isEmpty
  let ref := if cancel then barRef s 41 0 else if typing then draft else sheet
  let refs := MenuItem.refs items
  refs.count ref == 1 && !refs.contains (if typing then sheet else draft) &&
    (!cancel || !refs.contains sheet) && MenuItem.enabledOf items ref == some (cancel || typing || available)

/-- Exercise the entry field regularly even with 128 cell controls on screen. -/
def fuzz : Fuzz.Custom Model where
  -- Check exclusivity in addition to ordinary per-move presence.
  outstanding := [(31, fun s _ => historySlot (menuBar s) s false),
                  (32, fun s _ => historySlot (menuBar s) s true)]
  weights _ r := if r.claim == 16 then 1 else 64
  edits _ _ := some <| Fuzz.Gen.elem [
    [.selectAll, .insert "120"], [.insert "-"], [.paste "600"],
    [.paste "27\t18\n4\t-3"], [.paste "1\t2\n3"], [.paste "1.5"],
    [.insert "=SU"], [.insert "=SUM(A1:B2)"], [.undo], [.redo], [.moveRight false], [.moveEnd false]]

namespace Tests
open Cairn.Runtime

abbrev Screen := Runtime.State Model

def launch : Screen := start app {} (app.minSize initial) 200

def send (rs : Screen) (es : Array Event) : Screen :=
  desktopBytes {} rs (encodeEvents es)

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

-- All 128 keys and actual hit targets, including the last blank row.
#guard (targets launch.laid).countP (·.ref.claim == 16) == 128
#guard (List.range 128).all fun i =>
  let ref : ControlRef := ⟨16, i + 1⟩
  (position ref.key).any (fun p => cellRef p == ref) &&
    (find launch.laid ref).any fun t =>
      t.visible == t.node.rect && hitRef launch.laid t.visible.center == some ref

def neutral (rs : Screen) : Bool :=
  let ax := (Frame.ofLaid rs.ui rs.laid).ax
  ax.all (fun n =>
    !(["Oct", "Thu", "Bread", "Pastries", "Cakes", "Coffee", "Tea", "Retail", "Catering", "Refunds",
       "Total", "Net sales", "Receipt", "Day total", "Column total", "Category", "Bakery sales", fileName].contains n.label) &&
    !n.label.contains "$" && !n.label.contains "USD" && !n.label.contains "October 2026" &&
    match n.control with
    | some ⟨16, k⟩ => (position k).any fun p => n.label == address p &&
        n.value == (rs.app.page.get p).source
    | _ => true)

#guard neutral launch && selection launch == [1] && launch.app.book.current == {} && shows launch "A1"
#guard shows launch "A" && shows launch "H" && shows launch "16"

def draft := send (click launch ⟨16, 18⟩) #[.insertText "3", .insertText "60"]
def edited := send draft #[.key .enter {}]
def before := click edited ⟨16, 44⟩ -- D6
def tsv := "145\t69\r\n188\t78\r\n"
def pasted := send before #[.paste tsv]
def refused := send pasted #[.paste "9\t8\n7"]
def command (rs : Screen) (r : ControlRef) :=
  send rs #[.menuSelect 9 (if [11,21,35].contains r.claim then r else scopedRef rs.app r)]

def bytesOf (b : Workbook.Book) := (Workbook.encode b).toOption.getD ⟨#[255]⟩
def undone := command refused undoRef
def redone := send undone #[.redo]

/-- Compare the entire worksheet, including both selection corners. The redo stack
should gain one entry, so comparing the entire history to the old one would be wrong. -/
def restored (rs : Screen) : Bool :=
  rs.app.book.current == before.app.book.current && rs.app.book.past == before.app.book.past &&
    rs.app.book.future == [pasted.app.book.current.toSnapshot] && rs.app.field == before.app.field &&
    rs.ui.focus == some (editor rs.app) && shows rs "360" && selection rs == [44]

#guard draft.app.field.textString == "360" && draft.app.book == (click launch ⟨16, 18⟩).app.book
#guard (edited.app.page.get ⟨2, 1⟩).source == "360" && shows edited "360"
#guard before.app.page.selection == ⟨⟨5, 3⟩, ⟨5, 3⟩⟩ && selection before == [44] &&
  before.ui.focus == some (editor before.app) && before.app.field.textString.isEmpty
#guard before.app.book.past.length == 1 && pasted.app.book.past == before.app.book.current.toSnapshot :: before.app.book.past
#guard selection pasted == [44, 45, 52, 53] && shows pasted "Pasted D6:E7"
#guard (pasted.app.page.get ⟨5, 3⟩).source == "145" && (pasted.app.page.get ⟨5, 4⟩).source == "69" &&
  (pasted.app.page.get ⟨6, 3⟩).source == "188" && (pasted.app.page.get ⟨6, 4⟩).source == "78"
#guard (pasted.app.page.get ⟨2,1⟩).source == "360" && shows pasted "Sum" && shows pasted "480" &&
  shows pasted "Count" && shows pasted "4" && !shows pasted "Count  4" && neutral pasted
#guard refused.app.book == pasted.app.book && shows refused "Sum" && shows refused "480" &&
  shows refused "Nothing pasted. Use equal row lengths."
#guard restored undone
-- Negative control. One cell to the right, with identical cells and grand total.
def shifted := click undone ⟨16, 45⟩
#guard shifted.app.page.cells == before.app.page.cells &&
  shows shifted "360" && !restored shifted
#guard redone.app.book == pasted.app.book && shows redone "Sum" && shows redone "480"
#guard (send redone #[.undo]).app.book == undone.app.book
#guard (command undone redoRef).app.book == pasted.app.book

-- A bad paste cannot clear redo. Neither keyboard navigation nor a cancelled draft writes.
-- A worksheet redo must not consume an unsent draft in either input path.
def mixed := send undone #[.insertText "42"]
#guard !historySlot (menuBar undone.app) mixed.app true && mixed.app.editing && mixed.app.field.redoStack.isEmpty &&
  !mixed.app.book.future.isEmpty && MenuItem.enabledOf (menuBar mixed.app) redoRef == some false
#guard (command mixed redoRef).app == mixed.app && (send mixed #[.redo]).app == mixed.app
#guard (app.update mixed.app (.press undoRef)) == (mixed.app, []) &&
  (app.update mixed.app (.press redoRef)) == (mixed.app, [])
#guard (send mixed #[.undo, .undo]).app.book == (command undone undoRef).app.book

def bad := send undone #[.paste "91\t92\n93\t5\" pipe"]
#guard bad.app.book == undone.app.book && bad.app.notice == .rejectedPaste .invalidQuote
def edge := click bad ⟨16, 128⟩
def overflow := send edge #[.paste tsv]
#guard overflow.app.book == edge.app.book && overflow.app.notice == .rejectedPaste .overflow
def moved := send overflow #[.key .left {}, .key .up {}]
#guard selection moved == [119] && moved.app.book.future == undone.app.book.future
#guard selection (send moved #[.key .down {}, .key .right {}]) == [128]
#guard (send draft #[.paste "1\t2\n3"]).app.field == draft.app.field
#guard (send draft #[.undo, .redo]).app.field.textString == "360"
def invalid := send moved #[.insertText (String.ofList (List.replicate 129 'x'))]
#guard invalid.app.notice == .tooLong && invalid.app.book == moved.app.book
#guard (send invalid #[.key .escape {}]).app == moved.app
def negative := send moved #[.insertText "-8", .key .enter {}]
#guard (negative.app.page.get ⟨14, 6⟩).source == "-8" && negative.app.book.future.isEmpty

-- Repeated pastes in one input batch still obey the bound. The generated check
-- must distinguish a full pair of stacks from a single extra snapshot.
def repeated := send launch ((Array.range 33).map fun n => .paste (toString n))
#guard repeated.app.book.past.length == 32 && history.check repeated.app &&
  (repeated.app.page.get ⟨0, 0⟩).source == "32"
def full := { initial with book.past := List.replicate 31 opening.toSnapshot, book.future := [opening.toSnapshot] }
#guard history.check full && !history.check { full with book.future := [opening.toSnapshot, opening.toSnapshot] }

-- A stale sheet command must not undo a write through the active draft.
def typing := send pasted #[.insertText "7"]
#guard historySlot (menuBar typing.app) typing.app false &&
  !historySlot (menuBar pasted.app) typing.app false &&
  !historySlot (menuBar typing.app ++ [.button undoRef "Undo"]) typing.app false &&
  !historySlot [] undone.app true && historySlot (menuBar undone.app) undone.app true

#guard (command typing ⟨10, 0⟩).app == typing.app && (command typing ⟨10, 1⟩).app == typing.app &&
  (app.update typing.app (.press ⟨2, 44⟩)).1 == typing.app &&
  (app.update typing.app (.edit ⟨3, 0⟩ (.insert "1"))).1 == typing.app

def draftUndo := send typing #[.menuSelect 9 ⟨38, 0⟩]
#guard (send pasted #[.menuSelect 9 undoRef]).app == undone.app
#guard (send undone #[.menuSelect 9 redoRef]).app == redone.app
#guard (send typing #[.menuSelect 9 undoRef]).app == typing.app
#guard draftUndo.app == (send typing #[.undo]).app && draftUndo.app.book == pasted.app.book
#guard (send draftUndo #[.menuSelect 9 ⟨38, 1⟩]).app == (send draftUndo #[.redo]).app
#guard (send pasted #[.menuSelect 9 ⟨38, 0⟩]).app == pasted.app

def writable := send launch #[.clock {}, .reply 0 (.failed .notFound "new")]
#guard neutral writable && shows writable "Not saved" && !shows writable "Saved"
def saving := send writable #[.menuSelect 9 saveRef]
#guard saving.app.doc.pending && saving.effects.contains (.request 1 (.writeFile fileName (bytesOf opening)))
#guard (send writable #[.menuSelect 9 saveRef, .menuSelect 9 saveRef, .menuSelect 9 reopenRef]).app == saving.app
#guard (send saving #[.menuSelect 9 saveRef, .menuSelect 9 reopenRef]).effects.isEmpty

-- Menu keys are resolved in order, even within a single encoded batch.
def shortcut (c : Char) (shift := false) : Event :=
  .surface 9 (.key (.char c) { command := true, shift })

#guard (send pasted #[.insertText "6", shortcut 'z']).app == (send pasted #[.insertText "6", .undo]).app
#guard (send pasted #[shortcut 'z', shortcut 'z' true]).app.book == pasted.app.book
#guard (send mixed #[shortcut 'z' true]).app == mixed.app &&
  (send mixed #[shortcut 'z', shortcut 'z']).app == (command undone undoRef).app
#guard (command mixed ⟨4, 0⟩).app == mixed.app && (command undone ⟨5, 0⟩).app == undone.app
def quickSave := send writable #[.insertText "6", .key .enter {}, shortcut 's', shortcut 's']
#guard (quickSave.app.page.get ⟨0, 0⟩).source == "6" && quickSave.app.doc.pending &&
  quickSave.app.nextReq == 2 &&
  quickSave.effects == #[.focus ⟨25, 16⟩, .focus ⟨25, 16⟩,
    .request 1 (.writeFile fileName (bytesOf quickSave.app.book.current))]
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
#guard shows pasted "Info" && shows pasted "480" && shows pasted "Minimum" && shows pasted "Maximum"
#guard (find pasted.laid lines).isSome && (find closed.laid lines).isNone && !shows closed "Info"
#guard withoutLines.app != pasted.app && withoutLines.app.book == pasted.app.book &&
  withoutLines.app.doc == pasted.app.doc && withoutLines.ui.focus == some (editor withoutLines.app)
#guard closed.app != withoutLines.app && opened.app == withoutLines.app &&
  (click opened lines).app == pasted.app && (send pasted #[shortcut 'i']).app == pasted.app
def draftLines := click typing lines
def draftClosed := send draftLines #[toggle]
def draftOpen := command draftClosed panel
#guard !draftLines.app.gridlines && draftLines.app.field == typing.app.field && !draftClosed.app.inspector
#guard draftOpen.app == draftLines.app && (click draftOpen lines).app == typing.app
#guard [draftLines, draftClosed, draftOpen].all fun rs =>
  rs.ui.focus == some (editor rs.app) && rs.app.editing && rs.app.book == typing.app.book &&
  rs.app.doc == typing.app.doc && rs.app.field == typing.app.field
#guard (send draftClosed #[.menuSelect 9 undoRef]).app == draftClosed.app
#guard (send draftOpen #[shortcut 'z']).app == { draftUndo.app with gridlines := false }
#guard (command closed lines).app == closed.app
#guard summary pasted.app == { count := 4, numbers := 4, sum := 480, low := some 69, high := some 188 }
#guard summary edge.app == {} && !shows edge "Empty" && shows edge "Number Format"
#guard summary (send launch #[.paste "0"]).app == { count := 1, numbers := 1, sum := 0, low := some 0, high := some 0 }

-- Blank space and a checkbox must not interrupt composition between down and up.
def primary (p : Point) : Event := .pointerDown p .primary 1 {}
def upAt (p : Point) : Event := .pointerUp p .primary {}
def marked := send launch #[.setMarked "6" 0 1 none]
def centre := ((find marked.laid lines).map (·.visible.center)).getD ⟨0, 0⟩
-- Unlike a real focus change, retaining the editor delivers no blur to the app.
def ordinary := { marked with retainField := fun _ => false }
#guard (route TextMetrics.mono ordinary (primary centre)).2 == [.blur (editor marked.app)] &&
  (route TextMetrics.mono marked (primary centre)).2 == [] &&
  (route TextMetrics.mono marked (.surface 89 (primary centre))).1.ui == marked.ui
#guard (route TextMetrics.mono { marked with ui.focus := none } (primary centre)).1.ui.focus == none
def held := send marked #[primary centre]
def released := send held #[upAt centre]
def together := send marked #[primary centre, upAt centre]
#guard held.ui.focus == some (editor held.app) && held.app.field == marked.app.field
#guard released.ui.focus == some (editor released.app) && released.app.field == marked.app.field &&
  released.app == together.app && !released.app.gridlines
def blankSpace : Point := ⟨855, 465⟩
#guard (route TextMetrics.mono ordinary (primary blankSpace)).2 == [.blur (editor marked.app)] &&
  (route TextMetrics.mono marked (primary blankSpace)).2.isEmpty
def background := send typing #[primary blankSpace, upAt blankSpace]
#guard (hitRef typing.laid blankSpace).isNone && background.ui.focus == some (editor background.app) &&
  (send background #[.insertText "8"]).app.field.textString == "78"
#guard (send background #[.paste tsv]).app.book.current == pasted.app.book.current
def tabBack : Event := .key .tab { shift := true }
def space : Event := .key (.char ' ') {}
def firstTyping := send launch #[.insertText "7"]
def focusedLines := send firstTyping #[tabBack]
def once := send focusedLines #[space]
def twice := send once #[space]
#guard focusedLines.ui.focus == some lines && once.ui.focus == some lines &&
  twice.ui.focus == some lines && !once.app.gridlines && twice.app == firstTyping.app &&
  (send firstTyping #[tabBack, space, space]).app == twice.app

def double := send released #[.pointerDown centre .primary 2 {}, upAt centre]
#guard double.app == marked.app && double.ui.focus == some (editor double.app)
#guard !(click marked ⟨16, 12⟩).app.editing && selection (click marked ⟨16, 12⟩) == [12]

def clear : ControlRef := ⟨30, 0⟩
def cleared := command pasted clear
#guard selection cleared == selection pasted && summary cleared.app == {} &&
  (cleared.app.page.get ⟨2, 1⟩).source == "360" && cleared.app.book.past == pasted.app.book.current.toSnapshot :: pasted.app.book.past &&
  cleared.ui.focus == some (editor cleared.app) && neutral cleared
#guard (command cleared undoRef).app.book.current == pasted.app.book.current
#guard (command undone clear).app == undone.app && (command typing clear).app == typing.app &&
  (command cleared clear).app == cleared.app && (command launch clear).app == launch.app
def zero := send repeated #[.paste "0"]
#guard ((command zero clear).app.page.get ⟨0, 0⟩).source == "" &&
  (command zero clear).app.book.past.length == 32

end Tests
end Sheet.Desktop
