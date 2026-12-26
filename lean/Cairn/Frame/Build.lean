module

public import Cairn.Frame
public import Cairn.App
public import Cairn.Layout.Facts

/-! `Frame.ofLaid`: a laid-out tree becomes what crosses the boundary: draw commands in paint
order, the accessibility tree, and the focused field's text-input state.

* **Paint order** (back to front, depth first). A box paints its background and border (one
  `rect`, only when it has either), then its children, wrapped in `pushClip`/`popClip` of its
  rect when it clips (`Style.clips`: `clip`, or a scroll box). A scroll box paints only the
  children whose visible part (`rect ∩ clip`) is non-empty; the rest are scrolled out of view. Text paints one `text` at its baseline origin. A field paints its
  background and border, then, clipped to its rect, its selection rects, its text (or its
  placeholder at half alpha by default when empty), and a caret for a collapsed selection
  in the focused field of an active window. Other fields show selections in muted grey.
  Deactivating a window leaves logical focus, accessibility and text input intact.
* **Accessibility.** One `AxNode` per control (boxes with a control, fields) and per text, in
  paint order, each with its visible rect (`rect ∩ clip`). A scroll box without a control has
  a node of its own, role `scrollArea`, and is its children's parent; a node's parent is the
  nearest enclosing control or scroll box. Every control has its node even when it is scrolled
  out of view (its rect is then empty); the host leaves those out of what it exposes
  (docs/trusted.md). A field's value is its text and its role is `textField`; a secure field's
  node is marked `secure` and has no value.
* **Text input** describes the first field whose control has focus.

Focus comes from the runtime (`UI.focus`), the one source of truth; `FieldView.focused` is for the
view's own styling and is not read here. `Laid.text`'s `baseline` is absolute (window y). `Laid.controls` is layout's (`Layout/Facts.lean`).
`controls_ofLaid_layout`, which composes `controls_ofLaid` with layout, is in `Frame/Layout.lean`.

Theorems: `controls_ofLaid` (the accessibility tree's controls are exactly the laid tree's, in
order, which is how presence reaches the accessibility mirror), `mem_ax_ofLaid`,
`ax_refs_nodup` (distinct refs in the tree give distinct refs in the mirror), `parent_lt_ofLaid`
(every parent index points at an earlier node) and `balanced_ofLaid` (clips are balanced). -/

@[expose] public section

namespace Cairn

namespace Frame

/-- Selection highlight: the macOS accent blue at 30%. -/
def selectionColor : Color := ⟨0, 122, 255, 77⟩

def inactiveSelectionColor : Color := ⟨128, 128, 128, 77⟩

def paintFocus (ui : UI) : Option ControlRef :=
  if ui.windowFocused then ui.focus else none

/-- Where an image of `f.width`×`f.height` pixels is painted for the box `r`, in logical points:
the box itself for `fill` (or when either has no area); for `contain` the largest rect of the
image's aspect ratio inside the box, and for `cover` the smallest one covering it, centred.
Lengths are rounded down for `contain` and up for `cover`, so `contain` never spills out of the
box and `cover` never leaves a gap (`imageDest_contain_inside`, `imageDest_cover_covers`). -/
def imageDest (r : Rect) (f : ImageFill) : Rect :=
  let pw : Int := f.width
  let ph : Int := f.height
  if f.fit = .fill ∨ pw = 0 ∨ ph = 0 ∨ r.w ≤ 0 ∨ r.h ≤ 0 then r else
  -- `wide`: the image is at least as wide for its height as the box is.
  let wide := decide (r.w * ph ≤ r.h * pw)
  let (w, h) : Int × Int :=
    match f.fit, wide with
    | .contain, true => (r.w, r.w * ph / pw)
    | .contain, false => (r.h * pw / ph, r.h)
    | _, true => ((r.h * pw + ph - 1) / ph, r.h)
    | _, false => (r.w, (r.w * ph + pw - 1) / pw)
  ⟨r.x + (r.w - w) / 2, r.y + (r.h - h) / 2, w, h⟩

