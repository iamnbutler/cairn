import CairnFrame
import CairnHost
import Foundation
import Synchronization
import Testing

private let size = Size(w: 100, h: 100)

// Deliberately able to keep going after a bad frame. The next step would write a file.
// Only Engine can prevent that step, even if the input is already queued.
private final class FaultCore: AppCore {
    let reading = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let input = Inbox()
    private var reads = 0

    func start(size: Size, scalePercent: UInt32) {}
    func step(_ events: [Event]) { input.add(events) }
    func frame() throws -> Frame {
        reads += 1
        switch reads {
        case 1:
            return Frame(size: size, draws: [], effects: [.beep, .request(id: 0, .readFile(path: "held"))],
                         subs: [.start(id: 7, .every(ms: 60_000))], wake: HostClock.monoMs() + 60_000)
        case 2:
            reading.signal()
            #expect(resume.wait(timeout: .now() + 5) == .success)
            return try Frame(bytes: [])
        default:
            return Frame(size: size, draws: [], effects: [.request(id: 1, .writeFile(path: "next", data: [1]))])
        }
    }
}

@Suite struct EngineFailureTests {
    @Test func rejectedFrameStopsQueuedWrite() throws {
        let core = FaultCore()
        let held = DispatchSemaphore(value: 0)
        let reply = Mutex<(@Sendable (Reply) -> Void)?>(nil)
        let wrote = DispatchSemaphore(value: 0)
        let world = World(handlers: Handlers(table: [
            0: { _, answer in reply.withLock { $0 = answer }; held.signal() },
            1: { _, _ in wrote.signal() },
        ]), devices: .inert)
        let engine = Engine(size: size, scalePercent: 200, world: world, clock: false) { core }
        engine.start()
        defer { engine.stop() }
        try #require(engine.wait(through: 0)?.version == 1)
        try #require(held.wait(timeout: .now() + 3) == .success)
        let bad = engine.send([.pointerExit])
        try #require(core.reading.wait(timeout: .now() + 3) == .success)
        #expect(world.running == [7])
        #expect(world.unanswered == [0])
        let next = engine.send([.key(.tab, Mods())])
        core.resume.signal()
        #expect(engine.wait(through: bad) == nil)
        #expect(engine.wait(through: next) == nil)
        #expect(core.input.all == [.pointerExit])
        #expect(wrote.wait(timeout: .now() + 0.1) == .timedOut)
        #expect(engine.takeEffects().isEmpty)
        #expect(world.running.isEmpty)
        #expect(world.unanswered.isEmpty)
        reply.withLock { $0?(.bytes([])) }
        #expect(engine.lastSeq == next)
    }
}
