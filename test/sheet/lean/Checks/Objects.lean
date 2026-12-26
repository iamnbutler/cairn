import Checks.Live
import Checks.FormulaBar

/-! Exercise the same menu records, press targets and keyboard adapter as the host.
The diagram oracle reads draw rectangles independently of the renderer. -/
namespace Sheet.Desktop.Tests.Objects
open Cairn

def add (w : Screen) (claim : Nat) :=
  send w #[.menuSelect 9 (contextual w.app claim 0)]
def pick (w : Screen) (claim : Nat) (i := 0) := click w (contextual w.app claim i)
def ready := send Save.fresh #[.paste "Key\tValue\nA\t-2\nB\t=2*B2+8\nC\t0\nD\t\nE\t=1/0\nF\tNA"]
def styled := pick ready 50 3
def table := add styled 46
def chart := add table 47
def asTable := pick chart 49 3
def noHeader := pick asTable 51 1
def removed := pick asTable 51
def restored := command removed undoRef

#guard styled.app.page.objects.isEmpty && table.app.page.objects.length == 1 &&
  chart.app.page.objects.length == 2 && (chart.app.page.get ⟨2,1⟩).source == "=2*B2+8" &&
  (chart.app.page.get ⟨2,1⟩).style.format == .currency &&
  !canInsert table.app false && canInsert table.app true && shows table "Numeric sums" &&
  columnSum table.app (objectArea table.app) {} 1 == "2"
#guard noHeader.app.artifact == some (⟨styled.app.page.selection, .table {header := false}⟩ : Workbook.Artifact)
#guard [table,chart,asTable,noHeader,removed,restored].all fun w =>
  w.app.page.cells == styled.app.page.cells && w.app.cache == styled.app.cache &&
  w.app.page.selection == styled.app.page.selection && history.check w.app
#guard restored.app.book.current == chart.app.book.current &&
  (command restored redoRef).app.book == removed.app.book &&
  (pick removed 51).app.book.current == styled.app.book.current

def bars (w : Screen) : List (Int × Int × Color) :=
  (Frame.ofLaid w.ui w.laid).draws.toList.filterMap fun
    | .rect r (some c) _ _ => if r.h == 10 && (c == chartInk || c == lossInk) then some (r.x,r.w,c) else none
    | _ => none

def altered := send (click chart (cellRef ⟨1,1⟩)) #[.paste "1"]
def signed (w : Screen) := match bars w with
  | [(x,35,col),(y,69,c)] => x+35 == y && col == lossInk && c == chartInk
  | _ => false
