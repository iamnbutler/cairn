import AppKit
import CairnFrame
import Testing
@testable import CairnHost

@MainActor private func privateBoard() -> NSPasteboard {
    NSPasteboard(name: .init("cairn.test." + UUID().uuidString))
}

private final class CopyCore: AppCore, @unchecked Sendable {
    var events: [Event] = []
    var effects: [Effect] = []
    var result: String?
    var fail = false
    var guarded = false
    var cut: String?
    init(_ result: String?) { self.result = result }
    func start(size: Size, scalePercent: UInt32) {}
    func step(_ batch: [Event]) {
        events += batch
        effects = batch.compactMap { e in
            guard e == .copy || e == .cut, let result else { return nil }
            return .setClipboard(e == .cut ? cut ?? result : result)
        }
    }
    func frame() throws -> Frame {
        if fail && !events.isEmpty { throw SessionFailure.frame }
        var frame = Frame(size: Size(w: 200, h: 90), draws: [], effects: effects)
        if guarded { frame.closeDecision = .accept }
        return frame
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
        let board = privateBoard()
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
        let board = privateBoard(), other = privateBoard()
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
            let board = privateBoard()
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

extension ClipboardTests {
    @Test func producerLossAndBoardSwitch() async throws {
        let first = privateBoard(), second = privateBoard()
        let b = CopyCore(nil)
        let y = make(b, first)
        defer { y.shutDown(); first.releaseGlobally(); second.releaseGlobally() }
        first.setString("old", forType: .string)
        second.setString("other", forType: .string)
        var x: HostView? = make(CopyCore("secret"), first)
        x?.copy(nil)
        y.paste(nil)
        x = nil
        y.engine.start()
        try await settle(y)
        #expect(b.events == [.paste("old")])
        let v = make(CopyCore("secret"), first)
        defer { v.shutDown() }
        v.copy(nil)
        v.pasteboard = second
        v.engine.start()
        try await settle(v)
        #expect(second.string(forType: .string) == "other")
    }
}

extension ClipboardTests {
    @Test func separateNativeBoards() async throws {
        let first = privateBoard(), second = privateBoard()
        let core = CopyCore("Q")
        core.cut = "P"
        let v = make(core, first)
        defer { v.shutDown(); first.releaseGlobally(); second.releaseGlobally() }
        v.cut(nil)
        v.pasteboard = second
        v.copy(nil)
        v.engine.start()
        #expect(v.engine.wait(through: v.engine.lastSeq) != nil)
        v.applyLatestFrame()
        #expect(first.string(forType: .string) == "P")
        #expect(second.string(forType: .string) == "Q")
    }

    @Test func restartAdmitsFreshNativeInput() async throws {
        let board = privateBoard()
        let core = CopyCore("new")
        let v = make(core, board)
        defer { v.shutDown(); board.releaseGlobally() }
        v.copy(nil)
        v.paste(nil)
        _ = v.engine.restart(size: Size(w: 200, h: 90), scalePercent: 100)
        v.copy(nil)
        v.paste(nil)
        v.engine.send([.pointerExit])
        v.engine.start()
        try await settle(v)
        #expect(core.events == [.copy, .copy, .paste("new"), .pointerExit])
    }

    @Test func committedAndAbandonedProducers() async throws {
        for guarded in [false, true] {
            let board = privateBoard()
            board.setString("old", forType: .string)
            let a = CopyCore("stale"), b = CopyCore(nil)
            a.guarded = guarded
            var x: HostView? = make(a, board)
            let y = make(b, board)
            defer { y.shutDown(); board.releaseGlobally() }
            let engine = x!.engine
            engine.start()
            #expect(engine.wait(through: 0) != nil)
            x?.copy(nil)
            y.paste(nil)
            if guarded {
                #expect(!engine.shouldClose(.window))
                #expect(engine.waitUntilStopped())
                x?.shutDown()
            }
            x = nil
            y.engine.start()
            try await settle(y)
            #expect(b.events == [.paste("old")])
            #expect(engine.waitUntilStopped())
        }
    }
}

extension ClipboardTests {
    @Test func inputServiceCommands() async throws {
        for selector in [#selector(NSText.copy(_:)), #selector(NSText.cut(_:))] {
            for published in [false, true] {
                let board = privateBoard()
                let source = CopyCore("67"), destination = CopyCore(nil)
                let x = make(source, board), y = make(destination, board)
                defer { x.shutDown(); y.shutDown(); board.releaseGlobally() }
                board.setString("9988", forType: .string)
                x.doCommand(by: selector)
                if published {
                    x.engine.start()
                    #expect(x.engine.wait(through: x.engine.lastSeq) != nil)
                }
                y.paste(nil)
                y.engine.send([.insertText("8")])
                if !published { x.engine.start() }
                y.engine.start()
                try await settle(x, y)
                #expect(destination.events == [.paste("67"), .insertText("8")])
                #expect(board.string(forType: .string) == "67")
            }
        }
    }
}
