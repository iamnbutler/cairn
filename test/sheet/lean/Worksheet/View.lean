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

def ink : Color := ⟨30, 44, 53, 255⟩
def muted : Color := ⟨82, 101, 111, 255⟩
def rule : Color := ⟨217, 225, 228, 255⟩
def paper : Color := ⟨255, 255, 255, 255⟩
def wash : Color := ⟨243, 247, 248, 255⟩
def green : Color := ⟨0, 108, 88, 255⟩
def mint : Color := ⟨213, 242, 232, 255⟩
def red : Color := ⟨174, 53, 38, 255⟩

def label (text : String) (size weight : Nat) (color : Color) : Node :=
  .text { font := { size, weight, tabular := true }, color } text

def fileStatus (s : Model) : String × Color :=
  if s.doc.pending then ("Saving…", green) else
  if s.reading.isSome then ("Reading…", muted) else
  if !decide (Wire.FitsU32 s.nextReq) then ("Request limit reached", red) else
  match s.fileNotice with
  | .writeFailed => ("Save failed · Retry", red)
  | .readFailed => ("Read failed", red)
  | .invalid => ("Invalid file", red)
  | .kept => ("Read skipped · Kept edits", red)
  | .none =>
    if s.source == .newFile then ("New worksheet", muted)
    else if s.doc.dirty then ("Unsaved changes", ink)
    else if s.editing then ("Editing", muted) else ("Saved", green)

def closeStatus (s : Model) : String :=
  if s.canClose then "Safe to close"
  else if s.editing then "Draft · Keep open"
  else if s.doc.dirty then "Dirty · Keep open"
  else "Check file · Keep open"

def title (s : Model) : Node :=
  let w := s.book.current
  let (status, color) := fileStatus s
  .box { axis := .row, width := .fill, height := .fixed 54, justify := .stretch, align := .center }
    none [
      .box { gap := 3 } none [
        label "Bakery sales" 25 700 ink,
        label "October 1–16, 2026   ·   Daily receipts in whole dollars" 13 450 muted ],
      .box { align := .center, gap := 3 } none [
        label status 15 600 color, label (closeStatus s) 13 450 muted ],
      .box { align := .finish, gap := 1 } none [
        label "Net sales  ·  USD" 13 550 muted, label (amount w.total 15 true) 26 700 green ] ]

def toolButton (ui : UI) (r : ControlRef) (text : String) (enabled : Bool) : Node :=
  let focus := ui.focus == some r
  let hot := enabled && (ui.hover == some r || focus)
  .box { width := .fixed 74, height := .fill, radius := 7, align := .center, justify := .center,
         background := some (if hot then mint else wash),
         border := if focus then some ⟨2, green⟩ else some ⟨1, rule⟩ }
    (if enabled then some { ref := r, label := text } else none)
    [label text 14 550 (if enabled then ink else ⟨127, 143, 148, 255⟩)]

def saveLabel (s : Model) := if s.fileNotice == .writeFailed then "Retry" else "Save"

def reopenLabel (s : Model) := if !s.verified && !replaceable s then "Recheck" else "Reopen"

def toolbar (s : Model) (ui : UI) : Node :=
  let p := s.book.current.selection.origin
  let focus := ui.focus == some editor
  .box { axis := .row, width := .fill, height := .fixed 36, gap := 8 } none [
    .box { axis := .row, width := .fill, height := .fill, align := .center, radius := 7,
           border := some (if focus then ⟨2, green⟩ else ⟨1, rule⟩), padding := ⟨2, 2, 2, 2⟩ }
      none [
        .box { width := .fixed 72, height := .fill, justify := .center, align := .center,
               background := some mint, radius := 5 } none [label (address p) 15 650 green],
        .field { width := .fill, height := .fill, padding := ⟨0, 12, 0, 12⟩ }
          { font := { size := 16, tabular := true }, color := ink }
          { ref := editor, role := .textField, label := "Value at " ++ address p }
          (s.field.view focus) ],
    toolButton ui undoRef "Undo" (!s.book.past.isEmpty),
    toolButton ui redoRef "Redo" (!s.book.future.isEmpty),
    toolButton ui saveRef (saveLabel s) (canSave s),
    toolButton ui reopenRef (reopenLabel s) (canReopen s) ]

