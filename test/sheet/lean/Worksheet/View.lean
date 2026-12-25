module

public import Worksheet.Model

@[expose] public section

namespace Sheet.Desktop
open Cairn

def columns : Vector String colCount :=
  #v["Bread", "Pastries", "Cakes", "Coffee", "Tea", "Retail", "Catering", "Refunds"]

def letter (c : Fin colCount) := String.singleton (Char.ofNat ('A'.toNat + c.val))
def address (p : Pos) := letter p.col ++ toString (p.row.val + 1)

def rangeName (sel : Selection) : String :=
  if sel.anchor == sel.focus then address sel.anchor
  else address sel.anchor ++ ":" ++ address sel.focus

def columnSum (w : Worksheet) (c : Fin colCount) : Int :=
  w.cells.foldl (fun acc row => acc + row[c.val].getD 0) 0

/-- Don't let a clipped integer masquerade as a different number. The field and
the cell's accessibility value retain the exact digits. -/
def amount (n : Int) (limit := 7) (currency := false) : String :=
  let digits := toString n.natAbs
  if digits.length > limit then "######" else
  let grouped := digits.toList.zipIdx.flatMap fun (c, i) =>
    if i > 0 && (digits.length - i) % 3 == 0 then [',', c] else [c]
  (if n < 0 then "−" else "") ++ (if currency then "$" else "") ++ String.ofList grouped

/-- Only occupied cells count. A zero sale and an empty row are different. -/
structure Summary where
  count : Nat := 0
  sum : Int := 0
  low : Option Int := none
  high : Option Int := none
deriving BEq, Repr

def summary (w : Worksheet) : Summary :=
  (List.finRange rowCount).foldl (fun acc r =>
    (List.finRange colCount).foldl (fun a c =>
      let p := ⟨r, c⟩
      if !w.selection.contains p then a else
      match w.get p with
      | none => a
      | some n => { count := a.count + 1, sum := a.sum + n,
                    low := some (min n (a.low.getD n)), high := some (max n (a.high.getD n)) }) acc) {}

def ink : Color := ⟨47, 41, 36, 255⟩
def muted : Color := ⟨103, 95, 87, 255⟩
def rule : Color := ⟨229, 225, 220, 255⟩
def divider : Color := ⟨209, 202, 193, 255⟩
def paper : Color := ⟨255, 255, 255, 255⟩
def wash : Color := ⟨249, 247, 244, 255⟩
def band : Color := ⟨242, 239, 235, 255⟩
def accent : Color := ⟨168, 65, 16, 255⟩
def apricot : Color := ⟨255, 229, 204, 255⟩
def red : Color := ⟨176, 43, 51, 255⟩

def label (text : String) (size weight : Nat) (color : Color) : Node :=
  .text { font := { size, weight, tabular := true }, color } text

def line (color := divider) : Node :=
  .box { width := .fill, height := .fixed 1, background := some color } none []

def separator : Node :=
  .box { width := .fixed 1, height := .fill, background := some divider } none []

def saveLabel (s : Model) := if s.fileNotice == .writeFailed then "Retry" else "Save"

def reopenLabel (s : Model) := if !s.verified && !replaceable s then "Recheck" else "Reopen"

def fileStatus (s : Model) : String × Color :=
  if s.doc.pending then ("Saving…", muted) else
  if s.reading.isSome then ("Reading…", muted) else
  if !decide (Wire.FitsU32 s.nextReq) then ("Request limit reached", red) else
  match s.fileNotice with
  | .writeFailed => ("Save failed · Retry", red)
  | .readFailed => ("Read failed", red)
  | .invalid => ("Invalid file", red)
  | .kept => ("Reopen skipped · Edits kept", red)
  | .none =>
    if s.doc.dirty then ("Unsaved changes", accent)
    else if s.editing then ("Unsaved entry", accent)
    else ("Saved", muted)

