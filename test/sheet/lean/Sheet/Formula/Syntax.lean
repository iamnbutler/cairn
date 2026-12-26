module

public import Sheet

/-! Editor and parser share a lexer. All offsets count Unicode scalars in the original field. -/

public section
namespace Sheet.Formula

inductive Error where
  | parse | ref | divZero | cycle | limit
deriving Repr, BEq, DecidableEq

def Error.display : Error → String
  | .parse => "#PARSE!"
  | .ref => "#REF!"
  | .divZero => "#DIV/0!"
  | .cycle => "#CYCLE!"
  | .limit => "#LIMIT!"

inductive Function where
  | sum | count | min | max | average
deriving Repr, BEq, DecidableEq

def Function.name : Function → String
  | .sum => "SUM"
  | .count => "COUNT"
  | .min => "MIN"
  | .max => "MAX"
  | .average => "AVERAGE"

def Function.all : List Function := [.sum, .count, .min, .max, .average]

def Function.ofName? (text : String) : Option Function :=
  Function.all.find? (·.name == text.toUpper)

inductive TokenKind where
  | number | reference | function (fn : Function) | name | operator | punctuation | invalid
deriving Repr, BEq, DecidableEq

structure Token where
  kind : TokenKind
  text : String
  start : Nat
  stop : Nat
deriving Repr, BEq, DecidableEq

structure Suggestion where
  name : String
  start : Nat
  stop : Nat
deriving Repr, BEq, DecidableEq

structure Diagnostic where
  error : Error
  start : Nat
  stop : Nat
deriving Repr, BEq, DecidableEq

def maxChars := 1024
def maxTokens := 128

private def wordKind (s : String) : TokenKind :=
  match Function.ofName? s with
  | some f => .function f
  | none => if s.toList.any Char.isDigit then .reference else .name

private def next (c : Char) (cs : List Char) : TokenKind × List Char × List Char :=
  if c.isAlpha then
    let (word, rest) := cs.span Char.isAlphanum
    (wordKind (String.ofList (c :: word)), word, rest)
  else if c.isDigit || c == '.' then
    let (digits, rest) := cs.span (fun d => d.isDigit || d == '.')
    (.number, digits, rest)
  else if "=+-*/".contains c then (.operator, [], cs)
  else if "(),:".contains c then (.punctuation, [], cs)
  else (.invalid, [], cs)

private def scan : Nat → List Char → Nat → List Token → List Token
  | fuel + 1, c :: cs, i, acc =>
    if c.isWhitespace then scan fuel cs (i+1) acc
    else
      let (kind, more, rest) := next c cs
      let j := i + 1 + more.length
      scan fuel rest j (⟨kind, String.ofList (c :: more), i, j⟩ :: acc)
  | _, _, _, acc => acc.reverse

/-- Non-space tokens with half-open scalar spans, even for an incomplete expression. -/
def tokens (source : String) : List Token :=
  if source.length > maxChars then [] else scan source.length source.toList 0 []

private def isName : TokenKind → Bool
  | .name | .function _ => true
  | _ => false

/-- Match the left prefix at the caret, replacing the whole name and leaving parentheses alone. -/
def suggest (source : String) (caret : Nat) : List Suggestion := Id.run do
  if !source.startsWith "=" || caret == 0 || caret > source.length || source.length > maxChars then
    return []
  let ts := tokens source
  let word := ts.find? fun t => isName t.kind && t.start ≤ caret && caret ≤ t.stop
  let start := (word.map (·.start)).getD caret
  let stop := (word.map (·.stop)).getD caret
  let previous := ts.takeWhile (·.start < start)
  let some prev := previous.getLast? | return []
  if !(prev.start == 0 && prev.text == "=" || ["(", ",", "+", "-", "*", "/"].contains prev.text) then return []
  let typed := (String.ofList ((source.toList.drop start).take (caret - start))).toUpper
  return (Function.all.filter (fun f => f.name.startsWith typed)).map
    fun f => ⟨f.name, start, stop⟩

inductive Op where
  | add | sub | mul | div
deriving Repr, BEq, DecidableEq

/-- Ranges in function arguments expand to references in row-major order. -/
inductive Expr where
  | literal (n : Rat)
  | ref (p : Pos)
  | sign (negative : Bool) (term : Expr)
  | binary (op : Op) (left right : Expr)
  | call (fn : Function) (args : List Expr)
deriving Repr

@[expose] def positions : List Pos :=
  (List.finRange rowCount).flatMap fun r => (List.finRange colCount).map fun c => ⟨r, c⟩

def rectangle (a b : Pos) : List Pos :=
  positions.filter (Selection.contains ⟨a, b⟩)

private def readRef (t : Token) : Except Diagnostic Pos := do
  let (letters, digits) := t.text.toUpper.toList.span Char.isAlpha
  let col := letters.foldl (fun n c => 26*n + (c.toNat - 'A'.toNat + 1)) 0
  let fail : Diagnostic := ⟨.ref, t.start, t.stop⟩
  let some row := (String.ofList digits).toNat? | throw fail
  if col == 0 || row == 0 || digits.head? == some '0' then throw fail
  let some p := Pos.ofNat? (row-1) (col-1) | throw fail
  return p

