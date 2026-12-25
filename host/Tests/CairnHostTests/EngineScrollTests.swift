import CairnFrame
import CairnHost
import Testing

@Suite struct EngineScrollTests {
    let left = Point(x: 99, y: 30)
    let right = Point(x: 100, y: 30)

    private func engine(_ log: KeyLogCore) -> Engine {
        Engine(size: Size(w: 200, h: 100), scalePercent: 200, clock: false) { log }
    }

    /// A test oracle over the events the core actually received. Two adjacent panes, range 0...500.
    private func offsets(_ log: KeyLogCore, from initial: [Int]) -> [Int] {
        var result = initial
        for case let .scroll(p, _, dy) in log.events {
            let pane = p.x < 100 ? 0 : 1
            result[pane] = min(500, max(0, result[pane] + Int(dy)))
        }
        return result
    }

    private func check(_ a: Event, _ b: Event, from initial: [Int], expected: [Int]) throws {
        let single = KeyLogCore()
        let sequential = engine(single)
        sequential.start()
        defer { sequential.stop() }
        for e in [a, b] {
            let seq = sequential.send([e])
            let frame = try #require(sequential.wait(through: seq))
            #expect(frame.throughSeq == seq)
        }
        #expect(single.batches == [[a], [b]])
        let reference = offsets(single, from: initial)
        #expect(reference == expected)

        // Queue separate sends before start so both must be in one drain, regardless of timing.
        let together = KeyLogCore()
        let queued = engine(together)
        let first = queued.send([a], time: 10)
        let last = queued.send([b], time: 11)
        #expect(first == 1 && last == 2 && queued.lastSeq == last)
        queued.start()
        defer { queued.stop() }
        for seq in [first, last] {
            let frame = try #require(queued.wait(through: seq))
            #expect(frame.throughSeq == last)
            #expect(frame.version == 2)  // initial publication, then one for the whole batch
            #expect(frame.inputTime == 10)
        }
        #expect(queued.wait(through: last + 1, timeout: 0) == nil)
        #expect(together.batches == [[a, b]])
        let actual = offsets(together, from: initial)
        #expect(actual == expected)
        #expect(actual == reference)
    }

    @Test func reversalAtLimit() throws {
        try check(.scroll(left, dx: 0, dy: 100), .scroll(left, dx: 0, dy: -100),
                  from: [500, 0], expected: [400, 0])
    }

    @Test func adjacentPanes() throws {
        try check(.scroll(left, dx: 1, dy: 40), .scroll(right, dx: 2, dy: 60),
                  from: [0, 0], expected: [40, 60])
    }

    @Test func scrollsAcrossRestart() throws {
        let log = KeyLogCore()
        let queued = engine(log)
        let a = Event.scroll(left, dx: 0, dy: 10)
        let b = Event.scroll(left, dx: 0, dy: 20)
        let first = queued.send([a])
        let restart = queued.restart(size: Size(w: 200, h: 100), scalePercent: 200)
        let last = queued.send([b])
        #expect([first, restart, last] == [1, 2, 3])
        queued.start()
        defer { queued.stop() }
        let frame = try #require(queued.wait(through: restart))
        #expect(frame.throughSeq == last)
        #expect(log.batches == [[a], [b]])
    }

    @Test func scrollsSeparateMovesAndSignals() throws {
        let log = KeyLogCore()
        let queued = engine(log)
        let a = Event.pointerMove(left), b = Event.pointerMove(right)
        let scroll = Event.scroll(left, dx: 10, dy: 0)
        let tick = Event.subEvent(id: 1, .tick)
        let key = Event.key(.tab, Mods())
        let events = [a, b, scroll, a, tick, tick, scroll, tick, key, scroll, scroll]
        let seq = queued.send(events)
        queued.start()
        defer { queued.stop() }
        let frame = try #require(queued.wait(through: seq))
        #expect(frame.throughSeq == UInt64(events.count))
        #expect(log.batches == [[b, scroll, a, tick, scroll, tick, key, scroll, scroll]])
    }
}
