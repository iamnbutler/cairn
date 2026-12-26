module

public import Sheet.Formula.Eval

/-! Recalculate a snapshot. Input strings stay with the caller, including invalid drafts. -/

namespace Sheet.Formula

public def ofWorksheet (w : Worksheet) (p : Pos) : String :=
  ((w.get p).map toString).getD ""

public structure Results where
  cells : Vector (Vector Value colCount) rowCount
deriving BEq, Repr

public def Results.get (r : Results) (p : Pos) : Value :=
  r.cells[p.row.val][p.col.val]

-- A budget follows the largest authored integer reachable from this cell. A
-- computed result never raises it, even if the next formula squares that result.
private inductive Slot where
  | pending (e : Expr)
  | visiting
  | done (value : Value) (bits : Nat)

private def Slot.value : Slot → Value
  | .pending _ => .error .limit
  | .visiting => .error .cycle
  | .done v _ => v

private def Slot.bits : Slot → Nat
  | .done _ n => n
  | _ => defaultBits

private def prepare (s : String) : Slot :=
  if s.isEmpty then .done .blank defaultBits
  else if s.startsWith "=" then
    match parse s with
    | .error err => .done (.error err) defaultBits
    | .ok e => .pending e
  else
    match parseInteger s with
    | .error _ =>
      match amount? s with
      | none => .done (.error .parse) defaultBits
      | some q => .done (.number q) (max defaultBits (4 * (max q.num.natAbs q.den).log2 + 4))
    | .ok n => .done (.number n) (max defaultBits (4 * (n.natAbs.log2 + 1)))

private abbrev Table := Vector (Vector Slot colCount) rowCount

private def read (t : Table) (p : Pos) := t[p.row.val][p.col.val]

private def write (t : Table) (p : Pos) (s : Slot) : Table :=
  t.set p.row.val (t[p.row.val].set p.col.val s)

private def finish (t : Table) (e : Expr) (deps : List Pos) : Slot :=
  let lookup := fun p => (read t p).value
  let bits := deps.foldl (fun n p => max n (read t p).bits) defaultBits
  let v := if deps.any (fun p => decide (lookup p = .error .cycle)) then .error .cycle
    else evalWith bits lookup e
  .done v bits

-- The depth guard counts newly opened formulas on a single path. Siblings
-- share completed results, and repeated references consume no extra depth.
private def resolve : Nat → Table → Pos → Table
  | 0, t, _ => t
  | fuel + 1, t, p =>
    match read t p with
    | .pending e =>
      let deps := dependencies e
      let next := deps.foldl (resolve fuel) (write t p .visiting)
      write next p (finish next e deps)
    | _ => t

private def start (source : Pos → String) : Table :=
  .ofFn fun r => .ofFn fun c => prepare (source ⟨r, c⟩)

public def recalc (source : Pos → String) : Results :=
  let ready := positions.foldl (resolve (rowCount * colCount)) (start source)
  ⟨ready.map (·.map Slot.value)⟩

private theorem read_write (t : Table) (p : Pos) (s : Slot) :
    read (write t p s) p = s := by
  simp only [read, write, Vector.getElem_set_self]

private theorem read_other (t : Table) (p q : Pos) (s : Slot) (h : p ≠ q) :
    read (write t q s) p = read t p := by
  unfold read write
  by_cases hr : q.row.val = p.row.val
  · have hc : q.col.val ≠ p.col.val := by
      intro hc
      exact h (by cases p; cases q; congr 1 <;> exact Fin.ext (by first | exact hr.symm | exact hc.symm))
    rw [Vector.getElem_set, ite_eq_left hr, Vector.getElem_set_ne _ _ hc]
    simp only [hr]
  · rw [Vector.getElem_set_ne _ _ hr]

private theorem fold_keeps (step : Table → Pos → Table) (p : Pos) (P : Slot → Prop)
    (hs : ∀ t q, P (read t p) → P (read (step t q) p)) (ps : List Pos) (t : Table)
    (h : P (read t p)) : P (read (ps.foldl step t) p) := by
  induction ps generalizing t with
  | nil => exact h
  | cons q _ ih => exact ih _ (hs t q h)

-- At its own position the only completed transition is from the original
-- expression to its result, computed with that position marked as visiting.
private def Closed (p : Pos) (P : Slot → Prop) : Prop :=
  ∀ e, P (.pending e) → ∀ t, read t p = .visiting → P (finish t e (dependencies e))

private theorem resolve_keeps (fuel : Nat) (p : Pos) (P : Slot → Prop) (closed : Closed p P)
    (t : Table) (q : Pos) (h : P (read t p)) : P (read (resolve fuel t q) p) := by
  induction fuel generalizing t q P with
  | zero => exact h
  | succ fuel ih =>
    rw [resolve]
    split
    next e he =>
      by_cases hp : p = q
      · subst q
        rw [read_write]
        apply closed e (he ▸ h)
        exact fold_keeps _ p (· = .visiting) (ih (· = .visiting) (by intro _ h; cases h)) _ _ (read_write ..)
      · rw [read_other _ _ _ _ hp]
        apply fold_keeps _ p P (ih P closed)
        rwa [read_other _ _ _ _ hp]
    next => exact h