/-- `contain` stays inside the box. -/
theorem imageDest_contain_inside (r : Rect) (f : ImageFill) (hf : f.fit = .contain) :
    let d := imageDest r f
    r.x ≤ d.x ∧ d.x + d.w ≤ r.x + r.w ∧ r.y ≤ d.y ∧ d.y + d.h ≤ r.y + r.h := by
  intro d
  by_cases hn : f.fit = .fill ∨ (f.width : Int) = 0 ∨ (f.height : Int) = 0 ∨ r.w ≤ 0 ∨ r.h ≤ 0
  · simp only [d, imageDest, hn, ↓reduceIte]; omega
  · simp only [d, imageDest, hn, ↓reduceIte]; simp only [hf]
    have hpw : (0 : Int) < f.width := by omega
    have hph : (0 : Int) < f.height := by omega
    have hw : 0 < r.w := by omega
    have hh : 0 < r.h := by omega
    by_cases hwide : r.w * f.height ≤ r.h * f.width
    · simp only [hwide, decide_true]
      have h1 : r.w * f.height / f.width ≤ r.h := Int.ediv_le_of_le_mul hpw hwide
      have h0 : 0 ≤ r.w * f.height / f.width :=
        (Int.ediv_nonneg_iff_of_pos hpw).mpr (Int.mul_nonneg (by omega) (by omega))
      generalize r.w * f.height / f.width = h at h0 h1
      omega
    · simp only [hwide, decide_false]
      have hwide' : r.h * f.width ≤ r.w * f.height := by omega
      have h1 : r.h * f.width / f.height ≤ r.w := Int.ediv_le_of_le_mul hph hwide'
      have h0 : 0 ≤ r.h * f.width / f.height :=
        (Int.ediv_nonneg_iff_of_pos hph).mpr (Int.mul_nonneg (by omega) (by omega))
      generalize r.h * f.width / f.height = w at h0 h1
      omega

/-- `cover` leaves no part of the box uncovered. -/
theorem imageDest_cover_covers (r : Rect) (f : ImageFill) (hf : f.fit = .cover) :
    let d := imageDest r f
    d.x ≤ r.x ∧ r.x + r.w ≤ d.x + d.w ∧ d.y ≤ r.y ∧ r.y + r.h ≤ d.y + d.h := by
  intro d
  by_cases hn : f.fit = .fill ∨ (f.width : Int) = 0 ∨ (f.height : Int) = 0 ∨ r.w ≤ 0 ∨ r.h ≤ 0
  · simp only [d, imageDest, hn, ↓reduceIte]; omega
  · simp only [d, imageDest, hn, ↓reduceIte]; simp only [hf]
    have hpw : (0 : Int) < f.width := by omega
    have hph : (0 : Int) < f.height := by omega
    by_cases hwide : r.w * f.height ≤ r.h * f.width
    · simp only [hwide, decide_true]
      have h1 : r.w ≤ (r.h * f.width + f.height - 1) / f.height :=
        (Int.le_ediv_iff_mul_le hph).mpr (by omega)
      generalize (r.h * f.width + f.height - 1) / f.height = w at h1
      omega
    · simp only [hwide, decide_false]
      have h1 : r.h ≤ (r.w * f.height + f.width - 1) / f.width :=
        (Int.le_ediv_iff_mul_le hpw).mpr (by omega)
      generalize (r.w * f.height + f.width - 1) / f.width = h at h1
      omega

/-- A box's own paint: its background and border (one `rect`, or one `shape` when it has a
shadow or continuous corners), then its host-drawn pixels, then its image. -/
def boxDraws (r : Rect) (s : Style) : List Draw :=
  (if s.shadow.isSome || (s.corner == .continuous && (s.background.isSome || s.border.isSome)) then
    [.shape r s.background s.radius s.border s.corner s.shadow]
   else if s.background.isSome || s.border.isSome then [.rect r s.background s.radius s.border]
   else []) ++
  (match s.paint with | some p => [.paint r p] | none => []) ++
  (match s.image with | some i => [.image r (imageDest r i) i.source] | none => [])

def halfAlpha (c : Color) : Color := { c with a := c.a / 2 }

/-- What a field paints inside its clip. -/
def fieldDraws (focus : Option ControlRef) (ts : TextStyle) (c : Control) (v : FieldView)
    (origin : Point) (caret : Rect) (sel : List Rect) : List Draw :=
  (if v.paintSelection then sel else []).map (fun s => .rect s (some (if focus == some c.ref then selectionColor else inactiveSelectionColor)) 0 none) ++
    (if v.text.isEmpty then
      (if v.placeholder.isEmpty then [] else [.text origin ts.font (v.placeholderColor.getD (halfAlpha ts.color)) v.placeholder])
    else (if v.secure then [] else v.colors.map fun span =>
      Draw.textColor span.start span.stop span.color) ++ [.text origin ts.font ts.color v.text]) ++
    (if v.paintSelection && focus == some c.ref && v.anchor == v.caret then [.rect caret (some ts.color) 0 none] else [])

