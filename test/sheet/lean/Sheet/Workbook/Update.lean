module

public import Sheet.Workbook.Model

/-! The only history entries are durable snapshots. No partial writes escape an error. -/

@[expose] public section
namespace Sheet.Workbook

structure State where
  current : Book := {}
  past : List Snapshot := []
  future : List Snapshot := []
deriving BEq, Repr, DecidableEq

/-- One range extension, with authored values only for the new cells. -/
structure SeriesFill where
  area : Selection
  values : List (Pos × String)
deriving BEq, Repr, DecidableEq

def SeriesFill.source (f : SeriesFill) (original : Selection) (pos : Pos) : Option String :=
  if f.area.contains pos && !original.contains pos then f.values.lookup pos else none

def Page.fill (p : Page) (f : SeriesFill) : Page :=
  { p with selection := f.area, cells := .ofFn fun r => .ofFn fun c =>
      let old := p.get ⟨r,c⟩
      match f.source p.selection ⟨r,c⟩ with
      | some text => { old with source := text, legacyLabel := false }
      | none => old }

theorem fill_get (p : Page) (f : SeriesFill) (pos : Pos) :
    (p.fill f).get pos =
      match f.source p.selection pos with
      | some text => { p.get pos with source := text, legacyLabel := false }
      | none => p.get pos := by
  simp only [Page.get, Page.fill, Vector.getElem_ofFn]

inductive Action where
  | select (anchor focus : Pos)
  | edit (text : String)
  | paste (tsv : String)
  | pasteMixed (tsv : String)
  | clear
  | fill (series : SeriesFill)
  | style (patch : StylePatch)
  | objects (items : List Artifact)
  | resize (col : Fin colCount) (width : Option Nat)
  | freeze (rows : Nat)
  | add (name : String)
  | duplicate (id : Nat) (name : String)
  | activate (id : Nat)
  | rename (id : Nat) (name : String)
  | remove (id : Nat)
  | move (id index : Nat)
  | undo | redo
deriving BEq, Repr, DecidableEq

structure Result where
  state : State
  error : Option Error := none
deriving BEq, Repr, DecidableEq

def Page.mapSelected (p : Page) (f : Cell → Cell) : Page :=
  { p with cells := .ofFn fun r => .ofFn fun c =>
      let old := p.get ⟨r, c⟩
      if p.selection.contains ⟨r, c⟩ then f old else old }

theorem mapSelected_get (p : Page) (f : Cell → Cell) (pos : Pos) :
    (p.mapSelected f).get pos =
      if p.selection.contains pos then f (p.get pos) else p.get pos := by
  simp only [Page.get, Page.mapSelected, Vector.getElem_ofFn]

def quoteField (s : String) : String :=
  if s.contains '"' then "\"" ++ s.replace "\"" "\"\"" ++ "\"" else s

/-- A field containing any quote must be fully quoted. Inside it only doubled
quotes are legal. Splitting across a quoted delimiter leaves an unclosed field. -/
def unquoteField (s : String) : Except Error String := do
  if s.utf8ByteSize > 2 * maxSourceBytes + 2 then throw .tooLarge
  if !s.contains '"' then return s
  if s.utf8ByteSize < 2 || !s.startsWith "\"" || !s.endsWith "\"" then throw .invalidQuote
  let inner := ((s.drop 1).dropEnd 1).toString
  let decoded := inner.replace "\"\"" "\""
  if decoded.replace "\"" "\"\"" != inner then throw .invalidQuote
  return decoded

/-- Clipboard interchange always terminates the last row, even a single blank cell. -/
def Page.copyTSV (p : Page) : String := Id.run do
  let mut out := ""
  for r in List.finRange rowCount do
    let fields := (List.finRange colCount).filterMap fun c =>
      if p.selection.contains ⟨r, c⟩ then some (quoteField (p.get ⟨r, c⟩).source) else none
    if !fields.isEmpty then out := out ++ String.intercalate "\t" fields ++ "\n"
  return out

