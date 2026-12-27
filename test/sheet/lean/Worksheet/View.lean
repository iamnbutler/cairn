module

public import Worksheet.Grid

@[expose] public section

namespace Sheet.Desktop
open Cairn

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

def number (q : Rat) : String := formatted q .general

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

def columnTotal (s : Model) (area : Selection) (t : Workbook.Table) (col : Fin colCount) : Option Rat :=
  let body := (points area { first := ⟨area.origin.row,col⟩ }).filter fun p =>
    !t.header || p.row != area.origin.row
  let values := body.filterMap (numericValue s)
  if values.isEmpty then none else some values.sum

def columnSum (s : Model) (area : Selection) (t : Workbook.Table) (col : Fin colCount) : String :=
  ((columnTotal s area t col).map number).getD "—"

def amountFor (s : Model) (k : Nat) : Option Rat :=
  let multiple := s.page.selection.anchor != s.page.selection.focus
  let info := s.inspector && s.visiblePanel == .info
  match k with
  | 0 => do
    guard multiple
    let a := summary s
    guard (a.numbers > 0)
    return a.sum
  | 1 => if info && multiple then (summary s).low else none
  | 2 => if info && multiple then (summary s).high else none
  | 3 => do
    guard (info && !multiple)
    numericValue s s.page.selection.origin
  | _ => do
    guard (s.inspector && s.visiblePanel == .objects)
    let a ← s.artifact
    match a.kind with
    | .table t =>
      let p ← Pos.ofNat? a.area.origin.row.val (k - 10)
      guard (k ≥ 10 && a.area.contains p && t.totals)
      columnTotal s a.area t p.col
    | .chart c =>
      let p ← position (k - 32)
      guard ((points a.area c).contains p)
      plotted s p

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

def fileWarning (s : Model) :=
  !s.files.message.isEmpty &&
    !["Save cancelled", "Close cancelled", "Open cancelled", "Already open"].contains s.files.message

def fileStatus (s : Model) : String × Color :=
  let progress := fun (text : String) => match s.fileNotice with
    | .retryClose => (text ++ " · Close again when done", accent)
    | .retryQuit => (text ++ " · Quit again when done", accent)
    | _ => (text, muted)
  if s.doc.pending || s.files.saving.isSome then progress "Saving…" else
  if s.files.reading then progress "Reading…" else
  if s.files.outbox.any (·.command == .open) && s.files.message.isEmpty then ("Opening…", muted) else
  if !s.files.message.isEmpty then
    (s.files.message, if fileWarning s then red else muted)
  else
  if s.reading.isSome then ("Reading…", muted) else
  if !decide (Wire.FitsU32 s.nextReq) then ("File limit reached", red) else
  match s.fileNotice with
  | .writeFailed => ("Save failed · Retry", red)
  | .readFailed => ("Read failed", red)
  | .invalid => ("Invalid file", red)
  | .kept => ("Reopen skipped", red)
  | .none | .retryClose | .retryQuit =>
    if s.source == .newFile && s.doc.revision == (if s.files.native then 0 else 1) && !s.editing then ("Not saved", muted)
    else if s.doc.dirty then ("Unsaved changes", accent)
    else if s.editing then ("Unsaved entry", accent)
    else ("Saved", muted)

def guidance (s : Model) : String :=
  if s.editing then "Return to apply · Esc to cancel"
  else if s.doc.pending || s.files.saving.isSome then "Save in progress"
  else if s.reading.isSome || s.files.reading then "Checking file…"
  else if !decide (Wire.FitsU32 s.nextReq) then "Save unavailable"
  else if !s.verified then
    if replaceable s then "Reopen to check" else "Recheck to save"
  else if s.source == .newFile && s.doc.revision == (if s.files.native then 0 else 1) then ""
  else if s.canClose then
    if fileWarning s then "Current file unchanged" else "All changes saved"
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
def rose : Color := ⟨158, 40, 106, 255⟩
def amber : Color := ⟨126, 60, 6, 255⟩
def issueInk : Color := ⟨159, 34, 45, 255⟩

def diagnostic (s : Model) : Option Formula.Diagnostic :=
  if !isFormula s || s.field.marked.isSome then none else
  match Formula.parseDetailed s.field.textString with
  | .error d => some d
  | .ok _ => none

/-- Only a single committed formula supplies read-only outlines. Use the
evaluator's direct reads (no transitive traversal). Source spans only
group those reads so both ends of a range share one ink. -/
def inputColors (s : Model) : List (Pos × Selection × Color) := Id.run do
  if s.inField || s.editing || s.naming || s.page.selection.anchor != s.page.selection.focus ||
      !isFormula s then return []
  let src := (s.page.get s.page.selection.origin).source
  let .ok expr := Formula.parse src | return []
  let reads := (Formula.dependencies expr).eraseDups
  let names := reads.map fun p => (address p, p)
  let mut marks : List (Pos × Selection × Color) := []
  let mut span := false
  let mut last := s.page.selection.origin
  let mut index := 0
  let tokens := (Formula.tokens src).toArray
  for (token, i) in tokens.toList.zipIdx do
    if token.kind == .reference then
      let some p := names.lookup token.text.toUpper | continue
      if !span then index := index + 1
      if tokens[i+1]?.any (·.text == ":") then
        last := p
        continue
      let color := match index % 4 with
        | 1 => blue
        | 2 => rose
        | 3 => amber
        | _ => violet
      let area : Selection := ⟨if span then last else p, p⟩
      for q in reads do
        if area.contains q && (marks.lookup q).isNone then marks := (q, area, color) :: marks
    span := token.text == ":"
  return marks

