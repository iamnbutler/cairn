// One isolated child per scenario. The parent checks the file again after exit.
import AppKit
import CairnFrame
import CLean
@testable import CairnHost

func check(_ ok: Bool, _ reason: String) {
    if !ok {
        FileHandle.standardError.write(Data("close-test: \(reason)\n".utf8))
        exit(2)
    }
}

func waitFor(_ gate: DispatchSemaphore) {
    check(gate.wait(timeout: .now() + 5) == .success, "gate timeout")
}

func disk() -> String { (try? String(contentsOfFile: "probe.txt", encoding: .utf8)) ?? "missing" }
func menu(_ id: UInt32) -> Event { .menuSelect(place: 70, .init(claim: id)) }
func info(_ frame: Frame) -> String { frame.surfaces[0].status.menu[0].label }

// A barrier inside the real C session read, after decoding but before publication.
// Only the Lean thread touches reads. The semaphore pair controls that single step.
final class Probe: BoundaryCodec, @unchecked Sendable {
    let mode: String
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let replied = DispatchSemaphore(value: 0)
    let paused = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    private var reads = 0

    init(_ mode: String) { self.mode = mode }
    var size: Size { Size(w: mode == "tray" ? 1 : mode == "windowless" ? 0 : 220, h: 120) }

    func encode(_ events: [Event]) -> [UInt8] { encodeEvents(events) }
    func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame {
        let f = try Frame(decoding: bytes)
        reads += 1
        if ["batch", "appear"].contains(mode), f.effects.contains(.quit) {
            check(f.closeDecision == .decline && info(f).hasPrefix("B "), "early verdict on quit frame")
        }
        if (mode == "unknown" && reads == 1) ||
            (mode == "startup" && reads == 2) ||
            (mode == "timer" && reads == 4) ||
            (["queue", "restart", "stop", "fault"].contains(mode) && reads == 3) {
            paused.signal()
            waitFor(resume)
            if mode == "fault" { throw SessionFailure.frame }
        }
        return f
    }

    func core() -> LeanCore {
        LeanCore(LeanApp(module: runtime_initialize_cairn_Cairn_DocumentSave_CloseTest,
                         initialize: { cairn_app_init($0, $1, $2) }, step: { cairn_app_step($0, $1) },
                         frame: { cairn_app_frame($0) }, codec: self))
    }

    func world() -> World {
        let write: RequestHandler = { [self] request, reply in
            guard case .writeFile("probe.txt", _) = request else { exit(3) }
            entered.signal()
            waitFor(release)
            if mode == "failure" { reply(.failed(.denied, "test refusal")) }
            else { Handlers.standard.table[1]!(request, reply) }
            replied.signal()
        }
        return World(handlers: Handlers(table: [1: write]), devices: .inert)
    }

    func finishWrite() { release.signal(); waitFor(replied) }
}

