import AppKit
import CairnFrame
@testable import CairnHost
import Testing

private final class WakeFault: AppCore {
    private var initial = true

    func start(size: Size, scalePercent: UInt32) {}
    func step(_ events: [Event]) {}
    func frame() throws -> Frame {
        guard initial else { return try Frame(bytes: []) }
        initial = false
        // A timer-only step fails with all accepted input (seq 0) already published.
        return Frame(size: Size(w: 200, h: 100), draws: [], wake: HostClock.monoMs())
    }
}

// Run the production line protocol over one private connection. Half-close after
// writing so session returns and closes its end. No listener or shared socket path.
private func exchange(_ server: DebugServer, _ commands: [String]) throws -> Data {
    var pair = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    let client = pair[0], peer = pair[1]
    defer { close(client) }
    DispatchQueue.global().async {
        defer { close(peer) }
        server.session(peer)
    }
    var limit = timeval(tv_sec: 3, tv_usec: 0)
    for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
        try #require(setsockopt(client, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout.size(ofValue: limit))) == 0)
    }
    let file = FileHandle(fileDescriptor: client, closeOnDealloc: false)
    try file.write(contentsOf: Data((commands.joined(separator: "\n") + "\n").utf8))
    try #require(shutdown(client, SHUT_WR) == 0)
    return try #require(try file.readToEnd())
}

@MainActor
@Suite(.serialized) struct DebugServerTests {
    private let insert = #"{"cmd":"text","op":"insert","text":"x"}"#
    private let wait = #"{"cmd":"wait","timeout":1}"#

    private func ask(_ server: DebugServer, _ commands: [String]) async throws -> [[String: Any]] {
        let data = try await Task.detached { try exchange(server, commands) }.value
        let replies = try data.split(separator: 10).map {
            try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        try #require(replies.count == commands.count)
        return replies
    }

    @Test(arguments: [true, false])
    func lastGoodFrameCannotAcknowledgeRejectedInput(fault: Bool) async throws {
        let log = KeyLogCore()
        let engine = Engine(size: Size(w: 200, h: 100), scalePercent: 200,
                            world: World(devices: .inert), clock: false) {
            if fault { return WakeFault() }
            return log
        }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 100))
        var quit = false
        let server = DebugServer(path: "") { quit = true }
        server.connect(view: view)
        try #require(view.pasteboard.name != .general)
        defer {
            view.shutDown()
            view.pasteboard.releaseGlobally()
        }
        engine.start()
        try #require(engine.wait(through: 0, timeout: 2) != nil)
        view.applyLatestFrame()

        if !fault {
            let healthy = try await ask(server, [insert, wait])
            #expect(healthy[0]["ok"] as? Bool == true)
            #expect(healthy[0]["seq"] as? Int == 1)
            #expect(healthy[1]["ok"] as? Bool == true)
            #expect(healthy[1]["version"] as? Int == 2)
            #expect(log.events == [.insertText("x", replacing: nil)])
            engine.stop()
        }
        try #require(engine.waitUntilStopped(timeout: 2))
        #expect(engine.failure == (fault ? .frame : nil))
        let seq = engine.lastSeq
        #expect(seq == (fault ? 0 : 1))
        let rejected = try await ask(server, [
            insert, wait, #"{"cmd":"wait","seq":\#(seq),"timeout":1}"#,
            #"{"cmd":"pointer","type":"exit"}"#, #"{"cmd":"key","key":"enter"}"#,
            #"{"cmd":"menu","name":"selectAll"}"#, #"{"cmd":"restart"}"#,
        ])
        for reply in rejected {
            #expect(reply["ok"] as? Bool == false)
            #expect(reply["error"] as? String == (fault ? "session failed: frame" : "session stopped"))
        }
        #expect(engine.lastSeq == seq)
        let last = try #require(engine.wait(through: seq, timeout: 0))
        // hello hops to main after the queued quit, so no sleep or real app exit is needed.
        let inspection = try await ask(server, [#"{"cmd":"frame"}"#, #"{"cmd":"quit"}"#, #"{"cmd":"hello"}"#])
        for reply in inspection { #expect(reply["ok"] as? Bool == true) }
        #expect(inspection[0]["version"] as? Int == last.version)
        #expect(inspection[0]["seq"] as? UInt64 == seq)
        #expect(quit)
    }
}
