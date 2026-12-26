import CairnFrame
import CairnHost
import CairnRender
import Foundation
import Synchronization

/// Exercise the linked worksheet with native events, real asynchronous file
/// handlers and a deterministic inbox. No window, pasteboard or desktop input.
enum SaveCheck {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(message) }
    }

    static func fixture() throws -> String {
        try String(contentsOf: sheetPackage.appendingPathComponent("values.tsv"), encoding: .utf8)
    }

    /// Check actual frame data also after reopening arbitrary v1 bytes.
    static func neutral(_ frame: Frame) throws {
        let forbidden = ["Bread", "Pastries", "Cakes", "Coffee", "Tea", "Retail", "Catering",
                         "Refunds", "Total", "Net sales", "Oct", "Receipt", "Day total", "Column total"]
        try require(frame.ax.allSatisfy { n in
            !forbidden.contains(n.label) && !["Bakery", "USD", "$", "October 2026", "bakery.sheet"].contains {
                n.label.contains($0) || n.value.contains($0)
            }
        }, "sample label or private storage in worksheet")
        let cells = frame.ax.filter { $0.control?.claim == 16 }
        try require(cells.count == 128 && cells.enumerated().allSatisfy { i, n in
            n.control?.key == UInt32(i + 1) && n.label == String(UnicodeScalar(65 + i % 8)!) + String(1 + i / 8)
        }, "wrong cell coordinates")
    }

    static func run(app: LeanApp, size: Size) -> Int32 {
        let status = Mutex<Int32>(1)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            defer { done.signal() }
            do {
                try replay(app, size)
                status.withLock { $0 = 0 }
            } catch {
                print("worksheet replay failed: \(error)")
            }
        }
        thread.stackSize = 64 << 20
        thread.start()
        while done.wait(timeout: .now()) != .success { RunLoop.current.run(until: Date().addingTimeInterval(0.002)) }
        return status.withLock { $0 }
    }

    static func replay(_ app: LeanApp, _ size: Size) throws {
        let output = sheetPackage.appendingPathComponent("build/save-check")
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = output.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        try projection(app, size)
        try aggregate(app, size)
        let file = DiskReplay(app, size, scratch)
        defer { try? file.end() }
        let renderer = try Renderer()
        var frame: Frame { file.frame.frame }
        func step(_ events: Event...) throws { try file.step(events.map(DocumentEvent.input)) }
        func deliver(_ reply: DocumentEvent) throws { try file.step([reply]) }
        func control(_ claim: UInt32, _ key: UInt32 = 0) -> AxNode? {
            frame.ax.first { $0.control == ControlRef(claim: claim, key: key) }
        }
        func command(_ claim: UInt32) -> MenuRecord? {
            frame.surfaces.first { $0.kind == .menuBar && $0.place == 9 }?.status.menu.first {
                $0.kind == .item && $0.control?.claim == claim
            }
        }
        func choose(_ claim: UInt32) throws {
            guard let item = command(claim), item.enabled, let ref = item.control else {
                throw Failure("absent or disabled menu command ^\(claim)")
            }
            try step(.menuSelect(place: 9, ref))
        }
        func click(_ claim: UInt32, _ key: UInt32 = 0) throws {
            guard let rect = control(claim, key)?.rect else { throw Failure("missing ^\(claim)#\(key)") }
            let p = Point(x: rect.x + rect.w / 2, y: rect.y + rect.h / 2)
            try step(.pointerMove(p), .pointerDown(p, .primary, clicks: 1, Mods()), .pointerUp(p, .primary, Mods()))
        }
        func shown(_ text: String) throws {
            try require(frame.ax.contains { $0.label == text && $0.rect.w > 0 }, "missing ‘\(text)’")
        }
        func capture(_ name: String) throws {
            try renderer.image(frame).writePNG(to: output.appendingPathComponent(name + ".png"))
        }
        func cells() throws -> [String] {
            let values = (1...128).compactMap { control(16, UInt32($0))?.value }
            try require(values.count == 128, "expected all 128 cells")
            return values
        }
        func verify(_ expected: [String], _ selected: [UInt32], _ range: String) throws {
            try neutral(frame)
            try require(try cells() == expected, "reopened values differ")
            let keys = frame.ax.filter { $0.selected && $0.control?.claim == 16 }.compactMap { $0.control?.key }
            try require(keys == selected, "selection differs: \(keys)")
            if selected.count == 1 {
                try require(frame.ax.contains { $0.label == "Value at " + range && $0.control?.claim == 25 },
                            "editor did not track the saved cell")
            } else {
                try shown("Selected " + range) // includes anchor and focus in order
            }
            try shown("Saved")
            try require(!frame.ax.contains { $0.label == "Document" }, "repeated save status")
        }

        // Hold the actual adapter receipt while the engine receives a close,
        // a revoke and a new application-wide attempt. Check the decoded frame,
        // including all four renders per operation on failure.
        var attempt: UInt64 = 0
        var missing: [String] = []
        func checkPending(_ progress: String, _ name: String) throws {
            try step(.resize(.init(w: 864, h: 580)))
            try shown(progress)
            for inspector in [true, false] {
                if !inspector { try choose(11) }
                for quit in [false, true] {
                    attempt += 1
                    let key = DocumentAttempt(id: attempt, scope: quit ? .application : .window)
                    let action = quit ? "Quit" : "Close"
                    let expected = progress + " · " + action + " again when done"
                    let shot = "pending-\(name)-\(action.lowercased())-" + (inspector ? "shown" : "hidden")
                    func visible() -> Bool {
                        frame.ax.contains { n in n.label == expected && n.rect.y > 540 &&
                            n.rect.x >= 0 && n.rect.w > 0 && n.rect.x + n.rect.w <= 864 }
                    }
                    try file.step([.close(key)])
                    try require(file.frame.vote?.decision == .decline && file.frame.requests.isEmpty,
                                "pending file consent")
                    let initial = visible()
                    try file.step([.revoke(key)])
                    try capture(shot)
                    try require(file.frame.vote == nil, "vote after revoke")
                    if !initial || !visible() { missing.append(shot) }
                }
            }
            try choose(11)
            try step(.resize(size))
        }
        func checkFinished() throws {
            try require(!frame.ax.contains { $0.label.contains("again when done") }, "stale retry advice")
        }

        func execute(_ id: UInt32) throws -> DocumentEvent { try file.execute(id) }
        func start() throws { try file.start() }
        try file.start(new: true)
        try shown("Not saved")
        try neutral(frame)
        try require(try cells().allSatisfy(\.isEmpty) && control(16, 1)?.selected == true, "new worksheet")
        try step(.paste(try fixture()))
        try click(16, 18)
        try step(.insertText("360"), .key(.enter, Mods()))
        try click(16, 44)
        let before = try cells()
        try require(before[17] == "360" && before[43] == "93", "unexpected pre-paste values")
        var pasted = before
        for (key, value) in [(44, "145"), (45, "69"), (52, "188"), (53, "78")] { pasted[key - 1] = value }
        // D15 and E15 are ordinary dependents in the imported sample.
        try require(before[115] == "1753" && before[116] == "717", "sample formulas")
        pasted[115] = "1888"
        pasted[116] = "776"
        let block = Event.paste("145\t69\r\n188\t78\r\n")
        try step(block)
        try require(try cells() == pasted, "2×2 paste differs")
        try shown("Pasted D6:E7")
        try shown("Sum")
        try shown("480")
        try shown("Count")
        try shown("4")
        try choose(59)
        let held = try execute(1)
        let snapshot = try Data(contentsOf: file.url)
        try shown("Saving…")
        try capture("saving")
        try choose(31)
        try require(try cells() == before && command(61)?.enabled == false && command(59)?.enabled == false, "pending undo")
        try deliver(held)
        try require(try cells() == before && Data(contentsOf: file.url) == snapshot, "late success changed undo")
        try shown("Unsaved changes")
        try require(!frame.ax.contains { $0.label == "Save your edits" }, "redundant save prompt")
        try capture("undo")
        try choose(59)
        let right = try execute(2)
        let original = try Data(contentsOf: file.url)
        try require(original != snapshot, "second save kept the paste")
        try deliver(held)
        try shown("Saving…")
        try checkPending("Saving…", "save")
        try deliver(right)
        try checkFinished()
        try shown("Saved")
        try require(command(59)?.enabled == false, "clean book writable after receipt")
        try capture("saved")
        try click(16, 1)
        try choose(61)
        let heldRead = try execute(3)
        try checkPending("Reading…", "read")
        try deliver(heldRead)
        try checkFinished()
        try require(missing.isEmpty, "missing pending feedback " + missing.joined(separator: ", "))
        print("worksheet · Close and Quit during bound write and read, shown and hidden inspector")
        try verify(before, [44], "D6")

        // Deny creation of the host's temporary file in our own directory.
        try step(block)
        try choose(59)
        try require(chmod(scratch.path, 0o500) == 0, "chmod")
        defer { chmod(scratch.path, 0o700) }
        let failure = try execute(4)
        try require(chmod(scratch.path, 0o700) == 0, "restore permissions")
        try deliver(failure)
        try shown("Save failed · Retry")
        try require(try cells() == pasted && command(59)?.label == "Retry", "retry state")
        try capture("failed")
        try choose(59)
        try deliver(execute(5))
        try shown("Saved")
        try require(try Data(contentsOf: file.url) == snapshot, "retry did not restore the first snapshot")

        // Fresh session only after the write finished AND its success reached the app.
        try start()
        try verify(pasted, [44, 45, 52, 53], "D6:E7")
        try require(command(59)?.enabled == false, "clean file can be overwritten by starter")
        try capture("reopened")
        try Data([1, 0]).write(to: file.url, options: .atomic) // truncated v1
        try choose(61)
        let corrupt = try execute(1)
        try step(.insertText("987"))
        try deliver(corrupt)
        try shown("Invalid file")
        try shown("Editing")
        try require(frame.textInput?.text == "987", "read discarded draft")
        try capture("corrupt")
        try step(.key(.escape, Mods()))
        try require(try cells() == pasted, "read discarded cells")
        try start()
        try require(file.frame.binding == nil && command(59)?.enabled == false, "corrupt file writable at launch")
        try require(try Data(contentsOf: file.url) == Data([1, 0]), "invalid file overwritten")
        try fm.removeItem(at: file.url)
        let sentinel = scratch.appendingPathComponent("unrelated")
        try snapshot.write(to: sentinel)
        try fm.createSymbolicLink(at: file.url, withDestinationURL: sentinel)
        do { try start(); throw Failure("accepted symlink") }
        catch DocumentFailure.unsafe {}
        try require(try Data(contentsOf: sentinel) == snapshot, "symlink target changed")
        try fm.removeItem(at: file.url)

        // A = single D6 selection after undo. B = valid 2×2 snapshot.
        func loadA() throws {
            try original.write(to: file.url, options: .atomic)
            try start()
            try verify(before, [44], "D6")
        }
        func read(_ id: UInt32, expecting fault: DocumentFailure? = nil) throws {
            try choose(61)
            let event = try execute(id)
            if let fault {
                if fault == .io(ENOENT), case .reply(_, .observed(let o)) = event, o.bytes == nil { }
                else if case .reply(_, .failed(fault)) = event { }
                else { throw Failure("expected \(fault), got \(event)") }
            }
            try deliver(event)
        }
        func unverified(_ status: String) throws {
            try shown(status)
            try require(!frame.ax.contains { $0.label == "Saved" || $0.label == "All changes saved" }, "\(status) allowed close")
            try require(try cells() == before && command(59)?.enabled == false, "\(status) lost A or enabled Save")
            try shown("Reopen to check")
        }
        var edited = before
        edited[43] = "7"
        edited[115] = "1667"
        func protected(_ data: Data) throws {
            try require(try cells() == edited && command(31)?.enabled == true, "lost paste or undo")
            try require(command(59)?.enabled == false && command(61)?.label == "Recheck", "unseen data writable")
            try require(try Data(contentsOf: file.url) == data, "unseen data changed")
            try shown("Unsaved changes")
        }
        func saveEdit(_ id: UInt32) throws {
            try choose(59)
            try deliver(execute(id))
            try shown("Saved")
            try shown("Pasted D6")
            try require(try cells() == edited, "save changed paste")
            try read(id + 1)
            try verify(edited, [44], "D6")
        }

        try loadA()
        let foreign = Data("unrelated notes\n".utf8)
        try foreign.write(to: file.url, options: .atomic)
        try read(1)
        try unverified("Unsupported version · Try a newer app")
        try capture("unverified")
        try step(.paste("7"))
        try protected(foreign)
        try read(2)
        try protected(foreign)
        try original.write(to: file.url, options: .atomic)
        try read(3)
        try saveEdit(4)
        print("worksheet · invalid bytes protected, restored A rechecked and edits saved")

        try loadA()
        try snapshot.write(to: file.url, options: .atomic)
        try choose(61)
        let other = try execute(1)
        let stale = DocumentKey(session: file.frame.session, id: 1, target: .file(.reread, 2))
        try deliver(.reply(stale, .observed(.init(lease: 200, bytes: Array(snapshot)))))
        try shown("Reading…")
        try step(.paste("7"))
        try deliver(other)
        try shown("Reopen skipped")
        try protected(snapshot)
        try read(2)
        try protected(snapshot)
        try capture("skipped")
        try original.write(to: file.url, options: .atomic)
        try read(3)
        try saveEdit(4)
        print("worksheet · held B protected through recheck, edited A recovered")

        try loadA()
        try choose(61)
        let unchanged = try execute(1)
        try step(.paste("7"))
        try deliver(unchanged)
        try saveEdit(2)
        print("worksheet · held unchanged A allowed save")

        // With no intervening Reopen, compare again at the write, including Retry.
        try loadA()
        try snapshot.write(to: file.url, options: .atomic)
        try step(.paste("7"))
        for id: UInt32 in [1, 2] {
            try choose(id == 1 ? 59 : 61)
            try deliver(execute(id))
            try require(try cells() == edited && Data(contentsOf: file.url) == snapshot, "unguarded write")
            try shown("File changed · Use Save As")
            try require(command(59)?.enabled == false, "unguarded Retry")
        }
        try original.write(to: file.url, options: .atomic)
        try read(3)
        try saveEdit(4)
        print("worksheet · external change without Reopen blocked Save and Retry")

        try loadA()
        try require(chmod(file.url.path, 0) == 0, "deny read")
        try read(1, expecting: .io(EACCES))
        try require(chmod(file.url.path, 0o600) == 0, "restore read")
        try unverified("Read failed")
        try fm.removeItem(at: file.url)
        try read(2, expecting: .io(ENOENT))
        try unverified("Read failed")
        try fm.createSymbolicLink(at: file.url, withDestinationURL: sentinel)
        try read(3, expecting: .unsafe)
        try unverified("Read failed")
        try fm.removeItem(at: file.url)
        try snapshot.write(to: file.url, options: .atomic)
        try read(4)
        try verify(pasted, [44, 45, 52, 53], "D6:E7")
        try step(.paste("7"))
        try choose(59)
        try deliver(execute(5))
        try shown("Saved")
        var editedB = pasted
        editedB[43] = "7"
        editedB[115] = "1750"
        try read(6)
        try verify(editedB, [44], "D6")
        print("worksheet · denied, missing and refused reads blocked close until explicit reopen of B")
        let v1 = Data([1, 0, 0, 0, 0, 2, 1] + [UInt8](repeating: 0, count: 126))
        try v1.write(to: file.url, options: .atomic)
        try start()
        try require(try cells().prefix(3) == ["-1", "0", ""], "v1 signed, zero and blank")
        try click(16, 4)
        try step(.paste("0.1\t0.2\t=D1+E1\t-0.20\t=1+"))
        let migrated = try cells()
        try require(migrated.prefix(7) == ["-1", "0", "", "0.1", "0.2", "0.3", "-0.2"], "migration \(migrated.prefix(8))")
        try choose(59)
        try deliver(execute(1))
        try start()
        try require(try cells() == migrated, "v4 reload after migration")
        try click(16, 7)
        try require(frame.textInput?.text == "-0.20", "lost signed source after migration")
        try click(16, 8)
        try require(frame.textInput?.text == "=1+", "lost invalid formula")
        try click(16, 1)
        try step(.paste("1"))
        try choose(59)
        let earlier = try execute(1)
        try deliver(earlier)
        try step(.paste("2"))
        try choose(59)
        let later = try execute(2)
        try file.step([later, .input(.paste("3")), earlier])
        try shown("Unsaved changes")
        try require(try cells()[0] == "3" && command(59)?.enabled == true, "reversed duplicate saved an edit")
        try Data(repeating: 0, count: 524_289).write(to: file.url, options: .atomic)
        do { try start(); throw Failure("accepted overwrite after oversized read") }
        catch DocumentFailure.tooLarge {}
        print("worksheet · v1 signed, zero and blank migrated with decimals and formula, oversized read blocked")
        // A new core opens the bytes from the real confined file service.
        // This also checks the table and chart have no dependency on editor state.
        try v1.write(to: file.url, options: .atomic)
        try start()
        try click(16, 1)
        try step(.paste("Site\tValue\nWest\t=-A5\nEast\t=2*A5\nNorth\t0\n5\t"))
        try choose(46)
        try choose(47)
        func inspector(_ claim: UInt32, _ index: UInt32) throws {
            guard let ref = frame.ax.compactMap(\.control).first(where: {
                $0.claim == claim && $0.key % 256 == index
            }) else { throw Failure("missing inspector control ^\(claim)/\(index)") }
            try click(claim, ref.key)
        }
        try inspector(51, 4)
        try choose(48)
        try click(16, 10)
        try inspector(50, 3)
        try inspector(50, 5)
        try inspector(50, 15)
        try choose(59)
        try deliver(execute(1))
        let v4 = try Data(contentsOf: file.url)
        try require(v4.first == 4, "object file version")
        try start()
        try require(try cells()[9] == "-$5.00" && frame.textInput?.text == "=-A5", "source or style lost")
        try inspector(49, 2)
        try shown("Table   1 of 2")
        try inspector(49, 4)
        try shown("Dots")
        func west(_ amount: String) throws {
            let paired = "West, B2, -$" + amount + ".00, exact -" + amount
            guard let point = frame.ax.first(where: { $0.value == paired && $0.control == nil }) else {
                throw Failure("missing chart category " + paired)
            }
            try require(frame.ax.contains { $0.label == "-$" + amount + ".00" && $0.rect.x > point.rect.x &&
                abs($0.rect.y - point.rect.y) <= 1 && $0.rect.w > 0 }, "missing formatted chart result")
        }
        try west("5")
        try click(16, 33)
        try step(.paste("7"))
        try require(try cells()[9] == "-$7.00", "disk formula did not recalculate")
        try west("7")
        try shown("14")
        try choose(31)
        try west("5")
        try click(16, 10)
        try inspector(49, 1)
        for i: UInt32 in [3, 5, 15] {
            try require(frame.ax.contains { $0.control?.claim == 50 && ($0.control!.key % 256) == i &&
                $0.checked == true }, "lost style \(i) on disk")
        }
        print("worksheet · private v4 disk restart kept table, chart, style, formula and live dependency")
        let v3 = try Data(contentsOf: sheetPackage.appendingPathComponent("amounts.sheet"))
        try require(v3.first == 3, "expected live-book v3 fixture")
        for (data, value) in [(versionTwo(), "12"), (v3, "$123.45")] {
            try data.write(to: file.url, options: .atomic)
            try start()
            try require(try cells()[0] == value && Data(contentsOf: file.url) == data, "migration on open")
            try click(16, 1)
            try step(.paste("17"))
            try choose(59)
            try deliver(execute(1))
            try start()
            try require(try Data(contentsOf: file.url).first == 4 && cells()[0].contains("17"), "migration on save")
        }
        try file.creationRace()
        print("worksheet · v2 and live-book v3 migrated only on Save, destination race preserved draft")
        // Lose a successful disk callback entirely. Neither an old completion
        // nor a future id can retire the missing ticket or start a competing save.
        try v1.write(to: file.url, options: .atomic)
        try start()
        try step(.paste("4"))
        try choose(59)
        guard case let .reply(key, answer) = try execute(1) else { throw Failure("write receipt") }
        try file.step([.input(.paste("5")), .input(.clock(HostClock.now()))] +
            [key.id - 1, key.id + 1].map { .reply(.init(session: key.session, id: $0, target: key.target), answer) })
        try shown("Saving…")
        try require(try cells()[0] == "5" && command(59)?.enabled == false && command(61)?.enabled == false &&
                    !frame.ax.contains { $0.label == "Saved" || $0.label == "All changes saved" }, "lost callback reported saved")
        print("worksheet · reversed duplicate and lost disk callback kept edits live")
        print("worksheet replay PASS · held undo, stale success, retry, reopen 128 cells + D6:E7, invalid read")
    }
}
