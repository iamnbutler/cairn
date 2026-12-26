import Checks.Dispatch

/-! Request order in a single native document runtime (docs/documents.md).
Bootstrap starts a namespace. A recovered window is another bootstrap.
Leases, attempt numbers and host checkpoint generations are not request IDs.
We reason at the app boundary over arbitrary actions and deliveries, even
replies that World would drop. Host routing to the owning incarnation,
the fidelity of panel and file results and delivery are still trusted. -/

namespace Sheet.Desktop.Tests.Requests
open Cairn Cairn.Document Client

theorem Allocation.mono {f g : Files} (h : Allocation f g) : f.next ≤ g.next := by
  rcases h.change with ⟨eq, _⟩ | ⟨_, eq, _⟩ <;> omega

theorem Allocation.exhausted {f g : Files} (h : Allocation f g) (full : 2^64 ≤ f.next) :
    g.next = f.next ∧ g.outbox.Sublist f.outbox :=
  h.change.resolve_right (fun add => Nat.not_lt_of_ge full add.1)

private theorem after_filter {f g t : Files}
    (nat : g.native = f.native) (eq : g.next = f.next) (sub : g.outbox.Sublist f.outbox)
    (h : Allocation g t) : Allocation f t := by
  refine ⟨h.native.trans nat, ?_⟩
  rcases h.change with ⟨same, kept⟩ | ⟨lt, next, jobs, cmd, kept, out⟩
  · exact .inl ⟨same.trans eq, kept.trans sub⟩
  · rw [eq] at lt next out
    exact .inr ⟨lt, next, jobs, cmd, kept.trans sub, out⟩

private theorem sent (s : Model) (c : Command) : Allocation s.files (Client.send s c).files :=
  .enqueue _ _

private theorem send_after {f : Files} {s : Model} {c : Command}
    (hn : s.files.native = f.native) (eq : s.files.next = f.next)
    (sub : s.files.outbox.Sublist f.outbox) : Allocation f (Client.send s c).files :=
  after_filter hn eq sub (sent s c)

private theorem withdrawn (s : Model) : Allocation s.files (withdraw s).files := by
  simp only [withdraw, Id.run, pure, Pure.pure]
  repeat' first
    | exact ⟨rfl, .inl ⟨rfl, List.filter_sublist⟩⟩
    | exact ⟨rfl, .inl ⟨rfl, List.filter_sublist.trans List.filter_sublist⟩⟩
    | exact send_after rfl rfl (List.filter_sublist.trans List.filter_sublist)
    | split

private theorem closing (s : Model) (a : Attempt) : Allocation s.files (Client.close s a).files := by
  have h := withdrawn s
  simp only [Client.close]
  split
  · exact h
  · split
    · exact ⟨h.native, h.change⟩
    · split
      · exact ⟨h.native, h.change⟩
      · next empty =>
        split
        · exact ⟨h.native, h.change⟩
        · have nil : (withdraw s).files.outbox = [] := by
            cases he : (withdraw s).files.outbox with
            | nil => rfl
            | cons => exact (empty (by rw [he]; rfl)).elim
          rcases h.change with ⟨eq, sub⟩ | ⟨_, _, keep, cmd, _, out⟩
          · exact send_after h.native eq sub
          · rw [nil] at out
            exact False.elim (List.append_ne_nil_of_right_ne_nil _ (List.cons_ne_nil _ _) out.symm)

private theorem confirmed (s : Model) (a : Attempt) : Allocation s.files (confirmSave s a).files := by
  simp only [confirmSave]
  repeat' first
    | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
    | exact Allocation.freeze _ _ _ _ _ _
    | split
  all_goals simp only [submit_same]; exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩

private theorem saved_step (s : Model) (l : Lease) (job : Frozen) :
    Allocation s.files (Client.saved s l job).files := by
  have keep : (if job.closing.any (valid s) then submit s else s).files = s.files := by
    split
    · exact submit_same _
    · rfl
  simp only [Client.saved, keep]
  exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩

private theorem observed_step (s : Model) (o : Observation) :
    Allocation s.files (observed s o).files := by
  simp only [observed]
  repeat' first
    | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
    | exact send_after rfl rfl (.refl _)
    | split

