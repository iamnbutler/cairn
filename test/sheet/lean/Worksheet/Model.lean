module

public import Cairn
public import Sheet.Workbook

/-! The sheet owns all data and history. The file session and draft live outside the undo stacks. -/

@[expose] public section

namespace Sheet.Desktop
open Cairn

def opening : Worksheet := {}

def cellKey (p : Pos) := p.row.val * colCount + p.col.val + 1

def position (k : Nat) : Option Pos :=
  if k = 0 then none else Pos.ofNat? ((k - 1) / colCount) ((k - 1) % colCount)

def cellRef (p : Pos) : ControlRef := ⟨16, cellKey p⟩
def grip (c : Fin colCount) : ControlRef := ⟨18, c.val⟩
def freezeRef : ControlRef := ⟨19, 0⟩
def clearRef : ControlRef := ⟨13, 0⟩
def undoRef : ControlRef := ⟨14, 0⟩
def redoRef : ControlRef := ⟨15, 0⟩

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
  | tooLong | singleLine | exportFailed | staleRange | invalidEdit | rejectedPaste (error : Error)
deriving BEq, Repr

structure Model where
  book : State
  field : Text.Field
  /-- Divergent field text or an active input method composition. -/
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
  /-- Arrows position the caret even when the displayed number is unchanged. -/
  inField : Bool := false
  inCell : Bool := false
  widths : Vector (Option Nat) colCount := .replicate _ none
  frozenRows : Nat := 0
  largeRows : Bool := false
  /-- Original resolved width and override. Read only within a captured resize. -/
  basis : Nat × Option Nat := (0, none)
  /-- Text offset of the active editor before pointer or arrow navigation. -/
  fieldScroll : Int := 0
deriving BEq, Repr

/-- The primary editor follows the write origin, even when two cells
contain identical bytes. Its concurrent bar has the next key. -/
def editorAt (p : Pos) (mirror : Bool := false) : ControlRef :=
  ⟨17, 2 * (cellKey p - 1) + (if mirror then 1 else 0)⟩

def editor (s : Model) := editorAt s.book.current.selection.origin
def mirrorBar (s : Model) := editorAt s.book.current.selection.origin true

theorem editor_identity (p q : Pos) (a b : Bool)
    (h : editorAt p a = editorAt q b) : p = q ∧ a = b := by
  obtain ⟨r, c⟩ := p
  obtain ⟨i, j⟩ := q
  have hc : c.val < 8 := c.isLt
  have hj : j.val < 8 := j.isLt
  have same := congrArg ControlRef.key h
  cases a <;> cases b <;>
    simp only [editorAt, cellKey, colCount, Bool.false_eq_true, ↓reduceIte] at same <;>
    simp only [Pos.mk.injEq, Fin.ext_iff, and_true, Bool.false_eq_true, Bool.true_eq_false,
      and_false, eq_self] <;> omega

def focusEditor (t : Model) : Model × List Effect := (t, [.focus (editor t)])

/-- Grid arrows, history, paste and a file reply can change the origin
without a pointer press. Request focus on the resulting field. -/
def followEditor (s : Model) (result : Model × List Effect) : Model × List Effect :=
  let (t, es) := result
  (t, if editor s == editor t then es else .focus (editor t) :: es)

/-- Select all for replacement on the next keystroke. -/
def readField (w : Worksheet) : Text.Field :=
  let value := w.get w.selection.origin
  let field := Text.Field.ofString ((value.map toString).getD "") "Integer"
  { field with anchor := 0 }

def cancelDraft (s : Model) : Model :=
  { s with field := readField s.book.current, editing := false, inField := false, inCell := false, notice := .ready }

def Model.canClose (s : Model) : Bool :=
  s.doc.canClose && !s.editing && s.reading.isNone && s.verified

/-- Recheck at delivery. The only dirty content we may replace is the untouched blank document. -/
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
        { inspector := s.inspector, gridlines := s.gridlines, widths := s.widths, frozenRows := s.frozenRows, largeRows := s.largeRows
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
    if s.reading == some id && r.answers .readFile then followEditor s (finishRead s r, [])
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
    inCell := result.error.isSome && s.inCell
    inField := result.error.isSome && s.inField
    notice := match result.error, a with
      | some e, .paste _ => .rejectedPaste e
      | some _, _ => .invalidEdit
      | none, .select .. => .ready
      | none, .edit _ => .updated
      | none, .paste _ => .pasted
      | none, .undo => .undone
      | none, .redo => .redone }