def syntaxColors (s : Model) (inputs : List (Pos × Selection × Color) := []) : List TextColor :=
  if !isFormula s || s.field.marked.isSome then [] else
  let issue := diagnostic s
  let items := choices s
  (Formula.tokens s.field.textString).map fun t =>
    let shade := match t.kind with
      | .name | .function _ => violet
      | .number => amber
      | .reference =>
        let name := t.text.toUpper
        ((inputs.find? fun (p, _) => address p == name).map (·.2.2)).getD blue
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
def entry (s : Model) (ui : UI) (margin : Nat) (inputs : List (Pos × Selection × Color)) : Node :=
  let name := if s.tableName.isSome then "Table" else if s.naming then "Name" else address s.page.selection.origin
  let bar := if s.inCell then mirrorBar s else editor s
  let focus := ui.windowFocused && ui.focus == some bar
  let (message, color) := feedback s
  -- Formula tools have a row of their own. A caret action may hide the
  -- choices without changing either edge of a scrolled field.
  -- A name never edits the selected cell. Equal marked text must still
  -- reserve guidance before pointer down commits the mark.
  let changed := s.editing && (s.naming || s.field.marked.isNone || s.field.text != (readField s.book.current).text)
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
      -- The field clips scrolled glyphs at its edge, outside its caret
      -- padding. Keep that edge clear of the address divider too.
      .box { width := .fixed 6 } none [],
      .field { width := .fill, height := .fill, padding := ⟨0, 10, 0, 10⟩ }
        { font := { size := 15, tabular := true }, color := ink }
        { ref := bar, role := .textField, label := if s.tableName.isSome then "Table name" else if s.naming then "Sheet name" else "Value at " ++ name }
        { s.field.view focus with
          colors := syntaxColors s inputs
          preferredScroll := if ui.focus == some bar then s.fieldScroll else 0
          placeholderColor := some muted
          placeholder := if s.tableName.isSome then "Table name" else if s.naming then "Sheet name" else "Value or formula",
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
  else if fits 13 5 then (5, .text { font := font 13, color } text)
  else if fits 12 4 then (4, .text { font := font 12, color } text)
  else (5, .text { font := font 13, color } (if width ≥ 46 then "###" else "##"))

def selectedPaper (base c : Color) : Color :=
    let blend := fun (x y : UInt8) => UInt8.ofNat ((6*x.toNat + y.toNat) / 7)
    ⟨blend base.r c.r, blend base.g c.g, blend base.b c.b, 255⟩

def tablePaper (ui : UI) (s : Model) (p : Pos) (style : Workbook.Style) : Color :=
  let active := s.page.selection.origin == p
  let selected := s.page.selection.contains p && !active
  let base := if style.fill != .none then cellFill style.fill else
    match tableAt s p with
    | none => if !selected && ui.hover == some (cellRef p) then wash else paper
    | some (area,t) =>
      let i := p.row.val - area.origin.row.val
      if t.header && i == 0 then ⟨194,222,231,255⟩
      else if t.stripes && i % 2 == (if t.header then 0 else 1) then ⟨235,244,247,255⟩
      else paper
  if !selected then base else if base == paper then gridTint ui else
    selectedPaper base (gridStroke ui)

/-- The corner is an intersection, in viewport coordinates. The rule
separating pinned rows belongs to neither set of cells. -/
def seriesCorner (g : Geometry) (s : Model) (ui : UI) (p : Pos) : Point :=
  let frozen := p.row.val < s.frozenRows
  let rule := if s.frozenRows == 0 || frozen then 0 else 1
  ⟨g.left p.col + (g.width p.col : Int) - ui.scrollOf xAxis,
   (p.row.val + 1) * (g.row : Int) + rule - (if frozen then 0 else ui.scrollOf yAxis)⟩

def seriesHandle (s : Model) (ui : UI) (radius : Nat) : Node :=
  let ref := seriesRef s
  let hot := ui.hover == some ref || ui.pressed == some ref
  let side := min (2 * radius) (if hot then 12 else 10)
  .box { width := .fixed (2 * radius), height := .fixed (2 * radius), align := .center, justify := .center }
    (some { ref, drag := true, label := "Drag to extend number series" }) [
      .box { width := .fixed side, height := .fixed side, radius := 2,
             background := some (gridStroke ui), border := some ⟨1,paper⟩ } none [] ]

/-- Each selected cell contributes just its outward edges to one continuous
perimeter. Rules and selection sit behind the text without shifting alignment. -/
def cell (metrics : TextMetrics) (g : Geometry) (s : Model) (ui : UI) (p : Pos)
    (input : Option (Selection × Color)) (preview : Option Rat) : Node :=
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
        clipToPadding := true
        preferredScroll := if ui.focus == some (editor s) then s.fieldScroll else 0
        placeholder := "", paintSelection := ui.focus != some (mirrorBar s) }
  else
  let ref := cellRef p
  let value := display s p
  let header := (tableAt s p).any fun (area,t) => t.header && area.origin.row == p.row
  let style := (w.get p).style
  let style := { style with bold := header || style.bold }
  let shown := (preview.map fun q => formatted q style.format).getD value
  let numeric := preview.isSome || match s.value p with | .number _ => true | _ => false
  let align : Cairn.Align := match style.align with
    | .auto => if numeric then .finish else .start
    | .left => .start
    | .right => .finish
    | .center => .center
  let sel := w.selection
  let selected := sel.contains p
  let focus := ui.windowFocused && ui.focus == some ref
  let referenced := (s.pointing.orElse fun _ => s.reuse).any (·.contains p)
  let bg := if referenced then (if ui.windowFocused then ⟨227, 240, 255, 255⟩ else band)
    else tablePaper ui s p style
  let mark := if selected then none else input
  let outlined := selected || mark.isSome
  let (sel, stroke) := mark.getD (sel, stroke)
  let bg := match mark with
    | some (_, c) => if bg == paper || bg == wash then selectedPaper paper c else bg
    | none => bg
  let edge : Insets := if !outlined then {} else
    ⟨if p.row == sel.origin.row then 2 else 0,
     if p.col == max sel.anchor.col sel.focus.col then 2 else 0,
     if p.row == max sel.anchor.row sel.focus.row then 2 else 0,
     if p.col == sel.origin.col then 2 else 0⟩
  let shade := if outlined then stroke else if s.gridlines then rule else paper
  let color := if preview.isSome then blue else match s.value p with
    | .error _ => issueInk
    | _ => if header then ⟨18,57,73,255⟩ else ink
  let (inset, run) := cellText metrics shown style numeric width color
  -- Keep interior rules inside the outline, without cutting through its corners.
  let inner : Node := .box { width := .fill, height := .fill, background := some bg } none []
  let face := if outlined && s.gridlines then
      let right := if p.col == max sel.anchor.col sel.focus.col then 0 else 1
      let bottom := if p.row == max sel.anchor.row sel.focus.row then 0 else 1
      Node.box { width := .fill, height := .fill, background := some divider,
                 padding := ⟨0, right, bottom, 0⟩ } none [inner]
    else inner
  let fill : Node := .box { width := .fill, height := .fill, background := some shade,
                            padding := if outlined then edge else ⟨0, 1, 1, 0⟩ } none [face]
  let body : Control := { ref, label := address p, selected, drag := true, value }
  let text : Node :=
    .box { width := .fill, height := .fill, align, justify := .center, clip := true,
           padding := ⟨0, inset, 0, inset⟩, border := if focus then some ⟨2, ink⟩ else none }
      none (if shown.isEmpty then [] else [run])
  let stack : Style := { axis := .stack, width := .fixed width, height := .fill, clip := true }
  .box stack (some body) [fill, text]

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

