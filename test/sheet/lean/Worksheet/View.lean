module

public import Worksheet.Grid

@[expose] public section

namespace Sheet.Desktop
open Cairn

def Model.value (s : Model) (p : Pos) : Formula.Value :=
  match s.cache.find? (·.page.id == s.page.id) with
  | some c => c.values.get p
  | none => .error .limit

def fixedDecimal (q : Rat) (places : Nat) (prefixText : String := "") :=
  let scale := 10 ^ places
  let n := (q.num.natAbs * scale * 2 + q.den) / (q.den * 2)
  let frac := toString (n % scale)
  (if q.num < 0 && n != 0 then "-" else "") ++ prefixText ++ toString (n / scale) ++
    (if places == 0 then "" else "." ++ String.ofList (List.replicate (places - frac.length) '0') ++ frac)

def formatted (q : Rat) : Workbook.NumberFormat → String
  | .general =>
    if q.den == 1 then toString q.num
    else match (List.range 13).find? (fun k => 10 ^ k % q.den == 0) with
      | some n => fixedDecimal q n
      | none => toString q
  | .integer => fixedDecimal q 0
  | .decimal => fixedDecimal q 2
  | .currency => fixedDecimal q 2 "$"
  | .percent => fixedDecimal (100 * q) 2 ++ "%"

def number (q : Rat) : String :=
  let str := formatted q .general
  if str.length > 13 then "######" else str

def display (s : Model) (p : Pos) : String :=
  let c := s.page.get p
  match s.value p with
  | .number q => formatted q c.style.format
  | .error e => e.display
  | .blank => if c.source.startsWith "=" then "" else c.source

structure Summary where
  count : Nat := 0
  numbers : Nat := 0
  texts : Nat := 0
  errors : Nat := 0
  sum : Rat := 0
  low : Option Rat := none
  high : Option Rat := none
deriving BEq, Repr

def summary (s : Model) : Summary :=
  Formula.positions.foldl (fun a p =>
    if !s.page.selection.contains p || (s.page.get p).source.isEmpty then a else
    match s.value p with
    | .number n =>
      { a with count := a.count + 1, numbers := a.numbers + 1, sum := a.sum + n,
               low := some (min n (a.low.getD n)), high := some (max n (a.high.getD n)) }
    | .error _ => { a with count := a.count + 1, errors := a.errors + 1 }
    | .blank => { a with count := a.count + 1,
                         texts := a.texts + if (s.page.get p).isLabel then 1 else 0 }) {}

def ink : Color := ⟨39, 44, 51, 255⟩
def muted : Color := ⟨88, 97, 108, 255⟩
def rule : Color := ⟨222, 225, 228, 255⟩
def divider : Color := ⟨208, 213, 218, 255⟩
def paper : Color := ⟨255, 255, 255, 255⟩
def wash : Color := ⟨248, 249, 250, 255⟩
def band : Color := ⟨236, 239, 242, 255⟩
def accent : Color := ⟨0, 106, 117, 255⟩
def tint : Color := ⟨214, 240, 240, 255⟩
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
  if !decide (Wire.FitsU32 s.nextReq) then ("File limit reached", red) else
  match s.fileNotice with
  | .writeFailed => ("Save failed · Retry", red)
  | .readFailed => ("Read failed", red)
  | .invalid => ("Invalid file", red)
  | .kept => ("Reopen skipped", red)
  | .none =>
    if s.source == .newFile && s.doc.revision == 1 && !s.editing then ("Not saved", muted)
    else if s.doc.dirty then ("Unsaved changes", accent)
    else if s.editing then ("Unsaved entry", accent)
    else ("Saved", muted)

def guidance (s : Model) : String :=
  if s.editing then "Return to apply · Esc to cancel"
  else if s.doc.pending then "Save in progress"
  else if s.reading.isSome then "Checking file…"
  else if !decide (Wire.FitsU32 s.nextReq) then "Save unavailable"
  else if !s.verified then
    if replaceable s then "Reopen to check" else "Recheck to save"
  else if s.source == .newFile && s.doc.revision == 1 then "Save to disk"
  else if s.canClose then "All changes saved"
  else "Save your edits"

