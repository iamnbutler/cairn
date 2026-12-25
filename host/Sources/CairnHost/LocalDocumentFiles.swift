import Foundation
import Synchronization

/// Process-local file reservations for independent document sessions.
/// Synchronous, including I/O. Call off the main thread. See docs/local-document-files.md.
public final class LocalDocumentFiles: Sendable {
    public static let shared = LocalDocumentFiles()
    private init() {}

    public struct Owner: Hashable, Sendable {
        private let id = UUID()
        fileprivate init() {}
    }

    public struct Lease: Hashable, Sendable {
        private let id = UUID()
        fileprivate init() {}
    }

    public struct Observation: Sendable {
        public let lease: Lease
        /// nil means verified absence. An empty file is [].
        public let bytes: [UInt8]?
    }

    public enum Failure: Error, Equatable {
        case owned(Owner)
        case stale, busy, unaccepted, changed, unsafe, tooLarge
        case io(Int32)
        /// The rename succeeded but the result could not be confirmed.
        case uncertain
    }

    // The mutex covers lookup, I/O, publication and retirement. Nothing given
    // to the client can mutate a reservation or outlive it as a usable handle.
    private let sessions = Mutex<[Owner: Session]>([:])

    private final class Session {
        let maxBytes: UInt32
        var current: Reservation?
        var candidate: Reservation?

        init(maxBytes: UInt32) { self.maxBytes = maxBytes }

        func lookup(_ lease: Lease) throws -> Reservation {
            if let candidate, candidate.lease == lease { return candidate }
            guard let current, current.lease == lease else { throw Failure.stale }
            guard candidate == nil else { throw Failure.busy }
            return current
        }
    }

    private final class Reservation {
        enum State { case observed, accepted, blocked, written, uncertain }

        let path: LocalDocumentPath
        var lease = Lease()
        var state = State.observed
        var latest: LocalDocumentPath.Snapshot
        // Keep this independently across refused, failed and rejected reads.
        var baseline: LocalDocumentPath.Snapshot?

        init(_ path: LocalDocumentPath, _ snapshot: LocalDocumentPath.Snapshot) {
            self.path = path
            latest = snapshot
        }

        var observation: Observation { Observation(lease: lease, bytes: latest.bytes) }

        func advance(_ state: State) -> Lease {
            self.state = state
            lease = Lease()
            return lease
        }
    }

    /// Allocate once per session. Copies refer to the same owner.
    /// Choose a per-file byte budget before any observation or write.
    public func begin(maxBytes: UInt32 = .max) -> Owner {
        sessions.withLock { table in
            let owner = Owner()
            table[owner] = Session(maxBytes: maxBytes)
            return owner
        }
    }

    /// Waits for active I/O. Any later operation for this owner is stale.
    public func end(_ owner: Owner) {
        sessions.withLock { $0[owner] = nil }
    }

    /// Reserve without authorizing writes.
    public func observe(_ url: URL, for owner: Owner) throws -> Observation {
        try reserve(url, owner, staged: false, replacing: nil)
    }

    /// Reserve a separate destination. Pass nil only for an untitled session.
    /// Even the same owner's existing path is a collision.
    public func stage(_ url: URL, for owner: Owner, replacing current: Lease?) throws -> Observation {
        try reserve(url, owner, staged: true, replacing: current)
    }

    private func reserve(_ url: URL, _ owner: Owner, staged: Bool, replacing current: Lease?) throws -> Observation {
        try sessions.withLock { table in
            guard let session = table[owner] else { throw Failure.stale }
            guard session.candidate == nil else { throw Failure.busy }
            if staged {
                guard session.current?.lease == current else { throw Failure.stale }
            } else if session.current != nil {
                throw Failure.busy
            }
            let path = try LocalDocumentPath(url, maxBytes: session.maxBytes)
            let entry = try Reservation(path, capture(path, table))
            if staged { session.candidate = entry } else { session.current = entry }
            return entry.observation
        }
    }