/-- No padding. Mixed mode preserves empty fields, including a final empty row
when followed by its own line ending. One trailing line ending is optional. -/
def Page.write (p : Page) (rows : List (List String)) (strict : Bool) : Except Error Page := do
  let first :: _ := rows | throw .jagged
  let o := p.selection.origin
  if first.isEmpty || rows.any (·.length != first.length) then throw .jagged
  let some last := Pos.ofNat? (o.row.val + rows.length - 1) (o.col.val + first.length - 1)
    | throw .overflow
  let mut cells := p.cells
  for (row, i) in rows.zipIdx do
    for (text, j) in row.zipIdx do
      if text.utf8ByteSize > maxSourceBytes then throw .tooLarge
      if strict && !isInteger text then throw .invalidInteger
      let some dest := Pos.ofNat? (o.row.val + i) (o.col.val + j) | throw .overflow
      let line := cells[dest.row.val]
      let cell := { p.get dest with source := text, legacyLabel := false }
      cells := cells.set dest.row.val (line.set dest.col.val cell)
  return { p with cells, selection := ⟨o, last⟩ }

def Page.paste (p : Page) (tsv : String) (strict : Bool) : Except Error Page := do
  if tsv.isEmpty then throw (if strict then .invalidInteger else .emptyPaste)
  if tsv.utf8ByteSize > (if strict then maxPlainPasteBytes else maxPasteBytes) then throw .tooLarge
  let body := ((tsv.replace "\r\n" "\n").dropSuffix "\n").toString
  let lines := body.splitOn "\n"
  if lines.length > rowCount then throw .overflow
  let rows := lines.map (·.splitOn "\t")
  if strict then return ← p.write rows true
  if rows.any (·.length > colCount) then throw .overflow
  p.write (← rows.mapM (·.mapM unquoteField)) false

def Book.replace (b : Book) (page : Page) : Book :=
  { b with sheets := b.sheets.map fun p => if p.id == page.id then page else p }

def Book.append (b : Book) (page : Page) : Book :=
  { sheets := b.sheets ++ [{ page with id := b.nextId }], activeId := b.nextId,
    nextId := b.nextId + 1 }

def Book.remove (b : Book) (id : Nat) : Except Error Book := do
  if (b.find? id).isNone then throw .invalidId
  let sheets := b.sheets.filter (·.id != id)
  let first :: _ := sheets | throw .lastPage
  return { b with sheets, activeId := if b.activeId == id then first.id else b.activeId }

def Book.move (b : Book) (id index : Nat) : Except Error Book := do
  let some page := b.find? id | throw .invalidId
  if index ≥ b.sheets.length then throw .invalidIndex
  let rest := b.sheets.filter (·.id != id)
  return { b with sheets := rest.take index ++ page :: rest.drop index }

def State.undo (s : State) : State :=
  match s.past with
  | [] => s
  | prev :: rest =>
    ⟨⟨prev, s.current.nextId⟩, rest, s.current.toSnapshot :: s.future⟩

def State.redo (s : State) : State :=
  match s.future with
  | [] => s
  | next :: rest =>
    ⟨⟨next, s.current.nextId⟩, s.current.toSnapshot :: s.past, rest⟩

def State.commit (s : State) (candidate : Except Error Book) : Except Error State :=
  match candidate with
  | .error e => .error e
  | .ok b =>
    match b.check with
    | .error e => .error e
    | .ok () => .ok ⟨b, s.current.toSnapshot :: s.past.take (historyLimit - 1), []⟩

def nameError (name : String) : Error :=
  if name.utf8ByteSize > maxNameBytes then .tooLarge else .invalidName

def State.apply (s : State) (a : Action) : Except Error State :=
  let b := s.current
  let p := b.active
  match a with
  | .undo => .ok s.undo
  | .redo => .ok s.redo
  | .select anchor focus => .ok { s with current := b.replace { p with selection := ⟨anchor, focus⟩ } }
  | .activate id =>
    if (b.find? id).isSome then .ok { s with current.activeId := id } else .error .invalidId
  | .edit text => s.commit ((p.write [[text]] false).map b.replace)
  | .paste tsv => s.commit ((p.paste tsv true).map b.replace)
  | .pasteMixed tsv => s.commit ((p.paste tsv false).map b.replace)
  | .clear => s.commit (.ok (b.replace (p.mapSelected fun c => { c with source := "", legacyLabel := false })))
  | .fill series => s.commit (.ok (b.replace (p.fill series)))
  | .objects items => s.commit (.ok (b.replace { p with objects := items }))
  | .style patch =>
    s.commit (.ok (b.replace (p.mapSelected fun c => { c with style := c.style.apply patch })))
  | .resize col width => s.commit (.ok (b.replace { p with widths := p.widths.set col.val width }))
  | .freeze rows => s.commit (.ok (b.replace { p with frozenRows := rows }))
  | .add name =>
    if !validName name then .error (nameError name) else s.commit (.ok (b.append { name }))
  | .duplicate id name => if !validName name then .error (nameError name) else s.commit do
    let some src := b.find? id | throw .invalidId
    return b.append { src with name }
  | .rename id name => if !validName name then .error (nameError name) else s.commit do
    let some src := b.find? id | throw .invalidId
    return b.replace { src with name }
  | .remove id => s.commit (b.remove id)
  | .move id index => s.commit (b.move id index)

