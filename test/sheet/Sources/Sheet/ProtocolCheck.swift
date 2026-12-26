import CairnFrame
@_spi(Testing) import CairnHost
import Foundation
import Synchronization

/// Only on the check's worker thread. Main keeps draining the real adapter's FIFO.
private func delivered<T: Sendable>(_ enqueue: (@escaping @MainActor @Sendable (T) -> Void) -> Void) throws -> T {
    let value = Mutex<T?>(nil)
    let ready = DispatchSemaphore(value: 0)
    enqueue { result in
        value.withLock { $0 = result }
        ready.signal()
    }
    guard ready.wait(timeout: .now() + 10) == .success, let result = value.withLock({ $0 }) else {
        throw SaveCheck.Failure("file adapter timeout")
    }
    return result
}

/// Reorder and hold the receipt, never the bytes or token used by the actual service.
final class DiskReplay {
    let url: URL
    let app: LeanApp
    let size: Size
    private let files = DocumentFiles()
    private var serial: UInt64 = 0
    private var session: DocumentSession?
    private var operation = 0
    private(set) var frame: DocumentFrame!

    init(_ app: LeanApp, _ size: Size, _ dir: URL) {
        self.app = app
        self.size = size
        url = dir.appendingPathComponent("Budget.sheet")
    }

    func end() throws {
        guard serial > 0 else { return }
        session?.close()
        session = nil
        let id = serial
        let _: Bool = try delivered { done in files.end(id) { done(true) } }
    }

    func start(new: Bool = false) throws {
        try end()
        serial += 1
        operation = 0
        let limits = workbookLimits()
        let result = try delivered { files.begin(serial, source: new ? .new("Untitled") : .open(url),
                                                   limits: limits, then: $0) }
        let seed = try result.get()
        let core = DocumentSession(app: app, id: serial, limits: limits)
        session = core
        frame = try core.start(size: size, scalePercent: 200, bootstrap: seed, clock: HostClock.now())
        if !new {
            try SaveCheck.require(frame.binding == nil && frame.requests.count == 1, "published before acceptance")
            let other = serial + 10000
            let denied = try delivered { files.begin(other, source: .open(url), limits: limits, then: $0) }
            try SaveCheck.require(denied == .failure(.owned(serial)), "second owner admitted")
            try finish()
        }
    }

    private func perform(_ request: DocumentRequest, to target: URL? = nil) throws -> DocumentEvent {
        let receipt = try delivered { files.run(request, destination: target, then: $0) }
        return request.reply(receipt.outcome)
    }

    private func finish() throws {
        while let r = frame.requests.first {
            try SaveCheck.require(frame.requests.count == 1 && frame.refusals.isEmpty, "unexpected requests")
            switch r.command {
            case .destination(nil, nil, "Untitled.sheet"):
                frame = try session!.step([perform(r, to: url)])
            case .accept, .promote, .release, .releaseUnsupported, .releaseOversize:
                frame = try session!.step([perform(r)])
            default: return
            }
        }
    }

    func step(_ events: [DocumentEvent]) throws {
        frame = try session!.step(events)
        if events.contains(where: { if case .reply(_, .observed) = $0 { true } else { false } }),
           let r = frame.requests.first, case .recheck = r.command {
            frame = try session!.step([perform(r)])
        }
        try finish()
    }

    func execute(_ ordinal: UInt32) throws -> DocumentEvent {
        operation += 1
        guard ordinal == operation, frame.requests.count == 1, let r = frame.requests.first else {
            throw SaveCheck.Failure("expected file operation \(ordinal)")
        }
        let result = try perform(r)
        switch (r.command, result) {
        case let (.write(_, bytes), .reply(_, .advanced)):
            try SaveCheck.require(try Data(contentsOf: url) == Data(bytes), "write bytes differ")
        case let (.reread, .reply(_, .observed(o))):
            try SaveCheck.require((try? Data(contentsOf: url)) == o.bytes.map { Data($0) }, "read bytes differ")
        case (.recheck, .reply(_, .advanced)), (_, .reply(_, .failed)): break
        default: throw SaveCheck.Failure("unexpected operation")
        }
        return result
    }
}

extension DiskReplay {
    /// Plant a file after staging saw absence. Hold the write and keep both the
    /// old binding and a new draft live while the service resolves the race.
    func creationRace() throws {
        let other = url.deletingLastPathComponent().appendingPathComponent("Racer.sheet")
        let original = try Data(contentsOf: url)
        let binding = frame.binding
        let core = session!
        func next() throws -> DocumentRequest {
            guard let request = frame.requests.first, frame.requests.count == 1 else {
                throw SaveCheck.Failure("missing request in creation race")
            }
            return request
        }
        frame = try core.step([.input(.menuSelect(place: 9, .init(claim: 60)))])
        frame = try core.step([perform(next(), to: other)])
        guard case .accept = try next().command else { throw SaveCheck.Failure("stage did not see absence") }
        frame = try core.step([perform(next())])
        let request = try next()
        guard case .write = request.command else { throw SaveCheck.Failure("no frozen write") }
        let foreign = Data("Other writer".utf8)
        try foreign.write(to: other, options: .withoutOverwriting)
        frame = try core.step([.input(.insertText("=2"))])
        let draft = frame.frame.textInput
        let reply = try perform(request)
        guard case .reply(_, .failed(.changed)) = reply else { throw SaveCheck.Failure("race result \(reply)") }
        frame = try core.step([reply])
        guard case .release = try next().command else { throw SaveCheck.Failure("stage leak") }
        try finish()
        try SaveCheck.require(try Data(contentsOf: url) == original && Data(contentsOf: other) == foreign &&
            frame.binding == binding && frame.edited && frame.frame.textInput == draft && draft?.text == "=2",
            "creation race overwrote bytes, binding or draft")
    }
}

