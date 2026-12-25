import Cairn.DragTest

/-! Replay against actual layout, never synthesized drag actions. At 886 × 609 the
first cell starts at (47,82) with size 104 × 32. Every gap is one pixel. -/
namespace Cairn.DragTest
open Cairn.Runtime

def down (x y : Int) (clicks := 1) := Event.pointerDown ⟨x, y⟩ .primary clicks {}
def up (x y : Int) := Event.pointerUp ⟨x, y⟩ .primary {}
def go (x y : Int) := Event.pointerMove ⟨x, y⟩
def run (es : List Event) (a := app) :=
  (steps a {} (start a {} ⟨886, 609⟩) es).1

-- E9 through G11, back to B3, up at A1. Check both ends of the directed range,
-- including the hit, release position and flags. Leaving the window keeps capture.
def reversePath := [down 519 362, go 729 428, .pointerExit, go 204 164]
#guard (run reversePath).ui.pressed == some (cellRef 68)
#guard (run reversePath).app.last ==
  some ⟨⟨519, 362⟩, ⟨204, 164⟩, some (cellRef 17), false, false⟩
#guard (run (reversePath ++ [up 47 82])).app ==
  { anchor := 68, endpoint := 0,
    last := some ⟨⟨519, 362⟩, ⟨47, 82⟩, some (cellRef 0), false, true⟩ }
#guard (run (reversePath ++ [go 151 98, up (-12) (-3)])).app ==
  { anchor := 68, endpoint := 17, last := some ⟨⟨519, 362⟩, ⟨-12, -3⟩, none, false, true⟩ }
#guard (run [down 885 608, up 47 82]).app ==
  { anchor := 127, endpoint := 0, last := some ⟨⟨885, 608⟩, ⟨47, 82⟩, some (cellRef 0), true, true⟩ }
#guard (run [down 151 98, go 300 300, up 204 98]).app == {}

-- Relayout between samples. At the taller size the same y is now in row 2.
#guard (run [down 99 98, go 204 164, .resize ⟨886, 1137⟩, up 204 164]).app.endpoint == 9

-- Jitter, exact threshold, a second click, and keyboard focus.
#guard (run [down 99 98, go 101 96, up 97 100, down 99 98 2, up 100 98]).app ==
  { presses := 1, doubles := 1 }
#guard (run [down 99 98 2, go 99 95, up 99 98]).app ==
  { last := some ⟨⟨99, 98⟩, ⟨99, 98⟩, some (cellRef 0), false, true⟩ }
#guard (run [.key .tab {}, .key .enter {}, .insertText " "]).app == { presses := 2 }
#guard (run [down 99 98, .pointerUp ⟨204, 98⟩ .secondary {}, up 204 98]).app.endpoint == 1

-- A field keeps its text-selection path even if it has the flag.
def fieldApp : App Grid :=
  { app with surfaces := [.window 9200 "Field" fun _ _ =>
    .field { width := .fill, height := .fill } {}
      { ref := cellRef 0, label := "Field", role := .textField, drag := true }
      { text := "abc", caret := 0, anchor := 0 }] }

def editing := run [down 1 1] fieldApp
#guard editing.capture == .idle && editing.ui.focus == some (cellRef 0)
#guard (route TextMetrics.mono editing (go 1000 1)).2 == [.edit (cellRef 0) (.setCaret 3 true)]
#guard (route TextMetrics.mono editing (up 100 1)).2 == []

def hover (x y : Int) := Event.pointerHover ⟨x, y⟩
def interruptedField := (route TextMetrics.mono editing (hover 1000 1))
#guard interruptedField.2 == [] && interruptedField.1.ui.focus == editing.ui.focus
#guard (route TextMetrics.mono interruptedField.1 (go 1000 1)).2 == []
#guard (route TextMetrics.mono interruptedField.1 (up 1 1)).2 == []

-- Bare and window-addressed events share one press. Foreign hover cannot end
-- it, and a local hover must not deliver a final sample or leave a click armed.
def crossing := [.surface 9200 (down 99 98), .surface 42 (hover 309 164), go 204 98]
#guard (run crossing).app.endpoint == 1
#guard (run (crossing ++ [hover 309 164])).ui.hover == some (cellRef 18)
#guard (run (crossing ++ [hover 309 164, up 99 98])).app == (run crossing).app
#guard (run [down 99 98, .surface 9200 (hover 99 98), up 99 98]).app == {}

