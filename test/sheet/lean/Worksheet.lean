module

public import Worksheet.View

@[expose] public section

namespace Sheet.Desktop
open Cairn Cairn.Claims

place ^1 window "Worksheet" where
  does "Shows the cells, their coordinates, the entry field and the selected range."

retire ^2 move "Select the paste origin" because "Replaced by ^16. Invalid input vetoes navigation."
retire ^3 move "Edit a number or paste a rectangle" because "Replaced by ^17. Grid paste accepts blank fields and editor paste edits text."

def picked (s t : Model) (a f : Pos) : Prop :=
  if (submit s).editing then t = submit s
  else
    let b := (submit s).book
    t.book = { b with current := b.current.replace { b.current.active with selection := ⟨a,f⟩ } }

theorem picked_range (s : Model) (a f : Pos) : picked s (selectRange s a f) a f := by
  simp only [picked, selectRange]
  split <;> rfl

theorem choose_selects (s : Model) (k : Nat) (twice : Bool) (p : Pos)
    (hp : position k = some p) : picked s (choose s k twice) p p := by
  simp only [choose, hp, selectRange, picked]
  split
  · next h => simp only [h, Bool.not_true, Bool.and_false, Bool.false_eq_true, ↓reduceIte]
  · split <;> rfl

move ^16 selectCell (s : Model) (k : Nat) "Select or edit cells" in ^1 where
  does "Click, double-click or drag from a cell."
  sees "A valid entry commits first. Invalid entries stay editable. A drag retains its starting corner."
  enabled := (position k).any (fun p => !inlineAt s p)
  on press
    emit := focusEditor (choose s k false)
    post t := ∀ p, position k = some p → picked s t p p
    sound := by intro s k _; exact choose_selects s k false
  on doublePress
    emit := focusEditor (choose s k true)
    post t := ∀ p, position k = some p → picked s t p p ∧ ((submit s).editing = false → t.inCell = true)
    sound := by
      intro s k _ p hp
      refine ⟨choose_selects s k true p hp, ?_⟩
      intro h
      simp only [emit, focusEditor, choose, hp, selectRange, h, Bool.false_eq_true, ↓reduceIte]
      rfl
  on drag (d : Drag)
    emit := focusEditor (rangeDrag s k d)
    post t := ∀ a i f, position k = some a → d.hit = some ⟨16, i⟩ → position i = some f → picked s t a f
    sound := by
      intro s k d _ a i f ha h hf
      simp only [emit, focusEditor, rangeDrag, ha, h, hf, Option.getD_some]
      exact picked_range s a f

/-- State the contract at the raw text boundary, including malformed and overflowing
rectangles. On success the inverse restores the entire grid and both selection corners. -/
def pasteResult (s t : Model) (text : String) : Prop :=
  if text.isEmpty then t = s else
  let result := Workbook.update s.book (.pasteMixed text)
  t.book = result.state ∧
    match result.error with
    | some e => t.book = s.book ∧ t.notice = .rejectedPaste e
    | none => (Workbook.update t.book .undo).state.current = s.book.current

theorem grid_paste (s : Model) (text : String) : pasteResult s (pasteGrid s text) text := by
  unfold pasteResult pasteGrid
  split
  · rfl
  · refine ⟨rfl, ?_⟩
    cases h : (Workbook.update s.book (.pasteMixed text)).error with
    | none => exact Workbook.undo_paste s.book text h
    | some e =>
      refine ⟨Workbook.rejected s.book _ e h, ?_⟩
      simp only [perform, h]

/-- Typing, composition and caret placement are always field operations.
Deletion, range motion and clipboard commands need the field to be active.
The separate history premise excludes worksheet Undo and Redo. -/
def textOperation (s : Model) : TextOp → Bool
  | .deleteBackward | .deleteForward | .moveLeft _ | .moveRight _ | .moveHome _ | .moveEnd _
  | .cut | .copy | .paste _ => s.inField
  | _ => true

def sameDocument (s t : Model) := t.book = s.book ∧ t.doc = s.doc

theorem input_only (s : Model) (op : TextOp) (field : actionFor s op = none) :
    sameDocument s (input s op).1 := by
  simp only [input, field, editField]
  split
  · exact ⟨rfl, rfl⟩
  · split <;> exact ⟨rfl, rfl⟩

theorem draft_preserves_document (s : Model) (op : TextOp)
    (text : textOperation s op = true) (field : actionFor s op = none) :
    sameDocument s (fieldInput s op).1 := by
  have kept := input_only s op field
  cases op <;> simp only [textOperation] at text <;>
    simp only [fieldInput, direction, worksheetInput, text, ↓reduceIte,
      Bool.not_true, Bool.false_eq_true]
  all_goals first
    | exact kept
    | split
      · exact ⟨rfl, rfl⟩
      · split
        · exact ⟨rfl, rfl⟩
        · exact kept

retire ^17 move "Edit in place or paste cells" because "Authored amounts, text and formulas replace the integer-only submit contract in ^25."

move ^25 enterValue (s : Model) (k : Nat) "Edit in place or paste cells" in ^1 where
  does "Type a value or formula in the cell or entry bar. Paste into the grid to write a rectangle."
  sees "A grid paste writes mixed cells in one step. Rejections retain the original values."
  enabled := !s.naming && (k == (editor s).key || (k == (mirrorBar s).key && s.inCell))
  on edit (op : TextOp)
    emit := followEditor s (fieldInput s op)
    post t := (s.inField = false → ∀ text, op = .paste text → pasteResult s t text) ∧
      (op = .paste "" → t = s)
    sound := by
      intro s k op _
      constructor
      · intro h text he
        subst op
        simp only [emit, followEditor, fieldInput, direction, worksheetInput, h, Bool.not_false, ↓reduceIte]
        split
        · next empty => simp only [pasteResult, empty, ↓reduceIte]
        · exact grid_paste s text
      · intro he; subst op; rfl
  on submit
    apply := submit s
    post t := s.editing = true → sameValue s = false → s.naming = false →
      t.book = (Workbook.update s.book (.edit s.field.textString)).state ∧
      ∀ e, (Workbook.update s.book (.edit s.field.textString)).error = some e →
        t.book = s.book ∧ t.field = s.field ∧ t.doc = s.doc
    sound := by
      intro s k _ editing same name
      simp only [apply, submit, editing, same, name, Bool.false_eq_true, ↓reduceIte]
      refine ⟨rfl, ?_⟩
      intro e h
      simp only [perform, h, Workbook.rejected s.book _ e h, Option.isSome_some, Option.isNone_some,
        Bool.false_and, Bool.false_eq_true, ↓reduceIte, and_self]
  on cancel
    apply := cancelDraft s
    post t := t.book = s.book ∧ t.editing = false
    sound := by intro s k _; exact ⟨rfl, rfl⟩

retire ^4 move "Undo a write" because "Replaced by ^14. A draft can own Undo even with committed history."
retire ^5 move "Redo a write" because "Replaced by ^15. Committed Redo must not discard a draft."

retire ^14 move "Undo a write" because "^31 uses durable workbook snapshots and preserves the page allocator."

