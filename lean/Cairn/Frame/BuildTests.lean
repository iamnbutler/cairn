import Cairn.Frame.Build

/-! Checks for `Cairn.Frame.Build`, kept out of the module so they can use `#guard`
(a `#guard` in a `module` needs a `meta import` of what it evaluates). -/

namespace Cairn

/-! ## Examples -/

namespace Frame.Examples

private def button : Control := { ref := ⟨1, 0⟩, label := "Add" }
private def field : Control := { ref := ⟨2, 0⟩, role := .textField, label := "New todo" }
private def win : Rect := ⟨0, 0, 400, 300⟩

/-- A clipping column holding a button with a label and a focused field. -/
private def sample : Laid :=
  .box win win { clip := true, background := some ⟨255, 255, 255, 255⟩ } none [
    .box ⟨10, 10, 80, 24⟩ win { background := some ⟨0, 0, 255, 255⟩ } (some button) [
      .text ⟨20, 14, 30, 16⟩ win 27 {} "Add"],
    .field ⟨10, 40, 200, 24⟩ win {} {} field { text := "héllo", caret := 5, anchor := 2 }
      ⟨14, 57⟩ ⟨44, 44, 1, 16⟩ [⟨24, 44, 20, 16⟩]]

private def f := ofLaid { focus := some ⟨2, 0⟩ } sample

#guard f.draws.size == 9
#guard f.draws[0]! == .rect win (some ⟨255, 255, 255, 255⟩) 0 none
#guard f.draws[1]! == .pushClip win
#guard f.draws[3]! == .text ⟨20, 27⟩ {} ⟨0, 0, 0, 255⟩ "Add"
#guard f.draws.back! == .popClip
#guard f.ax.map (·.role) == #[.button, .text, .textField]
#guard f.ax.map (·.parent) == #[none, some 0, none]
#guard f.ax[2]!.value == "héllo" && f.ax[2]!.focused
#guard (f.textInput.map (·.selection)) == some (2, 5)
-- No caret while there is a selection; a caret once it collapses.
#guard !(f.draws.contains (.rect ⟨44, 44, 1, 16⟩ (some ⟨0, 0, 0, 255⟩) 0 none))
#guard (ofLaid { focus := none } sample).textInput.isNone
#guard (f.textInput.map (·.textOrigin)) == some ⟨14, 57⟩

-- Window deactivation changes only paint. Keep the IME's marked text,
-- insertion point and selection exactly as the focused field reported them.
private def live : UI := { focus := some field.ref }
private def inactive := { live with windowFocused := false }
private def muted : Draw := .rect ⟨24, 44, 20, 16⟩ (some ⟨128, 128, 128, 77⟩) 0 none
private def blue : Draw := .rect ⟨24, 44, 20, 16⟩ (some selectionColor) 0 none
private def dim := ofLaid inactive sample
#guard f.draws.contains blue && dim.draws.contains muted && !dim.draws.contains blue
#guard dim.ax == f.ax && dim.textInput == f.textInput
#guard (ofLaid { focus := some button.ref } sample).draws.contains muted

private def caret : Rect := ⟨44, 44, 1, 16⟩
private def mark : Laid := .field ⟨10, 40, 200, 24⟩ win {} {} field
  { text := "héllo", caret := 5, anchor := 5, marked := some (2, 5) } ⟨14, 57⟩ caret []
private def bar : Draw := .rect caret (some ⟨0, 0, 0, 255⟩) 0 none
private def editing := ofLaid live mark
private def paused := ofLaid inactive mark
#guard editing.draws.contains bar && !paused.draws.contains bar
#guard paused.ax == editing.ax && paused.textInput == editing.textInput &&
  paused.textInput.any fun t => t.caret == caret && t.marked == some (2, 5) && t.selection == (5, 5)
#guard [sample, mark].all fun tree =>
  let restored := ofLaid { inactive with windowFocused := true } tree
  let before := ofLaid live tree
  restored.ax == before.ax && restored.draws == before.draws && restored.textInput == before.textInput

-- A mirror paints neither selection nor caret, even on a focused surface.
-- The actual text, mark, replacement range, AX focus and geometry survive.
private def mirror (showSelection selected : Bool) : Laid :=
  .field ⟨10, 40, 200, 24⟩ win {} {} field
    { text := "héllo", caret := 5, anchor := if selected then 2 else 5,
      marked := some (2, 5), paintSelection := showSelection }
    ⟨14, 57⟩ caret (if selected then [⟨24, 44, 20, 16⟩] else [])
#guard [true, false].all fun selected =>
  let before := ofLaid live (mirror true selected)
  let passive := ofLaid live (mirror false selected)
  let other := ofLaid inactive (mirror false selected)
  let decoration := if selected then blue else bar
  before.draws.contains decoration && !passive.draws.contains decoration &&
    passive.draws == other.draws && !other.draws.contains muted &&
    passive.ax == before.ax && passive.textInput == before.textInput &&
    passive.textInput.any fun t => t.caret == caret && t.marked == some (2, 5)

private def colored (text : String) (secure : Bool) (colors : List TextColor) :=
  ofLaid live (.field ⟨10, 40, 200, 24⟩ win {} {} field
    { text, caret := 1, anchor := 1, colors, secure, placeholder := "Name" }
    ⟨14, 57⟩ caret [])

#guard let spans := [TextColor.mk 0 1 selectionColor]
       let before := colored "é" false []
       let after := colored "é" false spans
       after.ax == before.ax && after.textInput == before.textInput &&
         after.draws.contains (.textColor 0 1 selectionColor) &&
         (colored "•" true spans).draws == (colored "•" true []).draws &&
         (colored "" false spans).draws == (colored "" false []).draws

end Frame.Examples


end Cairn