@MainActor
func exercise(_ test: Probe) {
    let world = test.world()
    let engine = Engine(size: test.size, scalePercent: 100, world: world) { test.core() }
    let deliver = world.send!
    if test.mode == "batch" {
        // The real success, a conditional quit while clean, then an edit in the same batch.
        world.send = { deliver($0 + [menu(5), menu(4)]) }
    }
    engine.recordQuit = test.mode == "detached"
    var completions: [Engine.CloseOrigin] = []
    engine.onClose = { completions.append($0) }
    func current() -> Frame {
        guard let p = engine.wait(through: engine.lastSeq) else { exit(4) }
        return p.frame
    }
    @discardableResult func send(_ ids: UInt32...) -> Frame {
        engine.send(ids.map(menu))
        return current()
    }
    func expect(_ label: String, _ decision: CloseDecision) {
        let f = current()
        check(info(f) == label && f.closeDecision == decision, "expected \(label) \(decision), got \(info(f)) \(String(describing: f.closeDecision))")
        check(engine.acceptsInput && !engine.takeEffects().contains(.quit), "premature close or pooled quit")
    }
    func attempt() { check(!engine.shouldClose(.application), "native bypass") }
    func seal() {
        check(engine.waitUntilStopped() && engine.failure == nil, "expected commit")
        let n = engine.lastSeq
        check(engine.latest?.throughSeq == n && engine.latest?.frame.closeDecision == .accept, "stale commit")
        check(engine.send([menu(4)]) == n + 1 && engine.restart(size: test.size, scalePercent: 100) == n + 1,
              "input or restart after commit")
        deliver([menu(1)])
        attempt()
        check(engine.lastSeq == n && !engine.acceptsInput, "unsealed after commit")
    }

    if test.mode == "missing" { engine.holdClock(); world.holdRequests() }
    engine.start()
    if test.mode == "unknown" {
        waitFor(test.paused)
        attempt()
        test.resume.signal()
    }
    _ = current()
    var shouldCommit = false
    switch test.mode {
    case "unknown":
        expect("base 0/0", .accept)
    case "missing":
        send(1, 2, 3)
        expect("A 0/1", .wait)
        check(world.unanswered.isEmpty, "held request reached writer")
        attempt()
        send(3)
        expect("A 0/1", .wait)
    case "startup":
        waitFor(test.paused)  // clean initial frame, boot in progress
        attempt()
        engine.send([menu(1)])
        test.resume.signal()
        expect("A 0/1", .decline)
    case "timer":
        let clean = send(6)
        let n = engine.lastSeq
        waitFor(test.paused)  // B already decoded, seq and visible frame still clean
        check(clean.closeDecision == .accept && engine.latest?.frame == clean && n == engine.lastSeq, "timer setup")
        attempt()
        test.resume.signal()
        expect("B 0/1", .decline)
    case "queue", "restart", "stop", "fault":
        attempt()
        waitFor(test.paused)  // clean answer for this attempt
        switch test.mode {
        case "queue": engine.send([menu(4)])
        case "restart": _ = engine.restart(size: test.size, scalePercent: 100)
        case "stop": engine.stop()
        default: break
        }
        test.resume.signal()
        if test.mode == "queue" { expect("B 0/1", .decline) }
        if test.mode == "restart" { expect("base 0/0", .accept) }
    case "appear":
        send(7)
        check(engine.lastSeq == 2, "missing appearance quit")
        expect("B 0/1", .decline)
    case "detached":
        send(3)
        check(engine.takeEffects() == [.quit] && engine.lastSeq == 1, "driver must see quit")
    case "batch":
        send(1, 2)
        waitFor(test.entered)
        test.finishWrite()
        _ = current()
        check(engine.lastSeq == 6, "missing same-batch quit")
        expect("B 1/2", .decline)
    default:
        send(1, 2, 3, 3)
        waitFor(test.entered)
        let n = engine.lastSeq
        attempt()
        check(!engine.shouldClose(.window) && engine.lastSeq == n && n == 5, "duplicate attempt")
        check(disk() == "base" && world.unanswered == [10], "write escaped gate")
        expect("A 0/1", .wait)
        switch test.mode {
        case "late":
            send(4, 3, 2)
            engine.send([.reply(id: 10, .bytes([])), .reply(id: 11, .done)])
            expect("B 0/2", .wait)
            test.finishWrite()
            expect("B 1/2", .decline)
            check(disk() == "A", "late A not written")
            send(2)
            waitFor(test.entered)
            engine.send([.reply(id: 10, .done)])
            expect("B 1/2", .wait)
            test.finishWrite()
            expect("B 2/2", .accept)  // clean alone cannot revive the decline
            attempt()
            shouldCommit = true
        case "failure":
            test.finishWrite()
            expect("A 0/1", .decline)
            attempt()
            expect("A 0/1", .decline)
        case "reset":
            let r = engine.restart(size: test.size, scalePercent: 100)
            expect("base 0/0", .accept)
            test.finishWrite()
            check(engine.lastSeq == r, "old reply crossed restart")
        case "live":
            test.finishWrite()
            shouldCommit = true
        default: exit(5)
        }
    }
    if shouldCommit { seal() }
    else if test.mode != "fault" { engine.stop() }
    check(engine.waitUntilStopped(), "owner did not finish")
    check(engine.failure == (test.mode == "fault" ? .frame : nil), "unexpected failure")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(completions == (shouldCommit ? [.application] : []), "wrong completion count or origin")
    check(test.entered.wait(timeout: .now()) == .timedOut, "extra write")
    print("checked \(test.mode), completions \(completions.count), disk \(disk())")
}

