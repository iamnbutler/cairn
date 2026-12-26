# Worksheet recovery cost sample

On arm64 macOS 27.3 with local APFS and a Swift debug build, the offscreen
child took **96 ms total** for twelve individually drained edits. Each inserts
one digit into a live draft on the fourth of four populated 16 × 8 sheets.
The child waits for the through-sequence and visible frame after each edit.
This includes input dispatch, Lean, synchronous checkpoint replacement and
publication, with run-loop pumping. The preceding twelve hover updates kept
the same checkpoint file identity.

Reproduce with `make -C test/sheet native` and read the populated-cells line
in `test/sheet/build/recovery.log`. The harness is
[`RecoveryCheck.measure`](../test/sheet/Sources/Sheet/RecoveryCheck.swift).
The timer excludes startup and population. This is one wall-clock observation
on a shared machine. It does not measure display latency, maximum workbooks
or worst-case exposure to lost input. Each changed batch encodes the whole
workbook. Slow storage or larger books can delay following input.
