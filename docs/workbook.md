# Durable desktop workbooks

`import Sheet.Workbook` from the sheet Lake package. The [desktop app](../test/sheet/README.md)
uses this model for every sheet, draft submission, calculation, undo and file request.
The document boundary is pure Lean.

## Connecting the app

1. Start with `({} : Sheet.Workbook.State)`, or pass a legacy integer worksheet to
   `Sheet.Workbook.ofWorksheet`. For an opened document, call `Sheet.Workbook.decode bytes`.
   On success install `{ current := book }` with empty history. Treat reopening as a new
   session for pending replies, drafts and caches. Page ids have scope within a document.
2. Send `Action` through `update state action`. Use `result.state` and surface
   `result.error.map Error.message`. Failures leave both stacks, selection and all
   data intact. Construct positions from events with `Sheet.Pos.ofNat?`.
3. Take `page := state.current.active`. Read `(page.get pos).source` for editing, including
   failed formulas, and `(page.get pos).style` for display. Keep `page.recalc` outside
   history and use `results.get pos` for all visible cells. After a document change,
   reuse the old results if `oldPage.sameSources page`. On a draft, focus, scroll or
   pointer event without a document change there is nothing to calculate.
4. Save `state.current` through `encode : Book → Except Error ByteArray`. Send only
   successful bytes to the file service. Pass `maxFileBytes` as its read limit. Keep
   save tickets, dirty revisions, open requests, ownership and recovery in the app.
   On any read or decode error keep the original file recoverable, retain the current
   document and withhold permission to overwrite the failed input. A failed save
   leaves the document dirty.

A `Book` extends `Snapshot` with a durable `nextId`. Its `sheets` list holds 1–16
ordered pages. `activeId` identifies exactly one. Ids are positive, unique and below
`nextId`. Directly constructed books need `Book.check` before use. The default starts
with **Sheet 1**, id 1. Names retain their spelling. Comparison uses Lean
`trimAscii` and `toLower`, with no Unicode normalization. The name must contain a character outside
the explicit `invisible` list (spaces, format characters, variation selectors and
common invisible fillers). The name screen also rejects U+061C, U+200E–200F,
U+202A–202E and U+2066–206F anywhere, including among visible characters.
Joined emoji and ordinary RTL names remain valid. This conservative screen cannot
guarantee a visible glyph in every font. New table captions use the same strict screen when nonempty. Add,
duplicate and rename also reject names made solely of U+17B4, U+17B5, U+1D159
or any mix of these with the previous fillers. Existing files can retain such a
name. The tab and menu show a fallback containing the page id until renamed.

| Action | Effect |
| --- | --- |
| `.select anchor focus`, `.activate id` | Preserve both stacks. Each page retains its own directed inclusive selection. |
| `.edit text`, `.paste tsv`, `.pasteMixed tsv` | Write at the top left, preserving styles. Select exactly the written rectangle. |
| `.style patch`, `.clear` | Change only supplied style fields or clear contents across the selection. Preserve direction. |
| `.objects items` | Replace the active sheet’s checked list of tables and charts, leaving its cells, styles and selection intact. |
| `.resize col width`, `.freeze rows` | Set one column's optional width in logical pixels or the number of top rows to freeze. |
| `.add name`, `.duplicate id name` | Append and activate a fresh page. A duplicate starts with independent contents, objects, selection, widths and freeze count. |
| `.rename id name`, `.move id index` | Retain the active id, with zero-based destination index in the final list. |
| `.remove id` | Reject deletion of the last page. If deleting the active page, activate the first survivor. |
| `.undo`, `.redo` | Restore a snapshot, including active page and directed selections. The allocator stays at its high-water mark. |

A successful write commits once, clears redo and retains the newest 32 snapshots
across both stacks. Adding B, undoing and adding C gives C a new id. Redoing B
instead restores B's original id. Neither stack is saved. The ordered objects live in each `Page` and
reference only that page. Removing the page takes its objects with it. Undo
restores the original page, including its objects. No computed value is stored in
a descriptor. The desktop uses the same typed calculation cache as the grid.

## Sources and calculations

An empty source is blank. New entries and mixed paste recognize ordinary
base-ten amounts with an optional leading sign, at most one decimal point and
at least one ASCII digit. Thus `-00`, `007`, `+1`, `.5`, `12.`, `12.50` and `-0.20` are
exact numbers. `0.1` plus `0.2` gives exactly 3/10. The authored spelling survives
formatting, copying and saving. Initial `=` always denotes a formula, even when
the [formula engine](sheet-formula.md) returns a parse, cycle, arithmetic or
limit error. Other short single-line text is a label. Spaces are significant.
A legacy v2 amount-looking label has an explicit interpretation bit (below).

