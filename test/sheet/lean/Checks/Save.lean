import Checks.Desktop
import Checks.Codec
import Cairn.Fuzz.Metrics
import Cairn.Layout.Check

/-! Drive the real controls and reply routing. Every request here is captured, never executed. -/

namespace Sheet.Desktop.Tests.Save
open Cairn

/-- The actual enabled Save handler sends an exact, decodable snapshot. -/
theorem save_dispatch (s : Model) (legacy : s.files.native = false) (enabled : canSave s = true)
    (fresh : s.doc.nextTicket ≤ s.nextReq) :
    ∀ bytes, Workbook.encode s.book.current = .ok bytes →
    (app.update s (.press (scopedRef s saveRef))).2 =
      [.focus (editor s), .request s.nextReq (.writeFile s.doc.path bytes)] ∧
    Workbook.decode bytes = .ok s.book.current := by
  intro bytes enc
  have route : app.update s (.press (scopedRef s saveRef)) = saveWorksheet.press.emit s (scopedRef s saveRef).key := by
    change (if saveWorksheet.enabled s (scopedRef s saveRef).key then saveWorksheet.press.emit s (scopedRef s saveRef).key else (s, [])) = _
    exact ite_eq_left (by simp only [saveWorksheet.enabled, saveEnabled, legacy, Bool.not_false, ↓reduceIte, enabled, BEq.rfl, Bool.and_true])
  simp only [canSave, idle, DocumentSave.dirty, DocumentSave.pending, Bool.and_eq_true,
    Bool.not_eq_true', Option.isSome_eq_false_iff, Option.isNone_iff_eq_none,
    decide_eq_true_eq] at enabled
  have sent : ((snapshot s).save (fun _ => bytes) s.nextReq).2 ≠ [] := by
    have ok : (snapshot s).saved < (snapshot s).revision ∧ (snapshot s).inFlight = none ∧
        (snapshot s).nextTicket ≤ s.nextReq ∧ Wire.FitsU32 s.nextReq :=
      ⟨enabled.1.2, enabled.1.1.1.1.1, fresh, enabled.1.1.1.2⟩
    rw [DocumentSave.save, dite_eq_left ok]
    exact List.cons_ne_nil _ _
  rw [route]
  simp only [saveWorksheet.press.emit, requestSave, legacy, Bool.false_eq_true, ↓reduceIte, saveFile, enc, issue]
  exact ⟨congrArg (List.cons (Effect.focus (editor s)))
    ((snapshot s).save_snapshot (fun _ => bytes) s.nextReq sent).2.2.2.2.2, Workbook.decode_encode _ _ enc⟩

/-- Undo while a write is pending advances the live revision. Even if all
cells happen to match an old revision, its success cannot authorize close. -/
theorem undo_before_done (s : Model) (snap : DocumentSave.Snapshot)
    (pending : s.doc.inFlight = some snap) (enabled : canUndo s) :
    let u := (app.update s (.press (scopedRef s undoRef))).1
    let t := (app.receive u (.reply snap.ticket .done)).1
    t.book = u.book ∧ t.doc.saved = snap.revision ∧ t.doc.dirty = true ∧ t.canClose = false := by
  have route : app.update s (.press (scopedRef s undoRef)) = undoWrite.press.emit s (scopedRef s undoRef).key := by
    change (if undoWrite.enabled s (scopedRef s undoRef).key then undoWrite.press.emit s (scopedRef s undoRef).key else (s, [])) = _
    exact ite_eq_left (by simp only [undoWrite.enabled, enabled, BEq.rfl, Bool.and_true])

  rw [route]
  let u := (undoWrite.press.emit s (scopedRef s undoRef).key).1
  have edit : u.doc = s.doc.edit u.book.current := by
    cases hp : s.book.past with
    | nil => simp only [canUndo, hp, List.isEmpty_nil, Bool.not_true, Bool.false_and, Bool.false_eq_true] at enabled
    | cons => simp only [u, undoWrite.press.emit, perform, committed, Workbook.update, Workbook.State.apply, Workbook.State.undo, hp]; rfl
  have hs : u.doc.inFlight = some snap := by rw [edit]; exact pending
  have older : snap.revision < u.doc.revision := by
    rw [edit]
    exact Nat.lt_succ_of_le (s.doc.bounds snap pending).2.1
  obtain ⟨ack, _, _, settled⟩ := u.doc.receive_done snap hs
  obtain ⟨dirty, unsafeClose⟩ := u.doc.old_success snap hs older
  have result : (receive u (.reply snap.ticket .done)).1 =
      { u with doc := u.doc.receive snap.ticket .done, source := .stored snap.bytes, verified := true } := by
    simp only [receive, Reply.answers, Bool.and_false, Bool.false_eq_true, ↓reduceIte,
      DocumentSave.pending, hs, settled, Option.isSome_none]
    rfl
  change (receive u (.reply snap.ticket .done)).1.book = u.book ∧
    (receive u (.reply snap.ticket .done)).1.doc.saved = snap.revision ∧
    (receive u (.reply snap.ticket .done)).1.doc.dirty = true ∧
    (receive u (.reply snap.ticket .done)).1.canClose = false
  rw [result]
  exact ⟨rfl, ack, dirty, by simp only [Model.canClose, unsafeClose, Bool.false_and]⟩