private theorem accepted_step (s : Model) (l : Lease) :
    Allocation s.files (accepted s l).files := by
  simp only [accepted]
  repeat' first
    | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
    | exact send_after rfl rfl (.refl _)
    | split

private theorem failed_step (s : Model) (op : FileOp) (l : Lease) (e : Failure) :
    Allocation s.files (failed s op l e).files := by
  unfold failed
  repeat' first
    | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
    | exact send_after rfl rfl (.refl _)
    | split

private theorem promoted (s : Model) (l : Lease) :
    Allocation s.files ((s.files.saving.map (Client.saved s l)).getD s).files := by
  cases s.files.saving
  · exact .same _
  · exact saved_step _ _ _

set_option maxHeartbeats 600000 in
private theorem reply_step (s : Model) (k : Document.Key) (o : Outcome) :
    Allocation s.files (Client.reply s k o).files := by
  unfold Client.reply
  split
  · split
    · exact sent _ _
    · exact .same _
  · let t := { s with files.outbox := s.files.outbox.filter (·.id != k.id) }
    refine after_filter (g := t.files) rfl rfl List.filter_sublist ?_
    dsimp only
    split
    all_goals first
      | exact observed_step _ _
      | exact accepted_step _ _
      | exact failed_step _ _ _ _
      | exact promoted t _
      | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
      | skip
    repeat' first
      | exact confirmed _ _
      | exact saved_step _ _ _
      | exact send_after rfl rfl (.refl _)
      | exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩
      | split

/-- A restored draft or panel selection never imports file authority. This
also covers the raw workbook fallback and refusal of corrupt bytes. -/
private theorem recovered_start (hint : String) (bytes : ByteArray) :
    let f := (Client.boot (.recovered hint bytes)).files
    f.native = true ∧ f.next = 1 ∧ f.issued = 0 ∧ f.outbox = [] ∧
      f.lease = none ∧ f.binding = none := by
  simp only [Client.boot]
  split
  · next i _ =>
    cases hd : i.draft <;> simp only [Recovery.resume, hd, Option.map_none,
      Option.getD_none, Option.map_some, Option.getD_some, Recovery.resumeEntry, syncBar]
    repeat' first
      | exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      | split
  · split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

private theorem boot_step (seed : Bootstrap) : Allocation blank.files (Client.boot seed).files := by
  cases seed with
  | new => exact .same _
  | «open» name o =>
    simp only [Client.boot]
    repeat' first
      | exact send_after rfl rfl (.refl _)
      | split
  | recovered hint bytes =>
    obtain ⟨native, counter, _, jobs, _, _⟩ := recovered_start hint bytes
    exact ⟨native, .inl ⟨counter, by rw [jobs]; exact List.nil_sublist _⟩⟩

/-- Only the first delivery may bootstrap. A second bootstrap is rejected by
Runtime.documentStep. At the app boundary it would replace the entire model. -/
theorem receive_file (s : Model) (m : Message) :
    Allocation (match m with | .bootstrap _ => blank.files | _ => s.files)
      (Client.profile.receive s m).1.files := by
  cases m <;> simp only [Client.profile, Client.receiveFile, followEditor] <;> split
  all_goals first
    | exact boot_step _
    | exact closing _ _
    | exact withdrawn _
    | exact reply_step _ _ _
    | exact sent _ _

/-- Every retained ID is positive and below the next ID, in queue order. -/
structure Ordered (f : Files) : Prop where
  native : f.native = true
  positive : 0 < f.next
  limit : f.next ≤ 2^64
  sorted : f.outbox.Pairwise (fun a b => a.id < b.id)
  bounds : ∀ r ∈ f.outbox, 0 < r.id.toNat ∧ r.id.toNat < f.next

