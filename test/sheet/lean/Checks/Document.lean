import Worksheet.Document

namespace Sheet.Desktop.Tests.Documents
open Cairn Cairn.Document

def start (seed : Bootstrap := .new "Untitled") : Session Model :=
  Client.step {} (Runtime.initDocument (documentApp {}) {} 944 728 200)
    (encodeBatch 55 [.document (.bootstrap seed), .input (.clock {})])

def run (s : Session Model) (xs : List Input) := Client.step {} s (encodeBatch 55 xs)
def response (r : Document.Request) (o : Outcome) : Input := .document (.reply r.key o)
def attempt : Attempt := ⟨4,.window⟩
def close : Input := .document (.close attempt)
def revoke : Input := .document (.revoke attempt)
def copy : Input := .input (.surface 9 (.key (.char 's') {command := true, shift := true}))
def save : Input := .input (.surface 9 (.key (.char 's') {command := true}))
def paste (x : String) : Input := .input (.paste x)
def confirm : Document.Request := ⟨1,.confirm attempt "Untitled"⟩
def asking := run (start (.new "Untitled")) [paste "1",close]
def picker := run asking [response confirm (.choice .save)]
def old : Document.Request := ⟨2,.destination none (some attempt) "Untitled.sheet"⟩
def fresh (id : UInt64) : Document.Request := ⟨id,.destination none none "Untitled.sheet"⟩

#guard asking.requests == [confirm] && picker.requests == [old]

-- A withdrawn panel key can still be pending in World until the host
-- processes our decline. It must never act on the replacement's job.
def interrupt (e : Input) (reply : Input) :=
  [.input (.clock {}), paste "2", e, copy, reply]
def late (e : Input) := run picker (interrupt e (response old (.staged "Old.sheet" ⟨1,none⟩)))
def another := paste "3"
def right : Input := .input (.key .right {})
#guard [another,right].all fun e =>
  let t := late e
  t.requests == [fresh 3, ⟨4,.release 1⟩] && t.state.app.files.saving.isSome &&
    (run t [revoke, .document (.reply ⟨4,.file .accept 1⟩ (.advanced 2))]).requests.isEmpty

#guard [Outcome.cancelled, .failed (.io 2)].all fun o =>
  let t := run picker (interrupt another (response old o))
  t.requests == [fresh 3] && t.state.app.files.saving.isSome

#guard [Outcome.cancelled, .choice .save, .choice .discard, .failed .busy].all fun o =>
  let t := run asking (interrupt right (response confirm o))
  t.requests == [fresh 2] && t.state.app.files.saving.isSome

def complete (t : Session Model) (id : UInt64) (text : String) (skip : UInt64 := 0) : Bool :=
  let a := run t [revoke,response (fresh id) (.staged "Right.sheet" ⟨3,none⟩)]
  let id := id + skip
  let b := run a [.document (.reply ⟨id+1,.file .accept 3⟩ (.advanced 4))]
  let c := run b [.document (.reply ⟨id+2,.file .write 4⟩ (.advanced 5))]
  let d := run c [.document (.reply ⟨id+3,.file .promote 5⟩ (.advanced 6))]
  a.requests == [⟨id+1,.accept 3⟩] && c.requests == [⟨id+3,.promote 5⟩] &&
    c.state.app.files.binding.isNone && d.state.app.files.binding == some 6 && !d.state.app.doc.dirty &&
    match b.requests with
    | [⟨_,.write 4 bytes⟩] =>
      (Workbook.decode bytes).toOption.any (fun w => (w.active.get ⟨0,0⟩).source == text)
    | _ => false

-- The detached release used id 4. Its receipt must leave the new snapshot with id 3 intact.
def released := run (late another) [.document (.reply ⟨4,.file .release 1⟩ .released)]
#guard released.state.app.files.outbox == [fresh 3] &&
  (run released [revoke,response (fresh 3) (.staged "Right.sheet" ⟨3,none⟩)]).requests == [⟨5,.accept 3⟩]
#guard complete (run picker (interrupt another (response old .cancelled))) 3 "3" &&
  complete (run asking (interrupt right (response confirm (.choice .discard)))) 2 "2"

