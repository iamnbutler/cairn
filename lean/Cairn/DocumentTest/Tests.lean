import Cairn.DocumentTest

namespace Cairn.DocumentTest.Tests
open Document

def launch := appStep (appInit 320 160 100) (encodeBatch 55
  [.document (.bootstrap (.new "Test")), .input (.clock { mono := 100 })])

def intent : Input := .input (.surface 9301 (.key (.char 's') { command := true }))
def enter : Input := .input (.key .enter {})
def edit : Input := .input (.insertText "hello")
def confirmed : Input := .input (.menuSelect 9301 ⟨9303,0⟩)
def go (events : List Input) := appStep launch (encodeBatch 55 events)

-- A disabled match or confirmed stale ref cannot save the new revision.
#guard (go [edit, intent, enter]).requests.isEmpty
#guard (go [edit, enter, confirmed]).requests.isEmpty
#guard (go [edit, enter, intent]).requests.map (·.command) == [.destination none none "Test"]

-- The supplied handler can change selection or focus before the next shortcut.
-- Here Tab submits, and a resolved menu selection emits a diagnostic effect.
def custom : Runtime.Handler Model := fun s e =>
  let (next, effects) := Runtime.step app {} s (if e == .key .tab {} then .key .enter {} else e)
  match e with
  | .menuSelect .. => (next, effects ++ [.beep])
  | .frame => (next, effects ++ [.setTimer "pass" 0])
  | _ => (next, effects)

def hooked := Runtime.runDocumentBytes app {} profile custom launch (encodeBatch 55
  [edit, .input (.key .tab {}), .document (.close ⟨1,.window⟩), .document (.revoke ⟨1,.window⟩), intent])
#guard hooked.state.effects == #[.beep, .setTimer "pass" 0, .setTimer "pass" 0]
#guard hooked.requests == [⟨2,.destination none none "Test"⟩]
#guard hooked.world.active.isNone
#guard !(appStep launch (encodeBatch 56 [])).valid
#guard !(appStep launch (encodeEvents #[])).valid
#guard (appFrame (appInit 320 160 100)).isEmpty

-- Receipt numbers are allocated on the serial queue in delivery order.
-- A bad lower/equal number or duplicate answer never consumes a live key.
def wr : Document.Key := ⟨1,.file .write 9⟩
def pick : Document.Key := ⟨2,.destination (some 9) (some ⟨1,.window⟩)⟩
def waiting : Document.World :=
  { pending := [wr, pick], generation := 9, issued := 2, latest := 1 }

def issued := waiting.admit (.reply wr (.advanced 12))
#guard issued.map (·.1.generation) == some 12
def after := (issued.map (·.1)).getD {}
def late (l : Lease) := after.admit (.reply pick (.staged "late" ⟨l,none⟩))
#guard (late 11).isNone && (late 12).isNone
#guard (after.admit (.reply wr (.advanced 14))).isNone
#guard (late 13).map (·.2) == some (some (.abandoned 13))
#guard ((late 13).map (·.1.pending)) == some []

-- Explicit stage failure is a refusal, never permission for the current file.
def pending := go [edit, enter, intent]
def failed := appStep pending (encodeBatch 55
  [.document (.reply ⟨1,.destination none none⟩ (.failed .unsafeFile))])
#guard failed.state.app.binding.isNone && dirty failed.state.app && failed.requests.isEmpty &&
  failed.state.app.field.textString == "hello"

end Cairn.DocumentTest.Tests
