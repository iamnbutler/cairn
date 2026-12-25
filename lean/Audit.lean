import Lean

/-! `lake exe audit [--json PATH] [Module…]`: each public theorem under the selected roots may depend
only on Lean's three standard axioms. Fails on `sorryAx`, `Lean.ofReduceBool`, or any axiom
we declared ourselves.

With `--json PATH` it also writes every theorem it checked, with its disallowed axioms, as
`{"allowed": [...], "theorems": {"<name>": {"ok": true, "extraAxioms": []}, …}}`. The map
(`tools/map`) reads it to mark a claim's evidence proved.

`lake run cairn/verify` uses the separate `--verify-modules` mode on exact module names. -/

open Lean

def allowed : List Name := [``propext, ``Classical.choice, ``Quot.sound]

/-- Cairn's own modules, and those of the package being audited: the modules under the roots'
first components (`lake exe audit Yap` from an app also audits `Yap.*`). -/
def ours (env : Environment) (roots : List Name) (n : Name) : Bool :=
  match env.getModuleIdxFor? n with
  | some idx =>
    let m := env.header.moduleNames[idx.toNat]!
    m.getRoot == `Cairn || roots.any (·.getRoot == m.getRoot)
  | none => false

/-- Split `--json PATH` out of the arguments. -/
def jsonPath : List String → Option String × List String
  | "--json" :: p :: rest => let (_, r) := jsonPath rest; (some p, r)
  | a :: rest => let (j, r) := jsonPath rest; (j, a :: r)
  | [] => (none, [])

/-- Use Lean's own transitive axiom sets, including the cached sets for imports.
The private view also contains unused declarations and generated helpers. -/
def auditModules (env : Environment) (mods : Array Name) : IO Nat := do
  let mut n := 0
  for m in mods do
    let some i := env.getModuleIdx? m | throw <| IO.userError s!"not imported: {m}"
    let data := env.header.moduleData[i.toNat]!
    let file ← findOLean m
    if data.isModule && (!(← (OLeanLevel.server.adjustFileName file).pathExists) ||
        !(← (OLeanLevel.private.adjustFileName file).pathExists)) then
      throw <| IO.userError s!"missing private data for {m}"
    for c in data.constNames do
      let (axs, _) ← (collectAxioms c : CoreM _).toIO {fileName := "verify", fileMap := default} {env}
      let extra := axs.filter (· ∉ allowed)
      unless extra.isEmpty do throw <| IO.userError s!"{m}: {c} depends on {extra}"
      n := n + 1
  return n

def report (args : List String) : IO UInt32 := do
  let (json, args) := jsonPath args
  let roots := if args.isEmpty then [`CairnAll, `Cairn.Fuzz] else args.map String.toName
  initSearchPath (← findSysroot)
  let env ← importModules (roots.map ({ module := · })).toArray {} (trustLevel := 1024)
  let mut checked := 0
  let mut bad : Array String := #[]
  let mut results : Array (String × Json) := #[]
  for (n, ci) in env.constants.toList do
    unless ours env roots n do continue
    if n.isInternal then continue
    match ci with
    | .thmInfo _ | .axiomInfo _ =>
      checked := checked + 1
      let (axs, _) ← (collectAxioms n : CoreM _).toIO { fileName := "audit", fileMap := default } { env }
      let extra := axs.toList.filter (· ∉ allowed)
      unless extra.isEmpty do
        bad := bad.push s!"{n}: {extra}"
      if json.isSome then
        results := results.push (n.toString, Json.mkObj [("ok", extra.isEmpty),
          ("extraAxioms", toJson (extra.map (·.toString)))])
    | _ => pure ()
  for b in bad do IO.eprintln s!"axiom audit: {b}"
  IO.println s!"axiom audit: {checked} theorems checked, {bad.size} with disallowed axioms"
  if let some p := json then
    IO.FS.writeFile p (Json.mkObj [("roots", toJson (roots.map (·.toString))),
      ("allowed", toJson (allowed.map (·.toString))),
      ("theorems", Json.mkObj results.toList)]).compress
  return if bad.isEmpty && checked > 0 then 0 else 1

unsafe def main (args : List String) : IO UInt32 := do
  let "--verify-modules" :: names := args | return ← report args
  if names.isEmpty then throw <| IO.userError "expected module names"
  initSearchPath (← findSysroot)
  enableInitializersExecution
  let mods := names.toArray.map String.toName
  let env ← importModules (mods.map ({module := ·})) {} (level := .private) (loadExts := true)
  let n ← auditModules env mods
  let group := if names.length == 1 then names.head! else s!"{names.length} modules"
  IO.println s!"verify {group}: {n} constants"
  return 0
