module

public import Sheet.Formula.Syntax

/-! Exact scalar and aggregate semantics. The resolver supplies all cell values. -/

@[expose] public section
namespace Sheet.Formula

inductive Value where
  | blank
  | number (q : Rat)
  | error (e : Error)
deriving Repr, BEq, DecidableEq

def Value.display : Value → String
  | .blank => ""
  | .number q => toString q
  | .error e => e.display

mutual
  /-- Direct reads in source order, retaining multiplicity and expanding ranges. -/
  def dependencies : Expr → List Pos
    | .literal _ => []
    | .ref p => [p]
    | .sign _ e => dependencies e
    | .binary _ a b => dependencies a ++ dependencies b
    | .call _ args => argDeps args

  def argDeps : List Expr → List Pos
    | [] => []
    | a :: rest => dependencies a ++ argDeps rest
end

def fits (bits : Nat) (q : Rat) : Bool :=
  q.num.natAbs.log2 < bits && q.den.log2 < bits

/-- Limit the growth of reduced results, including each running sum. -/
def checked (bits : Nat) (q : Rat) : Value :=
  if fits bits q then .number q else .error .limit

def Value.scalar : Value → Except Error Rat
  | .error e => .error e
  | .blank => .ok 0
  | .number q => .ok q

def signed (negative : Bool) (v : Value) : Value :=
  match v.scalar with
  | .error e => .error e
  | .ok q => .number (if negative then -q else q)

def binary (bits : Nat) (op : Op) (left right : Value) : Value :=
  match left.scalar, right.scalar with
  | .error e, _ | _, .error e => .error e
  | .ok a, .ok b =>
    match op with
    | .add => checked bits (a + b)
    | .sub => checked bits (a - b)
    | .mul => checked bits (a * b)
    | .div => if b = 0 then .error .divZero else checked bits (a / b)

/-- Aggregates skip blank arguments. Even COUNT propagates errors. -/
def aggregate (bits : Nat) (fn : Function) (values : List Value) : Value := Id.run do
  let mut n := 0
  let mut acc : Rat := 0
  for v in values do
    match v with
    | .error e => return .error e
    | .blank => continue
    | .number q =>
      match fn with
      | .count => pure ()
      | .min => acc := if n == 0 then q else min acc q
      | .max => acc := if n == 0 then q else max acc q
      | .sum | .average =>
        acc := acc + q
        if !fits bits acc then return .error .limit
      n := n + 1
  match fn with
  | .count => return .number n
  | .average => return binary bits .div (.number acc) (.number n)
  | _ => return .number acc

def defaultBits := 8192

mutual
  def evalWith (bits : Nat) (lookup : Pos → Value) : Expr → Value
    | .literal q => .number q
    | .ref p => lookup p
    | .sign neg e => signed neg (evalWith bits lookup e)
    | .binary op a b => binary bits op (evalWith bits lookup a) (evalWith bits lookup b)
    | .call fn args => aggregate bits fn (evalArgs bits lookup args)

  def evalArgs (bits : Nat) (lookup : Pos → Value) : List Expr → List Value
    | [] => []
    | a :: rest => evalWith bits lookup a :: evalArgs bits lookup rest
end

def eval (lookup : Pos → Value) (e : Expr) : Value := evalWith defaultBits lookup e

/-- The reported reads suffice for every expression, including nested functions. -/
theorem evalWith_congr (bits : Nat) (f g : Pos → Value) (e : Expr)
    (h : ∀ p ∈ dependencies e, f p = g p) : evalWith bits f e = evalWith bits g e := by
  induction e using Expr.rec
    (motive_2 := fun args => (∀ p ∈ argDeps args, f p = g p) →
      evalArgs bits f args = evalArgs bits g args) with
  | literal => rfl
  | ref p => exact h p (by simp only [dependencies, List.mem_singleton])
  | sign _ _ ih => rw [evalWith, evalWith, ih h]
  | binary op a b ha hb =>
    simp only [dependencies, List.mem_append] at h
    rw [evalWith, evalWith, ha (fun p hp => h p (.inl hp)), hb (fun p hp => h p (.inr hp))]
  | call _ _ ih => rw [evalWith, evalWith, ih h]
  | nil => rfl
  | cons a rest ha hr =>
    rename_i h
    simp only [argDeps, List.mem_append] at h
    rw [evalArgs, evalArgs, ha (fun p hp => h p (.inl hp)), hr (fun p hp => h p (.inr hp))]

theorem eval_div_zero (f : Pos → Value) (a b : Expr) (q : Rat)
    (ha : eval f a = .number q) (hb : eval f b = .number 0) :
    eval f (.binary .div a b) = .error .divZero := by
  unfold eval at *
  rw [evalWith, ha, hb]
  simp only [binary, Value.scalar, ↓reduceIte]

theorem eval_div (f : Pos → Value) (a b : Expr) (x y : Rat)
    (ha : eval f a = .number x) (hb : eval f b = .number y) (hy : y ≠ 0) :
    eval f (.binary .div a b) = checked defaultBits (x / y) := by
  unfold eval at *
  rw [evalWith, ha, hb]
  simp only [binary, Value.scalar, ↓reduceIte, hy]

end Sheet.Formula
