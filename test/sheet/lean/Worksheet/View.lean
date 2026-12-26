module

public import Worksheet.Grid

@[expose] public section

namespace Sheet.Desktop
open Cairn

def letter (c : Fin colCount) := String.singleton (Char.ofNat ('A'.toNat + c.val))
def address (p : Pos) := letter p.col ++ toString (p.row.val + 1)

def rangeName (sel : Selection) : String :=
  if sel.anchor == sel.focus then address sel.anchor
  else address sel.anchor ++ ":" ++ address sel.focus

/-- Don't let a clipped integer masquerade as a different number. The field and
the cell's accessibility value retain the exact digits. -/
def number (n : Int) (limit := 12) : String :=
  let digits := toString n.natAbs
  if digits.length > limit then "######"
  else (if n < 0 then "−" else "") ++ digits

/-- Only occupied cells count. Zero and a blank are different. -/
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
def rule : Color := ⟨222, 219, 214, 255⟩
def divider : Color := ⟨209, 202, 193, 255⟩
def paper : Color := ⟨255, 255, 255, 255⟩
def wash : Color := ⟨249, 247, 244, 255⟩
def band : Color := ⟨242, 239, 235, 255⟩
def accent : Color := ⟨168, 65, 16, 255⟩
def apricot : Color := ⟨253, 233, 214, 255⟩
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
  let range := rangeName s.book.current.selection
  match s.notice with
  | .ready => ("Selected " ++ range, muted)
  | .updated => ("Updated " ++ range, muted)
  | .pasted => ("Pasted " ++ range, muted)
  | .undone => ("Undone · " ++ range, muted)
  | .redone => ("Redone · " ++ range, muted)
  | .staleRange => ("Entry changed. Try again.", red)
  | .tooLong => ("Entry exceeds 1,024 bytes.", red)
  | .singleLine => ("Paste one line in the editor.", red)
  | .exportFailed => ("Too large to copy. No cells changed.", red)
  | .invalidEdit => ("Enter a whole number, such as 125 or -10.", red)
  | .rejectedPaste e =>
    let reason := match e with
      | .invalidInteger => "Use whole numbers."
      | .jagged => "Use equal row lengths."
      | .overflow => "Past column H or row 16."
    ("Nothing pasted. " ++ reason, red)

/-- The field names the top-left paste origin even for a reversed selection. -/
def entry (s : Model) (ui : UI) (margin : Nat) : Node :=
  let name := address s.book.current.selection.origin
  let bar := if s.inCell then mirrorBar s else editor s
  let focus := ui.windowFocused && ui.focus == some bar
  let (message, color) := feedback s
  -- A mark over unchanged text still blocks document commands. Ending it
  -- on mouse-down must not widen the bar and move digits under the press.
  let changed := s.editing && (s.field.marked.isNone || s.field.text != (readField s.book.current).text)
  let detail := if color == red then message else if changed then guidance s else ""
  .box { axis := .row, width := .fill, height := .fixed 48, align := .center, gap := if detail.isEmpty then 0 else 14,
         padding := ⟨8, margin, 8, margin⟩, background := some paper } none [
    .box { axis := .row, width := .fill, height := .fill, align := .center, radius := 7,
           background := some paper, padding := ⟨2, 2, 2, 2⟩,
           border := if focus && s.inField then some ⟨2, accent⟩ else some ⟨1, divider⟩ } none [
      .box { width := .fixed 56, height := .fill, justify := .center, align := .center }
        none [label name 13 600 (if focus then accent else ink)],
      .box { height := .fixed 18 } none [separator],
      .field { width := .fill, height := .fill, padding := ⟨0, 10, 0, 10⟩ }
        { font := { size := 15, tabular := true }, color := ink }
        { ref := bar, role := .textField, label := "Value at " ++ name }
        { s.field.view focus with
          preferredScroll := if ui.focus == some bar then s.fieldScroll else 0
          placeholder := "Enter a whole number",
          paintSelection := s.inField && (!s.inCell || ui.focus == some (mirrorBar s)) } ],
    .box { justify := .center } none (if detail.isEmpty then [] else [label detail 12 500 color]) ]

def gridStroke (ui : UI) := if ui.windowFocused then accent else muted
def gridTint (ui : UI) : Color := if ui.windowFocused then apricot else ⟨232, 228, 223, 255⟩

/-- A signed integer must fit as a whole, even under the stress metrics. -/
def cellText (n : Int) (width : Nat) (active : Bool) (color : Color) : Node :=
  let text := number n 1024
  let font := if width < 88 then 13 else 14
  let budget := width - (if width < 88 then 8 else 10)
  let display := if text != "######" && text.length * (font * 9 / 10) ≤ budget then text
    else if budget ≥ 36 then "###" else "##"
  label display font (if active then 650 else 400) color

