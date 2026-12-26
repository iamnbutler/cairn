module
public import Worksheet.Recovery

/-! A window has one serial mutation stream and independent New/Open requests.
Only the typed bootstrap can install a file. No ordinary World effect names a path. -/
@[expose] public section
namespace Sheet.Desktop
open Cairn Cairn.Document

def blank : Model :=
  { book := { current := opening }, doc := DocumentSave.loaded "" opening, field := readField opening
    source := .newFile, verified := true, files := { native := true } }

def documentApp (cfg : Runtime.Config) : App Model :=
  { appFor cfg.metrics with init := blank, initEffects := [], receive := fun s _ => (s, []) }

namespace Client

def displayName (name : String) :=
  if name.isEmpty || name.utf8ByteSize > 4096 then "Untitled" else name

def errorText : Failure → String
  | .owned _ => "Already open · Choose another name"
  | .busy => "File in use · Try again"
  | .stopped => "Close the stopped window first"
  | .unsafeFile => "Choose a local file you own"
  | .uncertain => "Save unconfirmed · Check the file"
  | .tooLarge => "File too large · Choose another"
  | .unsupported => "Unsupported version · Try a newer app"
  | .unaccepted => "Invalid workbook · Try another copy"
  | .changed | .stale => "File changed · Use Save As"
  | .io _ => "Check the file and permissions"

def notify (s : Model) (text : String) : Model :=
  { s with files.message := text }

def send (s : Model) (cmd : Command) : Model := { s with files := s.files.enqueue cmd }

def stopSave (s : Model) (text : String) : Model :=
  { s with files := { s.files with saving := none, consent := none, message := text } }

def reject (s : Model) (l : Lease) (e : Workbook.Error) : Model :=
  send (notify s e.message) (match e with
    | .version => .releaseUnsupported l
    | .tooLarge => .releaseOversize l
    | _ => .release l)

def adopt (s : Model) (name : String) (bytes : ByteArray) (w : Workbook.Book) (l : Option Lease) : Model :=
  let base := if s.files.starting then 0 else s.nextSlot
  let doc := DocumentSave.loaded "" w
  { nameSession := s.nameSession, generation := s.generation + 1, panel := s.panel, objectIndex := s.objectIndex
    barSerial := s.barSerial, inspector := s.inspector, gridlines := s.gridlines, largeRows := s.largeRows
    cache := calculate [] w, slots := ⟨base, w.sheets.map (·.id), w.nextId⟩
    book := { current := w }, doc := if l.isSome then doc else doc.edit w, field := readField w
    source := if l.isSome then .stored bytes else .newFile, verified := true
    files := { s.files with
      starting := false, lease := l, binding := l, loading := none,
      name, reveal := true, message := "", different := false } }

def boot : Bootstrap → Model
  | .new _ => blank
  | .open name o =>
    let s := { blank with verified := false, files.starting := true }
    match o.bytes with
    | none => reject s o.lease .corrupt
    | some bytes =>
      match Workbook.decode bytes with
      | .error e => reject s o.lease e
      | .ok b =>
        send { s with files.loading := some (displayName name, bytes, b) } (.accept o.lease)
  | .recovered _ bytes =>
    match Recovery.decode bytes with
    | some i => Recovery.resume (adopt blank "Untitled — Recovered" .empty i.book none) i
    | none =>
      -- Preserve the original raw-workbook bootstrap for embedding clients.
      match Workbook.decode bytes with
      | .error e => notify { blank with verified := false, files.blocked := true } e.message
      | .ok b => adopt blank "Untitled" bytes b none

def valid (s : Model) (a : Attempt) : Bool :=
  s.files.consent.any fun c => c.attempt == a && c.draft == s.draft

