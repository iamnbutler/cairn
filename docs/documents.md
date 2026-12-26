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

## Native document windows

For a Mac document app, link the exports above and pass the same `LeanApp`
to every incarnation through one configuration. In a main-actor entry point
with `app` and the optional `toolbar` supplied by the executable, use

```swift
import CairnFrame
import CairnHost
import UniformTypeIdentifiers

CairnDocumentApp.main(.init(
    title: "Editor", size: Size(w: 880, h: 600), app: app,
    limits: DocumentLimits(file: 524288, recovery: 528384),
    toolbar: toolbar, contentType: UTType(filenameExtension: "txt"),
    untitled: "Untitled"))
```

Omit `toolbar` for an ordinary window and `contentType` for unrestricted
panels. An optional `savePanelMessage` supplies guidance in
NSSavePanel only. It defaults to nil and has no effect on Open, destination
authorization or the presentation adapter. The app owns type registration. Keep using `CairnApp.main` for
a single window or a tray app. Its codec, flags, capture and debug socket
continue to use the original session path.

Each window owns a fresh Engine, DocumentSession, World, image store,
renderer, view, accessibility mirror, input context, toolbar and sizer.
Publish exactly one window and at most one menu bar per frame. Use File,
Edit and View submenus with Lean-authored shortcuts and enabled flags.
Use the usual toolbar configuration, including its initial display mode
and stable customization identifier. The document host queues shortcuts
automatically, even without a toolbar. The main document owns the installed
menu while a sheet may be key. A retained command from an earlier owner
is inert, even on returning to that document. Stock Edit actions use
the responder chain. View keeps the current window's toolbar commands.

The coordinator starts a blank document unless there are launch URLs or restored windows.
The installed menu keeps a single ⌘W command. It belongs to File when present
and Window otherwise, including a stopped owner. A retained item cannot close
a later selection, even when switching back to the same window. With no
documents left, New, Open and recent items remain available.
A New or Open issued by Lean gets its terminal result on the **originating**
session. Duplicate opens wait for validation. A live owner is brought
forward and yields `failed(.owned(id))` to subsequent callers. An owner whose session has stopped yields `failed(.stopped)`. Close that window before retrying. A rejected
open sends its failure to each caller and shows at most one native alert
for the group. An ownership conflict with a retiring session defers only
that Open. Once the original owner finishes cleanup, the host retries the
observation once, using the requested URL and checking current bytes and
ownership again. The app must present any errors from
its own requests. The host reports failures from Finder or Open Recent.

### Installing a file

Open observes a local file off Main. Absence fails with the I/O code for
a missing file. An existing file, including an empty one, starts a hidden
session. Lean must eventually decide its bootstrap observation.

- Validate the bytes, request `accept` of that lease, then publish the
  **returned** generation as the binding. Only then does the host install
  the window, report `spawned` and add the observed URL to recents.
- Reject invalid bytes by requesting `release` of the exact observation.
  Use the current generation if reread, accept or recheck has rotated it.
  Release before installation rejects Open. The hidden session receives
  the receipt before retirement and the origin receives `failed(.unaccepted)`.
  To distinguish unsupported versions or decoded content over the app limit,
  use `releaseUnsupported` or `releaseOversize`. Only a successful release of
  the exact hidden opening reservation reports `unsupported` or `tooLarge`
  to the caller. A failed release reports the actual failure instead.
  A failed initial accept still needs cleanup. Do not offer interactive
  editing in a hidden session.
- During deferred validation the session is a pending participant. It
  cannot consent to Quit or initiate it from a hidden frame. A profile that never accepts or releases can
  leave the open pending indefinitely. A filename or title alone never
  installs an open. Arrange validation without a native panel in that child.

New and recovered documents start unbound. Save As stages a separate lease
and retains the old window identity. Only a successful promotion followed by
the matching binding changes the represented URL or adds the new recent item.
All URLs come from the file adapter. Ordinary path-based file requests are
denied in document mode. Private recovery requires explicit opt-in and
a user choice for each restored window.

### Private recovery