def update (s : State) (a : Action) : Result :=
  match s.apply a with
  | .error e => ⟨s, some e⟩
  | .ok next => ⟨next, none⟩

theorem rejected (s : State) (a : Action) (e : Error) (bad : (update s a).error = some e) :
    (update s a).state = s := by
  unfold update at *
  split <;> simp only [*] at bad <;> first | rfl | contradiction

theorem redo_undo (s : State) (hasPast : s.past ≠ []) :
    (update (update s .undo).state .redo).state = s := by
  cases s with
  | mk b past future => cases past <;> first | contradiction | rfl

theorem undo_commit (s next : State) (candidate : Except Error Book)
    (ok : s.commit candidate = .ok next) :
    (update next .undo).state.current.toSnapshot = s.current.toSnapshot ∧
    next.past.length + next.future.length ≤ historyLimit ∧ next.future = [] := by
  cases candidate with
  | error e => contradiction
  | ok b =>
    cases h : b.check <;> simp only [State.commit, h, Except.ok.injEq] at ok
    · contradiction
    subst next
    refine ⟨rfl, ?_, rfl⟩
    simp only [List.length_cons, List.length_take, List.length_nil, historyLimit]
    omega

theorem undo_write (s : State) (a : Action) (candidate : Except Error Book)
    (write : s.apply a = s.commit candidate) (ok : (update s a).error = none) :
    (update (update s a).state .undo).state.current.toSnapshot = s.current.toSnapshot := by
  cases h : s.apply a with
  | error => simp only [update, h] at ok; contradiction
  | ok next => exact (show (update s a).state = next by simp only [update, h]).symm ▸
      (undo_commit s next candidate (write.symm.trans h)).1

theorem undo_paste (s : State) (text : String) (ok : (update s (.pasteMixed text)).error = none) :
    (update (update s (.pasteMixed text)).state .undo).state.current = s.current := by
  cases h : s.current.active.paste text false with
  | error e => simp only [update, State.apply, h, Except.map, State.commit] at ok; contradiction
  | ok p =>
    cases hc : (s.current.replace p).check <;>
      simp only [update, State.apply, h, Except.map, State.commit, hc] at ok ⊢
    · contradiction
    · rfl

/-- History stays bounded across commits, navigation, rejection and both directions
of history traversal. -/
theorem history_bounded (s : State) (a : Action)
    (bounded : s.past.length + s.future.length ≤ historyLimit) :
    let next := (update s a).state
    next.past.length + next.future.length ≤ historyLimit := by
  unfold update
  cases ok : s.apply a with
  | error => exact bounded
  | ok next =>
    change next.past.length + next.future.length ≤ historyLimit
    have write (candidate : Except Error Book) (h : s.commit candidate = .ok next) :=
      (undo_commit s next candidate h).2.1
    cases a <;> simp only [State.apply] at ok
    all_goals try exact write _ ok
    all_goals try
      split at ok
      · contradiction
      · exact write _ ok
    · cases ok; exact bounded
    · split at ok
      · cases ok; exact bounded
      · contradiction
    · unfold State.undo at ok
      split at ok
      · cases ok; exact bounded
      · rename_i prev rest eq
        cases ok
        simp only [eq, List.length_cons] at bounded ⊢
        omega
    · unfold State.redo at ok
      split at ok
      · cases ok; exact bounded
      · rename_i next rest eq
        cases ok
        simp only [eq, List.length_cons] at bounded ⊢
        omega

/-- Neither undo nor branching history can recycle an issued page id. -/
theorem nextId_mono (s : State) (a : Action) :
    s.current.nextId ≤ (update s a).state.current.nextId := by
  have ret (b : Book) : (pure b : Except Error Book) = .ok b := rfl
  have fail (e : Error) : (throw e : Except Error Book) = .error e := rfl
  have stop (e : Error) (k : Unit → Except Error Book) :
      ((throw e : Except Error Unit) >>= k) = .error e := rfl
  cases a <;> simp only [update, State.apply, State.commit, State.undo, State.redo, ret, fail, stop,
    Book.move, Book.remove, Book.replace, Book.append, Except.map] <;>
    grind only

end Sheet.Workbook