/-- Retain issued writes and promotions. A stage abandoned by World will
arrive as cleanup only. An issued accept still owes its *advanced* lease. -/
def withdraw (s : Model) : Model := Id.run do
  let f := s.files
  let jobs := f.outbox.filter fun r => r.key.target.attempt.isNone
  let t := { s with files := { f with consent := none, outbox := jobs } }
  let some job := f.saving | return t
  if job.closing.isNone then return t
  let some r := jobs.find? (fun r => match r.command with
    | .accept _ | .write .. | .promote _ => true
    | _ => false) | return stopSave t "Close cancelled"
  if r.id ≤ f.issued then return t
  let u := stopSave { t with files.outbox := jobs.filter (·.id != r.id) } "Close cancelled"
  match r.command with
  | .accept l => return send u (.release l)
  | .write l _ => return if job.destination.isSome then send u (.release l) else u
  | _ => return t

def checkConsent (s : Model) : Model :=
  if s.files.consent.any (·.draft != s.draft) then notify (withdraw s) "Changed · Close again" else s

def close (s : Model) (a : Attempt) : Model :=
  let t := withdraw s
  if t.files.saving.isSome || t.files.reading then
    { t with fileNotice := if a.scope == .window then .retryClose else .retryQuit }
  else if t.files.outbox.any (·.command == .open) then
    notify t (if a.scope == .window then "Finish opening before closing" else "Finish opening before quitting")
  else if !t.files.outbox.isEmpty || t.files.starting then
    notify t (if a.scope == .window then "Wait for the file, then close again" else "Wait for the file, then quit again")
  else
    let u := { t with files.consent := some ⟨a, t.draft, false⟩ }
    if t.canClose then u else send u (.confirm a t.files.name)

/-- Preview the commit. The real field, including its history and the edit
target, stays live until the matching save succeeds. -/
def confirmSave (s : Model) (a : Attempt) : Model :=
  let t := submit s
  if s.field.marked.isSome || (s.editing && barActive s && !mayApply s) ||
      (s.reuse.isSome && (s.field.text.isEmpty || (diagnostic s).isSome)) then
    stopSave s "Finish this entry before saving"
  else if t.editing then
    match t.notice with
    | .invalidEdit .invalidName =>
      if s.field.textString.trimAscii.isEmpty then stopSave s "Choose a name with visible text"
      else stopSave s Workbook.Error.invalidName.message
    | .invalidEdit e => stopSave s e.message
    | _ => stopSave s "Finish this entry before saving"
  else if s.files.blocked then stopSave s "Save unavailable · Check the file"
  else if t.canClose then { t with files.consent := some ⟨a,t.draft,false⟩ }
  else
    let f := s.files.freeze (!s.verified) (some a) t.doc.revision t.book.current
      (t.doc.revision != s.doc.revision)
    { s with files := f, fileNotice := .none }

def vote (s : Model) (a : Attempt) : CloseDecision :=
  if !valid s a then .decline
  else if !s.files.outbox.isEmpty || s.files.starting then .wait
  else if s.canClose || s.files.consent.any (·.discard) then .accept else .decline

theorem consent_required (s : Model) (a : Attempt) (h : vote s a = .accept) : valid s a = true := by
  cases hv : valid s a
  · simp only [vote, hv, Bool.not_false, ↓reduceIte] at h; contradiction
  · rfl

def acknowledge (d : DocumentSave Workbook.Book) (rev : Nat) : DocumentSave Workbook.Book :=
  if h : rev ≤ d.revision then
    { d with saved := rev, saved_le := h, inFlight := none, bounds := by intro _ h; contradiction }
  else d

theorem late_dirty (d : DocumentSave Workbook.Book) (rev : Nat) (old : rev < d.revision) :
    (acknowledge d rev).saved = rev ∧ (acknowledge d rev).dirty = true := by
  simp only [acknowledge, dite_eq_left (Nat.le_of_lt old), DocumentSave.dirty, decide_eq_true old, and_self]

def retainCurrent (s : Model) :=
  if s.doc.dirty then s.doc else s.doc.edit s.book.current

def saved (s : Model) (l : Lease) (job : Frozen) : Model :=
  let live := job.closing.any (valid s)
  let t := if live then submit s else s
  -- An obsolete close may have written a projection of a draft. No later
  -- revision, even one with the same number as that projection, inherits it.
  let doc := if job.projected && !live then retainCurrent t
    else acknowledge t.doc job.revision
  let consent := if live then s.files.consent.map (fun c => { c with draft := t.draft }) else none
  { t with doc, verified := true, source := .stored job.bytes, fileNotice := .none
           files := { t.files with
             lease := some l, binding := some l, saving := none, consent,
             name := job.destination.getD t.files.name, message := "", different := false } }

