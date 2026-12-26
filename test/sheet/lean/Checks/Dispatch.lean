import Worksheet.Document

/-! Every action goes through the same move table in both worksheet runtimes.
Check the state *and* the effects of all handlers, including field operations.
Ordinary replay uses UInt32 requests. A document window enqueues UInt64
commands instead, including New and Open on the originating window. -/

namespace Sheet.Desktop.Tests.Requests
open Cairn Cairn.Claims

/-- A transition can retire jobs and append one fresh command. At exhaustion
only retirement is possible. Repeating an outbox is not a new allocation. -/
structure Allocation (f g : Files) : Prop where
  native : g.native = f.native
  change : (g.next = f.next ∧ g.outbox.Sublist f.outbox) ∨
    (f.next < 2^64 ∧ g.next = f.next + 1 ∧
      ∃ keep cmd, keep.Sublist f.outbox ∧ g.outbox = keep ++ [⟨f.next.toUInt64, cmd⟩])

theorem Allocation.same (f : Files) : Allocation f f :=
  ⟨rfl, .inl ⟨rfl, .refl _⟩⟩

theorem Allocation.enqueue (f : Files) (c : Document.Command) : Allocation f (f.enqueue c) := by
  unfold Files.enqueue
  split
  · exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
  · next h => exact ⟨rfl, .inr ⟨Nat.lt_of_not_ge h, rfl, _, c, .refl _, rfl⟩⟩

theorem Allocation.freeze (f : Files) (copy : Bool) (a : Option Document.Attempt)
    (rev : Nat) (b : Workbook.Book) (proj : Bool) :
    Allocation f (f.freeze copy a rev b proj) := by
  unfold Files.freeze
  split
  · exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
  · next bytes _ =>
    have h := enqueue f (f.saveCommand copy a bytes)
    exact ⟨h.native, h.change⟩

def Fresh (s : Model) := s.doc.nextTicket ≤ s.nextReq

def ids (es : List Effect) := es.filterMap fun
  | .request id _ => some id
  | _ => none

structure Dispatch (s : Model) (r : Model × List Effect) : Prop where
  files : Allocation s.files r.1.files
  fresh : Fresh s → Fresh r.1
  ordinary : (r.1.nextReq = s.nextReq ∧ ids r.2 = []) ∨
    (s.files.native = false ∧ Wire.FitsU32 s.nextReq ∧ r.1.nextReq = s.nextReq + 1 ∧
      (Fresh s → ids r.2 = [s.nextReq]))

private def counters (s : Model) := (s.files, s.nextReq, s.doc.nextTicket)

private theorem quiet {s : Model} {r : Model × List Effect}
    (same : counters r.1 = counters s) (empty : ids r.2 = []) : Dispatch s r := by
  simp only [counters, Prod.mk.injEq] at same
  refine ⟨same.1.symm ▸ Allocation.same _, ?_, .inl ⟨same.2.1, empty⟩⟩
  unfold Fresh
  rw [same.2.1, same.2.2]
  exact id

private theorem perform_same (s : Model) (a : Workbook.Action) :
    counters (perform s a) = counters s := by
  simp only [counters, perform]
  split <;> rfl

theorem submit_same (s : Model) : (submit s).files = s.files := by
  unfold submit
  split <;> split <;> rfl

private theorem submit_counters (s : Model) : counters (submit s) = counters s := by
  unfold submit
  split <;> split <;> first | rfl | exact perform_same _ _

private theorem change_same (s : Model) (a : Workbook.Action) :
    counters (changeBook s a) = counters s := by
  unfold changeBook
  dsimp only
  split
  · rfl
  · exact perform_same _ _

private theorem text_ids (op : TextOp) (f : Text.Field) :
    ids (Text.Field.apply op f).2 = [] := by
  cases op <;> first | rfl | simp only [Text.Field.apply, Text.Field.clipboard,
    Text.Field.undo, Text.Field.redo] <;> split <;> rfl

private theorem focus {s : Model} {r : Model × List Effect} (ref : ControlRef)
    (h : Dispatch s r) : Dispatch s (r.1, .focus ref :: r.2) :=
  ⟨h.files, h.fresh, h.ordinary⟩

