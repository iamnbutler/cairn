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
    private let failAt: Int
    private var owner: pthread_t?
    private(set) var reads = 0
    private(set) var closes = 0
    private(set) var wrongThread = false

    init(failAt: Int = 2) { self.failAt = failAt }

    func start(size: Size, scalePercent: UInt32) { owner = pthread_self() }
    func close() {
        if owner != pthread_self() { wrongThread = true }
        owner = nil
        closes += 1
    }

    func step(_ events: [Event]) { input.add(events) }
    func frame() throws -> Frame {
        reads += 1
        if reads == failAt {
            reading.signal()
            #expect(resume.wait(timeout: .now() + 5) == .success)
            return try Frame(bytes: [])
        }
        if reads == 1 {
            return Frame(size: size, draws: [], effects: [.beep, .request(id: 0, .readFile(path: "held"))],
                         subs: [.start(id: 7, .globalKey(code: 1, modifier: nil))], wake: HostClock.monoMs() + 60_000)
        }
        return Frame(size: size, draws: [], effects: [.request(id: 1, .writeFile(path: "next", data: [1]))])
    }
}

@Suite struct EngineFailureTests {
    @Test func rejectedFrameStopsQueuedWrite() throws {
        let core = FaultCore()
        let held = DispatchSemaphore(value: 0)
        let reply = Mutex<(@Sendable (Reply) -> Void)?>(nil)
        let wrote = DispatchSemaphore(value: 0)
        // Block reset inside subscription teardown. Waiters must already be free to return.
        let resetting = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        var devices = Devices.inert
        devices.keys = KeySource(trusted: { true }) { _ in
            return {
                resetting.signal()
                #expect(finish.wait(timeout: .now() + 5) == .success)
            }
        }
        let world = World(handlers: Handlers(table: [
            0: { _, answer in reply.withLock { $0 = answer }; held.signal() },
            1: { _, _ in wrote.signal() },
        ]), devices: devices)
        let engine = Engine(size: size, scalePercent: 200, world: world, clock: false) { core }
        let published = Mutex<[Int]>([])
        engine.onPublish = { p in published.withLock { $0.append(p.version) } }
        engine.start()
        defer { finish.signal(); engine.stop() }
        try #require(engine.wait(through: 0)?.version == 1)
        try #require(held.wait(timeout: .now() + 3) == .success)
        let bad = engine.send([.pointerExit])
        try #require(core.reading.wait(timeout: .now() + 3) == .success)
        #expect(world.running == [7])
        #expect(world.unanswered == [0])
        let next = engine.send([.key(.tab, Mods())])
        let waiters = DispatchGroup()
        let waiting = DispatchSemaphore(value: 0)
        let successes = Mutex<[UInt64]>([])
        for seq in [bad, next] {
            DispatchQueue.global().async(group: waiters) {
                waiting.signal()
                if engine.wait(through: seq, timeout: 10) != nil { successes.withLock { $0.append(seq) } }
            }
            try #require(waiting.wait(timeout: .now() + 3) == .success)
        }
        core.resume.signal()
        try #require(resetting.wait(timeout: .now() + 3) == .success)
        try #require(waiters.wait(timeout: .now() + 2) == .success)
        #expect(successes.withLock { $0.isEmpty })
        #expect(engine.failure == .frame)
        #expect(!engine.waitUntilStopped(timeout: 0))
        finish.signal()
        try #require(engine.waitUntilStopped())
        #expect(engine.latest?.throughSeq == 0)
        #expect(engine.wait(through: 0)?.version == 1)
        #expect(published.withLock { $0 } == [1])
        #expect(engine.takeEffects().isEmpty)
        #expect(world.running.isEmpty)
        #expect(world.unanswered.isEmpty)
        reply.withLock { $0?(.bytes([])) }

        engine.start()
        let rejected = engine.send([.pointerExit])
        let restart = engine.restart(size: size, scalePercent: 200)
        #expect(engine.lastSeq == next)
        #expect(rejected > next && restart > next)
        #expect(engine.wait(through: rejected) == nil)
        #expect(engine.wait(through: restart) == nil)
        #expect(core.input.all == [.pointerExit])
        #expect(core.reads == 2 && core.closes == 1 && !core.wrongThread)
        #expect(wrote.wait(timeout: .now() + 0.1) == .timedOut)
    }

