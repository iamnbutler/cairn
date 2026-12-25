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

    static func run(app: LeanApp, size: Size) -> Int32 {
        let status = Mutex<Int32>(1)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            defer { done.signal() }
            do {
                try replay(LeanCore(app), size)
                status.withLock { $0 = 0 }
            } catch {
                print("worksheet replay failed: \(error)")
            }
        }
        thread.stackSize = 64 << 20
        thread.start()
        done.wait()
        return status.withLock { $0 }
    }

    static func replay(_ core: LeanCore, _ size: Size) throws {
        let output = DemoFile.package.appendingPathComponent("build/save-check")
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = output.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let file = try DemoFile(in: scratch)
        try require((try? DemoFile(in: scratch)) == nil, "second writer admitted")
        let renderer = try Renderer()
        let world = file.world()
        let inbox = Mutex<[Event]>([])
        let ready = DispatchSemaphore(value: 0)
        world.send = { events in
            inbox.withLock { $0.append(contentsOf: events) }
            ready.signal()
        }
        var frame = Frame(size: size, draws: [])
        func step(_ events: Event...) throws {
            core.step(events)
            frame = try core.frame()
        }
        func control(_ claim: UInt32, _ key: UInt32 = 0) -> AxNode? {
            frame.ax.first { $0.control == ControlRef(claim: claim, key: key) }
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
            let values = (1...128).compactMap { control(2, UInt32($0))?.value }
            try require(values.count == 128, "expected all 128 cells")
            return values
        }
        func verify(_ expected: [String], _ selected: [UInt32], _ range: String) throws {
            try require(try cells() == expected, "reopened values differ")
            let keys = frame.ax.filter { $0.selected && $0.control?.claim == 2 }.compactMap { $0.control?.key }
            try require(keys == selected, "selection differs: \(keys)")
            try shown("Selected " + range) // includes anchor and focus in order
            try shown("Safe to close")
        }

        // Hold the callback after disk I/O. Nothing reaches Lean until step(reply).
        func execute(_ id: UInt32) throws -> Event {
            let requests = frame.effects.filter { if case .request = $0 { true } else { false } }
            guard requests.count == 1, case .request(id, let request) = requests[0] else {
                throw Failure("expected one request with id \(id)")
            }
            world.run(requests, [])
            try require(ready.wait(timeout: .now() + 10) == .success, "file callback timeout")
            let events = inbox.withLock { queue in defer { queue.removeAll() }; return queue }
            guard events.count == 1, case .reply(id, let reply) = events[0], world.unanswered.isEmpty else {
                throw Failure("unsettled or mismatched callback \(id)")
            }
            switch (request, reply) {
            case let (.writeFile(_, data), .done), let (.readFile(_), .bytes(data)):
                try require(try Data(contentsOf: file.url) == Data(data), "disk bytes differ for \(id)")
                print("worksheet \(id) · \(request.kindCode == 1 ? "wrote" : "read") \(data.count) bytes")
            case (_, .failed(let fault, _)): print("worksheet \(id) · \(fault)")
            default: throw Failure("unexpected file response")
            }
            return events[0]
        }
        func start() throws {
            try require(world.unanswered.isEmpty && inbox.withLock { $0.isEmpty }, "restart with outstanding work")
            world.reset()
            core.start(size: size, scalePercent: 200)
            try step(.clock(HostClock.now()))
            try require(control(7) == nil, "save available before first read")
            try step(execute(0))
        }

        try start()
        try shown("New worksheet")
        try step(.insertText("360"), .key(.enter, Mods()))
        try click(2, 44)
        let before = try cells()
        try require(before[17] == "360" && before[43] == "93", "unexpected pre-paste values")
        var pasted = before
        for (key, value) in [(44, "145"), (45, "69"), (52, "188"), (53, "78")] { pasted[key - 1] = value }
        let block = Event.paste("145\t69\r\n188\t78\r\n")
        try step(block)
        try require(try cells() == pasted, "2×2 paste differs")
        try click(7)
        let held = try execute(1)
        let snapshot = try Data(contentsOf: file.url)
        try shown("Saving…")
        try capture("saving")
        try click(4)
        try require(try cells() == before && control(8) == nil && control(7) == nil, "pending undo")
        try step(held)
        try require(try cells() == before && Data(contentsOf: file.url) == snapshot, "late success changed undo")
        try shown("Unsaved changes")
        try shown("Dirty · Keep open")
        try capture("undo")
        try click(7)
        let right = try execute(2)
        try require(try Data(contentsOf: file.url) != snapshot, "second save kept the paste")
        try step(held)
        try shown("Saving…")
        try step(right)
        try shown("Saved")
        try shown("Safe to close")
        try capture("saved")
        try click(2, 1)
        try click(8)
        try step(execute(3))
        try verify(before, [44], "D6")

        // Deny creation of the host's temporary file in our own directory.
        try step(block)
        try click(7)
        try require(chmod(scratch.path, 0o500) == 0, "chmod")
        defer { chmod(scratch.path, 0o700) }
        let failure = try execute(4)
        try require(chmod(scratch.path, 0o700) == 0, "restore permissions")
        try step(failure)
        try shown("Save failed · Retry")
        try require(try cells() == pasted && control(7)?.label == "Retry", "retry state")
        try capture("failed")
        try click(7)
        try step(execute(5))
        try shown("Safe to close")
        try require(try Data(contentsOf: file.url) == snapshot, "retry did not restore the first snapshot")

        // Fresh session only after the write finished AND its success reached the app.
        try start()
        try verify(pasted, [44, 45, 52, 53], "D6:E7")
        try require(control(7) == nil, "clean file can be overwritten by starter")
        try capture("reopened")
        try Data([1, 0]).write(to: file.url, options: .atomic) // truncated v1
        try click(8)
        let corrupt = try execute(1)
        try step(.insertText("987"))
        try step(corrupt)
        try shown("Invalid file")
        try shown("Draft · Keep open")
        try require(try cells() == pasted && frame.textInput?.text == "987", "read discarded draft or cells")
        try capture("corrupt")
        try start()
        try shown("Invalid file")
        try require(control(7) == nil, "corrupt file writable at launch")
        try require(try Data(contentsOf: file.url) == Data([1, 0]), "invalid file overwritten")
        try fm.removeItem(at: file.url)
        let sentinel = scratch.appendingPathComponent("unrelated")
        try snapshot.write(to: sentinel)
        try fm.createSymbolicLink(at: file.url, withDestinationURL: sentinel)
        try start()
        try shown("Read failed")
        try require(control(7) == nil, "symlink writable at launch")
        try require(try Data(contentsOf: sentinel) == snapshot, "symlink target changed")
        print("worksheet replay PASS · held undo, stale success, retry, reopen 128 cells + D6:E7, invalid read")
    }
}
