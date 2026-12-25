module

public import Cairn
public import Sheet.Codec

/-! The sheet owns all data and history. The file session and draft live outside the undo stacks. -/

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

def saveRef : ControlRef := ⟨7, 0⟩
def reopenRef : ControlRef := ⟨8, 0⟩
def inspectorRef : ControlRef := ⟨11, 0⟩
def gridlinesRef : ControlRef := ⟨12, 0⟩

-- A logical name. Only the demo host chooses the containing directory.
def fileName := "bakery.sheet"

inductive Source where
  | unchecked | newFile | stored (bytes : ByteArray)
deriving BEq, Repr

inductive FileNotice where
  | none | writeFailed | readFailed | invalid | kept
deriving BEq, Repr

inductive Notice where
  | ready | updated | pasted | undone | redone
  | invalidEdit | rejectedPaste (error : Error)
deriving BEq, Repr

structure Model where
  book : State
  field : Text.Field
  editing : Bool := false
  notice : Notice := .ready
  doc : DocumentSave Worksheet
  /-- Session-wide, including the first read. Never restored from a file or history. -/
  nextReq : Nat := 0
  reading : Option Nat := none
  /-- Last accepted file, independent of live edits, navigation and undo. -/
  source : Source := .unchecked
  fileNotice : FileNotice := .none
  /-- The last read or successful write agrees with source. A failed read
  revokes permission without forgetting which bytes would restore it. -/
  verified : Bool := false
  /-- Window presentation survives reads and history, outside the saved worksheet. -/
  inspector : Bool := true
  gridlines : Bool := true
deriving BEq, Repr

/-- Select all for replacement on the next keystroke. -/
def readField (w : Worksheet) : Text.Field :=
  let value := w.get w.selection.origin
  let field := Text.Field.ofString ((value.map toString).getD "") "Integer"
  { field with anchor := 0 }

def cancelDraft (s : Model) : Model :=
  { s with field := readField s.book.current, editing := false, notice := .ready }

def Model.canClose (s : Model) : Bool :=
  s.doc.canClose && !s.editing && s.reading.isNone && s.verified

/-- Recheck at delivery. The only dirty content we may replace is untouched sample data. -/
def replaceable (s : Model) : Bool :=
  !s.editing && (s.doc.canClose ||
    (s.source == .unchecked && s.doc.revision == 1 && !s.doc.pending))

def idle (s : Model) : Bool :=
  !s.doc.pending && s.reading.isNone && decide (Wire.FitsU32 s.nextReq)

def canSave (s : Model) : Bool := idle s && s.verified && s.doc.dirty && !s.editing

/-- When dirty, allow only a check against the retained baseline. -/
def canReopen (s : Model) : Bool :=
  idle s && !s.editing && (replaceable s || !s.verified)

/-- One allocator for all requests. Callers check availability before dispatch. -/
def issue (s : Model) (send : Nat → Model × List Effect) : Model × List Effect :=
  let (t, es) := send s.nextReq
  ({ t with nextReq := s.nextReq + 1 }, es)

def readFile (s : Model) : Model × List Effect :=
  issue s fun id =>
    ({ s with reading := some id, fileNotice := .none }, [.request id (.readFile fileName)])

def bootstrap := readFile {
  book := { current := opening }
  doc := (DocumentSave.loaded fileName opening).edit opening
  field := readField opening }

def initial := bootstrap.1

/-- Freeze the live selection along with the committed cells. Navigation itself is transient. -/
def snapshot (s : Model) := { s.doc with content := s.book.current }

def saveFile (s : Model) : Model × List Effect :=
  issue s fun id =>
    let (doc, es) := (snapshot s).save Codec.encode id
    ({ s with doc, fileNotice := .none }, es)

/-- Link the exact bytes on the move to the public round-trip theorem. -/
theorem save_roundtrip (s : Model) (sent : (saveFile s).2 ≠ []) :
    (saveFile s).2 = [.request s.nextReq (.writeFile s.doc.path (Codec.encode s.book.current))] ∧
    Codec.decode (Codec.encode s.book.current) = some s.book.current :=
  ⟨((snapshot s).save_snapshot Codec.encode s.nextReq sent).2.2.2.2.2, Codec.decode_encode _⟩

def finishRead (s : Model) (r : Reply) : Model :=
  let t := { s with reading := none, verified := false }
  match r with
  | .bytes bytes =>
    match Codec.decode bytes with
    | none => { t with fileNotice := .invalid }
    | some w =>
      if replaceable s then
        { inspector := s.inspector, gridlines := s.gridlines
          book := { current := w }, doc := DocumentSave.loaded fileName w, field := readField w
          source := .stored bytes, verified := true, nextReq := s.nextReq }
      else
        let same := s.source == .stored bytes
        { t with verified := same, fileNotice := if same then .none else .kept }
  | .failed .notFound _ =>
    if s.source == .unchecked then { t with source := .newFile, verified := true }
    else { t with fileNotice := .readFailed }
  | _ => { t with fileNotice := .readFailed }

theorem keep_unsaved (s : Model) (r : Reply) (busy : replaceable s = false) :
    (finishRead s r).book = s.book ∧ (finishRead s r).field = s.field ∧
    (finishRead s r).doc = s.doc ∧ (finishRead s r).editing = s.editing := by
  unfold finishRead
  split
  · split
    · exact ⟨rfl, rfl, rfl, rfl⟩
    · rw [ite_eq_right (by rw [busy]; decide)]
      exact ⟨rfl, rfl, rfl, rfl⟩
  · split <;> exact ⟨rfl, rfl, rfl, rfl⟩
  · exact ⟨rfl, rfl, rfl, rfl⟩

def receive (s : Model) : Msg → Model × List Effect
  | .reply id r =>
    if s.reading == some id && r.answers .readFile then (finishRead s r, [])
    else
      let doc := s.doc.receive id r
      match s.doc.inFlight with
      | some snap =>
        if doc.pending then (s, [])
        else if r == .done then ({ s with doc, source := .stored snap.bytes, verified := true }, [])
        else ({ s with doc, fileNotice := .writeFailed }, [])
      | none => (s, [])
  | _ => (s, [])

def committed (s : Model) (a : Sheet.Action) : Bool :=
  match a with
  | .select .. => false
  | .undo => !s.book.past.isEmpty
  | .redo => !s.book.future.isEmpty
  | _ => true

def perform (s : Model) (a : Sheet.Action) : Model :=
  let result := update s.book a
  { s with
    book := result.state
    doc := if result.error.isNone && committed s a then s.doc.edit result.state.current else s.doc
    field := if result.error.isSome then s.field else readField result.state.current
    editing := result.error.isSome && s.editing
    notice := match result.error, a with
      | some e, .paste _ => .rejectedPaste e
      | some _, _ => .invalidEdit
      | none, .select .. => .ready
      | none, .edit _ => .updated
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
