module

public import Sheet.Block

/-! A fixed worksheet. The only writes are a single integer and a rectangular paste.
Both start at the top-left of the selection and commit one snapshot. -/

@[expose] public section

namespace Sheet

abbrev rowCount := 16
abbrev colCount := 8

/-- Zero-based. Use `Pos.ofNat?` for coordinates from an event. -/
structure Pos where
  row : Fin rowCount
  col : Fin colCount
deriving Repr, BEq, DecidableEq

def Pos.ofNat? (row col : Nat) : Option Pos :=
  if h : row < rowCount ∧ col < colCount then some ⟨⟨row, h.1⟩, ⟨col, h.2⟩⟩ else none

/-- Inclusive corners, retaining the direction of a drag. -/
structure Selection where
  anchor : Pos
  focus : Pos
deriving Repr, BEq, DecidableEq

def Selection.origin (s : Selection) : Pos :=
  ⟨min s.anchor.row s.focus.row, min s.anchor.col s.focus.col⟩

def Selection.contains (s : Selection) (p : Pos) : Bool :=
  s.origin.row ≤ p.row && p.row ≤ max s.anchor.row s.focus.row &&
  s.origin.col ≤ p.col && p.col ≤ max s.anchor.col s.focus.col

structure Worksheet where
  cells : Vector (Vector (Option Int) colCount) rowCount :=
    .replicate rowCount (.replicate colCount none)
  selection : Selection := ⟨⟨0, 0⟩, ⟨0, 0⟩⟩
deriving Repr, BEq, DecidableEq

def Worksheet.get (w : Worksheet) (p : Pos) : Option Int :=
  w.cells[p.row.val][p.col.val]

/-- Recompute from the live cells. A blank contributes zero. -/
def Worksheet.total (w : Worksheet) : Int :=
  w.cells.foldl (fun acc row => row.foldl (fun n cell => n + cell.getD 0) acc) 0

abbrev Block.Fits (b : Block) (o : Pos) : Prop :=
  o.row.val + b.height ≤ rowCount ∧ o.col.val + b.width ≤ colCount

abbrev Block.Covers (b : Block) (o p : Pos) : Prop :=
  o.row.val ≤ p.row.val ∧ p.row.val < o.row.val + b.height ∧
  o.col.val ≤ p.col.val ∧ p.col.val < o.col.val + b.width

def Block.range (b : Block) (o : Pos) (fits : b.Fits o) : Selection :=
  ⟨o, ⟨⟨o.row.val + b.height - 1, by have := b.tall; omega⟩,
       ⟨o.col.val + b.width - 1, by have := b.wide; omega⟩⟩⟩

/-- Materialize a finite new grid. No chain of lookup closures holds older worksheets alive. -/
def Worksheet.write (w : Worksheet) (b : Block) (fits : b.Fits w.selection.origin) : Worksheet :=
  let o := w.selection.origin
  let cells := Vector.ofFn fun r => Vector.ofFn fun c =>
    let p : Pos := ⟨r, c⟩
    if h : b.Covers o p then
      some b.values[p.row.val - o.row.val][p.col.val - o.col.val]
    else w.get p
  ⟨cells, b.range o fits⟩

structure State where
  current : Worksheet := {}
  past : List Worksheet := []
  future : List Worksheet := []
deriving Repr, BEq, DecidableEq

inductive Action where
  | select (anchor focus : Pos)
  | edit (text : String)
  | paste (tsv : String)
  | undo
  | redo
deriving Repr, BEq, DecidableEq

/-- A rejected input can be explained without putting the error in the undoable state. -/
structure Result where
  state : State
  error : Option Error := none
deriving Repr, BEq, DecidableEq

def historyLimit := 32

def State.commit (s : State) (input : Except Error Block) : Result :=
  match input with
  | .error e => ⟨s, some e⟩
  | .ok b =>
    if h : b.Fits s.current.selection.origin then
      ⟨⟨s.current.write b h, s.current :: s.past.take (historyLimit - 1), []⟩, none⟩
    else ⟨s, some .overflow⟩

/-- Selection alone leaves both stacks intact. Only a successful write clears redo. -/
def update (s : State) : Action → Result
  | .select a f => ⟨{ s with current.selection := ⟨a, f⟩ }, none⟩
  | .edit text => s.commit ((parseInteger text).map Block.single)
  | .paste tsv => s.commit (parseTSV tsv)
  | .undo =>
    match s.past with
    | [] => ⟨s, none⟩
    | w :: rest => ⟨⟨w, rest, s.current :: s.future⟩, none⟩
  | .redo =>
    match s.future with
    | [] => ⟨s, none⟩
    | w :: rest => ⟨⟨w, s.current :: s.past, rest⟩, none⟩

/-! Theorems about the entry point an app calls. In particular, rejection preserves both
history stacks, and the write postcondition specifies every destination value. -/

theorem paste_invalid (s : State) (text : String) (e : Error) (bad : parseTSV text = .error e) :
    update s (.paste text) = ⟨s, some e⟩ := by
  simp only [update, bad, State.commit]

