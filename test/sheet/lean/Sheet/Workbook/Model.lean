module

public import Sheet.Formula

/-! Durable data only. Names are for people, page ids are for references. The file,
editor, calculation cache and undo stacks live outside Book. -/

@[expose] public section
namespace Sheet.Workbook

def maxPages := 16
def maxNameBytes := 64
def maxLabelBytes := 128
def maxSourceBytes := 1024
def maxPageBytes := 65536
def maxPlainPasteBytes := maxPageBytes + rowCount * (colCount + 1)
-- Every byte could double, plus two quotes per field, TABs and CRLF.
def maxPasteBytes := 2 * maxPageBytes + 2 * rowCount * colCount + rowCount * (colCount + 1)
def maxBookBytes := 262144
def maxFileBytes := 524288
def minWidth := 40
def maxWidth := 640

inductive Error where
  | invalidInteger | emptyPaste | invalidQuote | jagged | overflow | control | tooLarge
  | invalidName | duplicateName | invalidId | lastPage | invalidIndex
  | invalidWidth | invalidFreeze | version | corrupt
deriving BEq, Repr, DecidableEq

def Error.message : Error → String
  | .invalidInteger => "Whole numbers only. Use mixed paste for text, formulas or empty cells."
  | .emptyPaste => "No text to paste."
  | .invalidQuote => "Quote the whole field and double any internal quotes."
  | .jagged => "Every row needs the same number of cells."
  | .overflow => "The selection would extend beyond the sheet."
  | .control => "Use single-line text without control characters."
  | .tooLarge => "This exceeds a workbook size limit."
  | .invalidName => "Enter a visible name without direction controls."
  | .duplicateName => "A sheet already has this name."
  | .invalidId => "Missing or duplicate sheet identifier."
  | .lastPage => "A workbook needs at least one sheet."
  | .invalidIndex => "Choose a position within the sheet list."
  | .invalidWidth => "Column width must be between 40 and 640."
  | .invalidFreeze => "Leave at least one unfrozen row."
  | .version => "Unsupported workbook version."
  | .corrupt => "Incomplete or invalid workbook."

inductive Align where
  | auto | left | center | right
deriving BEq, Repr, DecidableEq

inductive Fill where
  | none | gray | blue | green | yellow | orange | red | purple
deriving BEq, Repr, DecidableEq

inductive NumberFormat where
  | general | integer | decimal | currency | percent
deriving BEq, Repr, DecidableEq

structure Style where
  align : Align := .auto
  bold : Bool := false
  italic : Bool := false
  fill : Fill := .none
  format : NumberFormat := .general
deriving BEq, Repr, DecidableEq

/-- Absent fields leave each destination's own style intact. -/
structure StylePatch where
  align : Option Align := none
  bold : Option Bool := none
  italic : Option Bool := none
  fill : Option Fill := none
  format : Option NumberFormat := none
deriving BEq, Repr, DecidableEq

def Style.apply (s : Style) (p : StylePatch) : Style :=
  ⟨p.align.getD s.align, p.bold.getD s.bold, p.italic.getD s.italic,
   p.fill.getD s.fill, p.format.getD s.format⟩

structure Cell where
  source : String := ""
  style : Style := {}
  /-- V2 treated bare amounts other than integers as opaque text. -/
  legacyLabel : Bool := false
deriving BEq, Repr, DecidableEq

/-- Same grammar as Sheet.parseInteger, without constructing a big integer. -/
def isInteger (s : String) := !s.contains '_' && s.isInt

def Cell.isLabel (c : Cell) : Bool :=
  !c.source.isEmpty && !c.source.startsWith "=" && (c.legacyLabel || !Formula.isAmount c.source)

def maxObjects := 8

structure Table where
  name : String := ""
  header : Bool := true
  stripes : Bool := true
  totals : Bool := true
deriving BEq, Repr, DecidableEq

/-- The series anchor is the first cell of the selected row or column. -/
structure Chart where
  first : Pos
  across : Bool := false
  dots : Bool := false
deriving BEq, Repr, DecidableEq

inductive ObjectKind where
  | table (options : Table)
  | chart (options : Chart)
deriving BEq, Repr, DecidableEq

structure Artifact where
  area : Selection
  kind : ObjectKind
deriving BEq, Repr, DecidableEq

def Artifact.name (a : Artifact) : String :=
  match a.kind with
  | .table t => t.name
  | .chart _ => ""

