module
public import Worksheet.Objects

@[expose] public section
namespace Sheet.Desktop
open Cairn

def freezeBox : ControlRef := ⟨44, 1⟩
def xAxis : ControlRef := ⟨1, 1⟩
def yAxis : ControlRef := ⟨1, 2⟩
def headerRef (k : Nat) : ControlRef := ⟨20, k⟩

structure Geometry where
  side : Nat
  margin : Nat
  index : Nat
  columns : Vector Nat colCount
  row : Nat
  viewport : Rect

def Geometry.width (g : Geometry) (c : Fin colCount) := g.columns[c.val]
def Geometry.left (g : Geometry) (c : Fin colCount) := (g.columns.toList.take c.val).sum

def geometry (s : Model) (size : Size) : Geometry :=
  let width := size.w.toNat
  -- At minimum width reserve six full columns, the gutter and the
  -- final grip. End and Home then leave no clipped amount at either edge.
  let itemMinimum := 864 - (6 * 74 + 5 + 36 + 2 * 12 + 1)
  let side := if s.visiblePanel == .objects then min 416 (max itemMinimum (width * 28 / 100))
              else min 252 (max 204 (width * 22 / 100))
  let available := if s.inspector then width - side - 1 else width
  let margin := if available < 800 then 12 else if available < 1100 then 16 else 22
  let index := if available < 800 then 36 else 42
  let body := available - margin * 2 - index
  let auto := min 154 (max 74 ((body - 5) / colCount))
  let columns := s.widths.map (·.getD auto)
  let requested := if s.largeRows then 36 else if size.h < 620 then 26 else 28
  -- End-stop scrolling must leave the first movable line below the frozen
  -- rule fully readable. Reserve only complete rows plus that rule.
  let rule := if s.frozenRows == 0 then 0 else 1
  let top := 36 + barHeight + 24
  let room := size.h.toNat - top - 37 - 4
  let row := max 1 (min requested ((room - rule) / (s.frozenRows + 1)))
  let height := (room - rule) / row * row + rule
  { side, margin, index, row, columns,
    viewport := ⟨margin + index, top, body, height⟩ }

/-- Map the pointer to the displayed rectangle, including over the row and
column guides. Frozen and scrolling rows occupy disjoint vertical intervals. -/
def edgeCell (s : Model) (ui : UI) (point : Point) : Pos :=
  let g := geometry s ui.size
  let v := g.viewport
  let x := (Runtime.clampOff (point.x - v.x) (v.w - 1) + ui.scrollOf xAxis).toNat
  let y := (Runtime.clampOff (point.y - v.y) (v.h - 1)).toNat
  let line := if s.frozenRows == 0 then 0 else 1
  let pinned := s.frozenRows * g.row
  -- The separator is part of the frozen strip. A hit there must not
  -- introduce the first scrolled-out row as a new selection endpoint.
  let y := if y < pinned + line then min y (pinned - 1) else y - line + (ui.scrollOf yAxis).toNat
  let row := min (rowCount - 1) (y / g.row)
  let col := (List.finRange colCount).find? fun c => x < g.left c + g.width c
  ⟨⟨row, by exact Nat.lt_of_le_of_lt (Nat.min_le_left _ _) (by decide)⟩, col.getD 7⟩

def headerSelection (k : Nat) (dest : Option Pos) : Option Selection := do
  if k < colCount then
    let p ← Pos.ofNat? 0 k
    return ⟨p, ⟨15, (dest.getD p).col⟩⟩
  else
    let p ← Pos.ofNat? (k - colCount) 0
    return ⟨p, ⟨(dest.getD p).row, 7⟩⟩

def chooseHeader (s : Model) (k : Nat) (hit : Option ControlRef) : Model :=
  let dest := hit.bind fun r => if r.claim == 16 then position r.key else none
  match headerSelection k dest with
  | some sel => selectRange s sel.anchor sel.focus
  | none => s

def inlineAt (s : Model) (p : Pos) := s.inCell && p == s.page.selection.origin

end Sheet.Desktop
