module

public import Sheet.Workbook.Model
public import Sheet.Codec
import Cairn.Frame.Bytes

/-! Workbook v2/v3/v4 payload. Fixed geometry, bounded counts and length-prefixed UTF-8.
The byte format and the decoder's exact consumption are proved together. -/

namespace Sheet.Workbook.Payload
open Cairn.Wire

private abbrev Bytes := List UInt8

-- Check the declared length first. Only walk this field, not the entire remaining file.
private def readText (n : Nat) : Dec String := fun bs => do
  let part := bs.take n
  if part.length != n then none
  else
    let s ← String.fromUTF8? ⟨part.toArray⟩
    return (s, bs.drop n)

private def text (limit : Nat) : Dec String := do
  let n ← Dec.u32
  if n > limit then Dec.fail else readText n

private theorem text_enc {limit : Nat} {s : String} (h : s.utf8ByteSize ≤ limit)
    (small : limit < 4294967296) (r : Bytes) :
    text limit (Enc.str s ++ r) = some (s, r) := by
  have len : s.toUTF8.size = s.utf8ByteSize := by
    simp only [String.toUTF8_eq_toByteArray, String.size_toByteArray]
  have size : s.toUTF8.data.toList.length = s.toUTF8.size := by
    simp only [Array.length_toList, ByteArray.size_data]
  have fits : FitsStr s := by unfold FitsStr; omega
  simp only [text, Enc.str, List.append_assoc, Dec.bind_apply, Dec.u32_enc fits]
  rw [ite_eq_right (show ¬ s.toUTF8.size > limit by omega), ← size]
  simp only [readText, List.take_left', List.drop_left', bne_self_eq_false, Bool.false_eq_true, ↓reduceIte,
    Dec.fromUTF8?_toUTF8, Option.bind_eq_bind, Option.bind_some, Option.pure_def]

private def putVec {α : Type} {n : Nat} (put : α → Bytes) (v : Vector α n) : Bytes :=
  v.toList.flatMap put

private def vec {α : Type} (n : Nat) (d : Dec α) : Dec (Vector α n) := do
  let xs ← Dec.count d n
  if h : xs.toArray.size = n then return ⟨xs.toArray, h⟩ else Dec.fail

private theorem vec_enc {α : Type} {n : Nat} {put : α → Bytes} {d : Dec α}
    (v : Vector α n) (h : ∀ x ∈ v.toList, ∀ r, d (put x ++ r) = some (x, r)) (r : Bytes) :
    vec n d (putVec put v ++ r) = some (v, r) := by
  have read := Dec.count_enc v.toList h r
  rw [Vector.length_toList] at read
  simp only [vec, putVec, Dec.bind_apply, read, Vector.toArray_toList, Vector.size_toArray,
    ↓reduceDIte, Dec.pure_apply]

private def putPos (p : Pos) : Bytes :=
  [UInt8.ofNatLT p.row.val (Nat.lt_trans p.row.isLt (by decide)),
   UInt8.ofNatLT p.col.val (Nat.lt_trans p.col.isLt (by decide))]

private def pos : Dec Pos := do
  let row ← Dec.byte
  let col ← Dec.byte
  match Pos.ofNat? row.toNat col.toNat with
  | some p => return p
  | none => Dec.fail

private theorem pos_enc (p : Pos) (r : Bytes) : pos (putPos p ++ r) = some (p, r) := by
  simp only [pos, putPos, List.cons_append, List.nil_append, Dec.bind_apply, Dec.byte_cons,
    UInt8.toNat_ofNatLT, Pos.ofNat?, dite_eq_left (And.intro p.row.isLt p.col.isLt), Dec.pure_apply]

-- Published tags follow these lists, independent of constructor order.
private def aligns : List Align := [.auto, .left, .center, .right]
private def fills : List Fill := [.none, .gray, .blue, .green, .yellow, .orange, .red, .purple]
private def formats : List NumberFormat := [.general, .integer, .decimal, .currency, .percent]

private def putTag {α : Type} [BEq α] (tags : List α) (v : α) : Bytes :=
  [UInt8.ofNat (tags.idxOf v)]

private def tag {α : Type} (tags : List α) : Dec α := do
  match tags[(← Dec.byte).toNat]? with
  | some v => return v
  | none => Dec.fail

