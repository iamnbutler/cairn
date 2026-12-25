# Embedding one Cairn app

The [C header](../host/Sources/CLean/include/cairn_lean.h) and
[implementation](../host/Sources/CLean/shim.c) expose an opaque `cairn_session`.
The session covers one synchronous transition at a time. Lean still owns application
behaviour. The host supplies input, decodes frames, schedules clocks, handles effects
and provides text measurements.

For independent desktop windows of the same linked application, the
[document session opener](documents.md) selects a separate byte profile.

## Run the fixture

Run `make embed-c` from the repository root. It runs the [C host](../test/embed/main.c)
and both [session error probes](../test/embed/errors.c) against the real Fixture app.
One process checks that a failed initializer stays failed. The other checks invalid
arguments, module mismatch, thread affinity, reentry, bad headers and reader rejection.
Each session runs on a pthread with a 64 MiB stack.

Use GNU Make, a POSIX shell, a C11 `cc` with pthreads and weak symbol support, and
the pinned Lean 4.35.0 toolchain (including Lake and `leanc`). The metrics bridge
assumes little-endian integers. From `test/fixture/lean`, `lake query` builds
`Fixture:static`, `@cairn/Cairn:static` and `@cairn/claims_meta.o` and writes their
paths to `build/embed/inputs` at the repository root. The C build uses the installed
Lean headers and lets `leanc` link those inputs with the platform runtime libraries.
It needs no Swift or Apple packaging tools.

On macOS, `make embed-check` runs that target and builds the shipping Swift adapter
and codec using the production `bin/cairn-link` archive and the same
[test metrics](../test/embed/metrics.c). It compares all three event batches and
six frames byte for byte and checks the decoded action, effect and rollback. A
control run changes PUT to GET in a copy of the trace and must fail at the Like frame.

Checked on arm64 macOS with per-process PATH wrappers that fail `plutil`, `nm`,
`libtool`, `xcrun`, `xcodebuild`, `swift`, `swiftc` and `swift-build`. A clean
`make embed-c` called none of them. Both C executables linked only libc++ and
libSystem dynamically (`otool -L`). Link maps showed the strong metrics provider
from `metrics.o` and no Lean compiler objects. The normal `make embed-check` passed,
including the control. Linux has not been tested.

Another host can replay the files under `build/embed/` in order. Start at 480 × 600
logical points and scale 200. Clocks use the same value for monotonic and wall
milliseconds, with zone zero. Each row names the output to compare.

| Operation | Expected frame | Observation |
| --- | --- | --- |
| Open | `initial.frame` | Before the first clock |
| `boot.events` | `boot.frame` | Clock 100, post 1 unchecked |
| `like.events` | `like.frame` | Clock 110, move/down/up on `^21#1`, checked with one PUT of `1` |
| Read again | `again.frame` | Identical, no second delivery |
| `refused.events` | `refused.frame` | Clock 120, HTTP 429 for request 0, unchecked with the refusal message |
| Close and reopen | `restart.frame` | Identical to initial |

