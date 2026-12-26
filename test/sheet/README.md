# Local worksheet

A local Mac demo of one worksheet. The model uses Lean core. The app uses this
checkout's Cairn, AppKit host and Metal renderer by path, as in `test/fixture`.

## Run and check

From the repository root on a Mac with the pinned Lean toolchain, Xcode and Metal installed,
use the package targets below. Only `run` shows a window.

```sh
make -C test/sheet build
make -C test/sheet run
make -C test/sheet native   # offscreen file, toolbar and grid replays
make -C test/sheet check    # all worksheet checks, including capture and fuzzing
```

- Click a cell to select it. Drag a rectangle in any direction, or extend
  the selection with Shift and the arrow keys. Arrows move from the focus end.
  The white cell and address at the left of the bar mark the top-left write
  origin. Dragging letter or number headers selects whole columns or rows.
- Typing replaces the selected value in place. Double-click to edit an existing
  cell or click the value bar. The two views share a single draft, caret, mark
  and field history. Arrows now move in the text. Esc cancels. Click another
  cell to commit before selecting it. Return accepts a change and moves down,
  Shift-Return moves up. With unchanged text, Return exits editing without a
  write. Invalid numbers stay editable and block that navigation. A validation
  message stays in place while moving the caret, selecting text or copying.
  Correct the entry or cancel to dismiss it. The Return hint appears when
  the text differs from the committed value. Marking the same text still
  blocks Save and Clear Contents, with the bar at its ordinary width.
  If macOS maps Control-Return to `insertLineBreak:`, it has the same effect
  as Shift-Return.
- Tab and Shift-Tab move in reading order. With the inspector open, Tab at H16
  or Shift-Tab at A1 reaches Gridlines. Space toggles the focused checkbox.
  From Gridlines, Shift-Tab reaches Freeze row 1 and Tab returns to the grid.
  At these two boundaries the unfinished draft stays in the field while
  Gridlines has keyboard focus. Tab back to the editor to keep typing or
  press Esc there to cancel. With the inspector hidden, Tab wraps.
- In the grid, ⌘C copies the rectangle in visual order and ⌘X clears it after
  successful export. ⌘V replaces a rectangle at the write origin. Delete and
  Edit → Clear Contents empty the selection. Undo restores a whole operation
  at a time, including both selection corners. In either editor Copy, Cut,
  Paste and Delete act on text. Caret placement alone leaves document actions
  available. A divergent value or composition blocks Save and Clear Contents.
- Drag a letter divider to set a width between 40 and 640 points. Its 10-point
  hit area straddles the rule. Double-click to reset. Table offers the same
  adjustment from the keyboard in 12-point steps and a reset command.
  Automatic widths range from 74 to 116 points. Overflow markers such as
  `###` keep a partial number from being mistaken for the value. Select the
  cell for its exact digits in the bar or its accessibility value.
- All 16 rows and eight columns initially fit at 864 × 580 with the inspector
  open. Default rows keep their 28-point height. View → Use Large Rows gives
  each row 36 points. Scroll over the grid to pan, including with a frozen top
  row. The line under the frozen strip belongs to row 1. Coordinates track
  the cells. Keyboard navigation reveals the focus. Double-clicking a partly
  visible cell reveals its editor. For columns wider than the viewport,
  the field keeps the full column width and scrolls its text inside the
  visible area. Clicking text in a panned cell reveals the cell on release.
  Both editors use the scroll offset from the start of a press, bounded to
  keep the caret in the field. A long selection can extend beyond the viewport.
- The inspector shows a committed value or range statistics. Count, sum,
  minimum and maximum include zero and ignore blanks. With the inspector
  hidden the bottom bar shows count and sum for a range. Gridlines, inspector
  visibility, widths, row spacing and freeze are window settings. They survive
  Reopen and Undo and stay out of the v1 file. The workbook integration can
  persist the optional widths and frozen row count later. This version has one
  sheet and stores whole numbers and blanks.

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
| Table → Freeze / Unfreeze Top Row | | Keep row 1 visible or release it |
| Table → Narrow Column / Widen Column / Reset Column Width | | Adjust the focus column |
| View → Use Large Rows / Use Regular Rows | | Change line spacing |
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
to `sheet^23` or `sheet^23#1` while the corresponding field history is available.
A stale press still has to name a currently enabled menu item.
`sheet^11` toggles the inspector. The Gridlines checkbox (`sheet^12`) is
available while the inspector is open. Toggling the inspector returns focus to
the shared editor. A pointer click on Gridlines or unused space keeps an already
focused field, even during composition. Tab to Gridlines to toggle it repeatedly
with Space. Tab again to return to the entry field.
The [ledger](claims.lock) retires `sheet^2`, `sheet^3` and `sheet^10`. Cell
selection now permits a draft veto (`sheet^16`). Grid paste and the shared
editor have their own contract (`sheet^17`). The original strict paste proof
remains in Lean. Width drag, freeze, header selection, row spacing and keyboard
width adjustment use `sheet^18` through `sheet^22`, respectively. The final history
gate shares the menu's availability checks. `refused_candidate` proves the
entire state survives refusal. `draft_preserves_document` checks the actual
`fieldInput` path for both controls. Typing, marking and other text operations
preserve the whole book and document, including their history and revision.
Grid commands and committed Undo or Redo have separate contracts.
`draft_path` and `draft_field_effects` prove that
an enabled `sheet^23` still runs the exact field edit and preserves its effects.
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
[`desktopBytes`](lean/Worksheet/Interaction.lean), which runs
`Runtime.withMenuKeys` around the window interaction step. If the previous input has yet to appear on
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
returns focus to the shared input. Grid Delete resolves before AppKit's line-edit
operation could expand into a selection change followed by deletion.

