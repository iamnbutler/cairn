// CADE/CADF v1, docs/documents.md. The file adapter owns the table that
// translates these generation numbers to LocalDocumentFiles.Lease values.

public typealias DocumentLease = UInt64

public struct DocumentAttempt: Hashable, Sendable {
    public enum Scope: UInt8, Sendable { case window, application }
    public let id: UInt64
    public let scope: Scope
    public init(id: UInt64, scope: Scope) { self.id = id; self.scope = scope }
}

public struct DocumentObservation: Equatable, Sendable {
    public let lease: DocumentLease
    public let bytes: [UInt8]?
    public init(lease: DocumentLease, bytes: [UInt8]?) { self.lease = lease; self.bytes = bytes }
}

public enum DocumentBootstrap: Equatable, Sendable {
    case new(String)
    case open(String, DocumentObservation)
    case recovered(String, [UInt8])
}

public enum DocumentFailure: Error, Equatable, Sendable {
    case owned(UInt64), stale, busy, unaccepted, changed, unsafe, tooLarge, io(Int32), uncertain, unsupported, stopped
}

public enum DocumentChoice: UInt8, Sendable { case save, discard }

public enum DocumentOutcome: Equatable, Sendable {
    case spawned(UInt64)
    case staged(String, DocumentObservation)
    case observed(DocumentObservation)
    case advanced(DocumentLease)
    case released
    case choice(DocumentChoice)
    case cancelled
    case failed(DocumentFailure)
}

public enum DocumentCommand: Equatable, Sendable {
    case new, open
    case destination(current: DocumentLease?, attempt: DocumentAttempt?, suggestion: String)
    case confirm(DocumentAttempt, name: String)
    case reread(DocumentLease), accept(DocumentLease), recheck(DocumentLease)
    case write(DocumentLease, [UInt8])
    case promote(DocumentLease), release(DocumentLease)
    case releaseUnsupported(DocumentLease), releaseOversize(DocumentLease)

    fileprivate var target: DocumentTarget {
        switch self {
        case .new: .new
        case .open: .open
        case let .destination(l, a, _): .destination(l, a)
        case let .confirm(a, _): .confirm(a)
        case let .reread(l): .file(.reread, l)
        case let .accept(l): .file(.accept, l)
        case let .recheck(l): .file(.recheck, l)
        case let .write(l, _): .file(.write, l)
        case let .promote(l): .file(.promote, l)
        case let .release(l): .file(.release, l)
        case let .releaseUnsupported(l): .file(.releaseUnsupported, l)
        case let .releaseOversize(l): .file(.releaseOversize, l)
        }
    }
}

public enum DocumentTarget: Hashable, Sendable {
    public enum FileOp: UInt8, Sendable { case reread = 4, accept, recheck, write, promote, release, releaseUnsupported, releaseOversize }
    case new, open
    case destination(DocumentLease?, DocumentAttempt?)
    case confirm(DocumentAttempt)
    case file(FileOp, DocumentLease)
}

/// Capture the original key when presenting a panel. No lookup via the key window.
public struct DocumentKey: Hashable, Sendable {
    public let session: UInt64
    public let id: UInt64
    public let target: DocumentTarget
    public init(session: UInt64, id: UInt64, target: DocumentTarget) {
        self.session = session
        self.id = id
        self.target = target
    }
}

public struct DocumentRequest: Equatable, Sendable {
    public let key: DocumentKey
    public let command: DocumentCommand
    public func reply(_ outcome: DocumentOutcome) -> DocumentEvent { .reply(key, outcome) }
}

public enum DocumentEvent: Equatable, Sendable {
    case input(Event)
    case bootstrap(DocumentBootstrap)
    case close(DocumentAttempt), revoke(DocumentAttempt)
    case reply(DocumentKey, DocumentOutcome)
}

public enum DocumentCodecError: Error, Equatable, Sendable {
    case session, bootstrap, invalidID, envelope
}

public struct DocumentLimits: Sendable {
    public static let envelope = 16 * 1024 * 1024
    public static let count = 4096
    public let file: UInt32
    public let recovery: UInt32
    public init(file: UInt32, recovery: UInt32) { self.file = file; self.recovery = recovery }
}

private struct DocumentWriter {
    var bytes: [UInt8] = [67, 65, 68, 69, 1, 0, 0, 0]
    let limits: DocumentLimits

