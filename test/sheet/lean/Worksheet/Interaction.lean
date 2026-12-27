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
    ({ s with ui.focus := some (if back && s.app.reuse.isNone then scopedRef s.app freezeBox else editor s.app) }, [])
  else if s.ui.focus == some (scopedRef s.app freezeBox) then
    ({ s with ui.focus := some (if back then editor s.app else gridlinesRef) }, [])
  else
    let k := cellKey s.app.page.selection.origin
    let next := if back then k - 1 else k + 1
    if (position next).isSome then (s, [.press ⟨16, next⟩])
    else if s.app.inspector then ({ s with ui.focus := some gridlinesRef }, [])
    else (s, [.press ⟨16, if back then rowCount * colCount else 1⟩])

/-- A document jump expands to ordinary Shift-arrow actions. A reversed
extension changes the write origin (and thus the next enabled ref) en route. -/
def extendActions (slot : Nat) (sel : Selection) : List TextOp → List Cairn.Action
  | [] => []
  | op :: rest =>
    let focus := match direction op with
      | some (key, _) => arrow sel.focus key
      | none => sel.focus
    .edit (editorAt slot sel.origin) op :: extendActions slot { sel with focus } rest

/-- A keyboard command or pointer release can settle the current draft. A new
press or document replacement must never inherit capture from another layout. -/
def localRoute (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Cairn.Action :=
  match e with
  | .paste "" => (s, [])
  | .selectAll =>
    -- The permanent bar has field focus during navigation too. Resolve
    -- against this event’s mode, including batched text and IME events.
    if s.ui.focus == some (editor s.app) && !s.app.inField && !s.app.editing then
      (cancelPress s, [.drag (cellRef ⟨0,0⟩)
        ⟨⟨0,0⟩, ⟨0,0⟩, some (cellRef ⟨15,7⟩), true, true⟩])
    else route cfg.metrics s e
  | .scroll p dx dy =>
    let g := geometry s.app s.ui.size
    let bounds : Rect := ⟨g.margin, g.viewport.y - 24, g.viewport.w + g.index, g.viewport.h + 24⟩
    if !bounds.contains p then (s, []) else
    let ui := (s.ui.setScroll xAxis (s.ui.scrollOf xAxis + dx)).setScroll yAxis (s.ui.scrollOf yAxis + dy)
    ({ s with ui }, [])
  | .key .tab mods => if s.app.field.marked.isSome then (s, []) else traverseCells s mods.shift
  | .key .enter mods =>
    let onField := s.ui.focus == some (editor s.app) || s.ui.focus == some (mirrorBar s.app)
    if s.app.naming || !onField || (s.app.inField && (!s.app.editing || sameValue s.app)) then
      route cfg.metrics s e
    else
      let p := s.app.page.selection.origin
      let f := arrow p (if mods.shift then .up else .down)
      if p == f then (s, [.submit (editor s.app)]) else (s, [.press (cellRef f)])
  | .key k mods =>
    if s.ui.focus != some (editor s.app) || s.app.inField then route cfg.metrics s e else
    -- Resolve grid meaning before lowering to text. In particular, line
    -- deletion would first extend to Home/End and then erase that range.
    match k with
    | .backspace | .delete => (s, if canClear s.app then [.press (scopedRef s.app clearRef)] else [])
    | .left | .right | .up | .down =>
      route cfg.metrics s (.key k { shift := mods.shift })
    | .home | .finish | .pageUp | .pageDown =>
      let p := s.app.page.selection.focus
      let target : Pos := match k with
        | .home => ⟨if mods.command then 0 else p.row, 0⟩
        | .finish => ⟨if mods.command then 15 else p.row, 7⟩
        | .pageUp => ⟨0, p.col⟩
        | _ => ⟨15, p.col⟩
      if !mods.shift then (s, [.press (cellRef target)]) else
      -- Keep the anchor through both axes of a document jump.
      let dx := (target.col.val : Int) - p.col.val
      let dy := (target.row.val : Int) - p.row.val
      let horizontal := if dx < 0 then TextOp.moveLeft true else .moveRight true
      let vertical := if dy < 0 then TextOp.moveHome true else .moveEnd true
      (s, extendActions s.app.slot s.app.page.selection
        (List.replicate dx.natAbs horizontal ++ List.replicate dy.natAbs vertical))
    | _ => route cfg.metrics s e
  | _ => route cfg.metrics s e

def localEvent (s : Window) (e : Event) : Event :=
  match e with
  | .surface p localEv =>
    if Shown.windowPlace s.surfaces == some p && localEv.isLocal then localEv else e
  | _ => e

/-- A drag starts on a seam. Follow the source axis through modest
perpendicular drift, including over the last row/column. Never extend
past an off-grid endpoint or turn a short diagonal into a write. -/
def alignSeries (s : Window) (d : Drag) : Drag := Id.run do
  if d.hit == some (seriesRef s.app) then return d
  let a := s.app.page.selection
  let vertical := a.anchor.col == a.focus.col
  let (along, across) := if vertical then (d.dy, d.dx) else (d.dx, d.dy)
  if across.natAbs > 14 || along.natAbs ≤ across.natAbs then return d
  let p := edgeCell s.app s.ui d.point
  let q : Pos := if vertical then ⟨p.row, a.anchor.col⟩ else ⟨a.anchor.row, p.col⟩
  let some t := find s.laid (cellRef q) | return d
  let g := geometry s.app s.ui.size
  let offset := if s.app.frozenRows == 0 || q.row.val < s.app.frozenRows then 0 else s.app.frozenRows * g.row + 1
  let r := t.node.rect.inter { g.viewport with y := g.viewport.y + offset, h := g.viewport.h - offset }
  let point := if vertical then { d.point with x := r.center.x } else { d.point with y := r.center.y }
  if !r.contains point then return d
  return { d with hit := some (cellRef q) }

/-- A header or a point outside the grid has no cell hit. Clamp it to a real
visible coordinate without changing the identity of the drag source. -/
def endpoint (s : Window) : Cairn.Action → Cairn.Action
  | .drag ref d =>
    if ref.claim == 62 then .drag ref (alignSeries s d) else
    if (ref.claim == 16 || ref.claim == 20) && !(d.hit.any (·.claim == 16)) then
      .drag ref { d with hit := some (cellRef (edgeCell s.app s.ui d.point)) }
    else .drag ref d
  | a => a

def resolveWidth (s : Window) (c : Fin colCount) : Nat × Option Nat :=
  ((geometry s.app s.ui.size).width c, s.app.widths[c.val])

/-- Explicit replacements use scalar offsets in the current text. Reject
before Runtime.replaceOps could clamp a stale span and move the caret. -/
def staleRange (s : Window) : Event → Bool
  | .insertText _ (some (a,b)) | .setMarked _ _ _ (some (a,b)) =>
    (focused s).any fun target => target.isField && (a > b || b > fieldLength target)
  | _ => false

/-- Use the offset of the actual field whose pre-press text supplied
`caretAt`. Keep that preference across samples, including a return from
outside the field. Each new press reads its own laid field. -/
def editorScroll (s : Window) (t : Model) (ui : UI) (e : Event) : Int :=
  if !t.inField then 0 else
  let offset := fun ref => match (find s.laid ref).map (·.node) with
    | some (.field r _ style _ _ _ origin ..) => (r.inset style.padding).x - origin.x
    | _ => 0
  let keep := if s.ui.focus == ui.focus then s.app.fieldScroll else 0
  match e with
  | .pointerDown _ .primary .. =>
    if ui.pressed == ui.focus then (ui.pressed.map offset).getD 0 else keep
  | .key .left .. | .key .right .. => (s.ui.focus.map offset).getD 0
  | .paste "" => keep
  | .paste .. | .insertText .. | .setMarked .. =>
    if t.notice == .tooLong || t.notice == .singleLine then keep else 0
  | .key .. | .cut | .undo | .redo | .selectAll => 0
  | _ => keep

/-- An explicit grid jump reveals even an unchanged endpoint. Text navigation
owns its own horizontal scroll and must not move the worksheet. -/
def gridMotion (s : Window) (e : Event) : Bool :=
  match e with
  | .key k _ => match k with
    | .home | .finish | .pageUp | .pageDown | .left | .right | .up | .down =>
      !s.app.inField && s.ui.focus == some (editor s.app)
    | _ => false
  | _ => false

/-- Resolve the chooser against this event's field, also inside a key batch.
A replacement range from the input method always takes the normal field path. -/
def formulaRoute (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Cairn.Action :=
  let m := s.app
  -- Only an actual native Copy owns a clipboard reservation. Pressing
  -- the overflow control transfers focus but must never race a later Paste.
  if let some r := s.ui.focus.filter (·.claim == 55) then
    let back := { s with ui.focus := some (editor m) }
    match e with
    | .copy => (s, [.edit r .copy])
    | .key .escape _ | .key .tab _ => (back, [])
    | .key k _ =>
      if ![Key.left,.right,.up,.down,.home,.finish,.pageUp,.pageDown].contains k then (s, [])
      else if m.inField then (back, []) else localRoute cfg back e
    | .insertText .. | .setMarked .. | .unmark | .paste .. | .selectAll | .cut | .undo | .redo => (s, [])
    | .menuSelect 9 ref =>
      -- A document delivery may have rebuilt surfaces from the model alone.
      -- Revalidate against focus even if that snapshot enabled a stale Edit item.
      if MenuItem.enabledOf (commands m true) ref != some true then (s, []) else
      let (_, acts) := localRoute cfg s e
      if acts.isEmpty then (s, []) else (back, acts)
    | .pointerDown .. => localRoute cfg back e
    | _ => localRoute cfg s e
  else
  let ordinary := fun _ : Unit => localRoute cfg s e
  let items := choices m
  match e with
  | .undo => if undoProposal m then (s, [.press (barRef m 41 0)]) else ordinary ()
  | .key k mods =>
    if !(s.ui.focus == some (editor m) || s.ui.focus == some (mirrorBar m)) || !barActive m then ordinary ()
    else if m.field.marked.isSome && [Key.enter, .tab, .up, .down].contains k then (s, [])
    else if k == .escape && mayCancel m then (s, [.press (barRef m 41 0)])
    else if !items.isEmpty && mods == {} && [Key.up, .down, .tab, .enter].contains k then
      if k == .up || k == .down then
        let delta := if k == .up then items.length - 1 else 1
        ({ s with app.highlighted := (m.highlighted + delta) % items.length }, [])
      else (s, [.press (barRef m 40 m.highlighted)])
    else if m.reuse.isSome && (k == .enter || k == .tab) then (s, [.press (barRef m 41 (if m.field.text.isEmpty then 0 else 1))])
    else ordinary ()
  | _ => ordinary ()

def referencePick (s : Window) (a : Cairn.Action) : Option (Selection × Bool) := do
  guard (picking s.app)
  match a with
  | .press ⟨16,k⟩ | .doublePress ⟨16,k⟩ =>
    let p ← position k
    some (⟨p,p⟩, true)
  | .drag ⟨16,k⟩ d =>
    let p ← position k
    let some ⟨16,j⟩ := d.hit | none
    some (⟨p, ← position j⟩, d.released)
  | _ => none

/-- A proposed destination is never written by clicking away. While it
is pending, navigation cancels it, and document operations must wait. -/
def formulaActions (s : Window) (pointer : Bool) (a : Cairn.Action) : List Cairn.Action :=
  let m := s.app
  match (if pointer then referencePick s a else none) with
  | some (sel, done) =>
    if !done then [] else
    let ref := s.ui.focus.getD (editor m)
    let replace := match pickedStart? m with
      | none => []
      | some start => [TextOp.setCaret start false, .setCaret m.field.caret true]
    (replace ++ [.paste (rangeName sel)]).map (.edit ref)
  | none =>
    let target := match a with
      | .press r | .doublePress r | .drag r _ => r.claim
      | _ => 0
    let grid := [16,20].contains target
    let sheet := [24,33,35].contains target
    if barActive m && m.field.marked.isSome && (grid || sheet) then []
    else if m.reuse.isSome && (grid || sheet) then
      let released := match a with
        | .drag _ d => d.released
        | _ => true
      if released && liveBar m then [.press (barRef m 41 0)] else []
    -- Return deliberately stores even invalid authored text. An implicit
    -- navigation gesture cannot turn a partial draft into a workbook error.
    else if (sheet || (grid && pointer)) && m.editing && (diagnostic m).isSome then []
    else [a]

/-- Save the logical anchor at down. AppKit can release Shift before up,
and a reverse extension changes the write origin as it passes the anchor.
In an inline editor only the empty space beyond the text can start a grid
drag. Grabbing the text itself remains a text-selection gesture. -/
def rangePress (cfg : Runtime.Config) (s r : Window) (e : Event) : Option (Pos × Point) := do
  let m := s.app
  let some ref := r.ui.pressed | none
  let .pointerDown p .primary _ mods := e | return ← m.rangePress
  guard (!mods.command && !picking m && m.reuse.isNone && m.field.marked.isNone)
  if ref.claim == 16 && mods.shift then return (m.page.selection.anchor, p)
  guard (m.inCell && ref == editor m && !mods.shift && !isFormula m)
  let (ts, v, o) ← (find s.laid ref).bind fieldInfo
  guard (p.x > o.x + cfg.metrics.width ts.font v.text + 4)
  return (m.page.selection.origin, p)

/-- Reuse ^16, including its submit/veto behavior. An inline editor temporarily
replaces its own cell control, so submit it through ^25 before that drag. -/
def extendPointer (s r : Window) (e : Event) (acts : List Cairn.Action) :
    Window × List Cairn.Action := Id.run do
  let some (anchor, start) := s.app.rangePress | return (r, acts)
  let sample := match e with
    | .pointerMove p => some (p, false)
    | .pointerUp p .primary _ => some (p, true)
    | _ => none
  let some (p, done) := sample | return (r, acts)
  let src := cellRef anchor
  let emit := fun d => (if inlineAt s.app anchor then [Cairn.Action.submit (editor s.app)] else []) ++ [.drag src d]
  if s.ui.pressed == some (editor s.app) && inlineAt s.app anchor then
    let some hit := r.ui.hover | return (r, acts)
    if hit.claim != 16 || s.app.field.anchor != s.app.field.len then return (r, acts)
    let r := if done then r else { r with ui.pressed := some src, capture := .tracking start true true }
    return (r, emit ⟨start, p, some hit, true, done⟩)
  match acts with
  | [.press ⟨16,k⟩] | [.doublePress ⟨16,k⟩] => return (r, emit ⟨start, p, some ⟨16,k⟩, true, true⟩)
  | [.drag ⟨16,_⟩ d] => return (r, emit d)
  | _ => return (r, acts)

/-- The underlying grid is also the semantic layout. Its cell controls,
text children and clips are independent of the grip's hit area. -/
def underlay (cfg : Runtime.Config) (s : Window) : Laid :=
  cfg.layout cfg.metrics s.ui.size (view s.app s.ui cfg.metrics false)

/-- In the unused part of the grip's strip, hit the ordinary grid at
the original coordinates. This includes partially visible cells. -/
def pointerLayer (cfg : Runtime.Config) (s : Window) (e : Event) : Laid := Id.run do
  let p ← match e with
    | .pointerDown p .primary .. | .pointerUp p .primary .. | .pointerMove p | .pointerHover p => pure p
    | _ => return s.laid
  if s.app.page.selection.anchor == s.app.page.selection.focus ||
      s.ui.pressed == some (seriesRef s.app) then return s.laid
  let some grip := find s.laid (seriesRef s.app) | return s.laid
  let h := grip.visible
  if h.contains p || p.y < h.y || p.y ≥ h.y + h.h then return s.laid
  return underlay cfg s

def interaction (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Effect :=
  let app := appFor cfg.metrics
  if staleRange s e then
    finishDelivery app cfg s { app := { s.app with notice := .staleRange }, world := s.world }
  else
  let (r, actions) := formulaRoute cfg { s with laid := pointerLayer cfg s e } e
  let r := { r with laid := s.laid }
  let filling := s.ui.pressed == some (seriesRef s.app)
  let r := match e with
    | .menuSelect _ ref => if ref == inspectorRef && !filling then r else cancelPress r
    | .resize .. | .scroll .. | .pointerExit => if filling then cancelPress r else r
    | .key .. => cancelPress r
    | _ => r
  if actions.isEmpty && s.app.highlighted == r.app.highlighted && UI.same r.ui s.ui && !gridMotion s e then (r, [])
  else
  let basis := match e, r.ui.pressed with
    | .pointerDown .., some ⟨43, k⟩ =>
      if h : k < colCount then resolveWidth s ⟨k, h⟩ else s.app.basis
    | .menuSelect _ ⟨45, _⟩, _ => resolveWidth s s.app.page.selection.focus.col
    | _, _ => s.app.basis
  let routed := actions.map (endpoint s)
  -- Return and Tab also emit cell presses to confirm and advance.
  -- Only a physical grid gesture can supply a reference.
  let pointer := match e with
    | .pointerMove .. | .pointerUp .. => true
    | _ => false
  let picked := if pointer then routed.findSome? (referencePick s) else none
  let acts := routed.flatMap (formulaActions s pointer)
  let (r, acts) := extendPointer s r e acts
  let c := act app { app := { r.app with basis }, world := s.world } acts
  -- A replacement range can generate two caret operations before the rejected
  -- insert. Roll back those operations too, including any composition.
  let replacement := match e with
    | .setMarked _ _ _ (some _) | .insertText _ (some _) => true
    | _ => picked.any (·.2)
  let rollback := replacement && c.app.notice == .tooLong
  let t := if rollback then { s.app with notice := .tooLong } else c.app
  let switched := t.slot != s.app.slot
  let r := if switched then cancelPress r else r
  let t := if r.ui.pressed == some (seriesRef t) then t else { t with fillTo := none }
  let t := if r.ui.pressed.any (·.claim == 43) then t else { t with basis := (0, none), preview := none }
  let t := if !switched then t else
    let retained := fun id =>
      (t.book.current.toSnapshot :: (t.book.past ++ t.book.future)).any fun snap =>
        snap.sheets.any (·.id == id)
    { t with offsets := (s.app.page.id, s.app.page.selection.focus, s.ui.scrollOf xAxis, s.ui.scrollOf yAxis) ::
        t.offsets.filter fun o => o.1 != s.app.page.id && retained o.1 }
  -- The two views share the draft. Keep their refs stable, including while
  -- selecting text in the bar or using a history command there. Once inline
  -- editing ends the primary editor is again the only text field.
  let bar := r.ui.focus == some (mirrorBar s.app)
  let ui := if bar && !t.inCell then { r.ui with focus := some (editor t), pressed := none } else r.ui
  let t := { t with fieldScroll := editorScroll s t ui e }
  let effects := if bar && t.inCell then c.effs.map fun
      | .focus ref => Effect.focus (if ref == editor t then mirrorBar t else ref)
      | effect => effect
    else c.effs
  let picker := acts.any fun a => match a with
    | .press ⟨39,_⟩ => true
    | _ => false
  let completion := acts.any fun a => match a with
    | .press ⟨40,_⟩ => true
    | _ => false
  let dismiss := match e with
    | .pointerDown .. => ui.pressed == ui.focus
    | _ => false
  let discover := match e with
    | .key k _ => [Key.home, .finish, .left, .right].contains k
    | _ => false
  let t := syncBar t (applyFocus effects ui).focus picker discover (dismiss || completion)
    (picked.any (·.2) && !rollback)
  let pointing := match picked with
    | some (sel, true) =>
      if rollback then s.app.pointing else if liveBar t && t.notice == .ready then some sel else none
    | _ =>
      if !liveBar t || t.barSerial != s.app.barSerial || s.ui.windowFocused != ui.windowFocused ||
          acts.any (fun a => match a with | .edit _ .copy => false | .edit .. | .blur .. => true | _ => false)
        then none else s.app.pointing
  let t := { t with pointing, rangePress := rangePress cfg s r e }
  -- Undo/Redo can restore different selections and widths on any page.
  let restored := t.doc.revision != s.app.doc.revision && (t.notice == .undone || t.notice == .redone)
  let ui := if switched then
      match t.offsets.find? (·.1 == t.page.id) with
      | some (_, focus, x, y) =>
        let pan := (ui.setScroll xAxis x).setScroll yAxis y
        if restored || focus != t.page.selection.focus then revealCell t pan t.page.selection.focus else pan
      | none => revealCell t ((ui.setScroll xAxis 0).setScroll yAxis 0) t.page.selection.focus
    else match e with
    -- Moving the sheet on down would change the index under a held pointer.
    | .pointerUp _ .primary _ | .pointerHover .. =>
      if (t.reuse.isSome && t.page.selection != s.app.page.selection) ||
          t.inCell && (!s.app.inCell || s.ui.pressed == some (editor s.app)) then
        revealCell t ui t.page.selection.origin
      else ui
    | .key .. | .insertText .. | .setMarked .. | .paste .. | .undo | .redo | .resize .. | .menuSelect .. =>
      if restored || gridMotion s e || t.inCell || t.page.selection != s.app.page.selection then
        revealCell t ui (if t.inField then t.page.selection.origin else t.page.selection.focus)
      else ui
    | _ => ui
  -- A resize normally leaves the pointer over the moving divider. Seed
  -- hover there to avoid laying out twice. fixUI still tests the final rect.
  let ui := match e, ui.pressed with
    | .pointerMove _, some ⟨43, _⟩ => { ui with hover := ui.pressed }
    | _, _ => ui
  -- Reveal once on entry (including from a panned bar), then respect pans.
  let ui := if (barActive t && (!barActive s.app || picker)) ||
      (t.inspector && (!s.app.inspector || t.visiblePanel != s.app.visiblePanel)) ||
      (t.page.selection != s.app.page.selection && acts.any (fun a => match a with
        | .press ⟨52,_⟩ => true | _ => false)) then
      revealCell t ui t.page.selection.origin else ui
  finishDelivery app cfg { r with ui } { c with app := t, effs := effects }

/-- Delegate world events unchanged, cancelling capture on a document switch. -/
def windowStep (cfg : Runtime.Config) (s : Window) (event : Event) : Window × List Effect :=
  let base := appFor cfg.metrics
  let app := if s.app.files.native then { base with initEffects := [], receive := fun m _ => (m, []) } else base
  let e := localEvent s event
  match e with
  | .clock .. | .subEvent .. => Runtime.step app cfg s e
  | .reply id (.bytes _) =>
    if s.app.reading == some id && replaceable s.app then
      let (next, effects) := Runtime.step app cfg (cancelPress { s with app.basis := (0, none), app.preview := none }) e
      if next.app.reading.isSome || !next.app.verified then (next, effects) else
      let visible := revealCell next.app ((next.ui.setScroll xAxis 0).setScroll yAxis 0) next.app.page.selection.focus
      let (ui, laid) := Runtime.lay app cfg next.app next.pointer [] visible
      ({ next with ui, laid }, effects)
    else Runtime.step app cfg s e
  | .reply .. => Runtime.step app cfg s e
  | _ => interaction cfg s e

/-- Focus is window state. Publish the matching Edit menu after every event,
including between events in a single batch. Native validation, shortcuts and
explicit menu selections then consult the very same command list. -/
def focusedStep (cfg : Runtime.Config) (s : Window) (e : Event) : Window × List Effect :=
  let (next, effects) := windowStep cfg s e
  let copying := next.ui.focus.any (fun r : ControlRef => r.claim == 55)
  if copying || s.ui.focus.any (fun r : ControlRef => r.claim == 55) then
    let surfaces := next.surfaces.map fun
      | Shown.bar 9 _ => Shown.bar 9 (commands next.app copying)
      | other => other
    ({ next with surfaces }, effects)
  else (next, effects)

def desktopStep (cfg : Runtime.Config) := withMenuKeys (focusedStep cfg)

def desktopBytes (cfg : Runtime.Config) (s : Window) (events : ByteArray) :=
  runBytes (desktopStep cfg) Frame.boundary s events

end Sheet.Desktop
