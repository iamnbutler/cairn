# Prove a move and run its invariant

**One press adds exactly one.** A jump from 1 to 3 increases the count and keeps it
positive. Write a promise that catches that bug.

Open [App/Claims.lean](../test/fuzz-scope/app/App/Claims.lean). From the lane root,
run these commands. Stay in the app directory and repeat the build after each edit.

```sh
cd test/fuzz-scope/app
lake build App.Claims
```

## 1. State the result

In `bump`, `sees` tells the reader what to expect. Lean checks `post`. Relate the
new count directly to the old one (`s'.n = s.n + 1`). Repeating the implementation
would repeat its bugs. Add equalities for fields the action must leave alone.

Give Lean types **before** using shorthand constructors and projections, as in the
first two examples.

| Part | What Lean needs |
|---|---|
| Press | For `machine.update s a`, bind `s : State` and give `.press ⟨1, k⟩` the type `Action`. |
| Key | Claim 1 ignores `k : Nat`. Keyed moves bind `(k : Nat)` after the state. |
| Message | `machine.receive` takes `s : State` and `m : Msg`. |
| Result | Both return `State × List Effect`. A move's `post` covers the state (`.1`). Check effects (`.2`) separately. |

## 2. Inspect the generated declarations

Probe the last successful build. For a failing edit, put `trace_state` after
`intro s` in `sound`, rebuild and remove the trace.

```sh
lake env lean --stdin <<'LEAN'
import App.Claims
open App
#check bump.press.sound
#print bump.press.post
#check bump.preserves
#check positive.step
#check positive.receive
#print positive.check
LEAN
```

After `intro s`, the goal is `post s (apply s)`. Both counts reduce to the same
expression, so `rfl` works. Check the binder order again for keyed moves, edits
(`op : TextOp`) or an explicit `enabled` clause (adds an `enabled … = true` hypothesis).

## 3. Make the proof fail

The paired examples unfold only `bump.press.post`. They differ by one digit in the
proposed next state. Run the second without its guard, leaving the file untouched.

```sh
sed '/^#guard_msgs in$/d' App/Claims.lean | lake env lean --stdin
```

**Expect exit 1** with `s.n + 2 = s.n + 1` unsolved. Fix the increment. Weakening
the promise to “increases” would hide the bug. Use `#guard_msgs` on an anonymous
`example` to require this diagnostic without leaving a failed theorem behind.
The theorem `tooFar` proves the counterexample.

## 4. Verify a runnable invariant

Both `proofOnly` and `positive` prove the count stays positive. Prove `init` once,
use `machine.preserves` and each move's `preserves` for `step`, and prove `receive`
if messages change the state. Here the default ignores them. `positive.reachableAll`
covers every state reachable by actions and messages.

To **require a runnable check**, write `decidable st := d st`. Lean requires
`d st : Decidable (holds st)` and generates `check st : Bool` by deciding that
proposition. A Boolean or a decision for another property fails at the clause.
Compare `countDec 1 st.n` (decides via `1 ≤ st.n`) with the rejected `countDec 2 st.n`.

Omit the clause and Cairn tries bounded unfolding and instance search. On failure,
as for the unbounded existential in `proofOnly`, the proof stands without a `check`.

```sh
lake exe fuzz Claims --seed 0 --iterations 1 --steps 3 -v --out build/primer
cat build/primer/Claims.json
```

Compare the verbose trace with `claims` in the JSON.

- `^1` says “not run” even though the trace shows three presses. Model mode sends
  actions straight to `update` and runs no move-specific checks here.
- `^3` says “not runnable” because search found no decision procedure.
- `^4` passes four checks (initial state plus three steps).

That's [executable evidence](fuzz.md) for one model run. The file also proves
`positive.check s = true ↔ positive.holds s` for every state.

## 5. Preserve ids

These ids belong to the unpublished `fuzzapp` test. Leave both ledgers untouched.
Keep scoped ids across proof edits. Give changed meanings fresh ids and retire
obsolete claims. Never reuse ids or hand-edit `claims.lock`. Review hash warnings
and use the owning package's [ledger tool](claims.md#the-ledger).

From the lane root, `make fuzz-scope` audits the example and checks this walkthrough.
`make check` also runs lint, kernel replay and both framework and fixture ledger checks.
