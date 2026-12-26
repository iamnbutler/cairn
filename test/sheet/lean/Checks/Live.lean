import Checks.Grid
import Checks.Save
import Checks.Workbook

/-! Event regressions on the production ABI, with a private in-memory request queue. -/
namespace Sheet.Desktop.Tests.Live
open Cairn Cairn.Runtime

def a : Pos := ⟨0,0⟩
def b : Pos := ⟨0,1⟩
def c : Pos := ⟨0,2⟩
def source (w : Screen) (p := a) := (w.app.page.get p).source
def value (w : Screen) (p := a) := w.app.value p
def enter (w : Screen) (x : String) := send w #[.insertText x, .key .enter {}]
def select (w : Screen) := click w (cellRef a)
def add (w : Screen) := send w #[shortcut 'n' true]
def tab (w : Screen) (slot : Nat) := click w ⟨35,slot⟩
def sheetCmd (w : Screen) (k : Nat) := command w ⟨33,k⟩
def style (w : Screen) (k : Nat) := click w (scopedRef w.app ⟨36,k⟩)

def amounts := send Save.fresh #[.paste "0.1\t0.2\t=A1+B1\t\t0\tTax\t=A1+\n"]
#guard summary amounts.app == { count := 6, numbers := 4, errors := 1, texts := 1, sum := mkRat 6 10, low := some 0, high := some (mkRat 3 10) }
#guard value amounts c == .number (mkRat 3 10) && display amounts.app c == "0.3" &&
  value amounts ⟨0,6⟩ == .error .parse && source amounts ⟨0,6⟩ == "=A1+"
def corrected := enter (click amounts ⟨16,7⟩) "=SUM(A1:B1)"
#guard value corrected ⟨0,6⟩ == .number (mkRat 3 10)
def signed := enter (select corrected) "-0.20"
def prev := command signed undoRef
def again := command prev redoRef
#guard source signed == "-0.20" && value signed c == .number 0 &&
  value prev c == value amounts c && again.app.book == signed.app.book &&
  value again c == value signed c
def draft := send again #[.insertText "=1+2", .setMarked "3" 0 1 none]
#guard draft.app.field.marked.isSome && draft.app.cache == again.app.cache &&
  draft.app.book == again.app.book && draft.app.doc == again.app.doc
#guard (send signed #[.pointerMove ⟨80,220⟩, .scroll ⟨80,220⟩ 500 300]).app.cache == signed.app.cache

def spelling (left right : String) : Bool := Id.run do
  let original := select (enter Save.fresh left)
  let next := enter original right
  let undo := command next undoRef
  let restored := command undo redoRef
  let saving := command restored saveRef
  let some file := saving.app.doc.inFlight | return false
  let saved := send saving #[.reply file.ticket .done]
  let read := command saved reopenRef
  let opened := send read #[.reply saved.app.nextReq (.bytes file.bytes)]
  let selected := select opened
  let unchanged := send (click selected (editor selected.app)) #[.key .left { shift := true }, .key .enter {}]
  return value original == value next && source next == right && source undo == left &&
    source restored == right && source opened == right && selected.app.field.textString == right &&
    next.app.doc.revision == original.app.doc.revision + 1 && !original.app.page.sameSources next.app.page &&
    unchanged.app.doc == selected.app.doc && unchanged.app.book == selected.app.book && opened.app.canClose

#guard spelling "007" "7" && spelling "1.0" "1.00" && spelling "=1+1" "=2"

-- Preserve a v2 label beside an identical amount through cache hits and misses.
def old := send launch #[.clock {}, .reply 0 (.bytes Workbook.Tests.oldDecimal)]
def keepOld := send (click old (editor old.app)) #[.key .enter {}]
def styled := style keepOld 2
def duplicate := sheetCmd styled 1
def converted := send duplicate #[.paste "1.5"]
def back := command converted undoRef
def numeric := command back redoRef
#guard value old == .blank && keepOld.app.book == old.app.book && !keepOld.app.doc.dirty &&
  value styled == .blank && styled.app.cache == old.app.cache && value duplicate == .blank &&
  !duplicate.app.page.sameSources converted.app.page && source duplicate == source converted &&
  value converted == .number (mkRat 3 2) && value back == .blank && value numeric == value converted
