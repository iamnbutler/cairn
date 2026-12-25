# Local worksheet

The Mac app starts with two weeks of sample bakery sales and two empty rows. Data lives
in memory. The model still imports only Lean core. The app uses this checkout's Cairn,
AppKit host and Metal renderer by path, as in `test/fixture`.

## Run and check

From the repository root on a Mac with the pinned Lean toolchain, Xcode and Metal installed,
use the package targets below. Only `run` opens a window.

```sh
make -C test/sheet build
make -C test/sheet run
make -C test/sheet check
make -C test/sheet capture
```

- Click a cell or move with the arrows. The value bar selects the current number for replacement.
  Type a signed whole number and press Return. Esc cancels the draft. Choosing another cell
  also discards it. Click in the bar to use the arrows to edit text. Tab visits controls and
  Return activates a focused cell.
- ⌘V writes a whole rectangle starting at the outlined cell, including when that cell is part
  of an earlier paste. The outline stays at the top left. The fill shows the entire selection.
  Each column total and net sales update from the cells, with refunds counted as negatives.
- Undo and Redo restore snapshots. ⌘Z and ⇧⌘Z use the field's own history first when available.
  The sheet buttons act on committed writes.
- The grid has 16 rows and eight columns. It has no formulas, range dragging or persistence.
  Values with more than seven digits show as `######` in the grid. Select a cell to read its
  exact value in the bar. The net total shows up to 15 digits.

## Replay the paste

`make -C test/sheet capture` runs [capture.json](capture.json) through Cairn's
`--map-capture` without a window or pasteboard access. It clicks the centres of real controls
and sends text, Return, paste and redo events through the native codec. Look in
`test/sheet/build/capture/` for the unpinned PNGs and the event report. The text shown below
uses `\t` for tabs and `\r\n` for CRLF. The replay sends those actual characters.

| Image | Input | Selection | Net sales |
|---|---|---|---|
| sales-0 | Open | B3 = 328 | $13,231 |
| sales-1, sales-2 | Type 360, then Return | B3 = 360 | $13,263 after Return |
| sales-3 | Click D6 | D6 = 93 | $13,263 |
| sales-4 | Paste `145\t69\r\n188\t78\r\n` | D6:E7 | $13,457 |
| sales-5 | Paste `9\t8\n7` | D6:E7, unequal rows rejected | $13,457 |
| sales-6 | Click Undo | D6 = 93 | $13,263 |
| sales-7 | Redo | D6:E7 | $13,457 |

Coffee and tea change from 1,842 and 757 to 1,977 and 816. In the app, the standard
Edit menu sends the raw string as `TextOp.paste` to the focused field. The Lean
[editor](lean/Worksheet/Model.lean) handles it before single-line text cleanup. Cairn
routes paste and keyboard undo only to fields, so clicking a cell or a history button
returns focus to that bar. The field maps Up and Down to Home and End, so those keys
also move vertically outside a draft.

## Checks and evidence

The root `make check` checks the framework separately. The package's `check` builds the app,
verifies the seven capture steps, checks the local ledger, audits axioms, replays the kernel
and runs ten 40-step runtime fuzz sequences. [Worksheet.lean](lean/Worksheet.lean) declares
`sheet^1` through `sheet^6`. The final claim proves the shared history bound across all
handlers and supplies an explicit decision procedure for the fuzzer. Its report is
`build/fuzz/Worksheet.json` within this package.

The default `lake build` includes [runtime checks](lean/Checks/Desktop.lean) at the minimum
window size. These cover the 128 hit targets, focus, visible totals and feedback, exact
equality of the sheet and both stacks on rejection, undo of all 128 cells and the selection,
redo and the history cap. To check the undo comparison itself, run these commands separately.
The first selects E6 after undo, leaving the cells and total correct, and must exit 1.
The second checks the unchanged undo and must exit 0.

```sh
cd test/sheet/lean
export LAKE_ARTIFACT_CACHE=false
lake build
printf '%s\n' 'import Checks' 'open Sheet.Desktop.Tests' '#guard restored shifted' | lake env lean --stdin
printf '%s\n' 'import Checks' 'open Sheet.Desktop.Tests' '#guard restored undone' | lake env lean --stdin
```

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

## Model checks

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
