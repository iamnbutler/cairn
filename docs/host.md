# The host

`host/Sources/CairnHost` is the AppKit side of Cairn. Lean owns state, view, layout, hit testing
and focus. The host owns the window. It turns input into events for Lean and runs the effects
Lean returns. It answers the OS (accessibility, text input) from the last frame. It never blocks
on Lean. Everything it assumes is listed in [trusted.md](trusted.md).

## Running

```
make fixture                   # the Swift fixture app (CairnFixture): a text field, a checkbox, a list
make test                      # host unit tests (swift test)
make selftest                  # test/fixture driven headlessly through the real threads and AX mirror
cd test/fixture && cairn build && swift run Fixture   # Cairn's fixture app in a window
```

The example apps are in iamnbutler/cairn_examples (`swift run CairnTodo` there).

Every app accepts these flags:
- `--stats`: prints latency percentiles every 2 s and at quit.
- `--latency N`: feeds N synthetic pointer events through the view's input mapping, prints the
  numbers and quits.

`CAIRN_LOG_EVENTS=1` logs every event batch sent to the app.

`CAIRN_DEBUG_SOCKET=1` (or `--debug-socket [path]`) opens the debug socket, which lets a tool
drive this one app through its view and read back its frame, AX tree and pixels. Under the
socket the app runs as an accessory app, is never activated, ignores the real mouse, records its
effects (clipboard writes go to a private pasteboard) and draws through `DebugRenderer`. See
[conformance.md](conformance.md).

One executable per app, linking one app library. An app describes itself as a `LeanApp` and
calls `CairnApp.main`. Every app is on the v1 ABI; the fixture (test/fixture/Sources/Fixture):

```swift
let fixture = LeanApp(
    module: runtime_initialize_fixture_Fixture_Abi,
    initialize: { w, h, scale in cairn_app_init(w, h, scale) },
    step: { cairn_app_step($0, $1) },
    frame: { cairn_app_frame($0) },
    codec: FrameV1Codec())
CairnApp.main(CairnApp.Config(title: "Fixture", size: size) { LeanCore(fixture) })
```

Every v1 app exports the same three symbols (`cairn_app_init/step/frame`), so an app is its own
package, and `cairn build` links its Lean into one archive (`.cairn/lib/lib<name>.a`; docs/cli.md)
that its executable target links. The shared `libcairn_lean.a` holds the `Cairn` library (the linked
closure, no proofs; docs/packages-and-std.md), `Init` and the runtime and no app; `make lean` checks
with `nm` that it defines no `cairn_app_*`. The module initializer is the module system's
`runtime_initialize_<package>_<Module>`, which never calls into the claim commands. An app that
keeps its exports in their own module (`Fixture.Abi`) starts that module:
`runtime_initialize_fixture_Fixture_Abi`.

`Fixture --selftest` drives the real engine and view headlessly (AX focus, `insertText`, Enter,
AXPress, Tab, a timer, a pixel probe), and `Fixture --close-test` closes the real window with work
in flight; both are part of `make check` (`make selftest`). `Fixture --bench` is `cairn bench`
(`make bench`). Binary sizes are `bench/size.md` (`make size`). Each example's self test runs in
cairn_examples' `make check`.

`AppCore` provides `start(size:scalePercent:)`, `step([Event])`, `frame() throws -> Frame`
and `close()`. The default close does nothing.
`LeanCore` implements it over a `LeanApp`. `CairnFixture` implements it in Swift, as a test
double for checking IME and accessibility by hand before a Lean app has a text field. It is not
product code.

## Native command toolbar