move ^31 undoWrite (s : Model) (k : Nat) "Undo a write" in ^1 where
  does "Press Undo with an available worksheet change and no pending draft change."
  sees "The previous values and selection return. Redo can restore the whole sheet."
  enabled := canUndo s && k == (scopedRef s undoRef).key
  on press
    emit := focusEditor (perform s .undo)
    post t := t.book.current.toSnapshot :: t.book.past = s.book.past ∧ (Workbook.update t.book .redo).state = s.book
    sound := by
      intro s k h
      cases hp : s.book.past with
      | nil => simp only [enabled, canUndo, hp, List.isEmpty_nil, Bool.not_true, Bool.false_and, Bool.false_eq_true] at h
      | cons =>
        refine ⟨?_, Workbook.redo_undo s.book (by rw [hp]; exact List.cons_ne_nil _ _)⟩
        change (Workbook.update s.book .undo).state.current.toSnapshot :: (Workbook.update s.book .undo).state.past = _
        simp only [Workbook.update, Workbook.State.apply, Workbook.State.undo, hp]

retire ^15 move "Redo a write" because "^32 uses durable workbook snapshots and preserves the page allocator."

move ^32 redoWrite (s : Model) (k : Nat) "Redo a write" in ^1 where
  does "Press Redo with an available worksheet change and no draft."
  sees "The values and selection from the next snapshot return."
  enabled := canRedo s && k == (scopedRef s redoRef).key
  on press
    emit := focusEditor (perform s .redo)
    post t := t.book.current.toSnapshot :: t.book.future = s.book.future ∧ t.book.past = s.book.current.toSnapshot :: s.book.past
    sound := by
      intro s k h
      cases hf : s.book.future with
      | nil => simp only [enabled, canRedo, hf, List.isEmpty_nil, Bool.not_true, Bool.false_and, Bool.false_eq_true] at h
      | cons =>
        change (Workbook.update s.book .redo).state.current.toSnapshot :: (Workbook.update s.book .redo).state.future = _ ∧
          (Workbook.update s.book .redo).state.past = _
        simp only [Workbook.update, Workbook.State.apply, Workbook.State.redo, hf, and_self]

retire ^7 move "Save the worksheet" because "^29 uses durable workbook snapshots and preserves the page allocator."

retire ^29 move "Save the worksheet" because "^59 saves by lease or first destination, never by path."
retire ^8 move "Reopen the worksheet" because "^37 reserves fresh control identities on each import."
retire ^37 move "Reopen the worksheet" because "^61 rechecks or rereads the accepted reservation."

place ^9 menuBarPlace "Worksheet commands" in ^1 where
  does "File and Edit commands in the menu bar and window toolbar."

def draftOp (k : Nat) : TextOp := if k == 0 then .undo else .redo

def draftAvailable (s : Model) (k : Nat) : Bool :=
  if k == 0 then !s.field.undoStack.isEmpty else k == 1 && !s.field.redoStack.isEmpty

/-- With an available draft operation the committed-history gate is never
reached. Field.apply decides both the change and all of its effects. -/
theorem draft_path (s : Model) (k : Nat) (h : draftAvailable s k) :
    input s (draftOp k) =
      let (field, es) := Text.Field.apply (draftOp k) s.field
      (afterEdit s (draftOp k) field, es) := by
  simp only [draftAvailable, draftOp] at *
  split at h
  · rename_i hk
    simp only [hk, ↓reduceIte, input, actionFor, h, Bool.true_or, editField, incomingBytes, Workbook.maxSourceBytes, Nat.not_lt_zero, Bool.false_eq_true, checkDraftOp, Bool.false_and]
  · rename_i hk
    simp only [Bool.and_eq_true] at h
    simp only [hk, Bool.false_eq_true, ↓reduceIte, input, actionFor, h.2, Bool.true_or, editField, incomingBytes, Workbook.maxSourceBytes, Nat.not_lt_zero, Bool.false_eq_true, checkDraftOp, Bool.false_and]

theorem draft_field_effects (s : Model) (k : Nat) (h : draftAvailable s k) :
    ((input s (draftOp k)).1.field, (input s (draftOp k)).2) =
      Text.Field.apply (draftOp k) s.field := by
  rw [draft_path s k h]
  cases Text.Field.apply (draftOp k) s.field
  rfl

theorem draft_only (s : Model) (k : Nat) (h : draftAvailable s k) :
    (input s (draftOp k)).1.book = s.book := by
  rw [draft_path s k h]
  rfl

retire ^10 move "Undo or redo in the entry field" because "Replaced by ^23 for the shared cell and bar draft."

retire ^23 move "Undo or redo the shared draft" because "^38 guards the full editor context."

move ^38 draftHistory (s : Model) (k : Nat) "Undo or redo the shared draft" in ^9 where
  does "Choose Undo or Redo when the field has an entry in that direction."
  sees "Only the draft changes. The worksheet and its history stay intact."
  enabled := k / 256 == s.slot && draftAvailable s (k % 256)
  on press
    emit := let (t, es) := input s (draftOp (k % 256)); (t, .focus (editor s) :: es)
    post t := t = (input s (draftOp (k % 256))).1 ∧ t.book = s.book
    sound := by intro s k h; exact ⟨rfl, draft_only s _ (Bool.and_eq_true _ _ |>.mp h).2⟩

move ^11 toggleInspector (s : Model) "Show or hide the inspector" in ^9 where
  does "Toggle the inspector from View or the window toolbar."
  sees "Only the inspector visibility changes. The entry field receives focus."
  on press
    emit := ({ s with inspector := !s.inspector }, [.focus (editor s)])
    post t := t = { s with inspector := !s.inspector }
    sound := by intro s; rfl

move ^12 toggleGridlines (s : Model) "Show or hide gridlines" in ^1 where
  does "Toggle Gridlines in the inspector."
  sees "Only the gridline setting changes. Space keeps keyboard focus on the checkbox."
  enabled := s.inspector
  on press
    apply := { s with gridlines := !s.gridlines }
    post t := t = { s with gridlines := !s.gridlines }
    sound := by intro s _; rfl
  on doublePress
    apply := { s with gridlines := !s.gridlines }
    post t := t = { s with gridlines := !s.gridlines }
    sound := by intro s _; rfl

def canClear (s : Model) : Bool :=
  !s.editing && (summary s).count != 0

-- The live no-op guard compares whole books. Check its equality semantics,
-- including every nested source, style, selection and metadata field.
deriving instance ReflBEq for Pos, Selection, Workbook.Align, Workbook.Fill, Workbook.NumberFormat,
  Workbook.Style, Workbook.Cell, Workbook.Table, Workbook.Chart, Workbook.ObjectKind, Workbook.Artifact,
  Workbook.Page, Workbook.Snapshot, Workbook.Book
deriving instance LawfulBEq for Pos, Selection, Workbook.Align, Workbook.Fill, Workbook.NumberFormat,
  Workbook.Style, Workbook.Cell, Workbook.Table, Workbook.Chart, Workbook.ObjectKind, Workbook.Artifact,
  Workbook.Page, Workbook.Snapshot, Workbook.Book

/-- The only allowed write is replacement of this exact page, including
history eviction, clearing Redo and advancing the document. A failed check
or an equal candidate leaves both stacks and the document alone. -/
def checkedWrite (s t : Model) (page : Workbook.Page) : Prop :=
  let b := s.book.current.replace page
  match b.check with
  | .error _ => sameDocument s t
  | .ok _ =>
    if b = s.book.current then sameDocument s t else
      t.book = ⟨b, s.book.current.toSnapshot :: s.book.past.take (historyLimit - 1), []⟩ ∧
      t.doc = s.doc.edit b ∧ (Workbook.update t.book .undo).state.current = s.book.current