mutual
/-- Draw commands for a laid tree, back to front. -/
def paint (focus : Option ControlRef) : Laid → List Draw
  | .box r _ s _ kids =>
    boxDraws r s ++
      (if s.clips then .pushClip r :: (paintAll focus s.scroll.isSome kids ++ [.popClip])
       else paintAll focus false kids)
  | .text r _ baseline ts content => [.text ⟨r.x, baseline⟩ ts.font ts.color content]
  | .field r _ s ts c v origin caret sel =>
    boxDraws r s ++ .pushClip (if v.clipToPadding then r.inset s.padding else r) ::
      (fieldDraws focus ts c v origin caret sel ++ [.popClip])

/-- Draw commands for a box's children, back to front. In a scroll box (`scrolled`), a child
whose visible part is empty paints nothing. -/
def paintAll (focus : Option ControlRef) (scrolled : Bool) : List Laid → List Draw
  | [] => []
  | l :: ls =>
    (if scrolled && !decide l.visible.nonempty then [] else paint focus l) ++
      paintAll focus scrolled ls
end

def controlNode (focus : Option ControlRef) (parent : Option Nat) (rect : Rect) (c : Control) :
    AxNode :=
  { control := some c.ref, role := c.role, rect, label := c.label, value := c.value, parent,
    focused := focus == some c.ref, selected := c.selected, checked := c.checked }

/-- A scroll box's own node. -/
def scrollNode (parent : Option Nat) (rect : Rect) : AxNode :=
  { control := none, role := .scrollArea, rect, label := "", parent }

mutual
/-- Append the accessibility nodes of a laid tree to `acc`; `parent` is the index of the
nearest enclosing control's or scroll box's node. -/
def axOf (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode) :
    Laid → Array AxNode
  | .box r clip s (some c) kids =>
    axAll focus (some acc.size)
      (acc.push { controlNode focus parent (r.inter clip) c with menu := ControlMenu.mark s.menu })
      kids
  | .box r clip s none kids =>
    if s.scroll.isSome then
      axAll focus (some acc.size) (acc.push (scrollNode parent (r.inter clip))) kids
    else axAll focus parent acc kids
  | .text r clip _ style content =>
    acc.push { control := none, role := .text, rect := r.inter clip,
               label := content, value := style.accessibilityValue, parent }
  | .field r clip s _ c v .. =>
    let value := if v.secure then "" else v.text
    acc.push { controlNode focus parent (r.inter clip) c with
               role := .textField, value, secure := v.secure, menu := ControlMenu.mark s.menu }

def axAll (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode) :
    List Laid → Array AxNode
  | [] => acc
  | l :: ls => axAll focus parent (axOf focus parent acc l) ls
end

mutual
/-- The text-input state of the first focused field. -/
def textInputOf (focus : Option ControlRef) : Laid → Option TextInput
  | .box _ _ _ _ kids => textInputAll focus kids
  | .text .. => none
  | .field r _ _ _ c v origin caret _ =>
    if focus == some c.ref then
      some { control := c.ref, rect := r, caret, text := v.text, textOrigin := origin,
             selection := (min v.anchor v.caret, max v.anchor v.caret), marked := v.marked,
             secure := v.secure }
    else none

def textInputAll (focus : Option ControlRef) : List Laid → Option TextInput
  | [] => none
  | l :: ls => (textInputOf focus l).orElse fun _ => textInputAll focus ls
end

/-- The canvas for a laid tree. The runtime fills in `cursor`. -/
def ofLaid (ui : UI) (l : Laid) : Canvas where
  size := ui.size
  draws := (paint (paintFocus ui) l).toArray
  ax := axOf ui.focus none #[] l
  textInput := textInputOf ui.focus l

end Frame

namespace Frame

/-! ## The accessibility tree has exactly the laid tree's controls -/

