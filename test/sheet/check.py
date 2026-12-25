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
            require(f"_lp_sheet_Sheet_Codec_{name}" in symbols, f"{binary} missing Sheet.Codec.{name}")
    print("Sheet.Codec.encode/decode defined by Sheet, referenced by Worksheet and linked")


def check_audit():
    theorems = report("audit.json")["theorems"]
    for name in ("Sheet.Codec.decode_encode", "Sheet.Checks.Codec.fixture_roundtrip",
                 "Sheet.Desktop.Tests.Save.save_dispatch", "Sheet.Desktop.Tests.Save.undo_before_done",
                 "Sheet.Desktop.Tests.Save.refused_bytes",
                 "Sheet.Desktop.history.receive", "Sheet.Desktop.keep_unsaved"):
        require(theorems.get(name, {}).get("ok"), f"missing or failed audit for {name}")
        print(f"audited {name}")


def check_capture():
    sequences = report("capture/capture.json")["sequences"]
    require(len(sequences) == 1 and sequences[0]["name"] == "sales", "missing sales replay")
    steps = sequences[0]["steps"]
    require([step["outcome"] for step in steps] == ["ok"] * 7, f"incomplete sales replay {steps}")


def check_fuzz():
    result = report("fuzz/Worksheet.json")
    require(result["mode"] == "runtime" and result["sequences"] == 10 and result["stepsRun"] == 400
            and result["failingSequences"] == 0, "incomplete runtime fuzz run")


if __name__ == "__main__":
    {"audit": check_audit, "link": check_link, "fuzz": check_fuzz, "capture": check_capture}[sys.argv[1]]()