extension SaveCheck {
    /// A hand-built v2 page, independent of the production encoder.
    static func versionTwo() -> Data {
        func word(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        func string(_ s: String) -> [UInt8] { word(s.utf8.count) + s.utf8 }
        var page = [1,1,2,1].flatMap(word)
        page += string("Sheet 1") + word(0) + string("12")
        page += Array(repeating: 0, count: 5 + 127*9 + 8*4 + 4)
        var a = 1, b = 0
        for byte in page { a = (a + Int(byte)) % 65521; b = (a + b) % 65521 }
        return Data([2] + word(a + 65536 * b) + page)
    }

    static func projection(_ app: LeanApp, _ size: Size) throws {
        let events: [[Event]] = [[.paste("12\t=2*A1")], [.copy], [.insertText("=1")], [.key(.escape, Mods())],
                                  [.menuSelect(place: 9, .init(claim: 60))]]
        let replay = ReplayCore(app)
        replay.start(size: size, scalePercent: 200)
        var expected = [try replay.frame()]
        for batch in events { replay.step(batch); expected.append(try replay.frame()) }
        replay.close()
        let core = DocumentSession(app: app, id: 11, limits: workbookLimits())
        defer { core.close() }
        var output = try core.start(size: size, scalePercent: 200, bootstrap: .new("Untitled"), clock: HostClock.now())
        try require(output.frame == expected[0], "projection boot")
        for (idx, batch) in events.enumerated() {
            output = try core.step(batch.map(DocumentEvent.input))
            try require(output.frame == expected[idx + 1], "projection frame \(idx)")
        }
        try require(output.requests.count == 1, "missing typed picker")
        print("worksheet · linked capture projection and direct document frames identical")
    }

    static func aggregate(_ app: LeanApp, _ size: Size) throws {
        let core = DocumentSession(app: app, id: 12, limits: workbookLimits())
        defer { core.close() }
        _ = try core.start(size: size, scalePercent: 200, bootstrap: .new("Untitled"), clock: HostClock.now())
        let field = "\"=" + String(repeating: "\"\"", count: 511) + "\""
        let row = Array(repeating: field, count: 8).joined(separator: "\t") + "\n"
        let page = String(repeating: row, count: 16)
        let bare = DocumentEvent.input(.copy)
        let wrapped = DocumentEvent.input(.surface(place: 1, .cut))
        _ = try core.step([.input(.paste(page))])
        for burst in [[wrapped,bare], [.input(.cut),.input(.surface(place: 1,.copy))],
                      Array(repeating: bare, count: 4096), Array(repeating: wrapped, count: 4096)] {
            do {
                _ = try encodeDocumentEvents(session: core.id, events: burst, limits: core.limits)
                throw Failure("admitted multiple writers")
            } catch DocumentCodecError.envelope {}
        }
        let batch = (0..<64).map { i in
            DocumentEvent.input(.menuSelect(place: 9, .init(claim: i % 2 == 0 ? 57 : 58)))
        }
        let copied = try core.step(batch + [bare])
        try require(page.utf8.count > 65536 && copied.frame.effects == [.setClipboard(page)] &&
            copied.requests.map(\.key.id) == (1...64).map(UInt64.init), "large Copy or request order")
        let cut = try core.step([wrapped])
        try require(cut.frame.effects == [.setClipboard(page)] && cut.requests.isEmpty, "retry Cut")
        let number = String(repeating: "9", count: 1024)
        let large = try core.step([.input(.paste(number + "\t1"))])
        guard let amount = large.frame.ax.first(where: { $0.control?.claim == 55 && $0.control!.key % 256 == 0 }) else {
            throw Failure("missing full selection amount")
        }
        let r = amount.rect
        let p = Point(x: r.x + r.w / 2, y: r.y + r.h / 2)
        _ = try core.step([.input(.pointerMove(p)), .input(.pointerDown(p, .primary, clicks: 1, Mods())),
                                   .input(.pointerUp(p, .primary, Mods()))])
        let exact = try core.step([bare])
        try require(exact.frame.effects == [.setClipboard("1" + String(repeating: "0", count: 1024))],
                    "exact Copy clipped to cell bound")
        print("worksheet · refused 4096 writers before step, retried quoted \(page.utf8.count) bytes and 1025 digits")
    }
}
