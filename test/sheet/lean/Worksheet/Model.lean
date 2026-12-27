module

public import Cairn
public import Worksheet.Files

/-! The sheet owns all data and history. The file session and draft live outside the undo stacks. -/

@[expose] public section

namespace Sheet.Desktop
open Cairn

def opening : Workbook.Book := {}

def cellKey (p : Pos) := p.row.val * colCount + p.col.val + 1

def position (k : Nat) : Option Pos :=
  if k = 0 then none else Pos.ofNat? ((k - 1) / colCount) ((k - 1) % colCount)

def cellRef (p : Pos) : ControlRef := ⟨16, cellKey p⟩
def grip (c : Fin colCount) : ControlRef := ⟨43, c.val⟩
def freezeRef : ControlRef := ⟨44, 0⟩
def clearRef : ControlRef := ⟨30, 0⟩
def undoRef : ControlRef := ⟨31, 0⟩
def redoRef : ControlRef := ⟨32, 0⟩

def saveRef : ControlRef := ⟨59, 0⟩
def reopenRef : ControlRef := ⟨61, 0⟩
def inspectorRef : ControlRef := ⟨11, 0⟩
def gridlinesRef : ControlRef := ⟨12, 0⟩

-- Logical path for the pure single-file regression traces only.
def fileName := "bakery.sheet"

inductive Source where
  | unchecked | newFile | stored (bytes : ByteArray)
deriving BEq, Repr

inductive FileNotice where
  | none | writeFailed | readFailed | invalid | kept
  | retryClose | retryQuit
deriving BEq, Repr

inductive Notice where
  | ready | updated | pasted | undone | redone
  | noRoom | tooLong | singleLine | staleRange | invalidEdit (error : Workbook.Error) | rejectedPaste (error : Workbook.Error)
deriving BEq, Repr

/-- Reserve one block of 256 editor keys per full page id. An import records
a fixed dictionary once. Future births use the non-rewinding allocator. -/
structure Slots where
  base : Nat := 0
  imported : List Nat := [1]
  first : Nat := 2
deriving BEq, Repr

def Slots.key (slots : Slots) (id : Nat) : Nat :=
  slots.base + (if id < slots.first then slots.imported.idxOf id
    else slots.imported.length + (id - slots.first))

structure Calculation where
  page : Workbook.Page
  values : Formula.Results
deriving BEq, Repr

def calculate (old : List Calculation) (b : Workbook.Book) : List Calculation :=
  b.sheets.map fun page =>
    match old.find? (fun c => c.page.id == page.id && c.page.sameSources page) with
    | some hit => hit
    | none => ⟨page, page.recalc⟩

/-- Presentation identity is independent of workbook revisions. Two
identical drafts may belong to different tabs, cells or field roles. -/
structure BarContext where
  control : ControlRef
  source : String
  anchor : Nat
  caret : Nat
  marked : Bool
  selection : Selection
deriving BEq, Repr

inductive Panel where
  | info | format | objects
deriving BEq, Repr

structure Model where
  book : Workbook.State
  cache : List Calculation := calculate [] opening
  slots : Slots := {}
  /-- Page identity and the focus at the time the pan was recorded. -/
  offsets : List (Nat × Pos × Int × Int) := []
  naming : Bool := false
  tableName : Option Nat := none
  nameSession : Nat := 0
  panel : Panel := .info
  objectIndex : Nat := 0
  /-- Session-only generation for contextual controls. Never restored from history. -/
  generation : Nat := 0
  preview : Option (Fin colCount × Option Nat) := none
  field : Text.Field
  /-- Divergent text, a pending destination or an active composition. -/
  editing : Bool := false
  notice : Notice := .ready
  doc : DocumentSave Workbook.Book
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
  largeRows : Bool := false
  /-- Original resolved width and override. Read only within a captured resize. -/
  basis : Nat × Option Nat := (0, none)
  /-- Text offset of the active editor before pointer or arrow navigation. -/
  fieldScroll : Int := 0
  /-- A proposed destination borrows the input range until confirm/cancel. -/
  reuse : Option Selection := none
  barContext : Option BarContext := none
  projected : Option Formula.Value := none
  barSerial : Nat := 0
  highlighted : Nat := 0
  offerNames : Bool := false
  pointing : Option Selection := none
  rangePress : Option (Pos × Point) := none
  fillTo : Option Pos := none
  files : Files := {}