/-- A rejected file cannot authorize either closing or the real Save control. -/
theorem refused_bytes (s : Model) (bytes : ByteArray)
    (rejected : (Workbook.decode bytes).toOption = none ∨
      (replaceable s = false ∧ (s.source == .stored bytes) = false)) :
    let t := finishRead s (.bytes bytes)
    t.source = s.source ∧ t.canClose = false ∧ app.update t (.press (scopedRef t saveRef)) = (t, []) := by
  let t := finishRead s (.bytes bytes)
  have kept : t.source = s.source ∧ t.verified = false := by
    cases h : Workbook.decode bytes with
    | error => simp only [t, finishRead, h, and_self]
    | ok w =>
      obtain ⟨busy, different⟩ := rejected.resolve_left (by rw [h]; exact nofun)
      simp only [t, finishRead, h, busy, different, Bool.false_eq_true, ↓reduceIte, and_self]
  refine ⟨kept.1, ?_, ?_⟩
  · change t.canClose = false
    simp only [Model.canClose, kept.2, Bool.and_false]
  · change (if saveWorksheet.enabled t (scopedRef t saveRef).key then saveWorksheet.press.emit t (scopedRef t saveRef).key else (t, [])) = (t, [])
    simp only [saveWorksheet.enabled, saveEnabled, canSave, kept.2, ite_self, Bool.and_false, Bool.false_and, Bool.false_eq_true, ↓reduceIte]

def boot := send launch #[.clock {}]
def fresh := send boot #[.reply 0 (.failed .notFound "new file")]
def base := click fresh ⟨16, 44⟩
def block := send base #[.paste tsv]
def first := command block saveRef
def undo := command first undoRef
def late := send undo #[.reply 1 .done]
def second := command late saveRef
def stale := send second #[.reply 1 .done]
def saved := send stale #[.reply 2 .done]

def writes (rs : Screen) (id : Nat) (w : Workbook.Book) : Bool :=
  rs.effects.contains (.request id (.writeFile fileName (bytesOf w))) &&
    rs.app.doc.inFlight == some ⟨id, rs.app.doc.revision, bytesOf w⟩

#guard boot.effects == #[.request 0 (.readFile fileName)] && !canSave boot.app
#guard fresh.app.source == .newFile && fresh.app.doc.dirty && !fresh.app.canClose
#guard selection block == [44, 45, 52, 53] && writes first 1 block.app.book.current
#guard shows first "Saving…" && !first.app.canClose && !canSave first.app
#guard (app.update undo.app (.press reopenRef)) == (undo.app, []) &&
  (app.update undo.app (.press saveRef)) == (undo.app, [])