def overlaps (a b : Selection) :=
  a.origin.row ≤ max b.anchor.row b.focus.row && b.origin.row ≤ max a.anchor.row a.focus.row &&
  a.origin.col ≤ max b.anchor.col b.focus.col && b.origin.col ≤ max a.anchor.col a.focus.col

def Artifact.blocks (a : Artifact) (area : Selection) : Bool :=
  match a.kind with
  | .table _ => overlaps a.area area
  | .chart _ => false

structure Page where
  id : Nat := 1
  name : String := "Sheet 1"
  selection : Selection := ⟨⟨0, 0⟩, ⟨0, 0⟩⟩
  cells : Vector (Vector Cell colCount) rowCount := .replicate _ (.replicate _ {})
  widths : Vector (Option Nat) colCount := .replicate _ none
  frozenRows : Nat := 0
  objects : List Artifact := []
deriving BEq, Repr, DecidableEq

def Page.get (p : Page) (atPos : Pos) : Cell := p.cells[atPos.row.val][atPos.col.val]

structure Snapshot where
  sheets : List Page := [{}]
  activeId : Nat := 1
deriving BEq, Repr, DecidableEq

/-- Undo never rewinds the allocator, even across save and reopen. -/
structure Book extends Snapshot where
  nextId : Nat := 2
deriving BEq, Repr, DecidableEq

def Book.find? (b : Book) (id : Nat) := b.sheets.find? (·.id == id)

/-- Total projection. All admitted books have exactly one match. -/
def Book.active (b : Book) : Page := (b.find? b.activeId).getD {}

def Page.sourceBytes (p : Page) : Nat :=
  p.cells.foldl (fun n row => row.foldl (fun m c => m + c.source.utf8ByteSize) n) 0

def Page.inputsFit (p : Page) : Bool :=
  p.sourceBytes ≤ maxPageBytes &&
  p.cells.all fun row => row.all fun c => c.source.utf8ByteSize ≤ maxSourceBytes

/-- Compare the inputs to a cached calculation after a document transition. -/
def Page.sameSources (p q : Page) : Bool :=
  Formula.positions.all fun pos =>
    (p.get pos).source == (q.get pos).source && (p.get pos).legacyLabel == (q.get pos).legacyLabel

/-- Cache once per source grid. Labels are blank to references and aggregates.
Even an unchecked page cannot feed oversized integers to the parser. -/
def Page.recalc (p : Page) : Formula.Results :=
  if p.inputsFit then Formula.recalc fun pos =>
    let c := p.get pos
    if c.isLabel then "" else c.source
  else ⟨.replicate _ (.replicate _ (.error .limit))⟩

theorem Page.recalc_eq (p q : Page) (hp : p.inputsFit) (hq : q.inputsFit)
    (same : p.sameSources q) : p.recalc = q.recalc := by
  simp only [recalc, hp, hq, ↓reduceIte]
  apply congrArg Formula.recalc
  funext pos
  have mem : pos ∈ Formula.positions :=
    List.mem_flatMap.mpr ⟨pos.row, List.mem_finRange _,
      List.mem_map.mpr ⟨pos.col, List.mem_finRange _, rfl⟩⟩
  obtain ⟨src, kind⟩ := Bool.and_eq_true _ _ |>.mp (List.all_eq_true.mp same pos mem)
  simp only [Cell.isLabel, eq_of_beq src, eq_of_beq kind]
  rfl

def singleLine (s : String) : Bool :=
  s.toSlice.all fun c =>
    let n := c.toNat
    n ≥ 32 && (n < 127 || n ≥ 160) && n != 0x2028 && n != 0x2029

def Cell.check (c : Cell) : Except Error Unit := do
  if c.source.utf8ByteSize > maxSourceBytes then throw .tooLarge
  if c.legacyLabel && (isInteger c.source || !Formula.isAmount c.source) then throw .corrupt
  if !singleLine c.source then throw .control
  if c.source.utf8ByteSize > maxLabelBytes && c.isLabel then throw .tooLarge

def validWidth : Option Nat → Prop
  | none => True
  | some n => minWidth ≤ n ∧ n ≤ maxWidth

instance (w : Option Nat) : Decidable (validWidth w) := by
  cases w <;> unfold validWidth <;> infer_instance

/-- Finite fields in the durable format. Kept decidable for the encoder and its proof. -/
abbrev Page.Fits (p : Page) : Prop :=
  p.id < 4294967296 ∧ p.name.utf8ByteSize ≤ maxNameBytes ∧ p.frozenRows < rowCount ∧
  (∀ w ∈ p.widths.toList, validWidth w) ∧
  (∀ row ∈ p.cells.toList, ∀ c ∈ row.toList, c.source.utf8ByteSize ≤ maxSourceBytes) ∧
  p.objects.length ≤ maxObjects ∧ ∀ a ∈ p.objects, a.name.utf8ByteSize ≤ maxNameBytes

