module

public import Cairn

/-! A linked test application for make document-check. Like DragTest it uses
test-only move ids, outside the framework ledger and the production archive.
The editor saves a single UTF-8 line. Its close consent belongs to a revision. -/

@[expose] public section
namespace Cairn.DocumentTest
open Claims Document

structure Snapshot where
  revision : Nat
  bytes : ByteArray
  closing : Option Attempt
  candidate : Option String := none

structure Model where
  name : String := "Untitled"
  field : Text.Field := {}
  revision : Nat := 0
  committed : Nat := 0
  saved : Nat := 0
  baseline : Option ByteArray := none
  binding : Option Lease := none
  job : Option Snapshot := none
  blocked : Bool := false
  next : UInt64 := 1
  published : UInt64 := 0
  outbox : List Document.Request := []
  active : Option Attempt := none
  asked : Option Nat := none
  discard : Option Nat := none
  declined : Bool := false
  tooLarge : Bool := false
  appearing : Nat := 0
  drags : Nat := 0
  openError : String := ""
  reading : Bool := false
  errors : Nat := 0

def enqueue (s : Model) (cmd : Command) : Model :=
  { s with next := s.next + 1, outbox := s.outbox ++ [⟨s.next, cmd⟩] }

def dirty (s : Model) := s.revision != s.saved

def busy (s : Model) := s.reading || s.outbox.any fun r => match r.command with
  | .new | .open => false
  | _ => true

def canSave (s : Model) := dirty s && s.committed == s.revision && !busy s && !s.blocked

def save (s : Model) (asNew : Bool) (closing : Option Attempt) : Model :=
  let bytes := s.field.textString.toUTF8
  let job : Snapshot := ⟨s.revision, bytes, closing, none⟩
  let cmd := match asNew, s.binding with
    | false, some l => Command.write l bytes
    | _, _ => .destination s.binding closing s.name
  enqueue { s with job := some job } cmd

/-- This format has one line. Leave room for the same text in the draw,
AX node, text input and a possible write. Also bound user-facing metadata. -/
def lineLimit : Nat := 524288

def displayName (n : String) := if n.utf8ByteSize ≤ 4096 then n else "Untitled"

def proposed (field : Text.Field) (op : TextOp) : Option Text.Field := do
  match op with
  | .insert text | .paste text | .setMarked text .. => guard (text.utf8ByteSize ≤ lineLimit)
  | _ => pure ()
  let next := (Text.Field.apply op field).1
  guard (next.textString.utf8ByteSize ≤ lineLimit)
  return next

def edit (s : Model) (op : TextOp) : Model :=
  match proposed s.field op with
  | none => { s with tooLarge := true, declined := true, discard := none, asked := none }
  | some field =>
    { s with field, tooLarge := false,
             revision := if field.text == s.field.text then s.revision else s.revision + 1 }

theorem refused_edit (s : Model) (op : TextOp) (h : proposed s.field op = none) :
    (edit s op).field = s.field ∧ (edit s op).revision = s.revision ∧
    (edit s op).tooLarge = true ∧ (edit s op).declined = true ∧ (edit s op).discard = none := by
  simp only [edit, h, and_self]

place ^9300 editor "Document" where
  does "Edit one line."

place ^9301 bar "Document menu" in ^9300 where
  does "Request a native document operation."

move ^9302 line (s : Model) "Edit" in ^9300 where
  does "Type and press Return."
  sees "The draft becomes the current revision."
  on edit (op : TextOp)
    emit := (edit s op, match op with
      | .copy | .cut => (Text.Field.apply op s.field).2
      | _ => [])
    post t := t.outbox = s.outbox ∧ t.saved = s.saved ∧
      (t.tooLarge = true → t.field = s.field ∧ t.revision = s.revision)
    sound := by
      intro s op
      unfold emit
      dsimp only
      unfold edit
      split
      · exact ⟨rfl, rfl, fun _ => ⟨rfl, rfl⟩⟩
      · exact ⟨rfl, rfl, by intro h; contradiction⟩
  on submit
    apply := { s with committed := s.revision }
    post t := t.committed = s.revision
    sound := by intro s; rfl

move ^9303 saveLine (s : Model) (k : Nat) "Save" in ^9300 where
  does "Save the committed revision."
  sees "A new request follows every earlier request."
  enabled := canSave s && k == s.revision
  on press
    apply := save s false none
    post t := t.next = s.next + 1 ∧ t.saved = s.saved ∧
      (t.job.map (·.revision)) = some s.revision
    sound := by intro s k _; exact ⟨rfl,rfl,rfl⟩