    mutating func word<T: FixedWidthInteger>(_ n: T) {
        withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) }
    }

    mutating func token(_ id: UInt64) throws {
        guard id > 0 else { throw DocumentCodecError.invalidID }
        word(id)
    }

    mutating func blob<C: Collection>(_ value: C, max: UInt32 = .max) throws where C.Element == UInt8 {
        let n = value.count
        guard n <= max else { throw DocumentFailure.tooLarge }
        guard n <= DocumentLimits.envelope - bytes.count - 4 else { throw DocumentCodecError.envelope }
        word(UInt32(n))
        bytes.append(contentsOf: value)
    }

    mutating func attempt(_ a: DocumentAttempt) throws {
        try token(a.id)
        bytes.append(a.scope.rawValue)
    }

    mutating func observation(_ o: DocumentObservation) throws {
        try token(o.lease)
        bytes.append(o.bytes == nil ? 0 : 1)
        if let data = o.bytes { try blob(data, max: limits.file) }
    }

    mutating func target(_ t: DocumentTarget) throws {
        switch t {
        case .new: bytes.append(0)
        case .open: bytes.append(1)
        case let .destination(l, a):
            bytes += [2, l == nil ? 0 : 1]
            if let l { try token(l) }
            bytes.append(a == nil ? 0 : 1)
            if let a { try attempt(a) }
        case let .confirm(a): bytes.append(3); try attempt(a)
        case let .file(op, l): bytes.append(op.rawValue); try token(l)
        }
    }

    mutating func outcome(_ o: DocumentOutcome) throws {
        switch o {
        case let .spawned(s): bytes.append(0); try token(s)
        case let .staged(name, obs): bytes.append(1); try blob(name.utf8); try observation(obs)
        case let .observed(obs): bytes.append(2); try observation(obs)
        case let .advanced(l): bytes.append(3); try token(l)
        case .released: bytes.append(4)
        case let .choice(c): bytes += [5, c.rawValue]
        case .cancelled: bytes.append(6)
        case let .failed(f):
            bytes.append(7)
            switch f {
            case let .owned(s): bytes.append(0); try token(s)
            case .stale: bytes.append(1)
            case .busy: bytes.append(2)
            case .unaccepted: bytes.append(3)
            case .changed: bytes.append(4)
            case .unsafe: bytes.append(5)
            case .tooLarge: bytes.append(6)
            case let .io(code): bytes.append(7); word(code)
            case .uncertain: bytes.append(8)
            case .unsupported: bytes.append(9)
            case .stopped: bytes.append(10)
            }
        }
    }

    mutating func append(_ event: DocumentEvent, session: UInt64) throws {
        switch event {
        case let .input(e): bytes.append(0); e.encode(into: &bytes)
        case let .bootstrap(seed):
            bytes.append(1)
            switch seed {
            case let .new(n): bytes.append(0); try blob(n.utf8)
            case let .open(n, o): bytes.append(1); try blob(n.utf8); try observation(o)
            case let .recovered(n, b): bytes.append(2); try blob(n.utf8); try blob(b, max: limits.recovery)
            }
        case let .close(a): bytes.append(2); try attempt(a)
        case let .revoke(a): bytes.append(3); try attempt(a)
        case let .reply(key, result):
            guard key.session == session else { throw DocumentCodecError.session }
            bytes.append(4)
            try token(key.id)
            try target(key.target)
            try outcome(result)
        }
        guard bytes.count <= DocumentLimits.envelope else { throw DocumentCodecError.envelope }
    }
}

public func encodeDocumentEvents(session: UInt64, events: [DocumentEvent],
                                 limits: DocumentLimits) throws -> [UInt8] {
    guard events.count <= DocumentLimits.count else { throw DocumentCodecError.envelope }
    // A Copy can expand to the full exact selection. Split before C consumes
    // the batch, when retrying prefixes cannot duplicate a Cut or an effect.
    var writer = false
    for case .input(var input) in events {
        while case .surface(_, let local) = input { input = local }
        switch input {
        case .copy, .cut:
            guard !writer else { throw DocumentCodecError.envelope }
            writer = true
        default: continue
        }
    }
    var w = DocumentWriter(limits: limits)
    try w.token(session)
    w.word(UInt32(events.count))
    for event in events { try w.append(event, session: session) }
    return w.bytes
}

