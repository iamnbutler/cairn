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
  else t.book = { (submit s).book with current.selection := ⟨a, f⟩ }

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
    emit := (choose s k false, [.focus editor])
    post t := ∀ p, position k = some p → picked s t p p
    sound := by intro s k _; exact choose_selects s k false
  on doublePress
    emit := (choose s k true, [.focus editor])
    post t := ∀ p, position k = some p → picked s t p p ∧ ((submit s).editing = false → t.inCell = true)
    sound := by
      intro s k _ p hp
      refine ⟨choose_selects s k true p hp, ?_⟩
      intro h
      simp only [emit, choose, hp, selectRange, h, Bool.false_eq_true, ↓reduceIte]
      rfl
  on drag (d : Drag)
    emit := (rangeDrag s k d, [.focus editor])
    post t := ∀ a i f, position k = some a → d.hit = some ⟨16, i⟩ → position i = some f → picked s t a f
    sound := by
      intro s k d _ a i f ha h hf
      simp only [emit, rangeDrag, ha, h, hf, Option.getD_some]
      exact picked_range s a f

/-- State the contract at the raw text boundary, including malformed and overflowing
rectangles. On success the inverse restores the entire grid and both selection corners. -/
def pastePost (s t : Model) (text : String) : Prop :=
  let result := update s.book (.paste text)
  t.book = result.state ∧
    match result.error with
    | some e => t.book = s.book ∧ t.notice = .rejectedPaste e
    | none => (update t.book .undo).state.current = s.book.current

theorem paste_sound (s : Model) (text : String) :
    pastePost s (perform s (.paste text)) text := by
  change pastePost s (perform s (.paste text)) text
  unfold pastePost
  refine ⟨rfl, ?_⟩
  cases h : (update s.book (.paste text)).error with
  | none => exact undo_paste s.book text h
  | some e =>
    refine ⟨rejected s.book (.paste text) e h, ?_⟩
    simp only [perform, h]

def pasteResult (s t : Model) (text : String) : Prop :=
  if text.isEmpty then t = s else
  match numericBlock s.book.current text with
  | .error e => t = { s with notice := .rejectedPaste e }
  | .ok w => t.book.current = w ∧ (update t.book .undo).state.current = s.book.current

theorem grid_paste (s : Model) (text : String) : pasteResult s (pasteGrid s text) text := by
  unfold pasteResult pasteGrid
  split
  · rfl
  · cases numericBlock s.book.current text
    · rfl
    · exact ⟨rfl, rfl⟩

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

theorem draft_preserves_document (s : Model) (k : Nat) (op : TextOp)
    (text : textOperation s op = true) (field : actionFor s op = none) :
    sameDocument s (fieldInput s k op).1 := by
  have kept := input_only s op field
  cases op <;> simp only [textOperation] at text <;>
    simp only [fieldInput, direction, worksheetInput, text, ↓reduceIte,
      Bool.not_true, Bool.false_eq_true, ite_self]
  all_goals first
    | exact kept
    | split
      · exact ⟨rfl, rfl⟩
      · split
        · exact ⟨rfl, rfl⟩
        · exact kept

move ^17 enterValue (s : Model) (k : Nat) "Edit in place or paste cells" in ^1 where
  does "Type a whole number in the cell or entry bar. Paste into the grid to write a rectangle."
  sees "A grid paste writes numbers and blanks in one step. Rejections retain the original values."
  enabled := k == 0 || (k == 1 && s.inCell)
  on edit (op : TextOp)
    emit := fieldInput s k op
    post t := (k = 0 → s.inField = false → ∀ text, op = .paste text → pasteResult s t text) ∧
      (op = .paste "" → k = 0 → t = s)
    sound := by
      intro s k op _
      constructor
      · intro hk h text he
        subst k op
        simp only [emit, fieldInput, direction, worksheetInput, h, Bool.not_false, ↓reduceIte, show (0 == 1) = false by rfl, Bool.false_eq_true]
        split
        · next empty => simp only [pasteResult, empty, ↓reduceIte]
        · exact grid_paste s text
      · intro he hk; subst k op; rfl
  on submit
    apply := submit s
    post t := s.editing = true →
      (∀ n, parseInteger s.field.textString = .ok n → ∀ p, t.book.current.get p =
        if p = s.book.current.selection.origin then some n else s.book.current.get p) ∧
      (∀ e, parseInteger s.field.textString = .error e → t.book = s.book ∧ t.notice = .invalidEdit)
    sound := by
      intro s k _ editing
      simp only [apply, submit, editing, ↓reduceIte]
      split
      · rename_i same
        constructor
        · intro n parsed p
          simp only [sameValue, parsed, decide_eq_true_eq] at same
          simp only [cancelDraft]
          split
          · next hp => rw [hp, same]
          · rfl
        · intro e bad
          simp only [sameValue, bad, Bool.false_eq_true] at same
      · constructor
        · intro n parsed p; exact edit_get s.book _ n parsed p
        · intro e bad; simp only [perform, edit_invalid s.book _ e bad, and_self]
  on cancel
    apply := cancelDraft s
    post t := t.book = s.book ∧ t.editing = false
    sound := by intro s k _; exact ⟨rfl, rfl⟩