move ^9304 saveAs (s : Model) "Save As" in ^9300 where
  does "Choose another destination."
  sees "The current binding stays in place."
  enabled := !busy s && !s.blocked
  on press
    apply := save s true none
    post t := t.binding = s.binding ∧ t.baseline = s.baseline
    sound := by intro s _; exact ⟨rfl,rfl⟩

move ^9305 spawn (s : Model) (k : Nat) "New or Open" in ^9300 where
  does "Ask for another document."
  sees "One more request, in order."
  on press
    apply := enqueue s (if k == 0 then .new else .open)
    post t := t.outbox.length = s.outbox.length + 1
    sound := by intro s k; simp only [post, apply, enqueue, List.length_append, List.length_cons,
      List.length_nil]

move ^9306 late (s : Model) (k : Nat) "Late edit" in ^9300 where
  does "Add an edit on the second appearance pass."
  sees "The first pass reveals a second control."
  on press
    apply := { s with appearing := 1 }
    post t := t.appearing = 1
    sound := by intro s k; rfl
  on appear
    apply := if k == 1 then { s with appearing := 2 }
      else { edit s (.insert "!") with appearing := 0 }
    post t := k = 1 → t.appearing = 2
    sound := by intro s k h; subst k; rfl

move ^9307 dragLine (s : Model) "Drag" in ^9300 where
  does "Drag the marker."
  sees "The sample counter advances."
  on drag (d : Drag)
    apply := { s with drags := s.drags + 1 }
    post t := t.drags = s.drags + 1
    sound := by intro s d; rfl

move ^9308 quit (s : Model) "Quit" in ^9300 where
  does "Ask to quit."
  sees "Consent stays unchanged."
  on press
    emit := (s, [.quit])
    post t := t = s
    sound := by intro s; rfl

move ^9309 undoLine (s : Model) "Undo" in ^9300 where
  does "Undo the latest field edit."
  sees "The saved revision is unchanged."
  enabled := !s.field.undoStack.isEmpty
  on press
    apply := edit s .undo
    post t := t.saved = s.saved
    sound := by intro s _; unfold apply edit; split <;> rfl

move ^9310 readLine (s : Model) "Read" in ^9300 where
  does "Request bytes from the test handler."
  sees "Wait for the terminal reply before closing."
  on press
    emit := ({ s with reading := true }, [.request 37 (.readFile "test")])
    post t := t.reading = true
    sound := by intro s; rfl

def menu (s : Model) : List MenuItem :=
  [.submenu "File" none [
     .button ⟨9305, 0⟩ "New" true (some { key := .char 'n' }),
     .button ⟨9305, 1⟩ "Open" true (some { key := .char 'o' }),
     .button ⟨9303, s.revision⟩ "Save" (canSave s) (some { key := .char 's' }),
     .button ⟨9304, 0⟩ "Save As" (!busy s && !s.blocked), .info s.openError],
   .submenu "Edit" none [
     .button ⟨9309, 0⟩ "Undo" (!s.field.undoStack.isEmpty) (some { key := .char 'z' })],
   .submenu "View" none [
     .button ⟨9310, 0⟩ "Read", .info s!"Errors {s.errors}",
     .button ⟨9306, 0⟩ "Late", .button ⟨9308, 0⟩ "Quit", .info s!"Samples {s.drags}"]]

def view (s : Model) (ui : UI) : Node :=
  .box { width := .fill, height := .fill } none [
    .field { width := .fill, height := .fixed 40 } {}
      { ref := ⟨9302, 0⟩, role := .textField, label := "Line" }
      (s.field.view (ui.focus == some ⟨9302, 0⟩)),
    .box { width := .fill, height := .fixed 40 }
      (some { ref := ⟨9307,0⟩, label := s!"Samples {s.drags}", drag := true }) [],
    .box { width := .fill, height := .fixed 40 }
      (if s.appearing == 0 then none else
        some { ref := ⟨9306, s.appearing⟩, label := "Late", appear := true })
      (if s.tooLarge then [.text {} "Edit too large"] else [])]

def machine : Machine Model := { init := {}, moves := moves% }

def app : App Model :=
  { machine.toApp [.window 9300 "Line" view, .menuBar 9301 menu] (claims%) (some ⟨9302,0⟩) with
    receive := fun s m => match m with
      | .reply 37 (.failed .invalid _) => ({ s with reading := false, errors := s.errors + 1 }, [])
      | _ => (s, [])
    minSize := fun _ => ⟨320, 140⟩
    initEffects := [.setTimer "init" 100], subscriptions := fun _ => [.every 500] }