def feedback (s : Model) : String × Color :=
  let range := rangeName s.page.selection
  match s.notice with
  | .ready => ("Selected " ++ range, muted)
  | .updated => ("Updated " ++ range, muted)
  | .pasted => ("Pasted " ++ range, muted)
  | .undone => ("Undone · " ++ range, muted)
  | .redone => ("Redone · " ++ range, muted)
  | .noRoom =>
    if Formula.positions.any (fun p => (s.page.get p).source.isEmpty) then
      ("Select a smaller range or clear a destination.", red)
    else ("Clear a destination and leave it outside the selection.", red)
  | .staleRange => ("Entry changed. Try again.", red)
  | .tooLong => (if s.naming then "Use a single line up to 64 bytes." else "Use one line · 128 label or 1,024 source bytes.", red)
  | .singleLine => ("Paste one line in the editor.", red)
  | .invalidEdit e => (e.message, red)
  | .rejectedPaste e =>
    let reason := match e with
      | .jagged => "Use equal row lengths."
      | .overflow => "Past column H or row 16."
      | .invalidQuote => "Quote fields and double inner quotes."
      | .invalidInteger => "Use whole numbers."
      | _ => e.message
    ("Nothing pasted. " ++ reason, red)

def violet : Color := ⟨103, 56, 169, 255⟩
def blue : Color := ⟨16, 78, 160, 255⟩
def amber : Color := ⟨126, 60, 6, 255⟩
def issueInk : Color := ⟨159, 34, 45, 255⟩

def diagnostic (s : Model) : Option Formula.Diagnostic :=
  if !isFormula s || s.field.marked.isSome then none else
  match Formula.parseDetailed s.field.textString with
  | .error d => some d
  | .ok _ => none

def syntaxColors (s : Model) : List TextColor :=
  if !isFormula s || s.field.marked.isSome then [] else
  let issue := diagnostic s
  let items := choices s
  (Formula.tokens s.field.textString).map fun t =>
    let shade := match t.kind with
      | .name | .function _ => violet
      | .number => amber
      | .reference => blue
      | .invalid => issueInk
      | _ => ink
    let bad := issue.any (fun d => d.start == t.start && d.stop == t.stop) &&
      !items.any (fun item => item.start == t.start)
    ⟨t.start, t.stop, if bad then issueInk else shade⟩

def problemText (s : Model) (d : Formula.Diagnostic) : String :=
  let token := String.ofList ((s.field.text.drop d.start).take (min 14 (d.stop - d.start)))
  match d.error with
  | .ref => "Invalid reference “" ++ token ++ "” · Use A1–H16"
  | .limit => "Formula too long · Use up to 128 tokens"
  | _ =>
    if token.isEmpty then
      if picking s then "Select a cell or type a value"
      else "Incomplete formula · Check parentheses"
    else "Check “" ++ token ++ "” at position " ++ toString (d.start + 1)

def barButton (ui : UI) (ref : ControlRef) (title ax : String) (on : Bool) (width : Nat)
    (value : String := "") : Node :=
  let hot := ui.hover == some ref || ui.focus == some ref
  let bg := if on then (if ui.windowFocused then accent else muted)
    else if hot then tint else wash
  .box { width := .fixed width, height := .fixed 20, radius := 6, background := some bg,
         justify := .center, align := .center, border := if hot then some ⟨1, accent⟩ else none }
    (some { ref, label := ax, value, selected := on && ref.claim == 40 })
    [label title 12 600 (if on then paper else if hot then accent else ink)]

def previewDetail (s : Model) : List Node :=
  match s.projected with
  | some (.number n) =>
    let style := (s.page.get s.page.selection.origin).style
    [label ("Result   " ++ formatted n style.format) 12 600 muted]
  | some .blank => [label "Blank result" 12 500 muted]
  | some (.error e) =>
    let issue := match e with
      | .cycle => "Circular reference"
      | .divZero => "Division by zero"
      | .limit => "Calculation limit reached"
      | _ => "Check referenced cells"
    [label (e.display ++ "   " ++ issue) 12 500 red]
  | none => []

