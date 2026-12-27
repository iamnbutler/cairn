module

public import Worksheet.Document

@[expose] public section

namespace Sheet.Desktop
open Cairn

/-- Core Text metrics in the running app. -/
def cfg : Runtime.Config := { metrics := TextMetrics.host }

@[export worksheet_file_limit]
def fileLimit (_ : UInt32) : UInt32 := Workbook.maxFileBytes.toUInt32

@[export worksheet_recovery_limit]
def recoveryLimit (_ : UInt32) : UInt32 := Recovery.limit.toUInt32

@[export worksheet_inspect]
def inspectRecovery (bytes : ByteArray) : ByteArray :=
  match Recovery.decode bytes with
  | none => .empty
  | some i => (Recovery.describe i).toUTF8

structure Tracked where
  session : Document.Session Model
  started : Bool := false
  pending : Recovery.Action := .skip

@[export cairn_app_init]
def appInit (w h scalePercent : UInt32) : Tracked :=
  { session := Runtime.initDocument (documentApp cfg) cfg w h scalePercent }

@[export cairn_app_step]
def appStep (s : Tracked) (events : ByteArray) : Tracked :=
  let t := Client.step cfg s.session events
  -- Bootstrap plus clock is its own step. Even a dirty restore must
  -- leave the original slot untouched until the user changes something.
  ⟨t, true, if s.started then Recovery.action s.session.state.app t.state.app else .skip⟩

/-- Empty means untouched, [0] retires, [1] reports failure. A replacement
is a complete WSR packet. The generation is per writer incarnation. -/
@[export worksheet_checkpoint]
def checkpoint (s : Tracked) (generation : UInt64) : ByteArray :=
  match s.pending with
  | .skip => .empty
  | .clear => ⟨#[0]⟩
  | .store =>
    match Recovery.encode (Recovery.make s.session.state.app generation.toNat) with
    | .ok b => b
    | .error _ => ⟨#[1]⟩

/-- Expose the normal cell tree, including the same text parents and
visible rectangles. The grip itself has an independent accessible frame. -/
def gridAX (state : Window) (ax : Array AxNode) : Array AxNode := Id.run do
  let some grip := ax.find? (·.control == some (seriesRef state.app)) | return ax
  let cells := Frame.axOf state.ui.focus none #[] (underlay cfg state)
  return if grip.rect.nonempty then cells.push { grip with parent := none } else cells

def output (s : Document.Session Model) (dark : Bool) : ByteArray :=
  if s.valid && s.id != 0 then
    let o := Runtime.documentOutput Client.profile s
    let surfaces := o.frame.surfaces.map fun surface =>
      let c := surface.canvas
      { surface with canvas := { c with
        ax := if surface.kind == .window then gridAX s.state c.ax else c.ax
        draws := if dark then c.draws.map darkDraw else c.draws } }
    Document.encodeOutput { o with frame.surfaces := surfaces }
  else .empty

@[export cairn_app_frame]
def appFrame (s : Tracked) : ByteArray := output s.session false

@[export worksheet_dark_frame]
def darkFrame (s : Tracked) : ByteArray := output s.session true

/-- Encode the optional template at packaging time with the same v4
writer as Save. The template has no file lease or special cell behavior. -/
def sampleWorkbook : Except Workbook.Error ByteArray := do
  let page ← Workbook.Page.write {} [
    ["Walk", "Plan km", "Actual km", "Change"],
    ["Lakeside", "8", "9.5", "=C2-B2"],
    ["Meadow", "6", "5", "=C3-B3"],
    ["Lookout", "12", "12", "=C4-B4"],
    ["Ridge", "10", "12.25", "=C5-B5"],
    ["Total", "=SUM(B2:B5)", "=SUM(C2:C5)", "=SUM(D2:D5)"]] false
  let cells := Vector.ofFn fun r => Vector.ofFn fun c =>
    let cell := page.get ⟨r,c⟩
    if cell.source.isEmpty then cell else
    { cell with style := {
        bold := r == 0 || r == 5, fill := if r == 0 then .blue else if r == 5 then .gray else .none,
        format := if r > 0 && c > 0 then .decimal else .general } }
  let sample := { page with
                  cells,
                  selection := ⟨⟨1,2⟩,⟨1,2⟩⟩ }
  Workbook.encode { sheets := [sample] }

@[export worksheet_sample]
def sampleBytes (_ : UInt32) : ByteArray := sampleWorkbook.toOption.getD .empty

end Sheet.Desktop