`CairnDocumentApp.Config.recovery` defaults to nil. See
[Worksheet](../test/sheet/Sources/Sheet/Recovery.swift) for the opt-in adapter.
The document wire and C export table stay unchanged. Supply a trusted local
directory URL, two owned-argument exports, a Main-actor choice and issue
presentation. Offscreen callers must inject a temporary folder and test
presenters. Call the launch delegate to run startup review.

1. The [store](../host/Sources/CairnHost/DocumentRecovery.swift) creates
   or opens a private directory in an existing trusted parent. It requires
   a local APFS volume, owner-only mode 0700, no extended ACL and an
   exclusive advisory lock for the process lifetime. A second instance
   without the lock can still edit and save ordinary documents. It cannot
   participate in recovery. Repair any startup problem and relaunch to
   acquire the store. The host validates literal path components, rejects
   symlink traversal and scans through the locked directory descriptor.
   Do not share the store with another writer.
2. A registered Lean thread with a 64 MiB stack checks candidates one
   at a time. `inspect` consumes a bounded byte array and returns a UTF-8
   summary or empty on rejection. A choice holds the UUID, exact bytes and
   open inode. Recheck before Restore and Discard. Keep leaves the item
   alone. Restore supplies a fresh unbound bootstrap with the same slot.
   An initial recovered frame must be edited, unbound and request-free.
   A rejected open, start failure, fault or ordinary teardown cannot retire
   the item.
3. After each step, the owner calls `project` with a retained state and a
   strictly increasing UInt64 within that incarnation. It copies the result
   and releases it there. Empty means skip, one zero byte clears the slot,
   one nonzero byte reports an error and a longer payload replaces the
   checkpoint. The app must skip its first restored step. Each slot rejects
   older serials even after failure or removal. Across launches the pinned
   file and bytes identify the generation. A serial alone is insufficient.
4. File work runs outside admission locks and off Main. The owner finishes
   its attempt before frame publication. There is no timer or separate queue
   of delayed writes. A blocked disk can stall the window. Input still in
   AppKit, queued batches and an in-progress step can all be lost. There is
   no fixed time bound. A failed projection or write sets a window subtitle.
   The next relevant edit attempts a new projection. Idle frames do not
   retry. After a committed close, the coordinator waits for owner shutdown
   and slot retirement before finishing normal termination.

Each slot is one UUID-named `.recovery` file. [LocalDocumentPath](local-document-files.md)
checks ownership, regular file, link count, pinned parent, byte limit and
exact prior bytes. Recovery additionally requires mode 0600 and no extended
ACL. Replacement writes a private sibling, fsyncs the file, renames and
rechecks. A post-rename failure can leave the new generation installed.
Retain its pin and reread before another mutation. Cleanup checks the same
identity and bytes before unlink. No temporary name is eligible for restore.
An abrupt exit can strand a private scratch directory and its contents.
Startup leaves those directories and unrecognized names untouched.
There is no purge by age, global quota, directory fsync or guarantee against
power loss. Writers bypassing the advisory lock can race a final comparison
and rename or unlink. Checksums detect accidental damage and provide no
authentication.

A save and checkpoint are separate installations. A lost receipt may leave
both the saved file and a recovery copy. There is no automatic comparison
against a remembered path, retry of a missing reply or replay of a write.
An outstanding operation can block close until its reply. An interrupted
cleanup can leave extra copies even after a save or explicit discard. The
safe fallback is another independent review on startup.

### Offscreen integration

The [child test](../test/document/Windows.swift) uses the same coordinator.
In a dedicated executable with no live fallback, initialize NSApplication
with prohibited activation and use `@_spi(Testing) import CairnHost`.
Create `DocumentCoordinator(offscreen: config, presentation: doubles)` and
assign it as the application delegate. Implement `DocumentPresentation`
with private recents and callbacks. Its picker receives nil for Open and
a name for Save As. Return a dismissal closure from each sheet method.
Drive `newDocument()`, `open(_:)` or `recover(_:bytes:)`, and pump Main
with a deadline. A member of `documents` can still be starting. Wait for
its window before interacting, use `settled` after completing pending
callbacks, and observe `committed` separately from a frame vote. Drive
`quit()` through `finished` to release the private board and file owners.
The coordinator uses real local file I/O, so supply only disposable URLs.
Offscreen mode disables toolbar persistence, presentation, live devices
and ordinary request handlers.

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
| release, releaseUnsupported, releaseOversize | released | |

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

