module

public import Cairn.Input
public import Cairn.Frame.Bytes

/-! # Saving one document

Keep one `DocumentSave` per document and thread it through the session. Start with a
known clean baseline (`loaded`). Pass every change, including undo, to `edit`. Undo history
holds content only. Restoring an earlier save state would also rewind the ticket counter.

Save sends a snapshot only when dirty and idle. Repeated presses while pending do nothing,
even after edits. After a failure or an intervening edit, press Save again for the latest
revision. A missing reply leaves the write pending. See docs/trusted.md for the host contract.
-/

@[expose] public section

namespace Cairn

/-- The immutable bytes sent under a request id, tagged with their source revision. -/
structure DocumentSave.Snapshot where
  ticket : Nat
  revision : Nat
  bytes : ByteArray
deriving Repr, DecidableEq

/-- One path and one writer. Use `loaded`, `edit`, `save` and `receive` to advance the state.

```lean
example :
    (let doc := DocumentSave.loaded "note.txt" ""
     let (writing, effects) := (doc.edit "A").save String.toUTF8 7
     -- Return effects to Cairn. Here Msg.reply 7 .done arrives after another edit.
     let doc := (writing.edit "B").receive 7 .done
     effects.length == 1 && doc.dirty && !doc.canClose) = true := by decide +kernel
```
-/
structure DocumentSave (α : Type) where
  path : String
  content : α
  revision : Nat
  /-- Revision of the baseline or the last acknowledged write. -/
  saved : Nat
  /-- Lower bound on the next request id, including retries of the same revision. -/
  nextTicket : Nat
  inFlight : Option DocumentSave.Snapshot
  saved_le : saved ≤ revision
  bounds : ∀ s, inFlight = some s →
    saved < s.revision ∧ s.revision ≤ revision ∧ s.ticket < nextTicket
deriving Repr, DecidableEq

namespace DocumentSave
variable {α : Type}

/-- The starting value already reflects this file. For new unsaved content call `edit`. -/
def loaded (path : String) (content : α) : DocumentSave α :=
  ⟨path, content, 0, 0, 0, none, Nat.le_refl _, by intro s h; contradiction⟩

def dirty (d : DocumentSave α) : Bool := decide (d.saved < d.revision)

def pending (d : DocumentSave α) : Bool := d.inFlight.isSome

/-- No unacknowledged edits and no outstanding write. This says nothing about crash recovery. -/
def canClose (d : DocumentSave α) : Bool := !d.dirty && !d.pending

/-- Install a new revision even if `content` equals some earlier value. -/
def edit (d : DocumentSave α) (content : α) : DocumentSave α :=
  { d with content, revision := d.revision + 1, saved_le := Nat.le_succ_of_le d.saved_le
           bounds := fun s h =>
             let ⟨lo, hi, t⟩ := d.bounds s h
             ⟨lo, Nat.le_succ_of_le hi, t⟩ }

/-- Supply a fresh id from the app-wide increasing request counter. With no other requests,
use `d.nextTicket`. Old and out-of-range ids issue nothing, so exhaustion cannot wrap. -/
def save (d : DocumentSave α) (encode : α → ByteArray) (ticket : Nat) :
    DocumentSave α × List Effect :=
  if h : d.saved < d.revision ∧ d.inFlight = none ∧ d.nextTicket ≤ ticket ∧ Wire.FitsU32 ticket then
    let s : Snapshot := ⟨ticket, d.revision, encode d.content⟩
    ({ d with inFlight := some s, nextTicket := ticket + 1
              bounds := by
                intro x hx
                cases Option.some.inj hx
                exact ⟨h.1, Nat.le_refl _, Nat.lt_succ_self _⟩ },
     [.request ticket (.writeFile d.path s.bytes)])
  else (d, [])

