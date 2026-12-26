import Checks.Document
import Checks.Workbook
namespace Sheet.Desktop.Tests.Documents
open Cairn Cairn.Document

def minus := run bound [.input (.insertText "-")]
#guard !minus.state.app.doc.dirty && minus.state.app.editing

def item (s : Session Model) := Recovery.make s.state.app 17
def checkpoint (s : Session Model) := (Recovery.encode (item s)).toOption.getD .empty
def restored (s : Session Model) := start (.recovered "" (checkpoint s))
def cancel := Input.input (.key .escape {})
def model (s : Session Model) := s.state.app
def stepAction (s t : Session Model) := Recovery.action (model s) (model t)

#guard let t := restored minus
  t.state.app.editing && t.state.app.field.textString == "-" &&
    t.state.app.doc.dirty && t.state.app.files.lease.isNone && t.requests.isEmpty &&
    (model (run t [cancel])).doc.dirty && stepAction t (run t [cancel]) == .store &&
    stepAction minus (run minus [cancel]) == .clear && stepAction bound minus == .store

def marked := run bound [.input (.setMarked "界🪨é" 1 2 none)]
def proposed := run savedChooser [.input (.insertText "SUM(A1:B1)")]
def nameDraft := run bound [.input (.menuSelect 9 ⟨33,0⟩), .input .selectAll, .input (.insertText "   ")]
#guard [minus,marked,proposed,nameDraft,source].all fun s =>
  let t := restored s
  Recovery.decode (checkpoint s) == some (item s) &&
    (model s).book.current == (model t).book.current && Recovery.entry (model s) == Recovery.entry (model t) &&
    (model t).field.marked.isNone && (model t).book.past.isEmpty &&
    (model t).files.binding.isNone && (model t).doc.dirty &&
    stepAction t (run t [.input (.pointerHover ⟨123,456⟩), .input (.clock {})]) == .skip

#guard let s := restored proposed
  (model s).reuse.isSome && (model (run s [cancel])).book.current == (model source).book.current

def malformed (d : Recovery.Entry) :=
  let bad := { item minus with draft := some d }
  let file := (Workbook.encode bad.book).toOption.getD .empty
  (Recovery.encode bad).toOption.isNone &&
    (Recovery.decode (Recovery.packet bad file)).isNone

#guard let edit := Recovery.Entry.mk 1 (.cell ⟨0,0⟩ true) "🪨" 1 1 none none
  [{ edit with sheet := 2 }, { edit with caret := 2 }, { edit with anchor := 2 },
   { edit with target := .table 1 }, { edit with target := .cell ⟨0,1⟩ true },
   { edit with target := .proposal ⟨0,0⟩ ⟨⟨0,0⟩,⟨1,1⟩⟩ },
   { edit with target := .sheet, text := large }, { edit with text := "\n" },
   { edit with text := tooLong }].all malformed

#guard let b := checkpoint proposed
  [b.set! 3 2, b.set! 5 (b[5]! + 1), b.extract 0 (b.size-1), b.push 0].all fun x =>
    (Recovery.decode x).isNone

def v1 : ByteArray := ⟨(([1,0,0,0,0,2,1] : List UInt8) ++ List.replicate 126 0).toArray⟩
open Workbook.Tests in
#guard [v1, normalized, (frame third).set! 0 3].all fun bytes =>
  let packet := Recovery.packet (item source) bytes
  (Recovery.decode packet).any fun i => (Workbook.decode bytes).toOption == some i.book

#guard let i := item minus
  (Recovery.decode (Recovery.packet i (v1.set! 0 5))).isNone &&
    ((Recovery.encode { i with panel := 1 }).toOption.bind Recovery.decode).isNone &&
    ((Recovery.encode { i with generation := 0 }).toOption.bind Recovery.decode).isNone

-- No request or clipboard state is part of recovery. Two equal drafts with
-- different generations have distinct bytes even with the same selection.
#guard let s := run minus [.input .copy, .input (.pointerHover ⟨44,33⟩)]
  checkpoint s == checkpoint minus && checkpoint asking == checkpoint (run freshWindow [paste "1"]) &&
    (Recovery.encode (Recovery.make (model minus) 18)).toOption != some (checkpoint minus)

#guard let a := quitting bound (.input (.insertText "17")) 2
  let b := run a [veto,cancel,paste "42"]
  let c := run b [success 3 .write 2]
  let saved := run issued [veto,success 3 .write 2]
  stepAction issued saved == .clear && stepAction b c != .clear &&
    ((model (restored c)).page.get ⟨0,0⟩).source == "42"

def returnKey := Input.input (.key .enter {})
def downKey := Input.input (.key .down {})
def pickedCell := click (run (click (run freshWindow [paste "3\t4\t99"]) (cellRef ⟨0,2⟩))
    [.input (.insertText "=")]) (cellRef ⟨0,0⟩)

