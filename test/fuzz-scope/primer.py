"""Compare the primer with fixed commands, then run those commands. Never execute Markdown."""

import json
from pathlib import Path
import re
import shlex
import subprocess

app = Path("test/fuzz-scope/app")
build = "lake build App.Claims"
lean = "lake env lean --stdin"
probes = """import App.Claims
open App
#check bump.press.sound
#print bump.press.post
#check bump.preserves
#check positive.step
#check positive.receive
#print positive.check
"""
unguard = "sed '/^#guard_msgs in$/d' App/Claims.lean"
fuzz = "lake exe fuzz Claims --seed 0 --iterations 1 --steps 3 -v --out build/primer"
report = Path("build/primer/Claims.json")

doc = Path("docs/proof-primer.md").read_text()
blocks = re.findall(r"^```sh\n(.*?)\n^```$", doc, re.M | re.S)
if blocks != [
    f"cd {app}\n{build}",
    f"{lean} <<'LEAN'\n{probes}LEAN",
    f"{unguard} | {lean}",
    f"{fuzz}\ncat {report}",
]:
    raise SystemExit("primer: shell examples differ from test/fuzz-scope/primer.py")


def run(command, **kwargs):
    return subprocess.run(shlex.split(command), cwd=app, text=True, **kwargs)


run(build, check=True)
run(lean, input=probes, check=True)
source = run(unguard, capture_output=True, check=True).stdout
red = run(lean, input=source, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
goal = "error: unsolved goals\ns : State\n⊢ s.n + 2 = s.n + 1"
if red.returncode != 1 or goal not in red.stdout or red.stdout.count("error:") != 1:
    raise SystemExit(f"primer: expected just the off-by-one goal, got\n{red.stdout}")

(app / report).unlink(missing_ok=True)
trace = run(fuzz, stdout=subprocess.PIPE, check=True).stdout
data = json.loads((app / report).read_text())
claims = data["claims"]
if not (
    data["mode"] == "model" and data["seed"] == 0
    and data["iterations"] == 1 and data["stepsRun"] == 3
    and trace.count("press ^1 → press ^1") == 3
    and claims["^1"]["pass"] is None and claims["^1"]["note"] == "not run"
    and claims["^3"]["pass"] is None
    and claims["^3"]["note"] == "not runnable: no Decidable instance"
    and claims["^4"]["pass"] is True and claims["^4"]["checks"]["invariant"] == 4
):
    raise SystemExit(f"primer: unexpected trace or claim evidence\n{trace}\n{claims}")
print("primer: expected proof failure, 3 presses, ^3 not runnable, ^4 passed 4 checks")
