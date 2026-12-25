import AppKit
import CairnFrame
import Testing
@testable import CairnHost

private final class CopyCore: AppCore, @unchecked Sendable {
    var events: [Event] = []
    var effects: [Effect] = []
    var result: String?
    var fail = false
    init(_ result: String?) { self.result = result }
    func start(size: Size, scalePercent: UInt32) {}
    func step(_ batch: [Event]) {
        events += batch
        effects = batch.compactMap { e in
            guard e == .copy || e == .cut, let result else { return nil }
            return .setClipboard(result)
        }
    }
    func frame() throws -> Frame {
        if fail && !events.isEmpty { throw SessionFailure.frame }
        return Frame(size: Size(w: 200, h: 90), draws: [], effects: effects)
    }
}

@MainActor @Suite(.serialized) struct ClipboardTests {
    private func make(_ core: CopyCore, _ board: NSPasteboard) -> HostView {
        let engine = Engine(size: Size(w: 200, h: 90), scalePercent: 100, clock: false) { core }
        let v = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 90))
        v.pasteboard = board
        return v
    }

    private func settle(_ views: HostView...) async throws {
        for _ in 0..<500 {
            for v in views { v.applyLatestFrame() }
            if views.allSatisfy({ $0.shown?.throughSeq == $0.engine.lastSeq }) { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Paste did not settle")
    }

    @Test func burst() async throws {
        let board = NSPasteboard.withUniqueName()
        let a = CopyCore("67"), b = CopyCore("42")
        let x = make(a, board), y = make(b, board)
        defer { x.shutDown(); y.shutDown(); board.releaseGlobally() }
        board.setString("9988", forType: .string)
        x.copy(nil)
        y.paste(nil)
        y.cut(nil)
        x.paste(nil)
        x.engine.send([.pointerExit, .paste("raw")])
        y.engine.start()
        x.engine.start()
        try await settle(x, y)
        #expect(b.events == [.paste("67"), .cut])
        #expect(a.events == [.copy, .paste("42"), .pointerExit, .paste("raw")])
        #expect(board.string(forType: .string) == "42")
        x.cut(nil)
        _ = x.engine.wait(through: x.engine.lastSeq)
        x.paste(nil)
        try await settle(x)
        #expect(a.events.last == .paste("67"))
        board.clearContents()
        board.setString("outside", forType: .string)
        x.paste(nil)
        try await settle(x)
        #expect(a.events.last == .paste("outside"))
    }

    @Test func interception() async throws {
        let board = NSPasteboard.withUniqueName(), other = NSPasteboard.withUniqueName()
        let a = CopyCore("hidden"), b = CopyCore(nil)
        let x = make(a, board), y = make(b, other)
        defer { x.shutDown(); y.shutDown(); board.releaseGlobally(); other.releaseGlobally() }
        board.setString("old", forType: .string)
        other.setString("other", forType: .string)
        x.effectHook = { _ in true }
        x.copy(nil)
        x.paste(nil)
        y.cut(nil)
        y.paste(nil)
        y.engine.start()
        try await settle(y)
        x.engine.start()
        try await settle(x)
        #expect(b.events == [.cut, .paste("other")])
        #expect(a.events == [.copy, .paste("old")])
        #expect(board.string(forType: .string) == "old")
    }
}

extension ClipboardTests {
    @Test func terminalPaths() async throws {
        for path in ["restart", "stop", "fault", "shutdown"] {
            let board = NSPasteboard.withUniqueName()
            let a = CopyCore("old session"), b = CopyCore(nil)
            let x = make(a, board), y = make(b, board)
            defer { x.shutDown(); y.shutDown(); board.releaseGlobally() }
            board.setString("untouched", forType: .string)
            x.copy(nil)
            y.paste(nil)
            y.engine.start()
            switch path {
            case "restart":
                x.paste(nil)
                let seq = x.engine.restart(size: Size(w: 200, h: 90), scalePercent: 100)
                x.engine.start()
                #expect(x.engine.wait(through: seq) != nil)
                x.applyLatestFrame()
                #expect(a.events == [.copy])
            case "stop": x.shutDown()
            case "fault":
                a.fail = true
                x.engine.start()
                #expect(x.engine.waitUntilStopped())
            default:
                x.engine.start()
                #expect(x.engine.wait(through: x.engine.lastSeq) != nil)
                x.shutDown()
            }
            try await settle(y)
            #expect(b.events == [.paste("untouched")])
            #expect(board.string(forType: .string) == "untouched")
        }
    }
}