/-- Each selected cell contributes just its outward edges to one continuous
perimeter. Rules and selection sit behind the text without shifting alignment. -/
def cell (g : Geometry) (s : Model) (ui : UI) (p : Pos) : Node :=
  let w := s.book.current
  let width := g.width p.col
  let stroke := gridStroke ui
  if inlineAt s p then
    -- Keep the full hit target. A column wider than the viewport may
    -- expose additional digits on the right when panned to the left.
    let exposed := g.viewport.w.toNat + (ui.scrollOf xAxis).toNat - g.left p.col
    let trailing := width - max g.viewport.w.toNat exposed + 6
    .field { width := .fixed width, height := .fill, padding := ⟨0, trailing, 0, 6⟩,
             background := some paper, border := some ⟨2, if s.notice == .invalidEdit then red else stroke⟩ }
      { font := { size := 14, tabular := true }, color := ink }
      { ref := editor s, label := address p, selected := true, role := .textField }
      { s.field.view (ui.focus == some (editor s)) with
        preferredScroll := if ui.focus == some (editor s) then s.fieldScroll else 0
        placeholder := "", paintSelection := ui.focus != some (mirrorBar s) }
  else
  let ref := cellRef p
  let value := w.get p
  let sel := w.selection
  let active := p == sel.origin
  let selected := sel.contains p
  let focus := ui.windowFocused && ui.focus == some ref
  let bg := if active then paper else if selected then gridTint ui else if ui.hover == some ref then wash else paper
  let edge : Insets := if !selected then {} else
    ⟨if p.row == sel.origin.row then 2 else 0,
     if p.col == max sel.anchor.col sel.focus.col then 2 else 0,
     if p.row == max sel.anchor.row sel.focus.row then 2 else 0,
     if p.col == sel.origin.col then 2 else 0⟩
  let shade := if selected then stroke else if s.gridlines then rule else paper
  let color := if active then stroke else ink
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
            value := (value.map toString).getD "" })
    [fill, .box { width := .fill, height := .fill, align := .finish, justify := .center,
                  padding := ⟨0, if width < 88 then 6 else 8, 0, 0⟩, border := if focus then some ⟨2, ink⟩ else none }
      none (match value with
      | some n => [cellText n width active color]
      | none => [])]

def guide (ui : UI) (k width : Nat) (text : String) (selected : Bool) : Node :=
  let ref := headerRef k
  let bg := if selected then gridTint ui else if ui.hover == some ref then band else wash
  .box { width := .fixed width, height := .fill, background := some divider,
         padding := ⟨0, if k < colCount then 0 else 1, 1, 0⟩ }
    (some { ref, label := text, drag := true, role := .heading }) [
    .box { width := .fill, height := .fill, align := .center, justify := .center, background := some bg }
      none [label text 12 (if selected then 650 else 450) (if selected then gridStroke ui else muted)] ]

def handle (ui : UI) (c : Fin colCount) (left right : Color) : Node :=
  let ref := grip c
  let hot := ui.hover == some ref || ui.pressed == some ref
  let side := fun (w : Nat) (bg : Color) => Node.box
    { width := .fixed w, height := .fill, background := some (if hot then apricot else bg) } none []
  -- The hit area continues five points past H. Its underline ends at H.
  .box { width := .fixed 10, height := .fill }
    (some { ref, drag := true, label := "Resize column " ++ letter c }) [
      .box { axis := .row, width := .fill, height := .fill } none [
        side (if hot then 3 else 4) left,
        .box { width := .fill, height := .fill, background := some (if hot then accent else ⟨176, 168, 158, 255⟩) } none [],
        side (if hot then 4 else 5) right ],
      .box { width := .fixed (if c.val + 1 == colCount then 5 else 10), height := .fixed 1,
             background := some divider } none [] ]