private theorem edit_step (s : Model) (op : TextOp) : Dispatch s (editField s op) := by
  unfold editField
  dsimp only
  split
  · exact quiet rfl rfl
  · split
    · exact quiet rfl rfl
    · exact quiet rfl (text_ids _ _)

private theorem input_step (s : Model) (op : TextOp) : Dispatch s (input s op) := by
  unfold input
  split
  · split
    · exact quiet (perform_same _ _) rfl
    · exact quiet rfl rfl
  · exact edit_step _ _

private theorem field_step (s : Model) (op : TextOp) : Dispatch s (fieldInput s op) := by
  unfold fieldInput
  split
  · split
    · exact input_step _ _
    · exact quiet (perform_same _ _) rfl
  · unfold worksheetInput
    split
    · split
      · exact quiet rfl rfl
      · split
        · unfold pasteGrid
          split
          · exact quiet rfl rfl
          · exact quiet (perform_same _ _) rfl
        · split
          · exact quiet rfl rfl
          · exact input_step _ _
    all_goals first
      | exact input_step _ _
      | split
        · exact input_step _ _
        · first
          | exact quiet (change_same _ .clear) rfl
          | unfold exportGrid; split
            · exact quiet (change_same _ .clear) rfl
            · exact quiet rfl rfl

private theorem select_same (s : Model) (a f : Pos) : counters (selectRange s a f) = counters s := by
  simp only [selectRange]
  split
  · exact submit_counters _
  · exact (perform_same _ _).trans (submit_counters _)

private theorem choose_same (s : Model) (k : Nat) (twice : Bool) :
    counters (choose s k twice) = counters s := by
  simp only [choose]
  split
  · rfl
  · split <;> exact select_same _ _ _

private theorem header_same (s : Model) (k : Nat) (hit : Option ControlRef) :
    counters (chooseHeader s k hit) = counters s := by
  simp only [chooseHeader]
  split
  · exact select_same _ _ _
  · rfl

private theorem sheet_same (s : Model) (a : Workbook.Action) :
    counters (sheetAction s a) = counters s := by
  simp only [sheetAction]
  split
  · exact submit_counters _
  · exact (perform_same _ _).trans (submit_counters _)

private theorem append_same (s : Model) (copy : Bool) :
    counters (appendSheet s copy) = counters s := by
  simp only [appendSheet]
  split
  · exact submit_counters _
  · exact (perform_same _ _).trans (submit_counters _)

private theorem rename_same (s : Model) : counters (renameStart s) = counters s := by
  simp only [renameStart]
  split <;> exact submit_counters _

private theorem activate_same (s : Model) (k : Nat) :
    counters (activate s k) = counters s := by
  unfold activate
  split
  · rfl
  · split
    · rfl
    · exact sheet_same _ _

private theorem width_same (s : Model) (k : Nat) (w : Option Nat) :
    counters (setWidth s k w) = counters s := by
  unfold setWidth
  split
  · exact change_same _ (.resize _ w)
  · rfl

private theorem save_step (s : Model) (copy : Bool)
    (enabled : (if copy then saveAsEnabled s else saveEnabled s) = true) :
    Dispatch s (requestSave s copy) := by
  unfold requestSave
  split
  · have h := Allocation.freeze s.files copy none s.doc.revision s.book.current false
    exact ⟨⟨h.native, h.change⟩, id, .inl ⟨rfl, rfl⟩⟩
  · next hn =>
    have legacy := Bool.eq_false_iff.mpr hn
    have can : canSave s = true := by
      cases copy <;> simp only [saveAsEnabled, saveEnabled, legacy, Bool.false_and, Bool.not_false,
        Bool.false_eq_true, ↓reduceIte] at enabled
      exact enabled
    simp only [canSave, idle, DocumentSave.dirty, DocumentSave.pending, Bool.and_eq_true,
      Bool.not_eq_true', Option.isSome_eq_false_iff, Option.isNone_iff_eq_none,
      decide_eq_true_eq] at can
    cases enc : Workbook.encode s.book.current <;> simp only [saveFile, enc]
    · exact quiet rfl rfl
    · rename_i bytes
      have sends (fresh : Fresh s) : (snapshot s).saved < (snapshot s).revision ∧
          (snapshot s).inFlight = none ∧ (snapshot s).nextTicket ≤ s.nextReq ∧ Wire.FitsU32 s.nextReq :=
        ⟨can.1.2, can.1.1.1.1.1, fresh, can.1.1.1.2⟩
      refine ⟨.same _, ?_, .inr ⟨legacy, can.1.1.1.2, rfl, ?_⟩⟩
      all_goals
        intro fresh
        simp only [issue, DocumentSave.save, dite_eq_left (sends fresh)]
      · exact Nat.le_refl _
      · rfl

