import Cairn.DocumentSave
import Cairn.Runtime.World

/-! Executable save regressions. Built with CairnProofs and kept out of the app library. -/

namespace Cairn.DocumentSave.Tests

private abbrev Doc := DocumentSave String
private def start := loaded "note.txt" ""
private def write (ticket : Nat) (text : String) : List Effect :=
  [.request ticket (.writeFile "note.txt" text.toUTF8)]

private def done (d : Doc) (ticket : Nat) : Doc := d.receive ticket .done

-- Negative control. Even checking the ticket is insufficient if success acknowledges
-- whichever revision is current when the reply arrives.
private def naive (d : Doc) (ticket : Nat) : Doc :=
  if d.inFlight.map (·.ticket) = some ticket then
    { d with saved := d.revision, inFlight := none, saved_le := Nat.le_refl _
             bounds := by intro s h; contradiction }
  else d

-- Run both handlers through exactly the same edits, requests, duplicate and retry.
private def trace (success : Doc → Nat → Doc) : Doc × Bool :=
  let a := start.edit "A"
  let (wa, ea) := a.save String.toUTF8 10
  let b := wa.edit "B"
  let ackA := success b 10
  let (wb, eb) := ackA.save String.toUTF8 11
  let dup := success wb 10
  let failed := dup.receive 11 (.failed .denied "read only")
  let (retry, er) := failed.save String.toUTF8 12
  let ackB := success retry 12
  (ackA,
   start.canClose && a.dirty && !a.canClose &&
   ea == write 10 "A" && wa.pending && wa.dirty && !wa.canClose &&
   b.inFlight == some ⟨10, 1, "A".toUTF8⟩ && b.content == "B" &&
   ackA.saved == 1 && ackA.revision == 2 && ackA.content == "B" &&
   ackA.dirty && !ackA.pending && !ackA.canClose &&
   eb == write 11 "B" && wb.pending && dup == wb &&
   failed.saved == 1 && failed.content == "B" && failed.dirty && !failed.pending && !failed.canClose &&
   er == write 12 "B" && retry.inFlight == some ⟨12, 2, "B".toUTF8⟩ &&
   ackB.saved == 2 && !ackB.dirty && !ackB.pending && ackB.canClose)

#guard (trace done).2
#guard !(trace naive).2
#guard (trace naive).1.canClose  -- falsely clean on success A, so Save B emits nothing

private def writing := ((start.edit "A").save String.toUTF8 5).1
private def undo := (writing.edit "B").edit "A"
#guard undo.revision == 3 && undo.inFlight == writing.inFlight
#guard (done undo 5).dirty && !(done undo 5).canClose
#guard start.save String.toUTF8 5 == (start, [])
#guard writing.save String.toUTF8 6 == (writing, [])
#guard undo.save String.toUTF8 6 == (undo, [])
#guard undo.receive 5 (.bytes .empty) == undo
#guard undo.receive 6 (.failed .other "") == undo
#guard done (done undo 5) 5 == done undo 5

-- Failure frees the slot, never the ticket. A delayed success cannot complete a retry.
private def failed := writing.receive 5 (.failed .other "")
private def retry := (failed.save String.toUTF8 failed.nextTicket).1
#guard failed.save String.toUTF8 5 == (failed, [])
#guard failed.save String.toUTF8 2 == (failed, [])
#guard retry.pending && retry.nextTicket == 7 && done retry 5 == retry
#guard (retry.receive 5 (.failed .other "")) == retry
#guard (done retry 6).canClose

-- No wrapping a u32 request id to zero at the frame boundary.
private def last := (failed.save String.toUTF8 4294967295).1
private def exhausted := last.receive 4294967295 (.failed .other "")
#guard last.pending && exhausted.dirty && exhausted.nextTicket == 4294967296
#guard exhausted.save String.toUTF8 exhausted.nextTicket == (exhausted, [])

-- Both documents issue a write. Only the choice of request ids differs between runs.
private def issueBoth (shared : Bool) : Runtime.World × List Effect × Doc × Doc :=
  let a := (loaded "a" "").edit "A"
  let b := (loaded "b" "").edit "B"
  let next := 0
  let (a, ea) := a.save String.toUTF8 (if shared then next else a.nextTicket)
  let (b, eb) := b.save String.toUTF8 (if shared then next + 1 else b.nextTicket)
  let (w, sent) := ({} : Runtime.World).absorb (ea ++ eb)
  (w, sent, a, b)

-- Deliver only replies the runtime accepts, offering each to both documents.
private def broadcast (w : Runtime.World) (a b : Doc) (id : Nat) :
    Option (Runtime.World × Doc × Doc) := do
  let w ← w.takeReply id .done
  return (w, a.receive id .done, b.receive id .done)

-- B replies first. A still needs its own reply, and a later edit still needs another save.
#guard Id.run do
  let (w, sent, a, b) := issueBoth true
  let some (w, a₁, b₁) := broadcast w a b 1 | return false
  let some (w, a₂, b₂) := broadcast w (a₁.edit "later") b₁ 0 | return false
  return sent == [.request 0 (.writeFile "a" "A".toUTF8), .request 1 (.writeFile "b" "B".toUTF8)] &&
    a₁ == a && a₁.pending && !a₁.canClose && b₁.canClose &&
    a₂.content == "later" && a₂.dirty && !a₂.pending && !a₂.canClose && b₂ == b₁ &&
    w.pending.isEmpty

-- Negative control. Two local counters both issue 0. Only A reaches the host, yet the
-- sole accepted reply falsely makes even the unwritten B eligible to close.
#guard Id.run do
  let (w, sent, a, b) := issueBoth false
  let some (w, a₁, b₁) := broadcast w a b 0 | return false
  return a.pending && b.pending && sent == [.request 0 (.writeFile "a" "A".toUTF8)] &&
    a₁.canClose && b₁.canClose && (w.takeReply 0 .done).isNone

end Cairn.DocumentSave.Tests