private theorem align_enc (v : Align) (r : Bytes) :
    tag aligns (putTag aligns v ++ r) = some (v, r) := by cases v <;> rfl

private theorem fill_enc (v : Fill) (r : Bytes) :
    tag fills (putTag fills v ++ r) = some (v, r) := by cases v <;> rfl

private theorem format_enc (v : NumberFormat) (r : Bytes) :
    tag formats (putTag formats v ++ r) = some (v, r) := by cases v <;> rfl

private def putCell (c : Cell) : Bytes :=
  Enc.str c.source ++ putTag aligns c.style.align ++ Enc.bool c.style.bold ++
  Enc.bool c.style.italic ++ putTag fills c.style.fill ++ putTag formats c.style.format ++ Enc.bool c.legacyLabel

private def cell (old : Bool) : Dec Cell := do
  let source ← text maxSourceBytes
  let style : Style := ⟨← tag aligns, ← Dec.bool, ← Dec.bool, ← tag fills, ← tag formats⟩
  if old then return { source, style, legacyLabel := !isInteger source && Formula.isAmount source }
  return { source, style, legacyLabel := ← Dec.bool }

private theorem cell_enc (c : Cell) (h : c.source.utf8ByteSize ≤ maxSourceBytes) (r : Bytes) :
    cell false (putCell c ++ r) = some (c, r) := by
  simp only [cell, Bool.false_eq_true, ↓reduceIte, putCell, List.append_assoc, Dec.bind_apply, text_enc h (by decide),
    align_enc, Dec.bool_enc, fill_enc, format_enc, Dec.pure_apply]

private def putWidth (w : Option Nat) : Bytes := Enc.u32 (w.getD 0)

private def width : Dec (Option Nat) := do
  let n ← Dec.u32
  return if n = 0 then none else some n

private theorem width_enc (w : Option Nat) (h : validWidth w) (r : Bytes) :
    width (putWidth w ++ r) = some (w, r) := by
  cases w with
  | none => simp only [width, putWidth, Option.getD_none, Dec.bind_apply, Dec.u32_enc fitsU32_zero,
      ↓reduceIte, Dec.pure_apply]
  | some n =>
    simp only [validWidth, minWidth, maxWidth] at h
    have fit : FitsU32 n := by unfold FitsU32; omega
    simp only [width, putWidth, Option.getD_some, Dec.bind_apply, Dec.u32_enc fit,
      ite_eq_right (show n ≠ 0 by omega), Dec.pure_apply]

private def putObject (a : Artifact) : Bytes :=
  putPos a.area.anchor ++ putPos a.area.focus ++ match a.kind with
  | .table t => Enc.bool false ++ Enc.str t.name ++ Enc.bool t.header ++ Enc.bool t.stripes ++ Enc.bool t.totals
  | .chart c => Enc.bool true ++ putPos c.first ++ Enc.bool c.across ++ Enc.bool c.dots

private def artifact : Dec Artifact := do
  let area : Selection := ⟨← pos, ← pos⟩
  if ← Dec.bool then return ⟨area, .chart ⟨← pos, ← Dec.bool, ← Dec.bool⟩⟩
  return ⟨area, .table ⟨← text maxNameBytes, ← Dec.bool, ← Dec.bool, ← Dec.bool⟩⟩

private theorem artifact_enc (a : Artifact) (h : a.name.utf8ByteSize ≤ maxNameBytes) (r : Bytes) :
    artifact (putObject a ++ r) = some (a, r) := by
  rcases a with ⟨area, t | c⟩
  · change t.name.utf8ByteSize ≤ maxNameBytes at h
    simp only [putObject, artifact, List.append_assoc, Dec.bind_apply, pos_enc, Dec.bool_enc,
      Bool.false_eq_true, ↓reduceIte, text_enc h (by decide), Dec.pure_apply]
  · simp only [putObject, artifact, List.append_assoc, Dec.bind_apply, pos_enc, Dec.bool_enc,
      ↓reduceIte, Dec.pure_apply]

private def objects : Dec (List Artifact) := do
  let n ← Dec.u32
  if n > maxObjects then Dec.fail else Dec.count artifact n

