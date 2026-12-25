module

public import Cairn.Runtime.Step
public import Cairn.Frame
public import Cairn.Frame.Menu

/-! The Lean side of the app ABI. The host (workstream G) loads one app per binary and calls
three exported functions; each app file defines them by applying these generic functions to
its `App`, a `Config` and a `Boundary`:

```lean ignore
@[export cairn_app_init]
def appInit (w h scalePercent : UInt32) : Runtime.State MyApp.State :=
  Runtime.initState MyApp.app cfg w h scalePercent
@[export cairn_app_step]
def appStep (s : Runtime.State MyApp.State) (events : ByteArray) : Runtime.State MyApp.State :=
  Runtime.stepBytes MyApp.app cfg boundary s events
@[export cairn_app_frame]
def appFrame (s : Runtime.State MyApp.State) : ByteArray := Runtime.frameBytes boundary s
```

Lean 4.35 rejects `@&` on `@[export]`, so every argument is owned: the host passes its
reference to the state into `cairn_app_step` and keeps the one that comes back, and calls
`lean_inc` on the state before `cairn_app_frame` if it keeps using it. See docs/runtime.md. -/

@[expose] public section

namespace Cairn.Runtime

/-- The byte formats at the boundary: `Cairn.Frame.boundary` (`Frame.ofLaid` and the v1
encoding, docs/frame.md). -/
structure Boundary where
  /-- Host event bytes → events, in order. -/
  decode : ByteArray → List Event
  /-- The draws, accessibility nodes and text input of a laid tree. It reads the `UI` for the
  surface's size and focus (the caret, `AxNode.focused`, `textInput`). The runtime fills in the
  cursor, the other surfaces and the effects. -/
  render : Laid → UI → Canvas
  encode : Frame → ByteArray

variable {S : Type}

def initState (app : App S) (cfg : Config) (w h scalePercent : UInt32) : State S :=
  start app cfg ⟨w.toNat, h.toNat⟩ scalePercent.toNat

def runBytes (run : State S → Event → State S × List Effect) (b : Boundary)
    (s : State S) (events : ByteArray) : State S :=
  let (s', effs) := runBatch run { s with effects := #[], subCmds := #[] } (b.decode events)
  { s' with effects := effs.toArray }

/-- Run a batch of events. The state's effects become this batch's effects. -/
def stepBytes (app : App S) (cfg : Config) (b : Boundary) (s : State S) (events : ByteArray) :
    State S :=
  runBytes (step app cfg) b s events

/-- Compare letters without case. Shift is a separate modifier. Keep disabled
matches to reject ambiguous shortcuts even if only one candidate is enabled. -/
def shortcutMatches (items : List MenuItem) (sc : Shortcut) : List (ControlRef × Bool) :=
  let normalize := fun (s : Shortcut) => match s.key with
    | .char c => { s with key := .char c.toLower }
    | _ => s
  (Frame.ofMenu items).toList.filterMap fun r =>
    if r.shortcut.map normalize == some (normalize sc) then r.control.map (·, r.enabled) else none

/-- Optional menu-key interpretation at the batch boundary. Resolve after every
earlier event, against a uniquely addressed bar. Clicks already name their ref.
Window keys and all other ordinary input retain their original semantics. -/
def withMenuKeys (run : State S → Event → State S × List Effect) (s : State S) (e : Event) :
    State S × List Effect :=
  match e with
  | .surface p (.key k mods) =>
    match s.surfaces.filter (·.place == p) with
    | [.bar _ items] =>
      match shortcutMatches items ⟨k, mods⟩ with
      | [(r, true)] =>
        if (MenuItem.refs items).count r == 1 then run s (.menuSelect p r) else (s, [])
      | _ => (s, [])
    | [.window ..] => run s e
    | _ => (s, [])
  | _ => run s e

def stepWithMenuKeys (app : App S) (cfg : Config) (s : State S) (e : Event) :
    State S × List Effect :=
  withMenuKeys (step app cfg) s e

theorem menu_key_selects (app : App S) (cfg : Config) (s : State S)
    (p : ClaimId) (items : List MenuItem) (sc : Shortcut) (r : ControlRef)
    (bar : s.surfaces.filter (·.place == p) = [.bar p items])
    (unique : shortcutMatches items sc = [(r, true)]) (once : (MenuItem.refs items).count r = 1) :
    stepWithMenuKeys app cfg s (.surface p (.key sc.key sc.mods)) = step app cfg s (.menuSelect p r) := by
  simp only [stepWithMenuKeys, withMenuKeys, bar, unique, once, BEq.rfl, ↓reduceIte]

theorem menu_key_unavailable (app : App S) (cfg : Config) (s : State S)
    (p : ClaimId) (items : List MenuItem) (sc : Shortcut)
    (bar : s.surfaces.filter (·.place == p) = [.bar p items])
    (missing : shortcutMatches items sc = [] ∨ ∃ r, shortcutMatches items sc = [(r, false)]) :
    stepWithMenuKeys app cfg s (.surface p (.key sc.key sc.mods)) = (s, []) := by
  rcases missing with h | ⟨_, h⟩ <;> simp only [stepWithMenuKeys, withMenuKeys, bar, h]

/-- Pair with NativeToolbar.queuedShortcuts. The fold, effect collection and
end-of-batch frame events are the same as for stepBytes. -/
def stepBytesWithMenuKeys (app : App S) (cfg : Config) (b : Boundary) (s : State S)
    (events : ByteArray) : State S :=
  runBytes (stepWithMenuKeys app cfg) b s events

/-- A panel's `UI`: its size, and nothing focused, hovered or pressed (it takes no input). -/
def panelUI (size : Size) : UI := { size, windowFocused := false }

/-- One surface's record. The window shows the state's laid tree; a panel its own. -/
def surfaceFrame (b : Boundary) (s : State S) : Shown → SurfaceFrame
  | .window p t m =>
    { kind := .window, place := p, title := t, minSize := m,
      canvas := { b.render s.laid s.ui with cursor := cursor s },
      status := match openMenu s with
        | some (r, cm) => { control := r, menu := Frame.ofMenu cm.items }
        | none => {} }
  | .panel p none => { kind := .panel, place := p, shown := false }
  | .panel p (some (v, sz, l)) =>
    { kind := .panel, place := p, anchor := v.anchor, screen := v.screen,
      canvas := b.render l (panelUI sz) }
  | .status p none => { kind := .statusItem, place := p, shown := false }
  | .status p (some it) => { kind := .statusItem, place := p, status := Frame.ofStatus it }
  | .bar p items => { kind := .menuBar, place := p, status := { menu := Frame.ofMenu items } }

def frame (b : Boundary) (s : State S) : Frame :=
  { surfaces := (s.surfaces.map (surfaceFrame b s)).toArray, effects := s.effects,
    subs := s.subCmds, wake := s.world.wake }

def frameBytes (b : Boundary) (s : State S) : ByteArray := b.encode (frame b s)

end Cairn.Runtime