private theorem read_step (s : Model) (enabled : reopenEnabled s = true) :
    Dispatch s (requestRead s) := by
  unfold requestRead
  split
  · dsimp only
    have h := Allocation.enqueue s.files (if s.doc.dirty && !s.files.different then
      .recheck (s.files.lease.getD 0) else .reread (s.files.lease.getD 0))
    exact ⟨⟨h.native, h.change⟩, id, .inl ⟨rfl, rfl⟩⟩
  · next hn =>
    have legacy := Bool.eq_false_iff.mpr hn
    simp only [reopenEnabled, legacy, Bool.not_false, ↓reduceIte, canReopen, idle, Bool.and_eq_true,
      decide_eq_true_eq] at enabled
    exact ⟨.same _, fun fresh => Nat.le_succ_of_le fresh,
      .inr ⟨legacy, enabled.1.1.1.2, rfl, fun _ => rfl⟩⟩

private def Handles (m : Move Model) := ∀ h ∈ m.handlers, ∀ s a,
  m.enabled s a.key = true → Dispatch s (h.apply s a)

private theorem edit_dispatch {en : Model → Nat → Bool}
    {ap : Model → Nat → TextOp → Model × List Effect} {po : Model → Nat → TextOp → Model → Prop}
    {so : ∀ s k op, en s k = true → po s k op (ap s k op).1}
    (ok : ∀ s k op, Dispatch s (ap s k op)) :
    ∀ s a, en s a.key = true → Dispatch s ((Handler.edit ap po so).apply s a) := by
  intro s a _
  cases a with
  | edit c op => exact ok s c.key op
  | _ => exact quiet rfl rfl

private theorem drag_dispatch {en : Model → Nat → Bool}
    {ap : Model → Nat → Drag → Model × List Effect} {po : Model → Nat → Drag → Model → Prop}
    {so : ∀ s k d, en s k = true → po s k d (ap s k d).1}
    (ok : ∀ s k d, Dispatch s (ap s k d)) :
    ∀ s a, en s a.key = true → Dispatch s ((Handler.drag ap po so).apply s a) := by
  intro s a _
  cases a with
  | drag c d => exact ok s c.key d
  | _ => exact quiet rfl rfl