def guidance (s : Model) : String :=
  if s.editing then "Return to apply · Esc to cancel"
  else if s.doc.pending then "Wait for save to finish"
  else if s.reading.isSome then "Checking file…"
  else if !decide (Wire.FitsU32 s.nextReq) then "File commands unavailable"
  else if !s.verified then
    if replaceable s then "Reopen to check file" else "Recheck before saving"
  else if s.canClose then "All changes saved"
  else "Save before closing"

def feedback (s : Model) : String × Color :=
  let range := rangeName s.book.current.selection
  match s.notice with
  | .ready => ("Selected " ++ range, muted)
  | .updated => ("Updated " ++ range, muted)
  | .pasted => ("Pasted " ++ range, muted)
  | .undone => ("Undone · " ++ range, muted)
  | .redone => ("Redone · " ++ range, muted)
  | .invalidEdit => ("Enter a whole number, such as 125 or -10.", red)
  | .rejectedPaste e =>
    let reason := match e with
      | .invalidInteger => "Each cell needs a whole number."
      | .jagged => "Every row needs the same number of cells."
      | .overflow => "The block extends past column H or row 16."
    ("Nothing pasted. " ++ reason, red)

/-- The field names the top-left paste origin even for a reversed selection. -/
def entry (s : Model) (ui : UI) : Node :=
  let name := address s.book.current.selection.origin
  let focus := ui.windowFocused && ui.focus == some editor
  let (message, color) := feedback s
  let detail := if color == red then message else if s.editing then guidance s else "October 2026  ·  USD"
  .box { axis := .row, width := .fill, height := .fixed 48, align := .center, gap := 14,
         padding := ⟨8, 14, 8, 10⟩, background := some wash } none [
    .box { axis := .row, width := .fill, height := .fill, align := .center, radius := 7,
           background := some paper, padding := ⟨2, 2, 2, 2⟩,
           border := if focus then some ⟨if s.editing then 2 else 1, accent⟩ else some ⟨1, divider⟩ } none [
      .box { width := .fixed 56, height := .fill, justify := .center, align := .center }
        none [label name 14 650 (if focus then accent else ink)],
      .box { height := .fixed 18 } none [separator],
      .field { width := .fill, height := .fill, padding := ⟨0, 10, 0, 10⟩ }
        { font := { size := 15, tabular := true }, color := ink }
        { ref := editor, role := .textField, label := "Value at " ++ name } (s.field.view focus) ],
    label detail 12 500 color ]

/-- Leave enough room for the longest sign and grouping marks before showing digits. -/
structure GridStyle where
  index : Nat
  inset : Int
  digits : Nat
  font : Nat
  stroke : Color
  tint : Color
  gridlines : Bool

def gridStyle (ui : UI) (width : Nat) (gridlines : Bool) : GridStyle :=
  let index := if width < 800 then 64 else 76
  let column := (width - index) / colCount
  let font := if column < 82 || ui.size.h < 620 then 13 else if column ≥ 130 && ui.size.h ≥ 800 then 15 else 14
  { index, font, gridlines
    inset := if column < 82 then 7 else if column < 112 then 10 else 15
    digits := if column < 82 then 5 else if column < 101 then 6 else 7
    stroke := if ui.windowFocused then accent else muted
    tint := if ui.windowFocused then apricot else ⟨232, 228, 223, 255⟩ }

def tile (g : GridStyle) (bg : Color) : Style :=
  { width := .fill, height := .fill, justify := .center, align := .finish, clip := true,
    padding := ⟨0, g.inset, 0, 0⟩, background := some bg }

def indexTile (g : GridStyle) (bg : Color) : Style :=
  { tile g bg with width := .fixed g.index, align := .center, padding := {} }

