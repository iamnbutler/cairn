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

@[export cairn_app_frame]
def appFrame (s : Tracked) : ByteArray := Runtime.documentFrameBytes Client.profile s.session

end Sheet.Desktop