private theorem objects_enc (p : Page) (h : p.Fits) (r : Bytes) :
    objects (Enc.u32 p.objects.length ++ p.objects.flatMap putObject ++ r) = some (p.objects, r) := by
  have len := h.2.2.2.2.2.1
  have fits : FitsU32 p.objects.length := Nat.lt_of_le_of_lt len (by decide)
  have items := Dec.count_enc p.objects (fun a ha => artifact_enc a (h.2.2.2.2.2.2 a ha)) r
  simp only [objects, List.append_assoc, Dec.bind_apply, Dec.u32_enc fits, ite_eq_right (Nat.not_lt.mpr len), items]

private def putPage (p : Page) : Bytes :=
  Enc.u32 p.id ++ Enc.str p.name ++ putPos p.selection.anchor ++ putPos p.selection.focus ++
  putVec (putVec putCell) p.cells ++ putVec putWidth p.widths ++ Enc.u32 p.frozenRows ++
  Enc.u32 p.objects.length ++ p.objects.flatMap putObject

private def page (version : Nat) : Dec Page := do
  return ⟨← Dec.u32, ← text maxNameBytes, ⟨← pos, ← pos⟩, ← vec rowCount (vec colCount (cell (version == 2))),
    ← vec colCount width, ← Dec.u32, ← (if version == 4 then objects else pure [])⟩

private theorem page_enc (p : Page) (h : p.Fits) (r : Bytes) :
    page 4 (putPage p ++ r) = some (p, r) := by
  have cells := vec_enc p.cells fun row hr =>
    vec_enc row (fun c hc => cell_enc c (h.2.2.2.2.1 row hr c hc))
  have widths := vec_enc p.widths fun w hw => width_enc w (h.2.2.2.1 w hw)
  have frozen : FitsU32 p.frozenRows := Nat.lt_trans h.2.2.1 (by decide)
  have items := objects_enc p h r
  rw [List.append_assoc] at items
  simp only [page, putPage, show (4 == (2 : Nat)) = false from rfl, BEq.rfl, ↓reduceIte, items, List.append_assoc, Dec.bind_apply,
    Dec.u32_enc (show FitsU32 p.id from h.1), text_enc h.2.1 (by decide), pos_enc,
    cells, widths, Dec.u32_enc frozen, Dec.pure_apply]

private def pack (b : Book) : List UInt8 :=
  Enc.u32 b.sheets.length ++ Enc.u32 b.activeId ++ Enc.u32 b.nextId ++ b.sheets.flatMap putPage

private def book (version : Nat) : Dec Book := do
  let n ← Dec.u32
  if n = 0 ∨ n > maxPages then Dec.fail
  else
    let activeId ← Dec.u32
    let nextId ← Dec.u32
    return { sheets := ← Dec.count (page version) n, activeId, nextId }

private def parse (version : Nat) (bs : List UInt8) : Option Book := Dec.run (book version) bs

private theorem parse_pack (b : Book) (h : b.Fits) (ne : b.sheets ≠ []) :
    parse 4 (pack b) = some b := by
  have count : FitsU32 b.sheets.length := Nat.lt_of_le_of_lt h.1 (by decide)
  have nonzero := List.length_pos_iff.mpr ne
  have pages := Dec.count_enc b.sheets (fun p hp => page_enc p (h.2.2.2 p hp)) []
  apply Dec.run_enc
  simp only [book, pack, List.append_assoc, Dec.bind_apply, Dec.u32_enc count,
    ite_eq_right (show ¬(b.sheets.length = 0 ∨ b.sheets.length > maxPages) by have := h.1; omega),
    Dec.u32_enc (show FitsU32 b.activeId from h.2.1), Dec.u32_enc (show FitsU32 b.nextId from h.2.2.1),
    pages, Dec.pure_apply]

end Sheet.Workbook.Payload

namespace Sheet.Workbook
open Cairn.Wire

/-- Adler-32 over the payload. Detect accidental changes even to a valid digit. -/
public def checksum (payload : List UInt8) : Nat :=
  let (a, b) := payload.foldl (fun (a, b) byte =>
    let a := (a + byte.toNat) % 65521
    (a, (a + b) % 65521)) (1, 0)
  (a + 65536 * b) % 4294967296

private def packet (b : Book) : ByteArray :=
  let data := Payload.pack b
  ⟨(4 :: (Enc.u32 (checksum data) ++ data)).toArray⟩

