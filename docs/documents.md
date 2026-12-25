# Document sessions

One linked Lean application can run in many independent sessions. Use the
document profile at **both** ends. Each incarnation has one ordinary runtime
state, one document World, one owning Lean thread and one fresh nonzero
session number. Use the same module and panic policy throughout the process.
See [embedding](embedding.md) for ownership and thread registration.

The profile supplies the contract and synchronous endpoints. The application
defines its document format and policies. A window coordinator owns presentation,
file adapters and the final decision to let AppKit finish a close or Quit.

## Lean entry points

Import `Cairn`. Supply `app : App Model`, `cfg : Runtime.Config` and
`profile : Document.Profile Model`. The C exports retain their original types.

```lean
@[export cairn_app_init]
def appInit (w h scale : UInt32) :=
  Runtime.initDocument app cfg w h scale

@[export cairn_app_step]
def appStep (s : Document.Session Model) (events : ByteArray) :=
  Runtime.stepDocumentBytes app cfg profile s events

@[export cairn_app_frame]
def appFrame (s : Document.Session Model) :=
  Runtime.documentFrameBytes profile s
```

The [single-line example](../lean/Cairn/DocumentTest.lean) uses
`Claims.Machine.toApp`, a field and real menu moves. See
[Types](../lean/Cairn/Document/Types.lean) for the full vocabulary.

- `receive : S → Message → S × List Effect` handles initialization, close,
  revoke, replies and cleanup. Normal effects go through Runtime.World,
  subscriptions are diffed and layout, focus and drag capture are repaired.
- `present : S → Status` gives title, edited, optional accepted binding and
  the ordered outbox. Append requests with strictly increasing positive ids.
  Retain each command and its captured revision and bytes until its matching
  terminal delivery. A second action or an edit in the same batch must preserve
  earlier entries. Remove withdrawn panel intents on replacement or revoke.
  Keep issued file jobs. The document World publishes only fresh ids in order,
  stores the corresponding keys and consumes each valid response once.
  Order is a precondition. With ids `[2, 1]`, World issues 2, then skips 1
  as old. It cannot distinguish that mistake from repetition of an old entry.
  Keep one increasing sequence across all commands, including panel requests.
- `decideClose : S → Attempt → CloseDecision` computes the current vote. It and
  `present` see the same state as the renderer, after both appearance passes.
  A vote exists only for World's current attempt. Tie any consent to the
  revision and draft the user saw. A successful write for an earlier revision
  leaves later edits dirty. Discard for one close must not mark a document saved.

Use `NativeToolbar(…, queuedShortcuts: true)`. Send the bar-addressed key
intent in the same queue as Return, menu clicks and document events. The
runtime resolves each key using the menu at that step. Confirmed selections
retain their exact control refs. For custom routing use
`Runtime.runDocumentBytes app cfg profile run s events` with an ordinary
`Runtime.Handler Model`, normally delegating to `Runtime.step app cfg`.
The handler receives resolved selections, ordinary window input, clocks and
both final frame events. Held motion and unpressed hover retain their distinct
v2 spellings, including in surface wrappers.

## Swift endpoint

Import `CairnFrame` and `CairnHost`. Construct the usual `LeanApp` with the app's
runtime initializer and three exports. `DocumentSession` uses those exports and
selects the document codec independently of the legacy codec field.

```swift
let limits = DocumentLimits(file: 524288, recovery: 528384)
let session = DocumentSession(app: app, id: incarnation, limits: limits)
defer { session.close() }
let first = try session.start(size: size, scalePercent: scale,
                              bootstrap: .new("Untitled"), clock: now)
publish(first)
let next = try session.step([.input(.clock(later)), .close(attempt)])
publish(next)
```

Run the whole lifetime on the owning thread with a 64 MiB stack. Start once.
The first batch begins with one bootstrap and the real clock. Bootstrap timers
use that time. The clock runs normal initialization, including init effects.
Publish the resulting frame with all its effects, subscriptions and requests.
There is no unseeded frame. Each successful step publishes one more result.
C frame reads are pure and repeat the same bytes. Execute work **once per
step**, even if rendering skips intermediate frames. Never reuse a prior vote
or silently fall back to the legacy path on error.

Capture each `DocumentRequest.key` with its originating session. Use
`request.reply(outcome)` or `.reply(key, outcome)`. A key includes session,
id, operation, and any prior lease or attempt. Capture the origin before opening
a picker. Changing the key window must never retarget a reply. Every New or
Open success refers to a separately bootstrapped child session. Allocate
distinct ids even for repeated activations. When no window exists the
coordinator can bootstrap directly. Keep live origins until terminal delivery.

| Request | Successful outcome | Additional outcomes |
| --- | --- | --- |
| new, open | spawned(child session) | Open can be cancelled |
| destination(current?, attempt?, suggestion) | staged(name, observation) | cancelled |
| confirm(attempt, name) | choice(save) or choice(discard) | cancelled |
| reread(lease) | observed(observation) | |
| accept, recheck, write, promote | advanced(new lease) | |
| release | released | |

All operations may return `failed`. Cancel is a normal terminal response.
An absent observation has a valid lease and nil bytes. Empty bytes describe
an existing empty file. The app validates an open observation before requesting
acceptance. Recovery carries only a display hint and bounded untrusted bytes.
Validate them into a dirty untitled model. Restore no pending work, binding,
owner, authority or close attempt.

## File adapter and limits