#guard [chooser,run chooser [downKey],run chooser [.input (.insertText "SU")]].all fun s =>
  let a := model (run s [returnKey])
  let b := model (run (restored s) [returnKey])
  a.editing && a.book.current == b.book.current && Recovery.entry a == Recovery.entry b

#guard let t := model (click (restored pickedCell) (cellRef ⟨0,1⟩))
  t.field.textString == "=B1" && (t.page.get ⟨0,2⟩).source == "99"

#guard stepAction chooser (run chooser [downKey]) == .store &&
  malformed { sheet := 1, target := .cell ⟨0,0⟩ false, text := "=", caret := 1, anchor := 1, completion := some 87 } &&
  malformed { sheet := 1, target := .cell ⟨0,0⟩ true, text := "=A1", caret := 3, anchor := 3,
              picked := some ⟨⟨0,1⟩,⟨0,1⟩⟩ }

#guard let s := { model chooser with offerNames := false }
  let bytes := (Recovery.encode (Recovery.make s 15)).toOption.getD .empty
  let t := model (start (.recovered "" bytes))
  (choices t).isEmpty && t.reuse.isSome && Recovery.action (model chooser) s == .store

#guard let typed := run freshWindow [.input (.insertText "=A1")]
  (model (restored typed)).pointing.isNone &&
    ((model (click (restored typed) (cellRef ⟨0,1⟩))).page.get ⟨0,0⟩).source == "=A1"

def wideDraft (rows : Nat) :=
  let page : Workbook.Page := { widths := .replicate _ (some 190), frozenRows := rows,
                                  selection := ⟨⟨0,0⟩, ⟨15,7⟩⟩ }
  let book : Workbook.Book := { sheets := [page] }
  let i := { item minus with book, draft := some { sheet := 1, target := .cell ⟨0,0⟩ true,
                                                    text := "=-1", anchor := 3, caret := 3 } }
  Client.step {} (Runtime.initDocument (documentApp {}) {} 864 580 200)
    (encodeBatch 55 [.document (.bootstrap (.recovered "" ((Recovery.encode i).toOption.getD .empty))),
      .input (.clock {})])

#guard [0,1,2].all fun rows =>
  let s := (wideDraft rows).state
  s.app.inCell && s.ui.focus == some (editor s.app) && s.ui.scrollOf xAxis == 0 &&
    (Runtime.find s.laid (editor s.app)).any (·.visible.nonempty)

-- A has 5 on disk. Close projects 17. The private checkpoint must follow
-- the visible 5 once the user cancels, even before the install is confirmed.
def five := load (run freshWindow [paste "5"])
def seventeen := run five [.input (.insertText "17")]
def asking17 := run seventeen [.document (.close quit)]
def writing17 := run asking17 [choose 2 quit]
def confirmed17 := success 3 .write 2
def failed17 (e : Failure) : Input := .document (.reply ⟨3,.file .write 2⟩ (.failed e))
def beforeInstall := failed17 (.io 5)
def ambiguous := failed17 .uncertain

def hasFive (s : Session Model) :=
  let t := model (restored s)
  Recovery.needed (model s) && !t.editing && (t.page.get ⟨0,0⟩).source == "5" &&
    t.files.binding.isNone && t.doc.dirty

#guard [run writing17 [cancel], run writing17 [veto,cancel], run (run writing17 [veto]) [cancel]].all fun s =>
  stepAction writing17 s == .store && hasFive s && (model s).files.saving.isSome &&
    stepAction s (run s [beforeInstall]) == .clear && hasFive (run s [confirmed17]) &&
    hasFive (run s [ambiguous])

#guard [run writing17 [veto,ambiguous,cancel], run writing17 [ambiguous,cancel],
    run (run writing17 [ambiguous]) [cancel],run writing17 [veto,cancel,ambiguous]].all fun s =>
  hasFive s && !(model s).verified && saveAsEnabled (model s) && reopenEnabled (model s) &&
    !saveEnabled (model s) && (model s).files.saving.isNone

def discard17 := Input.document (.reply ⟨2,.confirm quit⟩ (.choice .discard))
#guard [run seventeen [cancel], run asking17 [veto,cancel], run asking17 [discard17,veto,cancel],
    run asking17 [choose 2 quit,veto,cancel], run writing17 [veto,beforeInstall,cancel],
    run writing17 [veto,cancel,beforeInstall], run writing17 [confirmed17]].all fun s =>
  stepAction seventeen s == .clear && !Recovery.needed (model s)

#guard let t := run writing17 [veto,ambiguous,cancel]
  let checking := run t [.input (.menuSelect 9 reopenRef)]
  let mismatch := run checking [.document (.reply ⟨4,.file .recheck 2⟩ (.failed .changed))]
  checking.requests == [⟨4,.recheck 2⟩] && hasFive mismatch && !saveEnabled (model mismatch) &&
    saveAsEnabled (model mismatch) && !Recovery.needed (model (run five [.input (.menuSelect 9 reopenRef)]))

end Sheet.Desktop.Tests.Documents