    @Test func failedInitialFrameSkipsBootAndInput() throws {
        let core = FaultCore(failAt: 1)
        let engine = Engine(size: size, scalePercent: 200) { core }
        let seq = engine.send([.pointerExit])
        core.resume.signal()
        engine.start()
        defer { engine.stop() }
        try #require(engine.waitUntilStopped())
        #expect(engine.failure == .frame)
        #expect(engine.wait(through: 0) == nil)
        #expect(engine.wait(through: seq) == nil)
        #expect(engine.latest == nil && core.input.all.isEmpty)
        #expect(core.reads == 1 && core.closes == 1 && !core.wrongThread)
    }

    @Test func failedRestartSkipsFollowingBatch() throws {
        let core = FaultCore()
        let world = World(devices: .inert)
        world.holdRequests()
        let engine = Engine(size: size, scalePercent: 200, world: world, clock: false) { core }
        let restart = engine.restart(size: size, scalePercent: 200)
        let next = engine.send([.pointerExit])
        let later = engine.restart(size: size, scalePercent: 200)
        core.resume.signal()
        engine.start()
        defer { engine.stop() }
        try #require(engine.waitUntilStopped())
        #expect(engine.failure == .frame)
        #expect(engine.wait(through: restart) == nil)
        #expect(engine.wait(through: next) == nil)
        #expect(engine.wait(through: later) == nil)
        #expect(core.input.all.isEmpty)
        #expect(core.reads == 2 && core.closes == 2 && !core.wrongThread)
    }

    @Test func restartSeparatesInputsAndOldReplies() throws {
        let core = KeyLogCore()
        let engine = Engine(size: size, scalePercent: 200, clock: false) { core }
        let a = Event.pointerMove(Point(x: 1, y: 0))
        let b = Event.pointerMove(Point(x: 2, y: 0))
        engine.send([a])
        _ = engine.restart(size: size, scalePercent: 200)
        engine.send([b])
        // A reply can already be on its way under World's lock when restart is requested.
        engine.world.send?([.reply(id: 1, .done)])
        _ = engine.restart(size: size, scalePercent: 200)
        let seq = engine.send([a])
        engine.start()
        defer { engine.stop() }
        let p = try #require(engine.wait(through: seq))
        #expect(p.version == 3 && p.throughSeq == 5)
        #expect(core.batches == [[a], [b], [a]])
    }

    @Test func normalStopIsFinal() throws {
        let core = FaultCore()
        let world = World(devices: .inert)
        world.holdRequests()
        let engine = Engine(size: size, scalePercent: 200, world: world) { core }
        engine.onPublish = { [weak engine] _ in engine?.stop() }
        engine.start()
        try #require(engine.waitUntilStopped())
        engine.stop()
        #expect(engine.failure == nil)
        #expect(engine.wait(through: 0)?.version == 1)
        let seq = engine.send([.pointerExit])
        #expect(seq > 0 && engine.wait(through: seq) == nil)
        #expect(core.input.all.isEmpty)
        #expect(core.reads == 1 && core.closes == 1 && !core.wrongThread)
        #expect(world.running.isEmpty)
    }
}

private final class HeldClose: AppCore {
    let closing = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    func start(size: Size, scalePercent: UInt32) {}
    func step(_ events: [Event]) {}
    func frame() throws -> Frame { throw SessionFailure.frame }
    func close() {
        closing.signal()
        _ = release.wait(timeout: .now() + 5)
    }
}

extension EngineFailureTests {
    @Test func revokeBeforeOwnerCleanup() throws {
        let core = HeldClose()
        let engine = Engine(size: size, scalePercent: 100) { core }
        engine.start()
        defer { core.release.signal(); engine.stop() }
        try #require(core.closing.wait(timeout: .now() + 3) == .success)
        #expect(engine.failure == .frame)
        let seq = engine.send([.copy])
        #expect(seq > engine.lastSeq)
    }
}
