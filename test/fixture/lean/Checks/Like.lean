import Fixture.LikeFault
import Cairn.Layout

/-! # One Like press, before any reply

The generated `like.press.post` for fixture^21 only relates the item list and its next id.
Keep that contract. Here we ask about both halves of the result of the real `app.update`.
The bounds below are the only hypothesis common to all presses. -/

namespace Fixture.Like
open Cairn Cairn.Optimistic Cairn.Layout

variable (s : State) (k : Nat) (hk : 1 ≤ k ∧ k ≤ posts)
include hk

theorem press_enabled : like.enabled s k = true := by
  simp only [like.enabled, Bool.and_eq_true, decide_eq_true_eq]
  exact hk

/-- Reduce the app's dispatch to the generated handler, including its effects. -/
theorem press_dispatch :
    app.update s (.press ⟨21, k⟩) = like.press.emit s k := by
  change (if like.enabled s k then like.press.emit s k else (s, [])) = _
  exact ite_eq_left (press_enabled s k hk)

/-- Any state, even mid-write. Only this post changes its displayed bit. -/
theorem press_shown :
    let s' := (app.update s (.press ⟨21, k⟩)).1
    s'.likes.shown k = !s.likes.shown k ∧
      ∀ j, j ≠ k → s'.likes.shown j = s.likes.shown j := by
  rw [press_dispatch s k hk]
  simp only [like.press.emit, likePress, press, feed, Likes.shown, perform_table]
  refine ⟨Table.shown_set _ _ _, fun j hj => ?_⟩
  exact congrArg Entry.want (Table.get_feed_ne _ (.set k (!·)) (Ne.symm hj))

/-- Specify the PUT from the input, independently of `writeReq`, as in `LikeMutant.pressFailures`.
The app counts all requests. The ticket counts requests for this post. -/
def StartsWrite (s : State) (k : Nat) (out : State × List Effect) : Prop :=
  let v := !s.likes.shown k
  let seq := (s.likes.table.get k).seq + 1
  let body := (if v then "1" else "0").toUTF8
  let put := Request.http "PUT" s!"http://127.0.0.1:9/like/{k}" [] body 5000
  out.2 = [.request s.nextReq put] ∧
    out.1.nextReq = s.nextReq + 1 ∧
    out.1.likes.reqs = s.likes.reqs.insert s.nextReq (.write ⟨k, seq⟩) ∧
    out.1.likes.reqs[s.nextReq]? = some (.write ⟨k, seq⟩) ∧
    (out.1.likes.table.get k).written = true ∧
    (out.1.likes.table.get k).seq = seq ∧
    (out.1.likes.table.get k).phase = .writing v

/-- Idle, or checking a view. By the invariant behind ^22 the open post shows its last
confirmed value and compares booleans by equality. Toggling therefore requires a write. -/
theorem press_open (ok : Ok s.likes) (ho : (s.likes.table.get k).phase.isOpen = true) :
    StartsWrite s k (app.update s (.press ⟨21, k⟩)) := by
  have he := ok.2 k ho
  rw [ok.1, beq_iff_eq] at he
  have hdiff : s.likes.table.same (!(s.likes.table.get k).want)
      (s.likes.table.get k).server = false := by
    simp only [ok.1, he, Bool.not_beq_self]
  rw [press_dispatch s k hk]
  simp only [StartsWrite, like.press.emit, likePress, press, feed, Table.feed_out, Table.get_feed,
    Input.key, Input.ev, Entry.step, ho, hdiff, Bool.not_false, Bool.and_self, ↓reduceIte,
    Entry.send, List.map_cons, Act.out, List.map_nil, perform, Std.TreeMap.getElem?_insert_self,
    true_and]
  exact ⟨rfl, rfl⟩

/-- Writing, in doubt or waiting for a retry. Keep the outstanding phase, sequence and
request map. Even a press that reverses the previous intent sends nothing. -/
theorem press_pending (hp : (s.likes.table.get k).phase.isOpen = false) :
    let out := app.update s (.press ⟨21, k⟩)
    out.2 = [] ∧ out.1.nextReq = s.nextReq ∧ out.1.likes.reqs = s.likes.reqs ∧
      (out.1.likes.table.get k) =
        { s.likes.table.get k with want := !s.likes.shown k, written := true } := by
  rw [press_dispatch s k hk]
  simp only [like.press.emit, likePress, press, feed, Table.feed_out, Table.get_feed,
    Input.key, Input.ev, Entry.step, hp, Bool.false_and, Bool.false_eq_true, ↓reduceIte,
    List.map_nil, perform, true_and]
  rfl

/-- Locate the keyed control in the actual window. This concerns its checked bit even if
the window clips it. -/
theorem shown_checked (m : TextMetrics) (w : Size) (ui : UI) :
    (⟨21, k⟩, some (s.likes.shown k)) ∈
      (layout m w (app.view s ui)).controls.map (fun c => (c.ref, c.checked)) := by
  have hmem : k ∈ List.range' 1 posts := List.mem_range'_1.mpr (by omega)
  rw [Layout.layout_controls]
  change _ ∈ (Fixture.view s ui).controls.map _
  rw [Fixture.view, Node.controls, Option.toList_none, List.nil_append, Grid.controlsList_eq,
    List.map_flatMap]
  apply List.mem_flatMap.mpr
  refine ⟨likesRow s ui, ?_, ?_⟩
  · simp only [List.mem_cons, or_true, true_or]
  · rw [likesRow, Node.controls, Option.toList_none, List.nil_append, List.cons_append,
      Node.controlsList, List.map_append]
    apply List.mem_append_left
    rw [Node.controls, Option.toList_none, List.nil_append, Grid.controlsList_eq,
      List.flatMap_append, List.map_append]
    apply List.mem_append_left
    rw [List.flatMap_map, List.map_flatMap]
    exact List.mem_flatMap.mpr ⟨k, hmem, .head _⟩

/-- Laying out the state returned by dispatch already gives the toggled bit. -/
theorem press_checked (m : TextMetrics) (w : Size) (ui : UI) :
    let s' := (app.update s (.press ⟨21, k⟩)).1
    (⟨21, k⟩, some (!s.likes.shown k)) ∈
      (layout m w (app.view s' ui)).controls.map (fun c => (c.ref, c.checked)) := by
  rw [← (press_shown s k hk).1]
  exact shown_checked _ k hk m w ui

end Fixture.Like

namespace Fixture.LikeMutant
open Cairn Fixture

/-- On a fresh press, throwing away the effects preserves the entire result state, so even
the original proof of ^21 still works. The singleton request clause fails. -/
theorem dropPut_breaks (k : Nat) (hk : 1 ≤ k ∧ k ≤ Like.posts) :
    let s := app.init
    let a := Action.press ⟨21, k⟩
    let bad := dropPut.update s a
    like.press.post s k bad.1 ∧
      Like.StartsWrite s k (app.update s a) ∧ ¬ Like.StartsWrite s k bad := by
  refine ⟨?_, Like.press_open app.init k hk Like.init_ok rfl, fun h => ?_⟩
  · change like.press.post app.init k (app.update app.init (.press ⟨21, k⟩)).1
    rw [Like.press_dispatch app.init k hk]
    exact like.press.sound _ _ (Like.press_enabled _ _ hk)
  · cases h.1

end Fixture.LikeMutant
