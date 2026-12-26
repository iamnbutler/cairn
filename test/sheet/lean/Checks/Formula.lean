import Sheet.Formula
import Cairn.Text.Field

/-! Real editor strings through the production parser and recalculation path. -/

namespace Sheet.Checks.Formula
open Sheet.Formula

def a1 : Pos := ⟨0, 0⟩
def b1 : Pos := ⟨0, 1⟩
def c1 : Pos := ⟨0, 2⟩

def source (input : String) (p : Pos) : String :=
  if p == a1 then input
  else if p == b1 then "= A1 / 3"
  else if p == c1 then "=sum(A1:B1, B1)"
  else ""

#guard ((recalc (source "1")).get c1).display == "5/3"
#guard ((recalc (source "=C1")).get b1) == .error .cycle
#guard ((recalc (source "-6")).get c1).display == "-10"

def firstRow (entries : List String) (p : Pos) : String :=
  if p.row.val == 0 then entries[p.col.val]?.getD "" else ""

def rowValues (entries : List String) : List Value :=
  let out := recalc (firstRow entries)
  (List.finRange colCount).take entries.length |>.map fun c => out.get ⟨0, c⟩

#guard rowValues ["", "0", "=A1", "=B1", "=COUNT(A1:D1)", "=AVERAGE(A1:D1)",
    "=A1+2", "=-A1"] ==
  [.blank, .number 0, .blank, .number 0, .number 2, .number 0, .number 2, .number 0]
#guard rowValues ["", "=SUM(A1)", "=MIN(A1)", "=MAX(A1)", "=COUNT(A1)",
    "=AVERAGE(A1)", "=4/A1", "=COUNT(F1:G1)"] ==
  [.blank, .number 0, .number 0, .number 0, .number 0, .error .divZero,
    .error .divZero, .error .divZero]
#guard rowValues ["=-2+3*4", "=(2+3)*4", "=3-2-1", "=8/4/2", "=3*-(-2)", "=1+-+2",
    "=.1 + 0.2", "= 1/3*3"] ==
  [.number 10, .number 20, .number 0, .number 1, .number 6, .number (-1),
    .number (mkRat 3 10), .number 1]
#guard rowValues ["=A1", "=SUM(B1:H16)", "=1/0+D1", "=E1", "=MAX(B2:C2,C1)",
    "=A1+1", "=1/0", "=42"] ==
  [.error .cycle, .error .cycle, .error .cycle, .error .cycle, .error .cycle,
    .error .cycle, .error .divZero, .number 42]
#guard rowValues ["=I1", "=A0", "=A17", "=SUM(A1:Z1)", "=AA1", "=B1+1", "=1/(3-3)", "=H16"] ==
  [.error .ref, .error .ref, .error .ref, .error .ref, .error .ref, .error .ref,
    .error .divZero, .blank]
#guard ["=-", "=1 2", "=1e3", "=SUM()", "=SUM(,1)", "=SUM(1,)", "=A1:B1",
    "=SUM(A1:B2+1)", "=((2)", "=1)", "=??", "=1..0", "=AVERAGE(1,,2)", "=unknown(1)",
    "=MAX(1)2", "==", " =1", "=1_2", "=1+", "=1/**2", "=#REF!"].all
  fun s => rowValues [s] == [.error .parse]

-- Keep the user's spellings and bad drafts. Only the input at A1 changes.
def drafts := #["001", "= A1 / 3", "=sum(A1:B1, B1)", "=SUM(", "=D1", "=I1", "", "-00"]
def asSource (cells : Array String) (p : Pos) : String :=
  if p.row.val == 0 then cells[p.col.val]?.getD "" else ""
def editInput (input : String) := drafts.set! 0 input
#guard (recalc (asSource drafts)).get c1 == .number (mkRat 5 3)
#guard (recalc (asSource (editInput "=C1"))).get c1 == .error .cycle
#guard (recalc (asSource (editInput "-06"))).get c1 == .number (-10)
#guard [drafts, editInput "=C1", editInput "-06"].all fun cells =>
  let src := asSource cells
  let out := recalc src
  out.get ⟨0, 4⟩ == .error .parse && out.get ⟨0, 5⟩ == .error .ref &&
    out.get ⟨0, 7⟩ == .number 0 && (List.finRange colCount).all fun c =>
      src ⟨0, c⟩ == cells[c.val]! && (c.val == 0 || src ⟨0, c⟩ == drafts[c.val]!)