def tile (bg : Color) : Style :=
  { width := .fill, height := .fill, justify := .center, align := .finish, clip := true,
    padding := ⟨0, 12, 0, 0⟩, background := some bg }

def cell (w : Worksheet) (ui : UI) (p : Pos) : Node :=
  let ref := cellRef p
  let value := w.get p
  let active := p == w.selection.origin
  let selected := w.selection.contains p
  let bg := if selected then mint else if ui.hover == some ref then wash else paper
  let border := if ui.focus == some ref then some ⟨2, ink⟩
    else if active then some ⟨2, green⟩ else none
  let color := if value.any (· < 0) then red else if selected then green
    else if value == some 0 then muted else ink
  .box { tile bg with border }
    (some { ref, label := address p ++ " " ++ columns[p.col.val], selected,
            value := (value.map toString).getD "" })
    (match value with
     | some n => [label (amount n) 14 (if selected then 650 else 400) color]
     | none => [])

def gridRow (height : Sizing) (first : Node) (rest : Fin colCount → Node) : Node :=
  .box { axis := .row, width := .fill, height, gap := 1 } none
    (first :: (List.finRange colCount).map rest)

def indexTile (bg : Color) : Style :=
  { tile bg with width := .fixed 74, align := .center, padding := {} }

def grid (w : Worksheet) (ui : UI) : Node :=
  let sel := w.selection
  let head := gridRow (.fixed 47)
    (.box (indexTile wash) none [label "Oct" 14 600 muted]) fun c =>
      let selected := sel.contains ⟨sel.origin.row, c⟩
      .box { tile (if selected then mint else wash) with gap := 2 } none [
        label (letter c) 12 550 (if selected then green else muted),
        label columns[c.val] 14 600 (if selected then green else ink) ]
  let days := (List.finRange rowCount).map fun r =>
    let selected := sel.contains ⟨r, sel.origin.col⟩
    let week := #["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]
    let day : Node := .box { indexTile (if selected then mint else wash) with
                      axis := .row, padding := ⟨0, 12, 0, 10⟩, justify := .stretch } none [
        label week[r.val % 7]! 12 450 muted,
        label (toString (r.val + 1)) 14 600 (if selected then green else muted) ]
    gridRow .fill day (fun c => cell w ui ⟨r, c⟩)
  let foot := gridRow (.fixed 36)
    (.box (indexTile wash) none [label "Total" 14 650 ink]) fun c =>
      let n := columnSum w c
      .box (tile wash) none [label (amount n) 14 650 (if n < 0 then red else ink)]
  .box { width := .fill, height := .fill, gap := 1, padding := ⟨1, 1, 1, 1⟩,
         background := some rule } none (head :: days ++ [foot])

def feedback (s : Model) : String × Color :=
  let range := rangeName s.book.current.selection
  match s.notice with
  | .ready => if s.editing then ("Return to apply   ·   Esc to cancel", green)
              else ("Selected " ++ range, muted)
  | .updated => ("Updated " ++ range, green)
  | .pasted => ("Pasted " ++ range, green)
  | .undone => ("Undone   ·   Selected " ++ range, green)
  | .redone => ("Redone   ·   Selected " ++ range, green)
  | .invalidEdit => ("Enter a whole number, such as 125 or -10.", red)
  | .rejectedPaste e =>
    let reason := match e with
      | .invalidInteger => "Each cell needs a whole number."
      | .jagged => "Every row needs the same number of cells."
      | .overflow => "The block extends past column H or row 16."
    ("Nothing pasted. " ++ reason, red)

def view (s : Model) (ui : UI) : Node :=
  let (message, color) := feedback s
  let hint := if ui.focus != some editor then "Select a cell to edit or paste"
    else if s.editing then "⌘V to paste a block at " ++ address s.book.current.selection.origin
    else "Arrows to move   ·   Type then Return   ·   ⌘V to paste"
  .box { width := .fill, height := .fill, gap := 14, padding := ⟨18, 24, 16, 24⟩,
         background := some paper, clip := true } none [
    title s, toolbar s ui, grid s.book.current ui,
    .box { axis := .row, width := .fill, height := .fixed 20, align := .center, justify := .stretch }
      none [label message 13 550 color,
            label hint 13 450 muted] ]

end Sheet.Desktop
