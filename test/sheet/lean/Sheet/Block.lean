module

/-! Values for one write. The parser checks every field and constructs a nonempty rectangle
before the worksheet sees any of it. -/

@[expose] public section

namespace Sheet

inductive Error where
  | invalidInteger
  | jagged
  | overflow
deriving Repr, BEq, DecidableEq

/-- Decimal integers only. Lean's number parser also accepts underscores. -/
def parseInteger (text : String) : Except Error Int :=
  if text.contains '_' then .error .invalidInteger
  else match text.toInt? with
    | some n => .ok n
    | none => .error .invalidInteger

structure Block where
  height : Nat
  width : Nat
  values : Vector (Vector Int width) height
  tall : 0 < height
  wide : 0 < width

def Block.single (n : Int) : Block :=
  ⟨1, 1, .singleton (.singleton n), by decide, by decide⟩

/-- Unquoted TSV. Accept LF or CRLF and at most one final line ending. Empty fields fail. -/
def parseTSV (text : String) : Except Error Block := do
  let body := ((text.replace "\r\n" "\n").dropSuffix "\n").toString
  let lines := body.splitOn "\n"
  let rows ← lines.mapM fun line => (line.splitOn "\t").mapM parseInteger
  let first :: _ := rows | throw .invalidInteger
  let width := first.length
  if hw : 0 < width then
    let data ← rows.mapM fun row => do
      if h : row.length = width then
        return (⟨row.toArray, by rw [List.size_toArray, h]⟩ : Vector Int width)
      else throw .jagged
    if hh : 0 < data.length then
      return ⟨data.length, width, ⟨data.toArray, List.size_toArray⟩, hh, hw⟩
    else throw .invalidInteger
  else throw .invalidInteger

end Sheet