def formulaTools (metrics : TextMetrics) (s : Model) (ui : UI) (margin : Nat) (width : Int) : Node :=
  if !toolsVisible s then .box { height := .fixed 0 } none [] else
  let items := choices s
  let buttons := items.zipIdx.map fun (item, i) =>
    barButton ui (barRef s 40 i) item.name ("Insert " ++ item.name ++ " function")
      (i == s.highlighted) (item.name.length * 9 + 19)
  let (errorText, color) := feedback s
  let detail := if color == red then [label errorText 12 500 red]
    else if s.field.marked.isSome then []
    else if items.isEmpty then
      match diagnostic s with
      | some d => [label (problemText s d) 12 500 (if d.start == d.stop && picking s then muted else red)]
      | none => previewDetail s
    else if items.length == 1 then
      let hint := match items.head?.map (·.name) with
        | some "SUM" => "Add numbers and ranges"
        | some "COUNT" => "Count numeric values"
        | some "AVERAGE" => "Mean of numeric values"
        | some "MIN" => "Smallest number"
        | _ => "Largest number"
      [label hint 12 450 muted]
    else []
  let reuse := match s.reuse with
    | none => []
    | some sel => [label (rangeName sel ++ " → " ++ address s.page.selection.origin) 12 600 blue]
  let row (content : List Node) (value : String) : Node :=
    let actions := if !mayCancel s then [] else
      [barButton ui (barRef s 41 0) "Cancel" "Cancel formula" false 70] ++
      if mayApply s then [barButton ui (barRef s 41 1) "Apply" "Apply formula" true 60 value] else []
    .box { axis := .row, width := .fill, height := .fixed toolsHeight, gap := 6, align := .center,
           padding := ⟨0,margin,6,margin⟩ } none <|
      (if color == red then [] else buttons) ++
      [.box { width := .fill, height := .fill, justify := .center, clip := true,
              padding := ⟨0,4,0,4⟩ } none content] ++ reuse ++ actions
  -- Measure the actual row, including both insets, gaps and a possible
  -- proposal. A clipped prefix can look like a completely different amount.
  let normal := row detail ""
  if color == red || !items.isEmpty then normal else
  match s.projected, detail with
  | some (.number _), [.text _ full] =>
    if (Layout.measure metrics width normal).size.w ≤ width then normal else
      row [label "Result too wide" 12 600 muted] full
  | _, _ => normal

/-- The field names the top-left paste origin even for a reversed selection. -/
def entry (s : Model) (ui : UI) (margin : Nat) : Node :=
  let name := if s.naming then "Name" else address s.page.selection.origin
  let bar := if s.inCell then mirrorBar s else editor s
  let focus := ui.windowFocused && ui.focus == some bar
  let (message, color) := feedback s
  -- Formula tools have a row of their own. A caret action may hide the
  -- choices without changing either edge of a scrolled field.
  let changed := s.editing && (s.field.marked.isNone || s.field.text != (readField s.book.current).text)
  let detail := if barActive s then "" else if color == red then message else if changed then guidance s else ""
  let compact := toolsVisible s
  let height := if compact then barHeight - toolsHeight else barHeight
  let top := if compact then 5 else 13
  let bottom := height - top - (if compact then 28 else 32)
  .box { axis := .row, width := .fill, height := .fixed height, align := .center, gap := if detail.isEmpty then 0 else 14,
         padding := ⟨top, margin, bottom, margin⟩, background := some paper } none [
    .box { axis := .row, width := .fill, height := .fill, align := .center, radius := 7,
           background := some paper, padding := ⟨2, 2, 2, 2⟩,
           border := if ui.windowFocused && s.inField then some ⟨2, if focus then accent else tint⟩ else some ⟨1, divider⟩ } none [
      .box { width := .fixed 56, height := .fill, justify := .center, align := .center }
        none [label name 13 600 (if focus then accent else ink)],
      .box { height := .fixed 18 } none [separator],
      .field { width := .fill, height := .fill, padding := ⟨0, 10, 0, 10⟩ }
        { font := { size := 15, tabular := true }, color := ink }
        { ref := bar, role := .textField, label := if s.naming then "Sheet name" else "Value at " ++ name }
        { s.field.view focus with
          colors := syntaxColors s
          preferredScroll := if ui.focus == some bar then s.fieldScroll else 0
          placeholder := if s.naming then "Sheet name" else "Value or formula",
          paintSelection := s.inField && (!s.inCell || ui.focus == some (mirrorBar s)) } ],
    .box { justify := .center } none (if detail.isEmpty then [] else [label detail 12 500 color]) ]