/-- Separate paint from hit testing only while the series is present.
The grip lives in the sole interactive layer, between two clipped strips
of full-sized rows. Cell measurement and the scroll extent stay unchanged. -/
def rowPart (paint : Bool) : Node → Node
  | .box st ctl children =>
    if paint then .box st none children else
      .box { width := st.width, height := st.height } ctl []
  | n => n

def seriesRows (s : Model) (ui : UI) (g : Geometry) (last : Pos) (rows : List Node) : Node :=
  let p := seriesCorner g s ui last
  let h := g.viewport.h
  let pin := (s.frozenRows * g.row : Nat)
  let top : Int := if s.frozenRows == 0 then 0 else pin + 1
  let cut := last.row.val + 1
  -- Use the empty margin at the far edges. A window can leave as
  -- little as four points above the status bar. Contract symmetrically.
  let start := if cut ≤ s.frozenRows then 0 else top
  let shown := p.x ≥ 4 && p.x ≤ g.viewport.w && p.y ≤ h && p.y ≥ start + 4
  let y := if shown then p.y else h + 6
  let x := if shown then p.x + g.index else -6
  let room := min (min p.x (y - start)) (ui.size.h - 37 - g.viewport.y - y)
  let radius := if shown then min 6 room.toNat else 6
  let grip := Node.box { axis := .row, height := .fixed (2 * radius), width := .fill, align := .center,
                         scroll := some ((radius : Int) - x) }
    none [seriesHandle s ui radius]
  let band := fun height offset above =>
    let items := rows.zipIdx.map fun (row, i) =>
      if above == (!shown || i < cut) then row else
        Node.box { width := .fill, height := .fixed g.row } none []
    let pinned := if s.frozenRows == 0 then [] else
      items.take s.frozenRows ++ [.box { width := .fill, height := .fixed 1 } none []]
    let panel := Node.box { width := .fixed (g.index + g.viewport.w.toNat), height := .fixed h.toNat } none
      (pinned ++ [.box { width := .fill, height := .fill, scroll := some (ui.scrollOf yAxis) }
        none (items.drop s.frozenRows)])
    Node.box { height := .fixed height, width := .fill, scroll := some offset } none [panel]
  .box { width := .fill, height := .fill, scroll := some 0 } none
    [band (y - radius).toNat 0 true, grip, band (h - y - radius).toNat (y + radius) false]

/-- One horizontal offset for headings and all rows, including the frozen strip.
Only the headings own it. Row numbers live inside the vertical viewport. -/
def grid (metrics : TextMetrics) (g : Geometry) (s : Model) (ui : UI)
    (inputs : List (Pos × Selection × Color)) (withHandle : Bool) : Node :=
  -- A live drag previews its extent while the original replacement span
  -- remains available until release.
  let drag : Option Selection := do
    let some ⟨16, k⟩ := ui.pressed | none
    let some ⟨16, j⟩ := ui.hover | none
    guard (picking s)
    return ⟨← position k, ← position j⟩
  let s := { s with pointing := drag.orElse fun _ => s.pointing }
  let sel := s.page.selection
  let series := series? s
  let preview := if ui.pressed == some (seriesRef s) then s.fillTo.bind fun p =>
    series.bind fun a => (a.extend p).map fun f => (a, f)
    else none
  let series := if withHandle then series else none
  let body := fun (p : Pos) =>
    let planned := preview.filter fun (_, f) => f.area.contains p && !sel.contains p
    let mark := (planned.map fun (_, f) => (f.area, blue)).orElse fun _ => inputs.lookup p
    cell metrics g s ui p mark (planned.map fun (a, _) => a.amount p)
  let cols := List.finRange colCount
  let selected := fun (c : Fin colCount) => sel.contains ⟨sel.origin.row, c⟩
  let bg := fun c => if selected c then gridTint ui else wash
  let headings := cols.flatMap fun c =>
    let next := if h : c.val + 1 < colCount then bg ⟨c.val + 1, h⟩ else paper
    [guide ui c.val (g.width c - 10) (letter c) (selected c), handle ui c (bg c) next s.reuse.isNone]
  let width := g.index + g.viewport.w.toNat
  let head := Node.box { axis := .row, width := .fixed width, height := .fixed 24 } none [
    .box { width := .fixed g.index, height := .fill, background := some wash } none [],
    .box (ui.scrolling xAxis { axis := .row, width := .fill, height := .fill }) none
      (.box { width := .fixed 5, height := .fill, background := some (bg 0) } none
        [.box { width := .fill, height := .fill } none [], line divider] :: headings) ]
  let allRows := (List.finRange rowCount).map fun r =>
    let number := guide ui (colCount + r.val) g.index (toString (r.val + 1)) (sel.contains ⟨r, sel.origin.col⟩)
    (number, cols.map fun c => body ⟨r,c⟩)
  let makeRows := fun (part : Node → Node) => allRows.map fun (number, cells) =>
    Node.box { axis := .row, width := .fill, height := .fixed g.row } none [
      part number, .box { axis := .row, width := .fill, height := .fill, scroll := some (ui.scrollOf xAxis) }
        none (cells.map part) ]
  let rows := makeRows (if series.isSome then rowPart true else id)
  let pinned := if s.frozenRows == 0 then [] else
    -- The trailing grip owns five points beyond the last data column.
    -- End the frozen divider at the visible cells, including after a pan.
    let visible := min g.viewport.w.toNat (g.columns.toList.sum - (ui.scrollOf xAxis).toNat)
    rows.take s.frozenRows ++ [
      .box { width := .fixed (g.index + visible), height := .fixed 1, background := some muted } none [] ]
  let paper := Node.box { width := .fixed width, height := .fixed g.viewport.h.toNat } none
    (pinned ++ [.box (ui.scrolling yAxis { width := .fill, height := .fill }) none (rows.drop s.frozenRows)])
  let body := match series with
    | none => paper
    | some a => .box { axis := .stack, width := .fill, height := .fill } none
      [paper, seriesRows s ui g a.last (makeRows (rowPart false))]
  .box { width := .fill, height := .fill } none [head, body]

