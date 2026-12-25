import CLean
import CairnFrame
import CairnHost

private struct BadEvents: BoundaryCodec {
    func encode(_ events: [Event]) -> [UInt8] { [0] }
    func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame { try Frame(decoding: bytes) }
}

// Use the fixture process so these tests share the real app module and C runtime.
@MainActor
func checkEngineSessions(_ fixture: LeanApp, size: Size) {
    func check(_ app: LeanApp, expecting failure: SessionFailure?, run: (Engine) -> Void) {
        // Keep the wrapper on main past termination, even when Engine stops normally.
        let retained = LeanCore(app)
        let engine = Engine(size: size, scalePercent: 200, clock: false) { retained }
        run(engine)
        guard engine.waitUntilStopped(), engine.failure == failure else {
            fail("expected \(String(describing: failure)), got \(String(describing: engine.failure)) or timeout")
        }
        // close() clears the handle and any sticky error. This must never enter Lean.
        do {
            _ = try retained.frame()
            fail("Engine left a live session")
        } catch CodecError.noState {
        } catch {
            fail("Engine did not close the retained core: \(error)")
        }
    }

    check(fixture, expecting: nil) { engine in
        engine.start()
        guard engine.wait(through: 0) != nil else { fail("missing initial frame") }
        let resized = Size(w: size.w + 10, h: size.h)
        let seq = engine.restart(size: resized, scalePercent: 200)
        guard engine.wait(through: seq)?.frame.size == resized else { fail("restart failed") }
        engine.stop()
    }

    var wrong = fixture
    wrong.module = initialize_cairn_Cairn_Abi
    check(wrong, expecting: .open(CAIRN_WRONG_MODULE)) { engine in
        engine.start()
        guard engine.wait(through: 0) == nil else { fail("published after failed open") }
    }

    var invalid = fixture
    invalid.codec = BadEvents()
    check(invalid, expecting: .step(CAIRN_BAD_EVENTS)) { engine in
        // The step and restart share a drain. A new start must never erase a failed step.
        let seq = engine.send([.pointerExit])
        _ = engine.restart(size: size, scalePercent: 200)
        engine.start()
        guard engine.wait(through: seq) == nil, engine.latest?.version == 1 else {
            fail("published across failed step")
        }
    }

    var broken = fixture
    broken.frame = { state in
        LeanRuntime.withBytes(cairn_app_frame(state)) { raw in
            var bytes = Array(raw)
            bytes[16] = 255  // valid header, unknown first surface kind
            return LeanRuntime.bytes(bytes)
        }
    }
    check(broken, expecting: .frame) { engine in
        engine.start()
        guard engine.wait(through: 0) == nil else { fail("published rejected frame") }
    }
    print("selftest: PASS (Engine restart, retained LeanCore, failed open, step and frame)")
}
