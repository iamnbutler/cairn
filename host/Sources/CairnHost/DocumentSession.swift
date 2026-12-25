import CLean
import CairnFrame

/// One document incarnation. Use on its owning Lean thread, including close.
/// Only start and step publish frames. The adapter never runs their effects.
/// Uses LeanApp's owned exports, always with the pinned document codec.
public final class DocumentSession {
    public let id: UInt64
    public let limits: DocumentLimits
    private let app: LeanApp
    private var session: OpaquePointer?
    private var started = false

    public init(app: LeanApp, id: UInt64, limits: DocumentLimits) {
        self.app = app
        self.id = id
        self.limits = limits
    }

    private static func exports(_ context: UnsafeMutableRawPointer?) -> LeanApp {
        Unmanaged<DocumentSession>.fromOpaque(context!).takeUnretainedValue().app
    }

    public func start(size: Size, scalePercent: UInt32, bootstrap: DocumentBootstrap,
                      clock: Time) throws -> DocumentFrame {
        guard !started else { throw DocumentCodecError.bootstrap }
        do { return try open(size: size, scalePercent: scalePercent, bootstrap: bootstrap, clock: clock) }
        catch { close(); throw error }
    }

    // Engine seals admission on failure before running owner cleanup.
    func open(size: Size, scalePercent: UInt32, bootstrap: DocumentBootstrap,
              clock: Time) throws -> DocumentFrame {
        guard !started else { throw DocumentCodecError.bootstrap }
        let batch = try encodeDocumentEvents(session: id, events: [.bootstrap(bootstrap), .input(.clock(clock))],
                                             limits: limits)
        started = true
        var table = cairn_exports(
            module: app.module, context: Unmanaged.passUnretained(self).toOpaque(),
            init: { DocumentSession.exports($0).initialize($1, $2, $3) },
            step: { DocumentSession.exports($0).step($1!, $2!) },
            frame: { DocumentSession.exports($0).frame($1!) })
        #if DEBUG
        let panic: UInt8 = 1
        #else
        let panic: UInt8 = 0
        #endif
        let status = cairn_document_session_open(UInt32(CAIRN_SESSION_ABI), &table, panic,
            UInt32(max(0, size.w)), UInt32(max(0, size.h)), scalePercent, id, &session)
        guard status == CAIRN_OK else { throw SessionFailure.open(status) }
        return try advance(batch)
    }

    public func step(_ events: [DocumentEvent]) throws -> DocumentFrame {
        for case .bootstrap in events { throw DocumentCodecError.bootstrap }
        return try advance(encodeDocumentEvents(session: id, events: events, limits: limits))
    }

    private struct Read {
        let id: UInt64
        let limits: DocumentLimits
        var result: Result<DocumentFrame, Error>?
    }

    func advance(_ batch: [UInt8]) throws -> DocumentFrame {
        guard let session else { throw CodecError.noState }
        let status = batch.withUnsafeBufferPointer {
            cairn_session_step(session, $0.baseAddress, $0.count)
        }
        guard status == CAIRN_OK else { throw SessionFailure.step(status) }
        var read = Read(id: id, limits: limits)
        let result = cairn_session_frame(session, { context, bytes, count in
            let p = context!.assumingMemoryBound(to: Read.self)
            do {
                let raw = UnsafeRawBufferPointer(start: bytes, count: count)
                let f = try DocumentFrame(decoding: raw, session: p.pointee.id, limits: p.pointee.limits)
                p.pointee.result = .success(f)
                return true
            } catch {
                p.pointee.result = .failure(error)
                return false
            }
        }, &read)
        guard let decoded = read.result else { throw SessionFailure.frame }
        let frame = try decoded.get()
        guard result == CAIRN_OK else { throw SessionFailure.frame }
        return frame
    }

    public func close() {
        if let session {
            let status = cairn_session_close(session)
            precondition(status == CAIRN_OK, "Close the document session on its Lean thread")
            self.session = nil
        }
    }

    deinit { close() }
}