def parse (b : ByteArray) : Option Text.Field := do
  guard (b.size ≤ lineLimit)
  let text ← String.fromUTF8? b
  let f := Text.Field.ofString text
  guard (f.textString.toUTF8 == b)
  return f

def seed : Bootstrap → Model
  | .new n => { name := displayName n }
  | .open n o =>
    match o.bytes.bind parse with
    | some field => enqueue { name := displayName n, field, baseline := o.bytes } (.accept o.lease)
    | none => enqueue { name := "Invalid", blocked := true } (.release o.lease)
  | .recovered _ b =>
    match parse b with
    | some field => { field, revision := 1, committed := 1 }
    | none => { name := "Invalid", blocked := true }

/-- The editor serializes saves. A close-only accept or write still in this
batch can be withdrawn. Preserve a published job until its terminal reply.
Promotion finishes a write that has already succeeded. -/
def withdraw (s : Model) : Model := Id.run do
  let some job := s.job | return s
  if job.closing.isNone then return s
  for r in s.outbox do
    match r.command with
    | .destination .. => return { s with job := none }
    | .accept l | .write l _ =>
      if r.id > s.published then
        let t := { s with job := none, outbox := s.outbox.filter (·.id != r.id) }
        return if job.candidate.isSome then enqueue t (.release l) else t
    | _ => pure ()
  return s

def beginClose (s : Model) (a : Option Attempt) : Model :=
  let s := withdraw s
  let old := s.outbox.filter fun r => r.command.target.attempt.isNone
  let t := { s with active := a, discard := none, declined := false, asked := none, outbox := old }
  match a with
  | some a => if dirty t && !busy t then
      enqueue { t with asked := some t.revision } (.confirm a t.name) else t
  | none => t

def finish (s : Model) (job : Snapshot) (l : Lease) : Model :=
  { s with name := job.candidate.getD s.name, saved := job.revision,
           baseline := some job.bytes, binding := some l, job := none }

def fail (s : Model) (uncertain := false) : Model :=
  { s with job := none, declined := true, blocked := s.blocked || uncertain }

def receiveReply (s : Model) (k : Document.Key) (o : Outcome) : Model :=
  let t := { s with outbox := s.outbox.filter (·.key != k) }
  match k.target, o with
  | .open, .failed .unaccepted => { t with openError := "Invalid document" }
  | .open, .failed (.io n) => { t with openError := s!"Read error {n}" }
  | .new, _ | .open, _ => t
  | .confirm a, .choice c =>
    if t.asked != some t.revision then fail t else
    match c with
    | .discard => { t with discard := t.asked }
    | .save => if t.blocked then fail t else save t false (some a)
  | .destination _ _, .staged n obs =>
    match t.job with
    | some job =>
      -- This example never overwrites an existing Save As destination.
      if obs.bytes.isSome then enqueue (fail t) (.release obs.lease)
      else enqueue { t with job := some { job with candidate := some (displayName n) } } (.accept obs.lease)
    | none => enqueue (fail t) (.release obs.lease)
  | .file .accept _, .advanced l =>
    match t.job with
    | none =>
      -- Simulate late validation after accept rotates the opening lease.
      if t.field.textString == "reject after accept" then enqueue t (.release l)
      else { t with binding := some l }
    | some job =>
      if job.closing.any (fun a => t.active != some a) then enqueue (fail t) (.release l)
      else enqueue t (.write l job.bytes)
  | .file .write _, .advanced l =>
    match t.job with
    | some job => if job.candidate.isSome then enqueue t (.promote l) else finish t job l
    | none => fail t
  | .file .promote _, .advanced l =>
    match t.job with
    | some job => finish t job l
    | none => fail t
  | .file .release _, .released => t
  | .file .release _, .failed _ => fail t true
  | .file .accept l, .failed _ =>
    -- An open observation still owns its reservation even after refusal.
    -- Retain the decoded draft and any intervening edits without a binding.
    if t.job.isNone then
      let recovered := { fail t with name := "Untitled", baseline := none,
                                      revision := max 1 t.revision }
      enqueue recovered (.release l)
    else enqueue (fail t) (.release l)
  | _, .failed .uncertain => fail t true
  | .file _ l, .failed _ =>
    if (t.job.bind (·.candidate)).isSome then enqueue (fail t) (.release l) else fail t
  | _, _ => fail t