A window app can opt in with `CairnApp.Config.toolbar`. The default is `nil`.
Define the commands in one [Lean menu bar](surfaces.md#the-apps-menus), giving
it a place distinct from the window. In the executable, list the menu refs to
show in the titlebar. For example, the following app has a Save command at `^7`.

```swift
let toolbar = NativeToolbar(identifier: "Editor.Commands", items: [
    .flexibleSpace,
    .command(ControlRef(claim: 7), symbol: "square.and.arrow.down", priority: .high)
], queuedShortcuts: true)
CairnApp.main(CairnApp.Config(title: "Editor", size: size, toolbar: toolbar) { LeanCore(app) })
```

The example opts into ordered shortcuts. Pair `queuedShortcuts: true` with this
Lean call in `cairn_app_step` and use the same call in replays.

```lean
Runtime.stepBytesWithMenuKeys app cfg Frame.boundary s events
```

When earlier input is still pending, a visible menu command's Command or Control
shortcut in the document view sends `surface(barPlace, key)`. This includes a
shortcut disabled on the previous frame, such as Save immediately after Return.
Lean resolves the key against the menu after processing the preceding input.
It must match exactly one enabled command with a unique ref. Keep a disabled
record present if the shortcut may become available on the next input.
Hidden commands have no shortcut here. The main menu handles settled keys,
other responders and unrelated equivalents as usual. A click, including an
accessibility press, always names the displayed ref. The defaults are
`queuedShortcuts: false` and `Runtime.stepBytes`. See [runtime](runtime.md)
for the batch semantics.

By default, toolbar slots look up exact refs. A layout can give a primary ref a
`slotKeyMasks` entry. For that slot alone, lookup compares the claim and masked
key of the primary or its alternatives. Zero or multiple matches hide and disable
the slot. The button, accessibility identifier, overflow and event still use the
complete menu ref. Lean must check that ref against the current menu at delivery.

Use a stable identifier unique to the layout. AppKit shares layouts by identifier.
Use `.space` and `.flexibleSpace` to separate groups. Each command takes an
SF Symbol name and an optional AppKit visibility priority for overflow.
The window keeps the title of its first Lean window record and the existing
content size. AppKit owns the unified toolbar, its dimensions, customization,
overflow and display mode. `NativeToolbar.initialDisplayMode` defaults to
`.iconAndLabel`. It's set once, before AppKit restores the toolbar and before
the window attaches it. Live windows autosave customization. Detached
windows use a fresh identifier with autosave disabled.
For toolbar windows the factory uses a private `NSWindow` subclass. A View menu
toggle preserves content size and the top edge using AppKit's frame conversions.
This avoids accumulating the titlebar height when the minimum size kicks in.
The correction leaves zoom, full screen, live resize and screen constraints to
AppKit. The delegate, minimum size and close handling are unchanged.

The first ref identifies a customization slot. List mutually exclusive replacement
refs in `alternatives` when a single slot can act on different controls. The first
matching menu record in menu order supplies the current ref, label, tooltip,
accessibility name, enabled flag and checkmark. Omit the record to hide the item.
Keep it present but disabled when the command should remain discoverable.
Frame updates leave the user's order and removed items alone. Commands also work
from the menus with the toolbar hidden.

Use `Config.makeWindow(view:surfaces:first:)` with a detached `SurfaceHost` to
exercise the same construction path in tools. Keep the host alive, forward frames
from `HostView.onApply` to `SurfaceHost.apply`, and shut the view down when done.
The factory leaves the window offscreen. To test installed menus, set a prohibited
activation policy, install `CairnApp.menu(title:)` as `NSApp.mainMenu` before
the first sync, use a live host with only a window and menu bar, and pass
`persistToolbar: false` to the factory to isolate the toolbar layout. See the
[worksheet replay](../test/sheet/Sources/Sheet/ToolbarCheck.swift) and
[host tests](../host/Tests/CairnHostTests/NativeToolbarTests.swift).

## Threads

```
main thread     AppKit events → Event → Engine.send (enqueue, returns seq); never calls Lean
                answers NSTextInputClient from the text shadow, AX from the mirror
                applies each new frame: effects, cursor, text shadow, AX mirror
Lean thread     owns the AppCore; drains the whole queue → step → frame → decode → publish
render thread   CADisplayLink (NSView.displayLink) on its own run loop; paints the latest frame
```

- **Engine.** `send` gives every event a sequence number. When the Lean thread drains the queue,
  consecutive bare hover moves coalesce to the latest one. Moves between primary down
  and up stay in order so Lean sees a drag that travels out and back in one batch.
  Bare input and input addressed to the frame's window share this button state.
  With no primary hold a bare `pointerHover` becomes the legacy `pointerMove`. A hover
  ending a hold is always delivered separately, even just before a new press. Window
  focus loss and engine restart also clear the hold. Each scroll keeps its point and
  deltas in queue order. Lean chooses the target and clamps its offset for each event.
  The Lean thread publishes one frame per batch. It can fall behind when retained
  samples arrive faster than it can step them ([measurement](../bench/drag.md)).
  Each publish is
  a `Published{frame, version, throughSeq, inputTime}`. Other threads read the latest one under
  a lock. Only explicit waits block on Lean. The app waits for the first frame at launch.
- **Main thread.** A `MainHop` coalesces Lean→main notifications into one hop. The hop runs
  `applyLatestFrame()`, which does four things in order:
  1. runs the effects (`setClipboard` → NSPasteboard, `beep` → NSSound.beep);
  2. sets the cursor;
  3. reconciles the text shadow;
  4. updates the AX mirror.
- **Lean runtime.** `LeanCore.start` opens a [C session](embedding.md) on the Lean thread.
  A restart closes it before opening a new one. Direct callers must call
  [`LeanCore.close()`](embedding.md#direct-swift-callers) on that thread before the last
  reference can be released elsewhere. Otherwise `deinit` closes the live session and
  requires the same thread. C initializes the runtime and modules, registers threads and
  owns the live Lean references. The thread has a 64 MB stack for structural recursion.
  Debug builds set `lean_set_exit_on_panic(true)`.
- **Effects.** On publication the Lean thread queues effects for the main thread
  (`takeEffects`) and dispatches requests and subscriptions through World. A guarded live
  `quit` stays out of the queue. Repainting or rereading `latest` never repeats effects.

### Engine lifetime

An `Engine` starts once. It accepts input and restart requests before `start()` too.
A healthy `restart` opens a fresh session on the same Lean thread. Each restart separates
the events before it from those after it, even in one drain. Engine reads the retiring
batch's frame and the new initial frame before any further step. Only the final frame of
that restart batch is published and delivers effects. With the clock held and no following
input, this is the initial frame. Replies and subscription events from the retiring World
cannot enter behind the restart.

The first failed open, step or frame read ends the Engine, including during startup or a
restart. Read `engine.failure` from any thread for `SessionFailure.open(status)`,
`.step(status)` or `.frame` (including decoder rejection). A normal stop leaves it nil.
The error survives cleanup. To recover, create a **new Engine** with a fresh World and
core. The [process-wide module and initialization limits](embedding.md#link-and-start)
still apply.

- A failure stops the clock and wake timer, drops queued input, restarts and untaken
  effects, and ends publication. `latest` stays at the last good frame, or nil if none
  decoded. A view can still show the last picture. Engine chooses no error UI or retry.
- `wait(through:timeout:)` returns the latest frame covering the sequence, including
  one already published before termination. It returns nil on timeout or as soon as the
  sequence can no longer publish, even for sequence zero on failed startup. Check
  `failure` to distinguish a session fault. After failure or stop, a nonempty `send` or
  a `restart` returns `lastSeq + 1` without advancing `lastSeq`. This number can never
  succeed. An empty send still returns `lastSeq`.
- `stop()` is asynchronous, final and safe to repeat. It wakes waiters and prevents
  further publication. An in-progress core call can finish. A committed frame may
  finish delivery. The Lean thread calls `close()` even if a client keeps the core,
  then resets the World outside Engine's lock. Stopping before start opens no session.
  For tools, `waitUntilStopped(timeout:)` reports whether teardown finished. Wait
  off the Lean thread and keep callbacks free to return. A timeout cannot interrupt
  a blocked call. No cleanup is guaranteed if the process exits first.
- Reset stops subscriptions and drops old replies. It **does not cancel requests**
  already handed to the World. In particular, a file write can complete after reset
  or after `waitUntilStopped` succeeds. Effects already taken by the host can also run.

### Closing the window

An app's window is the app: closing it (the close button, ⌘W) quits it, whatever else is up (a
panel, a status item). A windowless app can request quit from its own menu. On
`willClose` the delegate, before AppKit tears the window down:

1. stops the stats timer;
2. shuts the view down (`HostView.shutDown`): stops the engine (the Lean thread finishes its
   batch, then resets the `World`, which stops the app's subscriptions and drops late request
   answers), stops the render loop and the window observers, and from then on
   `applyLatestFrame` does nothing, so a `MainHop` already queued lands on nothing, no effect
   runs and `onApply` (the other surfaces, the window's minimum size) is not called;
3. asks `NSApp` to terminate on the next turn.

The delegate owns the window, so it sets `isReleasedWhenClosed = false`. AppKit's default for a
window made in code releases it on close as well, which freed it under the delegate's strong
reference: Pairs 0.1.2 crashed in `objc_retain` when a frame hop that landed after the close
reached it through `onApply`. `make selftest` runs `Fixture --close-test`, which closes the real
window with input, a timer and frame hops in flight and checks the app quits with no frame
applied after the close.

### Opting into guarded close

By default, ordinary quit or close can exit before a file write even starts. To opt in,
change only the app's frame export. For example, for a single `DocumentSave String` state
the following policy waits for a pending write, declines when dirty and otherwise accepts.

```lean
def policy (d : DocumentSave String) : CloseDecision :=
  if d.canClose then .accept else if d.pending then .wait else .decline

@[export cairn_app_frame]
def appFrame (s : Runtime.State (DocumentSave String)) : ByteArray :=
  Runtime.guardedFrameBytes policy s
```

Use the same policy from the initial frame onward. `guardedFrameBytes` evaluates it on
`s.app`, the state that produced the frame. A step includes every event and both appearance passes
before this evaluation. The policy cannot initiate a save or discard. The app must establish
that acceptance covers every document and all work it needs to protect. See the
[save contract](trusted.md#document-saves) and the
[test app](../lean/Cairn/DocumentSave/CloseTest.lean).

Protection begins with the first guarded publication, even if the boot step is
still running. Before any frame has been published, the host cannot tell if the
app opted in. A native close that wins the input lock first tears down startup,
drops queued input and seals the engine. A late return from start or the first
frame read cannot publish, boot or run effects. This lets a user quit an app
stuck in startup. The launch wait expiring grants no permission to close.

1. AppKit asks `windowShouldClose` or `applicationShouldTerminate`. The host cancels
   the native attempt. Engine also intercepts a live `Effect.quit` in the publishing
   thread, before the UI can drain it. The first intent reserves a sequence number
   under the input lock. Duplicates join it and retain its origin.
2. The owner takes this barrier with the next batch. Even with no input it runs a step
   (clock only, or empty with a held clock). No new event or request reaches the app.
   A frame already in progress cannot cover a later barrier. Every publication covering
   it consults that frame's [decision](frame.md#frame). Waiting keeps input and replies
   flowing. Declining retires the attempt. For instance, if A finishes after edit B, the
   example declines. Saving B explicitly still requires a fresh close.
3. Only the publishing thread can commit. Under the same lock it requires a live attempt,
   acceptance, coverage through the last admitted sequence, no pending restart and no
   admitted wake. If input or a wake won, the next step evaluates the policy again.
   Commit consumes the attempt, stops admission including World callbacks and restarts,
   and disarms wakes. One main-queue completion drains any remaining published UI
   effects in order before closing the window or reissuing termination. A queued
   frame hop can take those effects first. Neither path repeats World requests.
   Cancelling first avoids blocking that queue in AppKit's `terminateLater` loop.

Stop, fault and restart invalidate pending attempts. Stop and fault discard undrained
effects. Retry an attempt made during restart. A new native attempt after a terminal
failure can exit as an unprotected fallback. A hung step or missing reply can leave the app open
indefinitely. No timeout approves a close. The debug driver records `quit` effects
and retains its explicit teardown command. Direct teardown, force quit, crash recovery
and logout are outside this contract.

### Live resize

Policy: **top-left gravity, hold the old picture.**
- `setFrameSize` sends `resize` and tells the render loop the event's seq.
- Until a frame with `throughSeq ≥ that seq` arrives, the render thread keeps presenting the
  last picture. The layer's `contentsGravity` is `.topLeft`, so the old picture stays pinned
  while the window grows or shrinks around it. The wait is at most 100 ms; after that the
  stale frame is drawn rather than freezing.
- A drawable whose size doesn't match the current viewport is dropped, and the next tick
  draws.

The main thread never waits, so a slow Lean frame cannot stall AppKit's resize loop.

The trade-off against Zed's approach: Zed sets `presentsWithTransaction` and renders
synchronously inside the resize, so content and window edge move together in the same Core
Animation transaction. That needs the main thread to block on a frame, which here would mean
blocking on Lean. Cairn accepts a brief strip of background, at most one frame or 100 ms, at
the growing edge during a fast drag. Revisit if Lean frames stay under about 4 ms: a
transaction-synchronised present that waits with a short timeout would then be affordable.

## ABI

The C session copies the encoded events. `LeanCore.frame` decodes the session's bytes
inside a synchronous read and returns an owned Swift `Frame`. A reader error faults
the session. `AppCore.start` and `step` cannot throw, so `LeanCore` reports their failures
at the next `frame`. See [Engine lifetime](#engine-lifetime) for the terminal error path.

Every app exports `cairn_app_init(w, h, scalePercent)`, `cairn_app_step(state, events :
ByteArray)` and `cairn_app_frame(state) : ByteArray` ([runtime.md](runtime.md)), with the
[frame.md](frame.md) codec: `FrameV1Codec` is `encodeEvents` and `Frame(decoding:)` from
CairnFrame. (The boundary spike's v0 exports and frame format, and `SpikeV0Codec`, are gone:
Counter moved to v1.)

### Seams waiting on other workstreams

| Seam | Now | When it lands |
|---|---|---|
| `BoundaryCodec` (E) | landed: `FrameV1Codec`, every app | |
| `FrameRenderer` (F) | `MetalRenderer`, over `CairnRender.Renderer` (landed). The layer is `bgra8Unorm` with an sRGB colour space | |
| `LeanApp` (C) | landed: `cairn_app_init/step/frame`, every app | |
| Text metrics (F) | landed. `firstRect` and `characterIndex` use `TextSystem.shared.shape`, the same line Lean measures with `cairn_text_metrics` | |

## Input

| AppKit | Event |
|---|---|
| mouseDown/rightMouseDown | `pointerHover(p)`, then `pointerDown(p, button, clicks: clickCount, mods)`. A right click's point positions the control menu. |
| mouseUp/rightMouseUp | `pointerUp(p, button, mods)` |
| mouseMoved / rightMouseDragged | `pointerHover` |
| mouseDragged | `pointerMove` |
| mouseEntered | Update hover when idle. During a hold wait for the next drag, up or hover, since entry can also occur at mouse-up. |
| mouseExited | `pointerExit` |
| scrollWheel | `scroll(p, dx, dy)` through `ScrollAccumulator` |
| keyDown with no text field | `key(named or .char(lowercased), mods)`, one per character of a multi-character event |
| keyDown in a text field | `interpretKeyEvents` → `insertText` / `setMarked` / `unmark` / selector table |
| Default Edit commands | `copy`, `cut`, `paste(String)` from NSPasteboard, `selectAll`, `undo`, `redo` |
| resize / backing scale | `resize(size)`, `scale(percent)` |
| window key / resign | `windowFocus(Bool)` |
| Shift-F10, the PC Menu key | `key(.menu, mods)` (`KeyMapping.menuKey`, before any text handling) |
| a control's menu: item chosen, menu returned | `menuSelect(window, ref)`, then `menuClose(window)` (`ControlMenuHost`) |
| the app's menu bar items, by click, settled key equivalent or native toolbar | `menuSelect(place, ref)` (`MenuBarHost`) |
| a pending menu shortcut with both sides opted in | `surface(barPlace, key)` → current `menuSelect` if enabled and unambiguous |

- **Pointer.** Positions are logical points, y down, from the view's top-left, rounded down. A
  tracking area (`mouseMoved`, `enteredAndExited`, `activeAlways`, `inVisibleRect`) delivers
  hover even when the window is not key, so hover-to-delete works.
- **Scroll sign.** Positive `dy` scrolls toward the end of the content, like a web `wheel`
  event. AppKit's deltas already include natural scrolling. Line-based devices are scaled by
  16 points per line. Fractions carry over between events, so the sum Lean sees tracks AppKit's
  sum to within one point.
- **Keys.**
  - The main menu owns Cmd-Z/⇧Z/X/C/V/A, Q, H, M and W. A keyDown whose shortcut belongs to a
    menu item is dropped (`menuOwns`), so a shortcut never arrives twice.
  - AppKit sends no keyUp for a key pressed with Cmd. The host sends no key-up events at all,
    and Lean must not wait for one.
  - In a text field, a selector without a mapping is swallowed. The exception is `noop:` with
    Cmd or Ctrl held: that is an unbound shortcut, so it goes to Lean as a char key.
- **Selector table** (`KeyMapping`):
  - `move{Left,Right,Up,Down,Backward,Forward}` map to the arrow keys, and their
    `AndModifySelection` forms add shift.
  - Word moves are option plus arrow.
  - Line and paragraph ends are `home`/`finish`; document ends are command plus `home`/`finish`.
  - The `delete*` selectors map to backspace and delete, with option or command for word or
    line deletes.
  - `insertNewline` maps to `enter`. If AppKit issues it while interpreting a
    shifted Return or keypad Enter, the host preserves Shift. Input methods
    still get the original key event and other selectors keep their mappings.
    `insertTab` and `insertBacktab` map to tab and `cancelOperation` to `escape`.
  - `selectAll:`, `copy:`, `cut:`, `undo:` and `redo:` become the edit events.
- **Clicks from accessibility.** `AXPress`, toggling a checkbox and focusing a text field all
  become clicks at the node's centre. `AXShowMenu` sends a secondary click. Both paths
  use `pointerHover` before down and after up to restore the real pointer position
  (or `pointerExit` outside). They go through Lean's hit test like any click.
  On main, the element must still belong to the mirror and match the applied
  control, role and visible geometry in a view of the same logical size.
  A view removed from its window refuses actions until reattached. Standalone
  offscreen views can serve AX. Under the engine condition the shown version
  must be current, with all accepted events processed, no pending startup or
  timer step and no wake already due. Only successful admission taints the
  text shadow. A refused press or show-menu returns false and can be retried
  after the new frame applies.
- **Mouse during composition.** While there is marked text, mouse events go to the input
  context first, so the IME can commit or move within the composition.

## Text input

### Index conversion

Lean indexes text by Unicode scalar. AppKit uses UTF-16 offsets in `NSRange`. `TextIndex`
converts between them.

- `utf16(i)` gives a scalar index's UTF-16 offset. `scalar(u, rounding:)` goes the other way.
  A UTF-16 offset inside a surrogate pair rounds down (to the scalar's start) or up (to its
  end).
- Every range from AppKit goes through one function, `scalars(_: NSRange) -> Range<Int>?`,
  which is defensive:
  - `NSNotFound` or a negative location gives nil;
  - the range is clamped to the string without overflow;
  - a start inside a pair moves down and an end inside a pair moves up;
  - an empty range stays empty.

  Native Pinyin sends both out-of-bounds offsets and offsets that split a pair. The tests cover
  each case (`TextIndexTests`).

### The shadow

The input system queries the client straight after `setMarkedText` and `insertText`, and the
main thread cannot wait for Lean. So the host keeps a `TextInputShadow` of the focused field,
in scalar indices. Chromium's browser process does the same.

- **Predicted edits.** `insertText`, `setMarkedText` and `unmarkText` each send their event and
  apply it to the shadow at once, using Lean's rules:
  - the target is the replacement range, else the marked text, else the selection;
  - `setMarked` puts its string there, marks it (or ends the composition if the string is
    empty) and selects within it;
  - `insert` replaces the target, unmarks, and leaves the caret after the new text.
- **Adoption.** When a frame arrives with `throughSeq` at or past the shadow's last event, the
  shadow becomes Lean's `TextInput`.
  - If nothing else that can edit the field was sent in between, the prediction is checked.
    Things that can edit it are a key, a click, an Edit-menu command or an AX click; sending
    one taints the shadow.
  - A failed check is recorded as a `ShadowDivergence`, exposed as
    `HostView.shadowDivergences`.
- **Lean acting on its own.** When Lean moves the caret or changes the text without being
  asked (a click elsewhere, Escape, a blur) and there was marked text, the host calls
  `discardMarkedText`. Any change calls `invalidateCharacterCoordinates`.
- **Never NSNotFound.** `selectedRange` never returns NSNotFound, because dictation breaks. With
  no field it returns `{0, 0}`.
- **Replacement ranges.** `Event.insertText` and `Event.setMarked` carry an optional
  replacement range in scalar indices (`ScalarRange`). This contract change is in
  `lean/Cairn/Input.lean` and `CairnFrame/Model.swift`.
- **Geometry.**
  - `firstRect(forCharacterRange:)` takes x from the per-scalar caret offsets of
    `TextSystem.shared.shape`. That is the shaped line the renderer draws and the one Lean
    measures through `cairn_text_metrics`. The offsets are measured from the frame's drawn text
    origin for the field.
  - It takes y and height from Lean's caret rect, and returns zero width for an empty range.
  - `characterIndex(for:)` is the inverse, snapping to the nearest scalar boundary.
  - The host reshapes the shadow's text, which during a composition is ahead of Lean's.
- **Input context.** `inputContext` is nil while no field is focused, so outside a text field
  keys go straight to `KeyMapping`. When a field gains or loses focus, the host activates or
  deactivates the context and calls `NSApp.updateWindows()`, which makes AppKit re-read it.
  Without this the IME never engages after a focus change.

## Accessibility

`AXMirror` keeps one `NSAccessibilityElement` subclass (`AXNodeElement`) per node.

- **Element identity.** Elements are keyed by `ControlRef.label` (`^5#12`). A node without a
  control is keyed by its parent's key, its role and an ordinal. An element is reused for as
  long as its key appears in frames. When the key disappears the element is marked dead: it
  answers empty and `.uiElementDestroyed` is posted for it.
- **Notifications.**
  - Order follows AccessKit:
    1. destroyed;
    2. `layoutChanged`, carrying the created elements;
    3. text-field value changes;
    4. selected-text changes;
    5. title changes;
    6. other value changes, with the focused element's last;
    7. focus.
  - `layoutChanged` is posted only when elements were added or removed, never per frame.
  - Nothing is posted while the view has no window (AppKit can hang).
- **Roles.**

  | Node role | AX role |
  |---|---|
  | checkbox | `.checkBox` |
  | textField | `.textField`; a secure one (`secure`) with subrole `AXSecureTextField` |
  | list | `.list` |
  | listItem | `.group`, role description "list item" |
  | heading | `AXHeading` |
  | button | `.button`; `.menuButton` when its control is a menu button (`menu` = 2) |
  | text | `.staticText` |
  | tab | radio button with subrole `AXTabButton` |
  | link | `.link` |
  | group | `.group` |
  | scrollArea | `.scrollArea`; children with an empty rect, and all below them, are left out (trusted ^1021, fuzzed as `ax.scroll`) |

- **Attributes.** The identifier is the ControlRef label. A checkbox's value is 1 or 0; a text
  field's value is its text; a secure field (subrole `AXSecureTextField`) has no value, no characters and an empty selected text (trusted ^1022, fuzzed as `ax.secure`). The text-field range attributes are in UTF-16, converted through
  `TextIndex`.
- **Show Menu.** A node whose control has a menu (`AxNode.menu`) allows `AXShowMenu`, performed
  as a secondary click at its centre, which opens the menu through Lean (trusted ^948, fuzzed as
  `ax.show-menu`). No other node allows it.
- **Secure input.** While the applied frame's text input is a secure field, the window is key and
  the view is live, the host holds the system's secure event input on (`SecureInputGate`;
  trusted ^1020, docs/trusted.md).
- **Frames.** `accessibilityFrame` is overridden to return screen coordinates, converted from
  the frame's view rect through the window. This avoids parent-relative y-up maths.

## Latency

These were measured on this machine (macOS 27, Apple silicon) on 2026-10-23. The run used the
release build, `CairnCounter --latency 600` (the Counter was still on the spike's v0 boundary
then), and F's Metal renderer. Events go through the view's input handlers; a display-link tick
comes every 16.7 ms.

| | p50 | p95 | p99 | max |
|---|---|---|---|---|
| Lean step+frame+decode | 0.01 ms | 0.01 ms | 0.02 ms | 0.02 ms |
| input → frame published | 0.02 ms | 0.03 ms | 0.04 ms | 0.06 ms |
| input → present | 10.2 ms | 17.2 ms | 17.3 ms | 17.3 ms |

Input → present is dominated by waiting for the next display-link tick, not by Lean.
- An earlier run with the Core Graphics stand-in renderer, with the window behind other
  windows, measured p50 25.6 ms. The compositor added a frame there.
- Present time is the presented handler's time (see open question 4).

Frame encode and decode times for 1,000- and 10,000-node v1 frames are in
[bench/frame.md](../bench/frame.md) (`make bench-frame`). (`CairnCounter --bench` timed the
spike's v0 frames; it went with them.)

## Open questions

1. **Edit-menu capabilities.** The default Edit items are always enabled and Lean ignores
   what doesn't apply. A toolbar app can supply a validated Edit command for the same shortcut.
   A `canCopy`/`canUndo` bit field in `TextInput` or `Frame` would let the default menu
   grey out properly.
2. **Text origin.** `firstRect` finds the field's text origin by looking for the text draw
   inside the field's rect. A `TextInput.textOrigin` field in the frame would make that
   lookup exact (scrolled fields, placeholders).
3. **ControlRef uniqueness.** The mirror assumes each ControlRef labels at most one node per
   frame (duplicates: the first one wins). A theorem on the Lean side would discharge this.
4. **`presentedTime`.** It reads 0 for a windowed layer on macOS 27, so the presented handler's
   own time is used instead.