/-- Each selected cell contributes just its outward edges to one continuous
perimeter. Rules and selection sit behind the text without shifting alignment. -/
def cell (g : GridStyle) (w : Worksheet) (ui : UI) (p : Pos) : Node :=
  let ref := cellRef p
  let value := w.get p
  let sel := w.selection
  let active := p == sel.origin
  let selected := sel.contains p
  let focus := ui.windowFocused && ui.focus == some ref
  let bg := if active then paper else if selected then g.tint else if ui.hover == some ref then wash else paper
  let edge : Insets := if !selected then {} else
    ⟨if p.row == sel.origin.row then 2 else 0,
     if p.col == max sel.anchor.col sel.focus.col then 2 else 0,
     if p.row == max sel.anchor.row sel.focus.row then 2 else 0,
     if p.col == sel.origin.col then 2 else 0⟩
  let shade := if selected then g.stroke else if g.gridlines then rule else paper
  let color := if value.any (· < 0) then red else if active then g.stroke
    else if value == some 0 then muted else ink
  let fill : Node := .box { width := .fill, height := .fill, background := some shade,
                            padding := if selected then edge else ⟨0, 1, 1, 0⟩ } none [
      .box { width := .fill, height := .fill, background := some bg } none [] ]
  .box { axis := .stack, width := .fill, height := .fill, clip := true }
    (some { ref, label := address p ++ " " ++ columns[p.col.val], selected,
            value := (value.map toString).getD "" })
    [fill, .box { tile g bg with background := none, border := if focus then some ⟨2, ink⟩ else none }
      none (match value with
      | some n => [label (amount n g.digits) g.font (if active then 700 else 400) color]
      | none => [])]

def gridRow (height : Sizing) (first : Node) (rest : Fin colCount → Node) : Node :=
  .box { axis := .row, width := .fill, height } none
    (first :: (List.finRange colCount).map rest)

def columnGuide (g : GridStyle) (selected : Bool) (c : Fin colCount) : Node :=
  .box { width := .fill, height := .fill, background := some divider, padding := ⟨0, 1, 0, 0⟩ } none [
    .box { tile g (if selected then g.tint else band) with align := .center, padding := {} }
      none [label (letter c) 12 600 (if selected then g.stroke else muted)] ]

def grid (g : GridStyle) (w : Worksheet) (ui : UI) : Node :=
  let sel := w.selection
  let inRange := fun c => sel.contains ⟨sel.origin.row, c⟩
  let head := gridRow (.fixed 23) (.box (indexTile g band) none []) fun c =>
    columnGuide g (inRange c) c
  let names := gridRow (.fixed 29)
    (.box (indexTile g wash) none [label "Oct" 13 600 muted]) fun c =>
      .box { tile g wash with align := .center, padding := {} } none
        [label columns[c.val] 13 600 (if inRange c then g.stroke else ink)]
  let days := (List.finRange rowCount).map fun r =>
    let selected := sel.contains ⟨r, sel.origin.col⟩
    let week := #["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]
    let day : Node := .box { indexTile g (if selected then g.tint else wash) with
                      axis := .row, padding := ⟨0, 10, 0, 8⟩, justify := .stretch } none [
        label week[r.val % 7]! 11 450 muted,
        label (toString (r.val + 1)) 13 600 (if selected then g.stroke else muted) ]
    gridRow .fill day (fun c => cell g w ui ⟨r, c⟩)
  let foot := gridRow (.fixed 34)
    (.box (indexTile g band) none [label "Total" 13 650 ink]) fun c =>
      let n := columnSum w c
      .box (tile g band) none [label (amount n g.digits) g.font 650 (if n < 0 then red else ink)]
  .box { width := .fill, height := .fill } none ([head, names, line] ++ days ++ [foot])

def stat (name value : String) : Node :=
  .box { axis := .row, width := .fill, align := .center, justify := .stretch } none [
    label name 13 400 muted, label value 13 550 ink ]

