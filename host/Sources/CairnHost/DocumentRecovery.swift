import CairnFrame
import CLean
import Darwin
import Foundation
import Synchronization

/// Optional app exports, independent of the document wire. The projection
/// consumes a retained state on its owner thread. Empty skips I/O, [0] clears
/// this incarnation's item, [1] reports failure, longer packets replace it.
/// Inspect consumes bytes and returns a UTF-8 description, empty on rejection.
public struct DocumentRecovery: Sendable {
    public enum Choice: Sendable { case restore, keep, discard }
    public enum Issue: Sendable { case unavailable, invalid, changed, cleanup }
    let directory: URL
    let project: @Sendable (OpaquePointer, UInt64) -> OpaquePointer
    let inspect: @Sendable (OpaquePointer) -> OpaquePointer
    let choose: @MainActor @Sendable (String, Date, UUID) -> Choice
    let report: @MainActor @Sendable (Issue) -> Void

    public init(directory: URL,
                project: @escaping @Sendable (OpaquePointer, UInt64) -> OpaquePointer,
                inspect: @escaping @Sendable (OpaquePointer) -> OpaquePointer,
                choose: @escaping @MainActor @Sendable (String, Date, UUID) -> Choice,
                report: @escaping @MainActor @Sendable (Issue) -> Void) {
        self.directory = directory
        self.project = project
        self.inspect = inspect
        self.choose = choose
        self.report = report
    }
}

/// A single cooperative writer across app launches. No document URL is
/// derived from a recovery record. The caller supplies a trusted local parent.
@_spi(Testing) public final class RecoveryDirectory: @unchecked Sendable {
    typealias Path = LocalDocumentPath
    let root: URL
    let folder: Path.Handle
    let limit: UInt32
    let candidates: [UUID]

    public init(_ url: URL, limit: UInt32) throws {
        let (parent, name) = try Path.literalName(url, directory: true)
        root = url
        self.limit = limit
        let fd = try Path.Handle(open(parent, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY))
        guard mkdirat(fd.fd, name, 0o700) == 0 || errno == EEXIST else { throw DocumentFailure.unsafe }
        folder = try Path.Handle(openat(fd.fd, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW))
        try Path.requirePrivate(folder, mode: 0o700)
        guard flock(folder.fd, LOCK_EX | LOCK_NB) == 0 else { throw DocumentFailure.busy }
        // Check volume and pinned parent before enumerating.
        let probe = try Path(url.appendingPathComponent(UUID().uuidString), maxBytes: limit, noFollowParent: true)
        _ = try probe.privateSnapshot(in: folder, matching: .init(file: nil, bytes: nil))
        candidates = try Self.scan(folder)
    }

    private static func scan(_ folder: Path.Handle) throws -> [UUID] {
        let fd = fcntl(folder.fd, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { throw DocumentFailure.io(errno) }
        guard let stream = fdopendir(fd) else {
            let code = errno
            close(fd)
            throw DocumentFailure.io(code)
        }
        defer { closedir(stream) }
        guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw DocumentFailure.unsafe }
        var result = [UUID]()
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw DocumentFailure.io(errno) }
                return result.sorted { $0.uuidString < $1.uuidString }
            }
            // Darwin packs variable-length records. A by-value d_name would
            // copy the full tuple even when the record ends after a short name.
            let count = Int(entry.pointee.d_namlen)
            guard offset + count <= Int(entry.pointee.d_reclen) else { throw DocumentFailure.unsafe }
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry) + offset, count: count)
            if let file = String(validating: bytes, as: UTF8.self),
               let id = UUID(uuidString: String(file.prefix(36))), file == name(id) {
                result.append(id)
            }
        }
    }

    static func name(_ id: UUID) -> String { id.uuidString + ".recovery" }

    func path(_ id: UUID) throws -> Path {
        try Path(root.appendingPathComponent(Self.name(id)), maxBytes: limit, noFollowParent: true)
    }
}

/// The slot holds the open inode and exact bytes of the last install.
/// Its high water advances even when a new write fails or clears a slot.
/// A retained retry from a previous writer must still match its pinned file.
@_spi(Testing) public final class RecoverySlot: @unchecked Sendable {
    private typealias Path = LocalDocumentPath
    private let directory: RecoveryDirectory
    public let id: UUID
    private struct State {
        var expected = Path.Snapshot(file: nil, bytes: nil)
        var through: UInt64 = 0
        var retired = false
    }
    private let state: Mutex<State>

    public init(_ directory: RecoveryDirectory, existing: UUID? = nil) throws {
        self.directory = directory
        self.id = existing ?? UUID()
        var initial = State()
        if let existing {
            initial.expected = try directory.path(existing).privateSnapshot(in: directory.folder, matching: nil)
            guard initial.expected.file != nil else { throw DocumentFailure.changed }
        }
        state = Mutex(initial)
    }

