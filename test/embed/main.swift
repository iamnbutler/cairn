// Replay the C host's trace through the shipping LeanCore and FrameV1Codec.
// The only extra state is a copy of each input/output for byte comparisons.
import CFixture
import CLean
import CairnFrame
import Foundation

final class TraceCodec: BoundaryCodec, @unchecked Sendable {
    // Confined to the session thread.
    var batch = Data()
    var frame = Data()
    let codec = FrameV1Codec()

    func encode(_ events: [Event]) -> [UInt8] {
        let bytes = codec.encode(events)
        batch = Data(bytes)
        return bytes
    }

    func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame {
        frame = Data(bytes)
        return try codec.decodeFrame(bytes)
    }
}

func require(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data("embed: \(message)\n".utf8))
        exit(1)
    }
}

func clock(_ ms: UInt64) -> Event {
    .clock(Time(mono: ms, wall: Int64(ms), zone: 0))
}

func replay() throws {
    let codec = TraceCodec()
    let app = LeanApp(module: runtime_initialize_fixture_Fixture_Abi,
                      initialize: { cairn_app_init($0, $1, $2) },
                      step: { cairn_app_step($0, $1) },
                      frame: { cairn_app_frame($0) }, codec: codec)
    let core = LeanCore(app)
    let size = Size(w: 480, h: 600)
    func read(_ name: String, _ events: [Event] = []) throws -> Frame {
        if !events.isEmpty {
            core.step(events)
            let input = try Data(contentsOf: URL(fileURLWithPath: name + ".events"))
            require(input == codec.batch, name + " event bytes differ")
        }
        let f = try core.frame()
        let output = try Data(contentsOf: URL(fileURLWithPath: name + ".frame"))
        require(output == codec.frame, name + " frame bytes differ")
        return f
    }
    func checked(_ f: Frame) -> Bool? {
        f.ax.first { $0.control?.label == "^21#1" }?.checked
    }

    do {
        _ = try core.frame()
        require(false, "frame before start succeeded")
    } catch CodecError.noState {}
    core.start(size: size, scalePercent: 200)
    let initial = try read("initial")
    require(fixture_metrics_calls() > 0, "text callback was bypassed")
    let ready = try read("boot", [clock(100)])
    require(initial.size == size && initial.effects.isEmpty && ready.effects.isEmpty &&
            checked(ready) == false, "unexpected startup state")

    let p = Point(x: 38, y: 343)
    let liked = try read("like", [clock(110), .pointerMove(p),
                                  .pointerDown(p, .primary, clicks: 1, Mods()), .pointerUp(p, .primary, Mods())])
    let put = Effect.request(id: 0, .http(method: "PUT", url: "http://127.0.0.1:9/like/1",
                                          headers: [], body: [49], timeoutMs: 5000))
    require(checked(liked) == true && liked.effects == [put], "expected a checked Like and exactly one PUT")
    let again = try read("again")
    require(again == liked, "a second read changed the frame")
    let refused = try read("refused", [clock(120), .reply(id: 0, .http(status: 429, headers: [], body: []))])
    require(checked(refused) == false && refused.effects.isEmpty && refused.ax.contains {
        $0.label == "Couldn't like post 1: the server said 429"
    }, "missing rollback")
    core.start(size: size, scalePercent: 200)
    require(try read("restart") == initial, "restart retained state")

    // A valid v13 header with a broken body must also fault the session.
    var broken = app
    broken.frame = { state in
        LeanRuntime.withBytes(cairn_app_frame(state)) { raw in
            var bytes = Array(raw)
            bytes[16] = 255  // unknown first surface kind
            return LeanRuntime.bytes(bytes)
        }
    }
    let invalid = LeanCore(broken)
    invalid.start(size: size, scalePercent: 200)
    do {
        _ = try invalid.frame()
        require(false, "accepted a malformed surface")
    } catch FrameDecodeError.badCode(255, at: 16) {}
    let previous = codec.batch
    invalid.step([clock(100)])
    require((try? invalid.frame()) == nil && codec.batch == previous,
            "continued after decoder rejection")
}

do {
    try replay()
    print("Swift LeanCore: 3 batches and 6 frames byte-identical, checked Like, one PUT, rollback and restart")
} catch {
    require(false, "replay failed: \(error)")
}