retire ^4 move "Undo a write" because "Replaced by ^14. A draft can own Undo even with committed history."
retire ^5 move "Redo a write" because "Replaced by ^15. Committed Redo must not discard a draft."

move ^14 undoWrite (s : Model) "Undo a write" in ^1 where
  does "Press Undo with an available worksheet change and no pending draft change."
  sees "The previous values and selection return. Redo can restore the whole sheet."
  enabled := canUndo s
  on press
    emit := (perform s .undo, [.focus editor])
    post t := t.book.current :: t.book.past = s.book.past ∧ (update t.book .redo).state = s.book
    sound := by
      intro s h
      cases hp : s.book.past with
      | nil => simp only [enabled, canUndo, hp, List.isEmpty_nil, Bool.not_true, Bool.false_and, Bool.false_eq_true] at h
      | cons =>
        refine ⟨?_, redo_undo s.book (by rw [hp]; exact List.cons_ne_nil _ _)⟩
        change (update s.book .undo).state.current :: (update s.book .undo).state.past = _
        simp only [update, hp]

move ^15 redoWrite (s : Model) "Redo a write" in ^1 where
  does "Press Redo with an available worksheet change and no draft."
  sees "The values and selection from the next snapshot return."
  enabled := canRedo s
  on press
    emit := (perform s .redo, [.focus editor])
    post t := t.book.current :: t.book.future = s.book.future ∧ t.book.past = s.book.current :: s.book.past
    sound := by
      intro s h
      cases hf : s.book.future with
      | nil => simp only [enabled, canRedo, hf, List.isEmpty_nil, Bool.not_true, Bool.false_and, Bool.false_eq_true] at h
      | cons =>
        change (update s.book .redo).state.current :: (update s.book .redo).state.future = _ ∧
          (update s.book .redo).state.past = _
        simp only [update, hf, and_self]

move ^7 saveWorksheet (s : Model) "Save the worksheet" in ^1 where
  does "Press Save after committing the entry."
  sees "The request records the current revision and selection. The sheet stays editable."
  enabled := canSave s
  on press
    emit := let (t, es) := saveFile s; (t, .focus editor :: es)
    post t := t.book = s.book ∧ t.nextReq = s.nextReq + 1 ∧
      t.doc = ((snapshot s).save Codec.encode s.nextReq).1
    sound := by intro s _; exact ⟨rfl, rfl, rfl⟩

move ^8 reopenWorksheet (s : Model) "Reopen the worksheet" in ^1 where
  does "Press Reopen on a clean sheet or Recheck to verify the file while keeping edits."
  sees "Wait for the file without changing the current sheet."
  enabled := canReopen s
  on press
    emit := let (t, es) := readFile s; (t, .focus editor :: es)
    post t := t.book = s.book ∧ t.reading = some s.nextReq ∧ t.nextReq = s.nextReq + 1
    sound := by intro s _; exact ⟨rfl, rfl, rfl⟩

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
    simp only [hk, ↓reduceIte, input, actionFor, h, Bool.true_or, editField, incomingBytes, Workbook.maxSourceBytes, Nat.not_lt_zero, Bool.false_eq_true, bne_self_eq_false, Bool.false_and]
  · rename_i hk
    simp only [Bool.and_eq_true] at h
    simp only [hk, Bool.false_eq_true, ↓reduceIte, input, actionFor, h.2, Bool.true_or, editField, incomingBytes, Workbook.maxSourceBytes, Nat.not_lt_zero, Bool.false_eq_true, bne_self_eq_false, Bool.false_and]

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