def textWidth (metrics : TextMetrics) (str : String) (size weight : Nat) : Nat :=
  (metrics.width { size, weight, tabular := true } str).toNat

def fitLabel (m : TextMetrics) (str : String) (space size weight : Nat) : String :=
  if textWidth m str size weight ≤ space then str else
  let options := (List.range (min space str.length)).reverse
  let trial := fun i => (str.take i).toString ++ "…"
  trial ((options.find? fun i => textWidth m (trial i) size weight ≤ space).getD 0)

def overflow (s : Model) (ui : UI) (k : Nat) (name value : String) : Node :=
  let ref := contextual s 55 k
  let exact := ((amountFor s k).map exactAmount).getD value
  let selected := ui.focus == some ref
  .box { width := .fixed 44, height := .fixed 16, justify := .center, align := .center, radius := 4,
         background := some (if selected then gridStroke ui else if ui.hover == some ref then tint else band) }
    (if s.generation < 16777216 then
      some { ref, label := "Select exact " ++ name ++ " for Copy", value := exact, selected } else none)
    [label (if selected then "⌘C" else "###") 12 600 (if selected then paper else accent)]

def stat (m : TextMetrics) (s : Model) (ui : UI) (available : Nat) (name value : String)
    (amount : Option Nat := none) : Node :=
  let key := label name 12 400 muted
  let wide := textWidth m value 12 600 > available
  let digits := match amount with
    | some k => if wide then overflow s ui k name value else label value 12 600 ink
    | none => label (fitLabel m value available 12 600) 12 600 ink
  if (textWidth m name 12 400 + (Layout.measure m available digits).size.w.toNat + 6) ≤ available then
    .box { axis := .row, width := .fill, align := .center, justify := .stretch } none [key, digits]
  else
    .box { width := .fill, gap := 2 } none [
      key, .box { width := .fill, align := .finish } none [digits] ]

def displayToggle (ui : UI) (ref : ControlRef) (name : String) (on : Bool)
    (height := 30) (size := 13) : Node :=
  let focus := ui.windowFocused && ui.focus == some ref
  let inset : Nat := if size < 13 then 2 else 4
  .box { axis := .row, width := .fill, height := .fixed height, align := .center, gap := inset + 4, radius := 6,
         padding := ⟨0, inset, 0, inset⟩, background := if ui.hover == some ref then some band else none,
         border := if focus then some ⟨2, accent⟩ else none }
    (some { ref, role := .checkbox, label := name, checked := some on }) [
      .box { width := .fixed 16, height := .fixed 16, justify := .center, align := .center, radius := 4,
             background := some (if !on then paper else if ui.windowFocused then accent else muted), border := if on then none else some ⟨1, muted⟩ }
        none (if on then [label "✓" 12 750 paper] else []),
      label name size 500 ink ]

def freezeTitle (s : Model) :=
  if s.frozenRows > 1 then s!"Freeze 1–{s.frozenRows}" else "Freeze row 1"

def freezeSummary (s : Model) :=
  if s.frozenRows == 1 then "1 row frozen" else s!"{s.frozenRows} rows frozen"

/-- The two worksheet controls survive panel switches. Only Freeze waits for
a pending formula destination. The wide panel fits them on the same line. -/
def displayOptions (m : TextMetrics) (s : Model) (ui : UI) (wide : Bool) : Node :=
  let name := freezeTitle s
  -- Keep the check glyph, gap and two insets (26 pt) in each column.
  let size := if !wide then 13 else if textWidth m name 12 500 + 26 > 140 ||
    textWidth m "Gridlines" 12 500 + 26 > 112 then 11 else 12
  let freeze := if s.reuse.isSome then label (freezeSummary s) 12 500 muted
    else displayToggle ui (scopedRef s freezeBox) name (s.frozenRows > 0) 24 size
  let lines := displayToggle ui gridlinesRef "Gridlines" s.gridlines 24 size
  if wide then
    .box { width := .fill, height := .fixed 26, axis := .row, align := .center, gap := 4 } none [
      .box { width := .fixed 140 } none [freeze], lines]
  else .box { width := .fill, gap := 2 } none [freeze, lines]

/-- Reserve the actual height of the headings, controls and data first.
Only spare space becomes gaps or pushes the bottom actions down. -/
def fittedPanel (m : TextMetrics) (ui : UI) (width limit : Nat) (rows : List Node) : Node :=
  let panel (spacing : Nat) :=
    Node.box { width := .fixed width, height := .fill, background := some wash,
               padding := ⟨0,16,10,16⟩, gap := spacing } none rows
  let spare := (ui.size.h - 36 - 37 - (Layout.measure m width (panel 0)).size.h).toNat
  panel (min limit (spare / (rows.length - 1)))

def formatControl (s : Model) (ui : UI) (k : Nat) (name : String) (fmt : Workbook.NumberFormat) : Node :=
  let ref := contextual s 50 k
  let on := allStyles s fun style => style.format == fmt
  .box { width := .fill, height := .fixed 26, axis := .row, align := .center, radius := 5,
         padding := ⟨0,8,0,8⟩, background := if on then some (gridTint ui)
           else if ui.hover == some ref then some band else none,
         border := if ui.focus == some ref then some ⟨1, accent⟩ else none }
    (some { ref, role := .checkbox, label := name, checked := some on }) [
      label name 13 (if on then 600 else 400) (if on then gridStroke ui else ink),
      .box { width := .fill } none [], label (if on then "✓" else "") 13 650 (gridStroke ui) ]

/-- Formulas evaluating to blank still have a source and can be cleared. -/
def Summary.blankResults (a : Summary) := a.count - a.numbers - a.texts - a.errors

def rowOf (height gap : Nat) (children : List Node) : Node :=
  .box { axis := .row, width := .fill, height := .fixed height, gap, align := .center } none children

