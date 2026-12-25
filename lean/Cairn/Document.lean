module

public import Cairn.Abi
public import Cairn.Document.World
public import Cairn.Document.Wire

/-! Optional document ABI. Same three exports, different byte formats.
No initial publication before bootstrap. An invalid batch poisons this
incarnation so a stale frame or an earlier vote cannot escape. -/

@[expose] public section
namespace Cairn

structure Document.Session (S : Type) where
  state : Runtime.State S
  id : UInt64 := 0
  world : Document.World := {}
  requests : List Document.Request := []
  valid : Bool := true

namespace Runtime
variable {S : Type}

def initDocument (app : App S) (cfg : Config) (w h scale : UInt32) : Document.Session S :=
  { state := initState app cfg w h scale }

def deliverDocument (app : App S) (cfg : Config) (p : Document.Profile S)
    (s : State S) (m : Document.Message) : State S × List Effect :=
  let c : Ctx S := { app := s.app, world := s.world }
  let c := match m with | .bootstrap _ => c | _ => hear app c
  let (st, es) := p.receive c.app m
  let (w, kept) := c.world.absorb es
  finishDelivery app cfg s { app := st, world := w, effs := c.effs ++ kept, delivered := true }

abbrev Handler (S : Type) := State S → Event → State S × List Effect

def documentStep (app : App S) (cfg : Config) (p : Document.Profile S) (run : Handler S)
    (s : Document.Session S) (e : Document.Input) : Option (Document.Session S) := do
  let (world, next, es) ← match e with
    | .input ev => pure (s.world, withMenuKeys run s.state ev)
    | .document (.bootstrap _) => none
    | .document m => do
      match s.world.admit m with
      | none => pure (s.world, s.state, [])
      | some (w, none) => pure (w, s.state, [])
      | some (w, some msg) => pure (w, deliverDocument app cfg p s.state msg)
  return { s with world, state := { next with effects := s.state.effects ++ es.toArray } }

/-- One ordered batch. Seed timers from the initial real clock, then let
the ordinary clock step boot subscriptions and init effects exactly once. -/
def documentBatch (app : App S) (cfg : Config) (p : Document.Profile S) (run : Handler S)
    (s : Document.Session S) (id : UInt64) (xs : List Document.Input) :
    Option (Document.Session S) := do
  guard (s.valid && id != 0)
  let state := { s.state with effects := #[], subCmds := #[] }
  let (start, rest) ← if s.id == 0 then do
    let .document (.bootstrap seed) :: .input (.clock t) :: tail := xs | none
    let g : Document.Lease := match seed with | .open _ o => o.lease | _ => 0
    if let .open _ _ := seed then guard (g != 0)
    let (st, es) := deliverDocument app cfg p
      { state with world := state.world.tick t } (.bootstrap seed)
    pure ({ s with id, world := { generation := g }, state := { st with effects := es.toArray } },
          Document.Input.input (.clock t) :: tail)
  else do
    guard (s.id == id)
    pure ({ s with state }, xs)
  let last ← rest.foldlM (documentStep app cfg p run) start
  let (shown, es) := runBatch (withMenuKeys run) last.state []
  let st := { shown with effects := last.state.effects ++ es.toArray }
  let (world, requests) := last.world.publish (p.present st.app).requests
  return { last with state := st, world, requests }

/-- Supply the ordinary handler before shortcut resolution. It receives
the resolved menu selection and both final appearance events too. -/
def runDocumentBytes (app : App S) (cfg : Config) (p : Document.Profile S) (run : Handler S)
    (s : Document.Session S) (events : ByteArray) : Document.Session S :=
  let bad := { s with valid := false, requests := [] }
  match Document.decodeBatch events with
  | none => bad
  | some (id, xs) => (documentBatch app cfg p run s id xs).getD bad

def stepDocumentBytes (app : App S) (cfg : Config) (p : Document.Profile S) :=
  runDocumentBytes app cfg p (step app cfg)

def documentOutput (p : Document.Profile S) (s : Document.Session S) : Document.Output :=
  { session := s.id
    status := { p.present s.state.app with requests := s.requests }
    vote := s.world.active.map fun a => (a, p.decideClose s.state.app a)
    frame := frame Frame.boundary s.state }

def documentFrameBytes (p : Document.Profile S) (s : Document.Session S) : ByteArray :=
  if s.valid && s.id != 0 then Document.encodeOutput (documentOutput p s) else ByteArray.empty

end Runtime
end Cairn