theorem change_exact (s : Model) (a : Workbook.Action) (page : Workbook.Page)
    (write : s.book.apply a = s.book.commit (.ok (s.book.current.replace page)))
    (commit : committed s a = true)
    (updated : (Workbook.update s.book a).error = none → (perform s a).notice = .updated) :
    checkedWrite s (changeBook s a) page := by
  cases hc : (s.book.current.replace page).check with
  | error e =>
    have step : Workbook.update s.book a = ⟨s.book, some e⟩ := by
      simp only [Workbook.update, write, Workbook.State.commit, hc]
    simp only [checkedWrite, hc, changeBook]
    split
    · exact ⟨rfl, rfl⟩
    · simp only [sameDocument, perform, step, Option.isNone_some, Bool.false_and,
        Bool.false_eq_true, ↓reduceIte, and_self]
  | ok u =>
    have step : Workbook.update s.book a = ⟨⟨s.book.current.replace page,
        s.book.current.toSnapshot :: s.book.past.take (historyLimit - 1), []⟩, none⟩ := by
      simp only [Workbook.update, write, Workbook.State.commit, hc]
    have notice := updated (by rw [step])
    have current : (perform s a).book.current = s.book.current.replace page := by
      simp only [perform, step]
    simp only [checkedWrite, hc, changeBook, current, notice,
      show (Notice.updated == Notice.updated) = true from rfl, Bool.and_true, beq_iff_eq]
    split
    · exact ⟨rfl,rfl⟩
    · simp only [perform, step, commit, Option.isNone_none, Bool.and_self, ↓reduceIte]
      exact ⟨trivial, trivial, rfl⟩

def metadataWrite (s t : Model) (page : Workbook.Page) : Prop :=
  t.field = s.field ∧ t.editing = s.editing ∧ t.inCell = s.inCell ∧ t.inField = s.inField ∧
    t.naming = s.naming ∧ checkedWrite s t page

theorem metadata_exact (s : Model) (a : Workbook.Action) (page : Workbook.Page)
    (write : s.book.apply a = s.book.commit (.ok (s.book.current.replace page)))
    (commit : committed s a = true)
    (updated : (Workbook.update s.book a).error = none → (perform s a).notice = .updated) :
    metadataWrite s (metadata s a) page :=
  ⟨rfl, rfl, rfl, rfl, rfl, change_exact s a page write commit updated⟩

theorem metadata_target (s : Model) (a : Workbook.Action) :
    (metadata s a).tableName = s.tableName ∧ (metadata s a).nameSession = s.nameSession := by
  refine ⟨rfl, ?_⟩
  simp only [metadata, changeBook]
  split <;> rfl

def widthWrite (s t : Model) (c : Fin colCount) (w : Option Nat) : Prop :=
  metadataWrite s t { s.page with widths := s.page.widths.set c.val w }

theorem width_exact (s : Model) (c : Fin colCount) (w : Option Nat) :
    widthWrite s (setWidth s c.val w) c w := by
  simp only [setWidth, c.isLt, ↓reduceDIte, widthWrite]
  apply metadata_exact _ _ _ rfl rfl
  intro h; simp only [perform, h]

theorem freeze_exact (s : Model) (rows : Nat) :
    metadataWrite s (metadata s (.freeze rows)) { s.page with frozenRows := rows } := by
  apply metadata_exact _ _ _ rfl rfl
  intro h; simp only [perform, h]

retire ^13 move "Clear contents" because "^30 uses durable workbook snapshots and preserves the page allocator."

move ^30 clearContents (s : Model) (k : Nat) "Clear contents" in ^9 where
  does "Choose Clear Contents in Edit with a nonempty selection and no draft."
  sees "Selected cells become blank. The range stays selected and Undo restores its values."
  enabled := canClear s && k == (scopedRef s clearRef).key
  on press
    emit := (clearCells s, [.focus (editor s)])
    post t := checkedWrite s t (s.page.mapSelected fun c => { c with source := "", legacyLabel := false })
    sound := by
      intro s k _
      apply change_exact s .clear _ rfl rfl
      intro h; simp only [perform, h]

theorem fill_exact (s : Model) (f : Workbook.SeriesFill) :
    checkedWrite s (changeBook s (.fill f)) (s.page.fill f) := by
  apply change_exact s (.fill f) _ rfl rfl
  intro h; simp only [perform, h]

move ^62 fillSeries (s : Model) (k : Nat) "Extend a numeric series" in ^1 where
  does "Drag the corner of an evenly spaced row or column of numbers."
  sees "Preview leaves the workbook alone. Release writes the extension in one undoable step."
  enabled := k == (seriesRef s).key && (series? s).isSome
  on drag (d : Drag)
    emit := focusEditor (dragSeries s d)
    post t := if !d.released then t = { s with fillTo := fillEndpoint s d } else
      t.fillTo = none ∧
      match releasedFill s d with
      | none => sameDocument s t
      | some f => checkedWrite s t (s.page.fill f)
    sound := by
      intro s k d _
      simp only [post, emit, focusEditor, dragSeries]
      split
      · rfl
      · cases releasedFill s d with
        | none => exact ⟨rfl, rfl, rfl⟩
        | some f =>
          constructor
          · unfold changeBook; dsimp only; split <;> rfl
          · exact fill_exact { s with fillTo := none } f

retire ^18 move "Resize a column" because "^26 uses durable workbook snapshots and preserves the page allocator."

retire ^26 move "Resize a column" because "^43 suspends this metadata write while reviewing a formula destination."

move ^43 resize (s : Model) (k : Nat) "Resize a column" in ^1 where
  does "Drag a column divider or double-click to restore automatic width."
  sees "The same column follows the total displacement within the width limits."
  enabled := k < colCount && s.reuse.isNone
  on doublePress
    apply := setWidth s k none
    post t := ∀ h : k < colCount, widthWrite s t ⟨k, h⟩ none
    sound := by intro s k _ h; exact width_exact s ⟨k,h⟩ none
  on drag (d : Drag)
    apply := resizeColumn s k d
    post t := ∀ h : k < colCount,
      let w := if d.dx = 0 then s.basis.2 else some (max 40 (min 640 ((s.basis.1 : Int) + d.dx).toNat))
      if d.released then t.preview = none ∧ widthWrite s t ⟨k,h⟩ w
      else t = { s with preview := some (⟨k,h⟩, w) }
    sound := by
      intro s k d _ h
      simp only [apply, resizeColumn, beq_iff_eq, boundedWidth, Workbook.minWidth, Workbook.maxWidth]
      split
      · constructor
        · simp only [setWidth, h, ↓reduceDIte, metadata, changeBook]
          split <;> split <;> rfl
        · exact width_exact { s with preview := none } ⟨k,h⟩ _
      · rfl

retire ^19 move "Freeze or unfreeze the first row" because "^27 uses durable workbook snapshots and preserves the page allocator."

retire ^27 move "Freeze or unfreeze the first row" because "^44 suspends this metadata write while reviewing a formula destination."

