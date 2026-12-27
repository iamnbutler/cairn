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

def fixedDecimal (q : Rat) (places : Nat) (prefixText : String := "") :=
  let scale := 10 ^ places
  let n := (q.num.natAbs * scale * 2 + q.den) / (q.den * 2)
  let frac := toString (n % scale)
  (if q.num < 0 && n != 0 then "-" else "") ++ prefixText ++ toString (n / scale) ++
    (if places == 0 then "" else "." ++ String.ofList (List.replicate (places - frac.length) '0') ++ frac)

/-- One place cancels at most one factor each of two and five. Stop as
soon as a decimal is impossible or would exceed the source budget. -/
def decimalPlaces (d : Nat) : Nat → Option Nat
  | 0 => if d == 1 then some 0 else none
  | fuel + 1 =>
    if d == 1 then some 0 else
    let factor := d.gcd 10
    if factor == 1 then none else (decimalPlaces (d / factor) fuel).map Nat.succ

/-- An exact rational supplies the two literals. This never embeds
a user string, formats the source cell or copies an address into the result.
Keep the complete result even when the receiving cell would reject it. -/
def exactAmount (q : Rat) : String :=
  if q.den == 1 then toString q.num else
  let constant := "=" ++ toString q.num ++ "/" ++ toString q.den
  match decimalPlaces q.den Workbook.maxSourceBytes with
  | none => constant
  | some places =>
    let literal := fixedDecimal q places
    if literal.utf8ByteSize ≤ Workbook.maxSourceBytes then literal else constant

/-- A series is ordered by coordinates, regardless of which end the user
grabbed first. Compute in the same rationals used by the evaluator. -/
structure Series where
  first : Pos
  last : Pos
  initial : Rat
  step : Rat

def Series.vertical (a : Series) := a.first.col == a.last.col

def Series.amount (a : Series) (p : Pos) : Rat :=
  let i : Int := if a.vertical then (p.row.val : Int) - a.first.row.val
                 else (p.col.val : Int) - a.first.col.val
  a.initial + Rat.ofInt i * a.step

def series? (s : Model) : Option Series := do
  let sel := s.page.selection
  guard (!s.inField && !s.editing && !s.naming && s.generation < 16777216 &&
    sel.anchor != sel.focus && (sel.anchor.row == sel.focus.row || sel.anchor.col == sel.focus.col))
  let last : Pos := ⟨max sel.anchor.row sel.focus.row, max sel.anchor.col sel.focus.col⟩
  guard (if last.col == sel.origin.col then sel.origin.row.val > 0 || last.row.val + 1 < rowCount
         else sel.origin.col.val > 0 || last.col.val + 1 < colCount)
  let seeds ← (Formula.rectangle sel.origin last).mapM fun p => do
    let c := s.page.get p
    guard (!c.legacyLabel && Formula.isAmount c.source)
    let .number q := s.value p | none
    return (p, q)
  let (_, a) :: (_, b) :: rest := seeds | none
  let series : Series := ⟨sel.origin, last, a, b - a⟩
  guard (rest.all fun (p, q) => series.amount p == q)
  return series

def seriesRef (s : Model) := contextual s 62 0

def Series.extend (a : Series) (p : Pos) : Option Workbook.SeriesFill := do
  guard (if a.vertical then p.col == a.first.col else p.row == a.first.row)
  let original : Selection := ⟨a.first, a.last⟩
  guard (!original.contains p)
  let back := p.row < a.first.row || p.col < a.first.col
  let area : Selection := ⟨if back then a.last else a.first, p⟩
  let cells := (Formula.rectangle area.anchor p).filter fun q => !original.contains q
  let values ← cells.mapM fun q => do
    let text := exactAmount (a.amount q)
    guard (text.utf8ByteSize ≤ Workbook.maxSourceBytes && !text.startsWith "=")
    return (q, text)
  return ⟨area, values⟩

def fillPlan (s : Model) (finish : Option Pos) : Option Workbook.SeriesFill := do
  (← series? s).extend (← finish)

/-- A drag must actually preview the destination. Ignore jitter, diagonals,
release-only motion, a return inside the source, or an unmatched release. -/
def fillEndpoint (s : Model) (d : Drag) : Option Pos := do
  let some ⟨16, k⟩ := d.hit | none
  let p ← position k
  let a ← series? s
  guard ((if a.vertical then d.dy else d.dx).natAbs ≥ 6)
  guard ((a.extend p).isSome)
  return p

def releasedFill (s : Model) (d : Drag) : Option Workbook.SeriesFill := do
  guard (d.released && !d.first && s.fillTo == fillEndpoint s d)
  fillPlan s s.fillTo

def dragSeries (s : Model) (d : Drag) : Model :=
  if !d.released then { s with fillTo := fillEndpoint s d } else
  let t := { s with fillTo := none }
  match releasedFill s d with
  | none => t
  | some f => changeBook t (.fill f)

end Sheet.Desktop