theorem edit_invalid (s : State) (text : String) (e : Error) (bad : parseInteger text = .error e) :
    update s (.edit text) = ⟨s, some e⟩ := by
  simp only [update, bad, Except.map, State.commit]

theorem paste_overflow (s : State) (text : String) (b : Block) (parsed : parseTSV text = .ok b)
    (over : ¬ b.Fits s.current.selection.origin) :
    update s (.paste text) = ⟨s, some .overflow⟩ := by
  simp only [update, parsed, State.commit, dite_eq_right over]

theorem paste_fits (s : State) (text : String) (b : Block) (parsed : parseTSV text = .ok b)
    (fits : b.Fits s.current.selection.origin) :
    (update s (.paste text)).error = none ∧
    (update s (.paste text)).state.current = s.current.write b fits := by
  simp only [update, parsed, State.commit, dite_eq_left fits, and_self]

theorem paste_selection (s : State) (text : String) (b : Block) (parsed : parseTSV text = .ok b)
    (fits : b.Fits s.current.selection.origin) (p : Pos) :
    (update s (.paste text)).state.current.selection.contains p ↔
      b.Covers s.current.selection.origin p := by
  rw [(paste_fits s text b parsed fits).2]
  have := b.tall
  have := b.wide
  simp only [Worksheet.write, Block.range, Selection.contains, Selection.origin, Bool.and_eq_true,
    decide_eq_true_eq, Fin.le_def, Fin.val_min, Fin.val_max, Block.Covers]
  omega

theorem paste_inside (s : State) (text : String) (b : Block) (parsed : parseTSV text = .ok b)
    (fits : b.Fits s.current.selection.origin) (p : Pos)
    (inside : b.Covers s.current.selection.origin p) :
    (update s (.paste text)).state.current.get p =
      some b.values[p.row.val - s.current.selection.origin.row.val][p.col.val - s.current.selection.origin.col.val] := by
  rw [(paste_fits s text b parsed fits).2]
  simp only [Worksheet.get, Worksheet.write, Vector.getElem_ofFn, dite_eq_left inside]

theorem paste_outside (s : State) (text : String) (b : Block) (parsed : parseTSV text = .ok b)
    (p : Pos) (outside : ¬ b.Covers s.current.selection.origin p) :
    (update s (.paste text)).state.current.get p = s.current.get p := by
  by_cases fits : b.Fits s.current.selection.origin
  · rw [(paste_fits s text b parsed fits).2]
    simp only [Worksheet.get, Worksheet.write, Vector.getElem_ofFn, dite_eq_right outside]
  · rw [paste_overflow s text b parsed fits]

theorem edit_get (s : State) (text : String) (n : Int) (parsed : parseInteger text = .ok n)
    (p : Pos) :
    (update s (.edit text)).state.current.get p =
      if p = s.current.selection.origin then some n else s.current.get p := by
  have fits : (Block.single n).Fits s.current.selection.origin := by
    simp only [Block.Fits, Block.single]
    omega
  simp only [update, parsed, Except.map, State.commit, dite_eq_left fits,
    Worksheet.get, Worksheet.write, Vector.getElem_ofFn]
  have covers : (Block.single n).Covers s.current.selection.origin p ↔
      p = s.current.selection.origin := by
    generalize s.current.selection.origin = o
    cases o
    cases p
    simp only [Block.Covers, Block.single, Pos.mk.injEq, Fin.ext_iff]
    omega
  split
  · rename_i h
    rw [ite_eq_left (covers.mp h)]
    simp only [covers.mp h, Nat.sub_self]
    rfl
  · rename_i h
    rw [ite_eq_right (mt covers.mpr h)]

theorem undo_paste (s : State) (text : String) (ok : (update s (.paste text)).error = none) :
    (update (update s (.paste text)).state .undo).state.current = s.current := by
  cases parsed : parseTSV text with
  | error e =>
    rw [paste_invalid s text e parsed] at ok
    contradiction
  | ok b =>
    by_cases fits : b.Fits s.current.selection.origin
    · simp only [update, parsed, State.commit, dite_eq_left fits]
    · rw [paste_overflow s text b parsed fits] at ok
      contradiction

theorem redo_undo (s : State) (hasPast : s.past ≠ []) :
    (update (update s .undo).state .redo).state = s := by
  cases s with
  | mk w past future =>
    cases past with
    | nil => contradiction
    | cons => rfl

theorem rejected (s : State) (a : Action) (e : Error) (bad : (update s a).error = some e) :
    (update s a).state = s := by
  cases a <;> simp only [update, State.commit] at bad ⊢ <;>
    grind only

theorem history_bounded (s : State) (a : Action)
    (bounded : s.past.length + s.future.length ≤ historyLimit) :
    let next := (update s a).state
    next.past.length + next.future.length ≤ historyLimit := by
  cases a <;> simp only [update, State.commit] <;>
    repeat first | exact bounded | split
  all_goals simp only [List.length_cons, List.length_nil, List.length_take, historyLimit, *] at bounded ⊢
  all_goals omega

end Sheet
