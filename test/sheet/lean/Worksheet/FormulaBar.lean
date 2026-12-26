module

public import Worksheet.Model

@[expose] public section
namespace Sheet.Desktop
open Cairn

def letter (c : Fin colCount) := String.singleton (Char.ofNat ('A'.toNat + c.val))
def address (p : Pos) := letter p.col ++ toString (p.row.val + 1)

def rangeName (sel : Selection) : String :=
  if sel.anchor == sel.focus then address sel.anchor
  else address sel.anchor ++ ":" ++ address sel.focus

def isFormula (s : Model) := !s.naming && s.field.text.head? == some '='
def barActive (s : Model) := s.inField && (isFormula s || s.reuse.isSome)
-- The two rows share a fixed envelope with the passive bar. This also
-- keeps the target of the second click in a double click stationary.
def barHeight := 62
def toolsHeight := 26

def formulaRef (s : Model) : ControlRef := ⟨39, (editor s).key⟩
def barRef (s : Model) (claim index : Nat) : ControlRef := ⟨claim, s.barSerial * 8 + index⟩

def contextFor (s : Model) (control : ControlRef) : BarContext :=
  ⟨control, s.field.textString, s.field.anchor, s.field.caret, s.field.marked.isSome, s.page.selection⟩

def currentBar (s : Model) : Bool :=
  barActive s && s.barSerial < 536870912 &&
    s.barContext.any fun c =>
      (c.control == editor s || (s.inCell && c.control == mirrorBar s)) &&
      c == contextFor s c.control

def liveBar (s : Model) := currentBar s && s.field.marked.isNone

/-- A press on unchanged text only positions the caret. Keep the idle
field in place for the whole gesture. Show the second row on input or
explicit discovery and retain it until leaving the editor. -/
def toolsVisible (s : Model) :=
  barActive s && (s.editing || s.reuse.isSome || s.barContext.isSome)

/-- Never replace a partial selection by guessing at a different span. An
explicitly selected name or argument can be replaced by Insert > Formula. -/
def candidates (s : Model) : List Formula.Suggestion :=
  let f := s.field
  if !isFormula s || f.marked.isSome then [] else
  if f.anchor == f.caret then Formula.suggest f.textString f.caret
  else
    let before := String.ofList (f.text.take f.lo)
    (Formula.suggest before f.lo).filterMap fun item =>
      if item.start == f.lo then some { item with stop := f.hi } else none

def choices (s : Model) : List Formula.Suggestion :=
  if liveBar s && s.offerNames && s.notice == .ready then candidates s else []

def choice? (s : Model) (key : Nat) : Option Formula.Suggestion :=
  if key / 8 == s.barSerial then (choices s)[key % 8]? else none

/-- Use the original selection as an argument and preview an empty destination.
A blank-looking formula is occupied. Prefer the adjacent row, then column. -/
def destination (s : Model) : Option Pos :=
  let sel := s.page.selection
  let p := sel.origin
  let lastRow := max sel.anchor.row.val sel.focus.row.val
  let lastCol := max sel.anchor.col.val sel.focus.col.val
  let adjacent := [Pos.ofNat? (lastRow+1) p.col.val, Pos.ofNat? p.row.val (lastCol+1)]
  (adjacent.filterMap id ++ Formula.positions).find? fun q =>
    !sel.contains q && (s.page.get q).source.isEmpty

def canFormula (s : Model) :=
  !s.naming && s.field.marked.isNone && s.barSerial < 536870911 &&
    (!s.inField || s.field.text.isEmpty || !(candidates s).isEmpty)

def needsTarget (s : Model) :=
  !s.inField && (s.page.selection.anchor != s.page.selection.focus || !s.field.text.isEmpty)

def beginFormula (s : Model) : Model :=
  if !needsTarget s && !s.field.text.isEmpty then { s with offerNames := true, highlighted := 0, notice := .ready }
  else
    let start := fun (t : Model) =>
      (editField { t with inField := true } (.insert "=")).1
    if needsTarget s then
      match destination s with
      | none => { s with notice := .noRoom }
      | some p =>
        -- A proposal starts outside field history. Undo at this boundary
        -- belongs to Cancel, including after Undo of a deletion back to "=".
        { perform s (.select p p) with
          reuse := some s.page.selection
          inField := true, editing := true, field := Text.Field.ofString "=" "Value or formula"
          barSerial := s.barSerial + 1 }
    else start s

