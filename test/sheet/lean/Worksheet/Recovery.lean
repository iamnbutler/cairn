module
public import Worksheet.Interaction

/-! Private WSR1 checkpoint, independent of a workbook's public file version.
A projection is a whitelist. In particular a proposal borrows an input range,
but no pasteboard, outstanding request or text history crosses this boundary. -/
@[expose] public section
namespace Sheet.Desktop.Recovery
open Cairn Wire

inductive Target where
  | cell (atCell : Pos) (inlineField : Bool)
  | proposal (destination : Pos) (source : Selection)
  | sheet
  | table (index : Nat)
deriving BEq, Repr

structure Entry where
  sheet : Nat
  target : Target
  text : String
  anchor : Nat
  caret : Nat
  picked : Option Selection := none
  completion : Option Nat := none
deriving BEq, Repr

def entry (s : Model) : Option Entry := do
  guard s.editing
  let p := s.page.selection.origin
  let target := if s.naming then (s.tableName.map Target.table).getD .sheet
    else (s.reuse.map (Target.proposal p)).getD (.cell p s.inCell)
  -- Only a completed pick still ending at this caret is replaceable.
  let picked := if (pickedStart? s).isSome then s.pointing else none
  let completion := if s.highlighted < (choices s).length then some s.highlighted else none
  return ⟨s.page.id, target, s.field.textString, s.field.anchor, s.field.caret, picked, completion⟩

/-- Zero denotes a closed object panel. -/
def object (s : Model) :=
  if s.inspector && s.visiblePanel == .objects then s.index + 1 else 0

inductive Action where
  | skip | clear | store
deriving BEq, DecidableEq

/-- An in-place write of a projected entry may have displaced the clean
workbook even if the editor has since closed. Withdrawal drops unissued
writes. A pending destination picker cannot displace the original. -/
def pendingProjection (s : Model) : Bool :=
  s.files.saving.any (fun j => j.projected && j.destination.isNone) &&
    s.files.outbox.any fun r => match r.command with
      | .write .. => true
      | _ => false

def needed (s : Model) := s.doc.dirty || pendingProjection s || s.editing

def decideAction (old live changed : Bool) : Action :=
  if live then (if !old || changed then .store else .skip)
  else if old then .clear else .skip

theorem clear_iff (old live changed : Bool) :
    decideAction old live changed = .clear ↔ old = true ∧ live = false := by
  cases old <;> cases live <;> cases changed <;> decide

theorem store_iff (old live changed : Bool) :
    decideAction old live changed = .store ↔ live = true ∧ (old = false ∨ changed = true) := by
  cases old <;> cases live <;> cases changed <;> decide

-- One input batch can visit a second page, change its selection and return.
def selections (s : Model) := s.book.current.sheets.map (·.selection)

def action (s t : Model) : Action :=
  decideAction (needed s) (needed t)
    (s.doc.revision != t.doc.revision || s.doc.saved != t.doc.saved ||
     s.files.name != t.files.name || s.files.binding.isSome != t.files.binding.isSome ||
     s.page.id != t.page.id || selections s != selections t ||
     object s != object t || entry s != entry t)

theorem no_clear_draft (s t : Model) (h : t.editing) : action s t ≠ .clear := by
  intro eq
  have bad := ((clear_iff ..).mp eq).2
  simp only [needed, h, Bool.or_true] at bad
  contradiction

theorem no_clear_projected (s t : Model) (h : pendingProjection t) : action s t ≠ .clear := by
  intro eq
  have bad := ((clear_iff ..).mp eq).2
  simp only [needed, h, Bool.or_true, Bool.true_or] at bad
  contradiction

structure Item where
  generation : Nat
  bound : Bool
  name : String
  panel : Nat
  draft : Option Entry
  book : Workbook.Book
deriving BEq, Repr

def nameLimit := 4096
-- Header + checksum, serial, binding flag, display name, panel. Optional
-- draft with page key, longest target (tag and three cell keys), two scalar
-- offsets, a picked range, completion index and UTF-8 source. Finally a sized public workbook.
def limit := 4 + 4 + 8 + 1 + (4 + nameLimit) + 4 +
  (1 + 4 + (1 + 3*4) + 2*4 + (1 + 2*4) + (1 + 4) + (4 + max Workbook.maxNameBytes Workbook.maxSourceBytes)) +
  (4 + Workbook.maxFileBytes)

def putTarget : Target → List UInt8
  | .cell p direct => 0 :: Enc.u32 (cellKey p) ++ Enc.bool direct
  | .proposal p sel => 1 :: Enc.u32 (cellKey p) ++ Enc.u32 (cellKey sel.anchor) ++ Enc.u32 (cellKey sel.focus)
  | .sheet => [2]
  | .table i => 3 :: Enc.u32 i

def putEntry (d : Entry) :=
  Enc.u32 d.sheet ++ putTarget d.target ++ Enc.u32 d.anchor ++ Enc.u32 d.caret ++
    Document.Write.opt (fun s => Enc.u32 (cellKey s.anchor) ++ Enc.u32 (cellKey s.focus)) d.picked ++
    Document.Write.opt Enc.u32 d.completion ++ Enc.str d.text

def magic : List UInt8 := [87,83,82,1]

def packet (i : Item) (file : ByteArray) : ByteArray :=
  let body := Enc.u64 i.generation ++ Enc.bool i.bound ++ Enc.str i.name ++ Enc.u32 i.panel ++
    Document.Write.opt putEntry i.draft ++ Enc.bytes file
  ⟨(magic ++ Enc.u32 (Workbook.checksum body) ++ body).toArray⟩