-- Larger than the formula source limit AND the default arithmetic bit budget.
def huge : Int := -(10^3000 + 17)
def oldSheet : Worksheet := (update {} (.edit (toString huge))).state.current
#guard (recalc (ofWorksheet oldSheet)).get a1 == .number huge
#guard (recalc (ofWorksheet oldSheet)).get b1 == .blank
#guard rowValues [toString huge, "=a1", "=A1+1", "=A1*A1", "=D1/A1"] ==
  [.number huge, .number huge, .number (huge + 1), .number (huge * huge), .number huge]

def reads (s : String) : List Pos :=
  match parse s with
  | .ok e => dependencies e
  | .error _ => []
#guard reads "=SUM(B2:A1, MAX(B1, +C1), B1*A1)" ==
  [a1, b1, ⟨1, 0⟩, ⟨1, 1⟩, b1, c1, b1, a1]
#guard reads "=count(H16:G15)" == [⟨14, 6⟩, ⟨14, 7⟩, ⟨15, 6⟩, ⟨15, 7⟩]

-- Half-open spans in scalars. The emoji is one scalar and the combining accent another.
#guard tokens "=😀é+ SuM(a1" ==
  [⟨.operator, "=", 0, 1⟩, ⟨.invalid, "😀", 1, 2⟩, ⟨.name, "e", 2, 3⟩,
   ⟨.invalid, "́", 3, 4⟩, ⟨.operator, "+", 4, 5⟩, ⟨.function .sum, "SuM", 6, 9⟩,
   ⟨.punctuation, "(", 9, 10⟩, ⟨.reference, "a1", 10, 12⟩]
#guard suggest "=😀é+ SuM(a1" 8 == [⟨"SUM", 6, 9⟩]
#guard suggest "=SUM(1, m" 9 == [⟨"MIN", 8, 9⟩, ⟨"MAX", 8, 9⟩]
#guard suggest "=aV" 3 == [⟨"AVERAGE", 1, 3⟩]
#guard suggest "CO" 2 == [] && suggest "=A1" 3 == [] && suggest "=A1:ma" 6 == []
#guard suggest "=m" 3 == [] && suggest "=1 ma" 5 == []
#guard (suggest "=" 1).map (·.name) == ["SUM", "COUNT", "MIN", "MAX", "AVERAGE"]

def marked := (Cairn.Text.Field.ofString "=1+").applyAll [.setMarked "😀" 1 0]
def committed := marked.applyAll [.insert "av"]
#guard marked.marked == some (3, 4) && marked.caret == 4 &&
  (tokens marked.textString).getLast? == some ⟨.invalid, "😀", 3, 4⟩
#guard committed.marked == none &&
  suggest committed.textString committed.caret == [⟨"AVERAGE", 3, 5⟩]

def diagnostic? (text : String) : Option Diagnostic :=
  match parseDetailed text with
  | .error d => some d
  | .ok _ => none
#guard suggest "==S" 3 == []
#guard suggest "=_1=ma" 6 == []
#guard diagnostic? "=LOG10(5)" == some ⟨.parse, 1, 6⟩
#guard diagnostic? "=ABS(1)" == some ⟨.parse, 1, 4⟩
#guard diagnostic? "=A17" == some ⟨.ref, 1, 4⟩
#guard diagnostic? "= lOg10 (5)" == some ⟨.parse, 2, 7⟩
#guard (tokens "=😀+lOg10 (5)")[3]? == some ⟨.reference, "lOg10", 3, 8⟩
#guard diagnostic? "=SUM(A1:I1)" == some ⟨.ref, 8, 10⟩
#guard diagnostic? "=SUM(1" == some ⟨.parse, 6, 6⟩
#guard diagnostic? "=1+😀" == some ⟨.parse, 3, 4⟩
#guard diagnostic? "1" == some ⟨.parse, 0, 1⟩

