module

public import Cairn
public import Sheet

/-! The sheet owns all data and history. Only the current draft and feedback live here. -/

@[expose] public section

namespace Sheet.Desktop
open Cairn

/-- Daily bakery receipts in whole dollars. Two open rows for the next deposits. -/
def opening : Worksheet :=
  let days : Vector (Vector Int colCount) 14 := #v[
    #v[215, 187, 110,  89, 40, 23,   0,  -6],
    #v[284, 256, 175, 117, 52, 41, 180, -12],
    #v[403, 328, 240, 210, 84, 65, 250,   0],
    #v[386, 309, 125, 182, 72, 53,   0, -24],
    #v[174, 116,  60,  82, 37, 18,   0,   0],
    #v[195, 142,  85,  93, 42, 31, 120,  -8],
    #v[228, 173, 140, 105, 46, 27,   0,   0],
    #v[241, 216, 120, 112, 41, 32,   0, -14],
    #v[295, 264, 190, 130, 55, 38, 160,   0],
    #v[458, 371, 265, 213, 90, 71, 320, -26],
    #v[392, 348, 150, 191, 79, 58,   0,  -9],
    #v[186, 137,  70,  96, 32, 25,   0,   0],
    #v[211, 165,  95, 104, 39, 26, 140,  -5],
    #v[234, 190, 105, 118, 48, 35,   0, -11]]
  let p : Pos := ⟨2, 1⟩
  { cells := days.map (·.map some) ++ Vector.replicate 2 (Vector.replicate colCount (none : Option Int))
    selection := ⟨p, p⟩ }

def cellKey (p : Pos) := p.row.val * colCount + p.col.val + 1

def position (k : Nat) : Option Pos :=
  if k = 0 then none else Pos.ofNat? ((k - 1) / colCount) ((k - 1) % colCount)

def cellRef (p : Pos) : ControlRef := ⟨2, cellKey p⟩
def editor : ControlRef := ⟨3, 0⟩
def undoRef : ControlRef := ⟨4, 0⟩
def redoRef : ControlRef := ⟨5, 0⟩

inductive Notice where
  | ready | saved | pasted | undone | redone
  | invalidEdit | rejectedPaste (error : Error)
deriving BEq, Repr

structure Model where
  book : State
  field : Text.Field
  editing : Bool := false
  notice : Notice := .ready
deriving BEq, Repr

/-- Select all for replacement on the next keystroke. -/
def readField (w : Worksheet) : Text.Field :=
  let value := w.get w.selection.origin
  let field := Text.Field.ofString ((value.map toString).getD "") "Integer"
  { field with anchor := 0 }

def load (book : State) : Model := { book, field := readField book.current }

def initial := load { current := opening }

def perform (s : Model) (a : Sheet.Action) : Model :=
  let result := update s.book a
  { book := result.state
    field := if result.error.isSome then s.field else readField result.state.current
    editing := result.error.isSome && s.editing
    notice := match result.error, a with
      | some e, .paste _ => .rejectedPaste e
      | some _, _ => .invalidEdit
      | none, .select .. => .ready
      | none, .edit _ => .saved
      | none, .paste _ => .pasted
      | none, .undo => .undone
      | none, .redo => .redone }

def choose (s : Model) (k : Nat) : Model :=
  match position k with
  | some p => perform s (.select p p)
  | none => s

/-- Cairn maps Up/Down in a single-line field to Home/End. While editing, leave
those and the horizontal arrows to the field. -/
def navigation (p : Pos) : TextOp → Option Pos
  | .moveLeft false => Pos.ofNat? p.row.val (p.col.val - 1)
  | .moveRight false => Pos.ofNat? p.row.val (min (colCount - 1) (p.col.val + 1))
  | .moveHome false => Pos.ofNat? (p.row.val - 1) p.col.val
  | .moveEnd false => Pos.ofNat? (min (rowCount - 1) (p.row.val + 1)) p.col.val
  | _ => none

/-- Handle paste before Field.apply normalizes line breaks. A failed paste leaves
even a pending draft available for correction. -/
def actionFor (s : Model) : TextOp → Option Sheet.Action
  | .paste t => some (.paste t)
  | .undo => if !s.field.undoStack.isEmpty || s.book.past.isEmpty then none else some .undo
  | .redo => if !s.field.redoStack.isEmpty || s.book.future.isEmpty then none else some .redo
  | op => if s.editing then none else
      (navigation s.book.current.selection.origin op).map fun p => .select p p

def input (s : Model) (op : TextOp) : Model × List Effect :=
  match actionFor s op with
  | some a => (perform s a, [])
  | none =>
    let (field, effects) := Text.Field.apply op s.field
    let editing := s.editing || match op with
      | .selectAll | .copy | .undo | .redo => false
      | _ => true
    ({ s with field, editing, notice := .ready }, effects)

def submit (s : Model) : Model :=
  if s.editing then perform s (.edit s.field.textString) else s

end Sheet.Desktop
