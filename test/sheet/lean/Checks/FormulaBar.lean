import Checks.Grid
import Checks.Save

namespace Sheet.Desktop.Tests.FormulaBar
open Cairn

def insertFunction (s : Screen) := send s #[.menuSelect 9 (formulaRef s.app)]
def finish (s : Screen) := send s #[.key .enter {}]
def cancel (s : Screen) := send s #[.key .escape {}]
def source (s : Screen) := s.app.field.textString
def names (s : Screen) := (choices s.app).map (·.name)
def bar (s : Screen) := click s (editor s.app)
def chosen (s : Screen) := barRef s.app 40 0
def stale (before after : Screen) : Bool :=
  let ref := chosen before
  !(choices before.app).isEmpty && choice? after.app ref.key == none &&
    (app.update after.app (.press ref)).1 == after.app

def prefixSU := send launch #[.insertText "=", .insertText "S", .insertText "U"]
def accepted := finish prefixSU
#guard names prefixSU == ["SUM"] && source accepted == "=SUM(" && stale prefixSU accepted &&
  source (send accepted #[.undo]) == "=SU" && source (send accepted #[.undo, .redo]) == "=SUM("
#guard names (send launch #[.insertText "==S"]) == [] && names (send launch #[.insertText "=_1=ma"]) == []
#guard names (send launch #[.insertText "SU"]) == [] &&
  names (send (command launch ⟨33,0⟩) #[.insertText "=SU"]) == []
#guard names (send launch #[.insertText "="]) == Formula.Function.all.map (·.name)

def other := send (click (cancel prefixSU) ⟨16,2⟩) #[.insertText "=SU"]
def otherTab := send (command (cancel prefixSU) newRef) #[.insertText "=SU"]
def earlier := send prefixSU #[.key .left {}]
def selected := send prefixSU #[.key .left {shift := true}]
#guard [other, otherTab, earlier, selected].all (stale prefixSU) &&
  names earlier == ["SUM"] && names selected == []

-- Scalar offsets after a non-BMP character and a combining mark. Both
-- the IME and the picker replace the name, leaving the rest of the call.
def middle := send (bar launch) #[.insertText "=😀é+suZZ (A1)+8", .key .home {}]
def moved := send middle (Array.replicate 7 (.key .right {}))
def marked := send moved #[.setMarked "す" 1 0 (some (5,9))]
def replaced := send marked #[.insertText "su" (some (5,6))]
#guard (choices moved.app) == [⟨"SUM",5,9⟩] &&
  source (click moved (chosen moved)) == "=😀é+SUM (A1)+8" &&
  source marked == "=😀é+す (A1)+8" && marked.app.field.marked == some (5,6) &&
  stale moved marked && names marked == [] && !canFormula marked.app &&
  names replaced == ["SUM"] && source (finish replaced) == "=😀é+SUM (A1)+8"
#guard (send (finish moved) #[.undo]).app.field.snapshot == moved.app.field.snapshot

def data := send launch #[.paste "2\t4\n8\t=A8"]
def row := send (click data ⟨16,2⟩) #[.key .left {shift := true}]
def proposal := insertFunction row
def ready := finish proposal
#guard source proposal == "=" && proposal.app.page.selection.origin == ⟨0,2⟩ &&
  source ready == "=SUM(B1:A1)" && ready.app.book.past == row.app.book.past &&
  (cancel ready).app.book == row.app.book && (click ready ⟨16,4⟩).app.book == row.app.book &&
  (finish ready).app.value ⟨0,2⟩ == .number 6 && (finish ready).app.value ⟨0,0⟩ == .number 2

-- The only neighbor contains a formula returning blank.
#guard (insertFunction (click data ⟨16,2⟩)).app.page.selection.origin == ⟨0,2⟩
def full := send launch #[.paste (String.intercalate "\n" (List.replicate 16 "1\t2\t3\t4\t5\t6\t7\t8"))]
#guard (insertFunction full).app.book == full.app.book && (insertFunction full).app.notice == .noRoom

def chunked (s : Screen) : Bool :=
  let each := send s #[.insertText "=", .insertText "1", .insertText "+", .insertText "2"]
  let whole := send s #[.insertText "=1+2"]
  let result := finish each
  each.app.field == whole.app.field && source each == "=1+2" &&
    (cancel each).app.book == s.app.book && (cancel whole).app.book == s.app.book &&
    result.app.book == (finish whole).app.book &&
    (result.app.page.get ⟨0,0⟩).source == "=1+2" &&
    (send result #[.undo]).app.book.current == s.app.book.current &&
    (send (finish whole) #[.undo]).app.book.current == s.app.book.current

#guard chunked (send launch #[.paste "1\t2"])
#guard chunked full

def bottom := click launch ⟨16,128⟩
def entered := click (finish (send bottom #[.insertText "=1+2"])) ⟨16,128⟩
#guard [insertFunction bottom, bar entered, send (bar bottom) #[.insertText "=1+2"]].all
  fun s => Grid.visible s 128
#guard (Grid.rect proposal ⟨16,9⟩) == (Grid.rect (cancel proposal) ⟨16,9⟩)
#guard [proposal, prefixSU, ready].all fun s =>
  [Save.roomyType, Fuzz.randomMetrics 64913].all fun metrics =>
    let l := Layout.layout metrics s.ui.size (view s.app s.ui metrics)
    Layout.checkPressable s.ui.size l && Layout.controlRectsNonempty l

def spaced := send (bar launch) #[.insertText "=SU (B1:B2)", .key .home {}, .key .right {},
  .key .right {}, .key .right {}]
#guard [click spaced (chosen spaced), finish spaced, send spaced #[.key .tab {}]].all fun s =>
  names s == [] && stale spaced s && source s == "=SUM (B1:B2)" &&
    ((finish s).app.page.get ⟨0,0⟩).source == "=SUM (B1:B2)"

#guard ready.app.projected == some (.number 6) && ready.app.cache == row.app.cache
#guard (send launch #[.insertText "=A1"]).app.projected == some (.error .cycle)
#guard (send launch #[.insertText "=1/0"]).app.projected == some (.error .divZero)
def composing := send proposal #[.setMarked "あ" 1 0 none]
#guard names composing == [] && composing.app.projected == none && stale proposal composing &&
  (finish composing).app.book == composing.app.book && (cancel composing).app.book == row.app.book

#guard (click proposal ⟨16,7⟩).app.book == row.app.book &&
  (click proposal (barRef proposal.app 41 0)).app.book == row.app.book
def panned := send Grid.loadedLast #[.menuSelect 9 (scopedRef Grid.loadedLast.app freezeRef),
  .scroll ⟨255,236⟩ 0 (-1000)]
def atEdge := insertFunction panned
def away := send atEdge #[.scroll ⟨255,236⟩ 0 (-1000)]
#guard panned.app.frozenRows == 1 && !Grid.visible panned 128 && Grid.visible atEdge 128 && Grid.visible atEdge 1 &&
  !Grid.visible away 128 && Grid.visible (send (bar panned) #[.insertText "=2"]) 128
def chosenText := send (bar launch) #[.insertText "=SUM(A1:B1)", .key .home {}]
def atRef := send chosenText (Array.replicate 5 (.key .right {}))
def overRef := send atRef (Array.replicate 5 (.key .right {shift := true}))
#guard !picking atRef.app && picking overRef.app &&
  source (click overRef ⟨16,3⟩) == "=SUM(C1)" && source (send (click overRef ⟨16,3⟩) #[.undo]) == source overRef

def nines := String.ofList (List.replicate 95 '9')
def huge := send launch #[.insertText ("=" ++ nines)]
#guard shows huge "Result too wide" && !shows huge ("Result   " ++ nines) &&
  (Frame.ofLaid huge.ui huge.laid).ax.any fun a =>
    a.label == "Apply formula" && a.value == ("Result   " ++ nines)

-- Repeated grid gestures retarget the last pick until an edit, caret
-- action, change of focus or composition closes that span.
def ninetyNine := send (click launch ⟨16,3⟩) #[.paste "99"]
def pickA (leadIn : String) := click (send ninetyNine #[.insertText leadIn]) ⟨16,1⟩
def pickB (leadIn : String) := click (pickA leadIn) ⟨16,9⟩
def againAt (s : Screen) (k : Nat) :=
  let p := (Grid.rect s ⟨16,k⟩).center
  send s #[.pointerDown p .primary 2 {}, .pointerUp p .primary {}]
#guard ["=", "=SUM("].all fun leadIn =>
  let again := againAt (pickB leadIn) 17
  source (pickB leadIn) == leadIn ++ "A2" && source again == leadIn ++ "A3" &&
    again.app.book == ninetyNine.app.book && (cancel again).app.book == ninetyNine.app.book
#guard source (click (click overRef ⟨16,3⟩) ⟨16,9⟩) == "=SUM(A2)"
#guard [16,20].all fun id =>
  let bad := send ninetyNine #[.insertText "=SU"]
  let kept := click bad ⟨id,1⟩
  (choices bad.app).length == 1 && !shows bad "Apply formula" &&
    source kept == "=SU" && kept.app.inField && kept.app.book == ninetyNine.app.book
#guard ((finish (pickB "=SUM(")).app.page.get ⟨0,2⟩).source == "=SUM(A2"
#guard ((send (finish (pickB "=")) #[.undo]).app.page.get ⟨0,2⟩).source == "99"
#guard [send (pickA "=") #[.key .left {}, .key .right {}],
    send (pickA "=") #[.windowFocus false, .windowFocus true]].all fun s =>
  ((click s ⟨16,9⟩).app.page.get ⟨0,2⟩).source == "=A1"
def pickMark := send (pickA "=SUM(") #[.setMarked "ひ" 1 0 none]
#guard let kept := click pickMark ⟨16,9⟩
  kept.app.field == pickMark.app.field && kept.app.book == ninetyNine.app.book
def pickNext := send (click (cancel (pickA "=")) ⟨16,5⟩) #[.insertText "=A1"]
#guard ((click pickNext ⟨16,9⟩).app.page.get ⟨0,4⟩).source == "=A1"

def historySource := send Save.fresh #[.paste "1\t2", .paste "3\t4", .undo]
def started := insertFunction historySource
def empty := send started #[.key .backspace {}]
def afterDraftUndo := send empty #[.undo]

def blocked (w : Screen) :=
  let s := w.app
  !canUndo s && !canRedo s && !canSave s && !canReopen s && s.editing &&
    app.update s (.press (contextual s 50 3)) == (s, []) &&
    [saveRef, reopenRef, undoRef, redoRef, ⟨44,0⟩, ⟨45,2⟩].all (fun r =>
      app.update s (.press (scopedRef s r)) == (s, [])) &&
    (app.update s (.doublePress (grip 0))) == (s, []) &&
    let after := send w #[shortcut 's', shortcut 'r', .menuSelect 9 (scopedRef s undoRef),
      .menuSelect 9 (scopedRef s redoRef)]
    after.app.book == s.book && after.app.doc == s.doc && after.app.reading.isNone
#guard canSave historySource.app && canUndo historySource.app && canRedo historySource.app &&
  [started, empty, afterDraftUndo].all blocked && source empty == "" &&
  source afterDraftUndo == "=" && !afterDraftUndo.app.field.redoStack.isEmpty &&
  (send afterDraftUndo #[.redo]).app.book == started.app.book
#guard [send started #[.undo], send started #[shortcut 'z'], cancel empty,
    send afterDraftUndo #[shortcut 'z'], send started #[.menuSelect 9 (barRef started.app 41 0)]].all
  fun w => w.app.book == historySource.app.book && w.app.doc == historySource.app.doc && !w.app.inField
#guard (send (send started #[.insertText "S"]) #[.undo]).app.field.textString == "=" &&
  (send (send started #[.insertText "S"]) #[.undo, .undo]).app.book == historySource.app.book
#guard (app.update started.app (.press (barRef started.app 41 0))).1.book == historySource.app.book &&
  (app.update afterDraftUndo.app (.press (barRef started.app 41 0))) == (afterDraftUndo.app, [])
#guard shows (insertFunction full) "Clear a destination and leave it outside the selection."

-- An error which has already been saved does not trap the selection.
def savedAtC (text : String) := send (click launch ⟨16,3⟩) #[.paste text]
#guard ["=SUM(", "=A17"].all fun text =>
  let saved := savedAtC text
  [bar saved, againAt saved 3].all fun openCell =>
    [click openCell ⟨16,9⟩, click openCell (headerRef 1)].all fun left =>
      !left.app.inField && left.app.doc == saved.app.doc && left.app.book.past == saved.app.book.past &&
        left.app.page.selection != saved.app.page.selection && left.app.page.cells == saved.app.page.cells
#guard source (click (insertFunction (bar (savedAtC "=SUM("))) ⟨16,1⟩) == "=SUM(A1"
def originalCall := send (bar (savedAtC "=SUM(A1)")) #[.key .home {}]
def selectArg := send originalCall ((Array.replicate 5 (.key .right {})) ++
  Array.replicate 2 (.key .right {shift := true}))
#guard [click selectArg ⟨16,1⟩, click (click selectArg ⟨16,9⟩) ⟨16,1⟩].all fun back =>
  source back == "=SUM(A1)" && !back.app.editing &&
    source (click back ⟨16,17⟩) == "=SUM(A3)" && back.app.book == originalCall.app.book

def badSheet := send launch #[shortcut 'n' true, .insertText "=SUM("]
def switchByDouble (s : Screen) (n : Nat) :=
  let p := (Grid.rect s ⟨35,n⟩).center
  send s #[.pointerDown p .primary 2 {}, .pointerUp p .primary {}]
def sheetRoutes (s : Screen) :=
  [send s #[shortcut 'n' true], command s newRef, click s (scopedRef s.app newRef),
   click s ⟨35,0⟩, command s ⟨35,0⟩, switchByDouble s 0, switchByDouble s 1] ++
  [0,1,2,3].map fun k => command s ⟨33,k⟩
#guard [badSheet, send badSheet #[.setMarked "一" 1 0 none]].all fun before =>
  before.app.slot == 1 && (sheetRoutes before).all fun after =>
    after.app.book == before.app.book && after.app.doc == before.app.doc &&
    after.app.field == before.app.field && after.app.inField && !after.app.naming
#guard (command (send launch #[.insertText "=1/0"]) newRef).app.slot == 1 &&
  (click (send launch #[.insertText "=1/0"]) ⟨16,9⟩).app.value ⟨0,0⟩ == .error .divZero &&
  (click badSheet (barRef badSheet.app 41 1)).app.value ⟨0,0⟩ == .error .parse
#guard (command proposal newRef).app.book == row.app.book

def nearlyFull := "=" ++ String.ofList (List.replicate 1019 '1') ++ "+"
def lastPick := pickA nearlyFull
def refusedPick :=
  let p := (Grid.rect lastPick ⟨16,1⟩).center
  let q := (Grid.rect lastPick ⟨16,10⟩).center
  send lastPick #[.pointerDown p .primary 1 {}, .pointerMove q, .pointerUp q .primary {}]
#guard refusedPick.app.notice == .tooLong && lastPick.app.field == refusedPick.app.field &&
  lastPick.app.pointing == refusedPick.app.pointing && lastPick.app.book == refusedPick.app.book &&
  source (click refusedPick ⟨16,9⟩) == nearlyFull ++ "A2"

end Sheet.Desktop.Tests.FormulaBar
