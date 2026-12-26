import Sheet.Workbook
import Checks.Codec
import Cairn.Frame.Bytes

/-! End-to-end checks on the public workbook API. All data lives in memory. -/

namespace Sheet.Workbook.Tests

def step (s : State) (a : Action) := (update s a).state
def run (actions : List Action) (s : State := {}) := actions.foldl step s
def refused (s : State) (a : Action) (e : Error) := update s a == ⟨s, some e⟩

def failed {α : Type} (r : Except Error α) (e : Error) :=
  match r with
  | .error why => why == e
  | .ok _ => false

def roundTrips (b : Book) : Bool :=
  match encode b with
  | .error _ => false
  | .ok bytes => (decode bytes).toOption == some b

def a1 : Pos := ⟨0, 0⟩
def b1 : Pos := ⟨0, 1⟩
def c1 : Pos := ⟨0, 2⟩
def b2 : Pos := ⟨1, 1⟩
def h16 : Pos := ⟨15, 7⟩

-- Whole-number paste, including CRLF, leading zeroes and cancellation past Int64.
def receipts := "0012500\t-750\r\n8400\t-200\r\n"
def posted := step {} (.paste receipts)
def page := posted.current.active
#guard page.selection == ⟨a1, b2⟩ && page.copyTSV == "0012500\t-750\n8400\t-200\n"
#guard (page.recalc.get a1) == .number 12500 && posted.past.length == 1
def big := run [.paste "18446744073709551617\t-18446744073709551616", .select c1 c1,
  .edit "=sum(a1:B1)"]
#guard big.current.active.recalc.get c1 == .number 1 && roundTrips big.current

-- One expected blank, a zero and a label. Direct references to labels are blank.
def row := "  東京 🍞  \t0007\t-00\t\t= A1\t=SUM(A1:D1)\t=count(D1:A1)\t=Average(A1:D1)"
def mixed := step {} (.pasteMixed row)
def values (s : State) :=
  let table := s.current.active.recalc
  (List.finRange colCount).map fun c => table.get ⟨0, c⟩
#guard mixed.current.active.copyTSV == row ++ "\n" && (mixed.current.active.get a1).isLabel
#guard values mixed == [.blank, .number 7, .number 0, .blank, .blank, .number 7, .number 2,
  .number (mkRat 7 2)]
def corrected := run [.select b1 b1, .edit "-04"] mixed
#guard values corrected == [.blank, .number (-4), .number 0, .blank, .blank, .number (-4),
  .number 2, .number (-2)]
#guard values corrected.undo == values mixed && corrected.undo.redo == corrected

def many (n : Nat) (c : Char) := String.ofList (List.replicate n c)
def deep := "=" ++ many 70 '(' ++ "2" ++ many 70 ')'
def invalid := step {} (.pasteMixed ("=SuM( \t" ++ deep ++ "\t=B1+1\t=A1"))
#guard invalid.current.active.copyTSV == "=SuM( \t" ++ deep ++ "\t=B1+1\t=A1\n"
#guard (values invalid).take 4 == [.error .parse, .error .limit, .error .limit, .error .parse]
#guard roundTrips invalid.current && (values (step invalid (.edit "=6")))[3]? == some (.number 6)

-- Copy the reversed rectangle with a trailing field and a completely blank last row.
def clip := "Crème 🍋\t=1/3\t\n\t\t\n"
def reversed := run [.pasteMixed (clip.replace "\n" "\r\n"), .select ⟨1, 2⟩ a1] posted
#guard reversed.current.active.copyTSV == clip && reversed.current.active.selection == ⟨⟨1, 2⟩, a1⟩
#guard (step posted (.pasteMixed reversed.current.active.copyTSV)).current.active.cells ==
  reversed.current.active.cells
#guard ({} : Page).copyTSV == "\n" && (step posted (.pasteMixed "\n")).current.active.get a1 == {}
#guard (step posted (.pasteMixed "\n\n")).current.active.copyTSV == "\n\n"
#guard (step posted (.edit "")).current.active.get a1 == {}

-- Exercise failure with both stacks populated. A late invalid field cannot leak writes.
def pending := corrected.undo
#guard !pending.past.isEmpty && !pending.future.isEmpty
#guard ["", "1\t\n", "1\t2\n3\t4.5", "1\n\n", "1\n\n3", "91\t92\n93\toops",
    "1_000", " 7", "=A1", "1\r2"].all fun text => refused pending (.paste text) .invalidInteger