move ^44 freeze (s : Model) (k : Nat) "Freeze or unfreeze the first row" in ^9 where
  does "Toggle the first row in Table or in the inspector."
  sees "Row 1 stays above the scrolling body while frozen. Edits and selection survive."
  enabled := k / 256 == s.slot && (k % 256 == 0 || (k % 256 == 1 && s.inspector)) && s.reuse.isNone
  on press
    apply := metadata s (.freeze (if s.frozenRows == 0 then 1 else 0))
    post t := metadataWrite s t { s.page with frozenRows := if s.page.frozenRows == 0 then 1 else 0 }
    sound := by intro s k _; exact freeze_exact s _
  on doublePress
    apply := metadata s (.freeze (if s.frozenRows == 0 then 1 else 0))
    post t := metadataWrite s t { s.page with frozenRows := if s.page.frozenRows == 0 then 1 else 0 }
    sound := by intro s k _; exact freeze_exact s _

move ^20 selectHeader (s : Model) (k : Nat) "Select rows or columns" in ^1 where
  does "Press a coordinate or drag along the headers."
  sees "Select complete rows or columns, bounded by the sheet."
  enabled := k < colCount + rowCount
  on press
    emit := focusEditor (chooseHeader s k none)
    post t := ∀ sel, headerSelection k none = some sel → picked s t sel.anchor sel.focus
    sound := by
      intro s k _ sel h
      simp only [emit, focusEditor, chooseHeader, Option.bind_none, h]
      exact picked_range _ _ _
  on drag (d : Drag)
    emit := focusEditor (chooseHeader s k d.hit)
    post t := ∀ i p sel, d.hit = some ⟨16, i⟩ → position i = some p →
      headerSelection k (some p) = some sel → picked s t sel.anchor sel.focus
    sound := by
      intro s k d _ i p sel h hp hs
      simp only [emit, focusEditor, chooseHeader, h, Option.bind_some, BEq.rfl, ↓reduceIte, hp, hs]
      exact picked_range _ _ _

move ^21 rowSize (s : Model) "Toggle large rows" in ^9 where
  does "Choose Large Rows in View for more line spacing."
  sees "Switch between regular and large rows without changing the sheet."
  on press
    apply := { s with largeRows := !s.largeRows }
    post t := t.largeRows = !s.largeRows ∧ t.book = s.book
    sound := by intro s; exact ⟨rfl, rfl⟩

def sizeCommand (s : Model) (k : Nat) : Model :=
  setWidth s s.page.selection.focus.col.val
    (if k == 0 then none else some (boundedWidth ((s.basis.1 : Int) + if k == 1 then -12 else 12)))

retire ^22 move "Adjust the focused column" because "^28 uses durable workbook snapshots and preserves the page allocator."

retire ^28 move "Adjust the focused column" because "^45 suspends this metadata write while reviewing a formula destination."

move ^45 sizeSelected (s : Model) (k : Nat) "Adjust the focused column" in ^9 where
  does "Choose a width command in Table."
  sees "Only the focused column can change width. Undo restores the previous width."
  enabled := k / 256 == s.slot && k % 256 < 3 && s.reuse.isNone
  on press
    apply := sizeCommand s (k % 256)
    post t := widthWrite s t s.page.selection.focus.col
      (if k % 256 = 0 then none else
        some (max 40 (min 640 ((s.basis.1 : Int) + if k % 256 = 1 then -12 else 12).toNat)))
    sound := by
      intro s k _
      simp only [apply, sizeCommand, beq_iff_eq]
      exact width_exact _ _ _

theorem add_active (b : Workbook.State) (name : String)
    (ok : (Workbook.update b (.add name)).error = none) :
    (Workbook.update b (.add name)).state.current.activeId = b.current.nextId := by
  simp only [Workbook.update, Workbook.State.apply, Workbook.State.commit] at *
  split at ok <;> simp only [*] at * <;> first | contradiction | rfl | grind only [Workbook.Book.append]

move ^24 newSheet (s : Model) (k : Nat) "New Sheet" in ^9 where
  does "Add a blank sheet from Insert, the toolbar or the plus button."
  sees "A fresh sheet becomes active after any valid draft commits."
  enabled := roomForSheet s && k == (scopedRef s newRef).key
  on press
    emit := focusEditor (appendSheet s false)
    post t := let u := submit s
              if u.editing then t = u else
              (Workbook.update u.book (.add (freshName u))).error = none →
                t.book.current.activeId = u.book.current.nextId
    sound := by
      intro s k _
      simp only [post, emit, focusEditor, appendSheet, Bool.false_eq_true, ↓reduceIte]
      split
      · rfl
      · exact add_active _ _

move ^33 manageSheet (s : Model) (k : Nat) "Manage active sheet" in ^9 where
  does "Rename, duplicate, delete or move this sheet."
  sees "The action targets the active sheet by identity. Undo restores the previous snapshot."
  enabled := k / 256 == s.slot && sheetEnabled s (k % 256)
  on press
    emit := focusEditor (sheetCommand s (k % 256))
    post t := k % 256 = 2 → (submit s).editing = false →
      (Workbook.update (submit s).book (.remove s.page.id)).error = none →
      (Workbook.update t.book .undo).state.current.toSnapshot = (submit s).book.current.toSnapshot
    sound := by
      intro s k _ del ready ok
      simp only [emit, focusEditor, del, sheetCommand, sheetAction, ready, Bool.false_eq_true, ↓reduceIte]
      exact Workbook.undo_write (submit s).book (.remove s.page.id)
        ((submit s).book.current.remove s.page.id) rfl ok

retire ^34 move "Edit sheet name" because "^56 distinguishes the sheet editor from a table name draft."

move ^56 nameSheet (s : Model) (k : Nat) "Edit sheet name" in ^1 where
  does "Type a name in the entry bar, then press Return or Escape."
  sees "Invalid names stay editable. Typing does not change the workbook."
  enabled := s.naming && s.tableName.isNone && k == (editor s).key
  on edit (op : TextOp)
    emit := editField s op
    post t := sameDocument s t
    sound := by
      intro s k op _
      unfold emit editField
      dsimp only
      split
      · exact ⟨rfl,rfl⟩
      · split <;> exact ⟨rfl,rfl⟩
  on submit
    emit := focusEditor (submit s)
    post t := t = submit s
    sound := by intro s k _; rfl
  on cancel
    emit := focusEditor (cancelDraft s)
    post t := t.book = s.book ∧ t.editing = false
    sound := by intro s k _; exact ⟨rfl,rfl⟩

move ^35 switchSheet (s : Model) (k : Nat) "Switch sheets" in ^1 where
  does "Select a named tab or double-click to rename."
  sees "Switching after a valid entry preserves each sheet's selection."
  enabled := (tabPage s k).isSome
  on press
    emit := focusEditor (activate s k)
    post t := ∀ p, tabPage s k = some p → (p.id == s.book.current.activeId) = false →
      (submit s).editing = false → ((submit s).book.current.find? p.id).isSome = true →
      t.book = { (submit s).book with current.activeId := p.id }
    sound := by
      intro s k _ p page other ready found
      simp only [emit, focusEditor, activate, page, other, sheetAction, ready, perform,
        Workbook.update, Workbook.State.apply, found, Bool.false_eq_true, ↓reduceIte]
  on doublePress
    emit := focusEditor (renameStart (activate s k))
    post t := t = renameStart (activate s k)
    sound := by intro s k _; rfl

