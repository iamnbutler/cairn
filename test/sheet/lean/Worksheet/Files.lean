module
public import Cairn.Document
public import Sheet.Workbook

/-! File authority never enters the workbook, the editor or their history. -/
@[expose] public section
namespace Sheet.Desktop
open Cairn Document

structure Draft where
  revision : Nat
  control : ControlRef
  text : String
  marked : Option (Nat × Nat)
  selection : Selection
  editing : Bool
  proposal : Option Selection
deriving BEq

structure Consent where
  attempt : Attempt
  draft : Draft
  discard : Bool := false
deriving BEq

structure Frozen where
  revision : Nat
  bytes : ByteArray
  closing : Option Attempt
  destination : Option String := none
  projected : Bool := false
deriving BEq

structure Files where
  /-- The ordinary deterministic regression machine never crosses the document ABI. -/
  native : Bool := false
  name : String := "Untitled"
  lease : Option Lease := none
  binding : Option Lease := none
  next : Nat := 1
  issued : UInt64 := 0
  outbox : List Document.Request := []
  saving : Option Frozen := none
  loading : Option (String × ByteArray × Workbook.Book) := none
  starting : Bool := false
  consent : Option Consent := none
  message : String := ""
  blocked : Bool := false
  reveal : Bool := false
  different : Bool := false
deriving BEq

instance : Repr Files where
  reprPrec f _ := repr (f.next, f.outbox.length)

namespace Files

def enqueue (f : Files) (c : Command) : Files :=
  if f.next ≥ 2^64 then { f with blocked := true, consent := none, message := "Request limit reached" }
  else { f with next := f.next + 1, outbox := f.outbox ++ [⟨f.next.toUInt64, c⟩] }

theorem enqueue_order (f : Files) (c : Command) (fits : f.next < 2^64)
    (ordered : f.outbox.Pairwise (fun a b => a.id < b.id))
    (fresh : ∀ r ∈ f.outbox, r.id.toNat < f.next) :
    (f.enqueue c).outbox.Pairwise (fun a b => a.id < b.id) ∧
    (f.enqueue c).next = f.next + 1 ∧
    (∀ r ∈ (f.enqueue c).outbox, r.id.toNat < (f.enqueue c).next) := by
  have n : f.next.toUInt64.toNat = f.next := Nat.mod_eq_of_lt fits
  simp only [enqueue, ite_eq_right (Nat.not_le.mpr fits), List.pairwise_append, List.mem_singleton,
    List.pairwise_singleton, true_and, forall_eq, ordered, List.mem_append]
  constructor
  · intro r hr
    exact UInt64.lt_iff_toNat_lt.mpr (n.symm ▸ fresh r hr : r.id.toNat < f.next.toUInt64.toNat)
  · intro r hr
    rcases hr with h | rfl
    · exact Nat.lt_succ_of_lt (fresh r h)
    · change f.next.toUInt64.toNat < f.next + 1; omega

def available (f : Files) :=
  !f.starting && f.consent.isNone && f.next < 2^64 - 1024 && f.outbox.length < 64

def reading (f : Files) := f.loading.isSome || f.outbox.any fun r =>
  match r.command with
  | .reread _ | .recheck _ => true
  | _ => false

def busy (f : Files) := f.outbox.any fun r =>
  match r.command with
  | .open | .new => false
  | _ => true

def idle (f : Files) := f.available && !f.busy && !f.blocked

def issuedOnce (f t : Files) (c : Command) : Prop :=
  t.outbox = f.outbox ++ [⟨f.next.toUInt64, c⟩] ∧ t.next = f.next + 1

theorem enqueue_exact (f : Files) (c : Command) (h : f.idle) : issuedOnce f (f.enqueue c) c := by
  simp only [idle, available, Bool.and_eq_true, decide_eq_true_eq] at h
  have fits : f.next < 2^64 - 1024 := h.1.1.1.2
  rw [enqueue, ite_eq_right (show ¬f.next ≥ 2^64 by omega)]
  exact ⟨rfl, rfl⟩

def saveCommand (f : Files) (copy : Bool) (a : Option Attempt) (bytes : ByteArray) : Command :=
  match copy, f.lease with
  | false, some l => .write l bytes
  | _, _ => .destination f.lease a (if f.binding.isSome then f.name else "Untitled.sheet")

/-- A clean Save As still carries the full bytes. No path is a capability. -/
def freeze (f : Files) (copy : Bool) (a : Option Attempt) (revision : Nat) (b : Workbook.Book)
    (projected := false) : Files :=
  match Workbook.encode b with
  | .error e => { f with message := e.message, consent := none }
  | .ok bytes =>
    let cmd := f.saveCommand copy a bytes
    { f.enqueue cmd with saving := some ⟨revision, bytes, a, none, projected⟩, message := "" }

theorem freeze_snapshot (f : Files) (copy : Bool) (a : Option Attempt) (rev : Nat)
    (b : Workbook.Book) (bytes : ByteArray) (ok : Workbook.encode b = .ok bytes) :
    (f.freeze copy a rev b).saving = some ⟨rev, bytes, a, none, false⟩ ∧ Workbook.decode bytes = .ok b ∧
    (f.idle → issuedOnce f (f.freeze copy a rev b) (f.saveCommand copy a bytes)) := by
  simp only [freeze, ok]
  exact ⟨True.intro, Workbook.decode_encode b bytes ok, fun h => f.enqueue_exact _ h⟩

end Files
end Sheet.Desktop