#guard refused pending (.pasteMixed "") .emptyPaste
#guard refused pending (.pasteMixed "a\tb\nc") .jagged && refused pending (.paste "1\n2\t3") .jagged
#guard refused (step pending (.select h16 h16)) (.pasteMixed "ok\t") .overflow
#guard refused pending (.pasteMixed "a\tb\nc\td\r") .control
#guard ["x\ty", "x\ny", "=\r", "a\x00b", "\x7f", "\u2028"].all fun text =>
  refused pending (.edit text) .control

-- A patch changes only named attributes. Formatting and clearing preserve direction
-- and each other's independent state, including styles on true blank cells.
def styled := run [.select a1 a1, .style { bold := some true }, .select b2 a1,
  .style { align := some .right, italic := some true, fill := some .blue, format := some .currency },
  .resize 1 (some 180), .freeze 2] posted
def money : Style := ⟨.right, false, true, .blue, .currency⟩
#guard (styled.current.active.get a1).style == { money with bold := true } &&
  (styled.current.active.get b2).style == money && (styled.current.active.get c1).style == {}
#guard page.sameSources styled.current.active && !mixed.current.active.sameSources corrected.current.active
#guard styled.current.active.selection == ⟨b2, a1⟩ && styled.current.active.widths[1] == some 180 &&
  styled.current.active.frozenRows == 2 && styled.undo.current.active.frozenRows == 0
#guard styled.undo.undo.undo.current.active.get b2 == page.get b2
def cleared := step styled .clear
#guard (cleared.current.active.get b2) == { style := money } && cleared.undo.redo == cleared
#guard cleared.undo.current == styled.current && roundTrips cleared.current
#guard refused styled (.freeze 16) .invalidFreeze && refused styled (.resize 2 (some 39)) .invalidWidth &&
  refused styled (.resize 7 (some 641)) .invalidWidth

def dup := step styled (.duplicate 1 "Été")
def amended := run [.edit "=B1", .style { format := some .percent }, .resize 1 none, .freeze 0] dup
#guard dup.current.active == { styled.current.active with id := 2, name := "Été" }
#guard amended.current.active.recalc.get a1 == .number (-750) &&
  (amended.current.find? 1) == some styled.current.active && roundTrips amended.current
def ordered := run [.rename 1 "Receipts", .move 2 0, .add "東京", .edit "42", .activate 2] amended
#guard ordered.current.sheets.map (·.id) == [2,1,3] && ordered.current.activeId == 2 &&
  ordered.current.active == amended.current.active && roundTrips ordered.current
def navigated := run [.activate 1, .select h16 a1] ordered.undo
#guard navigated.past == ordered.undo.past && navigated.future == ordered.undo.future
#guard (step ordered (.remove 2)).current.activeId == 1 && (step ordered (.remove 1)).current.activeId == 2
#guard refused {} (.remove 1) .lastPage && refused ordered (.activate 10) .invalidId &&
  refused ordered (.move 2 3) .invalidIndex && refused ordered (.duplicate 66 "New") .invalidId
#guard refused ordered (.rename 2 " receipts ") .duplicateName &&
  refused ordered (.add "東京") .duplicateName && refused ordered (.add "  ") .invalidName
def added := step {} (.add "B")
def branched := step added.undo (.add "C")
#guard added.undo.redo == added && added.current.activeId == 2 && branched.current.activeId == 3 &&
  branched.future.isEmpty && roundTrips added.undo.current
#guard (step added.undo .redo).current.active.name == "B"
def long := (List.range 40).foldl (fun s n => step s (.edit (toString n))) ({} : State)
def rewound := run (List.replicate 40 .undo) long
#guard long.past.length == historyLimit && rewound.future.length == historyLimit &&
  rewound.current.active.copyTSV == "7\n" && run (List.replicate 40 .redo) rewound == long

-- V1, independently pinned bytes from Checks.Codec. Unknown versions, overlong
-- integers, partial integers and trailing data must fail closed.
def old := Sheet.Checks.Codec.saved
#guard match decode old with
  | .error _ => false
  | .ok b =>
    b.active.selection == ⟨h16, ⟨14, 6⟩⟩ &&
    b.active.copyTSV == "0\t-64\n18446744073709551617\t-18446744073709551616\n" &&
    (b.active.get a1).source.isEmpty && roundTrips b
#guard failed (decode (old.set! 0 99)) .version && failed (decode (old.push 0)) .corrupt &&
  failed (decode (old.extract 0 (old.size - 1))) .corrupt
def legacyNumber (n : Nat) : ByteArray :=
  Sheet.Codec.encode (Sheet.update {} (.edit (many n '9'))).state.current