def receive (s : Model) : Message → Model × List Effect
  | .bootstrap b =>
    let t := seed b
    -- A rejected child must have no authority to quit the application.
    let hidden := match b with | .open .. => t.blocked | _ => false
    (t, [.setTimer "seed" 20] ++ if hidden then [.quit] else [])
  -- Exercise a wake racing delivery of an already published approval.
  | .close a => (beginClose s (some a), if a.scope == .application then [.setTimer "close" 150] else [])
  | .revoke _ => (beginClose s none, [])
  | .reply k o => (receiveReply s k o, [])
  | .abandoned l => (enqueue s (.release l), [])

def decideClose (s : Model) (_ : Attempt) : CloseDecision :=
  if busy s then .wait
  else if s.declined then .decline
  else if !dirty s || s.discard == some s.revision then .accept else .decline

theorem accepts_current (s : Model) (a : Attempt) (h : decideClose s a = .accept) :
    busy s = false ∧ (s.revision = s.saved ∨ s.discard = some s.revision) := by
  unfold decideClose at h
  split at h
  · contradiction
  next free =>
    split at h
    · contradiction
    split at h
    next ok =>
      simp only [dirty, Bool.or_eq_true, Bool.not_eq_true', bne_eq_false_iff_eq, beq_iff_eq] at ok
      exact ⟨Bool.eq_false_iff.mpr free, ok⟩
    · contradiction

def profile : Profile Model where
  receive
  present s := { title := s.name, edited := dirty s, binding := s.binding, requests := s.outbox }
  decideClose

@[export cairn_app_init]
def appInit (w h sc : UInt32) := Runtime.initDocument app {} w h sc

def hasReplacement : Event → Bool
  | .insertText _ (some _) | .setMarked _ _ _ (some _) => true
  | .surface _ inner => hasReplacement inner
  | _ => false

/-- Explicit replacement routes two caret moves before the final edit.
Keep the refusal and invalidate consent, but restore the original field
including its history before layout and subsequent events. -/
def lineStep : Runtime.Handler Model := fun s e =>
  let cfg : Runtime.Config := {}
  if !hasReplacement e then Runtime.step app cfg s e else
  let (next, actions) := Runtime.route cfg.metrics s e
  let c := Runtime.act app (Runtime.admit app s e) actions
  let t := if c.app.tooLarge then { c.app with field := s.app.field } else c.app
  Runtime.finishDelivery app cfg next { c with app := t }

@[export cairn_app_step]
def appStep (s : Session Model) (events : ByteArray) :=
  let model := { s.state.app with published := s.world.issued }
  Runtime.runDocumentBytes app {} profile lineStep { s with state := { s.state with app := model } } events

@[export cairn_app_frame]
def appFrame (s : Session Model) := Runtime.documentFrameBytes profile s

/-- Independent of app admission. Swift checks each generated batch against
Lean's canonical encoding and every generated frame against the typed model. -/
@[export cairn_document_test_echo]
def echo (b : ByteArray) : ByteArray :=
  match decodeBatch b with
  | some (id,xs) => encodeBatch id xs
  | none => ByteArray.empty

@[export cairn_document_test_frame]
def corpus (seed : UInt32) : ByteArray :=
  let n := seed.toNat
  let a : Attempt := ⟨42, if n % 2 == 0 then .window else .application⟩
  let l : UInt64 := 4294967296 + seed.toUInt64
  let cmds : List Command := [.new, .open, .destination none none "Résumé",
    .destination (some l) (some a) "文", .confirm a "Save?", .reread l, .accept l, .recheck l,
    .write l ⟨(Array.range n).map (·.toUInt8)⟩, .promote l, .release l, .releaseUnsupported l, .releaseOversize l]
  let rs := cmds.zipIdx.map fun (cmd,i) => Document.Request.mk (i+1).toUInt64 cmd
  encodeOutput {
    session := 55, status := ⟨"✎", n % 2 == 1, some l, rs⟩, frame := Frame.single .empty,
    vote := some (a, match n % 3 with | 0 => .wait | 1 => .decline | _ => .accept) }

/-- A legacy session of the same ordinary app, for byte parity. -/
@[export cairn_document_test_legacy]
def legacy (events : ByteArray) : ByteArray :=
  let s := Runtime.initState { app with init := seed (.new "Untitled") } {} 320 160 100
  Runtime.frameBytes Frame.boundary (Runtime.stepBytesWithMenuKeys app {} Frame.boundary
    (Runtime.stepBytes app {} Frame.boundary s (encodeEvents #[.clock { mono := 100 }])) events)

end Cairn.DocumentTest