#guard late.app.book.current == base.app.book.current && late.app.book.future == [block.app.book.current.toSnapshot] &&
  late.app.source == .stored (bytesOf block.app.book.current) &&
  late.app.doc.saved == first.app.doc.revision && late.app.doc.dirty && !late.app.doc.pending &&
  !late.app.canClose && shows late "Unsaved changes"
-- Re-doing the very bytes on disk still advances the revision.
def again := command late redoRef
#guard again.app.book.current == block.app.book.current && again.app.doc.dirty
#guard writes second 2 base.app.book.current && stale.app == second.app && !stale.app.canClose
#guard app.receive second.app (.reply 1 .done) == (second.app, []) &&
  app.receive second.app (.reply 2 (.bytes .empty)) == (second.app, [])
#guard saved.app.canClose && shows saved "Saved" && !shows saved "Document"
#guard !canSave saved.app && canReopen saved.app

-- Real codec, all cells and directed corners. A read clears history only on success.
def reading := command saved reopenRef
def reverse := (Workbook.ofWorksheet Checks.Codec.sheet).toOption.getD {}
def reopened := send reading #[.reply 3 (.bytes (bytesOf reverse))]
#guard reading.effects.contains (.request 3 (.readFile fileName)) && !canReopen reading.app
-- The runtime itself drops these. Exercise the app's own pending-id check directly.
#guard app.receive reading.app (.reply 2 (.bytes (bytesOf reverse))) == (reading.app, []) &&
  app.receive reading.app (.reply 4 (.failed .denied "other")) == (reading.app, [])
#guard reopened.app.book == { current := reverse } && reopened.app.field == readField reverse &&
  reopened.app.source == .stored (bytesOf reverse) && reopened.app.canClose && reopened.app.nextReq == 4 &&
  shows reopened "Selected H16:G15" && neutral reopened && shows reopened "Sum" && shows reopened "-63"
#guard (send reopened #[.reply 3 (.bytes (bytesOf opening))]).app == reopened.app
#guard !((click reopened ⟨16, 1⟩).app.doc.dirty)
-- An unrelated request takes 4. 5 saves the selection made AFTER the paste.
def blanked := command reopened clear
#guard blanked.app.page.cells == opening.active.cells &&
  blanked.app.page.selection == reverse.active.selection && neutral blanked &&
  (command blanked undoRef).app.book.current == reverse

def other := issue reopened.app fun id => (reopened.app, [.request id .frontmostApp])
def edit := send { reopened with app := other.1 } #[.paste "7"]
def selected := click edit ⟨16, 99⟩
def writing := command selected saveRef
#guard other.2 == [.request 4 .frontmostApp] && selected.app.page.selection == ⟨⟨12, 2⟩, ⟨12, 2⟩⟩
#guard writes writing 5 selected.app.book.current && app.receive writing.app (.reply 4 .done) == (writing.app, [])
-- Without a Reopen the host can still reject an external change at write time.
def failed := send writing #[.reply 5 (.failed .denied "File changed")]
def retry := command failed saveRef
#guard shows failed "Save failed · Retry" && failed.app.book == selected.app.book &&
  failed.app.source == reopened.app.source && !failed.app.canClose && failed.app.doc.dirty && canSave failed.app
#guard writes retry 6 selected.app.book.current && (send retry #[.reply 5 .done]).app == retry.app
#guard (send retry #[.reply 6 .done]).app.canClose
def deniedAgain := send retry #[.reply 6 (.failed .denied "File changed")]
#guard deniedAgain.app.source == reopened.app.source && deniedAgain.app.book == selected.app.book &&
  !deniedAgain.app.canClose && writes (command deniedAgain saveRef) 7 selected.app.book.current