def gridStroke (ui : UI) := if ui.windowFocused then accent else muted
def gridTint (ui : UI) : Color := if ui.windowFocused then tint else ⟨232, 234, 237, 255⟩

def cellFill : Workbook.Fill → Color
  | .none => paper
  | .gray => band
  | .blue => ⟨218, 234, 255, 255⟩
  | .green => ⟨221, 244, 225, 255⟩
  | .yellow => ⟨255, 248, 209, 255⟩
  | .orange => ⟨255, 231, 209, 255⟩
  | .red => ⟨255, 222, 223, 255⟩
  | .purple => ⟨239, 226, 255, 255⟩

def clipped (text : String) (n : Nat) :=
  if text.length > n then (text.take (n-1)).toString ++ "…" else text

/-- Use the same font and integer advance as layout. A numeric run that
cannot fit must never resemble a shorter, valid amount. Keep AX unabridged. -/
def cellText (metrics : TextMetrics) (text : String) (style : Workbook.Style)
    (numeric : Bool) (width : Nat) (color : Color) : Nat × Node :=
  let font (size : Nat) : Font :=
    { size, tabular := true, weight := if style.bold then 700 else 400, italic := style.italic }
  let fits (size inset : Nat) :=
    let budget := width - 2 * inset
    !numeric || (text.length ≤ budget && metrics.width (font size) text ≤ (budget : Int))
  -- A wider column may prefer larger type, but never at the expense of
  -- an amount which already fit with the compact font and padding.
  if width ≥ 88 && fits 14 7 then (7, .text { font := font 14, color } text)
  else
    let str := if fits 13 5 then text else if width ≥ 46 then "###" else "##"
    (5, .text { font := font 13, color } str)

/-- Each selected cell contributes just its outward edges to one continuous
perimeter. Rules and selection sit behind the text without shifting alignment. -/
def cell (metrics : TextMetrics) (g : Geometry) (s : Model) (ui : UI) (p : Pos) : Node :=
  let w := s.page
  let width := g.width p.col
  let stroke := gridStroke ui
  if inlineAt s p then
    -- Keep the full hit target. A column wider than the viewport may
    -- expose additional digits on the right when panned to the left.
    let exposed := g.viewport.w.toNat + (ui.scrollOf xAxis).toNat - g.left p.col
    let trailing := width - max g.viewport.w.toNat exposed + 6
    .field { width := .fixed width, height := .fill, padding := ⟨0, trailing, 0, 6⟩,
             background := some paper, border := some ⟨2, if (feedback s).2 == red then red else stroke⟩ }
      { font := { size := 14, tabular := true }, color := ink }
      { ref := editor s, label := address p, selected := true, role := .textField }
      { s.field.view (ui.focus == some (editor s)) with
        colors := syntaxColors s
        preferredScroll := if ui.focus == some (editor s) then s.fieldScroll else 0
        placeholder := "", paintSelection := ui.focus != some (mirrorBar s) }
  else
  let ref := cellRef p
  let value := display s p
  let style := (w.get p).style
  let numeric := match s.value p with | .number _ => true | _ => false
  let align : Cairn.Align := match style.align with
    | .auto => if numeric then .finish else .start
    | .left => .start
    | .right => .finish
    | .center => .center
  let sel := w.selection
  let active := p == sel.origin
  let selected := sel.contains p
  let focus := ui.windowFocused && ui.focus == some ref
  let referenced := (s.pointing.orElse fun _ => s.reuse).any (·.contains p)
  let bg := if referenced then (if ui.windowFocused then ⟨227, 240, 255, 255⟩ else band)
    else if selected && !active then gridTint ui else if ui.hover == some ref && style.fill == .none then wash else cellFill style.fill
  let edge : Insets := if !selected then {} else
    ⟨if p.row == sel.origin.row then 2 else 0,
     if p.col == max sel.anchor.col sel.focus.col then 2 else 0,
     if p.row == max sel.anchor.row sel.focus.row then 2 else 0,
     if p.col == sel.origin.col then 2 else 0⟩
  let shade := if selected then stroke else if s.gridlines then rule else paper
  let color := match s.value p with | .error _ => red | _ => ink
  let (inset, run) := cellText metrics value style numeric width color
  -- Keep interior rules inside the outline, without cutting through its corners.
  let inner : Node := .box { width := .fill, height := .fill, background := some bg } none []
  let face := if selected && s.gridlines then
      let right := if p.col == max sel.anchor.col sel.focus.col then 0 else 1
      let bottom := if p.row == max sel.anchor.row sel.focus.row then 0 else 1
      Node.box { width := .fill, height := .fill, background := some divider,
                 padding := ⟨0, right, bottom, 0⟩ } none [inner]
    else inner
  let fill : Node := .box { width := .fill, height := .fill, background := some shade,
                            padding := if selected then edge else ⟨0, 1, 1, 0⟩ } none [face]
  .box { axis := .stack, width := .fixed width, height := .fill, clip := true }
    (some { ref, label := address p, selected, drag := true,
            value })
    [fill, .box { width := .fill, height := .fill, align, justify := .center, clip := true,
                  padding := ⟨0,inset,0,inset⟩, border := if focus then some ⟨2, ink⟩ else none }
      none (if value.isEmpty then [] else [run])]