theorem Allocation.preserves {f g : Files} (h : Allocation f g) (ok : Ordered f) : Ordered g := by
  have pos := Nat.lt_of_lt_of_le ok.positive h.mono
  have nat := h.native.trans ok.native
  rcases h.change with ⟨same, sub⟩ | ⟨fits, next, jobs, cmd, sub, out⟩
  · refine ⟨nat, pos, same ▸ ok.limit, ok.sorted.sublist sub, ?_⟩
    rw [same]
    exact fun r hr => ok.bounds r (sub.subset hr)
  · have old := fun r hr => ok.bounds r (sub.subset hr)
    have sent := Files.enqueue_order { f with outbox := jobs } cmd fits (ok.sorted.sublist sub)
      (fun r hr => (old r hr).2)
    simp only [Files.enqueue, ite_eq_right (Nat.not_le.mpr fits)] at sent
    refine ⟨nat, pos, by omega, out ▸ sent.1, ?_⟩
    rw [next, out]
    intro r hr
    refine ⟨?_, sent.2.2 r hr⟩
    rcases List.mem_append.mp hr with h | h
    · exact (old _ h).1
    · obtain rfl := List.mem_singleton.mp h
      exact (show f.next.toUInt64.toNat = f.next from Nat.mod_eq_of_lt fits).symm ▸ ok.positive

/-- An actual app action, ordinary message, post-bootstrap document message
or consent withdrawal. The adapter can refresh presentation state and the
last published watermark between actions without allocating anything. -/
inductive Step (s : Model) : Model → Prop where
  | action (cfg : Runtime.Config) (a : Cairn.Action) : Step s ((documentApp cfg).update s a).1
  | ordinary (cfg : Runtime.Config) (m : Msg) : Step s ((documentApp cfg).receive s m).1
  | delivery (m : Message) (later : ∀ b, m ≠ .bootstrap b) : Step s (Client.profile.receive s m).1
  | revoke : Step s (withdraw s)
  | consent : Step s (checkConsent s)
  | refresh (t : Model) (same : t.files = s.files) : Step s t
  | issued (n : UInt64) : Step s { s with files.issued := n }
  | reveal : Step s { s with files.reveal := false }
  | clear : Step s { s with files.message := "" }

theorem Step.allocation {s t : Model} (h : Step s t) : Allocation s.files t.files := by
  cases h with
  | action cfg a => exact (update s a).files
  | ordinary => exact .same _
  | delivery m later =>
    have step := receive_file s m
    cases m with
    | bootstrap b => exact (later b rfl).elim
    | _ => exact step
  | revoke => exact withdrawn _
  | consent =>
    unfold checkConsent
    split
    · exact ⟨(withdrawn s).native, (withdrawn s).change⟩
    · exact .same _
  | refresh t same => rw [same]; exact .same _
  | issued | reveal | clear => exact ⟨rfl, .inl ⟨rfl, .refl _⟩⟩

inductive Steps (s : Model) : Model → Prop where
  | refl : Steps s s
  | more {t u : Model} (prev : Steps s t) (step : Step t u) : Steps s u

theorem Steps.mono {s t : Model} (steps : Steps s t) : s.files.next ≤ t.files.next := by
  induction steps with
  | refl => exact Nat.le_refl _
  | more _ step ih => exact Nat.le_trans ih step.allocation.mono

def Reachable (s : Model) :=
  ∃ b, Steps (Client.profile.receive blank (.bootstrap b)).1 s

theorem reachable_order {s : Model} (h : Reachable s) : Ordered s.files := by
  obtain ⟨b, steps⟩ := h
  induction steps with
  | refl =>
    have start : Ordered blank.files :=
      ⟨rfl, by decide, by decide, .nil, by simp only [blank, List.not_mem_nil, false_implies, implies_true]⟩
    exact (receive_file blank (.bootstrap b)).preserves start
  | more _ step ih => exact step.allocation.preserves ih

/-- No document control or panel result also emits a path request. -/
theorem native_only (cfg : Runtime.Config) (s : Model) (h : Reachable s) (a : Cairn.Action)
    (m : Msg) (doc : Message) :
    ids (documentApp cfg).initEffects = [] ∧
    ids ((documentApp cfg).update s a).2 = [] ∧ ids ((documentApp cfg).receive s m).2 = [] ∧
    ids (Client.profile.receive s doc).2 = [] := by
  refine ⟨rfl, ?_, rfl, ?_⟩
  · rcases (update s a).ordinary with ⟨_, none⟩ | ⟨legacy, _⟩
    · exact none
    · rw [(reachable_order h).native] at legacy; contradiction
  · have follow (t : Model) : ids (followEditor s (t, [])).2 = [] := by
      simp only [followEditor]
      split <;> rfl
    change ids (Client.receiveFile s doc).2 = []
    unfold Client.receiveFile
    exact follow _

