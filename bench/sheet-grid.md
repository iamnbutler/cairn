# Live worksheet input bursts

Run from the repository root on macOS with the pinned toolchain.

```sh
set -eo pipefail
make -C test/sheet build
test/sheet/.build/debug/Sheet --grid-check --bench
```

[GridCheck](../test/sheet/Sources/Sheet/GridCheck.swift) uses the linked
worksheet, an offscreen AppKit window, a private board and the debug host
with the usual Lean archive. Measurements at
`76edf2849115d4cd117440f0d82b6a244de72c53` on 2026-12-25 used an Apple M4 Max,
macOS 27.3, Swift 6.4.4, Lean 4.35.0 and a shared machine with one-minute
load average 20.64. The window was 944 × 728 points at 2× with the inspector
open, all 128 cells blank and A1 selected at the beginning of each round.

As in [the drag benchmark](drag.md), one precomputed burst goes into one
`Engine.send`. The clock runs from enqueue through publication of the frame
covering the last input, including event encoding, Lean routing, layout and
frame encoding, then host decode. Preparing the events, pressing, releasing,
waiting for setup, drawing and display are outside this interval. This
measures backlog cost. It doesn't establish input-to-display latency.

Each size runs six times in the order shown. Discard the first round and
take the median of the remaining five. Parentheses give the minimum and
maximum, in milliseconds per burst. There is no timing assertion.

| Input | 8 events | 400 events |
|---|---:|---:|
| Alternating Right / Left | 4.38 (4.35–4.53) | 209.69 (196.23–231.21) |
| Hover across cells | 1.00 (0.97–1.02) | 1.29 (1.17–1.43) |
| Insert one digit per event into A1 | 4.30 (4.28–4.50) | 245.12 (224.97–284.57) |
| Primary held from A1 | 5.14 (5.07–5.21) | 252.83 (234.74–277.57) |
| Primary held from A's divider | 4.70 (4.58–4.75) | 230.04 (212.44–238.07) |
| Primary held from empty space | 4.42 (4.36–4.47) | 208.00 (192.92–228.55) |

Hover coalesces. Held motion retains every sample, including movement
from a blank point. The cell and blank runs use the same changing cell
centres. Resize points move back and forth relative to the initial divider.
The 400-sample cost matters during a backlog, even with a single published
frame. Keep intermediate boundary crossings and displaced releases.

The current driver also checks every result before printing a timing. An
unmeasured Right then Left first establishes the two arrow positions. A
separate untimed session wraps the native boundary codec and checks the
events handed to the encoder after engine coalescing. For the same 400-point
paths it requires one final point for hover and all 400 points in order
for each hold, including the blank control. The measured session uses the
ordinary codec. These checks were added after the measurements above.

In a prior run during development (`1a25f3d`, one-minute load 27.42), resize
took 7.83 ms for 8 and 382.50 ms for 400. A sample often missed the **old**
grip. The first layout moved the divider under the pointer and the hover
repair requested a second layout. Seeding hover at the captured grip lets
the normal final hit test verify that prediction. It still repairs misses at
the width limits. The runs had different loads and other changes between
them. They do not isolate the effect of this change.

The direct editing run grows one shared draft to 400 digits. The editor
checks incoming UTF-8 size, applies the field operation once and checks the
candidate size before accepting it. Selection and width changes do not
serialize the worksheet, read files or run the workbook calculation engine.

## Integrated document host

The run at `163dd5f79c878e4fc0c79269ca15e0267bc51e99` on 2026-12-25 used
the same window, input paths, build modes, machine and toolchain as above.
The one-minute load average was 19.84. Each entry gives the median and
range of five bursts after one warmup, in milliseconds from enqueue to
publication. Display is excluded.

| Input | 8 events | 400 events |
|---|---:|---:|
| Alternating Right / Left | 4.53 (4.48–4.77) | 204.92 (203.54–210.86) |
| Hover across cells | 1.02 (1.01–1.10) | 1.24 (1.18–1.30) |
| Insert one digit per event into A1 | 4.52 (4.34–4.92) | 236.64 (229.94–239.91) |
| Primary held from A1 | 5.29 (5.20–5.86) | 236.61 (232.29–243.87) |
| Primary held from A's divider | 4.96 (4.67–5.11) | 216.10 (211.16–219.83) |
| Primary held from empty space | 4.53 (4.41–5.05) | 200.75 (200.39–202.56) |

All 72 timed bursts passed their frame checks outside the measured
interval. These included the exact sequence of typed digits, range and
hover endpoints, divider width, unchanged selection on a blank hold and
the return to the starting state on release. The separate untimed trace
saw the final hover point once and all 400 points in order for each of
the three holds at the Lean input encoder.