def freshWindow := start (.new "Untitled")
def cleanVote := run freshWindow [close]
def tooLong := String.ofList (List.replicate 1025 '8')
def drafted := run freshWindow [.input (.insertText "12"), close]
def discard := response confirm (.choice .discard)
def declined (s : Session Model) := Client.vote s.state.app attempt == .decline
#guard [Input.input (.insertText tooLong), .input (.setMarked tooLong 0 1 none), paste tooLong].all fun e =>
  let a := run cleanVote [e]
  let b := run drafted [discard,e]
  let c := run drafted [e,discard]
  declined a && declined b && declined c && b.state.app.field == drafted.state.app.field &&
    c.state.app.field == drafted.state.app.field && b.state.app.notice == .tooLong &&
    (run a [revoke,.document (.close ⟨5,.window⟩), .input (.pointerHover ⟨1,1⟩), .input (.clock {})]).state.app.files.consent.isSome

def proposal (s : Session Model) : Session Model :=
  run s [.input (.menuSelect 9 (formulaRef s.state.app))]
def refusedProposal (s : Session Model) (id : UInt64) : Bool :=
  let t := run s [close]
  let u := run t [.document (.reply ⟨id,.confirm attempt⟩ (.choice .save))]
  t.requests.length == 1 && u.requests.isEmpty && declined u &&
    u.state.app.field == s.state.app.field && u.state.app.book == s.state.app.book &&
    u.state.app.reuse.isSome && u.state.app.files.message == "Finish this entry before saving"

def source := run freshWindow [paste "1\t2"]
def chooser := proposal source
#guard [chooser, run chooser [.input (.insertText "SU")], run chooser [.input (.key .backspace {})]].all
  (refusedProposal · 1)

#guard complete released 3 "3" 1

def click (s : Session Model) (r : ControlRef) (n := 1) : Session Model :=
  match Runtime.find s.state.laid r with
  | none => s
  | some f =>
    let p := f.visible.center
    run s [.input (.pointerMove p), .input (.pointerDown p .primary n {}), .input (.pointerUp p .primary {})]

def load (s : Session Model) : Session Model :=
  let bytes := (Workbook.encode s.state.app.book.current).toOption
  run (start (.open "Bound.sheet" ⟨1,bytes⟩)) [.document (.reply ⟨1,.file .accept 1⟩ (.advanced 2))]

def bound := load freshWindow
def choose (id : UInt64) (a := attempt) : Input := .document (.reply ⟨id,.confirm a⟩ (.choice .save))
def success (id : UInt64) (op : FileOp) (l : Lease) : Input :=
  .document (.reply ⟨id,.file op l⟩ (.advanced (l+1)))

#guard [true,false].all fun dbl =>
  ["=1+1","=1/0","17"].all fun str =>
    let s := run freshWindow [paste str]
    let t := if dbl then click s (cellRef ⟨0,0⟩) 2 else click s (editor s.state.app)
    let u := run (run t [close]) [choose 1]
    t.state.app.inField && !t.state.app.editing && u.requests == [old]

def savedChooser := proposal (load source)
#guard !savedChooser.state.app.doc.dirty && refusedProposal savedChooser 2
#guard let t := run savedChooser [.input (.insertText "SUM(A1:B1)"),close]
  let u := run t [choose 2]
  match u.requests with
  | [⟨3,.write 2 bytes⟩] =>
    (Workbook.decode bytes).toOption.any fun w => (w.active.get ⟨1,0⟩).source == "=SUM(A1:B1)"
  | _ => false

def quit : Attempt := ⟨7,.application⟩
def quitting (s : Session Model) (e : Input) (id : UInt64) :=
  run (run s [e, .document (.close quit)]) [choose id quit]
def veto : Input := .document (.revoke quit)
def committed (t : Session Model) :=
  let s := t.state.app
  s.files.consent.isNone && s.doc.revision == 1 && s.doc.saved == 1 && !s.doc.dirty &&
    s.files.binding.isSome && Client.vote s quit == .decline

def issued := quitting bound (paste "17") 2
def first := quitting freshWindow (paste "17") 1
#guard let a := run first [.document (.reply ⟨2,.destination none (some quit)⟩ (.staged "New.sheet" ⟨1,none⟩))]
  let b := run a [success 3 .accept 1]
  let c := run b [veto,success 4 .write 2]
  committed (run c [success 5 .promote 3]) && committed (run issued [veto,success 3 .write 2])

#guard let s := run bound [paste "17",.document (.close quit)]
  let t := run s [choose 2 quit,veto]
  t.requests.isEmpty && t.state.app.doc.dirty && t.state.app.files.saving.isNone