def make (s : Model) (generation : Nat) : Item :=
  ⟨generation, s.files.binding.isSome, s.files.name, object s, entry s, s.book.current⟩

def pos : Dec Pos := do
  match position (← Dec.u32) with
  | some p => return p
  | none => Dec.fail

def target : Dec Target := do
  match ← Dec.byte with
  | 0 => return .cell (← pos) (← Dec.bool)
  | 1 => return .proposal (← pos) ⟨← pos, ← pos⟩
  | 2 => return .sheet
  | 3 => return .table (← Dec.u32)
  | _ => Dec.fail

def draft : Dec Entry := do
  let page ← Dec.u32
  let role ← target
  let a ← Dec.u32
  let c ← Dec.u32
  let picked ← Document.Read.opt (do return (⟨← pos, ← pos⟩ : Selection))
  let completion ← Document.Read.opt Dec.u32
  return ⟨page, role, ← Dec.str, a, c, picked, completion⟩

def validContext (b : Workbook.Book) (d : Entry) : Bool :=
  if d.picked.isNone && d.completion.isNone then true else
  let f := { Text.Field.ofString d.text "" with anchor := d.anchor, caret := d.caret }
  let t : Model := { book := { current := b }, doc := DocumentSave.loaded "" b,
                     field := f, editing := true, inField := true, pointing := d.picked }
  let t := { t with barContext := some (contextFor t (editor t)) }
  isFormula t && (match d.target with | .table _ | .sheet => false | _ => true) &&
    (d.picked.isNone || (pickedStart? t).isSome) &&
    d.completion.all (fun i => i < (candidates t).length)

def validEntry (b : Workbook.Book) (d : Entry) : Bool :=
  let p := b.active
  d.sheet == p.id && d.text.utf8ByteSize ≤ max Workbook.maxSourceBytes Workbook.maxNameBytes &&
    d.text.utf8ByteSize ≤ (match d.target with
      | .sheet | .table _ => Workbook.maxNameBytes
      | _ => if (Workbook.Cell.mk d.text {} false).isLabel then Workbook.maxLabelBytes else Workbook.maxSourceBytes) &&
    d.anchor ≤ d.text.length && d.caret ≤ d.text.length && Workbook.singleLine d.text &&
    validContext b d && match d.target with
    | .cell q _ => q == p.selection.origin
    | .proposal q sel =>
      p.selection == ⟨q,q⟩ && (p.get q).source.isEmpty && !sel.contains q
    | .sheet => true
    | .table i => p.objects[i]?.any fun a => match a.kind with
      | .table _ => true
      | _ => false

def validItem (i : Item) :=
  0 < i.generation && i.generation < 2^64 && i.name.utf8ByteSize ≤ nameLimit &&
    i.panel ≤ i.book.active.objects.length && i.draft.all (validEntry i.book)

/-- Check both directions. A bad projection must leave the last readable
copy in place, even when the committed workbook itself is valid. -/
def encode (i : Item) : Except Workbook.Error ByteArray := do
  if !validItem i then throw .corrupt
  let bytes := packet i (← Workbook.encode i.book)
  if bytes.size > limit then throw .tooLarge
  return bytes

def body : Dec Item := do
  let generation ← Dec.u64
  let bound ← Dec.bool
  let name ← Dec.str
  let panel ← Dec.u32
  let edit ← Document.Read.opt draft
  let .ok b := Workbook.decode (← Dec.bytes) | Dec.fail
  let i : Item := ⟨generation,bound,name,panel,edit,b⟩
  if validItem i then return i else Dec.fail

def decode (bytes : ByteArray) : Option Item := do
  guard (bytes.size ≤ limit)
  let bs := bytes.data.toList
  guard (bs.take 4 == magic)
  let (sum, payload) ← Dec.u32 (bs.drop 4)
  guard (Workbook.checksum payload == sum)
  Dec.run body payload

def describe (i : Item) : String :=
  let name := if !i.bound then "Untitled"
    else if Workbook.singleLine i.name && !i.name.toList.any Workbook.bidiControl then
      if i.name.length > 64 then (i.name.take 61).toString ++ "…" else i.name
    else "Worksheet"
  let target := match i.draft.map (·.target) with
    | none => "Unsaved workbook"
    | some (.cell p _) => "Entry in " ++ address p
    | some (.proposal p _) => "Formula for " ++ address p
    | some .sheet => "Sheet name"
    | some (.table n) => "Table name (item " ++ toString (n+1) ++ ")"
  name ++ " · " ++ i.book.active.name ++ "\n" ++ target

def resumeEntry (s : Model) (d : Entry) : Model :=
  let t := match d.target with
    | .cell _ direct => { s with inCell := direct }
    | .proposal _ sel => { s with reuse := some sel }
    | .sheet => renameStart s
    | .table n => beginName (showItem s n)
  let f := Text.Field.ofString d.text t.field.placeholder
  let t := { t with inField := true, editing := true, field := { f with anchor := d.anchor, caret := d.caret } }
  let t := syncBar t (some (editor t)) false false true false
  { t with pointing := d.picked, offerNames := d.completion.isSome, highlighted := d.completion.getD 0 }

def resume (s : Model) (i : Item) : Model :=
  let t := if i.panel == 0 then s else showItem s (i.panel - 1)
  (i.draft.map (resumeEntry t)).getD t

end Sheet.Desktop.Recovery