abbrev Book.Fits (b : Book) : Prop :=
  b.sheets.length ≤ maxPages ∧ b.activeId < 4294967296 ∧ b.nextId < 4294967296 ∧
  ∀ p ∈ b.sheets, p.Fits

def Page.nameKey (p : Page) := p.name.trimAscii.toString.toLower

-- Treat directional overrides and isolates as unsafe even next to visible text.
def bidiControl (c : Char) : Bool :=
  let n := c.toNat
  n == 0x061c || n == 0x200e || n == 0x200f || (0x202a ≤ n && n ≤ 0x202e) ||
  (0x2066 ≤ n && n ≤ 0x206f)

/-- Conservative tab-name screen. Allow joiners inside ordinary text and emoji,
but separators, format characters and common invisible fillers alone do not name a tab. -/
def oldInvisible (c : Char) : Bool :=
  let n := c.toNat
  let between := fun lo hi => decide (lo ≤ n ∧ n ≤ hi)
  n == 32 || n == 0xa0 || n == 0xad || n == 0x34f || between 0x600 0x605 ||
  n == 0x6dd || n == 0x70f || between 0x890 0x891 || n == 0x8e2 ||
  between 0x115f 0x1160 || n == 0x1680 || between 0x180b 0x180f ||
  between 0x2000 0x200d || n == 0x202f || n == 0x205f || between 0x2060 0x2065 ||
  n == 0x2800 || n == 0x3000 || n == 0x3164 || between 0xfe00 0xfe0f || n == 0xfeff ||
  n == 0xffa0 || between 0xfff9 0xfffb || n == 0x110bd || n == 0x110cd ||
  between 0x13430 0x1343f || between 0x1bca0 0x1bca3 || between 0x1d173 0x1d17a ||
  between 0xe0000 0xe01ef

def invisible (c : Char) : Bool :=
  oldInvisible c || [0x17b4, 0x17b5, 0x1d159].contains c.toNat

def validName (name : String) : Bool :=
  name.utf8ByteSize ≤ maxNameBytes && singleLine name && !name.toList.any bidiControl && !name.toList.all invisible

def checkObjects : List Artifact → Except Error Unit
  | [] => .ok ()
  | a :: rest => do
    match a.kind with
    | .table t =>
      if !t.name.isEmpty && !validName t.name then throw .invalidName
      if rest.any (·.blocks a.area) then throw .corrupt
    | .chart c =>
      let start := if c.across then c.first.col == a.area.origin.col else c.first.row == a.area.origin.row
      if !start || !a.area.contains c.first then throw .corrupt
    checkObjects rest

def Book.checkContents (b : Book) : Except Error Unit := do
  if b.sheets.isEmpty then throw .lastPage
  if b.sheets.any (fun p => p.sourceBytes > maxPageBytes) ||
      b.sheets.foldl (fun n p => n + p.sourceBytes) 0 > maxBookBytes then throw .tooLarge
  let ids := b.sheets.map (·.id)
  if !ids.contains b.activeId || ids.any (fun i => i == 0 || i ≥ b.nextId) ||
      ids.eraseDups.length != ids.length then throw .invalidId
  -- Allow an existing v2 name to survive export. Creation and rename are stricter.
  if b.sheets.any (fun p => !singleLine p.name || p.name.toList.any bidiControl || p.name.toList.all oldInvisible) then throw .invalidName
  if (b.sheets.map Page.nameKey).eraseDups.length != b.sheets.length then throw .duplicateName
  for p in b.sheets do
    checkObjects p.objects
    for row in p.cells do
      for c in row do c.check

/-- Bound aggregate input before inspecting text. Validate a complete candidate before
publishing any edit, and again on both sides of the storage boundary. -/
def Book.check (b : Book) : Except Error Unit :=
  if b.Fits then b.checkContents
  else if b.sheets.length > maxPages then .error .tooLarge
  else if b.sheets.any (fun p => p.frozenRows ≥ rowCount) then .error .invalidFreeze
  else if b.sheets.any (fun p => !p.widths.all (fun w => decide (validWidth w))) then .error .invalidWidth
  else .error .tooLarge

theorem Book.fits_of_check (b : Book) (ok : b.check = .ok ()) : b.Fits := by
  unfold check at ok
  split at ok
  · assumption
  · repeat
      first | contradiction | split at ok

end Sheet.Workbook
