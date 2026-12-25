import Fixture.Fuzz
import Cairn.Fuzz.Shrink

/-! # Do the checks catch a broken Like?

`likeMutant` runs a first press through the fixture and through faulty copies of its app.
It also replays a shrunk lost reply through both receivers. Nothing here declares a machine
or changes the claims that `fuzz_targets%` collects. -/

namespace Fixture.LikeMutant
open Cairn Cairn.Fuzz Fixture

/-- The fixture's moves and fuzz server, with the app under test. -/
def target (a : App State) : Target :=
  { name := "Fixture", module := "Fixture", ns := "Fixture", machineDecl := "machine",
    appDecl := some "app", S := State, machine := { machine with receive := a.receive },
    app := some a, keyed := [4, 5, 10, 21],
    invariants := [], claims := claimInfos, custom := fuzz }

/-! ## ^21, before any reply -/

def postKeys : List Nat := [1, 2, 3, 4]

/-- Read the controls in the actual layout, including the three that must stay unchecked. -/
def buttons (rt : Runtime.State State) : List (Nat × Option Bool) :=
  (Runtime.targets rt.laid).filterMap fun t =>
    if t.ref.claim == 21 then some (t.ref.key, t.control.checked) else none

/-- A fresh click. The expected keys, HTTP request and ticket are independent of the fixture's
press, request builders and fake server. A skipped click is a test error, never a detection. -/
def pressFailures (a : App State) (k : Nat) : IO (List Ran) := do
  let setup : Setup := { seed := 0, size := ⟨800, 900⟩, metrics := .mono }
  let t := target a
  let w := World.start t setup
  let action := Action.press ⟨21, k⟩
  unless buttons w.rt == postKeys.map (·, some false) && Claims.accepts machine.moves w.rt.app action do
    throw <| IO.userError s!"^21#{k}: expected four unchecked Likes and an enabled press"
  let p ← perform t setup w (.act action)
  unless p.ran && !p.dropped && p.acts == [action] do
    throw <| IO.userError s!"^21#{k}: press did not reach update exactly once"
  let (ran, issues) := checks t setup p.world (some action) p.acts 1 p.dropped p.effects
  unless ran.contains (21, "performed") && issues.isEmpty do
    throw <| IO.userError s!"^21#{k}: missing performed check or unrelated failure: {repr issues}"
  let rt := p.world.rt
  let s := rt.app
  let shown := buttons rt
  unless shown.map Prod.fst == postKeys do
    throw <| IO.userError s!"^21#{k}: Like controls changed after the press"
  let mut failed := []
  if shown != postKeys.map (fun i => (i, some (i == k))) ||
      postKeys.any (fun i => s.likes.shown i != (i == k)) then
    failed := (action.claim, "checked") :: failed
  -- The runtime suppresses duplicate live ids. Inspect the move's raw output too.
  let raw := (a.update w.rt.app action).2
  let put := Request.http "PUT" s!"http://127.0.0.1:9/like/{k}" [] "1".toUTF8 5000
  if raw.length != 1 || p.effects.length != 1 || p.world.host.sent.length != 1 then
    failed := (action.claim, "putCount") :: failed
  else if raw != [.request 0 put] || p.effects != raw || p.world.host.sent != [(0, put)] ||
      rt.world.entries != [(0, .http)] then
    failed := (action.claim, "put") :: failed
  let entry := s.likes.table.get k
  if s.nextReq != 1 || s.likes.reqs.toList != [(0, .write ⟨k, 1⟩)] ||
      entry.seq != 1 || entry.phase != .writing true then
    failed := (action.claim, "ticket") :: failed
  return failed