move ^23 draftHistory (s : Model) (k : Nat) "Undo or redo the shared draft" in ^9 where
  does "Choose Undo or Redo when the field has an entry in that direction."
  sees "Only the draft changes. The worksheet and its history stay intact."
  enabled := draftAvailable s k
  on press
    emit := let (t, es) := input s (draftOp k); (t, .focus editor :: es)
    post t := t = (input s (draftOp k)).1 ∧ t.book = s.book
    sound := by intro s k h; exact ⟨rfl, draft_only s k h⟩

move ^11 toggleInspector (s : Model) "Show or hide the inspector" in ^9 where
  does "Toggle the inspector from View or the window toolbar."
  sees "Only the inspector visibility changes. The entry field receives focus."
  on press
    emit := ({ s with inspector := !s.inspector }, [.focus editor])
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
  !s.editing && (summary s.book.current).count != 0

move ^13 clearContents (s : Model) "Clear contents" in ^9 where
  does "Choose Clear Contents in Edit with a nonempty selection and no draft."
  sees "Selected cells become blank. The range stays selected and Undo restores its values."
  enabled := canClear s
  on press
    emit := (clearCells s, [.focus editor])
    post t := (∀ p, t.book.current.get p =
        if s.book.current.selection.contains p then none else s.book.current.get p) ∧
      t.book.current.selection = s.book.current.selection ∧
      (update t.book .undo).state.current = s.book.current ∧ t.doc = s.doc.edit t.book.current
    sound := by
      intro s _
      refine ⟨?_, rfl, rfl, rfl⟩
      intro p
      cases p
      simp only [emit, clearCells, writeSheet, clearedSheet, Worksheet.get, Vector.getElem_ofFn]

move ^18 resize (s : Model) (k : Nat) "Resize a column" in ^1 where
  does "Drag a column divider or double-click to restore automatic width."
  sees "The same column follows the total displacement within the width limits."
  enabled := k < colCount
  on doublePress
    apply := setWidth s k none
    post t := t.book = s.book ∧ ∀ h : k < colCount, t.widths[k] = none
    sound := by
      intro s k h
      simp only [enabled, decide_eq_true_eq] at h
      simp only [post, apply, setWidth, h, ↓reduceDIte, Vector.getElem_set_self, implies_true, and_self]
  on drag (d : Drag)
    apply := resizeColumn s k d
    post t := t.book = s.book ∧ t.field = s.field ∧
      (∀ j : Fin colCount, j.val ≠ k → t.widths[j.val] = s.widths[j.val]) ∧
      (∀ h : k < colCount, d.dx ≠ 0 → t.widths[k] = some (boundedWidth (s.basis.1 + d.dx)))
    sound := by
      intro s k d h
      simp only [enabled, decide_eq_true_eq] at h
      simp only [post, apply, resizeColumn, setWidth, h, ↓reduceDIte, Vector.getElem_set_self, true_and]
      constructor
      · intro j hj; exact Vector.getElem_set_ne h j.isLt (Ne.symm hj)
      · intro _ nz; simp only [beq_eq_false_iff_ne.mpr nz, Bool.false_eq_true, ↓reduceIte]

move ^19 freeze (s : Model) (k : Nat) "Freeze or unfreeze the first row" in ^9 where
  does "Toggle the first row in Table or in the inspector."
  sees "Row 1 stays above the scrolling body while frozen. Edits and selection survive."
  enabled := k == 0 || (k == 1 && s.inspector)
  on press
    apply := { s with frozenRows := if s.frozenRows == 0 then 1 else 0 }
    post t := t.book = s.book ∧ t.field = s.field ∧ t.frozenRows = if s.frozenRows == 0 then 1 else 0
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩
  on doublePress
    apply := { s with frozenRows := if s.frozenRows == 0 then 1 else 0 }
    post t := t.book = s.book ∧ t.field = s.field ∧ t.frozenRows = if s.frozenRows == 0 then 1 else 0
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩

move ^20 selectHeader (s : Model) (k : Nat) "Select rows or columns" in ^1 where
  does "Press a coordinate or drag along the headers."
  sees "Select complete rows or columns, bounded by the sheet."
  enabled := k < colCount + rowCount
  on press
    emit := (chooseHeader s k none, [.focus editor])
    post t := ∀ sel, headerSelection k none = some sel → picked s t sel.anchor sel.focus
    sound := by
      intro s k _ sel h
      simp only [emit, chooseHeader, Option.bind_none, h]
      exact picked_range _ _ _
  on drag (d : Drag)
    emit := (chooseHeader s k d.hit, [.focus editor])
    post t := ∀ i p sel, d.hit = some ⟨16, i⟩ → position i = some p →
      headerSelection k (some p) = some sel → picked s t sel.anchor sel.focus
    sound := by
      intro s k d _ i p sel h hp hs
      simp only [emit, chooseHeader, h, Option.bind_some, BEq.rfl, ↓reduceIte, hp, hs]
      exact picked_range _ _ _

move ^21 rowSize (s : Model) "Toggle large rows" in ^9 where
  does "Choose Large Rows in View for more line spacing."
  sees "Switch between regular and large rows without changing the sheet."
  on press
    apply := { s with largeRows := !s.largeRows }
    post t := t.largeRows = !s.largeRows ∧ t.book = s.book
    sound := by intro s; exact ⟨rfl, rfl⟩

def sizeCommand (s : Model) (k : Nat) : Model :=
  setWidth s s.book.current.selection.focus.col.val
    (if k == 0 then none else some (boundedWidth ((s.basis.1 : Int) + if k == 1 then -12 else 12)))

move ^22 sizeSelected (s : Model) (k : Nat) "Adjust the focused column" in ^9 where
  does "Choose a width command in Table."
  sees "Only the focused column can change width. The draft and history stay intact."
  enabled := k < 3
  on press
    apply := sizeCommand s k
    post t := t.book = s.book ∧ t.field = s.field ∧ ∀ j : Fin colCount,
      j ≠ s.book.current.selection.focus.col → t.widths[j.val] = s.widths[j.val]
    sound := by
      intro s k _
      simp only [post, apply, sizeCommand, setWidth, Fin.isLt, ↓reduceDIte, true_and]
      intro j h
      exact Vector.getElem_set_ne _ j.isLt (Ne.symm (fun e => h (Fin.ext e)))

def machine : Machine Model := { init := initial, moves := moves%, receive }

def bounded (s : Model) : Prop :=
  s.book.past.length + s.book.future.length ≤ historyLimit

theorem perform_bound {s : Model} (a : Sheet.Action) (h : bounded s) :
    bounded (perform s a) := history_bounded s.book a h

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

theorem write_bound (s : Model) (w : Worksheet) (n : Notice) : bounded (writeSheet s w n) := by
  simp only [bounded, writeSheet, List.length_cons, List.length_take, List.length_nil, historyLimit]
  omega

theorem field_bound (s : Model) (op : TextOp) (h : bounded s) :
    bounded (worksheetInput s op).1 := by
  unfold worksheetInput
  split
  · split
    · exact h
    · split
      · unfold pasteGrid; split
        · exact h
        · split
          · exact h
          · exact write_bound _ _ _
      · split
        · exact h
        · exact input_bound _ _ h
  all_goals
    first
    | exact input_bound _ _ h
    | split
      · exact input_bound _ _ h
      · first
        | unfold exportGrid; split
          · exact h
          · dsimp only; split
            · exact write_bound _ _ _
            · exact h
        | split
          · exact write_bound _ _ _
          · exact h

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
    simp only [receive]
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