Grid Copy uses `Workbook.Page.copyTSV`. Each row ends in LF. Blank fields,
including the final one, survive. A single blank cell copies as `"\n"`.
A clipboard with no text delivers `""` and leaves both histories and the
selection alone. Grid Paste uses `Page.paste` with mixed decoding, then
validates every destination as an integer or blank before writing. Quoted
single-line values can round-trip. Embedded tabs and newlines in one quoted
field are refused. An oversized historical integer can block export of the
v1 worksheet. In that case Cut preserves all cells and emits no board effect.
Pasting elsewhere always starts with the actual v1 cells.

Both editors check new and cumulative input against `Workbook.maxSourceBytes`
(1,024 UTF-8 bytes). Refusal preserves the previous text, selection, marked
range and undo stacks. This does not change v1 decoding. Text paste is
single-line. Enter a valid number or use grid Delete to clear a value.

The worksheet rejects an explicit replacement with reversed or out-of-bounds
scalar endpoints before the runtime can clamp it. A range that still fits
cannot, by itself, identify the draft it came from. After rejection the
user can retry with a valid range in the published text.

The host can distinguish equal values in different cells by the real
`ControlRef` on the field. For the one-based cell key `n`, the primary
`sheet^17` editor key is `2 * (n - 1)`. It stays the same as typing opens
the inline field. While both fields are visible the bar uses the next odd
key. Only the current write origin's keys can edit the draft. The theorem
`editor_identity` proves that equal refs imply equal coordinates and roles.
This identifies cells within this worksheet. Additional sheets or documents
in one session need their own identities or a session change.

## Checks and evidence

The root `make check` includes the worksheet's lint, ledger, axiom audit, kernel
replay, link check, seven-step capture, native file, toolbar and grid replays and two batches of ten
40-step runtime fuzz sequences. [Worksheet.lean](lean/Worksheet.lean) preserves the numeric edit and selection contracts,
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
use `make -C test/sheet native` for all three native replays. The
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

[GridCheck](Sources/Sheet/GridCheck.swift) sends native mouse, wheel, text
input, menu and accessibility actions through an offscreen linked worksheet.
The board has a UUID name. The replay checks both endpoints of a drag, clicks
and jitter, interrupted holds, text versus grid deletion, IME, range clipboard
round trips, focus and visible rects through H16. Look in `build/grid.log`
and `build/toolbar-check/grid-*.png` inside this package. See the
[interaction measurements](../../bench/sheet-grid.md) for the burst driver.

The text replay uses the published character rectangles in AppKit to choose
points in ordinary and wide cells and both forms of the bar. A one-point
move must still hit the same pre-press boundary. A longer drag must select
the intervening digits in either direction. The replay checks insertion and
field Undo with and without frames between mouse events, including after
panning. At minimum size the same checks run in both forms of the bar after
an invalid Return, an oversized paste and a multiline paste. They compare
the pre-press character indices with the selection during the press and on
release, then check correction, commit and Undo. At both scales the replay
checks the header and freeze rules against the actual visible cells at
both horizontal scroll limits. The divider hit area extends five points
beyond H. The rules stop at the last cell.

The grid replay deliberately sends an oversized replacement mark (342 copies
of 界) through `NSTextInputClient` in addition to rejecting a paste during
composition. The native shadow predicts this one replacement optimistically.
The test requires precisely one divergence for that event, recovery of the
prior mark, cell and selection on publication, and a smaller retry with field
history intact. The original toolbar checks still require zero divergences.

For a mark over the same digit in a 100-digit value, the replay asks AppKit
for the character index before the press. It sends pointer records to the
linked engine both together and with an intervening frame, then checks
typing and Undo in both bar roles. These are synthetic input-client calls.
A live input method can consume a click before it reaches the engine or
end its own composition in response to AppKit's `discardMarkedText`.

The native gate also runs two separate linked checks. Each uses fresh
state and a private clipboard. `check.py` requires positive evidence for
every case.

- `--grid-check --clipboard-order` submits Copy or Cut, a destination click,
  Paste, another click and typing without intervening frames. It pumps main
  until the final sequence is shown. Both destinations must receive 67,
  even with 9988 left on the board. The main grid replay also exercises
  settled Copy, Cut and Paste.
- `--grid-check --editor-identity` clicks from A1 to B1 with both values
  set to 1234, sends an explicit insert or mark before adopting the B1
  frame, then presses Return. Both cells must retain 1234. It also rejects
  two corrections based on a refused 342-character mark, including an
  in-bounds span. Each case runs immediately and after publication without
  frame adoption. Controls include valid consecutive marks, a fresh retry,
  switching between both views of the draft, Undo and rapid implicit typing.

Ordinary Cairn.Fuzz runs the standard runtime with move-presence and
per-direction history-slot checks at seeds 0 and 77. Separately,
[Checks.Grid](lean/Checks/Grid.lean) runs generated coordinates and metrics
at seeds 77–86 through the live encoded `desktopBytes` path. It covers resize,
IME, navigation, scrolling and freeze. It also tests document jumps, read
replies, marked text refusal and over-budget v1 exports.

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