/-- One undo entry restores the actual pre-completion caret and anchor.
The opening delimiter of an existing call, including its whitespace, survives. -/
def completed (s : Model) (item : Formula.Suggestion) : Text.Field :=
  let f := s.field
  let after := (f.text.drop item.stop).dropWhile Char.isWhitespace
  let suffix := if after.head? == some '(' then ""
    else if let some sel := s.reuse then
      if item.start == 1 && item.stop == f.len then "(" ++ rangeName sel ++ ")" else "("
    else "("
  let replacement := (item.name ++ suffix).toList
  let pos := item.start + replacement.length
  f.edit (Text.splice f.text item.start item.stop replacement) pos pos true false

def acceptChoice (s : Model) (key : Nat) : Model :=
  match choice? s key with
  | none => s
  | some item =>
    let f := completed s item
    if invalidDraft s (.paste "") f then { s with notice := .tooLong }
    else { afterEdit s (.paste "") f with offerNames := false }

def closeBar (s : Model) (confirm : Bool) : Model :=
  if confirm then submit s else
    match s.reuse with
    | none => cancelDraft s
    | some sel => perform (cancelDraft s) (.select sel.anchor sel.focus)

/-- Evaluate an immutable candidate page only on changes of editor or
source. Include the candidate in dependency resolution to catch cycles. -/
def projection (s : Model) (context : Option BarContext) : Option Formula.Value := do
  let c ← context
  guard (!c.marked && isFormula s)
  if s.barContext.any fun prev => !prev.marked && prev.control == c.control && prev.source == c.source then
    return ← s.projected
  guard (Formula.parseDetailed c.source).isOk
  let page ← (s.page.write [[c.source]] false).toOption
  return page.recalc.get c.selection.origin

/-- Keep one serial only while the actual source, selection and control
agree. No serial is reused after Undo, a mark, focus transfer or a read. -/
def syncBar (s : Model) (focus : Option ControlRef) (openPicker discover dismiss acceptedPick : Bool) : Model :=
  let reveal := toolsVisible s || acceptedPick || openPicker || (discover && s.field.anchor == s.field.caret &&
    (candidates s).any (fun x => x.start < s.field.caret))
  let context := focus.bind fun ref =>
    if barActive s && reveal &&
        (ref == editor s || (s.inCell && ref == mirrorBar s)) then some (contextFor s ref)
    else none
  if context == s.barContext && !openPicker && (!dismiss || context.isNone) then s else
  let showNames := openPicker || (!dismiss && s.field.anchor == s.field.caret &&
    (s.field.text == ['='] || (candidates s).any (fun x => x.start < s.field.caret)))
  { s with barContext := context, projected := projection s context, highlighted := 0,
           barSerial := if context.isSome then s.barSerial + 1 else s.barSerial
           offerNames := context.isSome && showNames }

def mayCancel (s : Model) := currentBar s || s.reuse.isSome
def mayApply (s : Model) := liveBar s && !s.field.text.isEmpty && (choices s).isEmpty
def undoProposal (s : Model) := s.reuse.isSome && s.field.undoStack.isEmpty

/-- A picked range ends at the caret of this exact editor session. Even when
two cells have identical text, only the live control can retain the span. -/
def pickedStart? (s : Model) : Option Nat := do
  let sel ← s.pointing
  let name := (rangeName sel).toList
  let f := s.field
  guard (liveBar s && f.lo == f.hi && name.length ≤ f.caret)
  let start := f.caret - name.length
  guard ((f.text.drop start).take name.length == name)
  return start

/-- A range pick is a single text paste. It is available only at an empty
operand or over an explicitly selected argument. -/
def picking (s : Model) :=
  let f := s.field
  let after := (f.text.drop f.hi).dropWhile Char.isWhitespace
  -- Opening unchanged text at an empty operand is navigation. A real
  -- selection, an explicit picker or an existing pick expresses intent.
  (pickedStart? s).isSome || barActive s && f.marked.isNone && isFormula s &&
    (s.editing || s.offerNames || f.lo != f.hi) &&
    !(s.reuse.isSome && f.text == ['=']) &&
    (f.lo != f.hi || after.isEmpty || after.head?.any (fun c => "),+-*/".toList.contains c)) &&
    (candidates s).any fun item => item.start == f.lo && item.stop == f.hi

end Sheet.Desktop