retire ^36 move "Format selected cells" because "^42 suspends this metadata write while reviewing a formula destination."

retire ^42 move "Format selected cells" because "^50 binds style patches to the current selection and panel."

def navigated (s t : Model) :=
  t.doc = s.doc ∧ (t.book = s.book ∨ ∃ a b, t.book = (Workbook.update s.book (.select a b)).state)

theorem begin_safe (s : Model) : navigated s (beginFormula s) := by
  unfold beginFormula
  split
  · exact ⟨rfl,.inl rfl⟩
  · dsimp only; split
    · split
      · exact ⟨rfl,.inl rfl⟩
      · rename_i p _
        exact ⟨rfl,.inr ⟨p,p,rfl⟩⟩
    · unfold editField; dsimp only
      split
      · exact ⟨rfl,.inl rfl⟩
      · split <;> exact ⟨rfl,.inl rfl⟩

move ^39 insertFormula (s : Model) (k : Nat) "Insert Formula" in ^9 where
  does "Open the function picker from Insert or the toolbar."
  sees "Preview a formula without writing any cell or changing history."
  enabled := canFormula s && k == (formulaRef s).key
  on press
    emit := focusEditor (beginFormula s)
    post t := navigated s t
    sound := by intro s k _; exact begin_safe s

theorem choice_safe (s : Model) (key : Nat) :
    sameDocument s (acceptChoice s key) ∧
    ∀ item, choice? s key = some item → invalidDraft s (.paste "") (completed s item) = false →
      (acceptChoice s key).field = completed s item := by
  constructor
  · unfold acceptChoice
    split
    · exact ⟨rfl,rfl⟩
    · dsimp only; split <;> exact ⟨rfl,rfl⟩
  · intro item found fits
    simp only [acceptChoice, found, fits, Bool.false_eq_true, ↓reduceIte]
    rfl

move ^40 completeFunction (s : Model) (k : Nat) "Complete a function" in ^1 where
  does "Choose a suggestion at the caret."
  sees "Replace the proposed span in the draft only."
  enabled := (choice? s k).isSome
  on press
    emit := focusEditor (acceptChoice s k)
    post t := sameDocument s t ∧ ∀ item, choice? s k = some item →
      invalidDraft s (.paste "") (completed s item) = false → t.field = completed s item
    sound := by intro s k _; exact choice_safe s k

move ^41 finishFormula (s : Model) (k : Nat) "Apply or cancel a formula" in ^1 where
  does "Finish the current formula entry."
  sees "Apply submits the shared draft. Cancel restores the original input selection."
  enabled := k / 8 == s.barSerial && ((k % 8 == 0 && mayCancel s) || (k % 8 == 1 && mayApply s))
  on press
    emit := focusEditor (closeBar s (k % 8 == 1))
    post t := if k % 8 == 1 then t = submit s else
      t.doc = s.doc ∧ t.book = match s.reuse with
        | none => s.book
        | some sel => (Workbook.update s.book (.select sel.anchor sel.focus)).state
    sound := by
      intro s k _
      simp only [post, emit, focusEditor, closeBar]
      split
      · rfl
      · cases s.reuse <;> exact ⟨rfl,rfl⟩

def objectWrite (s t : Model) (items : List Workbook.Artifact) :=
  metadataWrite s t { s.page with objects := items }

theorem objects_exact (s : Model) (items : List Workbook.Artifact) :
    objectWrite s (metadata s (.objects items)) items := by
  apply metadata_exact _ _ _ rfl rfl
  intro h; simp only [perform, h]

def insertKey (s : Model) (k : Nat) (chart : Bool) :=
  currentKey s k && k % 256 == 0 && canInsert s chart

move ^46 insertTable (s : Model) (k : Nat) "Insert Table" in ^9 where
  does "Choose Table with a committed selection."
  sees "Keep every cell and add an editable table over the selected rectangle."
  enabled := insertKey s k false
  on press
    emit := focusEditor (insertObject s false)
    post t := objectWrite s t (inserted s false) ∧ t.inspector = true ∧ t.objectIndex = s.page.objects.length
    sound := by intro s k _; exact ⟨objects_exact s _,rfl,rfl⟩

move ^47 insertChart (s : Model) (k : Nat) "Insert Chart" in ^9 where
  does "Choose Chart with a committed selection."
  sees "Show a live series from the selected cells without writing into them."
  enabled := insertKey s k true
  on press
    emit := focusEditor (insertObject s true)
    post t := objectWrite s t (inserted s true) ∧ t.inspector = true ∧ t.objectIndex = s.page.objects.length
    sound := by intro s k _; exact ⟨objects_exact s _,rfl,rfl⟩

move ^48 openFormat (s : Model) "Format" in ^9 where
  does "Choose Format from the toolbar or menu."
  sees "Show cell styles for this selection or return to its summary."
  on press
    emit := focusEditor (inspect s (if s.inspector && s.visiblePanel == .format then 0 else 1))
    post t := sameDocument s t ∧ t.field = s.field ∧ t.inspector = true
    sound := by intro s; exact ⟨⟨rfl,rfl⟩,rfl,rfl⟩

move ^49 panelChoice (s : Model) (k : Nat) "Browse the inspector" in ^1 where
  does "Choose a panel or browse the objects on this sheet."
  sees "The selected view changes without changing the workbook or entry."
  enabled := s.inspector && currentKey s k && (k % 256 < 2 ||
    (k % 256 == 2 && !s.page.objects.isEmpty) || (k % 256 < 5 && s.visiblePanel == .objects && s.page.objects.length > 1))
  on press
    emit := focusEditor (inspect s (k % 256))
    post t := t = inspect s (k % 256) ∧ sameDocument s t ∧ t.field = s.field
    sound := by intro s k _; exact ⟨rfl,⟨rfl,rfl⟩,rfl⟩

move ^50 cellStyle (s : Model) (k : Nat) "Style the selected range" in ^1 where
  does "Choose a number format, alignment, emphasis or fill for the current selection."
  sees "Apply just the chosen style fields to the range. Undo restores each original style."
  enabled := currentKey s k && canStyle s (k % 256)
  on press
    emit := focusEditor (metadata s (.style (patch s (k % 256))))
    post t := metadataWrite s t (s.page.mapSelected fun c => { c with style := c.style.apply (patch s (k % 256)) })
    sound := by
      intro s k _
      apply metadata_exact _ _ _ rfl rfl
      intro h; simp only [perform, h]

move ^51 changeObject (s : Model) (k : Nat) "Edit or remove an object" in ^1 where
  does "Change table options, choose a chart series or type, or remove the selected object."
  sees "Only the current descriptor changes. Source cells and independent styles survive."
  enabled := currentKey s k && canModify s (k % 256)
  on press
    emit := focusEditor (metadata s (.objects (modified s (k % 256))))
    post t := objectWrite s t (modified s (k % 256))
    sound := by intro s k _; exact objects_exact s _

move ^52 selectSource (s : Model) (k : Nat) "Select object source" in ^1 where
  does "Press the range in an object's inspector."
  sees "Select its original rectangle without adding history."
  enabled := currentKey s k && k % 256 == 0 && objectPanel s
  on press
    emit := focusEditor (perform s (.select (objectArea s).anchor (objectArea s).focus))
    post t := t.book = { s.book with current := s.book.current.replace { s.page with selection := objectArea s } }
    sound := by intro s k _; rfl

