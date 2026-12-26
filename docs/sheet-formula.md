# Worksheet formulas

`import Sheet.Formula` from the sheet Lake package. Keep each authored string in the
workbook, including invalid input. Use that string for editing, undo and saving. Compute
one snapshot after a change and read it for display. The [desktop workbook](workbook.md)
uses this calculation for the grid and selection summaries.

```lean
import Sheet.Formula
open Sheet Sheet.Formula

def source (input : String) (p : Pos) : String :=
  if p == ⟨0, 0⟩ then input
  else if p == ⟨0, 1⟩ then "= A1 / 3"
  else if p == ⟨0, 2⟩ then "=sum(A1:B1, B1)"
  else ""

def showC1 (input : String) := ((recalc (source input)).get ⟨0, 2⟩).display
#guard showC1 "001" == "5/3"
#guard showC1 "=C1" == "#CYCLE!"
#guard showC1 "-06" == "-10"
```

B1 keeps its spaces and C1 keeps its case through all three snapshots. A displayed
fraction such as `5/3` would be invalid as a bare input. The formula for that fraction
would be `=5/3`. The original source remains the authority.

## API

| Call | Result |
| --- | --- |
| `ofWorksheet w p` | Existing `Worksheet.get` as decimal integer text or `""`. The old model has no spellings to recover. |
| `recalc source` | `Results` from a `Sheet.Pos → String` input. Every call starts with a fresh table. |
| `results.get p` | `Value.blank`, `.number q` with a reduced Lean `Rat`, or `.error e`. |
| `value.display` | Empty string, integer, reduced fraction, or `Error.display`. Formatting can use `q.num` and `q.den` directly. |
| `parse text` | `Except Error Expr` for a leading-`=` formula. `parseDetailed` returns a `Diagnostic` on failure, with `error`, `start` and `stop`. |
| `dependencies expr` | Direct reads in source order, including repeated positions. Rectangles expand in row-major order. |
| `eval lookup expr` | Exact evaluation given an explicit `Pos → Value` and the default arithmetic budget. `evalWith bits lookup expr` accepts an explicit budget. |

`Pos` is zero-based and checked against `rowCount` and `colCount`. A workbook resolver
can supply a lookup closed over the active sheet. The parser understands only local
addresses A1 through H16. Qualified references would need a sheet identity in the
reference and in the resolver's memo keys.

## Editor

The [worksheet guide](../test/sheet/README.md) describes entering formulas,
picking an argument in the grid and reviewing a proposed result cell. The
[editor](../test/sheet/lean/Worksheet/FormulaBar.lean) uses the authored
cell source for both fields and resolves suggestions against the live caret.

`tokens field.textString` returns non-space tokens with original `text` and `kind`,
including `.function fn`, `.reference`, incomplete names and invalid characters.
`Function.all`, `Function.name` and `Function.ofName?` give the supported vocabulary.
`suggest field.textString field.caret` matches the prefix case-insensitively where
an operand can start. Each suggestion supplies the uppercase `name` and the whole
name's replacement span. Existing parentheses are left alone.
Only the initial equals sign starts an operand. A second equals sign offers no names.
At an expression head, an alphanumeric word followed by an opening parenthesis
(with optional whitespace) is a call. Unsupported calls such as `LOG10(5)` and
`ABS(1)` yield `#PARSE!` at the name. The lexer still preserves the whole word
and its original span. An out-of-bounds coordinate such as `=A17` yields `#REF!`.

Token, diagnostic and suggestion spans are **zero-based, half-open Unicode scalar
offsets** `[start, stop)` in the full `Cairn.Text.Field.text`, counting the equals sign,
spaces and marked text. For example, the emoji in `=1+😀` occupies `[3, 4)`. A missing
closing parenthesis can have a zero-width span at the end. Use the field's actual text
after single-line cleaning. Recompute spans after edits and defer accepting a completion
while `field.marked` is present. AppKit UTF-16 conversion belongs at the existing host
boundary. Runtime errors belong to the result cell and have no token span.

## Semantics and limits

- A bare engine input is empty, an integer accepted by `Sheet.parseInteger` or a
  signed base-ten amount. `isAmount` screens the spelling and `amount?` uses the same
  exact decimal conversion as a formula literal. There is no exponent or separator.
  Workbook labels supply an empty string to this layer. Leading zeros, trailing zeros
  and signs stay in the authored source. Workbook byte limits apply before calculation.
- A formula starts with `=` at scalar zero. Whitespace between tokens is ignored. Inside
  formulas, decimal literals are exact, including `.5`. Unary signs bind tightest, then
  `*` and `/`, then `+` and `-`. Binary operators associate left. Parentheses override order.
- Calls are case-insensitive and require at least one comma-separated argument. Each
  argument is an expression or an inclusive rectangle such as `B2:A1`. Overlaps count
  repeatedly. There are no array operations, text values, exponents or absolute references.
- A direct reference to a blank stays blank. Arithmetic including unary signs treats it
  as zero. All functions skip blanks and include explicit zeros. `SUM`, `COUNT`, `MIN`
  and `MAX` return zero for all blanks. `AVERAGE` divides the exact sum by the number
  of numeric arguments. No numbers or a zero divisor gives `#DIV/0!`.
- Invalid syntax, unknown names and invalid bare inputs give `#PARSE!`. Invalid A1
  coordinates, including zero or zero-padded row numbers, give `#REF!`. Parsing must
  succeed before reads are followed. Each formula runs once, after visiting its
  dependencies. A read back into the active path yields `#CYCLE!`, propagated to every
  dependent even alongside other errors. Otherwise arithmetic and calls propagate errors
  left to right, including through `COUNT`.
- A formula has at most 1,024 scalars including `=` and 128 non-space tokens after it.
  Overlong text produces no tokens or suggestions. The lexer consumes at least one
  scalar per step. Precedence parsing follows a single path with recursion fuel
  `3 * tokenCount + 1`. Each range expands to at most 128 positions. The resolver
  memoizes each cell as pending, visiting or done with at most 128 open cells.
- Repeated squaring can exhaust memory even in a short chain. After each binary
  operation and each running sum the reduced numerator magnitude and denominator
  must each fit in 8,192 bits, raised to four times the bit length of the largest
  reachable bare integer if greater. Computed values never raise that budget.
  Exceeding a formula, parser or arithmetic limit yields `#LIMIT!`. These bounds apply
  to `recalc` on source strings. Callers constructing their own expressions or lookups
  are responsible for bounding those inputs.

## Evidence

Run `lake build Checks.Formula Sheet:static` in `test/sheet/lean`. The production
`Sheet.Formula` root brings its parser and evaluator into the static library.
`Checks.Formula` stays in the checks library. `Sheet.Workbook.Page.recalc` is the desktop entry point.
The repository's `make check` includes module coverage, axiom audit and kernel replay.

`evalWith_congr` proves agreement on reported reads suffices for the result.
`eval_div` and `eval_div_zero` characterize division. `recalc_blank`, `recalc_integer`,
`recalc_error` and `recalc_self` cover the worksheet resolver, including a self-read
among any parsed dependencies. Indirect cycles, repairs, limits and parser behavior
have executable examples. The generated check compares six results for each of 64
pairs of blanks and signed integers using integer cross multiplication. Changing one
range endpoint in the negative control must cause exactly 56 disagreements.
