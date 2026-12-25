# Pointer bursts on the annotated grid

Run from the lane root on macOS with the usual Cairn toolchain.

```sh
make drag-check
build/drag-test --bench
```

The [offscreen harness](../test/drag/main.swift) sends 400 precomputed points across
the 16 × 8 grid in one `Engine.send`. For each case it waits for the preceding frame,
then times enqueue through publication of the frame covering the last sequence number.
That includes drain, event encoding, Lean steps and layout, frame encoding and host
decode. It excludes point generation, down, up, drawing and display. The three cases
run in this order six times. Discard the first round and take the median of the other
five. There is no timing assertion in `make check`.

Measured 2026-12-25 at `f2894f97fe7097dc01e3fb42028989a1d699e735` on a shared
Apple M4 Max, macOS 27.3, Swift 6.4.4, Lean 4.35.0, one-minute load average 20.90.
The test links the debug host and the normal Lean archive.

| Input | Motion records sent to Lean | Median ms per burst | Min–max ms |
|---|---:|---:|---:|
| Hover without a button | 1 | 1.39 | 1.37–1.46 |
| Primary held from A1 | 400 | 309.56 | 307.97–317.18 |
| Primary held from a blank point | 400 | 305.22 | 302.07–316.67 |

The host retains motion for every primary hold. Only Lean knows whether the owner
can drag or select text. Even a press on empty space pays for routing and hover
changes. Publishing one frame per batch does not bound the work per batch. This
burst measures backlog cost in the example grid. It does not measure display latency,
physical input frequency or the live worksheet.
