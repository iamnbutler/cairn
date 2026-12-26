"""Require positive evidence from each worksheet check, including on warm builds."""
import json
from pathlib import Path
import subprocess
import sys


def require(ok, message):
    if not ok:
        raise SystemExit(f"sheet: {message}")


def report(path):
    file = Path("build", path)
    require(file.is_file(), f"missing report {file}")
    return json.loads(file.read_text())


def check_link():
    for binary, flags in [("lean/.lake/build/lib/libsheet_Sheet.a", "-gU"),
                          ("lean/.lake/build/lib/libsheet_Worksheet.a", "-gu"),
                          (".build/debug/Sheet", "-gU")]:
        symbols = subprocess.check_output(["nm", flags, binary], text=True).split()
        for name in ("encode", "decode"):
            require(f"_lp_sheet_Sheet_Workbook_{name}" in symbols, f"{binary} missing Sheet.Workbook.{name}")
    print("Sheet.Workbook.encode/decode defined by Sheet, referenced by Worksheet and linked")


def check_audit():
    theorems = report("audit.json")["theorems"]
    for name in ("Sheet.Codec.decode_encode", "Sheet.Workbook.decode_encode", "Sheet.Workbook.decode_checked", "Sheet.Checks.Codec.fixture_roundtrip",
                 "Sheet.Desktop.Recovery.store_iff", "Sheet.Desktop.Recovery.clear_iff", "Sheet.Desktop.Recovery.no_clear_draft",
                 "Sheet.Desktop.Recovery.no_clear_projected",
                 "Sheet.Desktop.Client.consent_required", "Sheet.Desktop.Client.late_dirty",
                 "Sheet.Desktop.Files.enqueue_order", "Sheet.Desktop.Files.freeze_snapshot",
                 "Sheet.Desktop.Tests.Save.save_dispatch", "Sheet.Desktop.Tests.Save.undo_before_done",
                 "Sheet.Desktop.Tests.Requests.update", "Sheet.Desktop.Tests.Requests.receive_file",
                 "Sheet.Desktop.Tests.Requests.Step.allocation", "Sheet.Desktop.Tests.Requests.Steps.mono",
                 "Sheet.Desktop.Tests.Requests.reachable_order", "Sheet.Desktop.Tests.Requests.native_only",
                 "Sheet.Desktop.Tests.Requests.Allocation.new_id", "Sheet.Desktop.Tests.Requests.ids_increase",
                 "Sheet.Desktop.Tests.Requests.save_dispatch", "Sheet.Desktop.Tests.Requests.Allocation.exhausted",
                 "Sheet.Desktop.Tests.Requests.At.fresh", "Sheet.Desktop.Tests.Requests.save_published",
                 "Sheet.Desktop.Tests.Requests.Replay.bootstrap_read", "Sheet.Desktop.Tests.Requests.Replay.receive_step",
                 "Sheet.Desktop.Tests.Requests.Replay.update_mono", "Sheet.Desktop.Tests.Requests.Replay.run_mono",
                 "Sheet.Desktop.Tests.Requests.Replay.update_ids", "Sheet.Desktop.Tests.Requests.Replay.request_id",
                 "Sheet.Desktop.Tests.Requests.Replay.ids_increase", "Sheet.Desktop.Tests.Requests.Replay.reachable_fresh",
                 "Sheet.Desktop.Tests.Requests.Replay.save_dispatch",
                 "Sheet.Desktop.Tests.Save.refused_bytes", "Sheet.Desktop.editor_identity",
                 "Sheet.Desktop.copyAmount_effect", "Sheet.Desktop.objects_exact", "Sheet.Desktop.context_fits", "Sheet.Desktop.Scale.inside",
                 "Sheet.Desktop.metadata_target", "Sheet.Desktop.change_exact", "Sheet.Desktop.metadata_exact", "Sheet.Desktop.width_exact",
                 "Sheet.Desktop.choice_safe", "Sheet.Desktop.begin_safe", "Sheet.Desktop.freeze_exact", "Sheet.Desktop.editor_fits", "Sheet.Desktop.add_active", "Sheet.Desktop.picked_range",
                 "Sheet.Workbook.Page.recalc_eq", "Sheet.Desktop.save_roundtrip",
                 "Sheet.Workbook.fill_get", "Sheet.Desktop.fill_exact",
                 "Sheet.Desktop.draft_preserves_document", "Sheet.Desktop.grid_paste",
                 "Sheet.Desktop.unchanged_return", "Sheet.Desktop.draft_field_effects",
                 "Sheet.Desktop.refused_candidate", "Sheet.Desktop.draft_path",
                 "Sheet.Desktop.history.receive", "Sheet.Desktop.keep_unsaved"):
        require(theorems.get(name, {}).get("ok"), f"missing or failed audit for {name}")
        print(f"audited {name}")


