# Worksheet workload

A local Lean library with scope `sheet`. Lake uses Cairn from this checkout by path, as in
`test/fixture`. The model imports only Lean core. There is no host, persistence or claim ledger.
Issue IDs through the ledger tools when an app defines its actions.

## Use from Lean

```lean
import Sheet
open Sheet

def start := (update {} (.select ⟨14, 6⟩ ⟨14, 6⟩)).state
def result := update start (.paste "12500\t-750\n8400\t-200")
#guard result.error == none
#guard result.state.current.get ⟨15, 7⟩ == some (-200)
#guard result.state.current.total == 19950
#guard (update result.state .undo).state.current == start.current
```

- Pass event coordinates through `Pos.ofNat? row col`. The grid covers A1:H16, starting at
  row 0, column 0. Direct `Fin` literals can wrap. A fresh `State` selects A1.
- Keep the returned `Result.state` and use `Result.error` for feedback. `.select anchor focus`
  keeps both corners in drag order. Use `Selection.contains` to highlight the inclusive rectangle.
- `.edit text` and `.paste tsv` start at `selection.origin`, the top-left corner. Each selects
  what it wrote. Values are exact decimal integers with an optional minus. Empty fields, spaces,
  fractions and formulas fail. Paste accepts tabs, LF or CRLF and one optional final line ending.
  Errors are `.invalidInteger`, `.jagged` and `.overflow`, checked in that order.
- `Worksheet.get` distinguishes a blank from zero. `Worksheet.total` sums the entire grid on
  demand, counting blanks as zero. Input size and integer precision have no fixed cap.
- Each successful edit or paste saves one worksheet, including the selection. `.undo` and
  `.redo` move between snapshots, up to 32 in total. Selection changes leave history alone.
  A new write clears redo. Empty stacks and rejected input leave the whole state unchanged.

## Check from the repository root

The root `make check` does not include this package. On this Mac, run the package checks with
the pinned toolchain and the same kernel replay mode as the framework.

```sh
cd test/sheet/lean
export LAKE_ARTIFACT_CACHE=false
lake build
lake exe audit Checks Sheet
lake check --inadvisably-no-sandbox
```

[Sheet.lean](lean/Sheet.lean) proves the effects of `update`, including every destination
value and the exact selection for a valid fitting block, preservation outside it, unchanged
state on rejection, undo after paste, redo after undo and the history bound. The paste proofs
take the result of [parsing](lean/Sheet/Block.lean) as a hypothesis.

[Checks.lean](lean/Checks.lean) exercises the parser and update together. It compares the
live total with an independent column sum and tries a 2×2 paste at every address. G15 fits
exactly. H15 must reject without writing either cell of the first column. To see that check
fail against a deliberately clipped write, then pass with the real update, run each command
from the same directory after building. The first should exit 1 and the second 0.

```sh
printf '%s\n' 'import Checks' 'open Sheet.Checks' '#guard checkAt ⟨14, 7⟩ clipped' | lake env lean --stdin
printf '%s\n' 'import Checks' 'open Sheet.Checks' '#guard checkAt ⟨14, 7⟩ pasteTakings' | lake env lean --stdin
```
