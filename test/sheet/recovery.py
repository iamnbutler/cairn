"""Run only the linked offscreen child, never a live app. Check disk independently."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import uuid
import zlib


def require(condition, why):
    if not condition:
        raise RuntimeError(why)


class Reader:
    def __init__(self, data):
        self.data = data
        self.offset = 0

    def take(self, size):
        start = self.offset
        self.offset += size
        require(self.offset <= len(self.data), "short data")
        return self.data[start:self.offset]

    def number(self, count=4):
        return int.from_bytes(self.take(count), "little")

    def blob(self):
        return self.take(self.number())

    def byte(self):
        return self.number(1)

    def end(self):
        require(self.offset == len(self.data), "trailing data")

    def header(self, magic):
        require(self.take(len(magic)) == magic, "version")
        require(self.number() == zlib.adler32(self.data[self.offset:]), "checksum")


def workbook(data):
    r = Reader(data)
    r.header(b"\x04")
    count, active, alloc = r.number(), r.number(), r.number()
    pages = {}
    for _ in range(count):
        key, name, selection = r.number(), r.blob(), r.take(4)
        cells = [(r.blob(), r.take(6)) for _ in range(128)]
        geometry = r.take(36)
        objects = []
        for _ in range(r.number()):
            area = r.take(4)
            if r.byte():
                objects.append((area, "chart", r.take(4)))
            else:
                objects.append((area, "table", r.blob(), r.take(3)))
        pages[key] = dict(name=name, cells=cells, objects=objects, geometry=geometry, selection=selection)
    r.end()
    require(len(pages) == count and active in pages and alloc > max(pages), "page identity")
    return pages, active


def a1(data):
    pages, active = workbook(data)
    return pages[active]["cells"][0][0]


def checkpoint(data):
    r = Reader(data)
    r.header(b"WSR\x01")
    serial, bound, name, panel = r.number(8), r.byte(), r.blob(), r.number()
    require(serial > 0 and bound in (0, 1), "metadata")
    draft = None
    if r.byte():
        sheet, role = r.number(), r.byte()
        target = r.take([5, 12, 0, 4][role])
        anchor, caret = r.number(), r.number()
        pick = r.take(8) if r.byte() else None
        completion = r.number() if r.byte() else None
        draft = (r.blob(), sheet, role, target, anchor, caret, pick, completion)
    book = r.blob()
    r.end()
    workbook(book)
    return book, draft, panel, name, bound


def exercise(root, child):
    def run(home, scenario, crash=False, parent=None):
        home.mkdir(mode=0o700, exist_ok=True)
        env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(home),
                   PATH="/usr/bin:/bin", LANG="en_US.UTF-8")
        if parent:
            env["WORKSHEET_TEMP_PARENT"] = str(parent)
        result = subprocess.run([child, "--recovery-check", scenario, home], timeout=45,
                                env=env, cwd=home, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
        lines = result.stdout.splitlines()
        print("\n".join(line for line in lines if not line.startswith("OFFER ")), flush=True)
        marker = ("CHECKPOINT " if crash else "recovery PASS ") + scenario
        require(result.returncode == (73 if crash else 0) and marker in lines,
                f"{scenario} failed to reach boundary, exit {result.returncode}")
        return [line[6:] for line in lines if line.startswith("OFFER ")]

    def items(home):
        folder = home / "Recovery"
        require(folder.stat().st_mode & 0o777 == 0o700, "store mode")
        result = {}
        for path in folder.glob("*.recovery"):
            require(path.stat().st_mode & 0o777 == 0o600, "item mode")
            result[path] = path.read_bytes()
        return result

    # Exercise repeated native startup over packed directory records. Even
    # unrelated names carry readable packets so a loose filter is observable.
    home = root / "large"
    folder = home / "Recovery"
    folder.mkdir(parents=True)
    drafts = []
    for seed in ("minus", "sheet"):
        source = root / ("seed-" + seed)
        run(source, seed, True)
        drafts.append(next(iter(items(source).values())))
    expected = []
    for i in range(150):
        key = str(uuid.uuid4()).upper()
        expected.append(key)
        (folder / (key + ".recovery")).write_bytes(drafts[i % 2])
    for name in ["x", "z" * 240, "記録.recovery", "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee.recovery",
                 expected[0] + ".recovery.bak", expected[1] + ".scratch", "!" * 36 + ".recovery"]:
        (folder / name).write_bytes(drafts[0])

    def contents(folder):
        return {p.name: (p.stat().st_ino, p.read_bytes()) for p in folder.iterdir()}

    before = contents(folder)
    for launch in (1, 2):
        require(run(home, "scan") == sorted(expected), "wrong recovery offers or order")
        require(contents(folder) == before, "Keep changed the large recovery folder")
        print(f"scan launch {launch} PASS · 150 ordered drafts, {len(before)} unchanged files")

    # Keep the literal /private prefix on both sides of mkdir and restart.
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="cairn-recovery-") as tmp:
        parent = Path(tmp)
        home = root / parent.name
        run(home, "sheet", True, parent)
        before = items(parent)
        require(len(before) == 1, "first launch missed literal path")
        folder = parent / "Recovery"
        unknown = folder / "future.recovery"
        scratch = folder / (".cairn-" + str(uuid.uuid4()).upper())
        scratch.mkdir()
        for path in (unknown, scratch / "data"):
            path.write_bytes(b"preserve")
        run(home, "restore-sheet", parent=parent)
        require(not next(iter(before)).exists(), "literal path restore didn't retire")
        run(home, "empty", parent=parent)
        real = folder.rename(parent / "Real")
        folder.symlink_to(real, target_is_directory=True)
        run(home, "unavailable", parent=parent)
        require(folder.is_symlink() and unknown.read_bytes() == (scratch / "data").read_bytes() == b"preserve",
                "unexpected recovery cleanup")
        print("literal /private/tmp first launch, restart, stranded scratch and symlink PASS")

    run(root / "paths", "storage")
    unavailable = root / "denied"
    unavailable.mkdir()
    (unavailable / "Recovery").write_bytes(b"unavailable")
    run(unavailable, "unavailable")
    run(root / "cost", "cost")
    for case in ("lost", "late", "repeat", "minus", "table", "tables", "book", "chart", "sheet",
                 "proposal", "picked", "marked", "veto", "projection", "provisional",
                 "pending5", "late5", "uncertain-before", "uncertain-after", "io-before", "io-after"):
        home = root / case
        denied = case.startswith("io-")
        source = home / "Source" if denied else home
        source.mkdir(parents=True)
        run(home, case, True)
        before = items(home)
        original = source / "Original.sheet"
        saved = original.read_bytes() if original.exists() else None
        if case in ("projection", "provisional", "pending5", "late5", "uncertain-before", "uncertain-after"):
            require(a1(saved) == (b"5" if case == "provisional" else b"17"), "A install")
            visible = {"projection": b"42", "provisional": b"17"}.get(case, b"5")
            pair = [checkpoint(data) for data in before.values()]
            require(len(pair) == 2 and any(d and d[0] == b"29" for _, d, *_ in pair) and
                    any(not d and a1(b) == visible for b, d, *_ in pair), "wrong recovery pair")
            run(home, "restore-five" if visible == b"5" else "restore-" + case)
        else:
            require(len(before) == 1, "wrong surviving window")
            book, draft, panel, name, bound = checkpoint(next(iter(before.values())))
            recovered = home / "Recovered.sheet"
            if case in ("lost", "late", "repeat"):
                require(a1(saved) == b"alpha" and saved == book and draft[0] == b"bravo"
                        and bound and name == b"Original.sheet", "receipt lost newer draft")
                if case == "lost":
                    run(home, "keep")
                    require(items(home) == before, "Keep mutated checkpoint")
                    run(home, "restore-bravo", True)
                    require(items(home) == before and original.read_bytes() == saved, "bootstrap mutation")
                run(home, "restore-save" if case == "lost" else "restore-discard")
                if case == "lost":
                    require(a1(recovered.read_bytes()) == b"bravo", "bad Save As")
            elif case == "minus":
                require(saved == book and a1(book) == b"7" and draft[0] == b"-", "draft-only")
                run(home, "restore-minus", True)
                require(checkpoint(next(iter(items(home).values())))[1] is None, "deleted draft")
                run(home, "restore-cancelled")
            elif case in ("chart", "table", "tables", "book"):
                pages, active = workbook(book)
                page = pages[2]
                require(active == 2 and pages[1]["cells"][0][0] == b"Notes" and
                        page["cells"][25][0] == b"=SUM(B2:B3)" and
                        [obj[1] for obj in page["objects"]] == [("table" if case == "tables" else "chart"), "table"] and
                        panel == (1 if case == "chart" else 2), "object or formula lost")
                run(home, "restore-" + case)
                if case in ("table", "tables"):
                    require(draft[:3] == (b"Field notes", 2, 3) and int.from_bytes(draft[3], "little") == 1,
                            "wrong table draft")
                    obj = page["objects"][1]
                    page["objects"][1] = (*obj[:2], b"Field notes", obj[3])
                    require(workbook(recovered.read_bytes()) == (pages, active), "rename changed other data")
                else:
                    require(recovered.read_bytes() == book, "workbook bytes differ")
            else:
                if case == "veto" or denied:
                    require(a1(saved) == (b"5" if denied else b"17") and draft[0] == b"29" and not bound,
                            "clean window resurrected")
                run(home, "restore-veto" if denied else "restore-" + case)
        require(not items(home), "retired item survived")
        run(home, "empty")
        require((original.read_bytes() if original.exists() else None) == saved, "original mutated")

    home = root / "stale"
    run(home, "minus", True)
    before = items(home)
    run(home, "keep-save")
    saved = (home / "Original.sheet").read_bytes()
    require(a1(saved) == b"81" and items(home) == before, "stale save interference")
    run(home, "restore-stale")
    require((home / "Original.sheet").read_bytes() == saved, "old checkpoint overwrote a later save")
    run(home, "empty")
    home = root / "replaced"
    run(home, "minus", True)
    before = items(home)
    run(home, "replace-during-choice")
    require(items(home) == before, "stale choice deleted new generation")
    home = root / "corrupt"
    run(home, "minus", True)
    path, packet = next(iter(items(home).items()))
    copies = [packet[:4], packet[:3] + b"\x02" + packet[4:], packet[:-1] + bytes([packet[-1] ^ 1]),
              bytes(600000)]
    path.unlink()
    for copy in copies:
        (path.parent / (str(uuid.uuid4()).upper() + ".recovery")).write_bytes(copy)
    before = items(home)
    run(home, "invalid")
    require(items(home) == before, "corrupt or future data changed")
    run(root / "discard", "sheet", True)
    run(root / "discard", "discard-item")
    run(root / "discard", "empty")


if __name__ == "__main__":
    os.umask(0o077)
    build = Path(__file__).resolve().parent / "build"
    (build / "toolbar-check").mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=build, prefix="recovery-") as tmp:
        root = Path(tmp)
        child = root / "RecoveryChild"
        shutil.copy2(".build/debug/Sheet", child)
        require(b"--recovery-check" in child.read_bytes(), "wrong binary")
        exercise(root, child)
    print("worksheet recovery PASS")
