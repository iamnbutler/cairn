"""Exercise the real gate on a tiny, local Lake package. Reuse the same warm build."""

import json
from pathlib import Path
from subprocess import PIPE, STDOUT, run
from tempfile import TemporaryDirectory


def verify(*expected):
    result = run(["lake", "run", "cairn/verify"], cwd=package, text=True, stdout=PIPE, stderr=STDOUT)
    failed = result.returncode != 0
    if failed != bool(expected) or any(s not in result.stdout for s in expected):
        raise SystemExit(f"verify-test: expected {expected or 'success'}, got {result.returncode}\n{result.stdout}")
    print("verify-test:", "rejected " + ", ".join(expected) if expected else "accepted control")


Path("build").mkdir(exist_ok=True)
with TemporaryDirectory(dir="build") as scratch:
    package = Path(scratch).resolve()
    (package / "lean-toolchain").write_bytes(Path("lean/lean-toolchain").read_bytes())
    (package / "lakefile.lean").write_text(f"""import Lake
open Lake DSL
package probe
require cairn from {json.dumps(str(Path("lean").resolve()))}
@[default_target]
lean_lib Checks where
  globs := #[.one `Checks]
""")
    (package / "Checks").mkdir()
    root = package / "Checks.lean"
    probe = package / "Checks/Probe.lean"
    root.write_text("import Checks.Probe\n")
    good = """module
private theorem hidden : True := True.intro
public theorem Probe.control : True := True.intro
"""
    probe.write_text(good)
    verify()
    run(["lake", "exe", "audit", "Checks", "--json", "report.json"], cwd=package, check=True)
    report = json.loads((package / "report.json").read_text())
    if report != {"roots": ["Checks"], "allowed": ["propext", "Classical.choice", "Quot.sound"],
                  "theorems": {"Probe.control": {"ok": True, "extraAxioms": []}}}:
        raise SystemExit(f"verify-test: unexpected public report {report}")

    # The old object file still exists when the only import disappears.
    root.write_text("-- no imports\n")
    verify("not built: Checks.Probe")
    if not (package / ".lake/build/lib/lean/Checks/Probe.olean").exists():
        raise SystemExit("verify-test: expected a stale Probe.olean")
    root.write_text("import Checks.Probe\n")
    probe.write_text(good.replace("hidden : True := True.intro", "hidden : True := by sorry"))
    verify("Checks.Probe", "hidden", "sorryAx")
    probe.write_text(good + "private def unfinished : Nat := by sorry\n")
    verify("Checks.Probe", "unfinished", "sorryAx")

    # No extra axioms. Only replay can catch this ill-typed private proof.
    probe.write_text("""module
import Lean
open Lean
set_option debug.skipKernelTC true in
run_meta do
  let name := mkPrivateName (← getEnv) `badKernel
  addDecl (.thmDecl { name, levelParams := [], type := mkConst ``False, value := mkConst ``True.intro })
""")
    verify("leanchecker found a problem in Checks.Probe", "badKernel", "type mismatch")
