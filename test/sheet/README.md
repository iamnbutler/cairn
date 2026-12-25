# Local worksheet

A local Mac demo of one worksheet. The model uses Lean core. The app uses this
checkout's Cairn, AppKit host and Metal renderer by path, as in `test/fixture`.

## Run and check

From the repository root on a Mac with the pinned Lean toolchain, Xcode and Metal installed,
use the package targets below. Only `run` shows a window.

```sh
make -C test/sheet build
make -C test/sheet run
make -C test/sheet native   # offscreen file and toolbar replays
make -C test/sheet check    # all worksheet checks, including capture and fuzzing
```

- Click a cell or move with the arrows. The value bar selects the current number for replacement.
  Type a signed whole number and press Return. Esc cancels the draft. Choosing another cell
  also discards it. Click the bar or use Shift with an arrow to position the caret.
  Arrows then move within the field. A text selection alone leaves Save, Clear
  Contents and history available. A changed value or marked composition is a draft.
  Return or Esc restores grid navigation. Accepting the same integer, including
  an equivalent spelling, preserves both worksheet history stacks and the
  document revision. Tab visits controls and Return activates a focused cell.
- ⌘V writes a rectangle starting at the address in the bar. The full
  selection has a continuous outline, with a white origin for the next paste.
  A paste replaces any draft. Edit → Clear Contents empties the selected
  cells in one undoable change and preserves both corners. It is unavailable
  during a draft and when the selection is already empty. Delete in a draft
  still edits text.
- The 16 rows and eight columns fit the 864 × 580 point minimum with the
  inspector open. Compact columns show at least six digits. Wider columns
  show up to ten. `######` protects against reading a clipped number.
  Select a cell for its exact digits in the field or its accessibility value.
- The inspector opens with the window. A single cell shows its committed
  value. A range shows count, sum, minimum and maximum of committed values,
  including zero and ignoring blanks. The bottom bar keeps the selection,
  count and sum visible when the inspector is hidden.
  Gridlines and inspector visibility belong to this window. Both survive a
  successful or refused read, leave the draft intact and stay out of file bytes
  and undo history.
- The [Lean view](lean/Worksheet/View.lean) reserves a resizable share of the
  width for the inspector (204–252 points). Its sections can later accommodate
  workbook-backed range alignment, bold, italic, fills and number formats.
  Inline editing, drag selection, formulas, sheet tabs and stored formatting
  are outside this demo.

## Native commands

The titlebar shows **Untitled**. This v1 app has a single private save slot
and no user-supplied filename. The toolbar starts with icons on a fresh
configuration. AppKit owns subsequent customization. The titlebar buttons, menu items and shortcuts
share the commands in [Worksheet.lean](lean/Worksheet.lean).

| Menu | Key | Action |
|---|---|---|
| File → Save / Retry | ⌘S | Save a committed revision when enabled |
| File → Reopen / Recheck | ⌘R | Reload a clean file or verify it while keeping edits |
| Edit → Undo | ⌘Z | Undo in the entry field first, then undo a worksheet write |
| Edit → Redo | ⇧⌘Z | Redo in the entry field first, then redo a worksheet write |
| Edit → Clear Contents | | Empty the selected cells |
| View → Hide / Show Inspector | ⌥⌘I | Collapse or restore the inspector |
| View → Hide / Show Toolbar | ⌥⌘T | Toggle the native toolbar |

Use **View → Customize Toolbar…** to rearrange or remove items or restore the
default set. AppKit remembers the live layout. The commands still work from the
menus with the toolbar hidden. Cut, Copy, Paste and Select All use the standard
Edit menu path.

