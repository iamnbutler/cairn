# Local workbook

Each Mac window edits an independent [workbook](../../docs/workbook.md).
New starts at A1 on a blank Sheet 1. Each of up to 16 sheets has its own 16 × 8
grid, selection, widths and frozen rows. The grid, formula bar, inspector, native
commands and file requests all use the same Lean state.

## Run and check

From the repository root with the pinned Lean toolchain, Xcode and Metal installed,
only the run target below shows a window.

```sh
make -C test/sheet app
make -C test/sheet app-check
make -C test/sheet build
make -C test/sheet run
make -C test/sheet native
make -C test/sheet check
```

**app** produces the local, ad hoc signed `test/sheet/build/Worksheet.app`.
No installer, account or network service is required. **app-check** builds it,
verifies the metadata, signature, icon and runtime paths, then copies it out
of the tree. It runs the bundle executable directly with `--app-check` in a
private temporary home. This mode prohibits activation, keeps windows offscreen
and uses private pasteboards. It inspects configured Open and Save panels and
injects the choices. It also restarts the same executable over a private
checkpoint. It checks Keep, an unchanged Restore, a first edit in dark
mode, another restart and Save As, then Discard and an unavailable store. The
parent reads the checkpoint and both workbooks independently. No live
dialog, Finder operation or file handler registration is involved.

Full-window images in `test/sheet/build/app-check/` combine AppKit's
offscreen window cache and the matching Metal content at 1× and 2×. They include
synthetic main and inactive window states. Each window follows its own appearance.
See `recovery-before`, `recovery-restored`, `recovery-first-edit`,
`recovery-latest`, `recovery-saved` and `recovery-warning-minimum` there.
The regular debug CLI and check targets still use the source fixtures.
For the bundled executable's historical fixture replays, run from `test/sheet`.
The GUI and `app-check` require no checkout at runtime.

**Try it.** Start Worksheet with the local bundle. Click C3, type `=2+3`
and press Return. Choose **File → New from Sample** in the bundled app to
open a separate unsaved workbook. Change C2 and watch D2 and D6 update.
Select A1:D5 and try **Insert → Chart**, then cycle the series in Items.
Save under a fresh `.sheet` name, close and reopen. The first document stays
open. The sample is ordinary editable content and the bundled original is
never the Save destination. File → New always opens a blank workbook.

## Sheets and cells

- Use **Insert → Sheet** (⇧⌘N), the toolbar or **+** to add a sheet.
  Click a tab or use the Sheet menu to switch. Double-click a tab to rename,
  or choose **Rename Sheet…** and edit in the bar. Return accepts the name.
  Escape cancels. Invalid or duplicate names keep their draft and block
  navigation. Name comparisons trim ASCII whitespace and fold case.
  The Sheet menu also duplicates, moves or deletes the active sheet.
  The last sheet cannot be removed. Undo restores a deleted sheet.
- The selected tab has a filled background. In a crowded strip, default names
  shorten to their numbers. Full names remain available through the menu and
  accessibility. A newly visited sheet reveals its saved focus. On return the
  app restores its previous pan. Undo and Redo reveal the restored focus.
  An explicit grid navigation key reveals even a destination already selected.
  Pan and window presentation stay in the session.
- Click a cell or drag a rectangle in any direction. Shift-click, Shift-drag
  and Shift-arrow extend from the original anchor, even when crossing it.
  The top-left corner is the write origin and appears in the bar. There is
  one contiguous selection. Command-click selects a single cell.
  After typing a number, you can drag from empty space to its right into
  another cell. Drag across the text itself to select characters.
  **Edit → Select All** (⌘A) selects A1:H16 on the active grid. In an
  editor it selects text and leaves the cell selection alone.
  Arrows move from the focus end. Drag headings to select rows or columns.
  Tab moves in reading order. With the inspector open, Tab at H16 or Shift-Tab
  at A1 transfers focus to Gridlines without submitting, in every panel.
  Space toggles Gridlines while keeping focus there. Tab returns to the grid.
  With the inspector hidden Tab wraps.