private extension ByteReader {
    mutating func tag() throws -> UInt8 {
        try need(1)
        defer { i += 1 }
        return u8(0)
    }

    mutating func present() throws -> Bool {
        try need(1)
        defer { i += 1 }
        return try flag(0)
    }

    mutating func token() throws -> UInt64 {
        try need(8)
        guard u64(0) != 0 else { throw DocumentCodecError.invalidID }
        defer { i += 8 }
        return u64(0)
    }

    mutating func attempt() throws -> DocumentAttempt {
        let id = try token(), code = try tag()
        guard let scope = DocumentAttempt.Scope(rawValue: code) else {
            throw FrameDecodeError.badCode(code, at: i - 1)
        }
        return DocumentAttempt(id: id, scope: scope)
    }

    mutating func command(active: DocumentAttempt?) throws -> DocumentCommand {
        switch try tag() {
        case 0: return .new
        case 1: return .open
        case 2:
            let l = try present() ? try token() : nil
            let a = try present() ? try attempt() : nil
            guard a == nil || a == active else { throw FrameDecodeError.badHeader }
            return .destination(current: l, attempt: a, suggestion: try string())
        case 3:
            let a = try attempt()
            guard a == active else { throw FrameDecodeError.badHeader }
            return .confirm(a, name: try string())
        case 4: return .reread(try token())
        case 5: return .accept(try token())
        case 6: return .recheck(try token())
        case 7: return .write(try token(), try bytes())
        case 8: return .promote(try token())
        case 9: return .release(try token())
        case 10: return .releaseUnsupported(try token())
        case 11: return .releaseOversize(try token())
        case let c: throw FrameDecodeError.badCode(c, at: i - 1)
        }
    }
}

public struct DocumentVote: Equatable, Sendable {
    public let attempt: DocumentAttempt
    public let decision: CloseDecision
}

public struct DocumentFrame: Equatable, Sendable {
    public let session: UInt64
    public let title: String
    public let edited: Bool
    public let binding: DocumentLease?
    public let vote: DocumentVote?
    public let requests: [DocumentRequest]
    /// Queue these terminal errors back to Lean. No oversized write is dispatched.
    public let refusals: [DocumentEvent]
    /// Ask the coordinator to start a new Quit attempt. Never pass quit to the legacy effect runner.
    public let requestsQuit: Bool
    public let frame: Frame

    public init(decoding raw: UnsafeRawBufferPointer, session: UInt64, limits: DocumentLimits) throws {
        guard raw.count <= DocumentLimits.envelope else { throw DocumentCodecError.envelope }
        var r = ByteReader(raw)
        try r.need(8)
        guard raw.prefix(8).elementsEqual([67,65,68,70,1,0,0,0]) else { throw FrameDecodeError.badHeader }
        r.i = 8
        guard try r.token() == session else { throw DocumentCodecError.session }
        self.session = session
        title = try r.string()
        edited = try r.present()
        binding = try r.present() ? try r.token() : nil
        if try r.present() {
            let a = try r.attempt(), code = try r.tag()
            guard let d = CloseDecision(rawValue: UInt16(code)) else {
                throw FrameDecodeError.badCode(code, at: r.i - 1)
            }
            vote = DocumentVote(attempt: a, decision: d)
        } else {
            vote = nil
        }
        try r.need(4)
        let count = r.u32(0)
        guard count <= DocumentLimits.count else { throw DocumentCodecError.envelope }
        r.i += 4
        var previous: UInt64 = 0
        var work: [DocumentRequest] = [], failed: [DocumentEvent] = []
        for _ in 0..<count {
            let id = try r.token()
            guard id > previous else { throw DocumentCodecError.invalidID }
            previous = id
            let cmd = try r.command(active: vote?.attempt)
            let key = DocumentKey(session: session, id: id, target: cmd.target)
            if case let .write(_, data) = cmd, data.count > limits.file {
                failed.append(.reply(key, .failed(.tooLarge)))
            } else {
                work.append(DocumentRequest(key: key, command: cmd))
            }
        }
        requests = work
        refusals = failed
        var base = try Frame(decoding: UnsafeRawBufferPointer(rebasing: raw[r.i...]))
        guard base.closeDecision == nil else { throw FrameDecodeError.badHeader }
        requestsQuit = base.effects.contains(.quit)
        if requestsQuit { base.effects.removeAll { $0 == .quit } }
        frame = base
    }
}