private theorem read_start (source : Pos → String) (p : Pos) :
    read (start source) p = prepare (source p) := by
  simp only [read, start, Vector.getElem_ofFn]

private theorem result_eq (source : Pos → String) (p : Pos) :
    (recalc source).get p =
      (read (positions.foldl (resolve (rowCount * colCount)) (start source)) p).value := by
  simp only [recalc, Results.get, Vector.getElem_map, start, read]

private theorem recalc_done (source : Pos → String) (p : Pos) (v : Value) (n : Nat)
    (h : prepare (source p) = .done v n) : (recalc source).get p = v := by
  have hs : read (start source) p = .done v n := (read_start ..).trans h
  have keep := resolve_keeps (rowCount * colCount) p (· = .done v n) (by intro _ h; cases h)
  have eq : read (positions.foldl (resolve (rowCount * colCount)) (start source)) p = .done v n :=
    fold_keeps _ p (· = .done v n) keep positions _ hs
  rw [result_eq, eq]
  rfl

public theorem recalc_blank (source : Pos → String) (p : Pos) (h : source p = "") :
    (recalc source).get p = .blank := by
  apply recalc_done source p _ defaultBits
  rw [h]
  rfl

public theorem recalc_integer (source : Pos → String) (p : Pos) (n : Int)
    (hne : (source p).isEmpty = false) (hf : (source p).startsWith "=" = false)
    (h : parseInteger (source p) = .ok n) :
    (recalc source).get p = .number n := by
  apply recalc_done source p _ (max defaultBits (4 * (n.natAbs.log2 + 1)))
  simp only [prepare, hne, hf, h, Bool.false_eq_true, ↓reduceIte]

public theorem recalc_error (source : Pos → String) (p : Pos) (err : Error)
    (hne : (source p).isEmpty = false) (hf : (source p).startsWith "=" = true)
    (h : parse (source p) = .error err) :
    (recalc source).get p = .error err := by
  apply recalc_done source p _ defaultBits
  simp only [prepare, hne, hf, h, Bool.false_eq_true, ↓reduceIte]

private theorem finish_self (t : Table) (e : Expr) (p : Pos)
    (hp : read t p = .visiting) (h : p ∈ dependencies e) :
    (finish t e (dependencies e)).value = .error .cycle := by
  have cycle : (dependencies e).any (fun q => decide ((read t q).value = .error .cycle)) = true :=
    List.any_eq_true.mpr ⟨p, h, by simp only [hp, Slot.value, decide_true]⟩
  simp only [finish, cycle, ↓reduceIte]
  rfl

private theorem resolve_self (fuel : Nat) (p : Pos) (t : Table) (e : Expr)
    (h : read t p = .pending e) (hp : p ∈ dependencies e) :
    (read (resolve (fuel+1) t p) p).value = .error .cycle := by
  rw [resolve, h]
  simp only [read_write]
  apply finish_self _ _ p _ hp
  exact fold_keeps _ p (· = .visiting)
    (resolve_keeps fuel p (· = .visiting) (by intro _ h; cases h)) _ _ (read_write ..)

/-- A direct self-read, including one expanded from a range, always reports a cycle,
even if first visited while evaluating another formula or alongside another error. -/
public theorem recalc_self (source : Pos → String) (p : Pos) (e : Expr)
    (hne : (source p).isEmpty = false) (hf : (source p).startsWith "=" = true)
    (h : parse (source p) = .ok e) (hp : p ∈ dependencies e) :
    (recalc source).get p = .error .cycle := by
  have hs : read (start source) p = .pending e := by
    simp only [read_start, prepare, hne, hf, h, Bool.false_eq_true, ↓reduceIte]
  have hm : p ∈ positions := by
    unfold positions
    exact List.mem_flatMap.mpr ⟨p.row, List.mem_finRange _, List.mem_map.mpr ⟨p.col, List.mem_finRange _, rfl⟩⟩
  obtain ⟨before, after, hpos⟩ := List.append_of_mem hm
  let step := resolve (rowCount * colCount)
  let seen := before.foldl step (start source)
  let P := fun s : Slot => s = .pending e ∨ s.value = .error .cycle
  have closed : Closed p P := by
    intro a ha t ht
    rcases ha with he | bad
    · cases he
      exact .inr (finish_self t _ p ht hp)
    · cases bad
  have first : P (read seen p) :=
    fold_keeps step p P (resolve_keeps _ p P closed) _ _ (.inl hs)
  have keeps := resolve_keeps (rowCount * colCount) p (fun s => s.value = .error .cycle)
    (by intro _ h; cases h)
  have here : (read (step seen p) p).value = .error .cycle := by
    rcases first with he | done
    · exact resolve_self (rowCount * colCount - 1) p seen e he hp
    · exact keeps seen p done
  rw [result_eq, hpos, List.foldl_append, List.foldl_cons]
  exact fold_keeps step p (fun s => s.value = .error .cycle) keeps after _ here

end Sheet.Formula