/-- After the last draft Undo, another Undo may cross back into worksheet
history only when the unmarked committed value is restored. A divergent
draft never yields to committed Redo just because field redo is empty. -/
def canUndo (s : Model) : Bool :=
  !s.book.past.isEmpty && s.field.undoStack.isEmpty &&
    (!s.editing || (!s.field.redoStack.isEmpty && s.field.marked.isNone &&
      s.field.text == (readField s.book.current).text))

def canRedo (s : Model) : Bool :=
  !s.book.future.isEmpty && s.field.redoStack.isEmpty && !s.editing

/-- Only history can cross from field operations into v1 history. -/
def actionFor (s : Model) : TextOp → Option Sheet.Action
  | .undo => if !s.field.undoStack.isEmpty || s.book.past.isEmpty then none else some .undo
  | .redo => if !s.field.redoStack.isEmpty || s.book.future.isEmpty then none else some .redo
  | _ => none

/-- Field commands and menu presses must agree about committed history. -/
def admitCandidate (s : Model) : Sheet.Action → Bool
  | .undo => canUndo s
  | .redo => canRedo s
  | _ => true

/-- A click or text selection enters caret navigation. Only an uncommitted
value or composition can block a document command. Keep Field's own stacks. -/
def afterEdit (s : Model) (op : TextOp) (field : Text.Field) : Model :=
  let typing := match op with
    | .insert _ | .setMarked .. => true
    | _ => false
  let inField := s.inField || match op with
    | .selectAll | .copy | .undo | .redo | .unmark => false
    | _ => true
  let editing := field.marked.isSome || field.text != (readField s.book.current).text
  -- Feedback shares the bar's width. Clearing it on a caret action moves the
  -- text beneath a held pointer. A successful replacement, even of the same
  -- text, must clear the earlier refusal before the IME rollback check.
  let notice := match op with
    | .setCaret .. | .selectAll | .moveLeft .. | .moveRight .. | .moveHome .. | .moveEnd ..
    | .moveWordLeft .. | .moveWordRight .. | .copy | .unmark => s.notice
    | _ => .ready
  { s with field, editing, inField, inCell := s.inCell || (!s.inField && typing), notice }

def incomingBytes : TextOp → Nat
  | .insert str | .setMarked str .. | .paste str => str.utf8ByteSize
  | _ => 0

def editField (s : Model) (op : TextOp) : Model × List Effect :=
  let bytes := incomingBytes op
  if bytes > Workbook.maxSourceBytes then ({ s with notice := .tooLong }, []) else
  let (field, effects) := Text.Field.apply op s.field
  if bytes != 0 && field.textString.utf8ByteSize > Workbook.maxSourceBytes then
    ({ s with notice := .tooLong }, [])
  else (afterEdit s op field, effects)

def input (s : Model) (op : TextOp) : Model × List Effect :=
  match actionFor s op with
  | some a => if admitCandidate s a then (perform s a, []) else (s, [])
  | none => editField s op

/-- Refusal preserves the entire state, including document revision, draft
composition, and both history stacks. It emits no effects. -/
theorem refused_candidate (s : Model) (op : TextOp) (a : Sheet.Action)
    (candidate : actionFor s op = some a) (blocked : admitCandidate s a = false) :
    input s op = (s, []) := by
  simp only [input, candidate, blocked, Bool.false_eq_true, ↓reduceIte]

/-- v1 stores only integers. An equivalent spelling does not create a new
snapshot. A future format with authored source needs literal comparison. -/
def sameValue (s : Model) : Bool :=
  match parseInteger s.field.textString with
  | .ok n => decide (s.book.current.get s.book.current.selection.origin = some n)
  | .error _ => false

def submit (s : Model) : Model :=
  if s.editing then
    if sameValue s then cancelDraft s else perform s (.edit s.field.textString)
  else if s.inField then cancelDraft s else s

theorem unchanged_return (s : Model) (h : s.editing = false ∨ sameValue s = true) :
    (submit s).book = s.book ∧ (submit s).doc = s.doc ∧ (submit s).inField = false := by
  unfold submit
  split
  · rename_i draft
    have same := h.resolve_left (by rw [draft]; decide)
    rw [ite_eq_left same]
    exact ⟨rfl, rfl, rfl⟩
  · split
    · exact ⟨rfl, rfl, rfl⟩
    · next off => exact ⟨rfl, rfl, Bool.eq_false_iff.mpr off⟩


def writeSheet (s : Model) (w : Worksheet) (notice : Notice) : Model :=
  { s with book := ⟨w, s.book.current :: s.book.past.take (historyLimit - 1), []⟩,
           field := readField w, inField := false, inCell := false, editing := false,
           doc := s.doc.edit w, notice }