    func read() throws -> ([UInt8], Date) {
        try state.withLock { s in
            let snapshot = try directory.path(id).privateSnapshot(in: directory.folder, matching: s.expected)
            guard let file = snapshot.file, let bytes = snapshot.bytes else { throw DocumentFailure.changed }
            return (bytes, Date(timeIntervalSince1970: TimeInterval(try file.info().st_mtimespec.tv_sec)))
        }
    }

    public func apply(_ generation: UInt64, _ bytes: [UInt8], failAfterRename: Bool = false) throws {
        try state.withLock { s in
            guard !s.retired, generation > s.through else { throw DocumentFailure.stale }
            s.through = generation
            let path = try directory.path(id)
            let folder = directory.folder
            if bytes == [0] {
                try path.removePrivate(in: folder, matching: s.expected)
                s.expected = .init(file: nil, bytes: nil)
                return
            }
            guard bytes.count > 1 else { throw DocumentFailure.unaccepted }
            let old = try path.privateSnapshot(in: folder, matching: s.expected)
            let install = try path.replace(old, with: bytes)
            // A failed confirmation can follow a successful rename. Carry
            // that pin forward and re-read before any further mutation.
            s.expected = install.snapshot
            if !install.confirmed || failAfterRename {
                _ = try path.privateSnapshot(in: folder, matching: s.expected)
                throw DocumentFailure.uncertain
            }
        }
    }

    public func retire() throws {
        try state.withLock { s in
            guard !s.retired else { return }
            s.retired = true
            if s.expected.file != nil {
                try directory.path(id).removePrivate(in: directory.folder, matching: s.expected)
            }
        }
    }
}

/// Initialize before the first changed step, even for Finder opens which
/// can arrive before didFinishLaunching. Main never waits for filesystem I/O.
final class RecoveryStartup: Sendable {
    let config: DocumentRecovery
    let ready = DispatchGroup()
    private let result = Mutex<RecoveryDirectory?>(nil)
    var directory: RecoveryDirectory? {
        ready.wait()
        return result.withLock { $0 }
    }

    init(_ config: DocumentRecovery, limit: UInt32) {
        self.config = config
        ready.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let store = try? RecoveryDirectory(config.directory, limit: limit)
            result.withLock { $0 = store }
            ready.leave()
        }
    }

    func scan(app: LeanApp,
              restore: @escaping @MainActor @Sendable (RecoverySlot, [UInt8]) -> Void,
              finished: @escaping @MainActor @Sendable () -> Void) {
        let worker = Thread { [self] in
            defer { DispatchQueue.main.async(execute: finished) }
            guard let directory else {
                DispatchQueue.main.async { [config] in config.report(.unavailable) }
                return
            }
            guard !directory.candidates.isEmpty else { return }
            LeanRuntime.enter(module: app.module)
            defer { cairn_lean_thread_end() }
            var invalid = false
            for id in directory.candidates {
                do {
                    guard let slot = try? RecoverySlot(directory, existing: id),
                          let (bytes, date) = try? slot.read() else {
                        invalid = true
                        continue
                    }
                    let description = LeanRuntime.withBytes(config.inspect(LeanRuntime.bytes(bytes))) {
                        String(bytes: $0, encoding: .utf8)
                    }
                    guard let description, !description.isEmpty else { invalid = true; continue }
                    let choice = DispatchQueue.main.sync { config.choose(description, date, id) }
                    switch choice {
                    case .keep: break
                    case .restore:
                        _ = try slot.read()
                        DispatchQueue.main.async { restore(slot, bytes) }
                    case .discard: try slot.retire()
                    }
                } catch {
                    DispatchQueue.main.async { [config] in config.report(.changed) }
                }
            }
            if invalid { DispatchQueue.main.async { [config] in config.report(.invalid) } }
        }
        worker.stackSize = 64 * 1024 * 1024
        worker.start()
    }
}

/// Confined to the owner thread from start through stop. Final cleanup
/// is handed off only after that thread has closed its Lean session.
final class RecoveryWriter: @unchecked Sendable {
    let startup: RecoveryStartup
    private var slot: RecoverySlot?
    private var generation: UInt64 = 0
    let failed = Mutex(false)

    init(_ startup: RecoveryStartup, slot: RecoverySlot?) {
        self.startup = startup
        self.slot = slot
    }

    func wrapping(_ app: LeanApp) -> LeanApp {
        var copy = app
        copy.step = { [self] state, events in
            let next = app.step(state, events)
            generation += 1
            cairn_lean_inc(next)
            let bytes = LeanRuntime.withBytes(startup.config.project(next, generation)) { Array($0) }
            if !bytes.isEmpty {
                do {
                    guard let directory = startup.directory else { throw DocumentFailure.unsafe }
                    if slot == nil { slot = try RecoverySlot(directory) }
                    try slot?.apply(generation, bytes)
                    failed.withLock { $0 = false }
                } catch { failed.withLock { $0 = true } }
            }
            return next
        }
        return copy
    }

    func finish(then done: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do { try slot?.retire() }
            catch { DispatchQueue.main.async { [startup] in startup.config.report(.cleanup) } }
            DispatchQueue.main.async(execute: done)
        }
    }
}