Use [LocalDocumentFiles.shared](local-document-files.md). Call
`begin(maxBytes: limits.file)` once per owner. Keep URLs, Owner and Lease
values entirely in the adapter. Resolve each request against its exact
session-local reference. Serialize operations and receipts per session on a
background queue. **Assign a fresh increasing generation and enqueue that
receipt in the same serial order**, including successful stages for withdrawn
pickers. Worker completion order alone is insufficient. If receipt 12 arrives
before 11, World rejects 11 and leaves its operation pending. Do not reorder,
drop or renumber a receipt. Unknown, duplicate, mismatched and older replies
cannot confer authority. Never wrap or reuse any counter.

1. Observe for Open. Stage the native Save As selection with the specified
   current lease or nil. Staging freezes the old reservation. A destination
   owned by the same owner returns owned(self) and cannot turn into Save.
2. Replace the referenced lease on each successful generation change.
   A stage adds a separate candidate. Retain the prior token on error.
   A refused or failed reread freezes writes. Recheck compares the previous
   accepted bytes or absence. Lean keeps those exact bytes independently.
3. Only the matching write receipt can authorize promotion, and only promotion
   success replaces the accepted binding with a candidate. The frame's binding
   is a notification for native presentation. It grants no new authority.
   Release only an exact live reservation. An uncertain commit blocks retry.
   Map owned(owner) to the owner's session number and preserve every other
   failure, including signed I/O codes (`unsafe` is `unsafeFile` in Lean).
   If the initial accept fails, the observation can still hold a reservation.
   The example keeps the draft dirty and untitled, requests release of that
   exact lease and waits for success before offering another destination.
   A failed release blocks further saves until teardown.
4. On teardown stop admission, drain outstanding work, deliver terminal results,
   end the owner off the main thread and retire the table.

Set independent byte limits for files and recovery. The example uses the
workbook's 524,288-byte file limit and an illustrative extra 4 KiB for recovery
framing. Choose the recovery limit from the app's format. Bound reads before
allocation. An oversized open or stage must fail as tooLarge, without an
observation or permission to overwrite. The Swift encoder throws for oversize
bootstrap or observation bytes before stepping. Report a failed child open to
its requester and keep the existing document intact. For oversized output
within the envelope, the reader removes that write from `requests` and supplies
a correlated `.failed(.tooLarge)` in `refusals`. **Enqueue each refusal once**
on the originating stream, alongside the other completions. Never run such a
write. Validate the app's encoded size in Lean before requesting it too.

The transport ceiling is 16 MiB per envelope and 4,096 events or requests.
Oversized input is refused before stepping. **Oversized output is fatal to
the session.** Lean has already transitioned when the reader faults. There
is no rollback, access to that draft or opportunity to return a typed refusal
at that point. Never infer consent from a failed step.

Bound all projected data in Lean before committing changes. Include repeated
text in drawing, accessibility and text input, command payloads, ordinary
effects, subscriptions, titles and other metadata. Budget for the aggregate
over a batch as well as the largest individual edit. The single-line example
limits text to 524,288 UTF-8 bytes and display names to 4,096 bytes. It checks
both incoming edits and the resulting field. Refusal preserves text, history,
revision and queued work, invalidates previous consent and shows “Edit too
large”. The adapter's separate per-file refusal still applies when the host
selects a smaller limit.

## Close coordination

Allocate monotonically increasing attempt ids across both scopes in a session.
Send `.close` for a native request and `.revoke` to withdraw that exact id and
scope. Replacement invalidates earlier consent. Dismiss superseded panels and
return exactly one terminal outcome. A cancelled panel must never later stage
a destination. If staging already succeeded, deliver its success instead.
World delivers a late successful stage for a withdrawn attempt solely as
`.abandoned lease`. Lean requests release of that exact candidate. Late
confirmation choices cannot authorize a save or discard. A write already
issued remains a file operation and its terminal result must still reach Lean.

File commands carry no close consent. The application must withdraw a
close-only write that is **still unissued** if a revoke or replacement follows
the Save answer in the very same batch. The example copies `s.world.issued`
into its model at batch entry. Its `withdraw` removes an unpublished close
write or accept and releases any candidate. An id at or below the previous
publication boundary stays pending until delivery. Promotion for a successful
write can still finish, with no authority to close on an obsolete attempt.

The coordinator drains ordered input and requires a fresh vote for the
current attempt from every participating session before committing Quit.
Wait keeps the attempt open. Decline cancels it and revokes consent in the
others. Recheck if input or membership changed before committing. A window
vote cannot satisfy application Quit. `DocumentFrame.requestsQuit` turns a
bare quit effect into a request to start coordination. The embedded Swift
frame passed to normal effect handling has that effect removed.

## Bytes and evidence

Use `cairn_document_session_open(abi, exports, panic, w, h, scale, incarnation, out)`
and the ordinary step, frame and close functions. ABI 1 stays unchanged.
The C session pins the mode and incarnation. It rejects a bad input header
before calling Lean. A malformed body poisons the Lean session and the next
frame read faults. The synchronous reader must validate the entire frame.

Both headers are four ASCII bytes, little-endian u16 version 1, u16 zero
flags and a nonzero u64 incarnation. Tokens are u64. Tags, scope, options and
booleans occupy one byte. Strings and blobs use a u32 byte length. See the
[codec](../lean/Cairn/Document/Wire.lean) for each field and tag.

- CADE carries a u32 count followed by ordered records. Tags 0 through 4
  select one canonical [CAEV v2 record](frame.md), bootstrap, close, revoke
  or keyed reply. Internal cleanup has no input tag.
- CADF carries title, edited, optional binding, optional attempt and vote,
  a u32 count and requests, then exactly one complete CAFR v13 frame.
  Guarded v14 remains a separate mode.

[Proofs](../lean/Cairn/Document/Proofs.lean) cover representable records,
optimized output and the final-state projection. `make document-check`
runs the [linked replay](../test/document/main.swift) and archive check.
See [trusted assumptions](trusted.md) for the limits of that evidence.
