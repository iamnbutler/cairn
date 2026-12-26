import CairnFrame
import Foundation

/// The service already serializes I/O across owners. Use one FIFO here
/// too, including begin/end, mapping an ownership collision, rotating
/// tokens and posting receipts. Never take its mutex on the main thread.
@_spi(Testing) public final class DocumentFiles: @unchecked Sendable {
    public init() {}
    private typealias Store = LocalDocumentFiles
    private let store = Store.shared
    private let queue = DispatchQueue(label: "cairn.document.files", qos: .userInitiated)
    private var sessions: [UInt64: Session] = [:]

    private struct Handle {
        var token: Store.Lease
        let url: URL
        var candidate: Bool
    }

    private final class Session {
        let owner: Store.Owner
        var generation: UInt64 = 0
        var handles: [DocumentLease: Handle] = [:]
        init(_ owner: Store.Owner) { self.owner = owner }

        func issue(_ h: Handle) -> DocumentLease {
            generation += 1
            handles[generation] = h
            return generation
        }

        func require(_ lease: DocumentLease) throws -> Handle {
            guard let h = handles[lease] else { throw DocumentFailure.stale }
            return h
        }
    }

    private func failure(_ error: Error) -> DocumentFailure {
        if let f = error as? DocumentFailure { return f }
        guard let f = error as? Store.Failure else { return .unsafe }
        switch f {
        case .owned(let owner):
            guard let id = sessions.first(where: { $0.value.owner == owner })?.key else { return .busy }
            return .owned(id)
        case .stale: return .stale
        case .busy: return .busy
        case .unaccepted: return .unaccepted
        case .changed: return .changed
        case .unsafe: return .unsafe
        case .tooLarge: return .tooLarge
        case .io(let code): return .io(code)
        case .uncertain: return .uncertain
        }
    }

    public enum Source: Sendable {
        case new(String), open(URL), recovered(String, [UInt8])
    }

    public func begin(_ id: UInt64, source: Source, limits: DocumentLimits,
               then deliver: @escaping @MainActor @Sendable (Result<DocumentBootstrap, DocumentFailure>) -> Void) {
        queue.async { [self] in
            // Leave room for the largest local filename, header, key and clock.
            let maxBytes = min(limits.file, UInt32(DocumentLimits.envelope - 4096))
            let session = Session(store.begin(maxBytes: maxBytes))
            sessions[id] = session
            let result: Result<DocumentBootstrap, DocumentFailure>
            do {
                switch source {
                case .new(let name): result = .success(.new(name))
                case .recovered(let hint, let bytes): result = .success(.recovered(hint, bytes))
                case .open(let url):
                    let o = try store.observe(url, for: session.owner)
                    guard let bytes = o.bytes else { throw DocumentFailure.io(ENOENT) }
                    let l = session.issue(Handle(token: o.lease, url: url, candidate: false))
                    result = .success(.open(url.lastPathComponent, .init(lease: l, bytes: bytes)))
                }
            } catch {
                result = .failure(failure(error))
                store.end(session.owner)
                sessions[id] = nil
            }
            DispatchQueue.main.async { deliver(result) }
        }
    }

    public func end(_ id: UInt64, then done: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            if let s = sessions.removeValue(forKey: id) { store.end(s.owner) }
            DispatchQueue.main.async { done() }
        }
    }

    /// Only a successfully accepted current reservation or a promotion
    /// can nominate a URL. The title and an unconfirmed stage never can.
    public struct Receipt: Sendable {
        public let outcome: DocumentOutcome
        var accepted: URL?
    }

    public enum WriteBoundary { case beforeRename, afterRename }

    public func run(_ request: DocumentRequest, destination: URL? = nil,
             interleave: (@Sendable (WriteBoundary) -> Void)? = nil,
             then deliver: @escaping @MainActor @Sendable (Receipt) -> Void) {
        queue.async { [self] in
            let receipt: Receipt
            do {
                if case .write = request.command, let interleave {
                    receipt = try LocalDocumentPath.$interleave.withValue({ step in
                        switch step {
                        case .prepared: break
                        case .beforeRename: interleave(.beforeRename)
                        case .afterRename: interleave(.afterRename)
                        }
                    }) { try perform(request, destination) }
                } else {
                    receipt = try perform(request, destination)
                }
            } catch { receipt = Receipt(outcome: .failed(failure(error))) }
            DispatchQueue.main.async { deliver(receipt) }
        }
    }

    private func perform(_ request: DocumentRequest, _ destination: URL?) throws -> Receipt {
        guard let s = sessions[request.key.session] else { throw DocumentFailure.stale }
        let owner = s.owner
        if case let .destination(current, _, _) = request.command, let destination {
            let prior = try current.map { try s.require($0).token }
            let o = try store.stage(destination, for: owner, replacing: prior)
            let l = s.issue(Handle(token: o.lease, url: destination, candidate: true))
            return Receipt(outcome: .staged(destination.lastPathComponent, .init(lease: l, bytes: o.bytes)))
        }
        guard case let .file(_, lease) = request.key.target else { throw DocumentFailure.stale }
        var h = try s.require(lease)
        var accepted: URL?
        switch request.command {
        case .reread:
            let o = try store.reread(h.token, for: owner)
            s.handles[lease] = nil
            h.token = o.lease
            return Receipt(outcome: .observed(.init(lease: s.issue(h), bytes: o.bytes)))
        case .accept:
            h.token = try store.accept(h.token, for: owner)
            if !h.candidate { accepted = h.url }
        case .recheck:
            h.token = try store.recheck(h.token, for: owner)
        case .write(_, let bytes):
            h.token = try store.write(bytes, to: h.token, for: owner)
        case .promote:
            h.token = try store.promote(h.token, for: owner)
            s.handles.removeAll()  // the service consumed both reservations
            h.candidate = false
            accepted = h.url
        case .release, .releaseUnsupported, .releaseOversize:
            try store.release(h.token, for: owner)
            s.handles[lease] = nil
            return Receipt(outcome: .released)
        default: throw DocumentFailure.stale
        }
        s.handles[lease] = nil
        return Receipt(outcome: .advanced(s.issue(h)), accepted: accepted)
    }
}