    // A move keeps the inode. A replacement keeps the directory entry. Check
    // both, including the old accepted inode during a new read.
    private func capture(_ path: LocalDocumentPath, _ table: [Owner: Session],
                         excluding: Reservation? = nil) throws -> LocalDocumentPath.Snapshot {
        let id = try path.identity()
        for (owner, session) in table {
            for case let entry? in [session.current, session.candidate] where entry !== excluding {
                if path.sameName(as: entry.path) ||
                    (id != nil && (id == entry.latest.id || id == entry.baseline?.id)) {
                    throw Failure.owned(owner)
                }
            }
        }
        return try path.read(expected: id)
    }

    /// Reopen without a gap in ownership. Even a failed read suspends writes.
    public func reread(_ lease: Lease, for owner: Owner) throws -> Observation {
        try read(lease, owner, checking: false)
    }

    /// Restore authority only for the last accepted or successfully written
    /// bytes (or absence), even if another observation has since been refused.
    public func recheck(_ lease: Lease, for owner: Owner) throws -> Lease {
        try read(lease, owner, checking: true).lease
    }

    private func read(_ lease: Lease, _ owner: Owner, checking: Bool) throws -> Observation {
        try sessions.withLock { table in
            guard let session = table[owner] else { throw Failure.stale }
            let entry = try session.lookup(lease)
            guard entry === session.current else { throw Failure.busy }
            if checking && entry.baseline == nil { throw Failure.unaccepted }
            entry.state = .blocked
            let snapshot = try capture(entry.path, table, excluding: entry)
            if checking {
                guard let baseline = entry.baseline, snapshot.bytes == baseline.bytes else { throw Failure.changed }
                entry.baseline = snapshot
            }
            entry.latest = snapshot
            _ = entry.advance(checking ? .accepted : .observed)
            return entry.observation
        }
    }

    /// Call only for the exact observation approved by the app.
    public func accept(_ lease: Lease, for owner: Owner) throws -> Lease {
        try sessions.withLock { table in
            guard let session = table[owner] else { throw Failure.stale }
            let entry = try session.lookup(lease)
            guard entry.state == .observed else { throw Failure.unaccepted }
            entry.baseline = entry.latest
            return entry.advance(.accepted)
        }
    }

    /// Revalidate inside the lock and consume the lease on success. A staged
    /// success remains reserved until the app promotes or releases its receipt.
    public func write(_ bytes: [UInt8], to lease: Lease, for owner: Owner) throws -> Lease {
        try sessions.withLock { table in
            guard let session = table[owner] else { throw Failure.stale }
            let entry = try session.lookup(lease)
            guard entry.state == .accepted, let baseline = entry.baseline else { throw Failure.unaccepted }
            let result = try entry.path.replace(baseline, with: bytes)
            entry.latest = result.snapshot
            guard result.confirmed else {
                entry.state = .uncertain
                throw Failure.uncertain
            }
            entry.baseline = result.snapshot
            return entry.advance(entry === session.candidate ? .written : .accepted)
        }
    }

    /// The app matched a successful Save As. Transfer the reservation atomically.
    public func promote(_ lease: Lease, for owner: Owner) throws -> Lease {
        try sessions.withLock { table in
            guard let session = table[owner], let entry = session.candidate,
                  entry.lease == lease else { throw Failure.stale }
            guard entry.state == .written else { throw Failure.unaccepted }
            session.current = entry
            session.candidate = nil
            return entry.advance(.accepted)
        }
    }

    /// Abandon this exact reservation. Never deletes a file.
    public func release(_ lease: Lease, for owner: Owner) throws {
        try sessions.withLock { table in
            guard let session = table[owner] else { throw Failure.stale }
            let entry = try session.lookup(lease)
            if entry === session.candidate { session.candidate = nil } else { session.current = nil }
        }
    }
}