#guard let s := quitting bound (.input (.insertText "17")) 2
  let u := run s [veto,.input (.key .escape {}),paste "42",success 3 .write 2]
  s.state.app.files.saving.any (·.revision == 1) && u.state.app.doc.dirty &&
    (u.state.app.page.get ⟨0,0⟩).source == "42" && u.state.app.files.binding == some 3

def large := String.ofList (List.replicate 190 '7')
def wide := run bound [paste (large ++ "\t0"),save]
def selected := click wide (contextual wide.state.app 55 0)
def protectedAmount (events : List Input) : Bool :=
  let w := selected.state
  let t := (run selected events).state
  let menu := (Runtime.selectMenu t 9).getD []
  w.ui.focus == some (contextual w.app 55 0) && t.ui.focus == w.ui.focus &&
    t.app.book == w.app.book && t.app.field == w.app.field && t.effects.isEmpty &&
    [clearRef,undoRef].all fun r => MenuItem.enabledOf menu (scopedRef t.app r) == some false

#guard (run selected [success 2 .write 2]).state.app.files.binding == some 3 &&
  [[success 2 .write 2],[close,revoke]].all fun before =>
    [[],[Input.input (.menuSelect 9 (scopedRef wide.state.app clearRef))],
      [.input (.surface 9 (.key (.char 'z') {command := true}))], [.input .cut], [paste "9"]].all
        fun action => protectedAmount (before ++ action)

-- Typed errors and late replies carry no authority to end an entry.
def named := run bound [copy, .input (.menuSelect 9 ⟨33,0⟩), .input .selectAll, .input (.insertText "   ")]
def nameFailure : Input := .document (.reply ⟨2,.destination (some 2) none⟩ (.failed .unsafeFile))
#guard let t := run named [nameFailure]
  t.state.app.naming && t.state.app.field.textString == "   " && t.state.app.files.saving.isNone &&
    t.state.app.book == named.state.app.book && t.state.app.field == named.state.app.field &&
    t.state.app.files.binding == some 2 && t.state.app.files.message == Client.errorText .unsafeFile

#guard let s := proposal (run (load source) [copy])
  let t := run s [nameFailure]
  t.state.app.reuse.isSome && t.state.app.field == s.state.app.field &&
    t.state.app.book == s.state.app.book && t.state.app.editing && !t.state.app.doc.dirty

def staged : Input := .document (.reply ⟨2,.destination (some 2) none⟩ (.staged "Other.sheet" ⟨3,none⟩))
def copying := run (run bound [copy]) [staged]
#guard copying.requests == [⟨3,.accept 3⟩] &&
  let t := run copying [.document (.reply ⟨3,.file .accept 3⟩ (.failed .changed))]
  let u := run t [.document (.reply ⟨4,.file .release 3⟩ .released),copy]
  t.requests == [⟨4,.release 3⟩] && t.state.app.files.binding == some 2 &&
    u.requests == [⟨5,.destination (some 2) none "Bound.sheet"⟩]

-- Keep the original until promotion. The clean Save As wrote the pre-edit
-- bytes. A later commit remains unsaved even after successful promotion.
#guard let t := run copying [paste "9",success 3 .accept 3]
  let u := run t [success 4 .write 4]
  let v := run u [success 5 .promote 5]
  (Workbook.encode opening).toOption.any (fun bytes => t.requests == [⟨4,.write 4 bytes⟩]) &&
    u.requests == [⟨5,.promote 5⟩] && u.state.app.files.binding == some 2 &&
    u.state.app.files.name == "Bound.sheet" && v.state.app.files.binding == some 6 &&
    v.state.app.files.name == "Other.sheet" && v.state.app.doc.dirty &&
    (v.state.app.page.get ⟨0,0⟩).source == "9"

#guard let s := run bound [paste "9",save]
  [Failure.tooLarge,.uncertain,.changed].all fun reason =>
    let t := run s [.document (.reply ⟨2,.file .write 2⟩ (.failed reason)),save]
    t.requests.isEmpty && t.state.app.files.message == Client.errorText reason &&
      t.state.app.book == s.state.app.book && !saveEnabled t.state.app && saveAsEnabled t.state.app