def chip (ui : UI) (ref : ControlRef) (title ax : String)
    (on := false) (enabled := true) (warn := false) (size := 12) : Node :=
  let hover := ui.hover == some ref
  let bg := if on then gridTint ui else if hover && enabled then band else paper
  let color := if !enabled then muted else if warn then red else if on then gridStroke ui else ink
  .box { width := .fill, height := .fill, background := some bg, radius := 6,
         align := .center, justify := .center,
         border := if ui.focus == some ref && ui.windowFocused then some ⟨2, accent⟩
           else if on then none else some ⟨1, divider⟩ }
    (if enabled then some { ref, label := ax, checked := if ref.claim == 50 then some on else none }
      else none) [label title size (if on then 650 else 500) color]

def panelTabs (m : TextMetrics) (s : Model) (ui : UI) (width : Nat) : Node :=
  let count := if s.page.objects.isEmpty then 2 else 3
  let slot := (width - 32 - (count-1)*3) / count
  let tab := fun i name =>
    chip ui (contextual s 49 i) name name (s.visiblePanel == [Panel.info,.format,.objects][i]?.getD .info)
      true false (if textWidth m name 12 650 > slot then 11 else 12)
  let items := [tab 0 "Info", tab 1 "Format"] ++
    (if s.page.objects.isEmpty then [] else [tab 2 "Items"])
  .box { width := .fill, height := .fixed 49, justify := .center } none [
    rowOf 27 3 items ]

/-- Reserve one whole heading line even when the renderer lays out a
replayed view with taller metrics than the initial measurement. -/
def sectionHeading (title : String) := rowOf 18 0 [label title 13 650 ink]

def numberChoices (s : Model) (ui : UI) : Node :=
  .box { width := .fill, gap := 1 } none (sectionHeading "Number Format" ::
    if s.reuse.isSome then
      [label ((formats.find? (fun (_, fmt) => fmt == (s.page.get s.page.selection.origin).style.format)).map Prod.fst |>.getD "") 13 500 muted]
    else formats.zipIdx.map fun ((name, fmt), i) => formatControl s ui i name fmt)

def formatPanel (m : TextMetrics) (s : Model) (ui : UI) (width : Nat) : Node :=
  let style := fun k title => chip ui (contextual s 50 k) title title (styleOn s k)
  let colors : List Node := fills.zipIdx.map fun ((name, fill),i) =>
    let ref := contextual s 50 (11+i)
    let on := styleOn s (11+i)
    .box { width := .fill, height := .fill, radius := 6, background := some (cellFill fill),
           align := .center, justify := .center,
           border := some (if on || ui.focus == some ref then ⟨2,gridStroke ui⟩
             else ⟨1,if ui.hover == some ref then muted else divider⟩) }
      (some { ref, label := "Fill " ++ name, role := .checkbox, checked := some on })
      [label (if on then "✓" else if i == 0 then "∕" else "") 14 650 ink]
  let group := fun name (items : List Node) =>
    Node.box { width := .fill, gap := 5 } none (sectionHeading name :: items)
  let left := rowOf 27 5 [style 7 "Auto", style 8 "Left"]
  let right := rowOf 27 5 [style 9 "Center", style 10 "Right"]
  let tools := if s.reuse.isSome then [label "Finish formula" 12 500 muted] else
    [numberChoices s ui, line, rowOf 28 5 [style 5 "Bold", style 6 "Italic"],
     group "Alignment" [left, right], group "Fill" [rowOf 26 6 (colors.take 4), rowOf 26 6 (colors.drop 4)]]
  fittedPanel m ui width 12
    ([panelTabs m s ui width, rowOf 18 0 [label ("Cells   " ++ rangeName s.page.selection) 13 600 (gridStroke ui)]] ++
     tools ++ [.box { height := .fill } none [], line, displayOptions m s ui false])

/-- Scale all positions once, including zero, with the exact rational values.
The zero-only domain gets a centred baseline. The outer four points hold dot radii. -/
structure Scale where
  lo : Rat
  hi : Rat
deriving BEq, Repr

def scaleFor (values : List Rat) : Scale :=
  ⟨values.foldl min 0, values.foldl max 0⟩

def Scale.x (scale : Scale) (q : Rat) : Nat :=
  if scale.lo == scale.hi then 56 else
    let d := (q - scale.lo) * 104 / (scale.hi - scale.lo)
    4 + min 104 ((2 * d.num.natAbs + d.den) / (2 * d.den))

theorem Scale.inside (scale : Scale) (q : Rat) : 4 ≤ scale.x q ∧ scale.x q ≤ 108 := by
  unfold x
  split
  · decide
  · exact ⟨Nat.le_add_right _ _, Nat.add_le_add_left (Nat.min_le_left _ _) _⟩

def chartInk : Color := ⟨5,119,133,255⟩
def lossInk : Color := ⟨184,79,45,255⟩

def mark (scale : Scale) (dots : Bool) (value : Option Rat) : Node :=
  let baseline := scale.x 0
  let segment (x w h r : Nat) (color : Color) : Node :=
    .box { width := .fill, height := .fill, padding := ⟨0,0,0,x⟩, justify := .center } none [
      .box { width := .fixed w, height := .fixed h, radius := r, background := some color } none [] ]
  let data := match value with
    | none => []
    | some n =>
      let x := scale.x n
      let shade := if n < 0 then lossInk else chartInk
      if n == 0 then [segment (baseline-3) 7 7 4 muted, segment (baseline-1) 3 3 2 paper]
      else if dots then [segment (x-4) 8 8 4 shade]
      else if x == baseline then [segment (if n < 0 then x-1 else x+1) 1 9 0 shade]
      else [segment (min x baseline) (max x baseline - min x baseline) 10 2 shade]
  .box { axis := .stack, width := .fixed 112, height := .fill } none
    ([segment 0 112 1 0 rule,
      .box { width := .fill, height := .fill, padding := ⟨0,0,0,baseline⟩ } none [separator]] ++ data)

def category (s : Model) (area : Selection) (c : Workbook.Chart) (p : Pos) (periods : Bool) : String :=
  let key := if c.across then { p with row := area.origin.row } else { p with col := area.origin.col }
  if (s.page.get key).isLabel || (periods && key != p) then (s.page.get key).source else address p