def guide (ui : UI) (k width : Nat) (text : String) (selected : Bool) : Node :=
  let ref := headerRef k
  let bg := if selected then gridTint ui else if ui.hover == some ref then band else wash
  .box { width := .fixed width, height := .fill, background := some divider,
         padding := ⟨0, if k < colCount then 0 else 1, 1, 0⟩ }
    (some { ref, label := text, drag := true, role := .heading }) [
    .box { width := .fill, height := .fill, align := .center, justify := .center, background := some bg }
      none [label text 12 (if selected then 650 else 450) (if selected then gridStroke ui else muted)] ]

def handle (ui : UI) (c : Fin colCount) (left right : Color) (enabled : Bool) : Node :=
  let ref := grip c
  let hot := enabled && (ui.hover == some ref || ui.pressed == some ref)
  let side := fun (w : Nat) (bg : Color) => Node.box
    { width := .fixed w, height := .fill, background := some (if hot then tint else bg) } none []
  -- The hit area continues five points past H. Its underline ends at H.
  .box { width := .fixed 10, height := .fill }
    (if enabled then some { ref, drag := true, label := "Resize column " ++ letter c } else none) [
      .box { axis := .row, width := .fill, height := .fill } none [
        side (if hot then 3 else 4) left,
        .box { width := .fill, height := .fill, background := some (if hot then accent else if enabled then ⟨190, 196, 201, 255⟩ else divider) } none [],
        side (if hot then 4 else 5) right ],
      .box { width := .fixed (if c.val + 1 == colCount then 5 else 10), height := .fixed 1,
             background := some divider } none [] ]