#guard let s := start (.open "Read.sheet" ⟨1,(Workbook.encode opening).toOption⟩)
  let t := run s [.document (.reply ⟨1,.file .accept 1⟩ (.failed .busy))]
  t.requests == [⟨2,.release 1⟩] && t.state.app.files.binding.isNone && t.state.app.files.starting

#guard let s := start (.open "Read.sheet" ⟨1,some ⟨#[5]⟩⟩)
  let t := run s [.document (.reply ⟨1,.file .release 1⟩ .released),
    .document (.reply ⟨1,.file .releaseUnsupported 2⟩ .released)]
  let u := run t [.document (.reply ⟨1,.file .releaseUnsupported 1⟩ .released)]
  s.requests == [⟨1,.releaseUnsupported 1⟩] && t.world.pending == s.world.pending &&
    u.world.pending.isEmpty && u.state.app.files.outbox.isEmpty && u.state.app.files.binding.isNone

-- Inspect the actual minimum-size footer, through the encoded session.
def footer (s : Session Model) (text : String) :=
  (Runtime.documentOutput Client.profile s).frame.ax.any fun n =>
    n.label == text && n.rect.nonempty && n.rect.y > 540 && n.rect.x ≥ 0 && n.rect.x + n.rect.w ≤ 864

def waitForFile (write inspector : Bool) (a : Attempt) :=
  let progress := if write then "Saving…" else "Reading…"
  let label := progress ++ (if a.scope == .window then " · Close again when done" else " · Quit again when done")
  let small := run bound [.input (.resize ⟨864,580⟩)]
  let s := if inspector then small else run small [.input (.menuSelect 9 inspectorRef)]
  let issued := run s (if write then [paste "11",save] else [.input (.menuSelect 9 reopenRef)])
  let asked := run issued [.document (.close a)]
  let revoked := run asked [.document (.revoke a)]
  let edited := run revoked [paste "32"]
  let fail := run edited [.document (.reply ⟨2,.file (if write then .write else .reread) 2⟩ (.failed (.io 5)))]
  let ok := run edited [if write then success 2 .write 2 else
    .document (.reply ⟨2,.file .reread 2⟩ (.observed ⟨3,(Workbook.encode opening).toOption⟩))]
  let done := if write then ok else run ok [success 3 .recheck 3]
  let clean := if write then run revoked [success 2 .write 2] else
    let waiting := run revoked [.document (.reply ⟨2,.file .reread 2⟩ (.observed ⟨3,(Workbook.encode opening).toOption⟩))]
    run waiting [success 3 .accept 3]
  issued.state.app.inspector == inspector && footer issued progress &&
    (Runtime.documentOutput Client.profile asked).vote == some (a,.decline) &&
    asked.requests.isEmpty && (Runtime.documentOutput Client.profile revoked).vote.isNone &&
    [asked,revoked,edited].all (footer · label) && (write || footer ok label) &&
    footer clean "Saved" && footer done "Unsaved changes" &&
    footer fail (if write then "Save failed · Retry" else "Read failed") &&
    [done,fail].all (fun t => t.state.app.doc.dirty && (t.state.app.page.get ⟨0,0⟩).source == "32") &&
    [done,fail,clean].all (fun t => !(footer t label) && t.state.app.files.consent.isNone &&
      t.state.app.files.outbox.isEmpty && (run t [paste "44"]).state.app.doc.dirty)

#guard [true,false].all fun inspector => [attempt,quit].all (waitForFile true inspector)
#guard [true,false].all fun inspector => [attempt,quit].all (waitForFile false inspector)

def refusedName (s : Session Model) (id : UInt64) (status : String) : Bool :=
  let sent := run s [copy]
  let t := run sent [.document (.reply ⟨id,.destination s.state.app.files.lease none⟩
    (.staged "Busy.sheet" ⟨3,some ⟨#[1]⟩⟩))]
  let u := run t [.document (.reply ⟨id+1,.file .release 3⟩ .released)]
  let labels := (Runtime.documentOutput Client.profile u).frame.ax.toList.map (·.label)
  labels.contains "File exists · Choose a new name" && labels.contains status &&
    !labels.contains "All changes saved" && u.state.app.files.binding == s.state.app.files.binding &&
    u.state.app.doc == s.state.app.doc

#guard refusedName freshWindow 1 "Not saved" && refusedName bound 2 "Current file unchanged" &&
  refusedName (run bound [paste "11"]) 2 "Unsaved changes"

end Sheet.Desktop.Tests.Documents