def chartBody (m : TextMetrics) (s : Model) (ui : UI) (area : Selection) (c : Workbook.Chart) : List Node :=
  let data := points area c
  let scale := scaleFor (data.filterMap (plotted s))
  let rowHeight := min 34 ((ui.size.h.toNat - 318) / max 1 data.length)
  let periods := periodAxis s area c.across
  -- A live category axis may cease to be consecutive years. Never
  -- reselect the series, plot its title as “Text” or infer a table header.
  let other := if c.across then c.first.row != area.origin.row else c.first.col != area.origin.col
  let inferred := other && (s.page.get c.first).isLabel &&
    (if c.across then (tableAt s area.origin).all (·.2.header) else (tableAt s c.first).isNone)
  let header := tableHeading s c.first || inferred
  let named := header && other && (s.page.get area.origin).isLabel && (periods ||
    data.tail.any (fun p => category s area c p false != address p))
  let space := (geometry s ui.size).side - 32 - 112 - 8
  let desired := data.foldl (fun n p => max n (textWidth m (display s p) 12 600)) 108
  let values := min (space - 68) (min 136 desired)
  let names := space - values
  let baseline := scale.x 0
  let axis (inset : Nat) : Node :=
    .box { width := if inset == 0 then .fixed 112 else .fill, height := .fixed 16,
           padding := ⟨0,0,0,inset + min 103 (baseline - 3)⟩, justify := .center } none [label "0" 11 550 muted]
  let rows := data.map fun p =>
    let name := if header && p == c.first && !named then "Cell"
                else category s area c p periods
    let weight := if header && p == c.first then 650 else 500
    let heading := header && p == c.first
    let amount := if heading then display s p else if tableHeading s p then "Header"
      else match s.value p with
      | .blank => if (s.page.get p).isLabel then "Text" else "Blank"
      | _ => display s p
    let result := if heading then label (fitLabel m amount values 12 650) 12 650 ink
      else if tableHeading s p then label amount 11 500 muted
      else match s.value p with
      | .number _ =>
        if textWidth m amount 12 600 ≤ values then label amount 12 600 ink
        else overflow s ui (32 + cellKey p) (address p) amount
      | .blank => label amount 11 500 muted
      | .error _ => label amount 11 550 red
    let coordinate := if name == address p then "" else ", " ++ address p
    let exact := match plotted s p with
      | some q => if number q == amount then "" else ", exact " ++ exactAmount q
      | none => ""
    let categoryLabel := Node.text {
        font := { size := 12, weight, tabular := true },
        color := if heading then ink else muted,
        accessibilityValue := name ++ coordinate ++ ", " ++ amount ++ exact }
      (fitLabel m name names 12 weight)
    rowOf rowHeight 4 [
      .box { width := .fixed names, height := .fill, justify := .center } none [categoryLabel],
      (if heading then axis 0 else mark scale c.dots (plotted s p)),
      .box { width := .fill, height := .fill, justify := .center, align := .finish } none [result]]
  let title := if c.across then "Row " ++ toString (c.first.row.val + 1) else "Column " ++ letter c.first.col
  let option := fun k name ax =>
    chip ui (contextual s 51 k) name ax false (canModify s k)
  let series := if (starts area c.across).length > 1 then
      option 5 ((if textWidth m title 12 500 > 62 then title.replace "Column " "Col " else title) ++ " ›") ("Next series, " ++ title)
    else .box { width := .fill, align := .center } none [label title 12 600 ink]
  let controls := rowOf 27 5 [series,
    option 6 (if c.across then "By row" else if textWidth m "By column" 12 500 > 80 then "By col" else "By column") "Switch series direction",
    option 4 (if c.dots then "Dots" else "Bars") "Switch chart type"]
  [controls, .box { width := .fill } none (if header then rows else axis (names + 4) :: rows)]

def tableBody (m : TextMetrics) (s : Model) (ui : UI) (area : Selection) (t : Workbook.Table) : List Node :=
  let height := if ui.size.h < 640 then 24 else 30
  let toggle := fun k title on =>
    if objectPanel s then displayToggle ui (contextual s 51 k) title on height
    else rowOf height 6 [label title 13 500 muted, label (if on then "On" else "Off") 12 600 muted]
  let rows := (starts area false).map fun p =>
    let header := if t.header && !(display s p).isEmpty then display s p else "Column " ++ letter p.col
    let value := columnSum s area t p.col
    let result := if textWidth m value 12 600 ≤ 144 then label value 12 600 ink
      else overflow s ui (10 + p.col.val) header value
    rowOf 20 8 [label (fitLabel m header 104 12 500) 12 500 muted,
      .box { width := .fill, align := .finish } none [result]]
  let errors := Formula.positions.any fun p =>
    area.contains p && (!t.header || p.row != area.origin.row) &&
      match s.value p with | .error _ => true | _ => false
  let heading := rowOf 18 5 ([label "Numeric sums" 13 650 ink] ++
    if errors then [.box { width := .fill } none [], label "Excl. errors" 11 500 muted] else [])
  let name := if t.name.isEmpty then
      [chip ui (contextual s 53 0) "Name Table…" "Name Table" false (canName s)]
    else [.box { width := .fixed 165 } none [label (fitLabel m t.name 165 15 650) 15 650 ink],
      chip ui (contextual s 53 0) "Rename" ("Rename " ++ t.name) false (canName s)]
  [rowOf 28 6 name,
    .box { width := .fill } none [
      toggle 1 "Header row" t.header, toggle 2 "Alternating rows" t.stripes,
      toggle 3 "Column totals" t.totals]] ++
    if t.totals then [line, .box { width := .fill, gap := 2 } none
      (heading :: rows)] else []