invariant ^6 history "Undo and redo share a 32-snapshot limit" for machine where
  does "Selection, text input, paste, undo and redo keep at most 32 worksheets in both stacks combined."
  holds s := bounded s
  decidable s := inferInstanceAs (Decidable (s.book.past.length + s.book.future.length ≤ historyLimit))
  init := Nat.zero_le _
  step := machine.preserves <|
    Move.all_cons (saveWorksheet.preserves _ fun _ _ h => h)
    (Move.all_cons (reopenWorksheet.preserves _ fun _ _ h => h)
    (Move.all_cons (toggleInspector.preserves _ fun _ h => h)
    (Move.all_cons (toggleGridlines.preserves _ (fun _ _ h => h) (fun _ _ h => h))
    (Move.all_cons (clearContents.preserves _ fun s _ _ => write_bound s _ _)
    (Move.all_cons (undoWrite.preserves _ fun _ _ h => perform_bound .undo h)
    (Move.all_cons (redoWrite.preserves _ fun _ _ h => perform_bound .redo h)
    (Move.all_cons (selectCell.preserves _ (fun s k _ => choose_bound s k false)
      (fun s k _ => choose_bound s k true) (fun s k d _ h => by
        change bounded (rangeDrag s k d)
        unfold rangeDrag; split
        · exact h
        · exact range_bound _ _ _ h))
    (Move.all_cons (enterValue.preserves _ (fun s k op _ h => by
        change bounded (fieldInput s k op).1
        unfold fieldInput
        split
        · exact field_bound _ _ h
        · split
          · split
            · exact input_bound _ _ h
            · exact perform_bound _ h
          · exact field_bound _ _ h)
      (fun s _ _ => submit_bound s) (fun _ _ _ h => h))
    (Move.all_cons (resize.preserves _ (fun s k _ h => by
        change bounded (setWidth s k none)
        unfold setWidth; split <;> exact h)
      (fun s k d _ h => by
        change bounded (resizeColumn s k d)
        unfold resizeColumn setWidth; split <;> exact h))
    (Move.all_cons (freeze.preserves _ (fun _ _ _ h => h) (fun _ _ _ h => h))
    (Move.all_cons (selectHeader.preserves _ (fun s k _ => header_bound s k none)
      (fun s k d _ => header_bound s k d.hit))
    (Move.all_cons (rowSize.preserves _ fun _ h => h)
    (Move.all_cons (sizeSelected.preserves _ fun s k _ h => by
      change bounded (sizeCommand s k)
      unfold sizeCommand setWidth; split <;> exact h)
    (Move.all_cons (draftHistory.preserves _ fun s k _ h => input_bound s (draftOp k) h)
      Move.all_nil))))))))))))))
  receive := receive_bound

def claimInfos : List ClaimInfo := claims%

/-- Exactly one command per direction. A delayed press naming the other history
is absent from the current menu and is rejected by the runtime. -/
def menuBar (s : Model) : List MenuItem :=
  [ .submenu "File" none [
      .button saveRef (saveLabel s) (canSave s) (some { key := .char 's' }),
      .button reopenRef (reopenLabel s) (canReopen s) (some { key := .char 'r' }) ],
    .submenu "Edit" none [
      .button (if draftAvailable s 0 then ⟨23, 0⟩ else undoRef) "Undo"
        (draftAvailable s 0 || canUndo s) (some { key := .char 'z' }),
      .button (if draftAvailable s 1 then ⟨23, 1⟩ else redoRef) "Redo"
        (draftAvailable s 1 || canRedo s)
        (some { key := .char 'z', mods := { command := true, shift := true } }),
      .button clearRef "Clear Contents" (canClear s) ],
    .submenu "Table" none [
      .button freezeRef (if s.frozenRows == 0 then "Freeze Top Row" else "Unfreeze Top Row"),
      .separator, .button ⟨22, 1⟩ "Narrow Column", .button ⟨22, 2⟩ "Widen Column",
      .button ⟨22, 0⟩ "Reset Column Width" ],
    .submenu "View" none [
      .button ⟨21, 0⟩ (if s.largeRows then "Use Regular Rows" else "Use Large Rows"),
      .button inspectorRef (if s.inspector then "Hide Inspector" else "Show Inspector") true
        (some { key := .char 'i', mods := { command := true, option := true } }) ] ]

def app : App Model :=
  { machine.toApp [.window 1 "Untitled" view, .menuBar 9 menuBar] claimInfos (some editor) with
    initEffects := bootstrap.2
    retainField := fun target => target.isNone || target == some gridlinesRef || target == some freezeBox ||
      target.any (fun r => [16, 18, 20].contains r.claim)
    minSize := fun _ => ⟨864, 580⟩ }

end Sheet.Desktop
