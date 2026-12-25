module

public import Cairn

/-! A test-only 16 × 8 grid. The same app runs under Lean and through HostView in
`make drag-check`. Like Claims.Tests, it stays outside the ledger roots and the
shared library. Cell keys and column indices start at zero. -/

@[expose] public section
namespace Cairn.DragTest
open Claims

structure Grid where
  widths : Vector Nat 8 := .replicate 8 104
  base : Nat := 0
  anchor : Nat := 0
  endpoint : Nat := 0
  presses : Nat := 0
  doubles : Nat := 0
  last : Option Drag := none
deriving BEq

def Grid.width (s : Grid) (i : Nat) := if h : i < 8 then s.widths[i] else 0

def inside (a b k : Nat) : Bool :=
  min (a / 8) (b / 8) ≤ k / 8 && k / 8 ≤ max (a / 8) (b / 8) &&
  min (a % 8) (b % 8) ≤ k % 8 && k % 8 ≤ max (a % 8) (b % 8)

theorem reverse_range (a b k : Nat) : inside a b k = inside b a k := by
  simp only [inside, Nat.min_comm, Nat.max_comm]

place ^9200 grid "Grid" where
  does "Shows 128 values with adjustable columns."

def cellRef (k : Nat) : ControlRef := ⟨9201, k⟩

/-- A gap, header or excursion outside keeps the last cell reached this gesture. -/
def destination (s : Grid) (k : Nat) (d : Drag) : Nat :=
  match d.hit with
  | some ⟨9201, i⟩ => if i < 128 then i else k
  | _ => if d.first then k else s.endpoint

move ^9201 selectCells (s : Grid) (k : Nat) "Select cells" in ^9200 where
  does "Activate one cell or drag across cells."
  sees "The inclusive range starts at the down cell and reaches the current cell."
  enabled := k < 128
  on press
    apply := { s with anchor := k, endpoint := k, presses := s.presses + 1, last := none }
    post t := t.anchor = k ∧ t.endpoint = k ∧ t.presses = s.presses + 1
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩
  on doublePress
    apply := { s with anchor := k, endpoint := k, doubles := s.doubles + 1, last := none }
    post t := t.anchor = k ∧ t.endpoint = k ∧ t.doubles = s.doubles + 1
    sound := by intro s k _; exact ⟨rfl, rfl, rfl⟩
  on drag (d : Drag)
    apply := { s with anchor := k, endpoint := destination s k d, last := some d }
    post t := t.anchor = k ∧ t.widths = s.widths ∧
      ∀ i, d.hit = some (cellRef i) → i < 128 → t.endpoint = i
    sound := by
      intro s k d _
      refine ⟨rfl, rfl, ?_⟩
      intro i hit valid
      simp only [apply, destination, hit, cellRef, valid, ↓reduceIte]

/-- Transfer width between neighbours. Remember the original width on the first
sample, so reversing away from a clamp works even if the handle has moved. -/
def resize (s : Grid) (k : Nat) (d : Drag) : Grid :=
  let base := if d.first then s.width k else s.base
  let total := s.width k + s.width (k + 1)
  let left := max 56 (min (total - 56) ((base : Int) + d.dx).toNat)
  let widths := Vector.ofFn fun i : Fin 8 =>
    if i.val = k then left else if i.val = k + 1 then total - left else s.widths[i.val]
  { s with base, widths, last := some d }