A cache hit requires the same page identity and `Page.sameSources`. That guard
checks both spelling and interpretation for every position. `Page.recalc_eq`
covers the guard for bounded inputs. The desktop stores one calculation per
live page and reads it for display, accessibility and summaries. Selection,
switching tabs, scrolling, draft operations and rendering leave it alone.
Writes and history traversal can reuse unchanged source grids. An accepted
file load builds a fresh cache.

Show label source verbatim when `cell.isLabel`. The engine receives an empty string
for labels. Direct references to them return blank, scalar arithmetic uses zero
and aggregates skip them. For a row containing a label, 7, zero and a blank,
COUNT returns 2 and AVERAGE returns 7/2. All references are local to one page.
The UI formats a rational using the style's intent. Formatting never changes
the source, the rational or its use by other cells. Decoration is never parsed
as an amount. `1,000`, `50%` and `$12.50` are labels. The inspector identifies
text explicitly. Count includes every nonempty source, even a formula whose
result is blank. Numbers, text, errors and blank results account for that count.
Only numbers contribute to the numeric sum, minimum and maximum.
To convert an imported v2 `1.5` label, change the spelling to
`1.50` or use mixed grid paste. Exact re-entry in the editor is a no-op.

`.paste` requires a rectangular block of unquoted whole numbers with no empty fields.
`.pasteMixed` accepts all source kinds, including explicit empty fields. Neither
mode pads ragged rows, clips out-of-range cells or accepts zero clipboard bytes.
Use `.edit ""` for one explicit clear. `page.copyTSV` emits sources in row order,
TAB between fields and LF after **every** row. One blank cell is LF. Two blank
one-column rows are LF LF. Import accepts LF or CRLF and consumes one optional
final line ending. Text excludes C0, DEL, C1, U+2028 and U+2029, so delimiters
cannot hide in a label, name or formula.

Mixed paste accepts a field without quotes or a field enclosed in double quotes.
Every literal double quote inside the latter must be doubled. For instance,
`"a""b"` gives the source `a"b`. Quoting does not force a cell to be text.
`"=1+2"` computes 3. The importer splits on the row and column delimiters,
then validates each complete field. A quoted TAB, LF or CRLF leaves a field
with an unmatched quote, which rejects the entire paste. The same holds for
malformed quoting or stray text outside a quoted field. Direct edits use raw
source. Copy surrounds every source containing a quote and doubles its quotes,
including in invalid formulas. The workbook file always stores the raw source.
For example, direct text `5" pipe` copies as `"5"" pipe"`. Pasting the unquoted
version in grid mode is an error. A quoted multiline cell also rejects the whole
block. In the active text editor paste accepts single-line text literally.
A private or system board with no string delivers an empty paste and changes
neither selection nor history. Clipboard TSV carries spelling only. Pasting
a copied legacy decimal-looking label deliberately creates a new number.

## Bounds and file format

All text budgets count UTF-8 bytes. The constants live in `Sheet.Workbook`.

| Constant | Inclusive limit |
| --- | ---: |
| `maxFileBytes` | 524,288 |
| `maxPages` | 16 pages of 16 rows × 8 columns |
| `maxNameBytes` | 64 |
| `maxSourceBytes` | 1,024 per cell |
| `maxLabelBytes` | 128 within the source limit |
| `maxPageBytes` | 65,536 for all sources on one page |
| `maxBookBytes` | 262,144 for all sources together |
| `maxPlainPasteBytes` | 65,680 for strict paste including TAB and CRLF |
| `maxPasteBytes` | 131,472 for mixed paste including quote expansion, TAB and CRLF |
| `minWidth`, `maxWidth` | 40–640 logical pixels |

Freeze counts are 0–15. Identifiers and the next id must fit unsigned 32 bits.
An exhausted allocator rejects creation. Paste size is checked before splitting.
Mixed paste allows up to 2,050 encoded bytes per field before unquoting. The
larger transport budget allows doubling every byte and adding two quotes per
field. Decoded source and page limits are unchanged.
Source checks use lexical amount recognition without big-integer conversion.
The editor checks the input and proposed single-line draft on each change,
including marked text and deletion of a formula prefix. Invalid replacements
restore the selection, composition and field history. Page and document budgets
are checked at commit and a refused draft stays available to correct.
The model checks aggregate sizes before admitting a change or loaded book, and
rechecks the page limits before sending inputs to the parser.