move ^53 startTableName (s : Model) (k : Nat) "Name a table" in ^1 where
  does "Choose Rename on the selected table."
  sees "Open its name for editing in a separate draft."
  enabled := currentKey s k && k % 256 == 0 && canName s
  on press
    emit := focusEditor (beginName s)
    post t := sameDocument s t ∧ t.tableName = some s.index ∧ t.nameSession = s.nameSession + 1
    sound := by intro s k _; exact ⟨⟨rfl,rfl⟩,rfl,rfl⟩

move ^54 tableEditor (s : Model) (k : Nat) "Edit table name" in ^1 where
  does "Enter a name, clear the name or cancel."
  sees "Return submits the targeted table name only. Invalid names stay editable."
  enabled := s.naming && s.tableName.isSome && k == s.nameSession
  on edit (op : TextOp)
    emit := editField s op
    post t := sameDocument s t ∧ t.tableName = s.tableName
    sound := by
      intro s k op _
      unfold emit editField
      dsimp only
      split
      · exact ⟨⟨rfl,rfl⟩,rfl⟩
      · split <;> exact ⟨⟨rfl,rfl⟩,rfl⟩
  on submit
    emit := focusEditor (submit s)
    post t := s.editing = true → sameValue s = false → s.naming = true →
      t.book = (Workbook.update s.book (nameWrite s)).state
    sound := by
      intro s k _ he hv hn
      simp only [emit, focusEditor, submit, he, hv, hn, Bool.false_eq_true, ↓reduceIte, perform]
  on cancel
    emit := focusEditor (cancelDraft s)
    post t := sameDocument s t ∧ t.tableName = none
    sound := by intro s k _; exact ⟨⟨rfl,rfl⟩,rfl⟩

move ^55 copyAmount (s : Model) (k : Nat) "Select and copy full amount" in ^1 where
  does "Select an overflowing amount, then choose Copy."
  sees "Copy the exact committed amount, independently of rounding, without changing the document or draft."
  enabled := currentKey s k && (amountFor s (k % 256)).isSome
  on press
    emit := (s, [.focus ⟨55,k⟩])
    post t := t = s
    sound := by intro s k _; rfl
  on edit (op : TextOp)
    emit := (s, if op == .copy then
      ((amountFor s (k % 256)).map fun n => Effect.setClipboard (exactAmount n)).toList else [])
    post t := t = s
    sound := by intro s k op _; rfl

move ^57 newDocument (s : Model) (k : Nat) "New document" in ^9 where
  does "Choose New to create a separate workbook."
  sees "The current document and entry remain here."
  enabled := s.files.native && s.files.available && k == 0
  on press
    emit := ({ s with files := s.files.enqueue .new }, [])
    post t := t.book = s.book ∧ t.field = s.field ∧ t.files = s.files.enqueue .new
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩

move ^58 openDocument (s : Model) (k : Nat) "Open document" in ^9 where
  does "Choose Open to pick another workbook."
  sees "The current document and entry remain here while the other file is validated."
  enabled := s.files.native && s.files.available && k == 0
  on press
    emit := ({ s with files := s.files.enqueue .open }, [])
    post t := t.book = s.book ∧ t.field = s.field ∧ t.files = s.files.enqueue .open
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩

def captured (s t : Model) (copy : Bool) : Prop :=
  t.book = s.book ∧ (s.files.native = true →
    t.files = s.files.freeze copy none s.doc.revision s.book.current ∧
    ∀ bytes, Workbook.encode s.book.current = .ok bytes →
      t.files.saving = some ⟨s.doc.revision, bytes, none, none, false⟩ ∧ Workbook.decode bytes = .ok s.book.current ∧
      (s.files.idle → s.files.issuedOnce t.files (s.files.saveCommand copy none bytes)))

theorem capture_save (s : Model) (copy : Bool) : captured s (requestSave s copy).1 copy := by
  unfold captured requestSave
  split
  · exact ⟨rfl, fun _ => ⟨rfl, fun b => Files.freeze_snapshot _ _ _ _ _ b⟩⟩
  · rename_i h
    refine ⟨?_, fun hn => (h hn).elim⟩
    change (saveFile s).1.book = _
    unfold saveFile
    split <;> rfl

move ^59 saveWorksheet (s : Model) (k : Nat) "Save workbook" in ^9 where
  does "Save committed edits to this document, choosing a location on first save."
  sees "The snapshot includes this revision and selection. Later edits remain live."
  enabled := saveEnabled s && k == (scopedRef s saveRef).key
  on press
    emit := requestSave s false
    post t := captured s t false
    sound := by intro s k _; exact capture_save s false

move ^60 saveAs (s : Model) (k : Nat) "Save As" in ^9 where
  does "Choose another location even when the workbook is clean."
  sees "The old binding remains until promotion."
  enabled := saveAsEnabled s && k == (scopedRef s ⟨60,0⟩).key
  on press
    emit := requestSave s true
    post t := captured s t true ∧ t.files.binding = s.files.binding
    sound := by
      intro s k ok
      refine ⟨capture_save s true, ?_⟩
      simp only [enabled, saveAsEnabled, Bool.and_eq_true] at ok
      simp only [emit, requestSave, ok.1.1.1, ↓reduceIte]
      unfold Files.freeze; split
      · rfl
      · unfold Files.enqueue; by_cases h : s.files.next ≥ 2^64 <;> simp only [h, ↓reduceIte]

move ^61 reopenWorksheet (s : Model) (k : Nat) "Reopen workbook" in ^9 where
  does "Reopen a clean document or recheck the original file while keeping edits."
  sees "Keep the workbook and field until a matching reply."
  enabled := reopenEnabled s && k == (scopedRef s reopenRef).key
  on press
    emit := requestRead s
    post t := t.book = s.book ∧ t.field = s.field ∧
      (s.files.native = true → t.verified = false ∧ ∃ l, s.files.lease = some l ∧
        s.files.issuedOnce t.files (if s.doc.dirty && !s.files.different then .recheck l else .reread l))
    sound := by
      intro s k ok
      unfold post emit requestRead
      cases hn : s.files.native
      · exact ⟨rfl, rfl, fun h => by contradiction⟩
      · simp only [enabled, reopenEnabled, hn, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          Bool.and_eq_true, Option.isSome_iff_exists] at ok
        obtain ⟨l, hl⟩ := ok.1.1.1.2
        refine ⟨rfl, rfl, fun _ => ⟨rfl, l, hl, ?_⟩⟩
        simp only [hl, Option.getD_some, ↓reduceIte]
        exact s.files.enqueue_exact _ ok.1.1.1.1.1

def machine : Machine Model := { init := initial, moves := moves%, receive }

def bounded (s : Model) : Prop :=
  s.book.past.length + s.book.future.length ≤ historyLimit

theorem perform_bound {s : Model} (a : Workbook.Action) (h : bounded s) :
    bounded (perform s a) := Workbook.history_bounded s.book a h

theorem input_bound (s : Model) (op : TextOp) (h : bounded s) :
    bounded (input s op).1 := by
  unfold input
  split
  · split
    · exact perform_bound _ h
    · exact h
  · unfold editField; dsimp only; split
    · exact h
    · split <;> exact h