-- Race a read with a committed change or an unsubmitted value. Test all three
-- outcomes, including a truncated v1 and a valid but different document.
def typing := send reading #[.insertText "987"]
def changed := send typing #[.key .enter {}]
def kept (rs : Screen) (r : Reply) : Bool :=
  let t := (send rs #[.reply 3 r]).app
  t.reading.isNone && t.book == rs.app.book && t.field == rs.app.field &&
    t.editing == rs.app.editing && t.doc == rs.app.doc && !t.canClose
#guard typing.app.editing && !typing.app.doc.dirty && !typing.app.canClose
#guard changed.app.doc.dirty && !changed.app.editing && (changed.app.page.get ⟨5, 3⟩).source == "987"
#guard [typing, changed].all fun rs =>
  [.bytes (bytesOf reverse), .bytes ⟨#[1, 0]⟩, .failed .denied "test"].all (kept rs)
#guard shows (send changed #[.reply 3 (.bytes ⟨#[1, 0]⟩)]) "Invalid file"
#guard (send (send typing #[.key .escape {}]) #[.reply 3 (.bytes (bytesOf reverse))]).app == reopened.app
#guard !canSave (send boot #[.reply 0 (.bytes ⟨#[255]⟩)]).app
#guard !canSave (send boot #[.reply 0 (.failed .denied "protected")]).app
#guard !canSave { failed.app with nextReq := 4294967296 } &&
  !canReopen { reopened.app with nextReq := 4294967296 }

-- A is the acknowledged second write, B is another valid worksheet. A read is
-- never permission to overwrite a file we couldn't (or chose not to) load.
def bytesA := bytesOf base.app.book.current
def bytesB := bytesOf reverse
def foreign := "unrelated notes\n".toUTF8
def refused (r : Reply) := send reading #[.reply 3 r]
def blocked (s : Model) : Bool :=
  !s.canClose && !canSave s && app.update s (.press (scopedRef s saveRef)) == (s, [])

#guard !reading.app.canClose && Codec.decode foreign == none && bytesA != bytesB
#guard [Reply.bytes foreign, .failed .other "io", .failed .denied "private", .failed .notFound "gone"].all fun r =>
  let rs := refused r
  let localEdit := send rs #[.paste "7"]
  rs.app.doc == saved.app.doc && rs.app.book == saved.app.book && rs.app.field == saved.app.field &&
    rs.app.source == .stored bytesA && blocked rs.app && shows rs "Reopen to check" &&
    !shows rs "Saved" && !shows rs "All changes saved" &&
    blocked localEdit.app && canReopen localEdit.app
def recovered := send (command (refused (.bytes foreign)) reopenRef) #[.reply 4 (.bytes bytesB)]
#guard recovered.app.book == { current := reverse } && recovered.app.canClose &&
  recovered.app.nextReq == 5 && writes (command (send recovered #[.paste "7"]) saveRef) 5
    (send recovered #[.paste "7"]).app.book.current

def localPaste := send reading #[.paste "7"]
def skipped := send localPaste #[.reply 3 (.bytes bytesB)]
def stillBlocked := send (command skipped reopenRef) #[.reply 4 (.bytes bytesB)]
def restoredA := send (command stillBlocked reopenRef) #[.reply 5 (.bytes bytesA)]
#guard [skipped, stillBlocked].all fun rs =>
  blocked rs.app && rs.app.book == localPaste.app.book && rs.app.doc == localPaste.app.doc &&
    canReopen rs.app && shows rs "Reopen skipped"
#guard restoredA.app.book == localPaste.app.book && restoredA.app.doc == localPaste.app.doc &&
  writes (command restoredA saveRef) 6 localPaste.app.book.current
def same := send localPaste #[.reply 3 (.bytes bytesA)]
#guard same.app.book == localPaste.app.book && writes (command same saveRef) 4 localPaste.app.book.current
def withDraft := send typing #[.reply 3 (.bytes bytesB)]
#guard blocked withDraft.app && !canReopen withDraft.app && withDraft.app.field == typing.app.field &&
  blocked (send withDraft #[.key .enter {}]).app && blocked (send withDraft #[.key .escape {}]).app
#guard (send (send typing #[.reply 3 (.bytes bytesA)]) #[.key .escape {}]).app.canClose
-- If no baseline ever existed we can verify absence, but can't adopt B behind an edit.
def early := send boot #[.paste "7", .reply 0 (.bytes bytesB)]
def absent := send (command early reopenRef) #[.reply 1 (.failed .notFound "now absent")]
#guard blocked early.app && absent.app.book == early.app.book &&
  writes (command absent saveRef) 2 early.app.book.current

-- Neither a successful read nor a failed one resets presentation choices.
def quiet := command (click saved lines) panel
def quietRead := command quiet reopenRef
def restored := send quietRead #[.reply 3 (.bytes (bytesOf reverse))]
#guard !quiet.app.inspector && !quiet.app.gridlines && quiet.app.canClose
#guard !restored.app.inspector && !restored.app.gridlines && restored.app.book == reopened.app.book
def refusedQuiet := send quietRead #[.reply 3 (.bytes .empty)]
#guard !refusedQuiet.app.inspector && !refusedQuiet.app.gridlines && !refusedQuiet.app.verified &&
  refusedQuiet.app.book == quiet.app.book && shows refusedQuiet "Invalid file"
#guard summary reopened.app == { count := 4, numbers := 4, sum := -63, low := some (-18446744073709551616),
                                   high := some 18446744073709551617 }

-- A caret or selection is not itself a draft. Reproduce with both history
-- directions live, then move across dirty, pending, clean and refused states.
def both := send fresh #[.paste "511", .paste "512", shortcut 'z']
def pointed := click both (editor both.app)
def shiftedLeft := send pointed #[.key .left { shift := true }]
def rightCell (rs : Screen) := selection (send rs #[.key .right {}])
def sameStacks (rs : Screen) : Bool :=
  rs.app.book == both.app.book && rs.app.doc == both.app.doc && !rs.app.editing &&
  canUndo rs.app && canRedo rs.app && canClear rs.app && canSave rs.app
#guard both.app.field.textString == "511" && sameStacks both && sameStacks pointed &&
  sameStacks shiftedLeft && pointed.app.field.caret == 3 && shiftedLeft.app.field.caret == 2
#guard (send pointed #[shortcut 'z']).app.book == (Workbook.update both.app.book .undo).state &&
  (send shiftedLeft #[shortcut 'z' true]).app.book == (Workbook.update both.app.book .redo).state
def caretLeft := send pointed #[.key .left {}]
#guard sameStacks caretLeft && caretLeft.app.field.caret == 2 && selection caretLeft == [1] &&
  rightCell caretLeft == [1]
def submitSame := send caretLeft #[.key .enter {}]
#guard sameStacks submitSame && rightCell submitSame == [2] &&
  rightCell (send caretLeft #[.key .escape {}]) == [2] && rightCell (click caretLeft ⟨16, 3⟩) == [4]
#guard rightCell (command caretLeft clear) == [2] && rightCell (command caretLeft undoRef) == [2] &&
  rightCell (command caretLeft redoRef) == [2]
#guard
  let written := send both #[.insertText "0511", .key .enter {}]
  written.app.doc.revision == both.app.doc.revision + 1 &&
    (written.app.page.get ⟨0,0⟩).source == "0511" &&
    (send written #[.undo]).app.book.current == both.app.book.current
def composition := send both #[.setMarked "511" 0 3 none]
#guard composition.app.editing && !canSave composition.app && !canClear composition.app &&
  !canRedo composition.app && (send composition #[.key .enter {}]).app.doc == both.app.doc
def draftUndoCaret := click (send both #[.insertText "35", shortcut 'z']) (editor both.app)
#guard !draftUndoCaret.app.editing && draftAvailable draftUndoCaret.app 1 &&
  (send draftUndoCaret #[shortcut 'z' true]).app.field.textString == "35"
def inFlight := command pointed saveRef
def during := send inFlight #[.key .left {}]
def cleanCaret := send during #[.reply 1 .done]
#guard inFlight.app.doc.pending && during.app.doc == inFlight.app.doc &&
  during.app.book == both.app.book && cleanCaret.app.field == during.app.field &&
  cleanCaret.app.canClose && rightCell cleanCaret == [1]
def cleanClick := click cleanCaret (editor cleanCaret.app)
def cleanShift := send cleanClick #[.key .left { shift := true }]
#guard [cleanClick, cleanShift, send cleanShift #[.key .enter {}]].all fun rs =>
  rs.app.doc == cleanCaret.app.doc && rs.app.book == both.app.book &&
  rs.app.canClose && canReopen rs.app && !canSave rs.app && shows rs "Saved"
def readCaret := command cleanShift reopenRef
def refusedCaret := send readCaret #[.reply 2 (.failed .denied "test")]
#guard refusedCaret.app.field == cleanShift.app.field && rightCell refusedCaret == [1]
#guard rightCell (send readCaret #[.reply 2 (.bytes (bytesOf both.app.book.current))]) == [2]
def pendingDraft := send during #[.insertText "4"]
def ackDraft := send pendingDraft #[.reply 1 .done]
#guard ackDraft.app.editing && ackDraft.app.field == pendingDraft.app.field &&
  !ackDraft.app.canClose && rightCell ackDraft == [1]

-- Fuzz seed 77, shrunk to five operations. The former new-file hint was
-- 217 points wide in the inspector's 195-point text area.
def fit77 : Screen :=
  let cfg : Runtime.Config := { metrics := Fuzz.randomMetrics 8166709558475580979 }
  let start := Runtime.start app cfg ⟨1033, 630⟩ 200
  let step := fun s es => desktopBytes cfg s (encodeEvents es)
  let invalid := step start #[.clock {}, .reply 0 (.bytes ⟨#[255]⟩)]
  let closed := step invalid #[.menuSelect 9 inspectorRef]
  let opened := step closed #[.menuSelect 9 inspectorRef]
  let reading := step opened #[.menuSelect 9 reopenRef]
  step reading #[.reply 1 (.failed .notFound "missing")]

#guard fit77.app.inspector && fit77.app.verified && fit77.app.source == .newFile &&
  fit77.app.nextReq == 2 && canSave fit77.app && shows fit77 "Not saved"
#guard Layout.checkPressable fit77.ui.size fit77.laid && Layout.controlsNonempty fit77.laid

-- Upper bounds for the ordinary scalars in the interface under Fuzz.randomMetrics.
-- Use them simultaneously, including on every digit of a long negative sum.
def roomyType : TextMetrics where
  offsets f str := (Array.range (str.length + 1)).map fun i => Int.ofNat (i * (f.size * 9 / 10))
  ascent f := Int.ofNat f.size
  descent f := Int.ofNat (f.size * 35 / 100)

def fitsMinimum (s : Model) : Bool :=
  let size := app.minSize s
  let l := Layout.layout roomyType size (view s { size, focus := some (editor s) } roomyType)
  Layout.checkPressable size l && Layout.controlsNonempty l

def largeRange := (send (click fresh ⟨16, 119⟩)
  #[.paste "-123456789012\t-212345678901\n-334567890123\t-123456789012"]).app
#guard rangeName largeRange.page.selection == "G15:H16" &&
  (summary largeRange).sum == -793827147048
#guard [boot, fresh, first, saved, typing, failed, refusedCaret, skipped, cleanCaret, pendingDraft].all
  fun rs => fitsMinimum rs.app
#guard [largeRange, { largeRange with inspector := false },
  { largeRange with fileNotice := .writeFailed }, { largeRange with fileNotice := .kept },
  { largeRange with nextReq := 4294967296 }, { largeRange with notice := .invalidEdit .tooLarge },
  { largeRange with notice := .rejectedPaste .overflow },
  { largeRange with notice := .rejectedPaste .jagged },
  { largeRange with notice := .rejectedPaste .invalidInteger }].all fitsMinimum

end Sheet.Desktop.Tests.Save