/-- Feed the id and result of `Msg.reply`. Only the matching write can finish. -/
def receive (d : DocumentSave α) (ticket : Nat) (r : Reply) : DocumentSave α :=
  match h : d.inFlight with
  | none => d
  | some s =>
    if ticket ≠ s.ticket then d else
    match r with
    | .done => { d with saved := s.revision, inFlight := none
                        saved_le := (d.bounds s h).2.1, bounds := by intro x hx; contradiction }
    | .failed .. => { d with inFlight := none, bounds := by intro x hx; contradiction }
    | _ => d

/-! ## Safety -/

variable (d : DocumentSave α)

theorem canClose_iff :
    d.canClose = true ↔ d.saved = d.revision ∧ d.inFlight = none := by
  have := d.saved_le
  simp only [canClose, dirty, pending, Bool.and_eq_true, Bool.not_eq_true',
    decide_eq_false_iff_not, Option.isSome_eq_false_iff, Option.isNone_iff_eq_none]
  exact and_congr_left' (by omega)

theorem edit_fresh (value : α) :
    (d.edit value).revision = d.revision + 1 ∧ (d.edit value).dirty = true ∧
    (d.edit value).inFlight = d.inFlight := by
  exact ⟨rfl, decide_eq_true (Nat.lt_succ_of_le d.saved_le), rfl⟩

variable (encode : α → ByteArray) (ticket : Nat)

/-- No second request, even if the document has changed since the first. -/
theorem save_pending (h : d.pending = true) : d.save encode ticket = (d, []) := by
  unfold save
  split
  · next hs => simp only [pending, hs.2.1, Option.isSome_none, Bool.false_eq_true] at h
  · rfl

/-- Asking to save never acknowledges an edit or changes the live document. -/
theorem save_preserves :
    (d.save encode ticket).1.saved = d.saved ∧
    (d.save encode ticket).1.revision = d.revision ∧
    (d.save encode ticket).1.content = d.content := by
  unfold save
  split <;> exact ⟨rfl, rfl, rfl⟩

/-- The effect carries precisely the bytes frozen under this revision and request id. -/
theorem save_snapshot (sent : (d.save encode ticket).2 ≠ []) :
    d.inFlight = none ∧ d.nextTicket ≤ ticket ∧ Wire.FitsU32 ticket ∧
    (d.save encode ticket).1.nextTicket = ticket + 1 ∧
    (d.save encode ticket).1.inFlight = some ⟨ticket, d.revision, encode d.content⟩ ∧
    (d.save encode ticket).2 = [.request ticket (.writeFile d.path (encode d.content))] := by
  unfold save at *
  split
  · next h => exact ⟨h.2.1, h.2.2.1, h.2.2.2, rfl, rfl, rfl⟩
  · next h => exact False.elim (sent (by rw [dite_eq_right h]))

/-- A late, duplicate, or unrelated reply leaves the entire state alone. -/
theorem receive_stale (r : Reply) (h : d.inFlight.map (·.ticket) ≠ some ticket) :
    d.receive ticket r = d := by
  unfold receive
  split
  · rfl
  · next s hs =>
    have ne : ticket ≠ s.ticket := fun e => h (by rw [hs, e]; rfl)
    rw [ite_eq_left ne]

/-- No reply can move the acknowledgement without both a matching ticket and success. -/
theorem only_success (r : Reply) (changed : (d.receive ticket r).saved ≠ d.saved) :
    r = .done ∧ d.inFlight.map (·.ticket) = some ticket := by
  unfold receive at changed
  split at changed
  · exact False.elim (changed rfl)
  · next s hs =>
    split at changed
    · exact False.elim (changed rfl)
    · next matchId =>
      have eq := Decidable.of_not_not matchId
      cases r <;> first | exact False.elim (changed rfl) | exact ⟨rfl, by rw [hs, eq]; rfl⟩

/-- An arbitrary session fragment, including refused saves and spurious replies. -/
inductive Steps (start : DocumentSave α) : DocumentSave α → Prop where
  | refl : Steps start start
  | edit {x} (prev : Steps start x) (v : α) : Steps start (x.edit v)
  | save {x} (prev : Steps start x) (enc : α → ByteArray) (id : Nat) :
      Steps start (x.save enc id).1
  | receive {x} (prev : Steps start x) (id : Nat) (r : Reply) :
      Steps start (x.receive id r)

