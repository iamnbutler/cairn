module

public import Cairn.Document

/-! Round trips for every representable record, including the compiled frame
path, plus admission and final-state properties of the ABI. -/

@[expose] public section
namespace Cairn.Document
open Wire

def Observation.Fits (o : Observation) : Prop := ∀ b ∈ o.bytes, FitsBytes b

def Bootstrap.Fits : Bootstrap → Prop
  | .new n => FitsStr n
  | .open n o => FitsStr n ∧ o.Fits
  | .recovered n b => FitsStr n ∧ FitsBytes b

def Outcome.Fits : Outcome → Prop
  | .staged n o => FitsStr n ∧ o.Fits
  | .observed o => o.Fits
  | _ => True

def Input.Fits : Input → Prop
  | .input e => fitsEvent e = true
  | .document (.bootstrap s) => s.Fits
  | .document (.reply _ o) => o.Fits
  | .document (.abandoned _) => False
  | _ => True

def Command.Fits : Command → Prop
  | .confirm _ n | .destination _ _ n => FitsStr n
  | .write _ b => FitsBytes b
  | _ => True

structure Output.Fits (o : Output) : Prop where
  title : FitsStr o.status.title
  count : FitsU32 o.status.requests.length
  requests : ∀ r ∈ o.status.requests, r.command.Fits
  frame : fitsFrame o.frame = true
  size : Dec.SizeOk o.frame

namespace Read
open Dec

theorem token_enc (x : UInt64) (r : List UInt8) :
    token (Write.token x ++ r) = some (x, r) := by
  have hx : FitsU64 x.toNat := x.toNat_lt
  simp only [token, Write.token, bind_apply, u64_enc hx, UInt64.ofNat_toNat, pure_apply]

theorem opt_enc {α : Type} {get : Dec α} {put : α → List UInt8} (x : Option α)
    (h : ∀ a ∈ x, ∀ r, get (put a ++ r) = some (a, r)) (r : List UInt8) :
    opt get (Write.opt put x ++ r) = some (x, r) := by
  cases x with
  | none => rfl
  | some a =>
    change (get >>= fun v => pure (some v) : Dec (Option α)) (put a ++ r) = _
    simp only [bind_apply, h a rfl, pure_apply]

theorem attempt_enc (x : Attempt) (r : List UInt8) :
    attempt (Write.attempt x ++ r) = some (x, r) := by
  rcases x with ⟨i, s⟩
  cases s <;> simp only [attempt, Write.attempt, List.append_assoc, bind_apply, token_enc,
    bool_enc] <;> rfl

theorem observation_enc {o : Observation} (h : o.Fits) (r : List UInt8) :
    observation (Write.observation o ++ r) = some (o, r) := by
  simp only [observation, Write.observation, List.append_assoc, bind_apply, token_enc,
    opt_enc o.bytes (fun a ha => bytes_enc (h a ha)), pure_apply]

theorem bootstrap_enc {x : Bootstrap} (h : x.Fits) (r : List UInt8) :
    bootstrap (Write.bootstrap x ++ r) = some (x, r) := by
  cases x with
  | new n => simp only [bootstrap, Write.bootstrap, List.cons_append, bind_apply, byte_cons,
      str_enc (show FitsStr n from h), pure_apply]
  | «open» n o =>
    simp only [Bootstrap.Fits] at h
    simp only [bootstrap, Write.bootstrap, List.cons_append, List.append_assoc, bind_apply,
      byte_cons, str_enc h.1, observation_enc h.2, pure_apply]
  | recovered n b =>
    simp only [Bootstrap.Fits] at h
    simp only [bootstrap, Write.bootstrap, List.cons_append, List.append_assoc, bind_apply,
      byte_cons, str_enc h.1, bytes_enc h.2, pure_apply]

theorem failure_enc (x : Failure) (r : List UInt8) :
    failure (Write.failure x ++ r) = some (x, r) := by
  cases x with
  | owned i => simp only [failure, Write.failure, List.cons_append, bind_apply, byte_cons,
      token_enc, pure_apply]
  | io c =>
    have h : FitsU32 c.toUInt32.toNat := c.toUInt32.toNat_lt
    simp only [failure, Write.failure, List.cons_append, bind_apply, byte_cons, u32_enc h,
      UInt32.ofNat_toNat, pure_apply]
    rfl
  | _ => rfl

