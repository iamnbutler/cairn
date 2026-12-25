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
      finish.ui.focus != some editor || finish.app.book != start.app.book then return false
  let back := step start #[primary p, .pointerMove q, upAt p]
  if back.app != start.app then return false
  let lost := step down #[.pointerHover q, upAt q]
  if lost.app.widths[c.val] != some 40 || lost.ui.pressed.isSome || lost.app.editing then return false
  let marked := step finish #[.setMarked "５" 0 1 none, toggle, .resize ⟨975, 610⟩, toggle]
  if !marked.app.inCell || marked.app.field.marked != some (0, 1) || marked.ui.focus != some editor then return false
  let next := step marked #[.insertText "67", .key .tab {}, .insertText "8", .key .enter {}]
  if next.app.book.current.get ⟨0, 0⟩ != some 67 || next.app.book.current.get ⟨0, 1⟩ != some 8 ||
      selection next != [10] || next.app.book.past.length != 2 then return false
  let endView := step next #[.menuSelect 9 freezeRef, .menuSelect 9 ⟨21, 0⟩, .scroll ⟨300, 250⟩ 5000 5000]
  let last := find endView.laid ⟨16, 128⟩
  return (last.any fun t => t.visible == t.node.rect && t.visible.nonempty) &&
    (rect endView ⟨16, 8⟩).y == a.y && endView.ui.scrollOf yAxis > 0 &&
    endView.app.book == next.app.book && history.check endView.app &&
    Layout.checkPressable endView.ui.size endView.laid && Layout.controlRectsNonempty endView.laid

#guard (List.range 10).all fun i => replay (77 + i)

def markedLimit := String.ofList (List.replicate 341 '界') ++ "1"
def atLimit := send launch #[.setMarked markedLimit 1 2 none]
def refusedMark := send atLimit #[.setMarked (markedLimit ++ "界") 0 0 (some (0, 1))]
def smaller := send refusedMark #[.insertText "18"]
#guard markedLimit.utf8ByteSize == Workbook.maxSourceBytes &&
  atLimit.app.field.textString == markedLimit && atLimit.app.field.marked.isSome &&
  refusedMark.app == { atLimit.app with notice := .tooLong } &&
  smaller.app.field.textString == "18" && smaller.app.field.marked.isNone
def bar := click launch editor
def almost := send bar #[.insertText (String.ofList (List.replicate 1023 '4'))]
def oneTooMany := send almost #[.insertText "é"]
#guard !almost.app.inCell && oneTooMany.app == { almost.app with notice := .tooLong } &&
  (send oneTooMany #[.insertText "5"]).app.field.textString.utf8ByteSize == Workbook.maxSourceBytes
#guard (send oneTooMany #[.undo]).app.field.textString == "" &&
  (send oneTooMany #[.undo, .redo]).app.field.text == almost.app.field.text
#guard (send atLimit #[.paste ""]).app == atLimit.app

-- An out-of-budget legacy v1 integer survives a rejected export and Cut.
def huge : Worksheet := { cells := .ofFn fun r => .ofFn fun c =>
  if r.val == 0 && c.val == 0 then some (10 ^ 1025) else none }
def opened := send launch #[.clock {}, .reply 0 (.bytes (Codec.encode huge))]
#guard opened.app.book.current == huge && opened.app.field.textString.length == 1026
#guard [Event.cut, .copy].all fun op =>
  let result := send opened #[op]
  result.effects.isEmpty && result.app == { opened.app with notice := .exportFailed }
#guard (send opened #[.key .right {}, .paste "0"]).app.book.current.get ⟨0, 0⟩ == some (10 ^ 1025)

end Sheet.Desktop.Tests.Grid