theorem change_bound {s : Model} (a : Workbook.Action) (h : bounded s) :
    bounded (changeBook s a) := by
  unfold changeBook; dsimp only; split
  · exact h
  · exact perform_bound _ h

theorem field_bound (s : Model) (op : TextOp) (h : bounded s) :
    bounded (worksheetInput s op).1 := by
  unfold worksheetInput
  split
  · split
    · exact h
    · split
      · unfold pasteGrid; split
        · exact h
        · exact perform_bound _ h
      · split
        · exact h
        · exact input_bound _ _ h
  all_goals
    first
    | exact input_bound _ _ h
    | split
      · exact input_bound _ _ h
      · first
        | unfold exportGrid; dsimp only; split
          · exact change_bound .clear h
          · exact h
        | exact change_bound .clear h

theorem submit_bound (s : Model) (h : bounded s) : bounded (submit s) := by
  unfold submit
  split
  · split
    · exact h
    · exact perform_bound _ h
  · split <;> exact h

theorem range_bound (s : Model) (a f : Pos) (h : bounded s) :
    bounded (selectRange s a f) := by
  simp only [selectRange]
  split
  · exact submit_bound s h
  · exact perform_bound _ (submit_bound s h)

theorem choose_bound (s : Model) (k : Nat) (twice : Bool) (h : bounded s) :
    bounded (choose s k twice) := by
  unfold choose
  split
  · exact h
  · dsimp only; split <;> exact range_bound _ _ _ h

theorem header_bound (s : Model) (k : Nat) (hit : Option ControlRef) (h : bounded s) :
    bounded (chooseHeader s k hit) := by
  simp only [chooseHeader]
  split
  · exact range_bound _ _ _ h
  · exact h

theorem receive_bound (s : Model) (m : Msg) (h : bounded s) :
    bounded (receive s m).1 := by
  cases m with
  | reply id r =>
    simp only [receive, followEditor]
    split
    · unfold finishRead
      split
      · split
        · exact h
        · split
          · exact Nat.zero_le _
          · exact h
      · split <;> exact h
      · exact h
    · split
      · split
        · exact h
        · split <;> exact h
      · exact h
  | _ => exact h

theorem sheet_bound (s : Model) (a : Workbook.Action) (h : bounded s) :
    bounded (sheetAction s a) := by
  unfold sheetAction; dsimp only; split
  · exact submit_bound s h
  · exact perform_bound _ (submit_bound s h)

theorem append_bound (s : Model) (copy : Bool) (h : bounded s) :
    bounded (appendSheet s copy) := by
  unfold appendSheet; dsimp only; split
  · exact submit_bound s h
  · exact perform_bound _ (submit_bound s h)

theorem rename_bound (s : Model) (h : bounded s) : bounded (renameStart s) := by
  unfold renameStart; dsimp only; split <;> exact submit_bound s h

theorem activate_bound (s : Model) (k : Nat) (h : bounded s) : bounded (activate s k) := by
  unfold activate
  split
  · exact h
  · split
    · exact h
    · exact sheet_bound _ _ h

theorem width_bound (s : Model) (k : Nat) (w : Option Nat) (h : bounded s) :
    bounded (setWidth s k w) := by
  unfold setWidth; split
  · exact change_bound (.resize _ w) h
  · exact h

set_option maxHeartbeats 500000 in
invariant ^6 history "Undo and redo share a 32-snapshot limit" for machine where
  does "Selection, text input, paste, undo and redo keep at most 32 worksheets in both stacks combined."
  holds s := bounded s
  decidable s := inferInstanceAs (Decidable (s.book.past.length + s.book.future.length ≤ historyLimit))
  init := Nat.zero_le _
  step := machine.preserves <|
    Move.all_cons (toggleInspector.preserves _ fun _ h => h)
    (Move.all_cons (toggleGridlines.preserves _ (fun _ _ h => h) (fun _ _ h => h))
    (Move.all_cons (selectCell.preserves _ (fun s k _ => choose_bound s k false)
      (fun s k _ => choose_bound s k true) (fun s k d _ h => by
        change bounded (rangeDrag s k d)
        unfold rangeDrag; split
        · exact h
        · exact range_bound _ _ _ h))
    (Move.all_cons (selectHeader.preserves _ (fun s k _ => header_bound s k none)
      (fun s k d _ => header_bound s k d.hit))
    (Move.all_cons (rowSize.preserves _ fun _ h => h)
    (Move.all_cons (newSheet.preserves _ fun s _ _ h => append_bound s false h)
    (Move.all_cons (enterValue.preserves _ (fun s k op _ h => by
        change bounded (fieldInput s op).1
        unfold fieldInput
        split
        · split
          · exact input_bound _ _ h
          · exact perform_bound _ h
        · exact field_bound _ _ h)
      (fun s _ _ => submit_bound s) (fun _ _ _ h => h))
    (Move.all_cons (clearContents.preserves _ fun _ _ _ h => change_bound .clear h)
    (Move.all_cons (undoWrite.preserves _ fun _ _ _ h => perform_bound .undo h)
    (Move.all_cons (redoWrite.preserves _ fun _ _ _ h => perform_bound .redo h)
    (Move.all_cons (manageSheet.preserves _ fun s k _ h => by
      change bounded (sheetCommand s _)
      unfold sheetCommand; split
      · exact rename_bound s h
      · exact append_bound s true h
      all_goals first | exact sheet_bound _ _ h | (split; exact h; exact sheet_bound _ _ h))
    (Move.all_cons (switchSheet.preserves _ (fun s k _ => activate_bound s k)
      (fun s k _ h => rename_bound _ (activate_bound s k h)))
    (Move.all_cons (draftHistory.preserves _ fun s k _ h => input_bound s (draftOp (k % 256)) h)
    (Move.all_cons (insertFormula.preserves _ fun s _ _ h => by
      change bounded (beginFormula s)
      rcases (begin_safe s).2 with same | ⟨a,b,sel⟩
      · unfold bounded; rw [same]; exact h
      · unfold bounded; rw [sel]; exact h)
    (Move.all_cons (completeFunction.preserves _ fun s k _ h => by
      change bounded (acceptChoice s k)
      unfold bounded; rw [(choice_safe s k).1.1]; exact h)
    (Move.all_cons (finishFormula.preserves _ fun s k _ h => by
      change bounded (closeBar s _)
      unfold closeBar; split
      · exact submit_bound _ h
      · split <;> exact h)
    (Move.all_cons (resize.preserves _ (fun s k _ h => width_bound s k none h)
      (fun s k d _ h => by
        change bounded (resizeColumn s k d)
        unfold resizeColumn; dsimp only; split
        · exact width_bound { s with preview := none } k _ h
        · split <;> exact h))
    (Move.all_cons (freeze.preserves _ (fun s _ _ h => change_bound (.freeze _) h)
      (fun s _ _ h => change_bound (.freeze _) h))
    (Move.all_cons (sizeSelected.preserves _ fun s k _ h => width_bound s _ _ h)
    (Move.all_cons (insertTable.preserves _ fun _ _ _ h => change_bound (.objects _) h)
    (Move.all_cons (insertChart.preserves _ fun _ _ _ h => change_bound (.objects _) h)
    (Move.all_cons (openFormat.preserves _ fun _ h => h)
    (Move.all_cons (panelChoice.preserves _ fun _ _ _ h => h)
    (Move.all_cons (cellStyle.preserves _ fun _ _ _ h => change_bound (.style _) h)
    (Move.all_cons (changeObject.preserves _ fun _ _ _ h => change_bound (.objects _) h)
    (Move.all_cons (selectSource.preserves _ fun _ _ _ h => perform_bound (.select _ _) h)
    (Move.all_cons (startTableName.preserves _ fun _ _ _ h => h)
    (Move.all_cons (tableEditor.preserves _ (fun s k op _ h => by
      change bounded (editField s op).1
      unfold editField; dsimp only; split
      · exact h
      · split <;> exact h) (fun s _ _ => submit_bound s) (fun _ _ _ h => h))
    (Move.all_cons (copyAmount.preserves _ (fun _ _ _ h => h) (fun _ _ _ _ h => h))
    (Move.all_cons (nameSheet.preserves _ (fun s k op _ h => by
      change bounded (editField s op).1
      unfold editField; dsimp only; split
      · exact h
      · split <;> exact h) (fun s _ _ => submit_bound s) (fun _ _ _ h => h))
    (Move.all_cons (newDocument.preserves _ fun _ _ _ h => h)
    (Move.all_cons (openDocument.preserves _ fun _ _ _ h => h)
    (Move.all_cons (saveWorksheet.preserves _ fun s _ _ h => by
      change bounded (requestSave s false).1
      unfold bounded; rw [(capture_save s false).1]; exact h)
    (Move.all_cons (saveAs.preserves _ fun s _ _ h => by
      change bounded (requestSave s true).1
      unfold bounded; rw [(capture_save s true).1]; exact h)
    (Move.all_cons (reopenWorksheet.preserves _ fun s _ _ h => by
      change bounded (requestRead s).1
      unfold requestRead; split <;> exact h)
    (Move.all_cons (fillSeries.preserves _ fun s k d _ h => by
      change bounded (dragSeries s d)
      unfold dragSeries; split
      · exact h
      · dsimp only; split
        · exact h
        · exact change_bound (.fill _) h)
      Move.all_nil)))))))))))))))))))))))))))))))))))
  receive := receive_bound