theorem Steps.nextTicket_mono {a b : DocumentSave α} (steps : Steps a b) :
    a.nextTicket ≤ b.nextTicket := by
  induction steps with
  | refl => exact Nat.le_refl _
  | edit _ _ ih => exact ih
  | save _ _ _ ih =>
    unfold DocumentSave.save
    split
    · next h => exact Nat.le_succ_of_le (Nat.le_trans ih h.2.2.1)
    · exact ih
  | receive _ _ _ ih =>
    unfold DocumentSave.receive
    split
    · exact ih
    · split
      · exact ih
      · split <;> exact ih

/-- Any two writes in the session have strictly increasing tickets, including retries. -/
theorem tickets_increase {later : DocumentSave α} {enc : α → ByteArray} {id : Nat}
    (sent : (d.save encode ticket).2 ≠ [])
    (between : Steps (d.save encode ticket).1 later) (again : (later.save enc id).2 ≠ []) :
    ticket < id := by
  have mono := between.nextTicket_mono
  rw [(d.save_snapshot encode ticket sent).2.2.2.1] at mono
  exact Nat.le_trans mono (later.save_snapshot enc id again).2.1

variable (s : Snapshot) (hs : d.inFlight = some s)
include hs

/-- Exactly the revision sent is acknowledged. The live content never rolls back. -/
theorem receive_done :
    (d.receive s.ticket .done).saved = s.revision ∧
    (d.receive s.ticket .done).revision = d.revision ∧
    (d.receive s.ticket .done).content = d.content ∧
    (d.receive s.ticket .done).inFlight = none := by
  cases d
  cases hs
  simp only [receive, ne_eq, not_true_eq_false, ↓reduceIte, and_self]

theorem done_canClose_iff :
    (d.receive s.ticket .done).canClose = true ↔ s.revision = d.revision := by
  obtain ⟨saved, rev, _, idle⟩ := d.receive_done s hs
  rw [canClose_iff, saved, rev, idle, and_iff_left rfl]

/-- Any intervening edit, including undo back to identical bytes, needs another save. -/
theorem old_success (older : s.revision < d.revision) :
    (d.receive s.ticket .done).dirty = true ∧ (d.receive s.ticket .done).canClose = false := by
  obtain ⟨saved, rev, _, _⟩ := d.receive_done s hs
  have dirty' : (d.receive s.ticket .done).dirty = true := by
    rw [dirty, saved, rev]
    exact decide_eq_true older
  exact ⟨dirty', by rw [canClose, dirty']; rfl⟩

/-- Failure frees the slot and leaves all edits unacknowledged. -/
theorem receive_failed (f : Fault) (msg : String) :
    (d.receive s.ticket (.failed f msg)).dirty = true ∧
    d.receive s.ticket (.failed f msg) =
      { d with inFlight := none, bounds := by intro x hx; contradiction } := by
  have lt := Nat.lt_of_lt_of_le (d.bounds s hs).1 (d.bounds s hs).2.1
  cases d
  cases hs
  simp only [receive, ne_eq, not_true_eq_false, ↓reduceIte, and_true]
  exact decide_eq_true lt

/-- A fresh ticket after failure sends the latest content, including any intervening edits. -/
theorem retry_after_failure (f : Fault) (msg : String)
    (fresh : d.nextTicket ≤ ticket) (fits : Wire.FitsU32 ticket) :
    ((d.receive s.ticket (.failed f msg)).save encode ticket).2 =
      [.request ticket (.writeFile d.path (encode d.content))] := by
  have lt := Nat.lt_of_lt_of_le (d.bounds s hs).1 (d.bounds s hs).2.1
  rw [(d.receive_failed s hs f msg).2]
  unfold save
  rw [dite_eq_left ⟨lt, rfl, fresh, fits⟩]

end DocumentSave
end Cairn