To add a command, expose its enabled ref and shortcut in the `sheet^9` menu bar.
Map the ref to a symbol in [main.swift](Sources/Sheet/main.swift) using
[`NativeToolbar`](../../docs/host.md#native-command-toolbar). The Undo and Redo
slots use `sheet^14` and `sheet^15` for committed writes. Each switches independently
to `sheet^10` or `sheet^10#1` while the corresponding field history is available.
A stale press still has to name a currently enabled menu item.
`sheet^11` toggles the inspector. The Gridlines checkbox (`sheet^12`) is
available while the inspector is open. Toggling the inspector returns focus to
the entry field. A pointer click on Gridlines or unused space keeps an already
focused field, even during composition. Tab to Gridlines to toggle it repeatedly
with Space. Tab again to return to the entry field.
The field candidate mapping in `sheet^3` is unchanged. The final history
gate shares the menu's availability checks. `refused_candidate` proves the
entire state survives refusal. `draft_path` and `draft_field_effects` prove that
an enabled `sheet^10` still runs the exact field edit and preserves its effects.
Its statement hash follows `input`, including mode bookkeeping and the final
history gate. `unchanged_return` proves that caret-only interaction or an
equivalent integer leaves the worksheet and document untouched.

The previous `sheet^4` and `sheet^5` promised actions even when the draft
owned that direction. They are retired. A divergent draft blocks committed
Redo, including a stale press after the sheet has been undone. Undo to the
unmarked committed value, then Undo again to cross into worksheet history.
The toolbar retains its identifier. Users with a saved layout referencing
retired buttons can add the new buttons in Customize Toolbar.
`sheet^13` clears a nonempty range. Fuzzing checks both history slots after
every step, alongside the standard per-move presence checks.

For rapid shortcuts the Swift layout opts into `queuedShortcuts: true` and
[the worksheet ABI](lean/Worksheet/Abi.lean) and replay both use
`Runtime.stepBytesWithMenuKeys`. If the previous input has yet to appear on
screen, a key names the menu bar and shortcut. Lean resolves it after that input.
For example, Return followed immediately by ⌘S saves the new value. The same
sequence with a held, stale menu selection keeps the original command ref.

## Save and reopen

- On the first clock the app requests `bakery.sheet`. The host confines it to
  `test/sheet/.worksheet/` in this checkout. A missing file leaves a blank
  worksheet at A1 marked **Not saved**. The first write to cells changes
  that to **Unsaved changes**. A successful current save shows **Saved**. A valid file opens automatically. An invalid or
  unreadable file at launch stays protected. Reopen retries a read.
- Press Return to commit a draft or Esc to discard it. **Save** writes the current
  cells and directed selection. Selection alone is transient and leaves dirty status
  unchanged. Every accepted edit, paste, clear, undo or redo starts a new revision, even
  when it restores identical bytes. History is local to the session.
- Editing during **Saving…** is allowed. A success acknowledges just the revision
  sent. Save again for newer edits. **Retry** after a failed write saves the latest
  committed worksheet. No write overlaps another read or write.
- **Reopen** replaces a clean sheet or untouched initial sheet and clears history.
  A live draft or a commit before the reply prevents replacement. Invalid, missing
  or unreadable files after a load block Save and the close indication. A skipped
  read of different bytes does the same. All preserve cells, history, selection
  and draft. A clean sheet can explicitly Reopen a valid file again.
- With local edits, **Recheck** only verifies the file. Commit or cancel any draft
  first. Save becomes available when the exact bytes last opened or successfully
  written are back in place. An unchanged read racing an edit already satisfies
  that check. If the initial read raced edits before any file was accepted, only
  confirmed absence permits a first save. Preserve the other file separately
  before restoring anything. If the baseline cannot be restored, local edits
  remain in memory only. The demo has no merge or Save As.
- **All changes saved** in the inspector requires `DocumentSave.canClose`, no draft, no pending read
  and a verified file. This reflects the last completed operation. The app
  does not intercept Quit or window close. Wait for writes before closing or
  restarting. `Engine.restart` drops old replies and cannot cancel filesystem work
  already running. Missing replies leave requests pending.

Lean retains the accepted bytes independently of both undo and the host's latest
read. The private directory is locked to one demo process. The host rejects links
and compares the file again before every write, including Retry. If it changed
without a Reopen, restore the original before retrying. This assumes a trusted
checkout and no external writer racing the comparison and atomic replacement.
There is no continuous file monitoring, crash recovery or file picker.
[Sheet.Codec](lean/Sheet/Codec.lean) proves `decode_encode`. Malformed data can
fail to decode, but a valid change can even preserve the total. There is no checksum
or bit-rot detection. Inputs must fit memory and the host's 32-bit wire lengths.

## Replay the paste

`make -C test/sheet capture` runs [capture.json](capture.json) through Cairn's
`--map-capture` without a window or pasteboard access. It clicks the centres of real controls
and sends text, Return, paste and redo events through the native codec. Look in
`test/sheet/build/capture/` for the unpinned PNGs and the event report. The replay sends
real tabs and CRLF line endings.

| Frame | Input | Selection or result |
|---|---|---|
| 0 | Open | A1, blank |
| 1, 2 | Type 360, then Return | A1 = 360 after Return |
| 3 | Click D6 | D6, blank |
| 4 | Paste 145, 69 then 188, 78 in two rows | D6:E7, count 4 and sum 480 |
| 5 | Paste two columns then one | Unequal rows rejected, D6:E7 intact |
| 6 | Undo via focused field | D6, blank |
| 7 | Redo | D6:E7, sum 480 |

The native checks additionally paste [values.tsv](values.tsv) into the empty
sheet at A1 and run the original B3 edit and D6 paste over populated cells.
The fixture is test data only. In the app, the standard
Edit menu sends the raw string as `TextOp.paste` to the focused field. The Lean
[editor](lean/Worksheet/Model.lean) handles it before single-line text cleanup. Cairn
routes paste and keyboard undo only to fields, so selecting a cell or choosing a history command
returns focus to that bar. The field maps Up and Down to Home and End, so those keys
move vertically during grid navigation.

## Checks and evidence

The root `make check` includes the worksheet's lint, ledger, axiom audit, kernel
replay, link check, seven-step capture, native file and toolbar replays and ten 40-step runtime
fuzz sequences. [Worksheet.lean](lean/Worksheet.lean) preserves the numeric edit and selection contracts,
including the shared history bound across actions and replies. Save and Reopen are
`sheet^7` and `sheet^8`. Look under `test/sheet/build/` for `audit.json`, `kernel.log`,
`save.log`, `save-check/*.png` and `fuzz/Worksheet.json`.

[Checks.Save](lean/Checks/Save.lean) proves the Save dispatch, the effect of an
old success after Undo and the block on Save and close after rejected bytes.
It schedules replies through the runtime alongside the
[codec regressions](lean/Checks/Codec.lean). [The native replay](Sources/Sheet/SaveCheck.swift)
runs the linked Lean app on a dedicated thread, clicks cells at frame coordinates,
selects the enabled commands from the actual frame menu,
and holds a real World callback after verifying the snapshot on disk. It compares all
128 values and both selection corners on reopen. It also changes the file between
operations and checks rejection, revalidation and recovery. It uses a disposable private directory,
offscreen Metal and synthetic paste events. It never touches the demo file or clipboard.

After building, run `test/sheet/.build/debug/Sheet --toolbar-check` alone or
use `make -C test/sheet native` for both native replays. The
[toolbar check](Sources/Sheet/ToolbarCheck.swift) attaches the live configuration
to a never-shown window with private pasteboard, inert devices, held requests
and no toolbar autosave. It installs the main menu before the first sync,
checks stock Edit shortcut restoration, presses AppKit buttons, chooses menu
items and sends synthetic keys. It tests typing then ⌘Z, ⌘Z then ⇧⌘Z and
Return then ⌘S without applying an intervening frame. It delivers held and
stale items, stale Save and delayed replies, and
exercises customization, hiding, label-only mode and forced overflow below
the live minimum width. The View menu toggles the toolbar twice in each
display mode at standard and minimum sizes with the live minimum delegate.
The replay compares the host view, content rectangle, top edge and delivered
Lean frame. It uses a private pasteboard through the native Paste action,
checks all 128 cell bounds and the four selected AX keys, probes actual
Metal pixels at 1× and 2×, and checks draft focus across both display toggles. It publishes a marked field
between pointer down and up, sends repeated Space to the checkbox and checks
that held AX elements cannot click the moving grid before the next frame
applies. It leaves `toolbar.log` and `toolbar-check/*.png` in
`test/sheet/build/`. Each `*-combined.png` places same-frame offscreen Metal
content in the inactive window cache's content rectangle. AppKit omits the
Metal layer from that cache. The original titlebar and content pixels are
saved separately. No desktop pixels are read.

| Capture stem | What to inspect |
|---|---|
| opening, edited | Empty A1 and the populated fixture after pasting 511 at B3, at 944 × 728 |
| numbers, numbers-minimum, cleared | A real paste of signed integers, the same selection at minimum size, then Clear Contents |
| range, closed | Reference paste in D6:E7, then the same values with eight wider columns |
| inactive, no-lines | A synthetic window focus loss and the live gridline option |
| minimum, minimum-closed | 864 × 580 with and without the inspector |
| wide | 1440 × 920 after resizing |
| range-1x.png | Metal-only 1× render of the same selection |
| draft, saving, retry, saved, recheck | Field history and document feedback |

The titlebar cache is always inactive. The content reflects the synthetic focus
state sent to Lean. A separate host test round-trips a display mode through
a temporary plist and reapplies it to an isolated toolbar. Window visibility,
zoom, full screen, screen constraints and AppKit preference restoration across
launches are outside this offscreen check. The check paths use a parser test
for unknown double-dash options. The live entry point rejects those options
before opening the private directory.

The regression in [Checks.Save](lean/Checks/Save.lean) replays the five operations
from fuzz seed 77 at 1033 × 630 under its original metrics. It also checks
document guidance, errors and long signed values at the minimum size using
the simultaneous upper bounds for ordinary characters in the fuzz metrics.
The native check measures the actual shaped text and its visible bounds at
the minimum. To repeat the ten additional sequences, use
`lake exe fuzz Worksheet --seed 77 --iterations 10 --steps 40 --out ../build/fuzz77`
from `test/sheet/lean`.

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

See [worksheet gate timings](../../bench/sheet.md) for the measured cost.