def claimInfos : List ClaimInfo := claims%

/-- Exactly one command per direction. A delayed press naming the other history
is absent from the current menu and is rejected by the runtime. -/
def commands (s : Model) (readOnly : Bool) : List MenuItem :=
  let cmd := scopedRef s
  let insert := fun id => if s.generation < 16777216 then contextual s id 0 else ⟨id,0⟩
  [ .submenu "File" none ([
      .button ⟨57,0⟩ "New" (s.files.native && s.files.available) (some { key := .char 'n' }),
      .button ⟨58,0⟩ "Open…" (s.files.native && s.files.available) (some { key := .char 'o' }),
      .separator,
      .button (cmd saveRef) (saveLabel s) (saveEnabled s) (some { key := .char 's' }),
      .button (cmd ⟨60,0⟩) "Save As…" (saveAsEnabled s)
        (some { key := .char 's', mods := { command := true, shift := true } }),
      .button (cmd reopenRef) (reopenLabel s) (reopenEnabled s) (some { key := .char 'r' }) ]),
    .submenu "Edit" none [
      .button (if undoProposal s then barRef s 41 0 else cmd (if draftAvailable s 0 then ⟨38, 0⟩ else undoRef)) "Undo"
        (!readOnly && (undoProposal s || draftAvailable s 0 || canUndo s)) (some { key := .char 'z' }),
      .button (cmd (if draftAvailable s 1 then ⟨38, 1⟩ else redoRef)) "Redo"
        (!readOnly && (draftAvailable s 1 || canRedo s))
        (some { key := .char 'z', mods := { command := true, shift := true } }),
      .button (cmd clearRef) "Clear Contents" (!readOnly && canClear s) ],
    .submenu "Insert" none [
      .button (cmd newRef) "Sheet" (roomForSheet s)
        (some { key := .char 'n', mods := { command := true, shift := true } }),
      .button (insert 46) "Table" (canInsert s false),
      .button (insert 47) "Chart" (canInsert s true),
      .button (formulaRef s) "Formula…" (canFormula s)
        (some { key := .char 'f', mods := { command := true, shift := true } }) ],
    .submenu "Sheet" none ([
      .button (cmd ⟨33,0⟩) "Rename Sheet…" (sheetEnabled s 0),
      .button (cmd ⟨33,1⟩) "Duplicate Sheet" (sheetEnabled s 1),
      .button (cmd ⟨33,3⟩) "Move Left" (sheetEnabled s 3),
      .button (cmd ⟨33,4⟩) "Move Right" (sheetEnabled s 4),
      .button (cmd ⟨33,2⟩) "Delete Sheet" (sheetEnabled s 2), .separator ] ++
      s.book.current.sheets.map fun p => .button (tabRef s p) (tabName p) (p.id != s.page.id)),
    .submenu "Table" none [
      .button (cmd freezeRef) (if s.frozenRows == 0 then "Freeze Top Row"
        else if s.frozenRows > 1 then "Unfreeze Rows" else "Unfreeze Top Row") s.reuse.isNone,
      .separator, .button (cmd ⟨45, 1⟩) "Narrow Column" s.reuse.isNone, .button (cmd ⟨45, 2⟩) "Widen Column" s.reuse.isNone,
      .button (cmd ⟨45, 0⟩) "Reset Column Width" s.reuse.isNone ],
    .submenu "Format" none [.button ⟨48,0⟩ "Format"],
    .submenu "View" none [
      .button ⟨21, 0⟩ (if s.largeRows then "Use Regular Rows" else "Use Large Rows"),
      .button inspectorRef (if s.inspector then "Hide Inspector" else "Show Inspector") true
        (some { key := .char 'i', mods := { command := true, option := true } }) ] ]

def menuBar (s : Model) := commands s false

def appFor (metrics : TextMetrics) : App Model :=
  { machine.toApp [.window 1 "Untitled" (fun s ui => view s ui metrics), .menuBar 9 menuBar] claimInfos (some (editor initial)) with
    initEffects := bootstrap.2
    retainField := fun target => target.isNone || target == some gridlinesRef || target.any (·.claim == 44) ||
      target.any (fun r => [16, 43, 20, 24, 35, 40, 41, 49, 50, 51, 52, 53, 55, 62].contains r.claim)
    minSize := fun _ => ⟨864, 580⟩ }


/-- The replay and fuzzer use Cairn's deterministic default metrics. -/
def app : App Model := appFor .mono

/-- The actual dispatch writes exactly one value on Copy. All other edits,
including Cut and Paste, leave both the entire model and the board alone. -/
theorem copyAmount_effect (s : Model) (k : Nat) (op : TextOp) (q : Rat)
    (fresh : currentKey s k) (source : amountFor s (k % 256) = some q) :
    app.update s (.edit ⟨55,k⟩ op) =
      (s, if op == .copy then [.setClipboard (exactAmount q)] else []) := by
  change (if copyAmount.enabled s k then copyAmount.edit.emit s k op else (s, [])) = _
  simp only [copyAmount.enabled, fresh, source, Option.isSome_some, Bool.and_true, ↓reduceIte,
    copyAmount.edit.emit, Option.map_some, Option.toList_some]

end Sheet.Desktop