theorem outcome_enc {x : Outcome} (h : x.Fits) (r : List UInt8) :
    outcome (Write.outcome x ++ r) = some (x, r) := by
  cases x with
  | staged n o =>
    simp only [Outcome.Fits] at h
    simp only [outcome, Write.outcome, List.cons_append, List.append_assoc, bind_apply,
      byte_cons, str_enc h.1, observation_enc h.2, pure_apply]
  | observed o => simp only [outcome, Write.outcome, List.cons_append, bind_apply, byte_cons,
      observation_enc (show o.Fits from h), pure_apply]
  | choice c => cases c <;> rfl
  | released | cancelled => rfl
  | spawned _ | advanced _ | failed _ =>
    simp only [outcome, Write.outcome, List.cons_append, bind_apply, byte_cons, token_enc,
      failure_enc, pure_apply]

theorem target_enc (x : Target) (r : List UInt8) :
    target (Write.target x ++ r) = some (x, r) := by
  cases x with
  | new | «open» => rfl
  | destination l a =>
    simp only [target, Write.target, List.cons_append, List.append_assoc, bind_apply, byte_cons,
      opt_enc l (fun i _ => token_enc i), opt_enc a (fun b _ => attempt_enc b), pure_apply]
  | confirm a => simp only [target, Write.target, List.cons_append, bind_apply, byte_cons,
      attempt_enc, pure_apply]
  | file f l => cases f <;> simp only [target, Write.target, Write.fileCode, List.cons_append,
      bind_apply, byte_cons, token_enc, pure_apply]

theorem key_enc (x : Key) (r : List UInt8) :
    key (Write.key x ++ r) = some (x, r) := by
  simp only [key, Write.key, List.append_assoc, bind_apply, token_enc, target_enc, pure_apply]