def objectInspector (m : TextMetrics) (s : Model) (ui : UI) (width : Nat) (a : Workbook.Artifact) : Node :=
  let n := s.page.objects.length
  let kind := match a.kind with | .table _ => "Table" | .chart _ => "Chart"
  let ordinal := kind ++ "   " ++ toString (s.index+1) ++ " of " ++ toString n
  let compact := textWidth m ordinal 13 650 > 96
  let arrow := fun k str name => chip ui (contextual s 49 k) str name
  let browse := if n > 1 then
      [Node.box { width := .fixed 64, height := .fill } none [
        rowOf 27 4 [arrow 3 "‹" "Previous object", arrow 4 "›" "Next object"]]]
    else []
  let range := rangeName a.area
  let select := chip ui (contextual s 52 0) range ("Select " ++ range) false (objectPanel s)
    false (if textWidth m range 12 500 > 72 then 11 else 12)
  let title := rowOf 28 6 ([.box { width := .fixed (if compact then 104 else 96) } none
    [label (if compact then kind ++ " " ++ toString (s.index+1) ++ "/" ++ toString n else ordinal)
      13 650 ink], select] ++ browse)
  let body := match a.kind with
    | .table t => tableBody m s ui a.area t
    | .chart c => chartBody m s ui a.area c
  let remove := rowOf 27 5 [chip ui (contextual s 51 0) ("Remove " ++ kind) ("Remove " ++ kind)
    false (objectPanel s) true]
  let hint := if !objectsReady s then "Finish editing first"
    else if n == Workbook.maxObjects then "Sheet limit · 8 items" else ""
  fittedPanel m ui width 8 ([panelTabs m s ui width, title, line] ++ body ++
    [.box { height := .fill } none [], line] ++
    (if hint.isEmpty then [] else [rowOf 16 0 [label hint 12 450 muted]]) ++
    [remove, line, displayOptions m s ui true])

