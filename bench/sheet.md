# Worksheet gate cost

One warm sample on a shared Apple M4 Max with Lean 4.35.0. Timed separately with
`/usr/bin/time -p` while integrating the worksheet. The framework, worksheet
and Swift products had already built. Wall times include tool startup.

| Additional work in the root gate | Seconds |
|---|---:|
| `make -C test/sheet lint ledger test` including both offscreen replays and fuzz | 33.95 |
| `lake exe audit --json ../build/audit.json Checks Checks.Codec Checks.Save Sheet Sheet.Codec Worksheet Worksheet.Abi FuzzMain` from `test/sheet/lean` | 41.75 |
| `make -C test/sheet kernel` | 123.67 |

These components sum to about 199 seconds of serial work. The timings cover just these commands.
Separate root recipes also run
incremental Lake builds. The audit includes imported Cairn modules and the kernel
replays the package's full default export. Use `make -C test/sheet native` for
the linked file replay alone during development.