def readError (s : Model) (notice : FileNotice) : Model :=
  { s with verified := false, fileNotice := notice, files.loading := none }

def observed (s : Model) (o : Observation) : Model :=
  let t := { s with files.lease := some o.lease, verified := false }
  match o.bytes with
  | none => readError t .readFailed
  | some bytes =>
    match Workbook.decode bytes with
    | .error .version => notify t (errorText .unsupported)
    | .error .tooLarge => notify t (errorText .tooLarge)
    | .error _ => readError t .invalid
    | .ok b =>
      if s.editing || s.doc.dirty then
        if s.source == .stored bytes then
          if s.files.different then
            send { t with files.loading := some (s.files.name, bytes, b) } (.accept o.lease)
          else send t (.recheck o.lease)
        else readError t .kept
      else send { t with files.loading := some (s.files.name, bytes, b) } (.accept o.lease)

def accepted (s : Model) (l : Lease) : Model :=
  match s.files.loading with
  | some (name, bytes, b) =>
    if !s.editing && !s.doc.dirty then adopt s name bytes b (some l)
    else
      let same := s.source == .stored bytes
      { s with files.loading := none, files.lease := some l, files.binding := some l,
               verified := same, fileNotice := if same then .none else .kept,
               files.different := !same }
  | none =>
    match s.files.saving with
    | some job =>
      if job.closing.all (valid s) then send s (.write l job.bytes)
      else send (stopSave s "Close cancelled") (.release l)
    | none => send s (.release l)

def failed (s : Model) (op : FileOp) (l : Lease) (e : Failure) : Model :=
  match op with
  | .release | .releaseUnsupported | .releaseOversize =>
    notify { s with files.blocked := true, files.consent := none } "Couldn’t release file · Close this window"
  | .reread | .recheck =>
    if e == .tooLarge || e == .changed then notify (readError s .readFailed) (errorText e)
    else readError s .readFailed
  | .accept =>
    if s.files.starting then send (readError s .readFailed) (.release l)
    else if s.files.loading.isSome then readError s .readFailed
    else send (stopSave s (errorText e)) (.release l)
  | .write | .promote =>
    if (s.files.saving.bind (·.destination)).isSome then send (stopSave s (errorText e)) (.release l)
    else match e with
      | .io _ => stopSave { s with fileNotice := .writeFailed } ""
      | .uncertain =>
        -- Rename succeeded. The draft can still be cancelled, but the
        -- previous workbook no longer has a confirmed copy at this path.
        let doc := if s.files.saving.any (·.projected) then retainCurrent s else s.doc
        stopSave { s with doc, verified := false } (errorText e)
      | _ => stopSave { s with verified := false } (errorText e)

def reply (s : Model) (k : Document.Key) (o : Outcome) : Model :=
  -- World retains issued keys until the host observes a decline. A newer
  -- ordinary Save As may already exist when the old panel answers.
  if !s.files.outbox.any (·.key == k) then
    match o with
    | .staged _ obs => send s (.release obs.lease)
    | _ => s
  else
    let t := { s with files.outbox := s.files.outbox.filter (·.id != k.id) }
    match k.target, o with
    | .open, .failed (.owned _) => notify t "Already open"
    | .open, .cancelled => notify t "Open cancelled"
    | .open, .failed e | .new, .failed e => notify t (errorText e)
    | .open, .spawned _ | .new, .spawned _ => notify t ""
    | .confirm a, .choice choice =>
      if !valid t a then stopSave t "Close cancelled"
      else match choice with
        | .save => confirmSave t a
        | .discard => { t with files.consent := some ⟨a,t.draft,true⟩ }
    | .destination .., .staged name obs =>
      match t.files.saving with
      | some job =>
        -- A picker result is a URL, not a receipt for specific pre-existing bytes.
        -- Even a file created between panel acceptance and staging is protected.
        if obs.bytes.isSome then send (stopSave t "File exists · Choose a new name") (.release obs.lease)
        else if job.closing.all (valid t) then
          send { t with files.saving := some { job with destination := some (displayName name) } } (.accept obs.lease)
        else send (stopSave t "Close cancelled") (.release obs.lease)
      | none => send t (.release obs.lease)
    | .file .reread _, .observed obs => observed t obs
    | .file .accept _, .advanced l => accepted t l
    | .file .recheck _, .advanced l =>
      { t with verified := true, fileNotice := .none, files.lease := some l, files.binding := some l }
    | .file .write _, .advanced l =>
      match t.files.saving with
      | some job => if job.destination.isSome then send t (.promote l) else saved t l job
      | none => t
    | .file .promote _, .advanced l => (t.files.saving.map (saved t l)).getD t
    | .file op l, .failed e => failed t op l e
    | _, .released => t
    | _, .failed e => stopSave t (errorText e)
    | _, .cancelled => stopSave t (if t.files.consent.isSome then "Close cancelled" else "Save cancelled")
    | _, _ => t