#guard ((decode (legacyNumber 1024)).toOption.map fun b => (b.active.get a1).source) ==
  some (many 1024 '9')
#guard failed (decode (legacyNumber 1025)) .tooLarge && failed (decode (legacyNumber 3000)) .tooLarge

-- Byte bounds, before numeric parsing. Check that the largest accepted source
-- footprint survives copy with CRLF, mixed paste, save and load.
def full (id bytes : Nat) : Page :=
  { id, name := "Sheet " ++ toString id, selection := ⟨h16, a1⟩,
    cells := .replicate _ (.replicate _ { source := many bytes '9' }) }
def fullGrid := (full 1 512).copyTSV.replace "\n" "\r\n"
def atLimit := step {} (.pasteMixed fullGrid)
#guard fullGrid.utf8ByteSize == maxPlainPasteBytes && atLimit.current.active.cells == (full 1 512).cells
#guard refused atLimit (.edit (many 513 '7')) .tooLarge &&
  refused pending (.pasteMixed (many (maxPasteBytes+1) '7')) .tooLarge
#guard refused pending (.paste ("1\t" ++ many 1025 '9')) .tooLarge &&
  refused pending (.edit (many 100000 '8')) .tooLarge && refused pending (.edit (many 33 '🍋')) .tooLarge
#guard (update pending (.edit (many 32 '🍋'))).error == none &&
  refused pending (.add (many 17 '🍋')) .tooLarge
#guard failed (decode ⟨Array.replicate (maxFileBytes + 1) 0⟩) .tooLarge
def saturated : Book := { sheets := (List.range 16).map (fun i => full (i+1) 128), nextId := 17 }
#guard (full 1 1025).recalc.get a1 == .error .limit &&
  (full 1 513).recalc.get h16 == .error .limit
#guard roundTrips saturated && refused { current := saturated } (.add "More") .tooLarge &&
  refused { current := saturated } (.edit (many 129 '2')) .tooLarge
#guard failed (encode { nextId := 4294967296 }) .tooLarge &&
  failed (encode { sheets := [full 1 513] }) .tooLarge &&
  failed (encode { sheets := [{}, {}] }) .invalidId

-- Construct a v2 payload independently of encode. Recompute the checksum after
-- each mutation so a check of just the envelope cannot make these tests pass.
open Cairn.Wire.Enc in
def frame (data : List UInt8) : ByteArray :=
  ⟨(2 :: (u32 (checksum data) ++ data)).toArray⟩

open Cairn.Wire.Enc in
def onePage (id : Nat) (name a1Text : String) : List UInt8 :=
  u32 id ++ str name ++ [0,0,0,0] ++ str a1Text ++ List.replicate (5 + 127*9 + 8*4 + 4) 0

open Cairn.Wire.Enc in
def header (n active next : Nat) := u32 n ++ u32 active ++ u32 next

def single := header 1 1 2
def first := onePage 1 "Sheet 1" ""
def blank := single ++ first
#guard roundTrips {} && (decode (frame blank)).toOption == some {}
#guard failed (decode (frame (header 4294967295 1 2))) .corrupt &&
  failed (decode (frame (header 0 1 2))) .corrupt
#guard failed (decode (frame (header 2 1 3 ++ first ++ onePage 1 "Other" ""))) .invalidId &&
  failed (decode (frame (header 2 1 3 ++ first ++ onePage 2 "sheet 1" ""))) .duplicateName
#guard failed (decode (frame (header 1 2 3 ++ first))) .invalidId &&
  failed (decode (frame (header 1 1 1 ++ first))) .invalidId
#guard failed (decode (frame (single ++ onePage 1 "A" (many 1025 '7')))) .corrupt &&
  failed (decode (frame (single ++ onePage 1 "A" "a\tb"))) .control &&
  failed (decode (frame (single ++ onePage 1 "A" (many 129 'x')))) .tooLarge
#guard failed (decode (frame (blank ++ [0]))) .corrupt &&
  failed (decode (frame blank.dropLast)) .corrupt &&
  failed (decode (frame (blank.take (blank.length - 37)))) .corrupt
-- Name length / UTF-8, both corners, source length and all five style tags.
#guard [19,20,27,28,29,30,34,35,36,37,38,39].all fun i =>
  failed (decode (frame (blank.set i 255))) .corrupt
#guard failed (decode (frame (blank.set (blank.length - 36) 39))) .invalidWidth &&
  failed (decode (frame (blank.set (blank.length - 4) 16))) .invalidFreeze
#guard failed (decode ((frame blank).set! 0 5)) .version &&
  failed (decode ((frame blank).set! 0 4)) .corrupt &&
  failed (decode ((frame blank).set! 25 65)) .corrupt