-- Interrupting a drag by opening the focused control's menu from the keyboard
-- must also work without a leading pointer event.
def menuApp : App Grid :=
  { app with surfaces := [.window 9200 "Menu" fun _ _ =>
    .box { width := .fill, height := .fill, menu := some { items := [.info "Info"] } }
      (some { ref := cellRef 0, label := "A1", drag := true }) []] }

def byKey := [down 20 20, go 55 20, .key .tab {}, .key .menu {}]
#guard (run byKey menuApp).ui.menu == some (cellRef 0)
#guard (run byKey menuApp).ui.focus == some (cellRef 0)
#guard (run byKey menuApp).capture == .idle && (run byKey menuApp).ui.pressed == none
#guard (run (byKey ++ [.menuClose 9200, go 70 20, up 20 20]) menuApp).app ==
  (run [down 20 20, go 55 20] menuApp).app

-- Resize A through the lower bound and back. Up supplies a different final x.
def resizePath := [down 146 64, go (-5) 80, go 156 64, up 178 64]
#guard (run [down 146 64, go (-5) 80]).app.widths == #v[56,152,104,104,104,104,104,104]
#guard (run [down 146 64, up 1000 64]).app.widths == #v[152,56,104,104,104,104,104,104]
#guard (run resizePath).app.widths == #v[136,72,104,104,104,104,104,104]
#guard (run (resizePath ++ [down 160 98, up 195 98])).app.last ==
  some ⟨⟨160, 98⟩, ⟨195, 98⟩, some (cellRef 1), true, true⟩

-- Interrupt, ignore a late up, then resize a different column from its own current width.
def lost := [down 146 64, go 166 64, .windowFocus false, .windowFocus true, go 300 90, up 146 64]
#guard (run lost).app == (run [down 146 64, go 166 64]).app
#guard (run lost).ui.pressed == none && (run lost).capture == .idle
#guard (run (lost ++ [down 251 64, up 261 64])).app.widths == #v[124,94,94,104,104,104,104,104]

-- A small view can withdraw its opt-in or remove the source on resize. Restoring
-- it under the pointer before up must not revive capture or synthesize a click.
def changing (remove : Bool) (optIn := true) (key := 0) : App Grid :=
  { app with surfaces := [.window 9200 "Transient" fun _ ui =>
    let small := ui.size.w < 500
    .box { width := .fill, height := .fill }
      (if small && remove then none else
        some { ref := cellRef key, label := "A1", drag := optIn && !small }) []] }

def interrupted := [down 50 50, go 100 100, .resize ⟨400, 400⟩, .resize ⟨886, 609⟩, go 150 80, up 50 50]
#guard (run interrupted (changing true)).app == (run [down 50 50, go 100 100] (changing true)).app
#guard (run interrupted (changing false)).app == (run [down 50 50, go 100 100] (changing false)).app
#guard (run [down 50 50, go 100 100, up 100 100] (changing false false)).app == { presses := 1 }
#guard (run [down 50 50, hover 60 60, up 50 50] (changing false false)).app == {}
#guard (run [down 50 50, go 100 100, up 100 100] (changing false true 128)).app == {}
#guard (run [down 50 50, .resize ⟨400, 400⟩, .resize ⟨886, 609⟩, go 150 80, up 50 50]
  (changing false)).app == {}

-- Exercise the same oracle on the real dispatch and three deliberately broken
-- deliveries. Returning to the source makes a spurious press particularly easy to miss.
inductive Fault where
  | clean | loseRelease | loseDelta | extraPress

def acceptsTrace (fault : Fault) : Bool :=
  let broken := { app with update := fun s a =>
    match fault, a with
    | .loseRelease, .drag _ d => if d.released then (s, []) else app.update s a
    | .loseDelta, .drag r d => app.update s (.drag r { d with point := d.start })
    | .extraPress, .drag r d =>
      let result := app.update s a
      if d.released then app.update result.1 (.press r) else result
    | _, _ => app.update s a }
  let widths := (run resizePath broken).app.widths
  let cells := (run [down 99 98, go 204 98, go 99 98, up 99 98] broken).app
  widths == #v[136,72,104,104,104,104,104,104] && cells.presses == 0 &&
    cells.last == some ⟨⟨99, 98⟩, ⟨99, 98⟩, some (cellRef 0), false, true⟩

#guard acceptsTrace .clean
#guard !acceptsTrace .loseRelease
#guard !acceptsTrace .loseDelta
#guard !acceptsTrace .extraPress

end Cairn.DragTest