/-- One horizontal offset for headings and all rows, including the frozen strip.
Only the headings own it. Row numbers live inside the vertical viewport. -/
def grid (metrics : TextMetrics) (g : Geometry) (s : Model) (ui : UI) : Node :=
  -- A live drag previews its extent while the original replacement span
  -- remains available until release.
  let drag : Option Selection := do
    let some ⟨16, k⟩ := ui.pressed | none
    let some ⟨16, j⟩ := ui.hover | none
    guard (picking s)
    return ⟨← position k, ← position j⟩
  let s := { s with pointing := drag.orElse fun _ => s.pointing }
  let sel := s.page.selection
  let cols := List.finRange colCount
  let selected := fun (c : Fin colCount) => sel.contains ⟨sel.origin.row, c⟩
  let bg := fun c => if selected c then gridTint ui else wash
  let headings := cols.flatMap fun c =>
    let next := if h : c.val + 1 < colCount then bg ⟨c.val + 1, h⟩ else paper
    [guide ui c.val (g.width c - 10) (letter c) (selected c), handle ui c (bg c) next s.reuse.isNone]
  let head := Node.box { axis := .row, width := .fill, height := .fixed 24 } none [
    .box { width := .fixed g.index, height := .fill, background := some wash } none [],
    .box (ui.scrolling xAxis { axis := .row, width := .fill, height := .fill }) none
      (.box { width := .fixed 5, height := .fill, background := some (bg 0) } none
        [.box { width := .fill, height := .fill } none [], line divider] :: headings) ]
  let rows := (List.finRange rowCount).map fun r =>
    let number := guide ui (colCount + r.val) g.index (toString (r.val + 1)) (sel.contains ⟨r, sel.origin.col⟩)
    Node.box { axis := .row, width := .fill, height := .fixed g.row } none [
      number, .box { axis := .row, width := .fill, height := .fill, scroll := some (ui.scrollOf xAxis) }
        none (cols.map fun c => cell metrics g s ui ⟨r, c⟩) ]
  let pinned := if s.frozenRows == 0 then [] else
    -- The trailing grip owns five points beyond the last data column.
    -- End the frozen divider at the visible cells, including after a pan.
    let visible := min g.viewport.w.toNat (g.columns.toList.sum - (ui.scrollOf xAxis).toNat)
    rows.take s.frozenRows ++ [
      .box { width := .fixed (g.index + visible), height := .fixed 1, background := some muted } none [] ]
  .box { width := .fill, height := .fixed (24 + g.viewport.h.toNat) } none
    (head :: pinned ++ [.box (ui.scrolling yAxis { width := .fill, height := .fill })
      none (rows.drop s.frozenRows)])

/-- At 12 pt, allow ten points per character and a gap. Stack the two
labels for long values so the entire signed number has room. -/
def stat (available : Nat) (name value : String) : Node :=
  let key := label name 12 400 muted
  let digits := label value 12 550 ink
  if (name.length + value.length) * 10 + 6 ≤ available then
    .box { axis := .row, width := .fill, align := .center, justify := .stretch } none [key, digits]
  else
    .box { width := .fill, gap := 2 } none [
      key, .box { width := .fill, align := .finish } none [digits] ]

def displayToggle (ui : UI) (ref : ControlRef) (name : String) (on : Bool) : Node :=
  let focus := ui.windowFocused && ui.focus == some ref
  .box { axis := .row, width := .fill, height := .fixed 30, align := .center, gap := 8, radius := 6,
         padding := ⟨0, 4, 0, 4⟩, background := if ui.hover == some ref then some band else none,
         border := if focus then some ⟨2, accent⟩ else none }
    (some { ref, role := .checkbox, label := name, checked := some on }) [
      .box { width := .fixed 16, height := .fixed 16, justify := .center, align := .center, radius := 4,
             background := some (if !on then paper else if ui.windowFocused then accent else muted), border := if on then none else some ⟨1, muted⟩ }
        none (if on then [label "✓" 12 750 paper] else []),
      label name 13 500 ink ]

def formatControl (s : Model) (ui : UI) (k : Nat) (name : String) (fmt : Workbook.NumberFormat) : Node :=
  let ref := scopedRef s ⟨42, k⟩
  let on := Formula.positions.all fun p =>
    !s.page.selection.contains p || (s.page.get p).style.format == fmt
  .box { width := .fill, height := .fixed 26, axis := .row, align := .center, radius := 5,
         padding := ⟨0,8,0,8⟩, background := if on then some (gridTint ui)
           else if ui.hover == some ref then some band else none,
         border := if ui.focus == some ref then some ⟨1, accent⟩ else none }
    (some { ref, role := .checkbox, label := name, checked := some on }) [
      label name 13 (if on then 600 else 400) (if on then gridStroke ui else ink),
      .box { width := .fill } none [], label (if on then "✓" else "") 13 650 (gridStroke ui) ]

/-- Formulas evaluating to blank still have a source and can be cleared. -/
def Summary.blankResults (a : Summary) := a.count - a.numbers - a.texts - a.errors