/-- One horizontal offset for headings and all rows, including the frozen strip.
Only the headings own it. Row numbers live inside the vertical viewport. -/
def grid (g : Geometry) (s : Model) (ui : UI) : Node :=
  let sel := s.book.current.selection
  let cols := List.finRange colCount
  let selected := fun c => sel.contains ⟨sel.origin.row, c⟩
  let bg := fun c => if selected c then gridTint ui else wash
  let headings := cols.flatMap fun c =>
    let next := if h : c.val + 1 < colCount then bg ⟨c.val + 1, h⟩ else paper
    [guide ui c.val (g.width c - 10) (letter c) (selected c), handle ui c (bg c) next]
  let head := Node.box { axis := .row, width := .fill, height := .fixed 24 } none [
    .box { width := .fixed g.index, height := .fill, background := some wash } none [],
    .box (ui.scrolling xAxis { axis := .row, width := .fill, height := .fill }) none
      (.box { width := .fixed 5, height := .fill, background := some (bg 0) } none
        [.box { width := .fill, height := .fill } none [], line divider] :: headings) ]
  let rows := (List.finRange rowCount).map fun r =>
    let number := guide ui (colCount + r.val) g.index (toString (r.val + 1)) (sel.contains ⟨r, sel.origin.col⟩)
    Node.box { axis := .row, width := .fill, height := .fixed g.row } none [
      number, .box { axis := .row, width := .fill, height := .fill, scroll := some (ui.scrollOf xAxis) }
        none (cols.map fun c => cell g s ui ⟨r, c⟩) ]
  let pinned := if s.frozenRows == 0 then [] else
    -- The trailing grip owns five points beyond the last data column.
    -- End the frozen divider at the visible cells, including after a pan.
    let visible := min g.viewport.w.toNat (g.columns.toList.sum - (ui.scrollOf xAxis).toNat)
    rows.take s.frozenRows ++ [
      .box { width := .fixed (g.index + visible), height := .fixed 1, background := some muted } none [] ]
  .box { width := .fill, height := .fixed (24 + g.viewport.h.toNat) } none
    (head :: pinned ++ [.box (ui.scrolling yAxis { width := .fill, height := .fill })
      none (rows.drop s.frozenRows)])

/-- At 13 pt, allow eleven points per character and a gap. Stack the two
labels for long values so the entire signed number has room. -/
def stat (available : Nat) (name value : String) : Node :=
  let key := label name 13 400 muted
  let digits := label value 13 550 ink
  if (name.length + value.length) * 11 + 6 ≤ available then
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

def inspector (s : Model) (ui : UI) (width : Nat) (a : Summary) : Node :=
  let w := s.book.current
  let sel := w.selection
  let p := sel.origin
  let available := width - 32
  let item := stat available
  let title := "Selection"
  let addressSize := if (title.length + (rangeName sel).length) * 11 ≤ available then 13 else 12
  let stats := if sel.anchor == sel.focus then
    [item (if s.editing then "Original" else "Value") ((w.get p).map (fun n => number n) |>.getD "Empty")]
  else
    [item "Count" (toString a.count), item "Sum" (number a.sum),
     item "Minimum" ((a.low.map (fun n => number n)).getD "—"),
     item "Maximum" ((a.high.map (fun n => number n)).getD "—")]
  .box { width := .fixed width, height := .fill, background := some wash,
         padding := ⟨0, 16, 18, 16⟩, gap := 16, clip := true } none [
    .box { width := .fill, height := .fixed 49 } none [
      .box { height := .fill, justify := .center } none [label "Inspector" 15 650 ink], line ],
    .box { width := .fill, gap := 10 } none (
      .box { width := .fill, axis := .row, justify := .stretch, align := .center } none
        (label title 13 650 ink :: if sel.anchor == sel.focus then []
          else [label (rangeName sel) addressSize 600 (if ui.windowFocused then accent else muted)])
      :: stats),
    line, .box { width := .fill, gap := 4 } none [
      label "Display" 13 650 ink,
      displayToggle ui freezeBox "Freeze row 1" (s.frozenRows > 0),
      displayToggle ui gridlinesRef "Gridlines" s.gridlines ],
    .box { height := .fill } none [], line,
    .box { width := .fill, gap := 7 } none [
      label "Document" 13 650 ink,
      label (if s.editing then "Finish editing" else guidance s) 12 450 muted ] ]

def status (s : Model) (a : Summary) : Node :=
  let (state, color) := fileStatus s
  let (message, kind) := feedback s
  let selection := if kind == red then "Selected " ++ rangeName s.book.current.selection else message
  let warning := if color != red then [] else
    [label (if s.editing then "Editing" else if s.doc.dirty then "Unsaved changes" else "Save blocked") 12 500 muted]
  .box { width := .fill, height := .fixed 36, axis := .row, align := .center, padding := ⟨0, 16, 0, 14⟩,
         background := some wash, gap := 10 } none <|
    [label state 12 550 color] ++ warning ++
    [label selection 12 450 muted, .box { width := .fill } none []] ++
    (if !s.inspector && s.book.current.selection.anchor != s.book.current.selection.focus then
      [label ("Count  " ++ toString a.count) 12 500 muted,
       label ("Sum  " ++ number a.sum) 12 600 ink] else [])

def view (s : Model) (ui : UI) : Node :=
  let g := geometry s ui.size
  let side := g.side
  let margin := g.margin
  let a := summary s.book.current
  let sheet : Node := .box { width := .fill, height := .fill, clip := true } none [
    entry s ui margin,
    .box { width := .fill, height := .fill, padding := ⟨4, margin, margin, margin⟩ } none
      [grid g s ui] ]
  .box { width := .fill, height := .fill, background := some paper, clip := true } none [
    .box { axis := .row, width := .fill, height := .fill } none
      (if s.inspector then [sheet, separator, inspector s ui side a] else [sheet]),
    line, status s a ]

end Sheet.Desktop