-- The total limits also apply to plausible wire input with legal individual lengths.
open Cairn.Wire.Enc in
def densePage (id n : Nat) :=
  u32 id ++ str (toString id) ++ [0,0,0,0] ++
  (List.replicate 128 (str (many n '7') ++ [0,0,0,0,0])).flatten ++ List.replicate 36 0
#guard failed (decode (frame (single ++ densePage 1 513))) .tooLarge
#guard failed (decode (frame (header 5 1 6 ++ [1,2,3,4,5].flatMap (densePage · 512)))) .tooLarge

-- Negative control. A spellings-blind comparison misses this lost zero.
-- Even with the same value and selection, the full-document oracle must fail.
def spelled := (step {} (.edit "007")).current
def normalized := frame (single ++ onePage 1 "Sheet 1" "7")
#guard roundTrips spelled
#guard match decode normalized with
  | .error _ => false
  | .ok b => b.active.recalc.get a1 == spelled.active.recalc.get a1 && b != spelled

-- A quoted delimiter belongs to ONE unsupported cell. Splitting it as a
-- rectangle used to overwrite A2. Assert the entire state including redo.
def keep := run [.pasteMixed "old\nKEEP", .select a1 a1, .edit "later", .undo]
def refusesWhole (s : State) (tsv : String) : Bool :=
  let r := update s (.pasteMixed tsv)
  r.error.isSome && r.state == s

#guard !keep.past.isEmpty && !keep.future.isEmpty && keep.current.active.selection == ⟨a1,a1⟩ &&
  (keep.current.active.get ⟨1,0⟩).source == "KEEP"
#guard refusesWhole keep "\"a\nb\"\n"
#guard ["\"a\tb\"", "\"a\r\nb\"\r\n", "ok\t\"a\nb\"\tc", "\"", "\"bad",
    "bad\"", "\"a\"b\"", "a\"b", "\"\"\"", "\"a\" x", "1\t2\n3\t\"broken"].all (refusesWhole keep)
#guard refused keep (.paste "\"123\"") .invalidInteger
#guard refused keep (.pasteMixed (many maxPasteBytes '\t')) .overflow
#guard refused keep (.pasteMixed ("\"" ++ many 1025 '9' ++ "\"")) .tooLarge
#guard refused keep (.pasteMixed ("\"=" ++ many 2048 '"' ++ "\"")) .tooLarge

def quoted := "\"\"\"Start\"\t\"a\"\"b\"\t\"=1+2\"\t\"\"\t\"=A1+\"\"x\"\"\"\r\n"
def parsed := (step {} (.pasteMixed quoted)).current.active
#guard ([0,1,2,3,4] : List (Fin colCount)).map (fun c => (parsed.get ⟨0,c⟩).source) ==
  ["\"Start", "a\"b", "=1+2", "", "=A1+\"x\""]
#guard parsed.recalc.get c1 == .number 3 && parsed.recalc.get ⟨0,4⟩ == .error .parse
#guard parsed.copyTSV == "\"\"\"Start\"\t\"a\"\"b\"\t=1+2\t\t\"=A1+\"\"x\"\"\"\n"
#guard (step {} (.pasteMixed parsed.copyTSV)).current.active == parsed
#guard ["\"", "\"\"", "a\"b", "\"hi\"", "=A1+\"x\"", " \"Hello\" "].all fun text =>
  let edited := step {} (.edit text)
  (edited.current.active.get a1).source == text &&
    (step {} (.pasteMixed edited.current.active.copyTSV)).current == edited.current

def quotes : Page :=
  { selection := ⟨a1,h16⟩, cells := .replicate _ (.replicate _ { source := "=" ++ many 511 '"' }) }
def quotedGrid := quotes.copyTSV.replace "\n" "\r\n"
#guard quotedGrid.utf8ByteSize > maxPageBytes * 2 && quotedGrid.utf8ByteSize ≤ maxPasteBytes &&
  (step {} (.pasteMixed quotedGrid)).current.active == quotes
#guard ["\u00a0", "\u200b", "\u202e", "\u2000 \u2060\ufeff", "net\u202erevenue", "x\u2066y",
    "\u3000", "\u061cABC", "\u200fname"].all fun name => refused keep (.add name) .invalidName
#guard (update keep (.add "売上 👩‍🍳")).error == none && (update keep (.rename 1 "مبيعات")).error == none

#guard failed (decode (frame (single ++ onePage 1 "\u200b" ""))) .invalidName &&
  failed (encode { sheets := [{ name := "\u202eAB" }] }) .invalidName

