module
public import Worksheet

/-! One window event adapter for the ABI, replay and document integration. Menu
keys are resolved against the current frame before the next local event. -/

@[expose] public section
namespace Sheet.Desktop
open Cairn Cairn.Runtime

abbrev Window := Runtime.State Model

def revealed (off start extent viewport : Int) : Int :=
  if start < off || extent ≥ viewport then start else max off (start + extent - viewport)

def revealCell (s : Model) (ui : UI) (p : Pos) : UI :=
  let g := geometry s ui.size
  let x := revealed (ui.scrollOf xAxis) (g.left p.col) (g.width p.col) (g.viewport.w - 5)
  let ui := ui.setScroll xAxis x
  if p.row.val < s.frozenRows then ui else
  let h := g.viewport.h - s.frozenRows * g.row - (if s.frozenRows > 0 then 1 else 0)
  ui.setScroll yAxis (revealed (ui.scrollOf yAxis) ((p.row.val - s.frozenRows) * g.row) g.row h)

/-- Tab traverses cells in reading order. At the outer boundaries it gives the
inspector keyboard focus. The next Tab returns to the active editor. -/
def traverseCells (s : Window) (back : Bool) : Window × List Cairn.Action :=
  if s.ui.focus == some gridlinesRef then
    ({ s with ui.focus := some (if back then freezeBox else editor) }, [])
  else if s.ui.focus == some freezeBox then
    ({ s with ui.focus := some (if back then editor else gridlinesRef) }, [])
  else
    let k := cellKey s.app.book.current.selection.origin
    let next := if back then k - 1 else k + 1
    if (position next).isSome then (s, [.press ⟨16, next⟩])
    else if s.app.inspector then ({ s with ui.focus := some gridlinesRef }, [])
    else (s, [.press ⟨16, if back then rowCount * colCount else 1⟩])

/-- A keyboard command or pointer release can settle the current draft. A new
press or document replacement must never inherit capture from another layout. -/
def localRoute (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Cairn.Action :=
  match e with
  | .scroll p dx dy =>
    let g := geometry s.app s.ui.size
    let bounds : Rect := ⟨g.margin, 52, g.viewport.w + g.index, g.viewport.h + 24⟩
    if !bounds.contains p then (s, []) else
    let ui := (s.ui.setScroll xAxis (s.ui.scrollOf xAxis + dx)).setScroll yAxis (s.ui.scrollOf yAxis + dy)
    ({ s with ui }, [])
  | .key .tab mods => traverseCells s mods.shift
  | .key .enter mods =>
    if s.ui.focus != some editor || (s.app.inField && (!s.app.editing || sameValue s.app)) then
      route cfg.metrics s e
    else
      let p := s.app.book.current.selection.origin
      let f := arrow p (if mods.shift then .up else .down)
      if p == f then (s, [.submit editor]) else (s, [.press (cellRef f)])
  | _ => route cfg.metrics s e

def localEvent (s : Window) (e : Event) : Event :=
  match e with
  | .surface p localEv =>
    if Shown.windowPlace s.surfaces == some p && localEv.isLocal then localEv else e
  | _ => e

/-- A header or a point outside the grid has no cell hit. Clamp it to a real
visible coordinate without changing the identity of the drag source. -/
def endpoint (s : Window) : Cairn.Action → Cairn.Action
  | .drag ref d =>
    if (ref.claim == 16 || ref.claim == 20) && !(d.hit.any (·.claim == 16)) then
      .drag ref { d with hit := some (cellRef (edgeCell s.app s.ui d.point)) }
    else .drag ref d
  | a => a

def resolveWidth (s : Window) (c : Fin colCount) : Nat × Option Nat :=
  ((geometry s.app s.ui.size).width c, s.app.widths[c.val])

def windowStep (cfg : Runtime.Config) (s : Window) (event : Event) : Window × List Effect :=
  let e := localEvent s event
  let (r, actions) := localRoute cfg s e
  let c0 := admit app s e
  if actions.isEmpty && !c0.delivered && UI.same r.ui s.ui then ({ r with world := c0.world }, c0.effs)
  else
  let basis := match e, r.ui.pressed with
    | .pointerDown .., some ⟨18, k⟩ =>
      if h : k < colCount then resolveWidth s ⟨k, h⟩ else s.app.basis
    | .menuSelect _ ⟨22, _⟩, _ => resolveWidth s s.app.book.current.selection.focus.col
    | _, _ => s.app.basis
  let c := act app { c0 with app.basis := basis } (actions.map (endpoint s))
  -- A replacement range can generate two caret operations before the rejected
  -- insert. Roll back those operations too, including any composition.
  let t : Model := match e with
    | .setMarked _ _ _ (some _) | .insertText _ (some _) =>
      if c.app.notice == .tooLong then { s.app with notice := .tooLong } else c.app
    | _ => c.app
  let r : Window := match e with
    | .reply id (.bytes _) =>
      if s.app.reading == some id && replaceable s.app && t.fileNotice == .none then cancelPress r else r
    | .menuSelect _ ref => if ref == inspectorRef then r else cancelPress r
    | .key .. => cancelPress r
    | _ => r
  let t := if r.ui.pressed.any (·.claim == 18) then t else { t with basis := (0, none) }
  -- When the mirror becomes the active bar, hand its ongoing text selection
  -- to the same editor. It stays the only focused text input on every frame.
  let ui := if r.ui.focus == some mirrorBar && !t.inCell then
      { r.ui with
        focus := some editor,
        pressed := if r.ui.pressed == some mirrorBar then some editor else r.ui.pressed }
    else r.ui
  let ui := match e with
    | .key .. | .insertText .. | .setMarked .. | .paste .. | .undo | .redo | .resize .. | .menuSelect .. | .reply .. =>
      if t.inCell || t.book.current.selection != s.app.book.current.selection then
        revealCell t ui (if t.inField then t.book.current.selection.origin else t.book.current.selection.focus)
      else ui
    | _ => ui
  finishDelivery app cfg { r with ui } { c with app := t }

def desktopStep (cfg : Runtime.Config) := withMenuKeys (windowStep cfg)

def desktopBytes (cfg : Runtime.Config) (s : Window) (events : ByteArray) :=
  runBytes (desktopStep cfg) Frame.boundary s events

end Sheet.Desktop
