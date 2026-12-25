module

public import Sheet

/-! Internal worksheet format v1. Five bytes give the version (1), then the anchor
and focus (row, column each, zero-based). All 16 × 8 cells follow in row-major order.
Each is a shortest big-endian base-128 integer, high bit set on nonfinal bytes.
Blank is 0. Integers use zigzag plus one (0, −1, 1, −2, … become 1, 2, 3, 4, …). -/

namespace Sheet.Codec

private abbrev Bytes := List UInt8

-- Prepend the continuation bytes, working from the least significant digit up.
private def putHigh (n : Nat) (tail : Bytes) : Bytes :=
  if n = 0 then tail
  else putHigh (n / 128) (UInt8.ofNatLT (128 + n % 128) (by change _ < 256; omega) :: tail)
termination_by n
decreasing_by omega

private def putNat (n : Nat) : Bytes :=
  putHigh (n / 128) [UInt8.ofNatLT (n % 128) (by change _ < 256; omega)]

private def readNat (acc : Nat) : Bytes → Option (Nat × Bytes)
  | [] => none
  | b :: rest =>
    if b.toNat < 128 then some (128 * acc + b.toNat, rest)
    else if acc = 0 ∧ b.toNat = 128 then none  -- redundant leading zero
    else readNat (128 * acc + (b.toNat - 128)) rest

private theorem readHigh (n : Nat) (tail rest : Bytes) :
    readNat 0 (putHigh n tail ++ rest) = readNat n (tail ++ rest) := by
  induction n using Nat.strongRecOn generalizing tail with
  | ind n ih =>
    rw [putHigh]
    split
    · subst n; rfl
    · rw [ih (n / 128) (by omega), List.cons_append, readNat, UInt8.toNat_ofNatLT,
        ite_eq_right (by omega), ite_eq_right (by omega), Nat.add_sub_cancel_left, Nat.div_add_mod]

private theorem read_putNat (n : Nat) (rest : Bytes) :
    readNat 0 (putNat n ++ rest) = some (n, rest) := by
  rw [putNat, readHigh, List.cons_append, readNat, UInt8.toNat_ofNatLT,
    ite_eq_left (by omega), Nat.div_add_mod]
  rfl

private def code : Option Int → Nat
  | none => 0
  | some (.ofNat n) => 2 * n + 1
  | some (.negSucc n) => 2 * n + 2

private def cell : Nat → Option Int
  | 0 => none
  | k + 1 => some (if k % 2 = 0 then .ofNat (k / 2) else .negSucc (k / 2))

private theorem cell_code (x : Option Int) : cell (code x) = x := by
  match x with
  | none => rfl
  | some (.ofNat n) =>
    simp only [code, cell, ite_eq_left (show 2 * n % 2 = 0 by omega),
      show 2 * n / 2 = n by omega]
  | some (.negSucc n) =>
    simp only [code, cell, ite_eq_right (show ¬ (2 * n + 1) % 2 = 0 by omega),
      show (2 * n + 1) / 2 = n by omega]

private def putCell (x : Option Int) : Bytes := putNat (code x)

private def readCell (bs : Bytes) : Option (Option Int × Bytes) := do
  let (k, rest) ← readNat 0 bs
  return (cell k, rest)

private theorem read_putCell (x : Option Int) (rest : Bytes) :
    readCell (putCell x ++ rest) = some (x, rest) := by
  simp only [readCell, putCell, read_putNat, Option.bind_eq_bind, Option.bind_some, cell_code,
    Option.pure_def]

private def putVec {α : Type} {n : Nat} (put : α → Bytes) (xs : Vector α n) : Bytes :=
  xs.toList.flatMap put

private def readVec {α : Type} (read : Bytes → Option (α × Bytes)) :
    (n : Nat) → Bytes → Option (Vector α n × Bytes)
  | 0, bs => some (#v[], bs)
  | n + 1, bs => do
    let (xs, bs) ← readVec read n bs
    let (x, rest) ← read bs
    return (xs.push x, rest)

private theorem read_putVec {α : Type} {n : Nat} {put : α → Bytes}
    {read : Bytes → Option (α × Bytes)}
    (roundTrip : ∀ x rest, read (put x ++ rest) = some (x, rest))
    (xs : Vector α n) (rest : Bytes) :
    readVec read n (putVec put xs ++ rest) = some (xs, rest) := by
  induction n generalizing rest with
  | zero => rw [Vector.eq_empty (xs := xs)]; rfl
  | succ n ih =>
    rw [← Vector.push_pop_back xs, putVec, Vector.toList_push, List.flatMap_append,
      List.flatMap_singleton, List.append_assoc, readVec]
    unfold putVec at ih
    simp only [ih, Option.bind_eq_bind, Option.bind_some, roundTrip, Option.pure_def]

private def putPos (p : Pos) : Bytes :=
  [UInt8.ofNatLT p.row.val (Nat.lt_trans p.row.isLt (by decide)),
   UInt8.ofNatLT p.col.val (Nat.lt_trans p.col.isLt (by decide))]

private theorem pos_val (p : Pos) : Pos.ofNat? p.row.val p.col.val = some p := by
  rw [Pos.ofNat?, dite_eq_left ⟨p.row.isLt, p.col.isLt⟩]

/-- Save just the worksheet, preserving the direction of the selection. -/
public def encode (w : Worksheet) : ByteArray :=
  ⟨(1 :: (putPos w.selection.anchor ++ putPos w.selection.focus ++
    putVec (putVec putCell) w.cells)).toArray⟩

/-- Require a complete v1 worksheet with valid corners and no trailing data. -/
public def decode (bytes : ByteArray) : Option Worksheet := do
  let 1 :: ar :: ac :: fr :: fc :: data := bytes.data.toList | none
  let anchor ← Pos.ofNat? ar.toNat ac.toNat
  let focus ← Pos.ofNat? fr.toNat fc.toNat
  let (cells, []) ← readVec (readVec readCell colCount) rowCount data | none
  return ⟨cells, ⟨anchor, focus⟩⟩

public theorem decode_encode (w : Worksheet) : decode (encode w) = some w := by
  have grid := read_putVec (read_putVec read_putCell) w.cells []
  rw [List.append_nil] at grid
  simp only [encode, decode, List.toList_toArray, putPos, List.cons_append, List.nil_append,
    UInt8.toNat_ofNatLT, pos_val, Option.bind_eq_bind, Option.bind_some, grid, Option.pure_def]

end Sheet.Codec
