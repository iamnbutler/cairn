"""Each test has a fresh process, document and private working directory."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

child = Path(sys.argv[1]).resolve()
cases = dict(live="A", late="B", failure="base", batch="A", appear="base",
             unknown="base", startup="base", missing="base", timer="base", wake="base", queue="base", restart="base", reset="A",
             stop="base", fault="base", detached="base", cmdq="A", window="A",
             windowless="A", effect="A", tray="base", hangstart="base",
             clip="base", legacyclip="base", copyquit="base")
for mode in sys.argv[2:] or cases:
    with tempfile.TemporaryDirectory(dir=child.parent) as tmp:
        doc = Path(tmp) / "probe.txt"
        doc.write_text("base")
        result = subprocess.run([child, mode], cwd=tmp, timeout=15, check=True,
                                env=dict(os.environ, CAIRN_DEBUG_SOCKET="0"),
                                stdout=subprocess.PIPE, text=True)
        if f"checked {mode}," not in result.stdout or doc.read_text() != cases[mode]:
            raise SystemExit(f"{mode} failed, disk {doc.read_text()!r}, output {result.stdout!r}")
        print(result.stdout.strip(), flush=True)
