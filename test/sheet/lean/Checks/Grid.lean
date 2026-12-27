import Checks.Desktop
import Cairn.Fuzz.Metrics
import Cairn.Layout.Check

namespace Sheet.Desktop.Tests.Grid
open Cairn Cairn.Runtime

def rect (s : Screen) (r : ControlRef) := ((find s.laid r).map (·.node.rect)).getD ⟨0,0,0,0⟩

/-- Generate positions and displacements, then run the same encoded window step
as the ABI. Check real control rects, focus, history and viewport repair. -/
def replay (seed : Nat) : Bool := Id.run do
  let n := (Fuzz.Rng.ofSeed seed).state
  let cfg : Runtime.Config := { metrics := Fuzz.randomMetrics n }
  let step := fun rs es => desktopBytes cfg rs (encodeEvents es)
  let start := Runtime.start app cfg (app.minSize initial) 200
  let c : Fin colCount := ⟨n.toNat % colCount, Nat.mod_lt _ (by decide)⟩
  let h := rect start (grip c)
  let a := rect start (cellRef ⟨0, c⟩)
  let p : Point := ⟨h.x + Int.ofNat (seed % 10), h.center.y⟩
  if h.w != 10 || h.center.x != a.x + a.w || hitRef start.laid p != some (grip c) then return false
  let dx := (Int.ofNat (n.toNat % 400)) + 4
  let q := { p with x := p.x + dx }
  let down := step start #[primary p, .pointerMove ⟨p.x - 880, p.y⟩]
  if (rect down (cellRef ⟨0, c⟩)).w != 40 then return false
  let wide := step down #[.pointerMove ⟨p.x + 1000, p.y⟩]
  if (rect wide (cellRef ⟨0, c⟩)).w != 640 then return false
  let finish := step wide #[upAt q]
  let direct := step start #[primary p, upAt q]
  if finish.app != direct.app || finish.app.widths[c.val] != some (a.w + dx).toNat ||
      finish.ui.focus != some (editor finish.app) || (send finish #[.undo]).app.book.current != start.app.book.current then return false
  let back := step start #[primary p, .pointerMove q, upAt p]
  if back.app != start.app then return false
  let lost := step down #[.pointerHover q, upAt q]
  if lost.app.widths[c.val] != none || lost.ui.pressed.isSome || lost.app.editing then return false
  let marked := step finish #[.setMarked "５" 0 1 none, toggle, .resize ⟨975, 610⟩, toggle]
  if !marked.app.inCell || marked.app.field.marked != some (0, 1) || marked.ui.focus != some (editor marked.app) then return false
  let next := step marked #[.insertText "67", .key .tab {}, .insertText "8", .key .enter {}]
  if (next.app.page.get ⟨0, 0⟩).source != "67" || (next.app.page.get ⟨0, 1⟩).source != "8" ||
      selection next != [10] || next.app.book.past.length != 3 then return false
  let endView := step next #[.menuSelect 9 freezeRef, .menuSelect 9 ⟨21, 0⟩, .scroll ⟨300, 250⟩ 5000 5000]
  let last := find endView.laid ⟨16, 128⟩
  return (last.any fun t => t.visible == t.node.rect && t.visible.nonempty) &&
    (rect endView ⟨16, 8⟩).y == a.y && endView.ui.scrollOf yAxis > 0 &&
    endView.app.page.frozenRows == 1 && endView.app.page.cells == next.app.page.cells && history.check endView.app &&
    Layout.checkPressable endView.ui.size endView.laid && Layout.controlRectsNonempty endView.laid

#guard (List.range 10).all fun i => replay (77 + i)

def neighbors := send (click launch ⟨16,2⟩) #[.paste "11\t12\n21\t22\n31\t32\n41\t42"]
def single := click neighbors ⟨16,10⟩
def reversed := send (click neighbors ⟨16,19⟩) #[.key .up {shift := true}, .key .left {shift := true}]
#guard selection single == [10] && selection reversed == [10,11,18,19]
#guard [single, reversed].all fun before =>
  [Key.backspace, .delete].all fun k =>
    [({} : Mods), { command := true }, { option := true }].all fun mods =>
      let after := send before #[.key k mods]
      let w := before.app.book.current
      after.app.book.current == (Workbook.update before.app.book .clear).state.current && (send after #[.undo]).app.book.current == w

#guard [single, reversed].all fun before =>
  [Key.home, .finish].all fun key =>
    let p : Pos := if key == .home then ⟨0,0⟩ else ⟨15,7⟩
    let jump := send before #[.key key { command := true }]
    let extend := send before #[.key key { command := true, shift := true }]
    jump.app.page.selection == ⟨p, p⟩ &&
    extend.app.page.selection == ⟨before.app.page.selection.anchor, p⟩

def visible (s : Screen) (k : Nat) := (find s.laid ⟨16,k⟩).any fun t =>
  t.visible == t.node.rect && t.visible.nonempty

def lastSheet : Worksheet := { selection := ⟨⟨15,7⟩, ⟨15,7⟩⟩ }
def scrollable := send launch #[.clock {}, .menuSelect 9 ⟨21,0⟩]
def loadedLast := send scrollable #[.reply 0 (.bytes (Codec.encode lastSheet))]
def loading := command loadedLast reopenRef
def loadedFirst := send loading #[.reply 1 (.bytes (bytesOf opening))]
#guard visible scrollable 1 && !visible scrollable 128 &&
  visible loadedLast 128 && !visible loadedLast 1 && loadedLast.app.page.selection == lastSheet.selection &&
  visible loadedFirst 1 && !visible loadedFirst 128 && loadedFirst.app.book.current == opening
def busy := send loading #[.setMarked "７" 0 1 none]
def refused := send busy #[.reply 1 (.bytes (bytesOf opening))]
#guard busy.app.editing && busy.app.field.marked.isSome && refused.app.field == busy.app.field &&
  refused.app.book == busy.app.book && rect refused (editor refused.app) == rect loadedLast ⟨16,128⟩ && refused.app.fileNotice == .kept

def markedLimit := "=" ++ String.ofList (List.replicate 341 '界')
def atLimit := send launch #[.setMarked markedLimit 1 2 none]
def refusedMark := send atLimit #[.setMarked (markedLimit ++ "界") 0 0 (some (0, 1))]
def smaller := send refusedMark #[.insertText "18"]
#guard markedLimit.utf8ByteSize == Workbook.maxSourceBytes &&
  atLimit.app.field.textString == markedLimit && atLimit.app.field.marked.isSome &&
  refusedMark.app == { atLimit.app with notice := .tooLong } &&
  smaller.app.field.textString == "18" && smaller.app.field.marked.isNone
def bar := click launch (editor launch.app)
def almost := send bar #[.insertText (String.ofList (List.replicate 1023 '4'))]
def oneTooMany := send almost #[.insertText "é"]
#guard !almost.app.inCell && oneTooMany.app == { almost.app with notice := .tooLong } &&
  (send oneTooMany #[.insertText "5"]).app.field.textString.utf8ByteSize == Workbook.maxSourceBytes
#guard (send oneTooMany #[.undo]).app.field.textString == "" &&
  (send oneTooMany #[.undo, .redo]).app.field.text == almost.app.field.text
#guard (send atLimit #[.paste ""]).app == atLimit.app

-- A validation label shares the bar's width. Navigation and copy leave
-- its geometry intact, including a stale span after a refused replacement.
def invalidBar := send bar #[.insertText (String.ofList (List.replicate 129 'x'))]
#guard [invalidBar, oneTooMany, send bar #[.paste "1\n2"],
    send bar #[.insertText "7" (some (2,3))]].all fun rejected =>
  let ref := editor rejected.app
  let moved := send rejected #[.key .finish {}, .key .left {shift := true}, .selectAll, .copy]
  let retry := send moved #[.insertText "8"]
  rejected.app.notice != .ready && moved.app.notice == rejected.app.notice &&
    rect moved ref == rect rejected ref && moved.app.field.text == rejected.app.field.text &&
    (send moved #[.key .escape {}]).app.notice == .ready &&
    retry.app.notice == .ready && retry.app.field.textString == "8" &&
    ((send retry #[.key .enter {}]).app.page.get ⟨0,0⟩).source == "8"

-- An accepted composition can have the same text as before. It must
-- still supersede the old tooLong result during explicit replacement.
#guard
  let retry := send oneTooMany #[.setMarked "4" 1 0 (some (0,1))]
  retry.app.notice == .ready && retry.app.field.text == oneTooMany.app.field.text &&
    retry.app.field.marked == some (0,1)

-- An out-of-budget legacy v1 integer survives a rejected export and Cut.
def huge : Worksheet := { cells := .ofFn fun r => .ofFn fun c =>
  if r.val == 0 && c.val == 0 then some (10 ^ 1025) else none }
def opened := send launch #[.clock {}, .reply 0 (.bytes (Codec.encode huge))]
#guard opened.app.book == launch.app.book && !opened.app.verified &&
  opened.app.fileNotice == .invalid && !canSave opened.app

-- The one-point frozen divider belongs to the last frozen row. The
-- very next point belongs to the visible scrolling row, here row 5.
def dividerView := send neighbors #[.menuSelect 9 ⟨21,0⟩, .menuSelect 9 freezeRef,
  .scroll ⟨255,236⟩ 0 108]
def toDivider (header : Bool) (dy : Int) : Bool := Id.run do
  let a := rect dividerView ⟨16,1⟩
  let start := (rect dividerView (if header then headerRef 8 else ⟨16,3⟩)).center
  let p := Point.mk (if header then start.x else a.center.x) (a.y + a.h + dy)
  let held := send dividerView #[primary start, .pointerMove p]
  let release := send held #[upAt p]
  let w := release.app.book.current
  let last := if dy == 1 then 4 else 0
  let erased := send release #[.key .backspace {}]
  return w.active.selection.focus.row.val == last && held.app.book == release.app.book &&
    (erased.app.page.get ⟨0,1⟩).source.isEmpty &&
    (erased.app.page.get ⟨1,1⟩).source == (if dy == 1 then "" else "21") &&
    (send erased #[.undo]).app.book.current == w

#guard [true,false].all fun h => [-1,0,1].all (toDivider h)

def populated := send launch #[.paste "1234"]

-- A correction can start with exactly the digit already in the cell.
-- Only a different draft needs the hint. Both marks block Clear Contents.
#guard [true, false].all fun inspector =>
  let s := if inspector then populated else send populated #[toggle]
  let ref := editor s.app
  let idle := click s ref
  let mark := fun digit => send idle #[.setMarked digit 1 0 (some (3,4))]
  let same := mark "4"
  let changed := mark "8"
  let hint := "Return to apply · Esc to cancel"
  let endMark := click same ref
  same.app.editing && same.app.field.marked == some (3,4) && !canClear same.app &&
    rect same ref == rect idle ref && !shows same hint && rect endMark ref == rect idle ref &&
    canClear endMark.app && endMark.app.book == idle.app.book &&
    changed.app.editing && !canClear changed.app && shows changed hint &&
    (rect changed ref).w < (rect idle ref).w

def replaceAtEnd := send populated #[.insertText "1234", .key .finish {}]
def largeMark := Event.setMarked (String.ofList (List.replicate 342 '界')) 0 0 (some (1,2))
def invalidTargets := [Event.insertText "7" (some (1,343)), .setMarked "7" 0 1 (some (1,343)),
                       .insertText "7" (some (4,3))]
#guard [replaceAtEnd, send replaceAtEnd #[.setMarked "5" 1 0 (some (1,2))]].all fun original =>
  invalidTargets.all fun op =>
    let batched := send original #[largeMark,op]
    let separate := send (send original #[largeMark]) #[op]
    let retry := send separate #[.insertText "7" (some (1,2))]
    batched.app == separate.app && { batched.app with notice := original.app.notice } == original.app &&
    shows separate "Entry changed. Try again." && retry.app.field.textString == "1734" &&
    retry.app.book == original.app.book
#guard invalidTargets.all fun op =>
  let result := send replaceAtEnd #[largeMark, op, .key .enter {}]
  result.app.book == replaceAtEnd.app.book && result.app.doc == replaceAtEnd.app.doc

#guard [true,false].all fun back =>
  let start := click launch ⟨16,if back then 1 else 128⟩
  let draft := send start #[.insertText "-"]
  let check := send draft #[.key .tab {shift := back}]
  let again := send check #[.key .tab {}]
  check.ui.focus == some gridlinesRef && check.app == draft.app &&
    again.ui.focus == some (editor again.app) && again.app == draft.app

-- Mono metrics put the end at x+67 in a 74pt cell. Press four digits
-- back, cross out of the row, re-enter and type. A fresh hover after
-- a lost up or a window blur must also end extension.
def fieldPress : Bool := Id.run do
  let start := send launch #[.insertText "-1234567890"]
  let r := rect start (editor start.app)
  let p : Point := ⟨r.x + 35, r.center.y⟩
  let jitter := { p with x := p.x + 1 }
  let q := { p with x := p.x + 24 }
  let down := send start #[primary p]
  let click := send down #[.pointerMove jitter, upAt jitter, .insertText "0"]
  let dragged := send down #[.pointerExit, .pointerMove q, upAt q, .insertText "0"]
  let restored := send dragged #[.undo]
  let again := send restored #[.key .escape {}, .insertText "77", .key .home {}]
  let lost := [Event.pointerHover q, .windowFocus false].all fun stop =>
    let t := send down #[stop, .pointerMove q, upAt q, .windowFocus true]
    t.ui.pressed.isNone && t.app.field.caret == 7 && t.app.field.anchor == 7
  return r.w == 74 && down.ui.pressed == some (editor start.app) && lost &&
    click.app.field.textString == "-12345607890" && dragged.app.field.textString == "-12345600" &&
    restored.app.field.textString == "-1234567890" && restored.app.field.anchor == 7 &&
    restored.app.field.caret == 10 && again.app.fieldScroll == 0 && again.app.field.caret == 0

#guard fieldPress

-- Equal bytes at different addresses must not give the host the same
-- replacement target. A stale ref cannot edit, cancel or submit a draft.
def twins := send launch #[.paste "1234\t1234", .key .home {}]
def second := send twins #[.key .right {}]
def active := send second #[.insertText "5"]
#guard twins.app.field == second.app.field && twins.ui.focus == some ⟨25,0⟩ &&
  second.ui.focus == some ⟨25,2⟩ && active.ui.focus == second.ui.focus &&
  (find active.laid ⟨25,3⟩).isSome && (find active.laid ⟨25,0⟩).isNone
#guard [twins, second, active, loadedLast, loadedFirst, reversed, undone, redone].all fun rs =>
  rs.ui.focus == some (editor rs.app) && (find rs.laid (editor rs.app)).isSome
#guard [0,1,4,255,256].all fun k =>
  let ref := ControlRef.mk 25 k
  [Cairn.Action.edit ref (.insert "7"), .submit ref, .cancel ref].all fun a =>
    app.update active.app a == (active.app, [])
#guard app.update second.app (.edit ⟨25,3⟩ (.insert "7")) == (second.app, [])
#guard (send loadedLast #[.insertText "9"]).app.field.textString == "9" &&
  loadedLast.ui.focus == some ⟨25,510⟩ && loadedFirst.ui.focus == some ⟨25,512⟩
#guard (send second #[.key .tab {}, .insertText "9", .key .enter {}, .insertText "8"]).ui.focus == some ⟨25,20⟩

-- Shift belongs to the press. A release after the modifier lifts, a
-- reversed drag and subsequent key extensions all retain the same anchor.
def extendTo (s : Screen) (key : Nat) (through : Option Nat := none) : Screen :=
  let p := (rect s ⟨16,key⟩).center
  let q := (rect s ⟨16,through.getD key⟩).center
  send s #[.pointerHover p, .pointerDown p .primary 1 { shift := true }, .pointerMove q, upAt q]

#guard
  let back := extendTo single 2
  let forward := extendTo back 26
  let across := extendTo forward 18 (some 3)
  let shrink := send across #[.key .down {shift := true}]
  selection back == [2,10] && selection forward == [10,18,26] &&
    selection across == [2,3,10,11] && selection shrink == [10,11] &&
    shrink.app.page.selection.anchor == single.app.page.selection.anchor &&
    shrink.ui.focus == some (editor shrink.app) && shrink.app.book.past == single.app.book.past &&
    selection (click shrink ⟨16,26⟩) == [26]

#guard
  let draft := send single #[.insertText "7"]
  let extended := extendTo draft 26
  selection extended == [10,18,26] && (extended.app.page.get ⟨1,1⟩).source == "7" &&
    extended.ui.focus == some (editor extended.app) && !extended.app.editing

-- The second operand is itself a formula. Its precedent is not a
-- direct read of A1. Reversed ranges, repeated names and case are legal.
#guard
  let data := send launch #[.paste "=SUM(B4+E8)\t=sum(C3:B2,b2)"]
  let indirect := send (click data ⟨16,61⟩) #[.paste "=F8"]
  let five := send (click indirect ⟨16,62⟩) #[.paste "5"]
  let four := send (click five ⟨16,26⟩) #[.paste "4"]
  let a := click four ⟨16,1⟩
  let b := click a ⟨16,2⟩
  let inputs := inputColors a.app
  display a.app ⟨0,0⟩ == "9" && inputs.length == 2 &&
    (inputs.lookup ⟨3,1⟩).map Prod.snd == some blue && (inputs.lookup ⟨7,4⟩).map Prod.snd == some rose &&
    (inputColors b.app).length == 4 &&
    (Formula.rectangle ⟨1,1⟩ ⟨2,2⟩).all (fun p => (inputColors b.app).lookup p == some (⟨⟨2,2⟩,⟨1,1⟩⟩, blue)) &&
    [extendTo a 2, click a ⟨16,26⟩, command a newRef, send a #[.insertText "=B1"]].all
      (fun t => (inputColors t.app).isEmpty)

def dragFill (s : Screen) (target : Nat) : Screen :=
  let start := (rect s (seriesRef s.app)).center
  let finish := (rect s ⟨16,target⟩).center
  send s #[primary start, .pointerMove finish, upAt finish]

def gripAt (s : Screen) (key : Nat) : Bool :=
  let r := rect s ⟨16,key⟩
  let ref := seriesRef s.app
  let corner : Point := ⟨r.x + r.w, r.y + r.h⟩
  let h := rect s ref
  h.center == corner && h.w == 12 && h.h == 12 &&
    hitRef s.laid corner == some ref && Layout.checkPressable s.ui.size s.laid &&
    Layout.controlRectsNonempty s.laid

#guard
  let data := send (click launch ⟨16,2⟩) #[.resize ⟨940,680⟩, .paste "1\t4\n2\t5\n3\t6\n4\t7\n5\t8"]
  let first := click data ⟨16,3⟩
  let s := extendTo first 19
  let r := rect first ⟨16,19⟩
  let p : Point := ⟨r.x + r.w, r.y + r.h⟩
  let hover := send s #[.pointerMove p]
  let above := { p with y := p.y - 5 }
  let below := { p with y := p.y + 5 }
  let jitter := send s #[primary above, .pointerMove below, upAt below]
  let neighbor := { p with x := p.x + 6 }
  let behind := pointerLayer {} s (primary neighbor)
  let drag := send hover #[primary p, .pointerMove ⟨p.x, p.y + 42⟩]
  r.w == 83 && (rect s ⟨16,19⟩) == r && hover.ui.hover == some (seriesRef s.app) &&
    jitter.app.book == s.app.book && hitRef behind neighbor == some ⟨16,28⟩ &&
    Layout.checkPressable s.ui.size behind && Layout.controlRectsNonempty behind &&
    drag.app.fillTo == some ⟨4,2⟩ &&
    [s, hover, drag, send s #[.windowFocus false], extendTo (click data ⟨16,19⟩) 3].all
      (fun t => gripAt t 19)

def seedNumbers := send (click launch ⟨16,2⟩) #[.paste "1\n2\n3"]
#guard
  let s := seedNumbers
  let ref := seriesRef s.app
  let h := (rect s ref).center
  let p := (rect s ⟨16,42⟩).center
  let preview := send s #[primary h, .pointerMove p]
  let next := send preview #[upAt p]
  let undo := send next #[.undo]
  let redo := send undo #[.redo]
  hitRef s.laid h == some ref && Layout.checkPressable s.ui.size s.laid &&
    Layout.controlRectsNonempty s.laid && preview.app.fillTo == some ⟨5,1⟩ &&
    preview.app.book == s.app.book && preview.app.doc == s.app.doc &&
    next.app.fillTo.isNone && next.app.page.copyTSV == "1\n2\n3\n4\n5\n6\n" &&
    next.ui.focus == some (editor next.app) && next.app.book.past.length == s.app.book.past.length + 1 &&
    undo.app.book.current == s.app.book.current && redo.app.book == next.app.book &&
    history.check next.app && (Workbook.decode (bytesOf next.app.book.current)).toOption == some next.app.book.current

#guard
  let s := seedNumbers
  let h := (rect s (seriesRef s.app)).center
  let point := fun key => (rect s ⟨16,key⟩).center
  let p := point 42
  let preview := send s #[primary h, .pointerMove p]
  let quiet := fun (t : Screen) => t.app.book == s.app.book && t.app.fillTo.isNone
  quiet (send s #[primary h, upAt h]) && quiet (send s #[primary h, upAt p]) &&
    quiet (send preview #[upAt (point 34)]) && quiet (dragFill s 43) && quiet (dragFill s 10) &&
    [Event.key .escape {}, .windowFocus false, .pointerExit, .pointerHover p, .resize ⟨980,640⟩].all
      (fun stop => quiet (send preview #[stop, .pointerMove p, upAt p]))

#guard
  let s := send (click launch ⟨16,27⟩) #[.paste "9\t6\t3"]
  let back := extendTo (click s ⟨16,29⟩) 27
  let up := send (click launch ⟨16,25⟩) #[.paste "-2\n-0.75\n0.5"]
  let tenth := send launch #[.paste "0.1\t0.2\t0.3"]
  (dragFill back 25).app.page.copyTSV == "15\t12\t9\t6\t3\n" &&
    (dragFill back 32).app.page.copyTSV == "9\t6\t3\t0\t-3\t-6\n" &&
    (dragFill up 1).app.page.copyTSV == "-5.75\n-4.5\n-3.25\n-2\n-0.75\n0.5\n" &&
    (dragFill tenth 6).app.page.copyTSV == "0.1\t0.2\t0.3\t0.4\t0.5\t0.6\n"

-- An 8-point drift from the grip center crosses the column boundary.
-- Only the source column may change. A true diagonal cancels.
#guard
  let s := seedNumbers
  let h := (rect s (seriesRef s.app)).center
  let r := rect s ⟨16,42⟩
  let drift : Point := ⟨h.x + 8, r.center.y⟩
  let done := send s #[primary h, .pointerMove drift, upAt drift]
  let above : Point := ⟨h.x - 1, h.y - 12⟩
  hitRef s.laid drift == some ⟨16,43⟩ &&
    done.app.page.copyTSV == "1\n2\n3\n4\n5\n6\n" && (done.app.page.get ⟨5,2⟩).source.isEmpty &&
    selection (send s #[primary above, upAt above]) == [18] &&
    (dragFill s 43).app.book == s.app.book &&
    app.update done.app (.drag (seriesRef s.app) ⟨h,drift,some ⟨16,42⟩,false,true⟩) == (done.app, [])

#guard ["1", "1\n2\n4", "1\n\n3", "a\nb", "1\n=2", "1\t2\n3\t4", "1\t2\t3\t4\t5\t6\t7\t8"].all fun text =>
  let s := send launch #[.paste text]
  (series? s.app).isNone && (find s.laid (seriesRef s.app)).isNone

-- A long straight drag may wobble across either seam. The last
-- preview must still match, and a genuine diagonal must cancel.
#guard
  let vertical := seedNumbers
  let horizontal := send launch #[.paste "1\t2\t3"]
  let drift := fun (s : Screen) (v : Bool) (dx : Int) =>
    let h := (rect s (seriesRef s.app)).center
    let t := (rect s ⟨16,if v then 42 else 6⟩).center
    let p : Point := if v then ⟨h.x + dx,t.y⟩ else ⟨t.x,h.y + dx⟩
    let diagonal := if v then { p with x := h.x + 36 } else { p with y := h.y + 36 }
    let preview := send s #[primary h, .pointerMove p]
    let commit := send preview #[upAt p]
    let lost := send preview #[.pointerMove diagonal, upAt p]
    let mismatch := send preview #[upAt diagonal]
    let neighbor : Pos := if v then ⟨5,2⟩ else ⟨1,5⟩
    (commit.app.page.get neighbor).source.isEmpty &&
      commit.app.page.copyTSV == (if v then "1\n2\n3\n4\n5\n6\n" else "1\t2\t3\t4\t5\t6\n") &&
      lost.app.book == s.app.book && mismatch.app.book == s.app.book
  [-14,0,14].all fun n => drift vertical true n && drift horizontal false n

def pannedGrid :=
  let h := (rect launch (grip 0)).center
  let q := { h with x := h.x + 100 }
  send launch #[primary h, .pointerMove q, upAt q, .menuSelect 9 ⟨21,0⟩, .menuSelect 9 freezeRef]

#guard
  let scroll := Event.scroll ⟨300,250⟩ 5000 5000
  let top := send (click pannedGrid ⟨16,2⟩) #[.paste "1\t2\t3", scroll]
  let below := send (click pannedGrid ⟨16,2⟩) #[.paste "1\n2\n3", scroll]
  let last := send (click (send pannedGrid #[scroll]) ⟨16,112⟩) #[.paste "1\n2\n3", scroll]
  let h := (rect last (seriesRef last.app)).center
  let p := Point.mk h.x (rect last ⟨16,96⟩).center.y
  top.ui.scrollOf xAxis > 0 && top.ui.scrollOf yAxis > 0 && top.app.frozenRows == 1 &&
    gripAt top 4 && gripAt last 128 &&
    (find below.laid (seriesRef below.app)).any (fun t => !decide t.visible.nonempty) &&
    Layout.checkPressable below.ui.size below.laid &&
    (send last #[primary h, .pointerMove p, upAt p]).app.page.copyTSV == "-1\n0\n1\n2\n3\n"

-- In the tightest margin there are only four points to the status bar.
-- Both halves of the grip must still be visible and centered on H16.
#guard
  let s := send pannedGrid #[.resize ⟨864,596⟩, .scroll ⟨300,250⟩ 5000 5000]
  let t := send (click s ⟨16,112⟩) #[.paste "1\n2\n3", .scroll ⟨300,250⟩ 5000 5000]
  let h := rect t (seriesRef t.app)
  let r := rect t ⟨16,128⟩
  h.center == ⟨r.x + r.w,r.y + r.h⟩ && h.w == 8 && h.h == 8 &&
    hitRef t.laid h.center == some (seriesRef t.app) && Layout.checkPressable t.ui.size t.laid &&
    (find t.laid (seriesRef t.app)).any fun grip => grip.visible == h

end Sheet.Desktop.Tests.Grid