-- A1 depends forward all the way to H16. Each node reads the next node twice.
def address (i : Nat) : String :=
  String.singleton (Char.ofNat ('A'.toNat + i % colCount)) ++ toString (i / colCount + 1)

def chain (last op : String) (p : Pos) : String :=
  let i := p.row.val * colCount + p.col.val
  if i == rowCount * colCount - 1 then last
  else "=" ++ address (i+1) ++ op ++ address (i+1)

#guard (recalc (chain "1" "+")).get a1 == .number (2^127 : Nat)
#guard (recalc (chain "=A1" "+")).cells.all (·.all (· == .error .cycle))
#guard (recalc (chain "-2" "+")).get a1 == .number (-(2^128 : Int))
#guard (recalc (chain "2" "*")).get a1 == .error .limit
#guard (recalc (chain "=1/2" "*")).get a1 == .error .limit

def many (n : Nat) (c : Char) := String.ofList (List.replicate n c)
#guard rowValues ["=" ++ many 127 '-' ++ "1", "=" ++ many 128 '-' ++ "1",
    "=" ++ many 1022 ' ' ++ "2", "=" ++ many 1023 ' ' ++ "2", "=" ++ many 10000 '('] ==
  [.number (-1), .error .limit, .number 2, .error .limit, .error .limit]
#guard (tokens ("=" ++ many 10000 'x')).isEmpty
#guard rowValues ["=SUM(" ++ String.intercalate "," (List.replicate 31 "A1:H16") ++ ")"] ==
  [.error .cycle]

-- The largest repeated rectangles in the token budget also work without a cycle.
#guard (recalc fun p => if p.row.val < 15 then "1" else
    "=SUM(" ++ String.intercalate "," (List.replicate 31 "A1:H15") ++ ")").get ⟨15, 7⟩ ==
  .number 3720

/-! Integer oracle. Generate editor strings from pairs of optional inputs, independently
calculate numerator/denominator pairs with Int, and compare by cross multiplication.
No parser, evaluation helpers or rational arithmetic in the expected results. -/

def equalsRatio (v : Value) (num den : Int) : Bool :=
  if den == 0 then v == .error .divZero else
    match v with
    | .number q => q.num * den == num * q.den
    | _ => false

def agrees (x y : Option Int) (plant : Bool) : Bool :=
  let nums := [x, y].filterMap id
  let n := Int.ofNat nums.length
  let a := x.getD 0
  let b := y.getD 0
  let k := a - b + 1
  -- Plant a one-endpoint typo. A numeric B1 must count, even when it holds zero.
  let range := if plant then "A1:A1" else "B1:A1"
  let src := firstRow [(x.map toString).getD "", (y.map toString).getD "",
    "=SUM(A1:B1," ++ toString k ++ ")-A1*3/2",
    "=COUNT(" ++ range ++ ")", "=MIN(A1:B1)", "=MAX(B1:A1)", "=AVERAGE(A1:B1)",
    "=-(A1+" ++ toString k ++ ")/B1"]
  let out := recalc src
  equalsRatio (out.get c1) (2 * (a + b + k) - 3*a) 2 &&
    equalsRatio (out.get ⟨0, 3⟩) n 1 &&
    equalsRatio (out.get ⟨0, 4⟩) (nums.min?.getD 0) 1 &&
    equalsRatio (out.get ⟨0, 5⟩) (nums.max?.getD 0) 1 &&
    equalsRatio (out.get ⟨0, 6⟩) (a + b) n &&
    equalsRatio (out.get ⟨0, 7⟩) (-(a + k)) b

def inputs : List (Option Int) := none :: (List.range 7).map fun i => some (Int.ofNat i - 3)

def disagreements (plant : Bool) : Nat :=
  (inputs.flatMap fun x => inputs.map fun y => agrees x y plant).count false

#guard disagreements false == 0
#guard disagreements true == 56

end Sheet.Checks.Formula