- Select two or more evenly spaced numbers in one row or column to show
  a square centered on the lower-right grid intersection. The square
  overlays the grid without moving the numbers. Drag along the same axis
  past either end. The grid previews the new values in blue. For example,
  select B1:B3 containing 1, 2, 3 and drag to B6 to fill 4, 5, 6.
  Release over the previewed destination to replace those cells, keeping
  their formats. Escape cancels. One Undo restores the old cells and
  selection. This works on signed numbers and decimals. Mixed ranges,
  formulas and irregular steps have no handle.
- **Tab submits when moving to a neighbor.** Start at C1 containing `99`.
  Type `=SUM(` or `=A17` with no completion open. Tab writes exactly that
  source, including the error, and moves to D1. Shift-Tab writes it and moves
  to B1. One Undo restores C1 to `99`. The same rules apply inside a table.
  Plain Tab chooses a visible completion instead. During marked composition
  neither key commits. Insert Formula proposals have their own review step.
- Type to replace the origin cell. Double-click the cell or click the entry bar
  to edit its source. Both views share a draft, caret, marked text and field
  history. In text mode arrows move the caret. Return commits a change and
  moves down, Shift-Return moves up. Unchanged Return exits editing. Escape
  cancels. Clicking another cell or tab normally submits any change. Formula
  argument picking and proposed destinations have dedicated gestures below.