deriving BEq, Repr

def Model.page (s : Model) := s.book.current.active
def Model.slot (s : Model) := s.slots.key s.book.current.activeId
def Model.nextSlot (s : Model) := s.slots.key s.book.current.nextId
def Model.widths (s : Model) :=
  match s.preview with
  | none => s.page.widths
  | some (c, w) => s.page.widths.set c.val w
def Model.frozenRows (s : Model) := s.page.frozenRows

def scopedRef (s : Model) (ref : ControlRef) : ControlRef :=
  { ref with key := s.slot * 256 + ref.key }

/-- The primary editor follows the write origin, even when two cells
contain identical bytes. Its concurrent bar has the next key. -/
def editorAt (slot : Nat) (p : Pos) (mirror : Bool := false) : ControlRef :=
  ⟨25, slot * 256 + 2 * (cellKey p - 1) + (if mirror then 1 else 0)⟩

def contextual (s : Model) (claim key : Nat) : ControlRef :=
  ⟨claim, s.generation * 256 + key⟩

def editor (s : Model) :=
  if !s.naming then editorAt s.slot s.page.selection.origin
  else if s.tableName.isSome then ⟨54, s.nameSession⟩ else scopedRef s ⟨56, 0⟩
def mirrorBar (s : Model) := editorAt s.slot s.page.selection.origin true

theorem editor_identity (u v : Nat) (p q : Pos) (a b : Bool)
    (h : editorAt u p a = editorAt v q b) : u = v ∧ p = q ∧ a = b := by
  obtain ⟨r, c⟩ := p
  obtain ⟨i, j⟩ := q
  have hr : r.val < 16 := r.isLt
  have hi : i.val < 16 := i.isLt
  have hc : c.val < 8 := c.isLt
  have hj : j.val < 8 := j.isLt
  have same := congrArg ControlRef.key h
  cases a <;> cases b <;>
    simp only [editorAt, cellKey, colCount, Bool.false_eq_true, ↓reduceIte] at same <;>
    simp only [Pos.mk.injEq, Fin.ext_iff, and_true, Bool.false_eq_true, Bool.true_eq_false,
      and_false, eq_self] <;> omega

theorem editor_fits (u : Nat) (h : u < 16777216) (p : Pos) (a : Bool) :
    Wire.FitsU32 (editorAt u p a).key := by
  have hr : p.row.val < 16 := p.row.isLt
  have hc : p.col.val < 8 := p.col.isLt
  unfold Wire.FitsU32 editorAt cellKey colCount
  split <;> simp only <;> omega

def focusEditor (t : Model) : Model × List Effect := (t, [.focus (editor t)])

/-- Grid arrows, history, paste and a file reply can change the origin
without a pointer press. Request focus on the resulting field. -/
def followEditor (s : Model) (result : Model × List Effect) : Model × List Effect :=
  let (t, es) := result
  (t, if editor s == editor t then es else .focus (editor t) :: es)

/-- Select all for replacement on the next keystroke. -/
def readField (w : Workbook.Book) : Text.Field :=
  let value := w.active.get w.active.selection.origin
  let field := Text.Field.ofString value.source "Value or formula"
  { field with anchor := 0 }

def cancelDraft (s : Model) : Model :=
  { s with reuse := none, naming := false, tableName := none, field := readField s.book.current, editing := false, inField := false, inCell := false, notice := .ready }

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
  idle s && s.nextSlot + Workbook.maxPages ≤ 16777216 && !s.editing && (replaceable s || !s.verified)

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
  match Workbook.encode s.book.current with
  | .error _ => ({ s with fileNotice := .writeFailed }, [])
  | .ok bytes => issue s fun id =>
    let (doc, es) := (snapshot s).save (fun _ => bytes) id
    ({ s with doc, fileNotice := .none }, es)