def inspector (metrics : TextMetrics) (s : Model) (ui : UI) (width : Nat) (a : Summary) : Node :=
  if s.generation ≥ 16777216 then
    fittedPanel metrics ui width 8 [label "Reopen for controls" 12 500 muted, displayOptions metrics s ui false]
  else if s.visiblePanel == .format then formatPanel metrics s ui width
  else if let some a := (if s.visiblePanel == .objects then s.artifact else none) then objectInspector metrics s ui width a
  else
  let w := s.page
  let sel := w.selection
  let p := sel.origin
  let available := width - 32
  let item := stat metrics s ui available
  let title := "Selection"
  let addressSize := if (title.length + (rangeName sel).length) * 11 ≤ available then 13 else 12
  let mixed := a.count != a.numbers
  let stats := if sel.anchor == sel.focus then
    [stat metrics s ui available (if s.editing then "Original" else "Value") (if (w.get p).source.isEmpty then "Empty"
      else if (display s p).isEmpty then "Blank" else display s p)
      (if (numericValue s p).isSome then some 3 else none)] ++
    (if (w.get p).isLabel then [item "Type" "Text"] else [])
  else
    [item "Count" (toString a.count)] ++
    (if mixed then [item "Numbers" (toString a.numbers)] else []) ++
    (if a.texts > 0 then [item "Text" (toString a.texts)] else []) ++
    (if a.blankResults > 0 then [item "Blank results" (toString a.blankResults)] else []) ++
    (if a.errors > 0 then [item "Errors" (toString a.errors)] else []) ++
    [stat metrics s ui available (if mixed then "Numeric sum" else "Sum") (number a.sum) (some 0)]
  let extrema := if sel.anchor == sel.focus then [] else [
    stat metrics s ui available "Minimum" ((a.low.map number).getD "—") (some 1),
    stat metrics s ui available "Maximum" ((a.high.map number).getD "—") (some 2) ]
  let showDetails := sel.anchor != sel.focus || s.editing || !(w.get p).source.isEmpty
  -- The footer already reports ordinary progress. Preserve additional
  -- guidance when a picker message or file warning takes its place.
  let routine := s.verified && s.files.message.isEmpty && (fileStatus s).2 != red
  let panel (spacing : Nat) (more : List Node) : Node :=
    .box { width := .fixed width, height := .fill, background := some wash,
           padding := ⟨0, 16, 10, 16⟩, gap := spacing, clip := true } none <|
      [panelTabs metrics s ui width] ++ (if !showDetails then [] else [
      .box { width := .fill, gap := 4 } none (
        .box { width := .fill, axis := .row, justify := .stretch, align := .center } none
          (label title 13 650 ink :: if sel.anchor == sel.focus then []
            else [label (rangeName sel) addressSize 600 (if ui.windowFocused then accent else muted)])
        :: (stats ++ more)), line]) ++ [numberChoices s ui,
      line, .box { width := .fill, gap := 4 } none [
        label "Display" 13 650 ink,
        if s.reuse.isSome then label (freezeSummary s) 13 500 muted
        else displayToggle ui (scopedRef s freezeBox)
          (freezeTitle s) (s.frozenRows > 0),
        displayToggle ui gridlinesRef "Gridlines" s.gridlines ],
      .box { height := .fill } none [],
      if routine || (guidance s).isEmpty then .box {} none [] else
        .box { width := .fill, gap := 7 } none [
          line, label "Document" 13 650 ink,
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
  let selection := if kind == red || s.notice == .ready || s.notice == .updated then
      if s.page.selection.anchor == s.page.selection.focus then "" else "Selected " ++ rangeName s.page.selection
    else message
  let selection := if ui.pressed == some (seriesRef s) then
      (s.fillTo.map fun p => "Fill through " ++ address p ++ " · Esc to cancel").getD "Drag along the series"
    else selection
  let inInspector := s.inspector && s.visiblePanel == .info && s.canClose && s.files.binding.isSome
  let warning := if color != red || inInspector then [] else
    let detail := if s.editing then "Editing" else if s.doc.dirty then "Unsaved changes"
      else if !s.files.native || !s.verified then "Save blocked"
      else if s.files.binding.isNone then "Not saved" else "Current file unchanged"
    [label detail 12 500 muted]
  let bar (whereText : String) (gap : Nat) (details : List Node) : Node :=
    .box { width := .fill, height := .fixed 36, axis := .row, align := .center, padding := ⟨0, 16, 0, 14⟩,
           background := some wash, gap } none <|
      [label state 12 550 color] ++ warning ++
      (if whereText.isEmpty then [] else [label whereText 12 450 muted]) ++
      [.box { width := .fill } none []] ++ details
  if (s.inspector && s.visiblePanel == .info) || s.page.selection.anchor == s.page.selection.focus then bar selection 10 [] else
  let count := label ("Count  " ++ toString a.count) 12 500 muted
  let mixed := a.count != a.numbers
  let nums := if mixed then [label ("Numbers  " ++ toString a.numbers) 12 500 muted] else []
  let texts := if a.texts > 0 then [label ("Text  " ++ toString a.texts) 12 500 muted] else []
  let blanks := if a.blankResults > 0 then [label ("Blank results  " ++ toString a.blankResults) 12 500 muted] else []
  let errors := if a.errors > 0 then [label ("Errors  " ++ toString a.errors) 12 600 red] else []
  let total (long : Bool) := label ((if long then "Numeric sum  " else "Sum  ") ++ number a.sum) 12 600 ink
  let full := bar selection 10 ([count] ++ nums ++ texts ++ blanks ++ errors ++ [total mixed])
  let fits := fun node => (Layout.measure metrics ui.size.w node).size.w ≤ ui.size.w
  -- Keep the counts and error summary when a very long sum would
  -- consume the footer. The same exact-copy route serves either panel.
  let compactSum := textWidth metrics (number a.sum) 12 600 > ui.size.w.toNat / 3
  if !compactSum && fits full then full else
    let address := rangeName s.page.selection
    let compact := bar address 8 (nums ++ blanks ++ errors ++ [total mixed])
    if !compactSum && fits compact then compact else
    let brief := bar address 6 (blanks ++ errors ++ [total false])
    if !compactSum && fits brief then brief else
    let shortest := bar address 6 (errors ++ [total false])
    if !compactSum && fits shortest then shortest else
      let small := [label "Sum" 12 500 muted, overflow s ui 0 "sum" (number a.sum)]
      let counts := bar address 6 ([count] ++ nums ++ texts ++ blanks ++ errors ++ small)
      if fits counts then counts else bar address 6 (errors ++ small)

def tabTitle (name : String) (width : Nat) : String :=
  let budget := (width - 15) / 8
  let suffix := (name.drop 6).toString
  if name.length > budget && name.startsWith "Sheet " && !suffix.isEmpty && suffix.toSlice.all Char.isDigit
    then clipped suffix budget
    else clipped name budget

def tabName (page : Workbook.Page) :=
  if Workbook.validName page.name then page.name else "Sheet " ++ toString page.id

def tabs (m : TextMetrics) (s : Model) (ui : UI) : Node :=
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
    let weight := if active then 600 else 450
    let slot := min (width - 3) (max 90 (textWidth m name 13 600 + 26))
    let title := fitLabel m (if textWidth m name 13 600 + 12 ≤ slot then name else tabTitle name width)
      (slot - 12) 13 weight
    Node.box { width := .fixed slot, height := .fixed 25,
                 align := .center, justify := .center, clip := true, radius := 7,
                 background := if active then some (gridStroke ui) else if ui.hover == some ref then some band else none }
      (some { ref, label := name, checked := some active })
      [label title 13 weight (if active then paper else muted)])

def view (s : Model) (ui : UI) (metrics : TextMetrics := .mono) (withHandle := true) : Node :=
  let g := geometry s ui.size
  let side := g.side
  let margin := g.margin
  let a := summary s
  let inputs := inputColors s
  let sheet : Node := .box { width := .fill, height := .fill, clip := true } none [
    entry s ui margin inputs, formulaTools metrics s ui margin (if s.inspector then ui.size.w - side - 1 else ui.size.w),
    .box { width := .fill, height := .fill, padding := ⟨0, margin - 6, 0, margin⟩ } none
      [grid metrics g s ui inputs withHandle] ]
  .box { width := .fill, height := .fill, background := some paper, clip := true } none [
    tabs metrics s ui, line,
    .box { axis := .row, width := .fill, height := .fill } none
      (if s.inspector then [sheet, separator, inspector metrics s ui side a] else [sheet]),
    line, status metrics ui s a ]

/-- Explicit dark counterparts, including selected table and cell fills.
The mapping applies to final draws, leaving the measured line, AX mirror,
editor geometry, document effects and pointer targets unchanged. -/
def darkPalette : List (Color × Color) :=
  let surfaces : List (Color × Color) := [
    (band, ⟨55,60,66,255⟩), (cellFill .blue, ⟨36,62,94,255⟩),
    (cellFill .green, ⟨32,70,50,255⟩), (cellFill .yellow, ⟨78,68,32,255⟩),
    (cellFill .orange, ⟨85,54,32,255⟩), (cellFill .red, ⟨85,42,49,255⟩),
    (cellFill .purple, ⟨69,48,93,255⟩), (⟨194,222,231,255⟩, ⟨42,73,85,255⟩),
    (⟨235,244,247,255⟩, ⟨35,48,55,255⟩)]
  let active : Color := ⟨97,224,208,255⟩
  let quiet : Color := ⟨184,192,202,255⟩
  [(paper, ⟨30,32,35,255⟩), (wash, ⟨39,42,46,255⟩), (ink, ⟨240,243,245,255⟩),
   (muted, quiet), (rule, ⟨62,66,72,255⟩), (divider, ⟨78,84,91,255⟩),
   (accent, active), (tint, ⟨25,72,74,255⟩), (red, ⟨255,146,142,255⟩),
   (⟨232,234,237,255⟩, ⟨53,58,65,255⟩), (⟨190,196,201,255⟩, ⟨96,102,108,255⟩),
   (⟨227,240,255,255⟩, ⟨36,62,98,255⟩), (⟨18,57,73,255⟩, ⟨225,249,255,255⟩),
   (blue, ⟨145,199,255,255⟩), (violet, ⟨212,176,255,255⟩), (rose, ⟨255,164,211,255⟩),
   (selectedPaper paper blue, ⟨36,62,98,255⟩), (selectedPaper paper rose, ⟨78,42,66,255⟩),
   (selectedPaper paper amber, ⟨76,53,32,255⟩), (selectedPaper paper violet, ⟨59,46,82,255⟩),
   (amber, ⟨255,200,124,255⟩), (issueInk, ⟨255,157,159,255⟩),
   (chartInk, ⟨67,203,188,255⟩), (lossInk, ⟨251,157,108,255⟩),
   (Frame.selectionColor, ⟨54,119,192,115⟩)] ++ surfaces.flatMap fun (a,b) =>
    [(a,b), (selectedPaper a accent, selectedPaper b active),
            (selectedPaper a muted, selectedPaper b quiet)]

def darkDraw (d : Draw) : Draw :=
  let shade := fun c => (darkPalette.lookup c).getD c
  match d with
  | .rect r fill radius border =>
    .rect r (fill.map shade) radius (border.map fun b => { b with color := shade b.color })
  | .text origin font color text => .text origin font (shade color) text
  | .textColor a b color => .textColor a b (shade color)
  | _ => d

end Sheet.Desktop