- Type labels, ordinary signed decimals or [formulas](../../docs/sheet-formula.md)
  such as `=SUM(B2:B14)`. Formula references are local to a sheet. The grid shows
  computed values or errors. Select a formula to see its direct inputs
  outlined in colors matching the bar. An input range has one perimeter.
  These outlines leave the selection and the cell formats alone.
  Select an error to correct its original text.
  The source spelling is significant. Changing `007` to `7`, `1.0` to `1.00` or
  `=1+1` to `=2` creates a write. Moving a caret or selecting a substring leaves
  the document untouched. The [legacy label policy](../../docs/workbook.md#bounds-and-file-format)
  preserves v2 labels even if their text looks like a new number. To convert a
  legacy `1.5` label to an amount, enter a different spelling such as `1.50`
  or use mixed grid paste. Re-entering the exact same text in the bar keeps
  its legacy type. `1,000`, `50%` and `$12.50` remain text. For numeric percent or
  currency, enter `0.5` or `12.50` and choose the format in the inspector.
- A leading `=` opens the function picker. Type a prefix, use ↑ and ↓, then
  Tab or Return to choose. Clicking a name does the same. The next Return
  applies a completed expression. The caret determines the name to replace.
  Editing `=SU (B1:B2)` retains the space and parentheses. ⌘Z restores the
  previous draft, selection and caret in one step. During marked input
  the input method owns the text and completion is suspended.
- For example, type `=SU`, choose **SUM**, drag A1 through A3, then type
  `)`. At an empty operand or with an argument selected, a grid gesture
  inserts a reference through **^25**. Pick again to replace that reference,
  even with a reverse drag. Editing, moving the caret or changing focus ends
  this replacement. Ordinary grid selection uses **^16**. A grid or heading
  click or sheet command leaves a malformed draft editable. Use Return or
  Apply to save an error intentionally when no completion is open. You can
  navigate away from a saved error without writing. To pick a reference at
  an unchanged empty operand, open the picker explicitly. If a replacement
  would exceed the byte limit, the previous pick stays available for retry.
  While choosing a name the highlighted function is the primary action.
  The bar previews valid expressions on a temporary copy of the page and
  shows syntax errors at the parser’s original scalar offsets. Applying a
  formula with an error keeps its source editable. If the complete formatted
  number cannot fit, the preview reads **Result too wide**. The Apply formula
  button exposes the full result to accessibility in that case.
- To total a selection, choose **Insert → Formula…**, press ⇧⌘F or click
  the function icon. For an occupied cell or a range, review the highlighted
  source and proposed destination. The first choice is below, then to the
  right, then the first free cell in row order outside the selection. Only an
  empty source is free, even if a formula evaluates to blank. With no space,
  clear a destination and exclude it from the selection. Choose **SUM** to fill in
  the range. **Apply** or Return confirms the write. **Cancel**, Escape or
  navigation away from a pending proposal uses **^41** to restore the original
  directed selection without writing. Undo at the initial `=` also cancels.
  Subsequent edits have ordinary field history, including deleting `=`.
  Until you apply or cancel, Save, Reopen, workbook history, number formatting,
  resizing and freezing are unavailable. Direct typing always edits the selection’s
  top-left cell. Grid paste keeps its rectangular behavior.
- In a draft the same command opens the picker at an operand or a selected
  argument. It stays unavailable during a rename or at an unsuitable caret.
  When picking a range by pointer, release over the last cell.
- Each draft change must fit the UTF-8 budget of 64 bytes for a name, 128 for
  a label or 1,024 for a number or formula. A rejected change leaves the previous
  draft and selection intact. A failure at commit, for instance exceeding the
  page budget, keeps the draft available to fix.
- In the grid, Copy exports selected sources and Cut also clears them.
  Paste writes a rectangular block in one step. Delete and Edit → Clear Contents
  preserve styles. In text mode Copy, Cut, Paste and Delete target text.
  A clipboard with no text has no effect. A divergent draft or composition
  blocks Save and Clear Contents.
- Grid paste uses `Workbook.Action.pasteMixed`. A TAB separates fields and an LF
  ends **each** copied row, including the last blank row. Copy of a single blank
  cell produces one LF. CRLF input also works. Double quotes in fields must be
  doubled inside an enclosing pair of quotes. For example, type `5" pipe` directly
  or paste `"5"" pipe"`. Malformed quoting, quoted multiline fields, ragged rows,
  excessive sizes or overflow reject the whole paste. Quoting preserves characters
  and does not force a number into a label. The original integer-only parser and
  `Workbook.Action.paste` remain strict.
- For an optional example, paste [values.tsv](values.tsv) into A1. The dates,
  headings and row 15 formulas are ordinary editable cells. Try replacing D6:E7
  with a 2 × 2 rectangle, then Undo. New workbooks contain no sample content.
  Select a label to see **Type  Text**. For a range, Count includes all nonempty
  sources. The inspector breaks mixed selections down into numbers, text,
  errors and blank results. A formula referencing a blank cell, for instance,
  has a source and can be cleared. Only numbers contribute to the sum and
  extrema. In small windows the inspector drops the extrema if needed, and
  the collapsed footer prioritizes errors and the sum. A formula in the grid
  can still propagate errors.
  Values keep their full precision when displayed with rounding.

## Tables and charts

Select a rectangle and use the toolbar or **Insert → Table**. The selected
cells remain ordinary editable cells. A leading row of labels and blanks
starts as a header if it contains a label. The same applies to a labeled
corner followed by consecutive four-digit periods when the rows have text
labels and the body has numeric data. Use **Header row** to
include or exclude that row from the sums. Edit header cells directly.
**Name Table…** or **Rename** opens the optional table name in the bar. Return accepts it,
clearing it removes the name, and Escape cancels the draft. Toggle alternating
rows and column totals independently. Explicit cell fills take precedence over
bands. The Items panel shows exact numeric sums under the column labels or
letters. An em dash means no numeric results. Errors, blanks and text contribute
nothing. The panel flags excluded errors. No formulas or labels are written into neighboring cells.

**Insert → Chart** requires at least one numeric result. A horizontal range
starts as a row series. Otherwise the first column with the most numbers
wins. The chart excludes active table headers, including numeric ones,
from the plot and scale. With a text corner, text headings and numeric body
data, a first column of consecutive four-digit periods instead labels the
remaining series. When those periods run across the top of a range
outside a table, a new chart starts on a measured row instead.

The suggestion requires at least two literal years from 1900 through 2100
in General or Integer format, stepping by one in either direction.
Currency, Percent or Decimal on the prospective years indicates amounts.
Formatting the body as Currency leaves the year suggestion intact.
Gaps, repeats, formulas and zero-padded codes fall back to ordinary data.
Turn **Header row** on for gapped years across the top of a table, or off
if two consecutive years are actually amounts to include in the sums.
Editing cells does not reselect the series or reset the header.

Use the series button to cycle, the direction button to switch rows
and columns and the type button to switch bars and dots. The first column
(or first row) supplies text labels when available. Coordinates identify
other points. When no text categories are available the heading is **Cell**.
If a year changes format or leaves the detected sequence, the addresses
replace those category labels. A text series title such as Distance stays
beside **Cell**. Amounts follow cell formatting. Accessibility pairs the
category with its cell and result. Choose a **###** result and press ⌘C to
copy its exact value.
Every mark uses the committed rational result and a common
scale spanning the series and zero. A hollow mark means zero. A label,
a blank result or an error has no numeric mark. Changes to referenced
cells update the chart even when the formula text stays the same.

Both commands open **Items** beside the grid. Apply or cancel active
drafts and formula proposals before inserting or changing objects. Use the
arrows to browse objects on this page and the range button to select the
source. A page can contain up to eight objects. Tables cannot overlap one
another. Charts can share sources with tables or other charts. Remove an
object to free a slot. Removing a table also removes its caption, bands,
header role and computed totals. Every cell, formula and independently
applied style remains. Undo and Redo include all object changes.

## Layout and format

The inspector (⌥⌘I) applies General, Integer, Decimal, Currency or Percent to
the selection. General shows a terminating decimal with up to twelve places or
the exact fraction. Decimal, dollar currency and percent show two places.
An existing format, unchanged rename or unchanged width preserves Redo. Use the paintbrush, Format menu or Format panel to
set alignment, bold, italic and fill. Each choice changes just that attribute
in the selection. The first swatch clears fill. Use Info to
return to the selection summary. Negative amounts display the ASCII minus before the dollar sign, as in
`-$0.20`. The grid uses the same Core Text advances and font settings as
layout. It keeps compact type and insets until the amount fits at the larger
size. Hash marks indicate numeric overflow. Select the cell to see its
source or inspect the full value through accessibility. The inspector and
footer measure complete signed numbers in their display font. A sum that
needs more than a third of the window uses the footer's exact Copy control
to leave room for counts and errors. When a number
really overflows, select the hash button and use ⌘C to copy its full accessible
value. This focus is read-only. Escape or Tab returns to the editor with
your draft and selection intact. Click a cell to paste there.

The overflow control exposes the exact committed value to accessibility
and Copy, even when **Value** or **Original** uses a rounded number format.
Totals and chart points use the same rule. An integer or terminating decimal
copies as unformatted numeric text. A recurring fraction, or a decimal
expansion too long for a cell, copies as a constant formula such as
`=-1/3`, built from the result alone. Copy still supplies the whole value
if it exceeds 1,024 bytes. Paste into a cell then refuses that source
without changing existing data or undo and redo history. Ordinary grid
Copy keeps the original sources. Pasted text such as `1/3` remains a label.

Drag a letter divider to preview a 40–640 point width. Release commits once,
even after hundreds of moves. A return to the original point retains the original
automatic or explicit width. Double-click to reset. Table offers the same reset
and 12-point changes. Losing capture, changing sheets or saving discards an
unfinished preview. The inspector can collapse during a held drag on the same
sheet. Table and the inspector toggle the top row freeze. Imported freezes of
up to 15 rows can also be released.

At the 864 × 580 minimum, regular rows are 26 points high. They grow to 28 at
620 points of height. View → Use Large Rows requests 36 points. Imported freezes
can constrain row height to keep at least one body row visible. Both axes scroll
over the grid. Gridlines, inspector visibility and row spacing survive Reopen.

## Native commands and identities

The native titlebar shows **Untitled** until the file is bound. It tracks the
filename and the edited indicator, including uncommitted entries. Use View → Customize Toolbar… to
rearrange or remove items and ⌥⌘T to toggle the toolbar. The app now uses
`Worksheet.WorkbookCommands.v5` because the new commands have different claim ids.
AppKit keeps the old saved layout separate. A fresh layout starts with icons.
Hover a button to see its command and shortcut, when available.

| Command | Key | Claim |
| --- | --- | --- |
| File → New | ⌘N | ^57 |
| File → New from Sample | | native, unbound v4 bootstrap |
| File → Open… | ⌘O | ^58 |
| File → Open Recent | | native |
| File → Save or Retry | ⌘S | ^59 |
| File → Save As… | ⇧⌘S | ^60 |
| File → Reopen or Recheck | ⌘R | ^61 |
| File → Close | ⌘W | native, Lean close vote |
| Edit → Undo, Redo | ⌘Z, ⇧⌘Z | ^31, ^32, draft ^38 or proposal cancel ^41 |
| Edit → Select All | ⌘A | ^16 in grid mode, text selection in an editor |
| Edit → Clear Contents | Delete in grid mode | ^30 |
| Insert → Formula… | ⇧⌘F | ^39 |
| Choose function | ↑, ↓, Tab or Return | ^40 |
| Cancel or apply formula | Escape or Return | ^41 |
| Insert → Sheet | ⇧⌘N | ^24 |
| Sheet actions, name editor and tabs | | ^33, ^56, ^35 |
| Cells, headers, shared editor | | ^16, ^20, ^25 |
| Drag the corner to extend a numeric series | | ^62 |
| Resize, freeze and width commands | | ^43, ^44, ^45 |
| Inspector, gridlines, row spacing and formats | | ^11, ^12, ^21, ^50 |
| Insert → Table, Chart | | ^46, ^47 |
| Format and inspector navigation | | ^48, ^49 |
| Edit or remove object, select its source | | ^51, ^52 |
| Name a table, edit its name | | ^53, ^54 |
| Copy an overflowing value | | ^55 |

Draft Undo takes precedence. In a cell, Undo back to the unmarked original and
Undo once more to reach committed history. During a rename both directions stay
in the field until submit or cancel, independent of the selected cell's text.
A divergent draft blocks committed Redo. One history spans all pages and retains
up to 32 snapshots. Redo restores the complete state from just before Undo,
including the active tab and selections. If you edited Sheet 2, switched to
Sheet 1 and pressed Undo, Redo returns to Sheet 1 with the edit restored on
Sheet 2. Creating, undoing and creating again never recycles a page id.

The [model](lean/Worksheet/Model.lean) maps a full document page id to a session
slot. A loaded book gets a new dictionary, above all previously allocated slots,
including pages only in history. New births use the non-rewinding allocator
relative to the import. Reordering a sheet leaves its slot unchanged. Capacity
checks reserve 256 keys in a 32-bit space per slot. Each cell gets two adjacent
keys for the primary editor and its simultaneous mirror in the bar. A late
explicit AppKit replacement cannot migrate to another cell or page with identical
text. Implicit typing follows the newly selected cell immediately.

[NativeToolbar](../../docs/host.md#native-command-toolbar) matches only opted-in
slots. Sheet commands use claim and low byte. The Undo slot matches
the low three bits to distinguish draft directions and the keyed Cancel
command from Apply. Redo checks the low byte. Formula uses the
claim alone to find its toolbar slot, then dispatches the full editor key.
Table and Chart use the same slot matching with a session generation
in the dispatched key. Successful page transitions, history, imports and
panel navigation invalidate old contextual controls. At 2²⁴ generations
those controls stop accepting actions. Table name sessions use a separate
32-bit counter, unchanged on a refused name or metadata edit.
Dispatch and validation require full refs. Each set of completion buttons
has a fresh serial tied to the editor role, slot, origin, source, directed cell
selection, mark and caret. Moving away and returning to identical text
invalidates previous buttons. Color spans use the matching
[frame reader](../../docs/frame.md) and one shaped string per field.
For queued shortcuts the [document batch](../../lean/Cairn/Document.lean)
resolves the command once, after preceding events. It calls the same
[focusedStep](lean/Worksheet/Interaction.lean) used by desktopBytes. A retained menu or overflow item keeps
its original target. The same adapter cancels held selection and resize gestures
when changing sheets or replacing the book.

## Document windows

File commands use the main document. Toolbar buttons belong to their own
window. **New** opens a blank document. **Insert → Sheet** adds a page to
the current one. **Open…**, Open Recent and Finder validate a workbook in
a separate session before installing a window. Opening an owned file brings
its window forward. Only accepted opens and successful bindings enter system
recents. A cancelled panel leaves the current workbook and draft intact.

- Press Return to commit a draft or Escape to cancel it. **Save** freezes
  the current revision, directed selection, raw cell sources, formatting,
  table and chart descriptors, page order and allocator. Editing can continue
  while it writes. Navigation alone does not dirty the file. Each committed
  change, Undo or Redo starts a new revision. A late success acknowledges
  only the revision sent. History belongs to that window.
- First Save and **Save As…** ask for a **new name**, even for a clean
  workbook. If a chosen file exists, choose a different name. To update the
  current file use ordinary Save. The previous binding, title and recent
  item stay in place through staging and writing. Only the matching promotion
  installs the new binding. A failure after writing can leave a separate file
  on disk. If a save is unconfirmed, inspect the file and save to a new name.
- **Reopen** replaces a clean book and clears history. An intervening draft
  or commit prevents replacement. Failed or skipped reads preserve the grid,
  entry and both stacks. **Recheck** with edits requires the exact accepted
  bytes to be back in place. After an external change use Save As to keep
  your work separately. There is no automatic merge.
- **Close** and **Quit** offer Save, Don’t Save and Cancel for unsaved
  work. Save can commit a valid live entry. Finish marked text, incomplete
  proposals and invalid names first. A changed or refused entry withdraws
  consent. During an existing read or save, the footer asks you to retry
  Close or Quit when the operation finishes. It never closes automatically.
  A provisional discard during Quit changes no data. The windows stay open
  if any participant cancels. A published save can still complete.
  There is no continuous file monitoring.

### Recovering edits after an interruption

On the next launch Worksheet offers each readable private copy separately.
Check the document, sheet, editor, local modification time and short copy
identifier. A copy may predate your saved file. No original is opened to
make this comparison.

- **Restore** (Return) opens **Untitled — Recovered**. It has no file binding
  or pending write. Check the contents, finish editing, then save under a new
  name. Compare with the original before making any further changes.
- **Keep for Later** (Escape) leaves the copy for another launch.
- **Discard…** (⌘Delete) asks again. Escape keeps the copy. Confirm with
  ⇧⌘Delete to remove only that item. This cannot be undone.

Each window checkpoints its workbook and live entry independently. On
restore, even a draft-only copy is an unsaved document. Escape cancels
the entry and keeps the workbook. Marked text returns as plain editable
text with the scalar selection. AppKit composition, undo history, pan,
hover, drag, clipboard and outstanding panels or requests do not return.
A proposed formula retains its empty destination, source selection and
completion context. A validated range pick can still be retargeted. An
identical manually typed reference remains ordinary text. Renames return
to the sheet or specific table being edited.

**Save regularly.** A checkpoint can lag behind typed input. The previous
copy is all that may survive a crash during processing or replacement.
If the titlebar says **Recovery unavailable**, edits still work. Save to
a file before closing. An unavailable store, unreadable copies and failed
cleanup are reported separately. If the store was unavailable at startup,
relaunch after addressing the problem. An older item may reappear after an
unconfirmed write, deletion failure or interrupted close.

The store is local plaintext under
`~/Library/Application Support/com.iamnbutler.worksheet.recovery/`.
Files contain the complete workbook, display name and uncommitted text,
including sensitive entries. Keep this folder private. Copies can remain
until you restore and save, close with Don’t Save, or explicitly discard.
Unrecognized, malformed and newer versions are left in place. An abrupt
exit can also leave private scratch files that contain your data. Backups and
filesystem snapshots can keep older versions. This feature provides no
encryption, secure erasure, cross-device handoff or power-loss guarantee.

#### What a checkpoint covers

[Lean policy and codec](lean/Worksheet/Recovery.lean) and
[checks](lean/Checks/Recovery.lean) cover the boundary. A fresh window,
accepted open and ordinary clean navigation create no item. After each
input batch the owner compares committed revision, acknowledgement,
binding status, name, active sheet, directed page selections, visible object
and typed entry. It writes only for a changed unsaved projection, including
a single `-` with unchanged file bytes. A restored first frame leaves the
old copy alone. A transition to clean clears the slot. A receipt for an
earlier revision cannot clear a live draft. The [file client](lean/Worksheet/Document.lean)
also distinguishes a projected close save from a later edit at the same
revision number. A committed save can clean one window even when another
vetoes Quit. A discard vote alone never clears a copy.

For example, Quit may write a draft of 17 over a saved 5. If another
window cancels Quit and Escape shows 5 again, the checkpoint retains
that 5 even before the receipt. A late success leaves 5 edited. If
rename succeeded but confirmation failed, 5 stays edited and ordinary
Save stays disabled. Recheck verifies the previous file bytes and Save As
can create a new file. This also holds when the failure arrives before
Escape. A definite pre-install failure or cancellation without an issued
write lets Escape clear the copy of a clean workbook.

Private WSR1 records contain a four-byte magic and version, Adler-32,
writer-local serial, binding flag and display hint, selected object, optional
entry and length-prefixed workbook. The largest permitted record is
529,481 bytes. The fixed fields and length prefixes take at most 73 bytes,
plus 4,096 bytes of display name, 1,024 bytes of draft and 524,288 bytes
of workbook. The entry contains a sheet id, tagged target, source, scalar
anchor and caret, optional picked range and optional completion index.
The same validation runs before replacement and on read. The embedded
workbook uses the existing v1–v4 decoder and v4 writer. A supported
workbook alone remains valid for the embedding API. Startup requires the
complete private envelope.

[Host lifecycle and failure boundaries](../../docs/documents.md#private-recovery)
describe what can race. [Cost sample](../../bench/sheet-recovery.md).
`make -C test/sheet native` runs [recovery.py](recovery.py) against a fresh
executable copy in a disposable private home. The parent requires both
the checkpoint marker and exit 73 for simulated crashes, parses the actual
files independently and reopens the same store in fresh processes. See
`build/recovery.log` and `build/toolbar-check/*recovery*.png`. The offscreen
checks inject panel and recovery choices and inspect native alert controls.
They do not run a live modal dialog or drive VoiceOver.

### File type and limits

Use **.sheet**. The bundled application exports **com.iamnbutler.worksheet.sheet**
in `UTExportedTypeDeclarations`, conforming to `public.data`, with
`public.filename-extension` set to `sheet` in `UTTypeTagSpecification`.
It lists the identifier in `CFBundleDocumentTypes` under `LSItemContentTypes`
with role Editor and handler rank Owner. The unbundled executable resolves
the extension dynamically when the exported type is absent.

Use File → Open… for an old `bakery.sheet` (⇧⌘G can reach the old
`test/sheet/.worksheet/` directory). The [checked codec](../../docs/workbook.md)
imports v1 integers as ordinary editable cells, v2 and v3 with legacy meanings,
and v4 including tables and charts. Only explicit saves write v4. The
524,288-byte file limit comes from `Workbook.maxFileBytes`. Oversize content,
invalid input and unsupported versions confer no write authority. Failed
encoding issues no write.

Use a local APFS folder you control. New files start private (0600 without
an extended ACL). Replacement checks the existing owner's permissions,
ACL, metadata and exact baseline. Avoid shared, synced or network folders.
The [shared file service](../../docs/local-document-files.md) reserves both
directory/name and file identities across atomic replacement. Competing
creation is exclusive. External writers racing the final comparison and
rename cannot be excluded. A name or displayed path never grants access.

### Execution and bounds

[Files](lean/Worksheet/Files.lean) allocates increasing requests independently
of workbook history. [Client](lean/Worksheet/Document.lean) checks the exact
live key after document World admission. It records raw entry, editor identity,
selection, proposal, mark and revision separately from the saved snapshot.
A previewed draft cannot acknowledge a different edit at the same revision.
The [linked app](lean/Worksheet/Abi.lean) uses the document profile and separate recovery exports.
The old path machine remains a pure regression fixture for the original proofs
and deterministic walks. Claims ^29 and ^37 retain their retired statements.
The twelve other changed statement fingerprints come from the appended model
field, with the same moves.

There is one mutating operation, at most 64 outstanding user requests plus
cleanup and continuations, and a 4,096-byte display name limit. Only one
frozen write fits into a publication. The [transport](../../docs/documents.md)
admits one clipboard writer per step. Quoting can double a 65,536-byte page
plus delimiters. An exact selection sum can be much larger. For a conservative
bound, 128 rationals with up to 16,384 bits per component (including the
source-dependent budget) need at most 128 times that many bits plus seven
for addition. Even the numerator and denominator together use under 1.3 MB
of decimal text. Selection summaries can expose that full sum once in AX and
once in Copy. Individual cells, table columns and chart amounts use fewer
terms. The page, committed input, draft, frame and file limits apply together.

## Checks and evidence

The root `make check` includes the worksheet's ledger, audit, kernel replay,
link check, seven-step capture and two seeded batches of ten 40-step walks.
The [ledger](claims.lock) records old meanings and retirements.
[Worksheet](lean/Worksheet.lean) checks selection after submit, draft and
field effects, mixed paste and history. Successful Add selects the fresh id.
Switch changes only the active id after submit. Undo after Delete restores
the submitted snapshot. The allocator stays above all previous ids.
[Checks.Grid](lean/Checks/Grid.lean) exercises pointer anchors, formula
inputs, exact series in both directions, cancellation and history.
[RangeCheck](Sources/Sheet/RangeCheck.swift) drives the linked window's
mouse responders, verifies the painted formula colors, copies to a private
board, and saves and reopens a filled workbook in an isolated directory.
[Checks.Save](lean/Checks/Save.lean) checks the request bytes, a late success
after Undo and protection after a failed read.
[Checks.Live](lean/Checks/Live.lean) exercises spelling, v2 interpretation,
cache reuse, contextual refs, rejected drafts, high ids and captured gestures
through the production event adapter.

[Checks.Objects](lean/Checks/Objects.lean) compares signed bar rectangles
before and after changing a dependency. It also exercises stale targets,
range formats, object limits and keyboard traversal. It replays marked
names that equal the active cell, and verifies read-only Copy stays isolated
when a document delivery rebuilds the Edit menu. The full-size source test
checks row 16, the eighth column total and the removal action around both
the 620- and 640-point height changes. The native save replay
opens the v4 bytes in a restarted core with a private file service.

[Checks.Document](lean/Checks/Document.lean) drives encoded batches, including
stale panels, close vetoes and file replies immediately before a stale Edit.
The audit checks request ordering, frozen bytes, late saves and required consent.
`--document-check` drives real window coordinators, private boards, injected
panels and recents, including two dirty windows during Quit. See `build/document.log`.
The linked map, grid and toolbar replays project the same document session's
ordinary frame. The projection preserves Lean menu and toolbar records, dropping the
document envelope. Its detached window keeps the initial title. The toolbar
trace supplies typed receipts for held operations. Native title changes,
Open Recent, Close and the application delegate run in `--document-check`.
The grid harness uses the ordinary view's full diagnostic while the live
document test checks metadata-only diagnostics. Save replay compares projected
frames, including menus and AX, directly against an independent linked session.
The native replays link the same Lean archive as the app. See
`build/save.log`, `build/toolbar.log`, `build/grid.log`, `build/clipboard-order.log`
and `build/editor-identity.log`. They use scratch files, private pasteboards
and never-shown windows. Save tests hold callbacks across Undo, duplicate
an old reply, deny writes, retry, recheck external changes and migrate a real
signed v1 file. The command replay uses a held request queue to reopen the
exact bytes dispatched by Save. It also checks disabled, stale, customized,
hidden and overflow commands. Grid tests exercise AX, marked text, text
selection, private clipboard ordering, a 400-move resize followed by two Undos
and explicit vs implicit typing across tabs. The command replay opens the
[checked v3 test fixture](amounts.sheet) to compare draw strings, bounds and
ink at both scales for regular, bold italic, bold and italic amounts. It also exercises v3 migration through a temporary copy. The replay also sweeps widths from 74 to 102 points and
checks the mixed selection and document text at 580, 639, 640 and 728 points
of window height.

[Checks.FormulaBar](lean/Checks/FormulaBar.lean) covers fresh and stale
choices, IME replacement, chunked entry, cancellation, destination search
and minimum geometry. The linked command replay checks source and value
through recalculation, Undo, Redo, Save, Reopen and cycle repair. At 1× and
2× it compares AppKit hit testing before a press with the selection after
one point of motion or a real drag, then types and undoes. It checks the
whole-line origin, caret, AX value and IME rectangle for mixed Unicode.

See `build/toolbar-check/*-combined.png` for offscreen evidence. Capture combines
the AppKit window's cached titlebar with the same frame rendered from Cairn
draws. The never-key titlebar appears inactive. Separate 1× content images
exercise the second scale. Compare `formula-small-idle` with `formula-small`
at 864 × 580. The worksheet requests a light AppKit appearance to match the
paper, including in captures. The [grid bench](../../bench/sheet-grid.md) describes
the held input sequence. Earlier timings describe the versions measured there.

## Original strict integer API

The standalone `Sheet` model remains available for its original contract and
v1 import. The app uses `Sheet.Workbook` throughout.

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