/-- Change only the result of a dispatched Like. -/
def afterPress (change : Nat → State → List Effect → State × List Effect) : App State :=
  { app with update := fun s a =>
    let (s', es) := app.update s a
    match a with
    | .press ⟨21, k⟩ => change k s' es
    | _ => (s', es) }

/-- Fault, sole expected failure, test app. The stale view leaves the model intact. -/
def twins : List (String × Ran × App State) :=
  [("drop PUT", (21, "putCount"), afterPress fun _ s _ => (s, [])),
   ("duplicate PUT", (21, "putCount"), afterPress fun _ s es => (s, es ++ es)),
   ("misaddress PUT", (21, "put"), afterPress fun k s _ =>
     (s, [.request 0 (Like.writeReq (k % 4 + 1) true)])),
   ("forget ticket", (21, "ticket"), afterPress fun _ s es =>
     ({ s with likes := { s.likes with reqs := {} } }, es)),
   ("stale view", (21, "checked"),
     { app with surfaces := app.surfaces.map (Surface.comap fun s => { s with likes := {} }) })]

def checkPresses : IO Unit := do
  let mut caught := 0
  for k in postKeys do
    let original ← pressFailures app k
    unless original.isEmpty do
      throw <| IO.userError s!"^21#{k} original failed {original}"
    for (name, expected, twin) in twins do
      let failed ← pressFailures twin k
      unless failed == [expected] do
        throw <| IO.userError s!"^21#{k} {name}: expected only {expected}, got {failed}"
      caught := caught + 1
    IO.println s!"^21#{k}: original passed, {twins.length} twins caught"
  unless caught == 4 * 5 do
    throw <| IO.userError s!"expected five detections on each of four posts, got {caught}"
  for (name, (id, check), _) in twins do IO.println s!"  {name}: {check} ^{id}"

/-! ## ^22, after a reply lost on the way back -/

/-- `receive`, but a lost write is taken for a refused one. -/
def blindReceive (s : State) (m : Msg) : State × List Effect :=
  let o := Like.receive true s.likes s.nextReq m
  ({ s with flash := if isFlash m then false else s.flash, likes := o.1, nextReq := o.2.1 }, o.2.2)

def timesChecked (o : Outcome) (id : ClaimId) (kind : String) : Nat :=
  (o.stats.getD id {}).checks.getD kind 0

/-- A replay can silently skip an operation, even a recorded `lose`. Require the host to
have actually lost a reply, and ^22 to have run through that step on both sides. -/
def replayLost (a : App State) (setup : Setup) (ops : Array Op) : IO Outcome := do
  -- ^22 only compares settled posts. Require the original to settle after the drain.
  let t := { target a with custom := { fuzz with
    drained := [(22, fun s => s.likes.table.allSettled && s.likes.reqs.isEmpty)] } }
  let o ← runSeq t setup (.replay ops)
  let presses := ops.countP (· matches .act (.press ⟨21, _⟩))
  unless o.steps == ops.size && presses > 0 && timesChecked o 21 "performed" == presses &&
      o.host.served > 0 && o.host.lostAfter == 1 && timesChecked o 22 "server" == ops.size + 1 do
    throw <| IO.userError s!"seed {setup.seed}: incomplete Like/lost-reply replay: {repr o.failure}, {repr o.host}"
  return o

def checkLost : IO Unit := do
  let real := target app
  let steps := 80
  for seed in [0:100] do
    let (setup, rng) := genSetup real seed
    let o ← runSeq real setup (.gen rng steps)
    if let some f := o.failure then
      throw <| IO.userError s!"original failed at seed {seed}: {repr f}"
    unless o.steps == steps && timesChecked o 22 "server" == steps + 1 &&
        timesChecked o 22 "serverDrained" == 1 do
      throw <| IO.userError s!"incomplete ^22 checks at seed {seed}"
  IO.println "receive: ^22 held against the server over 100 sequences"
  let blind := { app with receive := blindReceive }
  let t := target blind
  for seed in [0:100] do
    let (setup, rng) := genSetup t seed
    let o ← runSeq t setup (.gen rng steps)
    let some f := o.failure | continue
    unless f.claim == 22 && (f.check == "server" || f.check == "serverDrained") do
      throw <| IO.userError s!"lost taken for refused: unrelated failure at seed {seed}: {repr f}"
    let (shrunk, _) ← shrink t setup f o.ops
    -- A drain or a 503 can also lose a reply. Only count an explicit lost-after step.
    let some (.host (.lose ..)) := shrunk.back? | continue
    let original ← replayLost app setup shrunk
    unless original.failure.isNone && original.host.leftOver == 0 &&
        timesChecked original 22 "drained" == 1 && timesChecked original 22 "serverDrained" == 1 do
      throw <| IO.userError s!"original failed to converge at seed {seed}: {repr original.failure}"
    let mutant ← replayLost blind setup shrunk
    let some bad := mutant.failure
      | throw <| IO.userError s!"lost taken for refused survived replay at seed {seed}"
    unless bad.same f && bad.claim == 22 && bad.check == "server" && bad.step == shrunk.size do
      throw <| IO.userError s!"expected server ^22 at the loss, seed {seed}: {repr bad}"
    IO.println s!"lost taken for refused: {bad.check} ^{bad.claim} failed at seed {seed}: {bad.message}"
    IO.println s!"  shrunk {o.ops.size} → {shrunk.size} operations, original passed the same replay:"
    for op in shrunk do IO.println s!"    {opText op}"
    return
  throw <| IO.userError "no ^22 server failure on an explicit lost reply in 100 sequences"

end Fixture.LikeMutant

open Fixture.LikeMutant in
/-- `lake exe likeMutant`, run by `make fuzz-quick`. -/
def main : IO Unit := do
  checkPresses
  checkLost
