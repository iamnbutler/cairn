module

public import Worksheet.View

@[expose] public section

namespace Sheet.Desktop
open Cairn Cairn.Claims

place ^1 window "Worksheet" where
  does "Shows the cells, their coordinates, the entry field and the selected range."

def selects (s t : Model) (k : Nat) : Prop :=
  ∀ p, position k = some p → t.book = { s.book with current.selection := ⟨p, p⟩ }

theorem choose_selects (s : Model) (k : Nat) : selects s (choose s k) k := by
  intro p hp
  simp only [choose, hp]
  rfl

move ^2 selectCell (s : Model) (k : Nat) "Select the paste origin" in ^1 where
  does "Click a cell or activate it with Return."
  sees "Only this cell is selected. Its value is ready to replace in the entry field."
  enabled := (position k).isSome
  on press
    emit := (choose s k, [.focus editor])
    post t := selects s t k
    sound := by intro s k _; exact choose_selects s k
  on doublePress
    emit := (choose s k, [.focus editor])
    post t := selects s t k
    sound := by intro s k _; exact choose_selects s k

/-- State the contract at the raw text boundary, including malformed and overflowing
rectangles. On success the inverse restores the entire grid and both selection corners. -/
def pastePost (s t : Model) (text : String) : Prop :=
  let result := update s.book (.paste text)
  t.book = result.state ∧
    match result.error with
    | some e => t.book = s.book ∧ t.notice = .rejectedPaste e
    | none => (update t.book .undo).state.current = s.book.current

theorem paste_sound (s : Model) (text : String) :
    pastePost s (input s (.paste text)).1 text := by
  change pastePost s (perform s (.paste text)) text
  unfold pastePost
  refine ⟨rfl, ?_⟩
  cases h : (update s.book (.paste text)).error with
  | none => exact undo_paste s.book text h
  | some e =>
    refine ⟨rejected s.book (.paste text) e h, ?_⟩
    simp only [perform, h]

move ^3 enterValue (s : Model) "Edit a number or paste a rectangle" in ^1 where
  does "Type a whole number and press Return, or paste tab-separated rows."
  sees "A paste selects the written block. An error leaves the sheet and its history intact."
  on edit (op : TextOp)
    emit := input s op
    post t := (∀ text, op = .paste text → pastePost s t text) ∧
      (actionFor s op = none → t.book = s.book)
    sound := by
      intro s op
      constructor
      · intro text h; subst op; exact paste_sound s text
      · intro h; simp only [emit, input, h]; rfl
  on submit
    apply := submit s
    post t := s.editing = true →
      (∀ n, parseInteger s.field.textString = .ok n → ∀ p, t.book.current.get p =
        if p = s.book.current.selection.origin then some n else s.book.current.get p) ∧
      (∀ e, parseInteger s.field.textString = .error e → t.book = s.book ∧ t.notice = .invalidEdit)
    sound := by
      intro s editing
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
    sound := by intro s; exact ⟨rfl, rfl⟩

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
    simp only [hk, ↓reduceIte, input, actionFor, h, Bool.true_or, editField]
  · rename_i hk
    simp only [Bool.and_eq_true] at h
    simp only [hk, Bool.false_eq_true, ↓reduceIte, input, actionFor, h.2, Bool.true_or, editField]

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

move ^10 draftHistory (s : Model) (k : Nat) "Undo or redo in the entry field" in ^9 where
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

def clearRef : ControlRef := ⟨13, 0⟩

def canClear (s : Model) : Bool :=
  !s.editing && (summary s.book.current).count != 0

def clearedSheet (w : Worksheet) : Worksheet :=
  { w with cells := Vector.ofFn fun r => Vector.ofFn fun c =>
      if w.selection.contains ⟨r, c⟩ then none else w.get ⟨r, c⟩ }

/-- A blank is distinct from zero. Keep the selection, record one change and
advance the revision without replacing the file session or its pending write. -/
def clearCells (s : Model) : Model :=
  let w := clearedSheet s.book.current
  { s with book := ⟨w, s.book.current :: s.book.past.take (historyLimit - 1), []⟩,
           field := readField w, inField := false, doc := s.doc.edit w, notice := .updated }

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
      simp only [emit, clearCells, clearedSheet, Worksheet.get, Vector.getElem_ofFn]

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
    · split
      · exact h
      · exact perform_bound _ h
    · exact h
  · exact h

theorem choose_bound (s : Model) (k : Nat) (h : bounded s) : bounded (choose s k) := by
  unfold choose
  split
  · exact perform_bound _ h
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
    Move.all_cons (selectCell.preserves _
      (fun s k _ => choose_bound s k) (fun s k _ => choose_bound s k))
    (Move.all_cons (enterValue.preserves _ input_bound (fun s h => by
      change bounded (submit s)
      unfold submit
      split
      · split
        · exact h
        · exact perform_bound _ h
      · split <;> exact h) (fun _ h => h))
    (Move.all_cons (saveWorksheet.preserves _ fun _ _ h => h)
    (Move.all_cons (reopenWorksheet.preserves _ fun _ _ h => h)
    (Move.all_cons (draftHistory.preserves _ fun s k _ h => input_bound s (draftOp k) h)
    (Move.all_cons (toggleInspector.preserves _ fun _ h => h)
    (Move.all_cons (toggleGridlines.preserves _ (fun _ _ h => h) (fun _ _ h => h))
    (Move.all_cons (clearContents.preserves _ fun s _ _ => by
      change bounded (clearCells s)
      simp only [bounded, clearCells, List.length_cons, List.length_take, List.length_nil, historyLimit]
      omega)
    (Move.all_cons (undoWrite.preserves _ fun _ _ h => perform_bound .undo h)
    (Move.all_cons (redoWrite.preserves _ fun _ _ h => perform_bound .redo h)
      Move.all_nil)))))))))
  receive := receive_bound

def claimInfos : List ClaimInfo := claims%

/-- Exactly one command per direction. A delayed press naming the other history
is absent from the current menu and is rejected by the runtime. -/
def menuBar (s : Model) : List MenuItem :=
  [ .submenu "File" none [
      .button saveRef (saveLabel s) (canSave s) (some { key := .char 's' }),
      .button reopenRef (reopenLabel s) (canReopen s) (some { key := .char 'r' }) ],
    .submenu "Edit" none [
      .button (if draftAvailable s 0 then ⟨10, 0⟩ else undoRef) "Undo"
        (draftAvailable s 0 || canUndo s) (some { key := .char 'z' }),
      .button (if draftAvailable s 1 then ⟨10, 1⟩ else redoRef) "Redo"
        (draftAvailable s 1 || canRedo s)
        (some { key := .char 'z', mods := { command := true, shift := true } }),
      .button clearRef "Clear Contents" (canClear s) ],
    .submenu "View" none [
      .button inspectorRef (if s.inspector then "Hide Inspector" else "Show Inspector") true
        (some { key := .char 'i', mods := { command := true, option := true } }) ] ]

def app : App Model :=
  { machine.toApp [.window 1 "Untitled" view, .menuBar 9 menuBar] claimInfos (some editor) with
    initEffects := bootstrap.2
    retainField := fun target => target.isNone || target == some gridlinesRef
    minSize := fun _ => ⟨864, 580⟩ }

end Sheet.Desktop
