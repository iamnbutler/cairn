module
public import Worksheet.FormulaBar

@[expose] public section
namespace Sheet.Desktop
open Cairn

def Model.value (s : Model) (p : Pos) : Formula.Value :=
  match s.cache.find? (·.page.id == s.page.id) with
  | some c => c.values.get p
  | none => .error .limit

def Model.visiblePanel (s : Model) :=
  if s.panel == .objects && s.page.objects.isEmpty then Panel.info else s.panel

def Model.index (s : Model) := min s.objectIndex (s.page.objects.length - 1)
def Model.artifact (s : Model) := s.page.objects[s.index]?

def currentKey (s : Model) (k : Nat) : Bool :=
  s.generation < 16777216 && k / 256 == s.generation

theorem context_fits (s : Model) (claim i : Nat) (h : s.generation < 16777216) (small : i < 256) :
    Wire.FitsU32 (contextual s claim i).key := by
  simp only [contextual, Wire.FitsU32]; omega

def objectsReady (s : Model) :=
  !s.editing && !s.naming && s.reuse.isNone && s.field.marked.isNone && !toolsVisible s &&
    s.generation < 16777216

def points (area : Selection) (c : Workbook.Chart) : List Pos :=
  Formula.positions.filter fun p =>
    area.contains p && (if c.across then p.row == c.first.row else p.col == c.first.col)

def starts (area : Selection) (across : Bool) : List Pos :=
  Formula.positions.filter fun p =>
    area.contains p && (if across then p.col == area.origin.col else p.row == area.origin.row)

def numericValue (s : Model) (p : Pos) : Option Rat :=
  match s.value p with
  | .number q => some q
  | _ => none

def hasNumbers (s : Model) :=
  Formula.positions.any fun p => s.page.selection.contains p && (numericValue s p).isSome

def canInsert (s : Model) (chart : Bool) :=
  objectsReady s && s.page.objects.length < Workbook.maxObjects &&
    if chart then hasNumbers s else !s.page.objects.any (·.blocks s.page.selection)

def sourceSeries (s : Model) (area : Selection) (across : Bool) : Workbook.Chart :=
  let count := fun p => ((points area { first := p, across }).filterMap (numericValue s)).length
  let first := (starts area across).foldl (fun best p => if count best < count p then p else best) area.origin
  { first, across }

def newItem (s : Model) (chart : Bool) : Workbook.Artifact :=
  let area := s.page.selection
  let first := starts area false
  let header := first.any (fun p => (s.page.get p).isLabel) &&
    first.all fun p => s.value p == .blank
  ⟨area, if chart then .chart (sourceSeries s area (area.anchor.row == area.focus.row))
    else .table { header }⟩

def inserted (s : Model) (chart : Bool) := s.page.objects ++ [newItem s chart]

def showItem (s : Model) (i : Nat) : Model :=
  { s with panel := .objects, inspector := true, objectIndex := i }

def insertObject (s : Model) (chart : Bool) :=
  showItem (metadata s (.objects (inserted s chart))) s.page.objects.length

def inspect (s : Model) (k : Nat) : Model :=
  let n := s.page.objects.length
  let i := if k == 3 then (s.index + n - 1) % n else if k == 4 then (s.index + 1) % n else s.index
  { s with inspector := true, generation := s.generation + 1, objectIndex := i
           panel := if k == 0 then .info else if k == 1 then .format else .objects }

def objectPanel (s : Model) :=
  s.inspector && s.visiblePanel == .objects && objectsReady s

def changeChart (s : Model) (area : Selection) (c : Workbook.Chart) (k : Nat) : Workbook.Chart :=
  let options := starts area c.across
  let next := (options.idxOf c.first + 1) % options.length
  match k with
  | 4 => { c with dots := !c.dots }
  | 5 => { c with first := options[next]?.getD c.first }
  | _ => { sourceSeries s area (!c.across) with dots := c.dots }

def modified (s : Model) (k : Nat) : List Workbook.Artifact :=
  if k == 0 then s.page.objects.eraseIdx s.index else
  s.page.objects.modify s.index fun a =>
    { a with kind := match a.kind with
      | .table t => .table (match k with
        | 1 => { t with header := !t.header }
        | 2 => { t with stripes := !t.stripes }
        | _ => { t with totals := !t.totals })
      | .chart c => .chart (changeChart s a.area c k) }

def canModify (s : Model) (k : Nat) :=
  objectPanel s && s.artifact.any fun a =>
    k == 0 || match a.kind with
      | .table _ => 1 ≤ k && k ≤ 3
      | .chart c => k == 4 || (k == 5 && (starts a.area c.across).length > 1) || k == 6

def objectArea (s : Model) := (s.artifact.map (·.area)).getD s.page.selection

def canName (s : Model) :=
  objectPanel s && s.nameSession < 4294967295 &&
    s.artifact.any fun a => match a.kind with | .table _ => true | _ => false

def beginName (s : Model) : Model :=
  let name := (s.artifact.map Workbook.Artifact.name).getD ""
  { s with
    field := { Text.Field.ofString name "Table name" with anchor := 0 },
    nameSession := s.nameSession + 1, naming := true, tableName := some s.index,
    inField := true, editing := true, inCell := false, notice := .ready }

def alignments : List (String × Workbook.Align) :=
  [("Auto", .auto), ("Left", .left), ("Center", .center), ("Right", .right)]

def fills : List (String × Workbook.Fill) :=
  [("None", .none), ("Gray", .gray), ("Blue", .blue), ("Green", .green),
   ("Yellow", .yellow), ("Orange", .orange), ("Red", .red), ("Purple", .purple)]

def allStyles (s : Model) (test : Workbook.Style → Bool) :=
  Formula.positions.all fun p => !s.page.selection.contains p || test (s.page.get p).style

def patch (s : Model) (k : Nat) : Workbook.StylePatch :=
  if k < 5 then { format := (formats[k]?).map Prod.snd }
  else if k == 5 then { bold := some (!allStyles s (·.bold)) }
  else if k == 6 then { italic := some (!allStyles s (·.italic)) }
  else if k < 11 then { align := (alignments[k-7]?).map Prod.snd }
  else { fill := (fills[k-11]?).map Prod.snd }

def styleOn (s : Model) (k : Nat) : Bool :=
  if k == 5 then allStyles s (·.bold) else if k == 6 then allStyles s (·.italic)
  else allStyles s fun style => style.apply (patch s k) == style

def canStyle (s : Model) (k : Nat) :=
  s.inspector && s.reuse.isNone && s.generation < 16777216 &&
    match s.visiblePanel with
    | .info => k < 5
    | .format => k < 19
    | .objects => false

end Sheet.Desktop