def oldTab := tab numeric old.app.slot
#guard oldTab.app.page.id == old.app.page.id && oldTab.app.cache == numeric.app.cache &&
  value oldTab == .blank && oldTab.app.book.past == numeric.app.book.past
def writing := command oldTab saveRef
def loaded := send (command (send writing #[.reply 1 .done]) reopenRef)
  #[.reply 2 (.bytes (bytesOf oldTab.app.book.current))]
def other := tab loaded (loaded.app.slot+1)
#guard loaded.app.book.current == oldTab.app.book.current && loaded.app.slot > numeric.app.slot &&
  value loaded == .blank && display loaded.app a == "1.5" && display other.app a == "1.50" &&
  value other == .number (mkRat 3 2) && source other == "1.5"
#guard (command back ⟨28,0⟩).app.book == back.app.book && (style back 2).app.book == back.app.book &&
  (send (sheetCmd back 0) #[.key .enter {}]).app.book == back.app.book
def badName := enter (sheetCmd back 0) "\u17b5"
#guard badName.app.naming && badName.app.book == back.app.book && badName.app.notice == .invalidEdit .invalidName &&
  (tab badName old.app.slot).app.book == back.app.book

def second := add signed
def third := add (command second undoRef)
#guard second.app.page.id == 2 && third.app.page.id == 3 && third.app.slot == 2 &&
  third.app.book.future.isEmpty && (tab third 0).app.page.selection == signed.app.page.selection
def reordered := sheetCmd second 3
#guard reordered.app.book.current.sheets.map (·.id) == [2,1] &&
  editor reordered.app == editor second.app && (tab reordered 0).app.page.id == 1
def attempted := send second #[.insertText "take"]
def stale (w : Screen) (ref : ControlRef) :=
  app.update w.app (.press ref) == (w.app, []) && (send w #[.menuSelect 9 ref]).app == w.app
#guard stale attempted ⟨38,0⟩ && stale second ⟨33,2⟩ && stale third ⟨33,258⟩ &&
  stale attempted ⟨31,0⟩ && stale loaded (scopedRef old.app ⟨33,2⟩) &&
  (send attempted #[shortcut 'z']).app.field.textString.isEmpty
#guard (send Save.fresh #[shortcut 'n' true, .insertText "test", shortcut 'z', shortcut 'z']).app.book.current.sheets.length == 1
def wide := command (send second #[.paste "7"]) ⟨28,2⟩
#guard wide.app.widths[0].isSome && (command wide ⟨28,0⟩).app.widths[0].isNone &&
  (source (send wide #[.key .delete {}])).isEmpty

def highBook : Workbook.Book :=
  { activeId := 4294967294, nextId := 4294967295,
    sheets := [{id := 4294967294}, {id := 70000001, name := "Sheet 2"}] }
def high := send launch #[.clock {}, .reply 0 (.bytes (bytesOf highBook))]
#guard high.app.book.current == highBook && !roomForSheet high.app &&
  (editor high.app).key == 256 && (editor (tab high 2).app).key == 512 &&
  !canReopen { high.app with slots.base := 16777214 }

-- A held range or resize has no lifetime on the page reached by the command.
def interrupted (make : Screen → Screen) (ref : ControlRef) : Bool := Id.run do
  let p := (Grid.rect second ref).center
  let held := send second #[primary p, .pointerMove ⟨p.x+18,p.y⟩]
  let switched := make held
  let q := (Grid.rect switched ⟨16,22⟩).center
  let done := send switched #[.pointerMove q, upAt q]
  return held.ui.pressed == some ref && switched.app.slot != held.app.slot &&
    switched.ui.pressed.isNone && switched.app.preview.isNone &&
    done.app.book == switched.app.book && done.app.doc == switched.app.doc
#guard [grip 0, cellRef a, headerRef 0].all fun ref =>
  interrupted (command · ⟨35,0⟩) ref && interrupted (sheetCmd · 1) ref && interrupted (sheetCmd · 2) ref
-- A raw Undo has no menu or keyboard pre-cancellation. Only the page
-- transition can retire this held divider or rectangle before move/up.
#guard interrupted (send · #[.undo]) (grip 0)
#guard interrupted (send · #[.undo]) (cellRef a)
def divider := (Grid.rect signed (grip 0)).center
def held := send signed (#[primary divider] ++ (Array.range 400).map fun i =>
  .pointerMove ⟨divider.x + 4 + (i*7%63 : Nat), divider.y⟩)
def released := send held #[upAt ⟨divider.x+52, divider.y⟩]
def reset := send released #[.undo]
#guard held.app.book == signed.app.book && held.app.preview.isSome &&
  released.app.book.past.length == signed.app.book.past.length + 1 &&
  released.app.doc.revision == signed.app.doc.revision + 1 &&
  reset.app.book.current == signed.app.book.current && reset.app.book.past == signed.app.book.past &&
  (send reset #[primary divider, .pointerMove ⟨divider.x+50,divider.y⟩, upAt divider]).app.book == reset.app.book
def heldSave := command held saveRef
#guard heldSave.app.preview.isNone && Save.writes heldSave 1 signed.app.book.current &&
  (send heldSave #[upAt ⟨divider.x+35,divider.y⟩, .reply 1 .done]).app.page.widths[0].isNone
def scrolled := send (command wide ⟨21,0⟩) #[.scroll ⟨300,200⟩ 900 900]
def restored := tab (tab scrolled 0) 1
#guard scrolled.ui.scrollOf yAxis > 0 && scrolled.ui.scrollOf xAxis > 0 &&
  restored.ui.scrollOf yAxis == scrolled.ui.scrollOf yAxis && restored.ui.scrollOf xAxis == scrolled.ui.scrollOf xAxis

def block := "\t0\t\"5\"\" pipe\"\t=1+1\n\t\t\t\n"
def copied := send Save.fresh #[.paste block, .copy]
#guard copied.app.page.copyTSV == block && copied.effects.contains (.setClipboard block) &&
  (send second #[.paste block]).app.page.cells == copied.app.page.cells
def keep := select (send Save.fresh #[.paste "x\nKEEP"])
#guard ["\"a\nb\"", "5\" pipe"].all fun bad =>
  let t := send keep #[.paste bad]
  t.app == { keep.app with notice := .rejectedPaste .invalidQuote } && source t ⟨1,0⟩ == "KEEP"
def multibyte := String.ofList (List.replicate 42 '界')
def almost := send Save.fresh #[.insertText multibyte]
#guard [Event.insertText "界", .paste "界", .setMarked "界" 0 1 none].all fun op =>
  let t := send almost #[op]
  t.app == { almost.app with notice := .tooLong } &&
    (send t #[.insertText "é"]).app.field.textString == multibyte ++ "é"
def longFormula := "=" ++ String.ofList (List.replicate 1023 'a')
def limit := send Save.fresh #[.insertText longFormula]
def removePrefix := input (input (input limit.app (.moveHome false)).1 (.moveRight true)).1 .cut
#guard limit.app.field.textString == longFormula && (send limit #[.insertText "x"]).app ==
    { limit.app with notice := .tooLong } &&
  removePrefix.1.field.textString == longFormula && removePrefix.1.notice == .tooLong && removePrefix.2.isEmpty
#guard spelling "=1+" longFormula && spelling "text" (multibyte ++ "é")
#guard (send almost #[.paste ""]).app == almost.app && (send copied #[.paste ""]).app == copied.app

#guard tabTitle "Sheet 12" 50 == "12" && tabTitle "Sheet 13" 50 == "13"

-- The cell under a rename must never determine which history Undo uses.
def renameHistory (cell : String) : Bool := Id.run do
  let base := send Save.fresh #[.paste cell]
  let name := sheetCmd base 0
  let typed := send name #[.insertText "X"]
  let u := send typed #[shortcut 'z']
  let again := send u #[shortcut 'z']
  let redo := send again #[shortcut 'z' true]
  return u.app.naming && u.app.field.textString == "Sheet 1" && !canUndo u.app &&
    draftAvailable u.app 1 && u.app == (command typed ⟨38,0⟩).app &&
    again.app == u.app && (command u undoRef).app == u.app && (send u #[.undo]).app == u.app &&
    redo.app == (command u ⟨38,1⟩).app && redo.app.naming && redo.app.field.textString == "X" &&
    redo.app.book == base.app.book && redo.app.doc == base.app.doc &&
    (send redo #[.key .escape {}, shortcut 'z']).app.book.current.active.get a == {}

#guard renameHistory "Sheet 1"
#guard renameHistory "Sheet X"

-- First visit reveals the saved focus, while a deliberate pan survives later switches.
def lastCell : Pos := ⟨15,7⟩
def largePage : Workbook.Page := {
  id := 2, name := "Wide", selection := ⟨lastCell,lastCell⟩,
  widths := .replicate _ (some 173) }
def wideFile (id : Nat) : Screen :=
  send launch #[.clock {}, .reply 0 (.bytes (bytesOf { sheets := [{},largePage], activeId := id, nextId := 3 }))]
def wideTab := tab (wideFile 1) 2
def wideMenu := command (wideFile 1) ⟨35,2⟩
def wideCopy := sheetCmd (wideFile 2) 1
def wideRedo := command (command wideCopy undoRef) redoRef
def visibleLast (w : Screen) :=
  w.app.page.selection.focus == lastCell && w.ui.scrollOf xAxis > 0 && Grid.visible w 128
#guard visibleLast (wideFile 2) && visibleLast wideTab && visibleLast wideMenu
#guard wideCopy.app.page.id == 3 && visibleLast wideCopy && visibleLast wideRedo
def pannedBack := send wideTab #[.scroll ⟨260,220⟩ (-80) 0]
#guard pannedBack.ui.scrollOf xAxis < wideTab.ui.scrollOf xAxis &&
  (tab (tab pannedBack 1) 2).ui.scrollOf xAxis == pannedBack.ui.scrollOf xAxis

-- Pan belongs to the last visible selection. Undo and navigation can restore a
-- different target even if the destination page has a stored offset.
def savedH16 := largePage.mapSelected fun c => { c with source := "KEEP" }
def startH16 := send launch #[.clock {}, .reply 0 (.bytes
  (bytesOf { sheets := [{}, savedH16], activeId := 2, nextId := 3 }))]
def changedH16 := send startH16 #[.paste "CHANGE"]
def atHome := send changedH16 #[.key .home { command := true }]
def away := tab atHome 1
def menuAway := command atHome ⟨35,1⟩
def recoveredH16 (w : Screen) := visibleLast w && source w lastCell == "KEEP"
#guard away.app.page.id == 1 && Grid.visible atHome 1 && atHome.ui.scrollOf xAxis == 0
#guard [away,menuAway].all fun w =>
  recoveredH16 (send w #[.undo]) && recoveredH16 (command w undoRef) && recoveredH16 (send w #[shortcut 'z'])
-- Redo restores the complete snapshot from just before Undo, including
-- the page that was active at that time, even after a cross-tab write.
def beforeUndo := command away undoRef
def exactRedo := command beforeUndo redoRef
#guard exactRedo.app.book == away.app.book && exactRedo.app.page.id == 1 &&
  recoveredH16 (command exactRedo undoRef)
def redoAway := tab (send changedH16 #[.undo, .key .home { command := true }]) 1
#guard visibleLast (send redoAway #[shortcut 'z' true]) &&
  source (send redoAway #[shortcut 'z' true]) lastCell == "CHANGE"
def west := send startH16 #[.scroll ⟨260,220⟩ (-900) 0]
def east := send atHome #[.scroll ⟨260,220⟩ 900 0]
#guard !Grid.visible west 128 && !Grid.visible east 1 &&
  (tab (tab west 1) 2).ui.scrollOf xAxis == 0
#guard [true,false].all fun command =>
  visibleLast (send west #[.key .finish { command }]) && Grid.visible (send east #[.key .home { command }]) 1

def textLikeNumbers := send Save.fresh #[.paste "1,000\t50%\t$12.50\tLabel\t0.5\t=1/0"]
#guard (summary textLikeNumbers.app) ==
  { count := 6, numbers := 1, texts := 4, errors := 1, sum := mkRat 1 2, low := some (mkRat 1 2), high := some (mkRat 1 2) }
#guard ["Numbers", "Errors", "Text", "Numeric sum", "0.5"].all (shows textLikeNumbers) &&
  [1,2,3,4].all (fun key => shows (click textLikeNumbers ⟨16,key⟩) "Text") &&
  shows old "Text" && !(shows other "Text")
#guard formatted (mkRat (-20) 100) .currency == "-$0.20" && formatted (mkRat (-20) 100) .general == "-0.2"

-- Long amounts, mixed outcomes and a failed Save compete for the same space.
def mixedWide := (send (click Save.fresh ⟨16,117⟩)
  #[.paste "-123456789012\t-212345678901\t5.75\tTest\n-334567890123\t-123456789012\t=1/0\t0.25"]).app

def denseSource (n : Nat) : String :=
  if n == 0 then "-789123456789" else if n == 1 then "123456789012" else if n < 100 then "0.5"
  else if n < 110 then "=H16" else if n < 120 then "=1/0" else "Item"

def denseTSV := String.intercalate "\n" ((List.range 16).map fun r =>
  String.intercalate "\t" ((List.range 8).map fun j => denseSource (8 * r + j)))

def dense := send Save.fresh #[.paste denseTSV, shortcut 's', .reply 1 (.failed .denied "denied")]
#guard dense.app.fileNotice == .writeFailed && summary dense.app ==
  { count := 128, numbers := 100, errors := 10, texts := 8, sum := -665666667728,
    low := some (-789123456789), high := some 123456789012 }

def fitsMixed (s : Model) (met : TextMetrics) (h : Int) : Bool :=
  let size : Size := ⟨864,h⟩
  let l := Layout.layout met size (view s {size, focus := some (editor s)} met)
  Layout.checkPressable size l && Layout.controlsNonempty l

#guard fitsMixed mixedWide (Fuzz.randomMetrics 6) 580
#guard fitsMixed { mixedWide with inspector := false, fileNotice := .writeFailed } (Fuzz.randomMetrics 2561) 580
#guard [mixedWide, textLikeNumbers.app, dense.app].all fun s =>
  [580,639,640,728].all fun h =>
    fitsMixed s Save.roomyType h &&
    fitsMixed {s with inspector := false, fileNotice := .writeFailed} Save.roomyType h

-- A batched Return carries its own focus before the Save command's focus.
def b3Draft := send (click Save.fresh ⟨16,18⟩) #[.insertText "6"]
def together := send b3Draft #[.key .enter {}, shortcut 's']
def apart := send (send b3Draft #[.key .enter {}]) #[shortcut 's']
#guard together.app.book == apart.app.book && together.app.doc == apart.app.doc &&
  together.app.nextReq == 2 && source together ⟨2,1⟩ == "6" &&
  let f := Effect.focus (editor together.app)
  let write := Effect.request 1 (.writeFile fileName (bytesOf together.app.book.current))
  together.effects == #[f,f,write] && apart.effects == #[f,write] && Save.writes apart 1 apart.app.book.current
#guard (summary dense.app).blankResults == 10 && shows dense "Blank results" &&
  shows dense "Numbers" && shows dense "Numeric sum" && shows dense "-665666667728" &&
  shows dense "Errors" && shows dense "Text" && canClear dense.app
end Sheet.Desktop.Tests.Live
