import Checks.Dispatch
import Checks.Save

/-! The ordinary worksheet used by replay and fuzzing still calls DocumentSave.
Its path requests start at zero in their own runtime. Reopening may reset the
document's ticket bound, but cannot reset the app allocator. -/

namespace Sheet.Desktop.Tests.Requests.Replay
open Cairn

theorem bootstrap_read :
    app.initEffects = [.request 0 (.readFile fileName)] ∧ app.init.nextReq = 1 ∧
    app.init.files.native = false ∧ Fresh app.init := ⟨rfl, rfl, rfl, Nat.zero_le _⟩

private theorem reply_ticket (d : DocumentSave Workbook.Book) (n : Nat) (r : Reply) :
    (d.receive n r).nextTicket = d.nextTicket := by
  unfold DocumentSave.receive
  split
  · rfl
  · split
    · rfl
    · split <;> rfl

private def ReplyStep (s : Model) (r : Model × List Effect) :=
  r.1.nextReq = s.nextReq ∧ ids r.2 = [] ∧ r.1.files.native = s.files.native ∧
  (Fresh s → Fresh r.1)

private theorem read_reply (s : Model) (r : Reply) (legacy : s.files.native = false) :
    ReplyStep s (followEditor s (finishRead s r, [])) := by
  have h : (finishRead s r).nextReq = s.nextReq ∧
      (finishRead s r).files.native = s.files.native ∧
      (Fresh s → Fresh (finishRead s r)) := by
    unfold finishRead
    repeat' first
      | exact ⟨rfl, rfl, id⟩
      | exact ⟨rfl, legacy.symm, fun _ => Nat.zero_le _⟩
      | split
  refine ⟨h.1, ?_, h.2⟩
  simp only [followEditor]
  split <;> rfl

theorem receive_step (s : Model) (m : Msg) (legacy : s.files.native = false) :
    (app.receive s m).1.nextReq = s.nextReq ∧ ids (app.receive s m).2 = [] ∧
    (app.receive s m).1.files.native = s.files.native ∧ (Fresh s → Fresh (app.receive s m).1) := by
  change ReplyStep s (receive s m)
  cases m with
  | reply n r =>
    have bound : Fresh s → (s.doc.receive n r).nextTicket ≤ s.nextReq := by
      rw [reply_ticket]; exact id
    simp only [receive]
    split
    · exact read_reply s r legacy
    · repeat' first
        | exact ⟨rfl, rfl, rfl, id⟩
        | exact ⟨rfl, rfl, rfl, bound⟩
        | split
  | _ => exact ⟨rfl, rfl, rfl, id⟩

theorem reachable_fresh {s : Model} (h : machine.ReachableAll s) :
    s.files.native = false ∧ s.doc.nextTicket ≤ s.nextReq := by
  obtain ⟨xs, rfl⟩ := h
  refine machine.runAll_preserves (fun t => t.files.native = false ∧ Fresh t) ?_ ?_
    xs machine.init bootstrap_read.2.2
  · intro s a ok
    have step := update s a
    exact ⟨step.files.native.trans ok.1, step.fresh ok.2⟩
  · intro s m ok
    have step := receive_step s m ok.1
    exact ⟨step.2.2.1.trans ok.1, step.2.2.2 ok.2⟩

theorem update_mono (s : Model) (a : Cairn.Action) :
    s.nextReq ≤ (app.update s a).1.nextReq := by
  rcases (update s a).ordinary with ⟨eq, _⟩ | ⟨_, _, eq, _⟩ <;> omega

theorem run_mono (s : Model) (xs : List (Cairn.Action ⊕ Msg)) (legacy : s.files.native = false) :
    s.nextReq ≤ (machine.runAll s xs).nextReq := by
  have h := machine.runAll_preserves (fun t => t.files.native = false ∧ s.nextReq ≤ t.nextReq)
    (fun t a ok => ⟨(update t a).files.native.trans ok.1, Nat.le_trans ok.2 (update_mono t a)⟩)
    (fun t m ok => ⟨(receive_step t m ok.1).2.2.1.trans ok.1,
      Nat.le_trans ok.2 (Nat.le_of_eq (receive_step t m ok.1).1.symm)⟩)
    xs s ⟨legacy, Nat.le_refl _⟩
  exact h.2

/-- Every action issues zero or one request, including at the UInt32 limit. -/
theorem update_ids (s : Model) (a : Cairn.Action) (h : machine.ReachableAll s) :
    let r := app.update s a
    (ids r.2 = [] ∧ r.1.nextReq = s.nextReq) ∨
    (ids r.2 = [s.nextReq] ∧ Wire.FitsU32 s.nextReq ∧ r.1.nextReq = s.nextReq + 1) := by
  rcases (update s a).ordinary with ⟨eq, none⟩ | ⟨_, fits, eq, one⟩
  · exact .inl ⟨none, eq⟩
  · exact .inr ⟨one (reachable_fresh h).2, fits, eq⟩

theorem request_id (s : Model) (a : Cairn.Action) (h : machine.ReachableAll s)
    {n : Nat} {job : Cairn.Request} (mem : Effect.request n job ∈ (app.update s a).2) :
    n = s.nextReq ∧ n < (app.update s a).1.nextReq := by
  have sent : n ∈ ids (app.update s a).2 := List.mem_filterMap.mpr ⟨_, mem, rfl⟩
  rcases update_ids s a h with ⟨none, _⟩ | ⟨one, _, step⟩
  · rw [none] at sent; contradiction
  · rw [one] at sent
    have eq := List.mem_singleton.mp sent
    exact ⟨eq, by omega⟩

/-- A later request uses a strictly larger ID, including after any number
of successful loads, failed writes, retries and history operations. -/
theorem ids_increase (s : Model) (a b : Cairn.Action) (xs : List (Cairn.Action ⊕ Msg))
    (h : machine.ReachableAll s) {i j : Nat} {p q : Cairn.Request}
    (first : Effect.request i p ∈ (app.update s a).2)
    (last : Effect.request j q ∈ (app.update (machine.runAll (app.update s a).1 xs) b).2) :
    i < j := by
  have later : machine.ReachableAll (machine.runAll (app.update s a).1 xs) := by
    obtain ⟨before, rfl⟩ := h
    refine ⟨before ++ .inl a :: xs, ?_⟩
    simp only [Claims.Machine.runAll, List.foldl_append, List.foldl_cons]
    rfl
  rw [(request_id _ _ later last).1]
  exact Nat.lt_of_lt_of_le (request_id _ _ h first).2
    (run_mono _ xs ((update s a).files.native.trans (reachable_fresh h).1))

theorem save_dispatch (s : Model) (h : machine.ReachableAll s) (enabled : canSave s = true) :
    ∀ bytes, Workbook.encode s.book.current = .ok bytes →
    (app.update s (.press (scopedRef s saveRef))).2 =
      [.focus (editor s), .request s.nextReq (.writeFile s.doc.path bytes)] ∧
    Workbook.decode bytes = .ok s.book.current :=
  Save.save_dispatch s (reachable_fresh h).1 enabled (reachable_fresh h).2

end Sheet.Desktop.Tests.Requests.Replay