def clearedSheet (w : Worksheet) : Worksheet :=
  { w with cells := Vector.ofFn fun r => Vector.ofFn fun c =>
      if w.selection.contains ⟨r, c⟩ then none else w.get ⟨r, c⟩ }

def clearCells (s : Model) := writeSheet s (clearedSheet s.book.current) .updated

/-- A v1 adapter. Only the destination cells are decoded. A clipboard operation
must never replace unrelated legacy values with defaults from a failed migration. -/
def numericBlock (w : Worksheet) (text : String) : Except Error Worksheet := do
  let page : Workbook.Page := { selection := w.selection }
  match page.paste text false with
  | .error .jagged => throw .jagged
  | .error .overflow => throw .overflow
  | .error _ => throw .invalidInteger
  | .ok block =>
    let mut cells := w.cells
    for r in List.finRange rowCount do
      for c in List.finRange colCount do
        if block.selection.contains ⟨r, c⟩ then
          let src := (block.get ⟨r, c⟩).source
          let value ← if src.isEmpty then pure none else some <$> parseInteger src
          cells := cells.set r.val (cells[r.val].set c.val value)
    return { cells, selection := block.selection }

def pasteGrid (s : Model) (text : String) : Model :=
  if text.isEmpty then s else
  match numericBlock s.book.current text with
  | .error e => { s with notice := .rejectedPaste e }
  | .ok w => writeSheet s w .pasted

def exportGrid (s : Model) (cut : Bool) : Model × List Effect :=
  match Workbook.ofWorksheet s.book.current with
  | .error _ => ({ s with notice := .exportFailed }, [])
  | .ok b =>
    let t := if cut && (clearedSheet s.book.current).cells != s.book.current.cells then clearCells s else s
    (t, [.setClipboard b.active.copyTSV])

/-- The draft owns paste and cut only in a text editor. Do not let text's
single-line normalization silently concatenate a rectangular paste. -/
def worksheetInput (s : Model) (op : TextOp) : Model × List Effect :=
  match op with
  | .paste text =>
    if text.isEmpty then (s, [])
    else if !s.inField then (pasteGrid s text, [])
    else if text.contains '\n' || text.contains '\r' || text.contains '\t' then
      ({ s with notice := .singleLine }, [])
    else input s op
  | .cut | .copy => if s.inField then input s op else exportGrid s (op == .cut)
  | .deleteBackward | .deleteForward =>
    if s.inField then input s op
    else if (clearedSheet s.book.current).cells != s.book.current.cells then (clearCells s, [])
    else (s, [])
  | _ => input s op

def selectRange (s : Model) (a f : Pos) : Model :=
  let t := submit s
  if t.editing then t else perform t (.select a f)

def choose (s : Model) (k : Nat) (twice : Bool) : Model :=
  match position k with
  | none => s
  | some p =>
    let t := selectRange s p p
    if twice && !t.editing then { t with inField := true, inCell := true } else t

def rangeDrag (s : Model) (k : Nat) (d : Drag) : Model :=
  match position k with
  | none => s
  | some a =>
    let f := match d.hit with
      | some ⟨16, i⟩ => (position i).getD a
      | _ => a
    selectRange s a f

def setWidth (s : Model) (k : Nat) (width : Option Nat) : Model :=
  if h : k < colCount then { s with widths := s.widths.set k width } else s

def boundedWidth (n : Int) := max Workbook.minWidth (min Workbook.maxWidth n.toNat)

/-- The window adapter records the laid width at the start. No live draft or
history transaction is opened. Cancellation can keep the last real sample. -/
def resizeColumn (s : Model) (k : Nat) (d : Drag) : Model :=
  setWidth s k (if d.dx == 0 then s.basis.2 else some (boundedWidth (s.basis.1 + d.dx)))

def arrow (p : Pos) (k : Key) : Pos :=
  let r := p.row.val
  let c := p.col.val
  let dest := match k with
    | .left => Pos.ofNat? r (c - 1)
    | .right => Pos.ofNat? r (c + 1)
    | .up => Pos.ofNat? (r - 1) c
    | .down => Pos.ofNat? (r + 1) c
    | _ => none
  dest.getD p

def direction : TextOp → Option (Key × Bool)
  | .moveLeft b => some (.left, b)
  | .moveRight b => some (.right, b)
  | .moveHome b => some (.up, b)
  | .moveEnd b => some (.down, b)
  | _ => none

def fieldInput (s : Model) (op : TextOp) : Model × List Effect :=
  match direction op with
  | some (key, extend) =>
    if s.inField then input s op else
    let sel := s.book.current.selection
    let p := arrow sel.focus key
    (perform s (.select (if extend then sel.anchor else p) p), [])
  | none => worksheetInput s op

end Sheet.Desktop