def inspector (metrics : TextMetrics) (s : Model) (ui : UI) (width : Nat) (a : Summary) : Node :=
  let w := s.page
  let sel := w.selection
  let p := sel.origin
  let available := width - 32
  let item := stat available
  let title := "Selection"
  let addressSize := if (title.length + (rangeName sel).length) * 11 ≤ available then 13 else 12
  let mixed := a.count != a.numbers
  let stats := if sel.anchor == sel.focus then
    [item (if s.editing then "Original" else "Value") (if (w.get p).source.isEmpty then "Empty"
      else if (display s p).isEmpty then "Blank" else clipped (display s p) 12)] ++
    (if (w.get p).isLabel then [item "Type" "Text"] else [])
  else
    [item "Count" (toString a.count)] ++
    (if mixed then [item "Numbers" (toString a.numbers)] else []) ++
    (if a.texts > 0 then [item "Text" (toString a.texts)] else []) ++
    (if a.blankResults > 0 then [item "Blank results" (toString a.blankResults)] else []) ++
    (if a.errors > 0 then [item "Errors" (toString a.errors)] else []) ++
    [item (if mixed then "Numeric sum" else "Sum") (number a.sum)]
  let extrema := if sel.anchor == sel.focus then [] else [
    item "Minimum" ((a.low.map (fun n => number n)).getD "—"),
    item "Maximum" ((a.high.map (fun n => number n)).getD "—") ]
  let panel (spacing : Nat) (more : List Node) : Node :=
    .box { width := .fixed width, height := .fill, background := some wash,
           padding := ⟨0, 16, 10, 16⟩, gap := spacing, clip := true } none [
      .box { width := .fill, height := .fixed 49 } none [
        .box { height := .fill, justify := .center } none [label "Inspector" 15 650 ink], line ],
      .box { width := .fill, gap := 4 } none (
        .box { width := .fill, axis := .row, justify := .stretch, align := .center } none
          (label title 13 650 ink :: if sel.anchor == sel.focus then []
            else [label (rangeName sel) addressSize 600 (if ui.windowFocused then accent else muted)])
        :: (stats ++ more)),
      line, .box { width := .fill, gap := 1 } none (label "Number Format" 13 650 ink ::
        if s.reuse.isSome then
          [label ((formats.find? (fun (_, fmt) => fmt == (w.get p).style.format)).map Prod.fst |>.getD "") 13 500 muted]
        else formats.zipIdx.map fun ((name, fmt), i) => formatControl s ui i name fmt),
      line, .box { width := .fill, gap := 4 } none [
        label "Display" 13 650 ink,
        if s.reuse.isSome then label ("Frozen rows   " ++ toString s.frozenRows) 13 500 muted
        else displayToggle ui (scopedRef s freezeBox)
          (if s.frozenRows > 1 then s!"Freeze rows 1–{s.frozenRows}" else "Freeze row 1") (s.frozenRows > 0),
        displayToggle ui gridlinesRef "Gridlines" s.gridlines ],
      .box { height := .fill } none [], line,
      .box { width := .fill, gap := 7 } none [
        label "Document" 13 650 ink,
        label (if s.editing then "Finish editing" else guidance s) 12 450 muted ] ]
  -- The tab strip and footer reserve 36 and 37 points. Measure the actual
  -- stack, including multi-line statistics, before distributing its eight gaps.
  let room := ui.size.h - 36 - 37
  let height := fun node => (Layout.measure metrics width node).size.h
  let full := panel 7 extrema
  if height full ≤ room then full else
    let spare := (room - height (panel 0 [])).toNat
    panel (min 7 (spare / 8)) []