set_option maxHeartbeats 1200000 in
private theorem all_moves : ∀ m ∈ machine.moves, Handles m := by
  simp only [machine, List.forall_mem_cons, List.not_mem_nil, false_implies, implies_true, and_true]
  repeat' apply And.intro
  all_goals
    intro h hh
    repeat' first
      | exact False.elim (List.not_mem_nil hh)
      | rcases List.mem_cons.mp hh with rfl | hh
  all_goals first
    | apply edit_dispatch; intro s k op
    | apply drag_dispatch; intro s k d
    | intro s a en
  all_goals try exact quiet rfl rfl
  · exact quiet (choose_same s a.key false) rfl
  · exact quiet (choose_same s a.key true) rfl
  · change Dispatch s (focusEditor (rangeDrag s k d))
    unfold rangeDrag
    split
    · exact quiet rfl rfl
    · exact quiet (select_same _ _ _) rfl
  · exact quiet (header_same s a.key none) rfl
  · exact quiet (header_same s k d.hit) rfl
  · exact quiet (append_same s false) rfl
  · change Dispatch s (followEditor s (fieldInput s op))
    unfold followEditor
    dsimp only
    split
    · exact field_step s op
    · exact focus _ (field_step s op)
  · exact quiet (submit_counters s) rfl
  · exact quiet (change_same s .clear) rfl
  · exact quiet (perform_same s .undo) rfl
  · exact quiet (perform_same s .redo) rfl
  · change Dispatch s (focusEditor (sheetCommand s (a.key % 256)))
    unfold sheetCommand
    split
    · exact quiet (rename_same _) rfl
    · exact quiet (append_same _ _) rfl
    all_goals first
      | exact quiet (sheet_same _ _) rfl
      | split
        · exact quiet rfl rfl
        · exact quiet (sheet_same _ _) rfl
  · exact quiet (activate_same s a.key) rfl
  · exact quiet ((rename_same _).trans (activate_same s a.key)) rfl
  · exact focus (editor s) (input_step s (draftOp (a.key % 256)))
  · change Dispatch s (focusEditor (beginFormula s))
    simp only [beginFormula]
    split
    · exact quiet rfl rfl
    · split
      · split
        · exact quiet rfl rfl
        · next p _ => exact quiet (perform_same s (.select p p)) rfl
      · simp only [editField]
        split
        · exact quiet rfl rfl
        · split <;> exact quiet rfl rfl
  · change Dispatch s (focusEditor (acceptChoice s a.key))
    unfold acceptChoice
    split
    · exact quiet rfl rfl
    · dsimp only; split <;> exact quiet rfl rfl
  · change Dispatch s (focusEditor (closeBar s (a.key % 8 == 1)))
    unfold closeBar
    split
    · exact quiet (submit_counters s) rfl
    · split
      · exact quiet rfl rfl
      · exact quiet (perform_same (cancelDraft s) _) rfl
  · exact quiet (width_same s a.key none) rfl
  · change Dispatch s (resizeColumn s k d, [])
    simp only [resizeColumn]
    split
    · exact quiet (width_same { s with preview := none } k _) rfl
    · split <;> exact quiet rfl rfl
  · exact quiet (change_same s (.freeze (if s.frozenRows == 0 then 1 else 0))) rfl
  · exact quiet (change_same s (.freeze (if s.frozenRows == 0 then 1 else 0))) rfl
  · change Dispatch s (sizeCommand s (a.key % 256), [])
    unfold sizeCommand
    exact quiet (width_same s _ _) rfl
  · exact quiet (change_same s (.objects (inserted s false))) rfl
  · exact quiet (change_same s (.objects (inserted s true))) rfl
  · exact quiet (change_same s (.style (patch s (a.key % 256)))) rfl
  · exact quiet (change_same s (.objects (modified s (a.key % 256)))) rfl
  · exact edit_step s op
  · exact quiet (submit_counters s) rfl
  · unfold copyAmount.edit.emit
    refine quiet rfl ?_
    split
    · cases amountFor s (k % 256) <;> rfl
    · rfl
  · exact edit_step s op
  · exact quiet (submit_counters s) rfl
  · exact ⟨.enqueue _ .new, id, .inl ⟨rfl, rfl⟩⟩
  · exact ⟨.enqueue _ .open, id, .inl ⟨rfl, rfl⟩⟩
  · exact save_step s false ((Bool.and_eq_true _ _).mp en).1
  · exact save_step s true ((Bool.and_eq_true _ _).mp en).1
  · exact read_step s ((Bool.and_eq_true _ _).mp en).1
  · change Dispatch s (focusEditor (dragSeries s d))
    simp only [dragSeries]
    split
    · exact quiet rfl rfl
    · cases releasedFill s d with
      | none => exact quiet rfl rfl
      | some f => exact quiet (change_same { s with fillTo := none } (.fill f)) rfl

theorem update (s : Model) (a : Cairn.Action) : Dispatch s (app.update s a) := by
  change Dispatch s (dispatch machine.moves s a)
  rcases dispatch_cases machine.moves s a with same | ⟨m, hm, h, hh, _, _, en, eq⟩
  · rw [same]; exact quiet rfl rfl
  · rw [eq]; exact all_moves m hm h hh s a en

end Sheet.Desktop.Tests.Requests