/-- Any new member (including a release in response to a late panel)
consumes exactly the pre-step counter. Withdrawals leave holes, never reuse. -/
theorem Allocation.new_id {f g : Files} (h : Allocation f g) (r : Document.Request)
    (mem : r ∈ g.outbox) (new : r ∉ f.outbox) :
    r.id.toNat = f.next ∧ r.id.toNat < g.next := by
  rcases h.change with ⟨_, sub⟩ | ⟨fits, eq, jobs, c, sub, out⟩
  · exact (new (sub.subset mem)).elim
  rw [out] at mem
  have one := (List.mem_append.mp mem).resolve_left (fun x => new (sub.subset x))
  obtain rfl := List.mem_singleton.mp one
  change f.next.toUInt64.toNat = _ ∧ f.next.toUInt64.toNat < _
  rw [show f.next.toUInt64.toNat = f.next from Nat.mod_eq_of_lt fits, eq]
  exact ⟨rfl, Nat.lt_succ_self _⟩

theorem ids_increase {s t u v : Model} {r q : Document.Request}
    (a : Allocation s.files t.files) (first : r ∈ t.files.outbox) (new : r ∉ s.files.outbox)
    (steps : Steps t u) (b : Step u v) (last : q ∈ v.files.outbox) (fresh : q ∉ u.files.outbox) :
    r.id < q.id := by
  apply UInt64.lt_iff_toNat_lt.mpr
  rw [(b.allocation.new_id q last fresh).1]
  exact Nat.lt_of_lt_of_le (a.new_id r first new).2 steps.mono

/-- Save and Save As issue exactly the command selected by the live lease.
The destination picker itself needs an ID. A later accept, write or
promotion gets its own ID through receive_file. Encoding may fail. -/
theorem save_dispatch (cfg : Runtime.Config) (s : Model) (reachable : Reachable s) (copy : Bool)
    (enabled : (if copy then saveAsEnabled s else saveEnabled s) = true)
    (bytes : ByteArray) (enc : Workbook.encode s.book.current = .ok bytes) :
    let ref := scopedRef s (if copy then ⟨60,0⟩ else saveRef)
    let t := ((documentApp cfg).update s (.press ref)).1
    t.files.saving = some ⟨s.doc.revision, bytes, none, none, false⟩ ∧
    Workbook.decode bytes = .ok s.book.current ∧
    s.files.issuedOnce t.files (s.files.saveCommand copy none bytes) ∧
    s.files.next.toUInt64.toNat = s.files.next ∧
    ∀ r ∈ s.files.outbox, r.id.toNat < s.files.next := by
  have ok := reachable_order reachable
  have idle : s.files.idle = true := by
    cases copy <;> simp only [saveEnabled, saveAsEnabled, ok.native, Bool.not_true,
      Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true] at enabled
    · exact enabled.1.1.1
    · exact enabled.1.2
  have route : (documentApp cfg).update s (.press (scopedRef s (if copy then ⟨60,0⟩ else saveRef))) =
      requestSave s copy := by
    cases copy
    · change (if saveWorksheet.enabled s (scopedRef s saveRef).key then
        requestSave s false else (s, [])) = _
      exact ite_eq_left (by simp only [saveWorksheet.enabled, BEq.rfl, Bool.and_true]; exact enabled)
    · change (if saveAs.enabled s (scopedRef s ⟨60,0⟩).key then requestSave s true else (s, [])) = _
      exact ite_eq_left (by simp only [saveAs.enabled, BEq.rfl, Bool.and_true]; exact enabled)
  obtain ⟨frozen, decoded, issued⟩ := ((capture_save s copy).2 ok.native).2 bytes enc
  dsimp only
  rw [route]
  have fits : s.files.next < 2^64 - 1024 := by
    simp only [Files.idle, Files.available, Bool.and_eq_true, decide_eq_true_eq] at idle
    exact idle.1.1.1.2
  exact ⟨frozen, decoded, issued idle,
    Nat.mod_eq_of_lt (by change s.files.next < 2^64; omega), fun r hr => (ok.bounds r hr).2⟩