def status (metrics : TextMetrics) (ui : UI) (s : Model) (a : Summary) : Node :=
  let (state, color) := fileStatus s
  let (message, kind) := feedback s
  let selection := if kind == red then "Selected " ++ rangeName s.page.selection else message
  let warning := if color != red then [] else
    [label (if s.editing then "Editing" else if s.doc.dirty then "Unsaved changes" else "Save blocked") 12 500 muted]
  let bar (whereText : String) (gap : Nat) (details : List Node) : Node :=
    .box { width := .fill, height := .fixed 36, axis := .row, align := .center, padding := ⟨0, 16, 0, 14⟩,
           background := some wash, gap } none <|
      [label state 12 550 color] ++ warning ++
      [label whereText 12 450 muted, .box { width := .fill } none []] ++ details
  if s.inspector || s.page.selection.anchor == s.page.selection.focus then bar selection 10 [] else
  let count := label ("Count  " ++ toString a.count) 12 500 muted
  let mixed := a.count != a.numbers
  let nums := if mixed then [label ("Numbers  " ++ toString a.numbers) 12 500 muted] else []
  let texts := if a.texts > 0 then [label ("Text  " ++ toString a.texts) 12 500 muted] else []
  let blanks := if a.blankResults > 0 then [label ("Blank results  " ++ toString a.blankResults) 12 500 muted] else []
  let errors := if a.errors > 0 then [label ("Errors  " ++ toString a.errors) 12 600 red] else []
  let total (long : Bool) := label ((if long then "Numeric sum  " else "Sum  ") ++ number a.sum) 12 600 ink
  let full := bar selection 10 ([count] ++ nums ++ texts ++ blanks ++ errors ++ [total mixed])
  let fits := fun node => (Layout.measure metrics ui.size.w node).size.w ≤ ui.size.w
  if fits full then full else
    let address := rangeName s.page.selection
    let compact := bar address 8 (nums ++ errors ++ [total mixed])
    if fits compact then compact else bar address 6 (errors ++ [total false])

def tabTitle (name : String) (width : Nat) : String :=
  let budget := (width - 15) / 8
  let suffix := (name.drop 6).toString
  if name.length > budget && name.startsWith "Sheet " && !suffix.isEmpty && suffix.toSlice.all Char.isDigit
    then clipped suffix budget
    else clipped name budget

def tabName (page : Workbook.Page) :=
  if Workbook.validName page.name then page.name else "Sheet " ++ toString page.id

def tabs (s : Model) (ui : UI) : Node :=
  let pages := s.book.current.sheets
  let width := min 150 ((ui.size.w.toNat - 56) / pages.length)
  let add := scopedRef s newRef
  let enabled := roomForSheet s
  let plus := Node.box { width := .fixed 30, height := .fixed 26, radius := 6, align := .center,
                         justify := .center, background := if enabled && ui.hover == some add then some band else none }
    (if enabled then some { ref := add, label := "New Sheet" } else none)
    (if enabled then [label "+" 18 450 muted] else [])
  .box { axis := .row, width := .fill, height := .fixed 35, align := .center, gap := 3,
         padding := ⟨0,8,0,8⟩, background := some paper } none (plus :: pages.map fun page =>
    let ref := tabRef s page
    let active := page.id == s.page.id
    let name := tabName page
    let title := tabTitle name width
    Node.box { width := .fixed (min (width-3) (max 90 (title.length * 10 + 22))), height := .fixed 25,
                 align := .center, justify := .center, clip := true, radius := 7,
                 background := if active then some (gridStroke ui) else if ui.hover == some ref then some band else none }
      (some { ref, label := name, checked := some active })
      [label title 13 (if active then 600 else 450) (if active then paper else muted)])

def view (s : Model) (ui : UI) (metrics : TextMetrics := .mono) : Node :=
  let g := geometry s ui.size
  let side := g.side
  let margin := g.margin
  let a := summary s
  let sheet : Node := .box { width := .fill, height := .fill, clip := true } none [
    entry s ui margin, formulaTools metrics s ui margin (if s.inspector then ui.size.w - side - 1 else ui.size.w),
    .box { width := .fill, height := .fill, padding := ⟨0, margin, 4, margin⟩ } none
      [grid metrics g s ui] ]
  .box { width := .fill, height := .fill, background := some paper, clip := true } none [
    tabs s ui, line,
    .box { axis := .row, width := .fill, height := .fill } none
      (if s.inspector then [sheet, separator, inspector metrics s ui side a] else [sheet]),
    line, status metrics ui s a ]

end Sheet.Desktop
