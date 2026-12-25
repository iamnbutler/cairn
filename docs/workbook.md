# Durable desktop workbooks

`import Sheet.Workbook` from the sheet Lake package. The existing desktop still uses
the v1 worksheet API. The replacement document boundary is pure Lean.

## Connecting the app

1. Start with `({} : Sheet.Workbook.State)`, or pass the existing sample worksheet to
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
guarantee a visible glyph in every font. It applies to tab names only.

| Action | Effect |
| --- | --- |
| `.select anchor focus`, `.activate id` | Preserve both stacks. Each page retains its own directed inclusive selection. |
| `.edit text`, `.paste tsv`, `.pasteMixed tsv` | Write at the top left, preserving styles. Select exactly the written rectangle. |
| `.style patch`, `.clear` | Change only supplied style fields or clear contents across the selection. Preserve direction. |
| `.resize col width`, `.freeze rows` | Set one column's optional width in logical pixels or the number of top rows to freeze. |
| `.add name`, `.duplicate id name` | Append and activate a fresh page. A duplicate starts with independent contents, selection, widths and freeze count. |
| `.rename id name`, `.move id index` | Retain the active id, with zero-based destination index in the final list. |
| `.remove id` | Reject deletion of the last page. If deleting the active page, activate the first survivor. |
| `.undo`, `.redo` | Restore a snapshot, including active page and directed selections. The allocator stays at its high-water mark. |

A successful write commits once, clears redo and retains the newest 32 snapshots
across both stacks. Adding B, undoing and adding C gives C a new id. Redoing B
instead restores B's original id. Neither stack is saved. A later format can add
table and chart descriptors to the snapshot keyed by page id and `Sheet.Selection`,
with explicit rules for copying and removing a page. V2 has no opaque extension
blobs. Give that change a new version and migrate v2 with empty descriptor lists.

## Sources and calculations

An empty source is blank. A decimal integer with optional minus is exact, preserving
spelling such as `-00` and `007`. Initial `=` always denotes a formula, even when the
[formula engine](sheet-formula.md) returns a parse, cycle, arithmetic or limit error.
Other short single-line text is a label. Spaces are significant. For example,
`1.5` is a label in mixed mode, `=1.5` evaluates to an exact rational.

Show label source verbatim when `cell.isLabel`. The engine receives an empty string
for labels. Direct references to them return blank, scalar arithmetic uses zero
and aggregates skip them. For a row containing a label, 7, zero and a blank,
COUNT returns 2 and AVERAGE returns 7/2. All references are local to one page.
The UI formats a rational using the style's intent. Formatting never changes
the source, the rational or its use by other cells.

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
Source checks use lexical integer recognition without big-integer conversion.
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

**V2** uses little-endian u32 fields except where a byte is specified. Strings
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

The file cap precedes list conversion. Count and string caps precede reading
counted pages or copying each string. Other repetitions have fixed geometry.
Decode requires complete consumption and validates the same book as encode.
The checksum detects accidental changes and provides no authentication.
The largest admitted v2 is at most 17 + 16 × 1,264 + 262,144 = 282,385 bytes.
Encode still checks the actual size and returns an explicit failure.

## Evidence

Run `lake build Checks.Workbook Sheet:static` in `test/sheet/lean` and `make check`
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