/-! Publication is separate from allocation. World ignores repeats and
can suppress a withdrawn attempt. Carry its actual high-water mark through
arbitrary batch boundaries so the next Save cannot collide with it. -/

private theorem publish_bound (limit : Nat) (jobs : List Document.Request)
    (below : ∀ r ∈ jobs, r.id.toNat < limit) (acc : Document.World × List Document.Request)
    (prior : acc.1.issued.toNat < limit) :
    (jobs.foldl Document.World.issue acc).1.issued.toNat < limit := by
  induction jobs generalizing acc with
  | nil => exact prior
  | cons r rs ih =>
    apply ih (fun q hq => below q (List.mem_cons_of_mem _ hq))
    unfold Document.World.issue
    dsimp only
    split
    · exact prior
    · split <;> exact below r (List.mem_cons_self ..)

/-- Track the issued ID across presentations. Between them the document
World may change pending keys and leases while keeping this ID. This is
an app-level trace, abstracting over routing, layout and wire encoding. -/
inductive At : Model → UInt64 → Prop where
  | boot (b : Bootstrap) : At (Client.profile.receive blank (.bootstrap b)).1 0
  | more {s t : Model} {n : UInt64} (prev : At s n) (step : Step s t) : At t n
  | publish {s : Model} (w : Document.World) (prev : At s w.issued) :
      At s (w.publish (Client.profile.present s).requests).1.issued

theorem At.fresh {s : Model} {n : UInt64} (h : At s n) :
    Reachable s ∧ n.toNat < s.files.next := by
  induction h with
  | boot b =>
    have start : Reachable (Client.profile.receive blank (.bootstrap b)).1 := ⟨b, .refl⟩
    exact ⟨start, (reachable_order start).positive⟩
  | more _ step ih =>
    obtain ⟨⟨b, path⟩, lt⟩ := ih
    exact ⟨⟨b, .more path step⟩, Nat.lt_of_lt_of_le lt step.allocation.mono⟩
  | publish w _ ih =>
    have ok := reachable_order ih.1
    exact ⟨ih.1, publish_bound _ _ (fun r hr => (ok.bounds r hr).2) (w, []) ih.2⟩

/-- When the result of this press is presented, World actually publishes
its write or destination request. No liveness claim about a later batch
or the host completing that command. -/
theorem save_published (cfg : Runtime.Config) (s : Model) (w : Document.World)
    (path : At s w.issued) (copy : Bool)
    (enabled : (if copy then saveAsEnabled s else saveEnabled s) = true)
    (bytes : ByteArray) (enc : Workbook.encode s.book.current = .ok bytes) :
    let ref := scopedRef s (if copy then ⟨60,0⟩ else saveRef)
    let t := ((documentApp cfg).update s (.press ref)).1
    let job : Document.Request := ⟨s.files.next.toUInt64, s.files.saveCommand copy none bytes⟩
    (w.publish (Client.profile.present t).requests).2 =
      (w.publish (Client.profile.present s).requests).2 ++ [job] := by
  obtain ⟨reachable, lt⟩ := path.fresh
  obtain ⟨_, _, issued, fits, below⟩ := save_dispatch cfg s reachable copy enabled bytes enc
  let acc := s.files.outbox.foldl Document.World.issue (w, [])
  have fresh : ¬s.files.next.toUInt64 ≤ acc.1.issued := by
    have bound : acc.1.issued.toNat < s.files.next := publish_bound _ _ below (w, []) lt
    rw [UInt64.le_iff_toNat_le, fits]
    exact Nat.not_le.mpr bound
  have live : (s.files.saveCommand copy none bytes).target.attempt = none := by
    cases copy <;> cases h : s.files.lease <;> simp only [Files.saveCommand, h] <;> rfl
  simp only [Client.profile, Client.status, issued.1, Document.World.publish,
    List.foldl_append, List.foldl_cons, List.foldl_nil]
  change (Document.World.issue acc _).2.reverse = acc.2.reverse ++ _
  simp only [Document.World.issue, ite_eq_right fresh, Document.Request.key, live, Option.any_none,
    Bool.false_eq_true, ↓reduceIte, List.reverse_cons]

end Sheet.Desktop.Tests.Requests
