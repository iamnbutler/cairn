import Sheet.Codec

/-! Run with `lake build Checks.Codec`. Keep these fixtures out of the app. -/

namespace Sheet.Checks.Codec

open Sheet.Codec

-- Paste at G15, then drag from H16 back to G15.
def pasted := update (update {} (.select ⟨14, 6⟩ ⟨14, 6⟩)).state
  (.paste "0\t-64\n18446744073709551617\t-18446744073709551616")
def sheet := (update pasted.state (.select ⟨15, 7⟩ ⟨14, 6⟩)).state.current
def saved := encode sheet

#guard pasted.error == none
#guard sheet.get ⟨0, 0⟩ == none && sheet.get ⟨14, 6⟩ == some 0
#guard sheet.get ⟨14, 7⟩ == some (-64)
#guard sheet.get ⟨15, 6⟩ == some 18446744073709551617
#guard sheet.get ⟨15, 7⟩ == some (-18446744073709551616)
#guard sheet.selection == ⟨⟨15, 7⟩, ⟨14, 6⟩⟩

-- Independent v1 bytes. The last two cell codes are 2^65 + 3 and 2^65.
#guard saved.toList == [1, 15, 7, 14, 6] ++ List.replicate 118 0 ++ [1, 129, 0] ++
  List.replicate 6 0 ++ [132] ++ List.replicate 8 128 ++ [3, 132] ++ List.replicate 8 128 ++ [0]
theorem fixture_roundtrip : decode saved = some sheet := decode_encode sheet
#guard decode saved == some sheet
#guard decode (encode {}) == some {}

-- Every strict prefix, including a partial header and an unterminated final integer.
#guard (List.range saved.size).all fun n => (decode (saved.extract 0 n)).isNone
#guard decode (saved.push 0) == none
#guard decode (saved.set! 0 2) == none
#guard decode (saved.set! 1 16) == none
#guard decode (saved.set! 2 8) == none
#guard decode (saved.set! 3 16) == none
#guard decode (saved.set! 4 8) == none

-- An overlong A1 (0x80 0x00) leaves all other cells intact.
#guard decode ((saved.extract 0 5).push 128 ++ saved.extract 5 saved.size) == none

-- Negative control. A valid zero in place of a blank preserves the total.
def changed := saved.set! 5 1
#guard (decode changed).map Worksheet.total == some sheet.total
#guard decode changed != some sheet

end Sheet.Checks.Codec
