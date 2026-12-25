module

public import Cairn.Abi
public import Cairn.DocumentSave

/-! Test app for `make close-check`. The only request source is one document. Widths zero and
one select guarded and legacy windowless variants at startup. The window can show two successive appear
controls so the last edit can happen in the second appearance pass. -/

@[expose] public section
namespace Cairn.DocumentSave.CloseTest

structure State where
  doc : DocumentSave String := loaded "probe.txt" "base"
  windowed : Bool
  legacy : Bool
  appear : Nat := 0

def policy (s : State) : CloseDecision :=
  if s.doc.canClose then .accept else if s.doc.pending then .wait else .decline

theorem accept_iff (s : State) :
    policy s = .accept ↔ s.doc.saved = s.doc.revision ∧ s.doc.inFlight = none := by
  rw [← canClose_iff]
  unfold policy
  cases s.doc.canClose <;> cases s.doc.pending <;> decide

def menu (s : State) : List MenuItem :=
  let d := s.doc
  [.info s!"{d.content} {d.saved}/{d.revision}", .button ⟨1, 0⟩ "Edit A",
   .button ⟨2, 0⟩ "Save", .button ⟨3, 0⟩ "Quit", .button ⟨4, 0⟩ "Edit B",
   .button ⟨5, 0⟩ "Quit if clean", .button ⟨6, 0⟩ "Edit on timer",
   .button ⟨7, 0⟩ "Quit then appear", .button ⟨10, 0⟩ "Cut and quit",
   .button ⟨11, 0⟩ "Copy"]

def view (s : State) (_ : UI) : Node :=
  .box { width := .fill, height := .fill }
    (if s.appear == 0 then none else
      some { ref := ⟨s.appear, 0⟩, label := "Appear", appear := true }) []

def app (windowed legacy : Bool) : App State where
  init := { windowed, legacy }
  claims := []
  surfaces := [.menuBar 70 menu] ++ if windowed then [.window 71 "Close test" view] else []
  update s a :=
    match a.control.claim with
    | 1 => ({ s with doc := s.doc.edit "A" }, [])
    | 2 =>
      let (doc, effects) := s.doc.save String.toUTF8 (max 10 s.doc.nextTicket)
      ({ s with doc }, effects)
    | 3 => (s, [.quit])
    | 4 => ({ s with doc := s.doc.edit "B" }, [])
    | 5 => (s, if s.doc.canClose then [.quit] else [])
    | 6 => (s, [.setTimer "later" 100])
    | 7 => ({ s with appear := 8 }, [.quit])
    | 8 => ({ s with appear := 9 }, [])
    | 9 => ({ s with doc := s.doc.edit "B", appear := 0 }, [])
    | 10 => (s, [.setClipboard "cut", .quit])
    | 11 => (s, [.setClipboard "copy"])
    | _ => (s, [])
  receive s m :=
    match m with
    | .reply id r => ({ s with doc := s.doc.receive id r }, [])
    | .timer "later" => ({ s with doc := s.doc.edit "B" }, [])
    | _ => (s, [])

@[export cairn_app_init]
def appInit (w h sc : UInt32) : Runtime.State State :=
  Runtime.initState (app (decide (1 < w)) (w == 1)) {} w h sc

@[export cairn_app_step]
def appStep (s : Runtime.State State) (events : ByteArray) : Runtime.State State :=
  Runtime.stepBytes (app s.app.windowed s.app.legacy) {} Frame.boundary s events

@[export cairn_app_frame]
def appFrame (s : Runtime.State State) : ByteArray :=
  if s.app.legacy then Runtime.frameBytes Frame.boundary s else Runtime.guardedFrameBytes policy s

end Cairn.DocumentSave.CloseTest