def check_capture():
    sequences = report("capture/capture.json")["sequences"]
    require(len(sequences) == 1 and sequences[0]["name"] == "worksheet", "missing worksheet replay")
    steps = sequences[0]["steps"]
    require([step["outcome"] for step in steps] == ["ok"] * 7, f"incomplete worksheet replay {steps}")
    require([step["ref"] for step in steps] == ["^25", "^25", "^16#44", "^25#86", "^25#86", "^25#86", "^25#86"],
            "worksheet replay lost the field or D6 target")
    require([step["step"].get("op", {}).get("kind") for step in steps] ==
            ["insert", None, None, "paste", "paste", "undo", "redo"], "worksheet actions changed")
    shots = sequences[0]["shots"]
    require(len(shots) == 8, "missing worksheet frames")
    for i, shot in enumerate(shots):
        controls = shot["controls"]
        cells = [c for c in controls if c["claim"] == 16]
        if i == 1:
            inline = [c for c in controls if c["claim"] == 25 and c["key"] == 0]
            require(len(inline) == 1 and inline[0]["label"] == "A1", "missing inline A1")
            require(inline[0]["rect"] == next(c["rect"] for c in shots[0]["controls"]
                                               if c["ref"] == "^16#1"), "A1 editor missed the cell")
        first = 2 if i == 1 else 1
        require([c["key"] for c in cells] == list(range(first, 129)), "missing or reordered cells")
        require({c["claim"] for c in controls} == {12, 16, 20, 24, 25, 35, 43, 44, 49, 50}, "duplicate commands or missing inspector")
        keys = [c["key"] for c in controls if c["claim"] == 25]
        require(sorted(keys) == [[0], [0, 1], [16], [86], [86], [86], [86], [86]][i],
                "editor identity did not follow the selected cell")
        field = [c["label"] for c in controls if c["claim"] == 25 and c["label"].startswith("Value at ")]
        require(field == ["Value at " + ("A1" if i < 2 else "A2" if i == 2 else "D6")], "entry and selection disagree")
        require([c["label"] for c in cells] == [f"{chr(65 + k % 8)}{k // 8 + 1}" for k in range(first - 1, 128)],
                "cells need plain worksheet coordinates")
        require(Path("build/capture", shot["image"]).stat().st_size > 0, "empty image")
    x, y, w, h = next(c["rect"] for c in shots[2]["controls"] if c["ref"] == "^16#44")
    require(steps[2]["at"] == [x + w // 2, y + h // 2], "D6 missed the actual target")


def check_clipboard_order():
    lines = Path("build/clipboard-order.log").read_text().splitlines()
    require("worksheet grid PASS" in lines, "missing no-gap clipboard replay")
    amount = "-" + "8" * 59 + "7"
    require(f"no-gap summary destination {amount} board {amount}" in lines, "lost full summary during ordered Paste")
    require("exact amount · every number style, signed ratio, 35 places, immediate Paste, dependent sum and Undo" in lines,
            "missing exact numeric clipboard replay")
    require("exact amount · full 1200 bytes copied, Paste refused, 42 and Redo preserved" in lines,
            "missing oversized numeric clipboard replay")
    for cut in ("false", "true"):
        require(any(line.startswith(f"no-gap cut={cut} destination=67 ") for line in lines),
                f"missing private clipboard destination for cut={cut}")
        require(f"no-gap mixed Sheet 2 cut={cut} source and trailing blank row preserved" in lines,
                f"missing mixed clipboard destination for cut={cut}")


def check_editor_identity():
    lines = Path("build/editor-identity.log").read_text().splitlines()
    require("worksheet grid PASS" in lines and
            "grid · stale insert and mark blocked, fresh explicit and rapid implicit accepted" in lines and
            "grid · acknowledged retry and sequential explicit marks" in lines and
            "grid · A1 explicit corrections rejected across tabs and implicit typing delivered" in lines and
            "grid · 400 held moves undo as one change and preserve prior history" in lines, "missing editor identity replay")
    for published in ("false", "true"):
        for mark in ("false", "true"):
            require(f"unadopted B1 published {published} mark {mark} after Return 1234 1234" in lines,
                    "missing equal-value cell switch")
        for target in ("{1, 342}", "{2, 1}"):
            require(f"grid · unapplied replacement {target} published {published} Return 1234" in lines,
                    "missing rejected-mark replacement")


def check_fuzz():
    for directory in ("fuzz", "fuzz77"):
        check_walk(report(directory + "/Worksheet.json"))


def check_walk(result):
    require(result["mode"] == "runtime" and result["sequences"] == 10 and result["stepsRun"] == 400
            and result["failingSequences"] == 0, "incomplete runtime fuzz run")
    for ref in ("^11", "^12", "^30", "^31", "^32", "^16", "^25", "^43", "^44", "^20", "^21", "^45", "^61", "^38", "^24", "^59", "^60", "^57", "^58", "^33", "^56", "^35", "^46", "^47", "^48", "^49", "^50", "^51", "^52", "^53", "^54", "^55", "^39", "^40", "^41", "^62"):
        checks = result["claims"][ref]["checks"]
        require(checks["presence"] == 410, f"{ref} missing initial or step presence checks")
        if ref in ("^31", "^32"):
            require(checks["outstanding"] == 410, f"{ref} missing history slot checks")


if __name__ == "__main__":
    {"audit": check_audit, "link": check_link, "fuzz": check_fuzz, "capture": check_capture,
     "clipboard-order": check_clipboard_order, "editor-identity": check_editor_identity}[sys.argv[1]]()