def decimal? (text : String) : Option Rat := do
  match text.splitOn "." with
  | [digits] => return Rat.ofInt (← digits.toNat?)
  | [whole, frac] => return mkRat (← (whole ++ frac).toNat?) (10 ^ frac.length)
  | _ => none

/-- Bare amounts use exactly the formula literal conversion, with an optional
sign and no whitespace, digit separators or expressions. -/
def isAmount (text : String) : Bool :=
  let body := if text.startsWith "-" || text.startsWith "+" then (text.drop 1).toString else text
  match body.splitOn "." with
  | [a] => !a.isEmpty && a.toSlice.all Char.isDigit
  | [a,b] => !(a.isEmpty && b.isEmpty) && a.toSlice.all Char.isDigit && b.toSlice.all Char.isDigit
  | _ => false

def amount? (text : String) : Option Rat := do
  guard (isAmount text)
  let neg := text.startsWith "-"
  let q ← decimal? (if neg || text.startsWith "+" then (text.drop 1).toString else text)
  return if neg then -q else q

private def problem (endPos : Nat) (ts : List Token) (err := Error.parse) : Diagnostic :=
  match ts with
  | t :: _ => ⟨err, t.start, t.stop⟩
  | [] => ⟨err, endPos, endPos⟩

private def infixOp : String → Option (Op × Nat)
  | "+" => some (.add, 1)
  | "-" => some (.sub, 1)
  | "*" => some (.mul, 2)
  | "/" => some (.div, 2)
  | _ => none

private abbrev Parsed := Except Diagnostic (Expr × List Token)

-- One lookahead path, no speculative retries. An atom takes at most one call to
-- expression and one to more per token along any path (plus the argument loop).
mutual
  private def expression (endPos : Nat) : Nat → Nat → List Token → Parsed
    | 0, _, ts => throw (problem endPos ts .limit)
    | fuel+1, prec, ts => do
      let t :: rest := ts | throw (problem endPos ts)
      let fail := problem endPos ts
      let (left, tail) ← match t.kind, t.text with
        | .number, _ => do
          let some n := decimal? t.text | throw fail
          pure (.literal n, rest)
        | .reference, _ => do
          -- An alphanumeric word followed by "(" is a call, even when
          -- the word alone looks like a coordinate (e.g. LOG10).
          if rest.head?.any (·.text == "(") then throw fail
          pure (.ref (← readRef t), rest)
        | .function fn, _ => do
          let op :: args := rest | throw (problem endPos rest)
          if op.text != "(" then throw (problem endPos rest)
          arguments endPos fuel fn [] args
        | _, "(" => do
          let (inner, after) ← expression endPos fuel 1 rest
          let close :: tail := after | throw (problem endPos after)
          if close.text != ")" then throw (problem endPos after)
          pure (inner, tail)
        | _, "+" | _, "-" => do
          let (arg, tail) ← expression endPos fuel 3 rest
          pure (.sign (t.text == "-") arg, tail)
        | _, _ => throw fail
      more endPos fuel prec left tail

  private def more (endPos : Nat) : Nat → Nat → Expr → List Token → Parsed
    | 0, _, _, ts => throw (problem endPos ts .limit)
    | fuel+1, prec, left, ts => do
      let t :: rest := ts | return (left, ts)
      let some (op, level) := infixOp t.text | return (left, ts)
      if level < prec then return (left, ts)
      let (right, tail) ← expression endPos fuel (level + 1) rest
      more endPos fuel prec (.binary op left right) tail

  private def arguments (endPos : Nat) : Nat → Function → List Expr → List Token → Parsed
    | 0, _, _, ts => throw (problem endPos ts .limit)
    | fuel+1, fn, rev, ts => do
      let (args, tail) ← match ts with
        | (a@⟨.reference, _, _, _⟩) :: ⟨_, ":", _, _⟩ :: rest => do
          let b :: after := rest | throw (problem endPos rest)
          if b.kind != .reference then throw (problem endPos rest)
          let ps := rectangle (← readRef a) (← readRef b)
          pure (ps.foldl (fun acc p => Expr.ref p :: acc) rev, after)
        | _ => do
          let (arg, after) ← expression endPos fuel 1 ts
          pure (arg :: rev, after)
      let sep :: rest := tail | throw (problem endPos tail)
      match sep.text with
      | ")" => return (.call fn args.reverse, rest)
      | "," => arguments endPos fuel fn args rest
      | _ => throw (problem endPos tail)
end

/-- Parse a formula, including its initial equals sign. The first failure carries its span. -/
def parseDetailed (source : String) : Except Diagnostic Expr := do
  let n := source.length
  if n > maxChars then throw ⟨.limit, maxChars, n⟩
  if !source.startsWith "=" then throw ⟨.parse, 0, min 1 n⟩
  let ts := (tokens source).drop 1
  if ts.length > maxTokens then throw (problem n (ts.drop maxTokens) .limit)
  let (e, rest) ← expression n (3 * ts.length + 1) 1 ts
  if !rest.isEmpty then throw (problem n rest)
  return e

def parse (source : String) : Except Error Expr :=
  (parseDetailed source).mapError (·.error)

end Sheet.Formula
