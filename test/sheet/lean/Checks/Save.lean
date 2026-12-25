import Checks.Desktop
import Checks.Codec

/-! Drive the real controls and reply routing. Every request here is captured, never executed. -/

namespace Sheet.Desktop.Tests.Save
open Cairn

/-- The actual enabled Save handler sends an exact, decodable snapshot. -/
theorem save_dispatch (s : Model) (enabled : canSave s = true)
    (fresh : s.doc.nextTicket ≤ s.nextReq) :
    (app.update s (.press saveRef)).2 =
      [.focus editor, .request s.nextReq (.writeFile s.doc.path (Codec.encode s.book.current))] ∧
    Codec.decode (Codec.encode s.book.current) = some s.book.current := by
  have route : app.update s (.press saveRef) = saveWorksheet.press.emit s := by
    change (if canSave s then saveWorksheet.press.emit s else (s, [])) = _
    exact ite_eq_left enabled
  simp only [canSave, idle, DocumentSave.dirty, DocumentSave.pending, Bool.and_eq_true,
    Bool.not_eq_true', Option.isSome_eq_false_iff, Option.isNone_iff_eq_none,
    decide_eq_true_eq] at enabled
  have sent : (saveFile s).2 ≠ [] := by
    change ((snapshot s).save Codec.encode s.nextReq).2 ≠ []
    have ok : (snapshot s).saved < (snapshot s).revision ∧ (snapshot s).inFlight = none ∧
        (snapshot s).nextTicket ≤ s.nextReq ∧ Wire.FitsU32 s.nextReq :=
      ⟨enabled.1.2, enabled.1.1.1.1.1, fresh, enabled.1.1.1.2⟩
    rw [DocumentSave.save, dite_eq_left ok]
    exact List.cons_ne_nil _ _
  rw [route]
  exact ⟨congrArg (List.cons (Effect.focus editor)) (save_roundtrip s sent).1, Codec.decode_encode _⟩

/-- Undo while a write is pending advances the live revision. Even if all
cells happen to match an old revision, its success cannot authorize close. -/
theorem undo_before_done (s : Model) (snap : DocumentSave.Snapshot)
    (pending : s.doc.inFlight = some snap) (past : !s.book.past.isEmpty) :
    let u := (app.update s (.press undoRef)).1
    let t := (app.receive u (.reply snap.ticket .done)).1
    t.book = u.book ∧ t.doc.saved = snap.revision ∧ t.doc.dirty = true ∧ t.canClose = false := by
  have route : app.update s (.press undoRef) = undoWrite.press.emit s := by
    change (if !s.book.past.isEmpty then undoWrite.press.emit s else (s, [])) = _
    exact ite_eq_left past
  rw [route]
  let u := (undoWrite.press.emit s).1
  have edit : u.doc = s.doc.edit u.book.current := by
    cases hp : s.book.past with
    | nil => simp only [hp, List.isEmpty_nil, Bool.not_true, Bool.false_eq_true] at past
    | cons => simp only [u, undoWrite.press.emit, perform, committed, update, hp]; rfl
  have hs : u.doc.inFlight = some snap := by rw [edit]; exact pending
  have older : snap.revision < u.doc.revision := by
    rw [edit]
    exact Nat.lt_succ_of_le (s.doc.bounds snap pending).2.1
  obtain ⟨ack, _, _, settled⟩ := u.doc.receive_done snap hs
  obtain ⟨dirty, unsafeClose⟩ := u.doc.old_success snap hs older
  have result : (receive u (.reply snap.ticket .done)).1 =
      { u with doc := u.doc.receive snap.ticket .done, source := .stored } := by
    simp only [receive, Reply.answers, Bool.and_false, Bool.false_eq_true, ↓reduceIte,
      DocumentSave.pending, hs, settled, Option.isSome_some, Option.isSome_none, Bool.not_false,
      Bool.and_true]
    rfl
  change (receive u (.reply snap.ticket .done)).1.book = u.book ∧
    (receive u (.reply snap.ticket .done)).1.doc.saved = snap.revision ∧
    (receive u (.reply snap.ticket .done)).1.doc.dirty = true ∧
    (receive u (.reply snap.ticket .done)).1.canClose = false
  rw [result]
  exact ⟨rfl, ack, dirty, by simp only [Model.canClose, unsafeClose, Bool.false_and]⟩

def boot := send launch #[.clock {}]
def fresh := send boot #[.reply 0 (.failed .notFound "new file")]
def base := click fresh ⟨2, 44⟩
def block := send base #[.paste tsv]
def first := click block saveRef
def undo := click first undoRef
def late := send undo #[.reply 1 .done]
def second := click late saveRef
def stale := send second #[.reply 1 .done]
def saved := send stale #[.reply 2 .done]