#guard signed chart && ["Text","Blank","#DIV/0!","0","4","-2"].all (shows chart)
#guard !signed altered && Live.value altered ⟨2,1⟩ == .number 10 &&
  (bars altered).map (·.2.1) == [10,104] &&
  signed (command altered undoRef) && bars (send altered #[.undo,.redo]) == bars altered
#guard bars (pick chart 51 4) == [] && bars (pick chart 51 5) == []
#guard (scaleFor []).x 0 == 56 && (scaleFor [0,0]).x 0 == 56 &&
  (scaleFor [-3,-1]).x 0 == 108 && (scaleFor [1,4]).x 0 == 4 &&
  (scaleFor [mkRat (-1) 10,mkRat 1 10]).x 0 == 56
def legacy := send (click Live.old (cellRef ⟨1,0⟩)) #[.paste "0",.key .up {shift := true}]
def legacyChart := add legacy 47
#guard shows legacyChart "Text" && shows legacyChart "0" && bars legacyChart == [] &&
  (legacyChart.app.page.get ⟨0,0⟩).legacyLabel

def replaced := add (pick chart 51) 47
def duplicate := Live.sheetCmd chart 1
def opposite := click chart (cellRef ⟨5,5⟩)
def staleAt (prior next : Screen) (claim k : Nat) : Bool :=
  let ref := contextual prior.app claim k
  app.update next.app (.press ref) == (next.app, [])
#guard [opposite,asTable,duplicate,replaced,restored,command restored redoRef,
    send chart #[.undo,.redo],Live.tab duplicate 0].all fun next =>
  staleAt chart next 51 0 && staleAt chart next 51 4 && staleAt chart next 52 0
#guard staleAt ready (click ready (cellRef ⟨0,1⟩)) 50 3 &&
  staleAt ready (click ready (cellRef ⟨0,1⟩)) 47 0 &&
  (app.update ready.app (.press ⟨42,3⟩)).1 == ready.app

def fullPage := (List.range 8).foldl (fun w _ => add w 47) ready
def withRedo := command (pick fullPage 51 4) undoRef
#guard withRedo.app.page.objects.length == 8 && shows withRedo "Sheet limit · 8 items" &&
  !withRedo.app.book.future.isEmpty && !canInsert withRedo.app true && !canInsert withRedo.app false &&
  (add withRedo 47).app == withRedo.app && (add withRedo 46).app == withRedo.app
#guard let s := { ready.app with generation := 16777216 }
  !canInsert s true && !canInsert s false && !currentKey s 0 && !canStyle s 0

def rename := pick table 53
def nameDraft := send rename #[.insertText "  ",.key .enter {}]
def resized := command nameDraft ⟨45,2⟩
def valid := send resized #[.selectAll,.insertText "Sheet 1",.key .enter {}]
def newName := pick valid 53
#guard nameDraft.app.editing && nameDraft.app.notice == .invalidEdit .invalidName &&
  resized.app.tableName == some 0 && editor resized.app == editor rename.app &&
  resized.ui.focus == some (editor rename.app) && valid.app.page.name == "Sheet 1" &&
  valid.app.artifact.any (·.name == "Sheet 1") && !valid.app.editing
#guard [editor table.app,editor rename.app,⟨34,0⟩,⟨56,0⟩].all fun r =>
  (app.update newName.app (.edit r (.insert "stale"))).1 == newName.app &&
  (app.update newName.app (.submit r)).1 == newName.app
#guard (send newName #[.selectAll,.key .backspace {},.key .enter {}]).app.artifact.any (·.name.isEmpty)

-- Unmarking on pointer down must keep the exact same viewport for the
-- drag, even if the marked name happens to equal the selected cell.
def equalMark (isTable : Bool) : Bool := Id.run do
  let text := String.ofList (List.replicate 62 '8')
  let base := send Save.fresh #[.paste text]
  let name := if isTable then pick (add base 46) 53 else Live.sheetCmd base 0
  let field := editor name.app
  let w := send name #[.selectAll,.setMarked text 62 0 none]
  let r := Grid.rect w field
  let p : Point := ⟨r.x+min 390 (r.w-12),r.center.y⟩
  let q : Point := ⟨p.x+1,p.y⟩
  let down := send w #[primary p]
  let done := send down #[.pointerMove q, upAt q, .insertText "A"]
  return field.claim == (if isTable then 54 else 56) && w.app.field.marked.isSome &&
    r.w > 20 && Grid.rect down field == r && done.app.field.textString.length == 63 &&
    done.app.field.textString.toList.count '8' == 62 && done.app.book == name.app.book

#guard equalMark true
#guard equalMark false

-- A single physical Tab press without completion deliberately commits the error.
def c1 := send (click Save.fresh (cellRef ⟨0,2⟩)) #[.paste "99"]
def tabError (base : Screen) (text : String) (back : Bool) : Bool :=
  let draft := send base #[.insertText text]
  let done := send draft #[.key .tab {shift := back}]
  let undo := command done undoRef
  (choices draft.app).isEmpty && Live.source done ⟨0,2⟩ == text &&
    done.app.page.selection.origin == ⟨0, if back then 1 else 3⟩ &&
    (match done.app.value ⟨0,2⟩ with | .error _ => true | _ => false) &&
    undo.app.book.current == base.app.book.current && Live.source undo ⟨0,2⟩ == "99"

#guard [c1,add c1 46].all fun w =>
  ["=SUM(","=A17"].all (fun text => tabError w text false && tabError w text true) &&
  (send w #[.insertText "=SU",.key .tab {}]).app.field.textString == "=SUM("
#guard [c1,add c1 46].all fun w =>
  let marked := send w #[.insertText "=A",.setMarked "17" 0 2 none]
  let stayed := send marked #[.key .tab {},.key .tab {shift := true}]
  stayed.app.field == marked.app.field && stayed.app.book == w.app.book &&
    let edge := send (click w (cellRef ⟨0,0⟩)) #[.insertText "=A17"]
    let side := send edge #[.key .tab {shift := true}]
    side.app.book == edge.app.book && side.app.field == edge.app.field &&
      side.ui.focus.isSome && side.ui.focus != some (editor edge.app)

#guard [FormulaBar.insertFunction ready,send ready #[.insertText "=A17"],
  send ready #[.setMarked "2" 0 1 none]].all fun w =>
    [46,47].all fun claim =>
      let r := contextual w.app claim 0
      MenuItem.enabledOf (menuBar w.app) r == some false && app.update w.app (.press r) == (w.app, []) &&
        (add w claim).app == w.app
#guard [46,47].all fun claim =>
  let draft := send ready #[.insertText "=A1"]
  let noGap := send ready #[.insertText "=A1",.menuSelect 9 (contextual ready.app claim 0)]
  noGap.app == draft.app && noGap.app.book == ready.app.book

def longSum := send Save.fresh #[.paste "-789123456789\t123456789012\t0.25"]
def wide := send Save.fresh #[.paste (String.ofList (List.replicate 190 '7') ++ "\t0")]
#guard shows longSum "-665666667776.75" &&
  shows (command longSum inspectorRef) "Sum  -665666667776.75"
#guard [longSum,wide].all fun w =>
  [580,639,640,728].all fun h => [true,false].all fun opened =>
    Live.fitsMixed { w.app with inspector := opened, fileNotice := .writeFailed } Save.roomyType h
#guard [wide,command wide inspectorRef].all fun w =>
  let v := number (summary w.app).sum
  let r := contextual w.app 55 0
  (Frame.ofLaid w.ui w.laid).ax.any (fun n => n.control == some r && n.value == v) &&
  let selected := click w r
  let copied := send selected #[.copy]
  let back := send selected #[.key .escape {}]
  selected.ui.focus == some r && shows selected "⌘C" && selected.app.book == w.app.book &&
    copied.effects.contains (.setClipboard v) && back.ui.focus == some (editor w.app) &&
    back.app.field == w.app.field && back.app.book == w.app.book

#guard [0,1,2,3,10,33].all fun k =>
  let fresh := Save.fresh.app
  app.update fresh (.press (contextual fresh 55 k)) == (fresh, [])

def overflowDraft := send wide #[.insertText "draft"]
def selectedOverflow := pick overflowDraft 55
def cancelled := send selectedOverflow #[.key .escape {}]
#guard selectedOverflow.app.book == overflowDraft.app.book &&
  selectedOverflow.app.field == overflowDraft.app.field &&
  cancelled.app.field == overflowDraft.app.field && cancelled.app.book == wide.app.book &&
  cancelled.ui.focus == some (editor wide.app)
#guard let sel := pick wide 55
  let later := send sel #[.key .escape {},.insertText "17",.key .enter {},.key .up {},.copy]
  let moved := send sel #[.key .right {},.copy]
  later.effects.contains (.setClipboard "17\n") && moved.effects.contains (.setClipboard "\n") &&
    later.ui.focus == some (editor later.app) && moved.ui.focus == some (editor moved.app)
#guard let wideDraft := send wide #[.insertText "=1+1"]
  let original := wideDraft.app.field
  let picked := pick wideDraft 55
  let cancel := send picked #[.key .escape {}]
  picked.app.field == original && cancel.app.field == original && cancel.app.book == wide.app.book

def readOnly (w : Screen) (k : Nat) : Bool := Id.run do
  let sel := pick w 55 k
  let selected := some (contextual w.app 55 k)
  let after := send sel #[.cut, .key .backspace {}, .key .delete {}, .paste "8", .insertText "A",
    .setMarked "8" 0 1 none, .unmark, .selectAll, .key .enter {}, .undo, .redo,
    .menuSelect 9 (scopedRef w.app clearRef), shortcut 'z', shortcut 'z' true]
  let back := send after #[.key .tab {}]
  let copied := send after #[.copy]
  let full := String.ofList (List.replicate 190 '7')
  return copied.effects == #[.setClipboard full] && sel.ui.focus == selected && after.ui.focus == selected && after.effects.isEmpty &&
    after.app.field == w.app.field && after.app.book == w.app.book &&
    back.ui.focus == some (editor w.app) && back.app.field == w.app.field && back.app.book == w.app.book

#guard readOnly wide 0
#guard readOnly (add wide 46) 10
#guard readOnly (add wide 47) 33
#guard readOnly overflowDraft 0

-- Model-only delivery can republish the ordinary menu with Clear and Undo
-- enabled. Neither the key nor the retained ref may edit behind the selection.
def deliveredAmount (w : Screen) : Bool := Id.run do
  let sel := pick w 55
  let fresh := (Runtime.finishDelivery app {} sel
    { app := sel.app, world := sel.world, delivered := true }).1
  let stays := fun e =>
    let next := send fresh #[e]
    next.app == sel.app && next.ui.focus == sel.ui.focus && next.effects.isEmpty
  let undo := scopedRef w.app (if w.app.editing then ⟨38,0⟩ else undoRef)
  let clear := scopedRef w.app clearRef
  let items := (Runtime.selectMenu fresh 9).getD []
  return MenuItem.enabledOf items undo == some true &&
    (w.app.editing || MenuItem.enabledOf items clear == some true) &&
    stays (shortcut 'z') && stays (.menuSelect 9 undo) && stays (.menuSelect 9 clear)

#guard deliveredAmount wide && deliveredAmount overflowDraft

def fitsPanel (s : Model) (h : Int) : Bool :=
  let size : Size := ⟨864,h⟩
  let laid := Layout.layout Save.roomyType size (view s { size } Save.roomyType)
  Layout.checkPressable size laid && Layout.controlRectsNonempty laid

-- The runtime walk can lay out the replay view with a fresh renderer.
-- Seed 6 shrank to Format followed by a single resize.
#guard let size : Size := ⟨978,602⟩
  let layout := Layout.layout (Fuzz.randomMetrics 6255863621463408167) size
    (app.view (inspect initial 1) { size })
  Layout.checkPressable size layout && Layout.controlsNonempty layout

def denseChart := add Live.dense 47
def denseTable := add Live.dense 46
#guard [580,619,620,621,639,640,641,728].all (fitsPanel denseChart.app)
#guard [580,619,620,621,639,640,641,728].all (fitsPanel denseTable.app)
#guard [580,619,620,621,639,640,641,728].all (fitsPanel (inspect denseChart.app 1))
#guard [580,619,620,621,639,640,641,728].all (fitsPanel (inspect denseChart.app 0))

-- The presence walk shrank to inserting a table over a header selection.
-- Display controls belong to the open inspector, across panel and page changes.
def headerTable := add (click ready ⟨20,1⟩) 46
def hasDisplay (w : Screen) : Bool :=
  (Runtime.find w.laid gridlinesRef).isSome &&
    (Runtime.find w.laid (scopedRef w.app freezeBox)).isSome == w.app.reuse.isNone

def displayPath (w : Screen) (panel : Nat) : Bool := Id.run do
  let base := pick w 49 panel
  let side := send base #[.key .tab {shift := true}]
  let off := send side #[space]
  let back := send off #[space,.key .tab {}]
  let proposal := FormulaBar.insertFunction back
  let toggled := click proposal gridlinesRef
  let cancelled := FormulaBar.cancel toggled
  return [base,side,off,back,proposal,toggled,cancelled].all hasDisplay &&
    side.ui.focus == some gridlinesRef && off.ui.focus == side.ui.focus &&
    off.app.gridlines != side.app.gridlines && back.app.gridlines == base.app.gridlines &&
    back.ui.focus == some (editor base.app) && back.app.field == base.app.field &&
    back.app.book == base.app.book && proposal.app.reuse.isSome &&
    toggled.app.gridlines != proposal.app.gridlines && toggled.app.book == proposal.app.book &&
    toggled.app.field == proposal.app.field && cancelled.app.reuse.isNone && cancelled.app.book == base.app.book

#guard hasDisplay headerTable && headerTable.app.page.objects.length == 1
#guard duplicate.app.slot != chart.app.slot &&
  [chart,duplicate].all fun w => [0,1,2].all (displayPath w)

-- Two independent table descriptors, with a chart between them. Spell the
-- expected pages out here, independently of modified, nameWrite and objectIndex.
def bottom := send (click chart (cellRef ⟨9,2⟩)) #[.paste "Other\n17"]
def secondTable := add bottom 46
def secondArea : Selection := ⟨⟨9,2⟩,⟨10,2⟩⟩
def right := pick secondTable 51 2
def rightName := pick right 53
def rejectedName := send rightName #[.insertText "   ",.key .enter {}]
def corrected := send rejectedName #[.selectAll,.insertText "Other",.key .enter {}]
def expected (t : Workbook.Table) : Workbook.Page :=
  { bottom.app.page with objects := chart.app.page.objects ++ [⟨secondArea,.table t⟩] }

#guard secondTable.app.page == expected {} && right.app.page == expected { stripes := false } &&
  (command right undoRef).app.book.current == secondTable.app.book.current
#guard rejectedName.app.book == right.app.book && rejectedName.app.doc == right.app.doc &&
  rejectedName.app.field.textString == "   " && rejectedName.app.tableName == some 2 &&
  rejectedName.app.notice == .invalidEdit .invalidName && editor rejectedName.app == editor rightName.app
#guard corrected.app.page == expected { stripes := false, name := "Other" } &&
  (command corrected undoRef).app.book.current == right.app.book.current &&
  (pick corrected 51).app.book.current == bottom.app.book.current
#guard let middle := pick (pick corrected 49 3) 51
  middle.app.page == { corrected.app.page with objects :=
    [⟨ready.app.page.selection,.table {}⟩,⟨secondArea,.table { stripes := false, name := "Other" }⟩] } &&
  (command middle undoRef).app.book.current == corrected.app.book.current

end Sheet.Desktop.Tests.Objects