**V1** calls the existing `Sheet.Codec.decode` after bounding the file at 32,901
bytes and each base-128 code at 513 bytes. These conservative preflight limits
allow one byte per cell plus half a byte per decimal digit, including room for
the zigzag and blank offset. They bound multiplication before it starts. The
result must still pass exact decimal source limits. A supported file retains
all integers, zero versus blank and both selection corners. V1 stored values
only, so migration uses their canonical decimal spellings. Unsupported integers
fail closed. No rounding or clipping occurs.

**V2** (read only) uses little-endian u32 fields except where a byte is specified. Strings
encode a u32 byte count followed by valid UTF-8. The version byte 2 and u32
Adler-32 of the remaining payload precede these fields in order.

1. Page count, active id, next id.
2. For each page in order, id, name and four bytes for zero-based anchor row,
   anchor column, focus row and focus column.
3. Within each page, 128 row-major cells. Each has its source and five bytes
   for alignment, bold, italic, fill and number format. Booleans are 0 or 1.
   The other tags index the following lists from zero.
   * Alignment uses auto, left, center, right.
   * Fill uses none, gray, blue, green, yellow, orange, red, purple.
   * Format uses general, integer, decimal, currency, percent.
4. After that page's cells come eight widths (zero means default) and frozen rows.

**V3** is read only. The version byte is 3 and each cell gains one
boolean byte after number format. A true `legacyLabel` preserves a non-integer
source which v2 treated as a label and which the current grammar recognizes
as an amount. No other source may set the bit. The v2 reader derives it from
the original grammar. An unchanged Return, style patch, duplicate or later
save preserves it. A new edit or mixed paste uses the current grammar. Both
decoders check every tag, length, checksum and trailing byte. An unknown
version fails closed.

**V4** is the only writer. The version byte is 4. Each page retains its v3
fields, including `legacyLabel`, followed immediately by a u32 object count
(0–8) and that many descriptors in order. Earlier versions open with empty lists.
An object begins with four bytes for its inclusive directed selection in the
same order as a page selection. The next byte is the tag.

| Tag | Remaining descriptor fields |
| --- | --- |
| 0 · Table | A UTF-8 name with u32 length (0–64 bytes), then three boolean bytes for header, alternating rows and totals. |
| 1 · Chart | Two bytes for the first point’s row and column, then two boolean bytes for across and dots. |

All booleans are 0 or 1. Reject any other tag. Tables can touch but cannot
share a cell, even for reversed selections. Empty table names mean no caption.
Other names follow `validName` and need not be unique. Charts may share any
cells. Their first point must be in the selection and lie at the left end of
its row for an across series, or the top of its column otherwise. Numeric
data is required for insertion in the UI, but an existing chart can remain
when every source is cleared or becomes an error.

The file cap precedes list conversion. Count and string caps precede reading
counted pages or copying each string. Other repetitions have fixed geometry.
Decode requires complete consumption and validates the same book as encode.
The checksum detects accidental changes and provides no authentication.
The largest admitted v2 is at most 17 + 16 × 1,264 + 262,144 = 282,385 bytes.
V3 adds at most 2,048 bytes for a bound of 284,433. V4 tables occupy up to
4 + 1 + 4 + 64 + 3 = 76 bytes each and charts occupy 9 bytes each. Each page
adds at most 4 + 8 × 76 = 612 bytes, bringing the maximum to 294,225 bytes.
The saturated round trip checks that exact size. The file cap remains 524,288.

## Evidence

Run `lake build Checks.Workbook Checks.Live Sheet:static` in `test/sheet/lean` and `make check`
at the repository root. The production root belongs to the Sheet archive.
Only Checks imports the fixtures. `decode_encode` proves every successful save
reopens to the identical book. `decode_checked` proves successful opens pass
`Book.check`. `Page.recalc_eq` justifies cache reuse on bounded pages.
`mapSelected_get`, `rejected`, `undo_commit`, `undo_write`, `undo_paste`,
`redo_undo` and `history_bounded` cover selection, failure and history.
`nextId_mono` proves that no public update decreases the allocator.

[Executable fixtures](../test/sheet/lean/Checks/Workbook.lean) include independent
file bytes, malformed payloads with recomputed checksums, maximum-size documents,
exact calculations and branching history. A negative control replaces `007`
with `7`. The numeric result agrees while document equality catches the loss.