move ^9202 divider (s : Grid) (k : Nat) "Resize adjacent columns" in ^9200 where
  does "Drag a divider between two column headings."
  sees "Both columns keep at least 56 pixels and together occupy the same width."
  enabled := k + 1 < 8 && 112 ≤ s.width k + s.width (k + 1)
  on drag (d : Drag)
    apply := resize s k d
    post t := 56 ≤ t.width k ∧ 56 ≤ t.width (k + 1) ∧
      t.width k + t.width (k + 1) = s.width k + s.width (k + 1) ∧
      ∀ j, j ≠ k → j ≠ k + 1 → t.width j = s.width j
    sound := by
      intro s k d h
      simp only [enabled, Bool.and_eq_true, decide_eq_true_eq] at h
      have hk : k < 8 := by omega
      have hne : k + 1 ≠ k := by omega
      unfold post apply resize
      unfold Grid.width at h ⊢
      simp only [h.1, hk, ↓reduceDIte, Vector.getElem_ofFn, hne, ↓reduceIte] at h ⊢
      refine ⟨by omega, by omega, by omega, ?_⟩
      intro j hj hj'
      by_cases h : j < 8
      · simp only [h, ↓reduceDIte, hj, hj', ↓reduceIte]
      · simp only [h, ↓reduceDIte]

def machine : Machine Grid := { init := {}, moves := moves% }

def ink : Color := ⟨36, 53, 68, 255⟩
def green : Color := ⟨13, 107, 89, 255⟩
def wash : Color := ⟨241, 245, 248, 255⟩
def mint : Color := ⟨215, 241, 232, 255⟩
def paper : Color := ⟨255, 255, 255, 255⟩

def label (str : String) (color := ink) (weight := 500) (size := 14) : Node :=
  .text { color, font := { size, weight, tabular := true } } str

def letter (c : Nat) := String.singleton (Char.ofNat ('A'.toNat + c))
def address (k : Nat) := letter (k % 8) ++ toString (k / 8 + 1)

def tile (w : Nat) (bg : Color) : Style :=
  { width := .fixed w, height := .fill, justify := .center, align := .center,
    clip := true, background := some bg }

def heading (s : Grid) (ui : UI) (c : Nat) : Node :=
  let ref : ControlRef := ⟨9202, c⟩
  let hot := ui.hover == some ref || ui.pressed == some ref
  .box { tile (s.width c) wash with axis := .row } none <|
    [.box { width := .fill, height := .fill, justify := .center, align := .center } none
      [label (letter c) ink 650]] ++
    if c == 7 then [] else
      [.box (tile 10 (if hot then mint else wash))
        (some { ref, label := "Resize " ++ letter c, drag := true, role := .group })
        [.box { width := .fixed 2, height := .fixed 16,
                background := some (if hot then green else ⟨162, 176, 188, 255⟩) } none []]]

def cell (s : Grid) (k : Nat) : Node :=
  let selected := inside s.anchor s.endpoint k
  let value := toString (100 + (k * 73 + 14) % 850)
  let border := if s.anchor == k then some ⟨2, green⟩ else none
  .box { tile (s.width (k % 8)) (if selected then mint else paper) with
           border, align := .finish, padding := ⟨0, 12, 0, 0⟩ }
    (some { ref := cellRef k, label := address k, value, selected, drag := true })
    [label value (if selected then green else ink)]

def view (s : Grid) (ui : UI) : Node :=
  let row := fun h xs => Node.box { width := .fill, height := h, axis := .row, gap := 1 } none xs
  let head := row (.fixed 32) (.box (tile 46 wash) none [] ::
    (List.range 8).map (heading s ui))
  let rows := (List.range 16).map fun r =>
    row .fill (.box (tile 46 wash) none [label (toString (r+1)) ink 600 13] ::
      (List.range 8).map fun c => cell s (r * 8 + c))
  let range := if s.anchor == s.endpoint then address s.anchor
    else address s.anchor ++ " → " ++ address s.endpoint
  let title : Node :=
    .box { axis := .row, width := .fill, height := .fixed 48,
           justify := .stretch, align := .center, padding := ⟨0, 16, 0, 16⟩,
           background := some paper } none
      [label "Inventory" ink 700 19, label range green 650 15]
  .box { width := .fill, height := .fill, gap := 1, background := some ⟨215, 224, 230, 255⟩ }
    none (title :: head :: rows)

def app := machine.toApp [.window 9200 "Inventory" view] (claims%)

def cfg : Runtime.Config := { metrics := TextMetrics.host }

@[export cairn_app_init]
def appInit (w h sc : UInt32) := Runtime.initState app cfg w h sc

@[export cairn_app_step]
def appStep (s : Runtime.State Grid) (events : ByteArray) :=
  Runtime.stepBytes app cfg Frame.boundary s events

@[export cairn_app_frame]
def appFrame (s : Runtime.State Grid) := Runtime.frameBytes Frame.boundary s

end Cairn.DragTest