def gridToggle (s : Model) (ui : UI) : Node :=
  let on := s.gridlines
  let focus := ui.windowFocused && ui.focus == some gridlinesRef
  .box { axis := .row, width := .fill, height := .fixed 30, align := .center, gap := 8, radius := 6,
         padding := ⟨0, 4, 0, 4⟩, background := if ui.hover == some gridlinesRef then some band else none,
         border := if focus then some ⟨2, accent⟩ else none }
    (some { ref := gridlinesRef, role := .checkbox, label := "Gridlines", checked := some on }) [
      .box { width := .fixed 16, height := .fixed 16, justify := .center, align := .center, radius := 4,
             background := some (if !on then paper else if ui.windowFocused then accent else muted), border := if on then none else some ⟨1, muted⟩ }
        none (if on then [label "✓" 12 750 paper] else []),
      label "Gridlines" 13 500 ink ]

def inspector (s : Model) (ui : UI) (width : Nat) (a : Summary) : Node :=
  let w := s.book.current
  let sel := w.selection
  let p := sel.origin
  let money := fun n => amount n 8 true
  let stats := if sel.anchor == sel.focus then
    let day := w.cells[p.row.val].foldl (fun total n => total + n.getD 0) 0
    [stat "Category" columns[p.col.val],
     stat "Receipt" ((w.get p).map money |>.getD "—"),
     stat "Day total" (money day), stat "Column total" (money (columnSum w p.col))]
  else
    [stat "Count" (toString a.count), stat "Sum" (money a.sum),
     stat "Minimum" ((a.low.map money).getD "—"), stat "Maximum" ((a.high.map money).getD "—")]
  .box { width := .fixed width, height := .fill, background := some wash,
         padding := ⟨0, 16, 18, 16⟩, gap := 16, clip := true } none [
    .box { width := .fill, height := .fixed 49 } none [
      .box { height := .fill, justify := .center } none [label "Inspector" 15 650 ink], line ],
    .box { width := .fill, gap := 13 } none (
      .box { width := .fill, axis := .row, justify := .stretch, align := .center } none [
        label "Selection" 13 650 ink, label (rangeName sel) 13 650 (if ui.windowFocused then accent else muted) ]
      :: stats),
    line, .box { width := .fill, gap := 6 } none [label "Display" 13 650 ink, gridToggle s ui],
    .box { height := .fill } none [], line,
    .box { width := .fill, gap := 7 } none [
      label "Document" 13 650 ink, label fileName 13 450 ink,
      label (if s.editing then "Finish editing to save" else guidance s) 12 450 muted ] ]

def status (s : Model) (a : Summary) : Node :=
  let (state, color) := fileStatus s
  let (message, kind) := feedback s
  let selection := if kind == red then "Selected " ++ rangeName s.book.current.selection else message
  let warning := if color != red then [] else
    [label (if s.editing then "Editing" else if s.doc.dirty then "Unsaved changes" else "Save blocked") 12 500 muted]
  .box { width := .fill, height := .fixed 36, axis := .row, align := .center, padding := ⟨0, 16, 0, 14⟩,
         background := some wash, gap := 14 } none <|
    [label state 12 550 color] ++ warning ++
    [label selection 12 450 muted, .box { width := .fill } none []] ++
    (if s.book.current.selection.anchor != s.book.current.selection.focus then
      [label ("Sum  " ++ amount a.sum 10 true) 12 550 ink] else []) ++
    [label "Net sales" 12 500 muted, label (amount s.book.current.total 15 true) 15 650 ink]

def view (s : Model) (ui : UI) : Node :=
  let width := ui.size.w.toNat
  let side := min 252 (max 204 (width * 22 / 100))
  let g := gridStyle ui (if s.inspector then width - side - 1 else width) s.gridlines
  let a := summary s.book.current
  let sheet : Node := .box { width := .fill, height := .fill, clip := true } none [
    entry s ui, line, grid g s.book.current ui ]
  .box { width := .fill, height := .fill, background := some paper, clip := true } none [
    .box { axis := .row, width := .fill, height := .fill } none
      (if s.inspector then [sheet, separator, inspector s ui side a] else [sheet]),
    line, status s a ]

end Sheet.Desktop
