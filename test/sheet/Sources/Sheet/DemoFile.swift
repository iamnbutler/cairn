import CairnFrame
import CairnHost
import Foundation
import Synchronization

/// A single-writer directory inside this test package. Never derive a filesystem
/// path from a command line argument, the working directory or worksheet bytes.
final class DemoFile: Sendable {
    static let package = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let name = "bakery.sheet"
    let url: URL
    private let directory: Int32
    // Only a comparison for changes between operations. Lean owns the accepted
    // baseline and won't send a write after a rejected read until revalidated.
    private let observed = Mutex<Reply?>(nil)

    init(in folder: URL) throws {
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw CocoaError(.fileWriteUnknown) }
        let fd = open(folder.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { close(fd) }
            throw CocoaError(.fileWriteNoPermission)
        }
        directory = fd
        url = folder.appendingPathComponent(Self.name)
    }

    deinit { close(directory) }

    // The World dispatches off-thread. Confine both operations, then use the
    // production file implementation including its atomic replacement and errors.
    private func run(_ request: Request) -> Reply {
        observed.withLock { observation in
            // Even a read refused by inspection invalidates the old comparison.
            if case .readFile(Self.name) = request { observation = nil }
            var info = stat()
            var locked = stat()
            guard fstat(directory, &locked) == 0,
                  lstat(url.deletingLastPathComponent().path, &info) == 0,
                  info.st_dev == locked.st_dev, info.st_ino == locked.st_ino
            else { return .failed(.denied, "Private directory replaced") }

            if lstat(url.path, &info) == 0 {
                // Workbook.maxFileBytes. Bound the host read before allocating a reply.
                guard info.st_size <= 524_288 else { return .failed(.invalid, "Workbook too large") }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1
                else { return .failed(.denied, "Not a private file") }
            } else if errno != ENOENT {
                return .failed(.denied, "Cannot inspect file")
            }
            switch request {
            case .readFile(Self.name):
                let result = Files.read(url.path)
                observation = result
                return result
            case .writeFile(Self.name, let data):
                // Refuse a file that appeared or changed behind the demo's back.
                // Like Files.write itself, this assumes no racing external writer.
                switch (observation, Files.read(url.path)) {
                case (.failed(.notFound, _), .failed(.notFound, _)): break
                case (.bytes(let old), .bytes(let now)) where old == now: break
                default: return .failed(.denied, "File changed")
                }
                let result = Files.write(url.path, data)
                if result == .done { observation = .bytes(data) }
                return result
            default: return .failed(.invalid, "Unknown worksheet path")
            }
        }
    }

    func world() -> World {
        let file: RequestHandler = { request, reply in reply(self.run(request)) }
        return World(handlers: Handlers(table: [0: file, 1: file]), devices: .inert)
    }
}