theorem ordinary_enc {e : Event} (h : fitsEvent e = true) (r : List UInt8) :
    ordinary (Enc.event e ++ r) = some (e, r) := by
  simp only [ordinary, event_enc h, Option.bind_eq_bind, Option.bind_some, List.take_left', BEq.rfl]
  rfl

theorem input_enc {x : Input} (h : x.Fits) (r : List UInt8) :
    input (Write.input x ++ r) = some (x, r) := by
  cases x with
  | input e => simp only [input, Write.input, List.cons_append, bind_apply, byte_cons,
      ordinary_enc (show fitsEvent e = true from h), pure_apply]
  | document m =>
    cases m with
    | abandoned _ => exact False.elim h
    | bootstrap b => simp only [input, Write.input, List.cons_append, bind_apply, byte_cons,
        bootstrap_enc (show b.Fits from h), pure_apply]
    | close _ | revoke _ => simp only [input, Write.input, List.cons_append, bind_apply,
        byte_cons, attempt_enc, pure_apply]
    | reply k o => simp only [input, Write.input, List.cons_append, List.append_assoc,
        bind_apply, byte_cons, key_enc, outcome_enc (show o.Fits from h), pure_apply]

theorem batch_enc (s : UInt64) (xs : List Input) (h : ∀ x ∈ xs, x.Fits)
    (hn : FitsU32 xs.length) (r : List UInt8) :
    batch (Write.batch s xs ++ r) = some ((s, xs), r) := by
  simp only [batch, Write.batch, List.append_assoc, bind_apply, expect_enc, token_enc,
    u32_enc hn, count_enc xs (fun e he => input_enc (h e he)), pure_apply]

theorem command_enc {c : Command} (h : c.Fits) (r : List UInt8) :
    command c.target (Write.payload c ++ r) = some (c, r) := by
  cases c with
  | destination _ _ n | confirm _ n =>
    simp only [command, Command.target, Write.payload, bind_apply, str_enc (show FitsStr n from h),
      pure_apply]
  | write l b =>
    simp only [command, Command.target, Write.payload, bind_apply, bytes_enc (show FitsBytes b from h),
      pure_apply]
  | _ => rfl

theorem request_enc {x : Request} (h : x.command.Fits) (r : List UInt8) :
    request (Write.request x ++ r) = some (x, r) := by
  simp only [request, Write.request, List.append_assoc, bind_apply, key_enc, Request.key,
    command_enc h, pure_apply]

theorem vote_enc (v : Attempt × CloseDecision) (r : List UInt8) :
    vote (Write.vote v ++ r) = some (v, r) := by
  rcases v with ⟨a,d⟩
  cases d <;> simp only [vote, Write.vote, List.append_assoc, bind_apply, attempt_enc] <;> rfl

theorem output_enc {o : Output} (h : o.Fits) (r : List UInt8) :
    output ((Write.header o ++ o.status.requests.flatMap Write.request ++ Enc.frame o.frame) ++ r)
      = some (o, r) := by
  simp only [output, Write.header, List.append_assoc, bind_apply, expect_enc, token_enc,
    str_enc h.title, bool_enc, opt_enc o.status.binding (fun i _ => token_enc i),
    opt_enc o.vote (fun v _ => vote_enc v), u32_enc h.count,
    count_enc o.status.requests (fun q hq => request_enc (h.requests q hq)),
    Enc.frame, frameWithClose_enc none h.frame h.size, pure_apply]

end Read

theorem decodeBatch_encodeBatch (s : UInt64) (xs : List Input) (h : ∀ x ∈ xs, x.Fits)
    (hn : FitsU32 xs.length) : decodeBatch (encodeBatch s xs) = some (s, xs) := by
  simp only [decodeBatch, encodeBatch, List.toList_toArray]
  exact Dec.run_enc (Read.batch_enc s xs h hn [])

theorem decodeOutput_encodeOutput {o : Output} (h : o.Fits) :
    decodeOutput (encodeOutput o) = some o := by
  simp only [decodeOutput, encodeOutput, encodeRequests, encodeFrame, ByteArray.data_append,
    Array.toList_append]
  exact Dec.run_enc (Read.output_enc h [])

theorem compiled_output (o : Output) :
    putRequests ⟨(Write.header o).toArray⟩ o.status.requests ++ Put.frame o.frame =
      encodeOutput o := by
  rw [encodeOutput, encodeRequests_eq_put, encodeFrame_eq_put]

theorem wrong_key (w : World) (k : Key) (o : Outcome) (h : w.pending.contains k = false) :
    w.admit (.reply k o) = none := by
  simp only [World.admit, h, Bool.false_and]
  rfl

theorem wrong_operation (w : World) (k : Key) (o : Outcome) (h : o.answers k.target = false) :
    w.admit (.reply k o) = none := by
  simp only [World.admit, h, Bool.and_false]
  rfl

theorem old_attempt (w : World) (a : Attempt) (h : ¬ w.latest < a.id) :
    w.admit (.close a) = none := by
  simp only [World.admit, guard, h, ↓reduceIte]
  rfl

theorem same_publication (w : World) (r : Request) (h : r.id ≤ w.issued) :
    w.publish [r] = (w, []) := by
  simp only [World.publish, List.foldl_cons, List.foldl_nil, World.issue, h, ↓reduceIte,
    List.reverse_nil]

/-- The vote, title, edited bit, binding and rendered tree use one final state.
The request list has already been filtered by World.publish. -/
theorem final_state {S : Type} (p : Profile S) (s : Session S)
    (hv : s.valid = true) (hi : s.id ≠ 0) (h : (Runtime.documentOutput p s).Fits) :
    decodeOutput (Runtime.documentFrameBytes p s) = some
      ⟨s.id, { p.present s.state.app with requests := s.requests },
        s.world.active.map (fun a => (a, p.decideClose s.state.app a)),
        Runtime.frame Frame.boundary s.state⟩ := by
  simp only [Runtime.documentFrameBytes, hv, bne_iff_ne.mpr hi, Bool.and_self, ↓reduceIte]
  exact decodeOutput_encodeOutput h

end Cairn.Document