def writes (rs : Screen) (id : Nat) (w : Worksheet) : Bool :=
  rs.effects.contains (.request id (.writeFile fileName (Codec.encode w))) &&
    rs.app.doc.inFlight == some ⟨id, rs.app.doc.revision, Codec.encode w⟩

#guard boot.effects == #[.request 0 (.readFile fileName)] && !canSave boot.app
#guard fresh.app.source == .newFile && fresh.app.doc.dirty && !fresh.app.canClose
#guard selection block == [44, 45, 52, 53] && writes first 1 block.app.book.current
#guard shows first "Saving…" && !first.app.canClose && !canSave first.app
#guard (app.update undo.app (.press reopenRef)) == (undo.app, []) &&
  (app.update undo.app (.press saveRef)) == (undo.app, [])
#guard late.app.book.current == base.app.book.current && late.app.book.future == [block.app.book.current] &&
  late.app.doc.saved == first.app.doc.revision && late.app.doc.dirty && !late.app.doc.pending &&
  !late.app.canClose && shows late "Dirty · Keep open"
-- Re-doing the very bytes on disk still advances the revision.
def again := click late redoRef
#guard again.app.book.current == block.app.book.current && again.app.doc.dirty
#guard writes second 2 base.app.book.current && stale.app == second.app && !stale.app.canClose
#guard app.receive second.app (.reply 1 .done) == (second.app, []) &&
  app.receive second.app (.reply 2 (.bytes .empty)) == (second.app, [])
#guard saved.app.canClose && shows saved "Saved" && shows saved "Safe to close"
#guard !canSave saved.app && canReopen saved.app

-- Real codec, all cells and directed corners. A read clears history only on success.
def reading := click saved reopenRef
def reverse := Checks.Codec.sheet
def reopened := send reading #[.reply 3 (.bytes (Codec.encode reverse))]
#guard reading.effects.contains (.request 3 (.readFile fileName)) && !canReopen reading.app
#guard reopened.app.book == { current := reverse } && reopened.app.field == readField reverse &&
  reopened.app.source == .stored && reopened.app.canClose && reopened.app.nextReq == 4 &&
  shows reopened "Selected H16:G15"
#guard (send reopened #[.reply 3 (.bytes (Codec.encode opening))]).app == reopened.app
#guard !((click reopened ⟨2, 1⟩).app.doc.dirty)
-- An unrelated request takes 4. 5 saves the selection made AFTER the paste.
def other := issue reopened.app fun id => (reopened.app, [.request id .frontmostApp])
def edit := send { reopened with app := other.1 } #[.paste "7"]
def selected := click edit ⟨2, 99⟩
def writing := click selected saveRef
#guard other.2 == [.request 4 .frontmostApp] && selected.app.book.current.selection == ⟨⟨12, 2⟩, ⟨12, 2⟩⟩
#guard writes writing 5 selected.app.book.current && app.receive writing.app (.reply 4 .done) == (writing.app, [])
def failed := send writing #[.reply 5 (.failed .denied "test")]
def retry := click failed saveRef
#guard shows failed "Save failed · Retry" && failed.app.book == selected.app.book &&
  !failed.app.canClose && failed.app.doc.dirty && canSave failed.app
#guard writes retry 6 selected.app.book.current && (send retry #[.reply 5 .done]).app == retry.app
#guard (send retry #[.reply 6 .done]).app.canClose

-- Race a read with a committed change or an unsubmitted value. Test all three
-- outcomes, including a truncated v1 and a valid but different document.
def typing := send reading #[.insertText "987"]
def changed := send typing #[.key .enter {}]
def kept (rs : Screen) (r : Reply) : Bool :=
  let t := (send rs #[.reply 3 r]).app
  t.reading.isNone && t.book == rs.app.book && t.field == rs.app.field &&
    t.editing == rs.app.editing && t.doc == rs.app.doc && !t.canClose
#guard typing.app.editing && !typing.app.doc.dirty && !typing.app.canClose
#guard changed.app.doc.dirty && !changed.app.editing && changed.app.book.current.get ⟨5, 3⟩ == some 987
#guard [typing, changed].all fun rs =>
  [.bytes (Codec.encode reverse), .bytes ⟨#[1, 0]⟩, .failed .denied "test"].all (kept rs)
#guard shows (send changed #[.reply 3 (.bytes ⟨#[1, 0]⟩)]) "Invalid file"
#guard (send (send typing #[.key .escape {}]) #[.reply 3 (.bytes (Codec.encode reverse))]).app == reopened.app
#guard !canSave (send boot #[.reply 0 (.bytes ⟨#[255]⟩)]).app
#guard !canSave (send boot #[.reply 0 (.failed .denied "protected")]).app
#guard !canSave { failed.app with nextReq := 4294967296 } &&
  !canReopen { reopened.app with nextReq := 4294967296 }

end Sheet.Desktop.Tests.Save
