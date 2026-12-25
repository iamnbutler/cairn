"""Exercise the real gate on a tiny, local Lake package. Reuse the same warm build."""

import json
import sys
from pathlib import Path
from subprocess import PIPE, STDOUT, check_output, run
from tempfile import TemporaryDirectory


def verify(*expected, control="control"):
    result = run(["lake", "run", "cairn/verify"], cwd=package, text=True, stdout=PIPE, stderr=STDOUT)
    failed = result.returncode != 0
    if failed != bool(expected) or any(s not in result.stdout for s in expected):
        raise SystemExit(f"verify-test: expected {expected or 'success'}, got {result.returncode}\n{result.stdout}")
    print("verify-test:", "rejected " + ", ".join(expected) if expected else "accepted " + control)


# Make passes the same packages it verifies. Include new, untracked lakefiles too.
if sys.argv[1:]:
    files = check_output([
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--",
        "lakefile.lean", "lakefile.toml", "*/lakefile.lean", "*/lakefile.toml", ":!research",
    ], text=True)
    packages = {Path(f).parent for f in files.split("\0") if f}
    missing = packages - set(map(Path, sys.argv[1:]))
    if missing:
        raise SystemExit("verify: unlisted Lake package(s): " + ", ".join(map(str, sorted(missing))))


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
    bad = """module
import Lean
open Lean
set_option debug.skipKernelTC true in
run_meta do
  let name := mkPrivateName (← getEnv) `badKernel
  addDecl (.thmDecl { name, levelParams := [], type := mkConst ``False, value := mkConst ``True.intro })
"""
    probe.write_text(bad)
    verify("leanchecker found a problem in Checks.Probe", "badKernel", "type mismatch")

    # A deleted negative and a valid rename both leave objects matching the Checks prefix.
    probe.unlink()
    base = package / "Checks/Base.lean"
    old = package / "Checks/Old.lean"
    new = package / "Checks/New.lean"
    base.write_text("module\npublic def oldName := 1\n")
    old.write_text("import Checks.Base\ndef oldUse := oldName\n")
    root.write_text("import Checks.Old\n")
    verify(control="deletion of failed module")
    old.unlink()
    base.write_text("module\npublic def newName := 1\n")
    new.write_text("import Checks.Base\ndef newUse := newName\n")
    root.write_text("import Checks.New\n")
    verify(control="warm rename Checks.Old to Checks.New")
    if not (package / ".lake/build/lib/lean/Checks/Old.olean").exists():
        raise SystemExit("verify-test: expected a stale Old.olean")
    new.write_text(bad.replace("import Lean", "import Lean\nimport Checks.Base"))
    verify("leanchecker found a problem in Checks.New", "badKernel", "type mismatch")