The test answers the PUT locally. No network request runs. The trace covers the
synchronous boundary. Swift's `Engine` owns batching, wake timers, publication and
asynchronous stop. See [Engine lifetime](host.md#engine-lifetime) for failure, restart
and shutdown. Closing a session has no effect on external work in flight.

## Link and start

For a Swift package, build one archive per executable as described in [package.md](package.md).
Supply `cairn_exports` as in [fixture_app.h](../test/embed/fixture_app.h).
Its initializer is the app module's `runtime_initialize_<package>_<Module>`.
The full initializer can reach compile-time imports absent from the archive.
The other three adapters forward to the [app ABI](runtime.md#the-app-abi).
Only the executable names these exports. Swift can still supply its existing
`LeanApp` closures, including the trusted fuzzer's different symbol names.

Call `cairn_session_open` with `CAIRN_SESSION_ABI` (1), the table, panic policy,
width, height, scale in percent and an output pointer. The session ABI is separate
from the app ABI and [wire versions](frame.md). A mismatch returns `CAIRN_WRONG_ABI`
before interpreting the table. On success the caller owns the handle. On failure
the output is null. The session copies the table and borrows its context through
close. The adapters must obey Lean 4.35.0's consuming calling convention.

- **One app module per process.** The first open initializes the runtime, sets the
  process panic policy, calls `initialize_cairn_Cairn_Abi(1)` before the app initializer
  and marks the end of initialization. Debug Swift and these tests request exit on
  panic. Later opens reuse the first policy and require the same initializer pointer,
  even after close. A different pointer returns `CAIRN_WRONG_MODULE`. A module
  initialization error permanently fails startup with `CAIRN_INIT_FAILED`.
- **One thread per handle.** Open, step, read and close on the same OS thread with
  a 64 MiB stack. C serializes startup and registers later threads. The last close
  on a thread balances its registration. A direct `LeanRuntime.enter` also holds a
  registration until `cairn_lean_thread_end`. Let C manage initialization throughout
  the process. Do not call Lean's runtime initializer separately.
- **No reentry.** Keep calls serialized through close. Never call into the embedding
  API from initialization, the adapters, metrics or a frame reader. Calls on a live
  handle from the wrong thread return `CAIRN_WRONG_THREAD`. Recursive step, read or
  close during a step or read returns `CAIRN_BUSY`.

## Direct Swift callers

If you use `LeanCore` directly, close the session on the OS thread that started it.
For example, put `defer { core.close() }` immediately after `core.start(...)` in the
synchronous function that runs the session. Wait for close to finish before releasing
the last Swift reference on another thread. Releasing a **live** core elsewhere
violates the owner-thread precondition and traps even in release builds.

`close()` is safe to repeat, including after a frame error. It clears the session
and any stored error. Until you call `start` again, `step` does nothing and `frame()`
throws `CodecError.noState`. A new start creates a fresh session.

`LeanCore` reports a failed open or step on the next `frame()` as
`SessionFailure.open(status)` or `.step(status)`. Even `CAIRN_BAD_EVENTS`, which C allows
a caller to correct, ends delivery through this adapter. A failed frame read throws
`.frame` or, on the rejecting read, the decoder's specific error. Further steps do
nothing and reads keep failing until close or a fresh start. When Engine owns the
core, leave all of these calls to its Lean thread, including close.

## Buffers and errors

1. Read the initial frame before stepping the first clock. The first clock runs
   the app's initial effects. The session adds no events of its own.
2. `cairn_session_step` borrows one contiguous CAEV v2 batch until return. C checks
   the header, zero flags and space for the count. `CAIRN_BAD_EVENTS` leaves the
   state unchanged. C copies accepted bytes into a Lean ByteArray and transfers
   both arguments to the app. Success means the app ran. As before, Lean alone
   decodes the records. A malformed body becomes an empty batch, which can
   replace prior effects. Use a tested encoder.
3. `cairn_session_frame` keeps the state and lends the returned ByteArray's bytes
   to the reader only until it returns. Decode in place or copy to keep them.
   C requires at least 44 bytes and [CAFR](frame.md#frame) v13 with zero flags or
   v14 with a valid close decision. It pins the version at the first read. The reader
   must validate the body and return false on failure. Hosts that cannot enforce
   [guarded close](host.md#opting-into-guarded-close) must reject v14. A successful
   read alone grants no permission to close. An invalid header,
   missing frame or rejected read returns `CAIRN_BAD_FRAME` and faults the session.
   Stop processing and close it. No later step or read can succeed on that handle.
4. Deliver effects and subscription commands **once per transition**. Repeated reads
   include the same effects. The next step replaces them. A repaint can use the
   previous decoded frame.
5. `cairn_session_close` releases the state and consumes the handle on success.
   Open a fresh session to restart. Never reuse or race a closed handle.

Null arguments and overflowing array allocations return `CAIRN_INVALID`.
`CAIRN_NO_MEMORY` covers session allocation. Null state results return
`CAIRN_APP_FAILED` and require closing any live handle. These checks assume
valid pointers and correctly typed exports. They cannot recover from Lean
allocation failures, runtime panics or a violated ownership contract.

## Text is a separate channel

`TextMetrics.host` calls [text_host.c](../lean/c/text_host.c) synchronously during
layout. Supply a strong `cairn_text_metrics` symbol at link time using the
[metrics ABI](render.md#abi). Keep its answers deterministic for the
process. The Apple host uses Core Text. The two trace binaries instead return
ascent 12, descent 4 and advance 7 per Unicode scalar for every font. Both check
that the callback ran. An absent provider or wrong offset count selects Lean's
monospace fallback. Neither synthetic configuration establishes agreement with
Core Text or painted pixels. See [trusted.md](trusted.md#boundary).