def receiveFile (s : Model) (msg : Message) : Model × List Effect :=
  let t := match msg with
    | .bootstrap b => boot b
    | .close a => close s a
    | .revoke _ => withdraw s
    | .abandoned l => send s (.release l)
    | .reply k o => reply s k o
  -- Keep the notice through revoke, edits and intermediate lease changes.
  -- Only a terminal result replaces progress with the actual outcome.
  let t := if t.files.saving.isNone && !t.files.reading &&
      (t.fileNotice == .retryClose || t.fileNotice == .retryQuit) then
      { t with fileNotice := .none } else t
  followEditor s (t, [])

def status (s : Model) : Status :=
  { title := s.files.name, edited := s.doc.dirty || s.editing,
    binding := s.files.binding, requests := s.files.outbox }

def profile : Profile Model := ⟨receiveFile, status, vote⟩

/-- Ordinary input uses precisely the desktop route. Repair the scroll only
after adoption. Never touch a refused editor or give a stale Edit item power. -/
def run (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Effect :=
  let s := if s.app.files.reveal then
      let sel := s.app.page.selection
      let endpoint := if s.app.editing && !s.app.naming then sel.origin else sel.focus
      let visible := revealCell s.app ((s.ui.setScroll xAxis 0).setScroll yAxis 0) endpoint
      let (ui, laid) := Runtime.lay (documentApp cfg) cfg s.app s.pointer [] visible
      Runtime.cancelPress { s with ui, laid, app.files.reveal := false }
    else s
  let (next, es) := focusedStep cfg s e
  let refused := match localEvent s e, next.app.notice with
    | .insertText .., .tooLong | .setMarked .., .tooLong | .paste .., .tooLong
    | .paste .., .rejectedPaste _ | .paste .., .singleLine
    | .setMarked .., .staleRange | .insertText .., .staleRange => true
    | _, _ => false
  let t := if next.app.files.consent.isSome && refused then withdraw next.app else checkConsent next.app
  let t := if next.app.files.consent.isNone &&
      (t.doc.revision != s.app.doc.revision || t.field.text != s.app.field.text || t.editing != s.app.editing) then
      { t with files.message := "" } else t
  if t.files.message == next.app.files.message && t.files.consent.isSome == next.app.files.consent.isSome
    then ({ next with app := t }, es)
  else
    let (ui, laid) := Runtime.lay (documentApp cfg) cfg t next.pointer [] next.ui
    let menu := commands t (ui.focus.any (·.claim == 55))
    let surfaces := next.surfaces.map fun
      | Runtime.Shown.bar 9 _ => Runtime.Shown.bar 9 menu
      | other => other
    ({ next with app := t, ui, laid, surfaces }, es)

def step (cfg : Runtime.Config) (s : Session Model) (events : ByteArray) : Session Model :=
  Runtime.runDocumentBytes (documentApp cfg) cfg profile (run cfg)
    { s with state.app.files.issued := s.world.issued } events

end Client
end Sheet.Desktop