Copy and Cut can expand beyond the selection's input size. The Swift
encoder admits at most one such writer per batch, counting both plain and
surface-wrapped events. Native clipboard reservations already split ordered
input. The document engine also retries shorter prefixes on this preflight
refusal, preserving order and every effect.

Direct callers must split **before** `DocumentSession.step`. Count writers
or preflight separately with public `encodeDocumentEvents` using the
same incarnation, events and limits. Only that separate encoder's
`DocumentCodecError.envelope` guarantees the batch has not run. Catching
`.envelope` from `step` alone is never sufficient to retry. The frame decoder
can throw exactly the same error for a large frame or request count after
Lean has already executed the batch. Treat post-step failures as terminal.
Raw ABI clients must enforce the same writer limit themselves.

Bound all projected data in Lean before committing changes. Include repeated
text in drawing, accessibility and text input, command payloads, ordinary
effects, subscriptions, titles and other metadata. Budget for the aggregate
over a batch as well as the largest individual edit. The single-line example
limits text to 524,288 UTF-8 bytes and display names to 4,096 bytes. It checks
both incoming edits and the resulting field. Refusal preserves text, history,
revision and queued work, invalidates previous consent and shows “Edit too
large”. For explicit replacements the sample runs the routed caret
moves and the final edit together. If the edit fails, it restores the prior
field, mark and history before layout. The adapter's separate per-file refusal still applies when the host
selects a smaller limit.

## Close coordination

Allocate monotonically increasing attempt ids across both scopes in a session.
Send `.close` for a native request and `.revoke` to withdraw that exact id and
scope. Replacement invalidates earlier consent. Dismiss superseded panels and
return exactly one terminal outcome. A cancelled panel must never later stage
a destination. If staging already succeeded, deliver its success instead.
Check the exact live outbox key again in the app. Within a batch an edit
can withdraw an old picker before the host sees the vote change. World can
still admit its keyed reply. A detached stage owes release of just that
lease, and other detached outcomes must leave any newer save intact.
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

In the native host, a new attempt replaces the previous one. A window
close covers one incarnation. Quit snapshots all installed documents and
withdraws provisional consent on membership changes. Main verifies the
exact set and the absence of pending panel, child and file work. It then
takes the engine admission locks in identity order. Each vote must refer
to that attempt, incarnation and publication, through its barrier and
every admitted input. A due wake, in-flight clock, restart or stale vote
prevents the seal. A newer publication, including one triggered by a wake
or queued input, rechecks the attempt with fresh votes. No polling is needed.
A hover can leave the verdict unchanged. An intervening draft must invalidate
obsolete consent in Lean. No engine is stopped until all pass. The host drains
published UI effects once, closes the windows, waits asynchronously for
owner cleanup and reissues termination. A terminal fault cancels the
attempt. Quit during startup, Open or a stopped session gives a single
dismissible notice, independent of any pending close sheet. Close the
stopped window explicitly before retrying Quit.

The owner splits input at 4,095 events plus the clock and subdivides
further on a byte preflight failure. A single unrepresentable native
input is refused with feedback and revokes a pending attempt. For an
oversized ordinary World reply the request has already run. The owner
delivers one `failed invalid` to the same id in its queue position.
A malformed output after a step is terminal.
The file service reserves 4 KiB below
the envelope ceiling for local names and protocol overhead.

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

The additive v1 failure codes are 9 (unsupported version) and 10 (stopped
owner). File operations 10 and 11 release an unsupported or oversized
observation respectively. Each has its own exact operation and lease key
and expects the ordinary `released` receipt. Existing tags and layouts are
unchanged. There is no feature negotiation. Build both endpoints together.
Older decoders reject the new codes as unknown and cannot use that session.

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