// Only the presentation calls in this child are suppressed. AppKit still runs
// the real app and window delegates, menu dispatch, performClose and termination.
@MainActor
func offscreen() {
    func replace(_ c: AnyClass, _ s: Selector, _ block: Any) {
        method_setImplementation(class_getInstanceMethod(c, s)!, imp_implementationWithBlock(block))
    }
    let noop: @convention(block) (UnsafeRawPointer) -> Void = { _ in }
    replace(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), noop)
    replace(NSWindow.self, #selector(NSWindow.orderFrontRegardless), noop)
    replace(NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void), noop)
    let policy: @convention(block) (AnyObject, Int) -> Bool = { _, _ in true }
    replace(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:)), policy)
    let autosave: @convention(block) (AnyObject, NSString) -> Bool = { _, _ in false }
    replace(NSWindow.self, #selector(NSWindow.setFrameAutosaveName(_:)), autosave)
}

@MainActor
func native(_ test: Probe) -> Never {
    offscreen()
    let tray = test.mode == "tray"
    NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                            object: nil, queue: nil) { _ in DispatchQueue.main.async {
        guard let d = NSApp.delegate as? CairnApp.Delegate, d.view?.shown != nil else { exit(6) }
        let engine = d.view.engine
        check(d.window?.isVisible != true && d.hasWindow == (test.size.w > 1), "window setup")
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                object: nil, queue: nil) { _ in MainActor.assumeIsolated {
            check(engine.failure == nil, "fault fallback")
            if tray {
                check(engine.latest?.frame.closeDecision == nil && engine.acceptsInput, "legacy tray sealed")
            } else {
                check(!engine.acceptsInput && engine.latest?.frame.closeDecision == .accept, "quit without commit")
                check(disk() == "A" && info(engine.latest!.frame) == "A 1/1", "quit before save")
                if test.mode == "window" { check(d.view.isShutDown, "missed window teardown") }
            }
            print("checked \(test.mode), willTerminate, disk \(disk())")
        } }
        if tray { engine.send([menu(3)]); return }
        let live = test.mode == "effect"
        let sent = engine.send(live ? [menu(1), menu(2), menu(3), menu(3)] : [menu(1), menu(2)])
        waitFor(test.entered)
        for _ in 0..<(live ? 0 : 2) {
            switch test.mode {
            case "cmdq":
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                         timestamp: 0, windowNumber: 0, context: nil, characters: "q",
                                         charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
                check(NSApp.mainMenu!.performKeyEquivalent(with: e), "Quit key unhandled")
            case "window": d.window!.performClose(nil)
            default: NSApp.terminate(nil)
            }
        }
        check(engine.lastSeq == sent + 1 && engine.wait(through: sent + 1)?.frame.closeDecision == .wait,
              "native attempts not coalesced")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            check(disk() == "base" && engine.acceptsInput && !d.view.isShutDown, "teardown while blocked")
            test.release.signal()
        }
    } }
    CairnApp.main(.init(title: "CairnCloseTest", size: test.size, makeWorld: { _ in test.world() }) {
        test.core()
    })
}

let test = Probe(CommandLine.arguments[1])
check(disk() == "base", "initial file")
if ["window", "cmdq", "windowless", "effect", "tray"].contains(test.mode) { native(test) }
exercise(test)
