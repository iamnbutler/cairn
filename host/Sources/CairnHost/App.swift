import CLean
import CairnFrame

/// The bytes that cross the boundary: events in, frames out. v1 is specified in docs/frame.md
/// and implemented by CairnFrame's decoder and encoder (`FrameV1Codec`), the only codec.
public protocol BoundaryCodec: Sendable {
    func encode(_ events: [Event]) -> [UInt8]
    func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame
}

/// The v1 boundary (docs/frame.md): events go out with `encodeEvents`, frames come back with
/// `Frame(decoding:)`. Every app on the `cairn_app_*` ABI uses it.
public struct FrameV1Codec: BoundaryCodec {
    public init() {}
    public func encode(_ events: [Event]) -> [UInt8] { encodeEvents(events) }
    public func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame { try Frame(decoding: bytes) }
}

/// Engine runs each session on its Lean thread. It reads a frame after start and each
/// step, then closes on the same thread before restarting or exiting.
public protocol AppCore: AnyObject {
    /// Create the state for a window of `size` logical points at backing scale `scalePercent`.
    func start(size: Size, scalePercent: UInt32)
    func step(_ events: [Event])
    func frame() throws -> Frame
    func close()
}

extension AppCore {
    /// Cores without thread-bound resources need no cleanup.
    public func close() {}
}

/// A Lean app: its module initializer and its three exports. Every Lean argument is owned
/// (consumed); see docs/host.md for the ABI.
///
/// A v1 app passes `cairn_app_init`, `cairn_app_step`, `cairn_app_frame` and `FrameV1Codec()`.
/// The closures live in the app's executable, not here: each executable links exactly one app
/// library, so CairnHost must not reference the app symbols itself.
public struct LeanApp: Sendable {
    public var module: cairn_module_init
    public var initialize: @Sendable (_ w: UInt32, _ h: UInt32, _ scalePercent: UInt32) -> OpaquePointer
    public var step: @Sendable (_ state: OpaquePointer, _ events: OpaquePointer) -> OpaquePointer
    public var frame: @Sendable (_ state: OpaquePointer) -> OpaquePointer
    public var codec: BoundaryCodec

    public init(module: cairn_module_init,
                initialize: @escaping @Sendable (UInt32, UInt32, UInt32) -> OpaquePointer,
                step: @escaping @Sendable (OpaquePointer, OpaquePointer) -> OpaquePointer,
                frame: @escaping @Sendable (OpaquePointer) -> OpaquePointer,
                codec: BoundaryCodec) {
        self.module = module
        self.initialize = initialize
        self.step = step
        self.frame = frame
        self.codec = codec
    }
}

#if DEBUG
private let exitOnPanic: UInt8 = 1
#else
private let exitOnPanic: UInt8 = 0
#endif

/// Compatibility for tools that call other Lean exports directly. Sessions use
/// the same C runtime and register their own threads.
public enum LeanRuntime {
    public static func enter(module: cairn_module_init) {
        cairn_lean_enter(module, exitOnPanic)
    }

    public static func bytes(_ b: [UInt8]) -> OpaquePointer {
        b.withUnsafeBufferPointer { cairn_bytes_new($0.baseAddress, $0.count) }
    }

    /// Reads a Lean byte array in place, then releases it.
    public static func withBytes<T>(_ o: OpaquePointer, _ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
        defer { cairn_lean_dec(o) }
        return try body(UnsafeRawBufferPointer(start: cairn_bytes_data(o), count: cairn_bytes_size(o)))
    }
}

/// The operation that ended a session. A failed read includes rejection by the decoder.
public enum SessionFailure: Error, Equatable, Sendable {
    case open(cairn_status)
    case step(cairn_status)
    case frame
}

/// An AppCore on the Lean thread. C owns the session. The adapters below
/// preserve LeanApp's Swift closures (including apps with other export names).
public final class LeanCore: AppCore {
    private let app: LeanApp
    private var session: OpaquePointer?
    // AppCore.start and step don't throw. Report a failure on the next frame.
    private var failure: SessionFailure?

    public init(_ app: LeanApp) { self.app = app }

    private static func exports(_ context: UnsafeMutableRawPointer?) -> LeanApp {
        Unmanaged<LeanCore>.fromOpaque(context!).takeUnretainedValue().app
    }

    public func start(size: Size, scalePercent: UInt32) {
        close()
        var table = cairn_exports(
            module: app.module, context: Unmanaged.passUnretained(self).toOpaque(),
            init: { LeanCore.exports($0).initialize($1, $2, $3) },
            step: { LeanCore.exports($0).step($1!, $2!) },
            frame: { LeanCore.exports($0).frame($1!) })
        let status = cairn_session_open(UInt32(CAIRN_SESSION_ABI), &table, exitOnPanic,
                                        UInt32(max(0, size.w)), UInt32(max(0, size.h)), scalePercent, &session)
        if status != CAIRN_OK { failure = .open(status) }
    }

    public func step(_ events: [Event]) {
        guard let session, failure == nil else { return }
        let status = app.codec.encode(events).withUnsafeBufferPointer {
            cairn_session_step(session, $0.baseAddress, $0.count)
        }
        if status != CAIRN_OK { failure = .step(status) }
    }

    private struct Read {
        let codec: BoundaryCodec
        var result: Result<Frame, Error>?
    }

    public func frame() throws -> Frame {
        if let failure { throw failure }
        guard let session else { throw CodecError.noState }
        var read = Read(codec: app.codec)
        let status = withUnsafeMutablePointer(to: &read) { pointer in
            cairn_session_frame(session, { context, bytes, count in
                let read = context!.assumingMemoryBound(to: Read.self)
                let raw = UnsafeRawBufferPointer(start: bytes, count: count)
                do {
                    read.pointee.result = .success(try read.pointee.codec.decodeFrame(raw))
                    return true
                } catch {
                    read.pointee.result = .failure(error)
                    return false
                }
            }, pointer)
        }
        if status != CAIRN_OK { failure = .frame }
        // Direct callers still get the decoder's specific error on the rejecting read.
        guard let result = read.result else { throw SessionFailure.frame }
        return try result.get()
    }

    /// Release the session on the OS thread that called `start`. Call this before
    /// the last reference can be released on another thread. Otherwise `deinit`
    /// must run on the owner thread, including in release builds.
    ///
    /// Safe to repeat. After close, `frame()` throws `CodecError.noState` until
    /// the next `start` opens a fresh session.
    public func close() {
        if let session {
            let result = cairn_session_close(session)
            precondition(result == CAIRN_OK, "Close the session on its Lean thread")
            self.session = nil
        }
        failure = nil
    }

    deinit { close() }
}

public enum CodecError: Error { case noState }
