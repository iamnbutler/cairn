module

public import Cairn.Document.Types

/-! Per-incarnation admission. Session, request, attempt and lease numbers
belong to separate namespaces. Only the adapter can turn a lease into a file. -/

@[expose] public section
namespace Cairn.Document

def Target.attempt : Target → Option Attempt
  | .confirm a | .destination _ (some a) => some a
  | _ => none

def Outcome.answers (o : Outcome) (t : Target) : Bool :=
  match t, o with
  | _, .failed _ => true
  | .new, .spawned s | .open, .spawned s => s != 0
  | .open, .cancelled | .destination .., .cancelled | .confirm _, .cancelled => true
  | .destination .., .staged .. | .confirm _, .choice _ => true
  | .file .release _, .released | .file .releaseUnsupported _, .released
  | .file .releaseOversize _, .released | .file .reread _, .observed _ => true
  | .file .release _, _ | .file .releaseUnsupported _, _ | .file .releaseOversize _, _ | .file .reread _, _ => false
  | .file .., .advanced _ => true
  | _, _ => false

def Outcome.generation : Outcome → Option Lease
  | .observed o | .staged _ o => some o.lease
  | .advanced l => some l
  | _ => none

structure World where
  latest : UInt64 := 0
  active : Option Attempt := none
  /-- The adapter assigns and enqueues all lease-bearing completions in one
  serial order, even for stale panels. An older receipt cannot authorize cleanup. -/
  generation : Lease := 0
  issued : UInt64 := 0
  pending : List Key := []
deriving DecidableEq

namespace World

/-- Forget old confirmations. A destination may already have reserved a
candidate, so retain its key until its terminal response. File operations
(including a write during close) have no dependency on close consent. -/
def replace (w : World) (a : Option Attempt) : World :=
  { w with active := a, pending := w.pending.filter fun k =>
    match k.target with | .confirm _ => false | _ => true }

def admit (w : World) (m : Message) : Option (World × Option Message) := do
  match m with
  | .close a =>
    guard (w.latest < a.id)
    return ({ w.replace (some a) with latest := a.id }, some m)
  | .revoke a =>
    guard (w.active == some a)
    return (w.replace none, some m)
  | .reply k o =>
    guard (w.pending.contains k && o.answers k.target)
    let g := o.generation
    guard (g.all (w.generation < ·))
    let next := { w with pending := w.pending.erase k, generation := g.getD w.generation }
    if k.target.attempt.any (fun a => w.active != some a) then
      return (next, match o with
        | .staged _ obs => some (.abandoned obs.lease)
        | _ => none)
    return (next, some m)
  | _ => none

def issue (acc : World × List Request) (r : Request) : World × List Request :=
  let (w, rs) := acc
  if r.id ≤ w.issued then acc else
  let next := { w with issued := r.id }
  if r.key.target.attempt.any (fun a => w.active != some a) then (next, rs)
  else ({ next with pending := r.key :: w.pending }, r :: rs)

/-- Publish in app order, once. The app retains an ordered outbox in its state
until delivery, including across later edits in the same batch. -/
def publish (w : World) (rs : List Request) : World × List Request :=
  let (next, out) := rs.foldl issue (w, [])
  (next, out.reverse)

end World
end Cairn.Document