mutual
theorem axOf_controls (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (l : Laid) : (axOf focus parent acc l).toList.filterMap AxNode.control =
      acc.toList.filterMap AxNode.control ++ (l.controls).map Control.ref := by
  match l with
  | .box r clip s (some c) kids =>
    rw [axOf, axAll_controls]
    simp only [controlNode, Array.toList_push, List.filterMap_append, Option.some.injEq,
        List.filterMap_cons_some, List.filterMap_nil, List.append_assoc, List.cons_append,
        List.nil_append, Laid.controls, Option.toList_some, List.map_cons]
  | .box _ _ s none kids =>
    rw [axOf]
    split
    · rw [axAll_controls]
      simp only [scrollNode, Array.toList_push, List.filterMap_append, List.filterMap_cons_none,
        List.filterMap_nil, List.append_nil, Laid.controls, Option.toList_none, List.nil_append]
    · rw [axAll_controls]
      simp only [Laid.controls, Option.toList_none, List.nil_append]
  | .text .. => simp only [axOf, Array.toList_push, List.filterMap_append, List.filterMap_cons_none,
      List.filterMap_nil, List.append_nil, Laid.controls, List.map_nil]
  | .field .. => simp only [axOf, controlNode, Array.toList_push, List.filterMap_append,
      Option.some.injEq, List.filterMap_cons_some, List.filterMap_nil, Laid.controls, List.map_cons,
      List.map_nil]

theorem axAll_controls (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (ls : List Laid) : (axAll focus parent acc ls).toList.filterMap AxNode.control =
      acc.toList.filterMap AxNode.control ++ (Laid.controlsList ls).map Control.ref := by
  match ls with
  | [] => simp only [axAll, Laid.controlsList, List.map_nil, List.append_nil]
  | l :: ls =>
    rw [axAll, axAll_controls, axOf_controls]
    simp only [List.append_assoc, Laid.controlsList, List.map_append]
end

/-- **Presence reaches accessibility.** The controls in the frame's accessibility tree are
exactly the controls of the laid tree, in order. -/
theorem controls_ofLaid (ui : UI) (l : Laid) :
    (ofLaid ui l).ax.toList.filterMap AxNode.control = l.controls.map Control.ref := by
  simp only [ofLaid, axOf_controls, List.filterMap_nil, List.nil_append]

/-- A claim's control is in the accessibility tree iff it is in the laid tree. -/
theorem mem_ax_ofLaid (ui : UI) (l : Laid) (c : ControlRef) :
    (∃ n ∈ (ofLaid ui l).ax, n.control = some c) ↔ ∃ k ∈ l.controls, k.ref = c := by
  have h := congrArg (c ∈ ·) (controls_ofLaid ui l)
  simp only [List.mem_filterMap, List.mem_map, Array.mem_toList_iff] at h
  exact Iff.of_eq h

/-- **One node per control.** If the laid tree's controls have pairwise distinct refs (an app
invariant), so do the accessibility nodes': the host may key its elements by `ControlRef`. -/
theorem ax_refs_nodup (ui : UI) (l : Laid) (h : (l.controls.map Control.ref).Nodup) :
    ((ofLaid ui l).ax.toList.filterMap AxNode.control).Nodup := by
  rw [controls_ofLaid]; exact h

/-! ## Parents point backwards -/

/-- Every node's parent is an earlier node. -/
def ParentsOk (ax : Array AxNode) : Prop :=
  ∀ i (h : i < ax.size) p, ax[i].parent = some p → p < i

def ParentBelow (parent : Option Nat) (n : Nat) : Prop := ∀ p, parent = some p → p < n

theorem ParentsOk.push {ax : Array AxNode} {n : AxNode} (h : ParentsOk ax)
    (hn : ParentBelow n.parent ax.size) : ParentsOk (ax.push n) := by
  intro i hi p hp
  rw [Array.size_push] at hi
  by_cases hlt : i < ax.size
  · rw [Array.getElem_push_lt hlt] at hp
    exact h i hlt p hp
  · have : i = ax.size := by omega
    subst this
    rw [Array.getElem_push_eq] at hp
    exact hn p hp

mutual
theorem axOf_size (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (l : Laid) : acc.size ≤ (axOf focus parent acc l).size := by
  match l with
  | .box r clip s (some c) kids =>
    rw [axOf]; exact Nat.le_trans (by simp only [Array.size_push,
        Nat.le_add_right]) (axAll_size _ _ _ _)
  | .box _ _ s none kids =>
    rw [axOf]; split
    · exact Nat.le_trans (by simp only [Array.size_push, Nat.le_add_right]) (axAll_size _ _ _ _)
    · exact axAll_size ..
  | .text .. => simp only [axOf, Array.size_push, Nat.le_add_right]
  | .field .. => simp only [axOf, Array.size_push, Nat.le_add_right]

theorem axAll_size (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (ls : List Laid) : acc.size ≤ (axAll focus parent acc ls).size := by
  match ls with
  | [] => simp only [axAll, Std.le_refl]
  | l :: ls =>
    rw [axAll]
    exact Nat.le_trans (axOf_size focus parent acc l) (axAll_size ..)
end

theorem ParentBelow.mono {p : Option Nat} {n m : Nat} (h : ParentBelow p n) (hm : n ≤ m) :
    ParentBelow p m := fun q hq => Nat.lt_of_lt_of_le (h q hq) hm

mutual
theorem axOf_parents (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (l : Laid) (h : ParentsOk acc) (hp : ParentBelow parent acc.size) :
    ParentsOk (axOf focus parent acc l) := by
  match l with
  | .box r clip s (some c) kids =>
    rw [axOf]
    apply axAll_parents
    · exact h.push hp
    · intro q hq; simp only [Option.some.injEq] at hq; simp only [Array.size_push, hq,
        Nat.lt_add_one]
  | .box _ _ s none kids =>
    rw [axOf]; split
    · apply axAll_parents
      · exact h.push hp
      · intro q hq; simp only [Option.some.injEq] at hq; simp only [Array.size_push, hq,
          Nat.lt_add_one]
    · exact axAll_parents _ _ _ _ h hp
  | .text .. => exact h.push hp
  | .field .. => exact h.push hp

theorem axAll_parents (focus : Option ControlRef) (parent : Option Nat) (acc : Array AxNode)
    (ls : List Laid) (h : ParentsOk acc) (hp : ParentBelow parent acc.size) :
    ParentsOk (axAll focus parent acc ls) := by
  match ls with
  | [] => simpa [axAll] using h
  | l :: ls =>
    rw [axAll]
    exact axAll_parents _ _ _ _ (axOf_parents _ _ _ _ h hp) (hp.mono (axOf_size ..))
end

/-- Every accessibility node's parent comes before it, so the host can build the tree in one
pass. -/
theorem parent_lt_ofLaid (ui : UI) (l : Laid) : ParentsOk (ofLaid ui l).ax :=
  axOf_parents _ _ _ _ (fun i h => by simp only [List.size_toArray, List.length_nil,
      Nat.not_lt_zero] at h) (fun _ h => by simp only [reduceCtorEq] at h)

/-! ## Clips are balanced -/

/-- The clip stack depth after running `ds` from depth `d`; `none` if a `popClip` finds the
stack empty. -/
def clipDepth : Nat → List Draw → Option Nat
  | d, [] => some d
  | d, .pushClip _ :: ds => clipDepth (d + 1) ds
  | 0, .popClip :: _ => none
  | d + 1, .popClip :: ds => clipDepth d ds
  | d, .rect .. :: ds => clipDepth d ds
  | d, .text .. :: ds => clipDepth d ds
  | d, .textColor .. :: ds => clipDepth d ds
  | d, .shape .. :: ds => clipDepth d ds
  | d, .paint .. :: ds => clipDepth d ds
  | d, .image .. :: ds => clipDepth d ds

/-- Every `popClip` closes an earlier `pushClip`, and every `pushClip` is closed. -/
def Balanced (ds : List Draw) : Prop := clipDepth 0 ds = some 0

/-- Draws with no clip commands leave the depth alone. -/
def NoClip (ds : List Draw) : Prop := ∀ d ∈ ds, ∀ r, d ≠ .pushClip r ∧ d ≠ .popClip

theorem clipDepth_noClip {ds : List Draw} (h : NoClip ds) (d : Nat) (rest : List Draw) :
    clipDepth d (ds ++ rest) = clipDepth d rest := by
  induction ds with
  | nil => rfl
  | cons x xs ih =>
    have hx := h x List.mem_cons_self
    have ih := ih (fun y hy => h y (List.mem_cons_of_mem _ hy))
    cases x with
    | rect r f rad b => simpa [clipDepth] using ih
    | text o f c s => simpa [clipDepth] using ih
    | textColor a b c => simpa only [List.cons_append, clipDepth] using ih
    | shape r f rad b c sh => simpa [clipDepth] using ih
    | paint r p => simpa [clipDepth] using ih
    | image r d src => simpa [clipDepth] using ih
    | pushClip r => exact absurd rfl (hx r).1
    | popClip => exact absurd rfl (hx ⟨0, 0, 0, 0⟩).2

theorem noClip_boxDraws (r : Rect) (s : Style) : NoClip (boxDraws r s) := by
  unfold boxDraws NoClip
  intro d hd q
  simp only [List.mem_append] at hd
  rcases hd with (hd | hd) | hd
  · split at hd
    · simp only [List.mem_cons, List.not_mem_nil, or_false] at hd; subst hd
      simp only [ne_eq, reduceCtorEq, not_false_eq_true, and_self]
    · split at hd
      · simp only [List.mem_cons, List.not_mem_nil, or_false] at hd; subst hd
        simp only [ne_eq, reduceCtorEq, not_false_eq_true, and_self]
      · simp only [List.not_mem_nil] at hd
  all_goals
    split at hd
    · simp only [List.mem_cons, List.not_mem_nil, or_false] at hd; subst hd
      simp only [ne_eq, reduceCtorEq, not_false_eq_true, and_self]
    · simp only [List.not_mem_nil] at hd

theorem noClip_fieldDraws (focus : Option ControlRef) (ts : TextStyle) (c : Control)
    (v : FieldView) (o : Point) (caret : Rect) (sel : List Rect) :
    NoClip (fieldDraws focus ts c v o caret sel) := by
  unfold fieldDraws NoClip
  intro d hd r
  simp only [List.mem_append, List.mem_map] at hd
  rcases hd with (⟨s, _, rfl⟩ | hd) | hd
  · simp only [ne_eq, reduceCtorEq, not_false_eq_true, and_self]
  · split at hd
    · split at hd <;> simp_all only [String.isEmpty_iff, List.not_mem_nil, List.mem_cons, or_false,
        ne_eq, reduceCtorEq, not_false_eq_true, and_self]
    · split at hd <;> simp only [List.mem_append, List.mem_map, List.mem_cons,
        List.not_mem_nil, false_or, or_false] at hd
      · subst d; exact ⟨nofun, nofun⟩
      · rcases hd with ⟨_, _, rfl⟩ | rfl <;> exact ⟨nofun, nofun⟩
  · split at hd <;> simp_all only [Bool.and_eq_true, beq_iff_eq, List.mem_cons, List.not_mem_nil,
      or_false, ne_eq, reduceCtorEq, not_false_eq_true, and_self, not_and]

mutual
theorem clipDepth_paint (focus : Option ControlRef) (l : Laid) (d : Nat) (rest : List Draw) :
    clipDepth d (paint focus l ++ rest) = clipDepth d rest := by
  match l with
  | .box r _ s _ kids =>
    rw [paint, List.append_assoc, clipDepth_noClip (noClip_boxDraws r s)]
    split
    · simp only [List.cons_append, List.append_assoc, clipDepth]
      rw [clipDepth_paintAll]
      rfl
    · exact clipDepth_paintAll ..
  | .text .. => rfl
  | .field r _ s ts c v o caret sel =>
    rw [paint, List.append_assoc, clipDepth_noClip (noClip_boxDraws r s)]
    simp only [List.cons_append, List.append_assoc, clipDepth]
    rw [clipDepth_noClip (noClip_fieldDraws focus ts c v o caret sel)]
    rfl

theorem clipDepth_paintAll (focus : Option ControlRef) (sc : Bool) (ls : List Laid) (d : Nat)
    (rest : List Draw) : clipDepth d (paintAll focus sc ls ++ rest) = clipDepth d rest := by
  match ls with
  | [] => rfl
  | l :: ls =>
    rw [paintAll, List.append_assoc]
    split
    · rw [List.nil_append, clipDepth_paintAll]
    · rw [clipDepth_paint, clipDepth_paintAll]
end

/-- **Clips are balanced** in every frame `ofLaid` builds. -/
theorem balanced_ofLaid (ui : UI) (l : Laid) : Balanced (ofLaid ui l).draws.toList := by
  have := clipDepth_paint (paintFocus ui) l 0 []
  simpa [Balanced, ofLaid, clipDepth] using this

end Frame

end Cairn
