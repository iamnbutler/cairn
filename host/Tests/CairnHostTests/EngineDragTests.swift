import CairnFrame
import CairnHost
import Testing

@Suite struct EngineDragTests {
    let size = Size(w: 200, h: 100)
    let home = Event.pointerMove(Point(x: 12, y: 20))
    let away = Event.pointerMove(Point(x: 80, y: 30))
    let down = Event.pointerDown(Point(x: 12, y: 20), .primary, clicks: 1, Mods())
    let up = Event.pointerUp(Point(x: 12, y: 20), .primary, Mods())

    @Test func mixedWindowEvents() throws {
        let core = KeyLogCore() // its sole window has place 0
        let engine = Engine(size: size, scalePercent: 100, world: World(devices: .inert), clock: false) { core }
        let held: [Event] = [.surface(place: 0, down), .surface(place: 1, up),
                             .surface(place: 1, .windowFocus(false)), away, home, up]
        let other = Event.surface(place: 1, down)
        let seq = engine.send(held + [other, away, home])
        engine.start()
        defer { engine.stop() }
        #expect(engine.wait(through: seq)?.throughSeq == seq)
        #expect(core.events == held + [other, home])
    }

    @Test func crossBatchAndFocus() throws {
        let core = KeyLogCore()
        let engine = Engine(size: size, scalePercent: 100, world: World(devices: .inert), clock: false) { core }
        engine.start()
        defer { engine.stop() }
        let first = engine.send([down])
        #expect(engine.wait(through: first)?.throughSeq == first)
        let blur = Event.surface(place: 0, .windowFocus(false))
        let seq = engine.send([away, home, blur, away, home])
        #expect(engine.wait(through: seq)?.throughSeq == seq)
        #expect(core.batches == [[down], [away, home, blur, home]])
    }

    @Test func hoverBoundariesAtStartupAndRestart() throws {
        let core = KeyLogCore()
        let engine = Engine(size: size, scalePercent: 100, world: World(devices: .inert), clock: false) { core }
        let hover = Event.pointerHover(Point(x: 12, y: 20))
        let wrapped = Event.surface(place: 0, hover)
        let foreign = Event.surface(place: 1, hover)
        let press = Event.surface(place: 0, down)
        // Neither a following down nor a foreign hover can cost a drag sample.
        let before = [press, foreign, away, home, away, hover, down, away, home, wrapped]
        engine.send(before + [away, hover, down])
        _ = engine.restart(size: size, scalePercent: 100)
        let after = [down, away, wrapped, press, away, hover, down, away, home, up]
        let seq = engine.send([away, hover] + after)
        engine.start()
        defer { engine.stop() }
        #expect(engine.wait(through: seq)?.throughSeq == seq)
        #expect(core.batches == [before + [home, down], [home] + after])
    }

    @Test func hoverAfterPriorBatch() throws {
        let core = KeyLogCore()
        let engine = Engine(size: size, scalePercent: 100, world: World(devices: .inert), clock: false) { core }
        engine.start()
        defer { engine.stop() }
        let first = engine.send([down, away])
        #expect(engine.wait(through: first)?.throughSeq == first)
        let hover = Event.pointerHover(Point(x: 12, y: 20))
        let seq = engine.send([home, hover, away, hover, up])
        #expect(engine.wait(through: seq)?.throughSeq == seq)
        #expect(core.batches == [[down, away], [home, hover, home, up]])
    }

    @Test func restartForgetsPreviousButton() throws {
        let core = KeyLogCore()
        let engine = Engine(size: size, scalePercent: 100, world: World(devices: .inert), clock: false) { core }
        engine.send([down, away, home])
        _ = engine.restart(size: size, scalePercent: 100)
        let press = Event.surface(place: 0, down)
        let seq = engine.send([away, home, press, away, home, up])
        engine.start()
        defer { engine.stop() }
        #expect(engine.wait(through: seq)?.throughSeq == seq)
        #expect(core.batches == [[down, away, home], [home, press, away, home, up]])
    }
}