def oldDecimal := frame (single ++ onePage 1 "Sheet 1" "1.5")
#guard match decode oldDecimal with
  | .error _ => false
  | .ok b =>
    let fresh := (step {current := b} (.edit "1.5")).current
    b.active.recalc.get a1 == .blank && (b.active.get a1).isLabel &&
    !b.active.sameSources fresh.active && fresh.active.recalc.get a1 == .number (mkRat 3 2) &&
    roundTrips b && roundTrips fresh
def amounts := run [.pasteMixed "0.1\t0.2\t=A1+B1\t-0.20\t+12.50\t1_0.4"]
#guard (values amounts).take 6 == [.number (mkRat 1 10), .number (mkRat 1 5),
  .number (mkRat 3 10), .number (mkRat (-1) 5), .number (mkRat 25 2), .blank]
#guard roundTrips amounts.current && amounts.undo.redo == amounts
#guard [0x17b4, 0x17b5, 0x1d159].all fun n =>
  let name := String.singleton (Char.ofNat n)
  refused pending (.add name) .invalidName && refused pending (.rename 1 name) .invalidName &&
  refused pending (.duplicate 1 name) .invalidName &&
  ((decode (frame (single ++ onePage 1 name ""))).toOption.any roundTrips)
#guard (update pending (.rename 1 "क्‍ष")).error == none
#guard refused pending (.pasteMixed "5\" pipe") .invalidQuote

-- Independent v3 page. A1 and B1 spell the same amount with opposite
-- interpretation flags. C1 has a live dependency, alignment, emphasis and fill.
open Cairn.Wire.Enc in
def third := single ++ u32 1 ++ str "Sheet 1" ++ [0,2,0,0] ++
  str "1.5" ++ [0,0,0,0,0,1] ++ str "1.5" ++ [0,0,0,0,0,0] ++
  str "=SUM(A1:B1)" ++ [2,1,1,3,3,0] ++ List.replicate (125*10 + 36) 0

#guard match decode ((frame third).set! 0 3) with
  | .ok b =>
    let p := b.active
    p.objects.isEmpty && (p.get a1).legacyLabel && !(p.get b1).legacyLabel &&
    p.selection == ⟨c1,a1⟩ && p.recalc.get c1 == .number (mkRat 3 2) &&
    (p.get c1).style == ⟨.center,true,true,.green,.currency⟩ && roundTrips b
  | _ => false

def fourth (tail : List UInt8) := decode ((frame (third ++ tail)).set! 0 4)
def chartBytes : List UInt8 := [0,0,1,1,1,0,1,0,1]
def tableBytes : List UInt8 := [1,1,0,0,0,0,0,0,0,1,1,1]
def oneObject := Cairn.Wire.Enc.u32 1
#guard (fourth (oneObject ++ chartBytes)).toOption.any roundTrips &&
  (fourth (oneObject ++ tableBytes)).toOption.any roundTrips
#guard [chartBytes.dropLast, chartBytes ++ [0], chartBytes.set 5 1, chartBytes.set 6 2,
    chartBytes.set 4 2, tableBytes.set 3 8, tableBytes.set 0 16, tableBytes.set 5 65,
    tableBytes.set 10 2].all fun bad => failed (fourth (oneObject ++ bad)) .corrupt
#guard failed (fourth ([2,0,0,0] ++ tableBytes ++ tableBytes)) .corrupt &&
  failed (fourth [9,0,0,0]) .corrupt

def bands : List Artifact := (List.finRange colCount).map fun c =>
  ⟨⟨⟨15,c⟩, ⟨0,c⟩⟩, .table { name := many 63 'a' ++ toString c.val }⟩
def maximum : Book :=
  { saturated with sheets := saturated.sheets.map fun p =>
    let n := toString p.id
    { p with name := many (64 - n.length) 'b' ++ n, objects := bands } }
#guard match encode maximum with
  | .error _ => false
  | .ok bytes => bytes.size == 294225 && (decode bytes).toOption == some maximum
#guard refused pending (.objects (bands ++ [⟨⟨a1,c1⟩, .chart ⟨a1,true,false⟩⟩])) .tooLarge
#guard refused pending (.objects [⟨⟨b2,a1⟩,.table {}⟩, ⟨⟨h16,b2⟩,.table {}⟩]) .corrupt &&
  (update pending (.objects [⟨⟨b2,a1⟩,.table {}⟩, ⟨⟨h16,c1⟩,.table {}⟩])).error.isNone

end Sheet.Workbook.Tests
