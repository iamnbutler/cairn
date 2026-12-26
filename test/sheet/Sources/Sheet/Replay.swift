import CairnFrame
import CairnHost
import Foundation
import Synchronization

// Only the historical fixture replays need a package directory. The
// bundled executable must never reach back into the compiler's worktree.
#if WORKSHEET_BUNDLE
let sheetPackage = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
#else
let sheetPackage = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
#endif

/// The deterministic toolbar trace numbers *user operations*, not leases.
/// Keep those ordinals outside the app and check actual typed commands.
final class ReplayMailbox: Sendable {
    enum Operation: Equatable { case write([UInt8]), read, recheck }
    let requests = Mutex<[Operation]>([])
}

/// AppCore projection for MapCapture and the historical native gesture traces.
/// No path-based exports. Hold reads and writes in the toolbar replay only.
/// MapCapture and GridCheck use the unmodified document frame.
final class ReplayCore: AppCore {
    private let app: LeanApp
    private let mailbox: ReplayMailbox?
    private var session: DocumentSession?
    private var incarnation: UInt64 = 0
    private var result: Result<DocumentFrame, Error>?
    private var generation: UInt64 = 0
    private var pending: [DocumentRequest] = []
    private var saved: [UInt8]?

    init(_ app: LeanApp, mailbox: ReplayMailbox? = nil) {
        self.app = app
        self.mailbox = mailbox
    }

    func start(size: Size, scalePercent: UInt32) {
        close()
        incarnation += 1
        let session = DocumentSession(app: app, id: incarnation, limits: workbookLimits())
        self.session = session
        pending = []
        saved = nil
        mailbox?.requests.withLock { $0.removeAll() }
        result = Result {
            try session.start(size: size, scalePercent: scalePercent, bootstrap: .new("Untitled"),
                              clock: HostClock.now())
        }
    }

    private func fresh() -> UInt64 { generation += 1; return generation }

    private func translate(_ event: Event) throws -> DocumentEvent {
        guard case let .reply(id, answer) = event, mailbox != nil else { return .input(event) }
        guard id > 0 && id <= pending.count else { throw SaveCheck.Failure("unknown operation") }
        let job = pending[Int(id) - 1]
        switch (job.command, answer) {
        case let (.write(_, data), .done):
            if id == pending.count { saved = data }
            return job.reply(.advanced(fresh()))
        case (.write, .failed): return job.reply(.failed(.io(EACCES)))
        case let (.reread, .bytes(data)):
            return job.reply(.observed(.init(lease: fresh(), bytes: data)))
        case let (.recheck, .bytes(data)):
            return job.reply(saved == data ? .advanced(fresh()) : .failed(.changed))
        default: throw SaveCheck.Failure("wrong answer to operation")
        }
    }

    func step(_ events: [Event]) {
        guard let session, case .success = result else { return }
        result = Result {
            (app.codec as? GridTrace)?.events.withLock { $0.append(contentsOf: events) }
            var output = try session.step(events.map(translate))
            guard let mailbox else { return output }
            while let r = output.requests.first {
                try SaveCheck.require(output.requests.count == 1 && output.refusals.isEmpty, "unexpected document jobs")
                let op: ReplayMailbox.Operation
                switch r.command {
                case .destination(nil, nil, "Untitled.sheet"):
                    output = try session.step([r.reply(.staged("Trace.sheet", .init(lease: fresh(), bytes: nil)))])
                    continue
                case .accept, .promote:
                    output = try session.step([r.reply(.advanced(fresh()))])
                    continue
                case let .write(_, data): op = .write(data)
                case .reread: op = .read
                case .recheck: op = .recheck
                default: throw SaveCheck.Failure("unexpected panel or file operation")
                }
                pending.append(r)
                mailbox.requests.withLock { $0.append(op) }
                break
            }
            return output
        }
    }

    func frame() throws -> Frame {
        guard let result else { throw SaveCheck.Failure("no document") }
        return try result.get().frame
    }

    func close() { session?.close(); session = nil; result = nil }
}