theorem save_roundtrip (s : Model) (sent : (saveFile s).2 ≠ []) :
    ∃ bytes, (saveFile s).2 = [.request s.nextReq (.writeFile s.doc.path bytes)] ∧
      Workbook.decode bytes = .ok s.book.current := by
  cases h : Workbook.encode s.book.current with
  | error => simp only [saveFile, h, ne_eq, not_true_eq_false] at sent
  | ok bytes =>
    simp only [saveFile, h, issue] at sent ⊢
    exact ⟨bytes, ((snapshot s).save_snapshot (fun _ => bytes) s.nextReq sent).2.2.2.2.2,
      Workbook.decode_encode _ _ h⟩

def finishRead (s : Model) (r : Reply) : Model :=
  let t := { s with reading := none, verified := false }
  match r with
  | .bytes bytes =>
    match Workbook.decode bytes with
    | .error _ => { t with fileNotice := .invalid }
    | .ok w =>
      if replaceable s then
        { nameSession := s.nameSession, generation := s.generation + 1, panel := s.panel, objectIndex := s.objectIndex
          barSerial := s.barSerial, inspector := s.inspector, gridlines := s.gridlines, largeRows := s.largeRows
          cache := calculate [] w, slots := ⟨s.nextSlot, w.sheets.map (·.id), w.nextId⟩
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

def Model.draft (s : Model) : Draft :=
  ⟨s.doc.revision, editor s, s.field.textString, s.field.marked, s.page.selection, s.editing, s.reuse⟩

def saveEnabled (s : Model) : Bool :=
  if !s.files.native then canSave s else
    s.files.idle && !s.editing && s.verified && (s.doc.dirty || s.files.lease.isNone)

def reopenEnabled (s : Model) : Bool :=
  if !s.files.native then canReopen s else
    s.files.idle && !s.editing && s.files.lease.isSome && (!s.doc.dirty || !s.verified) &&
      s.nextSlot + Workbook.maxPages ≤ 16777216

def saveAsEnabled (s : Model) : Bool := s.files.native && s.files.idle && !s.editing

def requestSave (s : Model) (copy : Bool) : Model × List Effect :=
  if s.files.native then
    ({ s with files := s.files.freeze copy none s.doc.revision s.book.current, fileNotice := .none }, [])
  else
    let (t, es) := saveFile s
    (t, .focus (editor s) :: es)

def requestRead (s : Model) : Model × List Effect :=
  if s.files.native then
    let l := s.files.lease.getD 0
    let job := if s.doc.dirty && !s.files.different then Document.Command.recheck l else .reread l
    ({ s with files := { s.files.enqueue job with message := "" }, verified := false, fileNotice := .none }, [])
  else
    let (t, es) := readFile s
    (t, .focus (editor s) :: es)

def committed (s : Model) (a : Workbook.Action) : Bool :=
  match a with
  | .select .. | .activate .. => false
  | .undo => !s.book.past.isEmpty
  | .redo => !s.book.future.isEmpty
  | _ => true

def refreshed (s : Model) (a : Workbook.Action) (r : Workbook.Result) :=
  match a with
  | .select .. | .activate .. | .resize .. | .freeze .. | .rename .. | .objects .. | .style .. | .move .. => s.cache
  | _ => if r.error.isSome then s.cache else calculate s.cache r.state.current

def perform (s : Model) (a : Workbook.Action) : Model :=
  let result := Workbook.update s.book a
  { s with
    generation := if result.error.isSome then s.generation else s.generation + 1
    tableName := if result.error.isSome then s.tableName else none
    book := result.state, cache := refreshed s a result, preview := none
    doc := if result.error.isNone && committed s a then s.doc.edit result.state.current else s.doc
    field := if result.error.isSome then s.field else readField result.state.current
    reuse := if result.error.isSome then s.reuse else none
    editing := result.error.isSome && s.editing
    naming := result.error.isSome && s.naming
    inCell := result.error.isSome && s.inCell
    inField := result.error.isSome && s.inField
    notice := match result.error, a with
      | some e, .pasteMixed _ => .rejectedPaste e
      | some e, _ => .invalidEdit e
      | none, .select .. | none, .activate .. => .ready
      | none, .pasteMixed _ => .pasted
      | none, .undo => .undone
      | none, .redo => .redone
      | none, _ => .updated }

/-- An unchanged control must leave Redo alone. Use only for writes, never
for history traversal or transient navigation. -/
def changeBook (s : Model) (a : Workbook.Action) : Model :=
  let t := perform s a
  if t.book.current == s.book.current && t.notice == .updated then s else t

/-- After the last draft Undo, another Undo may cross back into worksheet
history only when the unmarked committed value is restored. A divergent
draft never yields to committed Redo just because field redo is empty. -/
def canUndo (s : Model) : Bool :=
  !s.book.past.isEmpty && !s.naming && s.field.undoStack.isEmpty &&
    (!s.editing || (!s.field.redoStack.isEmpty && s.field.marked.isNone &&
      s.field.text == (readField s.book.current).text))

def canRedo (s : Model) : Bool :=
  !s.book.future.isEmpty && !s.naming && s.field.redoStack.isEmpty && !s.editing

/-- Only history can cross from field operations into workbook history. -/
def actionFor (s : Model) : TextOp → Option Workbook.Action
  | .undo => if !s.field.undoStack.isEmpty || s.book.past.isEmpty then none else some .undo
  | .redo => if !s.field.redoStack.isEmpty || s.book.future.isEmpty then none else some .redo
  | _ => none

/-- Field commands and menu presses must agree about committed history. -/
def admitCandidate (s : Model) : Workbook.Action → Bool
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
  let editing := s.naming || s.reuse.isSome || field.marked.isSome || field.text != (readField s.book.current).text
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

/-- Removing a formula prefix can turn an admissible source into an oversized label. -/
def checkDraftOp : TextOp → Bool
  | .insert .. | .setMarked .. | .paste .. | .cut | .deleteBackward | .deleteForward
  | .deleteWordBackward | .deleteWordForward => true
  | _ => false

def invalidDraft (s : Model) (op : TextOp) (field : Text.Field) : Bool :=
  let str := field.textString
  let limit := if s.naming then Workbook.maxNameBytes
    else if (Workbook.Cell.mk str {} false).isLabel then Workbook.maxLabelBytes else Workbook.maxSourceBytes
  (str.utf8ByteSize > limit || !(Workbook.singleLine str) ||
      match op with
      | .insert x | .setMarked x .. | .paste x => !Workbook.singleLine x
      | _ => false)

def editField (s : Model) (op : TextOp) : Model × List Effect :=
  let bytes := incomingBytes op
  if bytes > Workbook.maxSourceBytes then ({ s with notice := .tooLong }, []) else
  let (field, effects) := Text.Field.apply op s.field
  if checkDraftOp op && invalidDraft s op field then
    ({ s with notice := .tooLong }, [])
  else (afterEdit s op field, effects)

def input (s : Model) (op : TextOp) : Model × List Effect :=
  match actionFor s op with
  | some a => if admitCandidate s a then (perform s a, []) else (s, [])
  | none => editField s op

/-- Refusal preserves the entire state, including document revision, draft
composition, and both history stacks. It emits no effects. -/
theorem refused_candidate (s : Model) (op : TextOp) (a : Workbook.Action)
    (candidate : actionFor s op = some a) (blocked : admitCandidate s a = false) :
    input s op = (s, []) := by
  simp only [input, candidate, blocked, Bool.false_eq_true, ↓reduceIte]

def nameText (s : Model) : String :=
  match s.tableName with
  | some i => (s.page.objects[i]?.map Workbook.Artifact.name).getD ""
  | none => s.page.name

def nameWrite (s : Model) : Workbook.Action :=
  match s.tableName with
  | none => .rename s.page.id s.field.textString
  | some i => .objects (s.page.objects.modify i fun a =>
    match a.kind with
    | .table t => { a with kind := .table { t with name := s.field.textString } }
    | _ => a)

def sameValue (s : Model) : Bool :=
  s.field.textString == (if s.naming then nameText s else (s.page.get s.page.selection.origin).source)

def submit (s : Model) : Model :=
  if s.editing then
    if sameValue s then cancelDraft s else
    perform s (if s.naming then nameWrite s else .edit s.field.textString)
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


def clearCells (s : Model) := changeBook s .clear

def pasteGrid (s : Model) (text : String) : Model :=
  if text.isEmpty then s else perform s (.pasteMixed text)

def exportGrid (s : Model) (cut : Bool) : Model × List Effect :=
  (if cut then clearCells s else s, [.setClipboard s.page.copyTSV])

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
    else (clearCells s, [])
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

def metadata (s : Model) (a : Workbook.Action) : Model :=
  let t := changeBook s a
  { t with reuse := s.reuse, field := s.field, inCell := s.inCell, inField := s.inField, editing := s.editing,
           naming := s.naming, tableName := s.tableName }

def setWidth (s : Model) (k : Nat) (width : Option Nat) : Model :=
  if h : k < colCount then metadata s (.resize ⟨k, h⟩ width) else s

def boundedWidth (n : Int) := max Workbook.minWidth (min Workbook.maxWidth n.toNat)

def resizeColumn (s : Model) (k : Nat) (d : Drag) : Model :=
  let w := if d.dx == 0 then s.basis.2 else some (boundedWidth (s.basis.1 + d.dx))
  if d.released then setWidth { s with preview := none } k w
  else if h : k < colCount then { s with preview := some (⟨k,h⟩, w) } else s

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
    let sel := s.page.selection
    let p := arrow sel.focus key
    (perform s (.select (if extend then sel.anchor else p) p), [])
  | none => worksheetInput s op

def newRef : ControlRef := ⟨24, 0⟩
def tabRef (s : Model) (p : Workbook.Page) : ControlRef := ⟨35, s.slots.key p.id⟩
def tabPage (s : Model) (k : Nat) :=
  s.book.current.sheets.find? fun p => (tabRef s p).key == k

def freshName (s : Model) : String :=
  let candidates := (List.range (Workbook.maxPages + 1)).map fun i => "Sheet " ++ toString (i+1)
  (candidates.find? fun n => !s.book.current.sheets.any (·.nameKey == n.toLower)).getD "Sheet"

def roomForSheet (s : Model) :=
  s.book.current.sheets.length < Workbook.maxPages && s.nextSlot < 16777216 &&
    s.book.current.nextId < 4294967295

def sheetAction (s : Model) (a : Workbook.Action) : Model :=
  let t := submit s
  if t.editing then t else perform t a

def appendSheet (s : Model) (copy : Bool) : Model :=
  let t := submit s
  if t.editing then t else
  let name := freshName t
  perform t (if copy then .duplicate t.page.id name else .add name)

def activate (s : Model) (k : Nat) :=
  match tabPage s k with
  | none => s
  | some p => if p.id == s.book.current.activeId then s else sheetAction s (.activate p.id)

def renameStart (s : Model) : Model :=
  let t := submit s
  if t.editing then t else
    { t with field := { Text.Field.ofString t.page.name "Sheet name" with anchor := 0 },
             naming := true, tableName := none, inField := true, editing := true, inCell := false, notice := .ready }

def pageIndex (s : Model) := s.book.current.sheets.findIdx (·.id == s.page.id)
def sheetCommand (s : Model) (k : Nat) : Model :=
  match k with
  | 0 => renameStart s
  | 1 => appendSheet s true
  | 2 => sheetAction s (.remove s.page.id)
  | 3 => if pageIndex s == 0 then s else sheetAction s (.move s.page.id (pageIndex s - 1))
  | _ => sheetAction s (.move s.page.id (pageIndex s + 1))

def sheetEnabled (s : Model) (k : Nat) : Bool :=
  match k with
  | 0 => !s.naming
  | 1 => roomForSheet s
  | 2 => s.book.current.sheets.length > 1
  | 3 => pageIndex s > 0
  | 4 => pageIndex s + 1 < s.book.current.sheets.length
  | _ => false

def formats : List (String × Workbook.NumberFormat) :=
  [("General", .general), ("Integer", .integer), ("Decimal", .decimal),
   ("Currency", .currency), ("Percent", .percent)]

end Sheet.Desktop
