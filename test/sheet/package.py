"""Build or verify a local Worksheet bundle. Never use open or Launch Services."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent
build = root / "build"
app = build / "Worksheet.app"
executable = Path("Contents/MacOS/Worksheet")
identifier = "com.iamnbutler.worksheet"
uti = identifier + ".sheet"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=180, **kwargs)


def isolated(binary, flag, home, output=None, scenario=None, crash=False):
    require(flag in {"--sample-bytes", "--app-check", "--document-check"}, "unknown test mode")
    env = dict(PATH="/usr/bin:/bin", LANG="en_US.UTF-8", HOME=str(home),
               CFFIXED_USER_HOME=str(home), TMPDIR=str(home), WORKSHEET_OFFSCREEN="1")
    if output:
        env["WORKSHEET_CAPTURES"] = str(output)
    if scenario:
        require(flag == "--app-check" and output, "restart requires offscreen app check")
        env["WORKSHEET_RESTART"] = scenario
    result = subprocess.run([binary, flag], env=env, cwd=home, stdout=subprocess.PIPE, timeout=180)
    require(result.returncode == (73 if crash else 0),
            f"{scenario or flag} exited {result.returncode} " + result.stdout.decode(errors="replace"))
    return result.stdout


def require(ok, message):
    if not ok:
        raise SystemExit("Worksheet bundle: " + message)


def check_program(binary):
    symbols = set(run("nm", "-gjU", binary, text=True, stdout=subprocess.PIPE).stdout.splitlines())
    require({"_cairn_app_init", "_cairn_app_step", "_cairn_app_frame", "_worksheet_sample",
             "_worksheet_dark_frame", "_worksheet_checkpoint", "_worksheet_inspect",
             "_worksheet_recovery_limit", "_worksheet_file_limit"} <= symbols, "missing linked entry points")
    program = binary.read_bytes()
    require(all(flag in program for flag in (b"--app-check", b"--sample-bytes",
                b"--document-check", b"WORKSHEET_OFFSCREEN", b"WORKSHEET_RESTART")), "missing offscreen modes")
    require(all(path not in program for path in
                (os.fsencode(root.parents[1]), b"/.lane/trees/", b"/var/folders/")),
            "absolute worktree or temporary path")


def package():
    with tempfile.TemporaryDirectory(dir=build) as work:
        tmp = Path(work)
        stage = tmp / app.name
        binary = stage / executable
        resources = stage / "Contents/Resources"
        binary.parent.mkdir(parents=True)
        resources.mkdir()
        shutil.copy2(root / "Info.plist", stage / "Contents")
        # Remove the linker's absolute object and swiftmodule paths only
        # from the staged copy. Leave SwiftPM's diagnostic artifacts intact.
        run("strip", "-S", "-o", binary, root / ".build/release/Sheet")
        check_program(binary)
        icon = tmp / "Worksheet.iconset"
        icon.mkdir()
        run("swift", root / "Icon.swift", icon)
        run("iconutil", "-c", "icns", icon, "-o", resources / "Worksheet.icns")
        sample = isolated(binary, "--sample-bytes", tmp)
        require(sample[:1] == b"\x04", "expected v4 template")
        (resources / "Sample.sheet").write_bytes(sample)
        run("codesign", "--force", "--sign", "-", "--timestamp=none", stage)
        if app.exists():
            app.rename(tmp / "previous.app")
        stage.rename(app)
    print(app)


def restart(binary, output):
    from recovery import a1, checkpoint

    def launch(home, scenario, crash=False):
        log = isolated(binary, "--app-check", home, output, scenario, crash).decode()
        print(log, end="", flush=True)
        marker = ("CHECKPOINT " if crash else "recovery PASS ") + scenario
        require(marker in log.splitlines(), "missing " + marker)

    with tempfile.TemporaryDirectory(prefix="worksheet-restart-") as work:
        home = Path(work).resolve()
        store = home / "Recovery"

        def packet(formula, bound):
            slot, = store.glob("*.recovery")
            data = slot.read_bytes()
            book, draft, _, name, linked = checkpoint(data)
            require(a1(book) == b"7" and draft and draft[0] == formula
                    and draft[4:6] == (len(formula), len(formula)) and linked == bound
                    and (not linked or name == b"Original.sheet"), "checkpoint content or binding")
            return slot, data

        launch(home, "bundle-seed", crash=True)
        original = home / "Original.sheet"
        saved = original.read_bytes()
        require(a1(saved) == b"7", "original value")
        slot, before = packet(b"=2+4", True)
        launch(home, "keep")
        require(slot.read_bytes() == before, "Keep changed the draft")
        launch(home, "restore-idle", crash=True)
        require(slot.read_bytes() == before, "unchanged restore replaced the draft")
        launch(home, "restore-edit", crash=True)
        current, _ = packet(b"=2+42", False)
        require(slot == current, "first edit changed recovery slot")
        launch(home, "restore-latest")
        require(not list(store.glob("*.recovery")) and original.read_bytes() == saved
                and a1((home / "Recovered.sheet").read_bytes()) == b"=2+42", "recovered Save As")
        print("A1 · Original.sheet still 7, =2+4 retained through idle restore, "
              "=2+42 persisted unbound in the same slot, Recovered.sheet saved with result 44", flush=True)
        launch(home, "empty")
        # Replay a private copy to check the destructive choice separately.
        with slot.open("xb") as f:
            os.fchmod(f.fileno(), 0o600)
            f.write(before)
        launch(home, "discard-item")
        require(not slot.exists() and original.read_bytes() == saved, "incorrect discard")

    with tempfile.TemporaryDirectory(prefix="worksheet-restart-") as work:
        home = Path(work).resolve()
        (home / "Recovery").touch()
        launch(home, "unavailable")
    print("bundle · Keep, Restore, first edit, second restore, Save As, Discard and warning PASS", flush=True)


def check(bundle, output=build / "app-check"):
    binary = bundle / executable
    resources = bundle / "Contents/Resources"
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == identifier and info["CFBundlePackageType"] == "APPL"
            and info["CFBundleExecutable"] == info["CFBundleName"] == info["CFBundleDisplayName"]
            == binary.name, "identity")
    doc, = info["CFBundleDocumentTypes"]
    export, = info["UTExportedTypeDeclarations"]
    require(doc["CFBundleTypeRole"] == "Editor" and doc["LSHandlerRank"] == "Owner"
            and doc["LSItemContentTypes"] == [uti] and export["UTTypeIdentifier"] == uti
            and "public.data" in export["UTTypeConformsTo"]
            and export["UTTypeTagSpecification"]["public.filename-extension"] == ["sheet"], "file type")
    require((resources / info["CFBundleIconFile"]).read_bytes()[:4] == b"icns", "missing icon")
    run("codesign", "--verify", "--strict", bundle)
    check_program(binary)
    for line in subprocess.check_output(["otool", "-L", binary], text=True).splitlines()[1:]:
        require(line.strip().startswith(("/System/Library/", "/usr/lib/")), "external dependency " + line)
    loads = subprocess.check_output(["otool", "-l", binary], text=True)
    for load in loads.split("cmd LC_RPATH")[1:]:
        path = load.split("path ", 1)[1].split(" (offset")[0]
        require(path.startswith(("/usr/lib/", "@loader_path", "@executable_path")), "rpath " + path)
    print("bundle · identity, Editor declaration, icon, signature and load commands PASS", flush=True)
    with tempfile.TemporaryDirectory(prefix="worksheet-") as work:
        home = Path(work).resolve()
        require(isolated(binary, "--sample-bytes", home) == (resources / "Sample.sheet").read_bytes(),
                "template mismatch")
        for flag, expected in [("--app-check", "worksheet app PASS"),
                               ("--document-check", "worksheet documents PASS")]:
            log = isolated(binary, flag, home, output).decode()
            print(log, end="", flush=True)
            require(expected in log.splitlines(), "missing linked verification for " + flag)
    restart(binary, output)


if __name__ == "__main__":
    if sys.argv[1:] == ["build"]:
        package()
    elif sys.argv[1:] == ["check"]:
        with tempfile.TemporaryDirectory(prefix="worksheet-relocated-") as work:
            check(shutil.copytree(app, Path(work) / app.name))
    else:
        raise SystemExit("package.py build | check")