/-- The only save path. Reject unrepresentable books before emitting any bytes. -/
public def encode (b : Book) : Except Error ByteArray :=
  match b.check with
  | .error e => .error e
  | .ok () =>
    let bytes := packet b
    if bytes.size > maxFileBytes then .error .tooLarge else .ok bytes

private def checkedBook (b : Book) : Except Error Book :=
  match b.check with
  | .error e => .error e
  | .ok () => .ok b

private def migrate (w : Worksheet) : Book :=
  { sheets := [{ selection := w.selection, cells := .ofFn fun r => .ofFn fun c =>
    { source := Formula.ofWorksheet w ⟨r, c⟩ } }] }

/-- Lift a v1 worksheet exactly, with no styles and canonical integer spelling. -/
public def ofWorksheet (w : Worksheet) : Except Error Book := checkedBook (migrate w)

-- Bound the v1 decoder's work *before* it starts multiplying by 128. Each
-- decimal digit costs < 1/2 byte in base 128, plus at most one byte per cell.
private def legacyFits (bytes : ByteArray) : Bool := Id.run do
  if bytes.size > 5 + rowCount * colCount + maxPageBytes / 2 then return false
  let mut run := 0
  for h : i in [5:bytes.size] do
    run := run + 1
    if run > 1 + maxSourceBytes / 2 then return false
    if bytes[i] < 128 then run := 0
  return true

private def legacy (bytes : ByteArray) : Except Error Book :=
  if legacyFits bytes then
    match Sheet.Codec.decode bytes with
    | some w => .ok (migrate w)
    | none => .error .corrupt
  else .error .tooLarge

private def unpack (version : Nat) (data : List UInt8) : Except Error Book :=
  match Dec.u32 data with
  | none => .error .corrupt
  | some (sum, payload) =>
    if sum = checksum payload then
      match Payload.parse version payload with
      | some b => .ok b
      | none => .error .corrupt
    else .error .corrupt

private def candidate (bytes : ByteArray) : Except Error Book :=
  if bytes.size > maxFileBytes then .error .tooLarge
  else
    match bytes.data.toList with
    | [] => .error .corrupt
    | 1 :: _ => legacy bytes
    | 2 :: data => unpack 2 data
    | 3 :: data => unpack 3 data
    | 4 :: data => unpack 4 data
    | _ => .error .version

/-- Pass maxFileBytes to the host too. Never treat an unsupported file as a new book. -/
public def decode (bytes : ByteArray) : Except Error Book :=
  match candidate bytes with
  | .error e => .error e
  | .ok b => checkedBook b

/-- All versions pass through the same admission gate. -/
public theorem decode_checked (bytes : ByteArray) (b : Book) (ok : decode bytes = .ok b) :
    b.check = .ok () := by
  unfold decode at ok
  split at ok
  · contradiction
  unfold checkedBook at ok
  split at ok
  · contradiction
  · cases ok; assumption

private theorem nonempty (b : Book) (ok : b.check = .ok ()) : b.sheets ≠ [] := by
  have fits := b.fits_of_check ok
  rw [Book.check, ite_eq_left fits] at ok
  intro empty
  unfold Book.checkContents at ok
  rw [empty] at ok
  contradiction

private theorem unpack_packet (b : Book) (ok : b.check = .ok ())
    (size : ¬ (packet b).size > maxFileBytes) : decode (packet b) = .ok b := by
  have sum : FitsU32 (checksum (Payload.pack b)) := Nat.mod_lt _ (by decide)
  rw [decode, candidate, ite_eq_right size]
  simp only [packet, List.toList_toArray, unpack, Dec.u32_enc sum, ↓reduceIte,
    Payload.parse_pack b (b.fits_of_check ok) (nonempty b ok), checkedBook, ok]

/-- Every successful save reopens as the identical book, including the allocator,
page order, selections, raw source strings, styles, widths, freeze counts and artifacts. -/
public theorem decode_encode (b : Book) (bytes : ByteArray) (saved : encode b = .ok bytes) :
    decode bytes = .ok b := by
  cases ok : b.check with
  | error => simp only [encode, ok] at saved; contradiction
  | ok =>
    simp only [encode, ok] at saved
    split at saved
    · contradiction
    · cases saved; exact unpack_packet b ok (by assumption)

end Sheet.Workbook
