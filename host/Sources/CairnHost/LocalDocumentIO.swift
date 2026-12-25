import Darwin
import Foundation

/// Physical I/O for LocalDocumentFiles. Only used inside its process lock.
struct LocalDocumentPath {
    private typealias Failure = LocalDocumentFiles.Failure

    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    // Keep the objects alive across unlink and replacement. Inode numbers by
    // themselves would be vulnerable to reuse.
    final class Handle {
        let fd: Int32
        let id: Identity

        init(_ fd: Int32) throws {
            guard fd >= 0 else { throw Failure.io(errno) }
            var info = stat()
            guard fstat(fd, &info) == 0 else {
                let code = errno
                close(fd)
                throw Failure.io(code)
            }
            self.fd = fd
            id = Identity(info)
        }

        deinit { close(fd) }

        func info() throws -> stat {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw Failure.io(errno) }
            return info
        }
    }

    struct Snapshot {
        let file: Handle?
        let bytes: [UInt8]?
        var id: Identity? { file?.id }
    }

    private let parent: String
    private let directory: Handle
    private let name: String
    private let key: String
    private let maxBytes: UInt32

    init(_ url: URL, maxBytes: UInt32) throws {
        self.maxBytes = maxBytes
        guard url.isFileURL, url.baseURL == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              (parts.host ?? "").isEmpty, parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              let path = parts.percentEncodedPath.removingPercentEncoding,
              path.utf8.first == 47, !path.utf8.contains(0) else { throw Failure.unsafe }
        // Split on bytes. A combining mark can share a Character with '/'.
        let components = path.utf8.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard let leaf = components.last,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "..namedfork" })
        else { throw Failure.unsafe }
        parent = "/" + components.dropLast().joined(separator: "/")
        name = leaf
        directory = try Handle(open(parent, O_DIRECTORY | O_RDONLY | O_CLOEXEC))
        var volume = statfs()
        guard fstatfs(directory.fd, &volume) == 0 else { throw Failure.io(errno) }
        let localAPFS = withUnsafeBytes(of: volume.f_fstypename) { $0.starts(with: "apfs\0".utf8) }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, localAPFS else { throw Failure.unsafe }
        let sensitive = fpathconf(directory.fd, _PC_CASE_SENSITIVE)
        guard sensitive >= 0 else { throw Failure.unsafe }
        // Canonically order marks before folding (U+0345 becomes a letter).
        let normalized = leaf.decomposedStringWithCanonicalMapping
        key = sensitive == 0 ? normalized.folding(options: .caseInsensitive, locale: nil) : normalized
    }

    func sameName(as other: Self) -> Bool {
        directory.id == other.directory.id && key == other.key
    }

    private func checkParent() throws {
        var info = stat()
        guard stat(parent, &info) == 0 else { throw Failure.io(errno) }
        guard Identity(info) == directory.id else { throw Failure.changed }
    }

    private func inspect(_ leaf: String) throws -> stat? {
        var info = stat()
        if fstatat(directory.fd, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw Failure.io(errno)
    }

    func identity() throws -> Identity? {
        try checkParent()
        return try inspect(name).map(Identity.init)
    }

    private func validate(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), info.st_mode & 0o7000 == 0 else { throw Failure.unsafe }
    }

    func read(expected: Identity?, verifying: [UInt8]? = nil, writable: Bool = false) throws -> Snapshot {
        try checkParent()
        guard let found = try inspect(name) else {
            guard expected == nil else { throw Failure.changed }
            return Snapshot(file: nil, bytes: nil)
        }
        try validate(found)
        guard Identity(found) == expected else { throw Failure.changed }
        let flags = (writable ? O_RDWR : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let file = try Handle(openat(directory.fd, name, flags))
        let before = try file.info()
        try validate(before)
        guard file.id == expected else { throw Failure.changed }
        guard before.st_size >= 0, before.st_size <= maxBytes else { throw Failure.tooLarge }
        if let verifying, before.st_size != verifying.count { throw Failure.changed }
        // During a write compare in chunks against bytes already held by the
        // caller. Only a fresh observation needs another whole-file buffer.
        var bytes = [UInt8]()
        var offset = 0
        var block = [UInt8](repeating: 0, count: min(65536, Int(before.st_size) + 1))
        while true {
            let n = block.withUnsafeMutableBytes { Darwin.read(file.fd, $0.baseAddress, $0.count) }
            guard n >= 0 else { throw Failure.io(errno) }
            if n == 0 { break }
            guard offset + n <= before.st_size else { throw Failure.changed }
            if let verifying {
                guard block.prefix(n).elementsEqual(verifying[offset..<(offset + n)]) else { throw Failure.changed }
            } else {
                bytes.append(contentsOf: block.prefix(n))
            }
            offset += n
        }
        let after = try file.info()
        try validate(after)
        guard offset == before.st_size, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              try identity() == expected else { throw Failure.changed }
        return Snapshot(file: file, bytes: verifying ?? bytes)
    }

    private func copyMetadata(from source: Handle, to temp: Handle) throws {
        let original = try source.info()
        guard fcopyfile(source.fd, temp.fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
              futimes(temp.fd, nil) == 0 else { throw Failure.io(errno) }
        let copy = try temp.info()
        guard copy.st_uid == original.st_uid, copy.st_gid == original.st_gid,
              copy.st_mode == original.st_mode else { throw Failure.unsafe }
        for attr in ["com.apple.FinderInfo", "com.apple.metadata:_kMDItemUserTags"] {
            guard try attribute(attr, source) == attribute(attr, temp) else { throw Failure.unsafe }
        }
    }

    private func attribute(_ name: String, _ file: Handle) throws -> [UInt8]? {
        let count = fgetxattr(file.fd, name, nil, 0, 0, 0)
        if count < 0 && errno == ENOATTR { return nil }
        guard count >= 0 else { throw Failure.io(errno) }
        var bytes = [UInt8](repeating: 0, count: count)
        let n = bytes.withUnsafeMutableBytes { fgetxattr(file.fd, name, $0.baseAddress, count, 0, 0) }
        guard n >= 0 else { throw Failure.io(errno) }
        guard n == count else { throw Failure.changed }
        return bytes
    }

    // Test-only interleavings on the calling task, never a process-wide hook.
    enum Step { case prepared, beforeRename, afterRename }
    @TaskLocal static var interleave: (@Sendable (Step) -> Void)?

    func replace(_ baseline: Snapshot, with bytes: [UInt8]) throws -> (snapshot: Snapshot, confirmed: Bool) {
        guard bytes.count <= maxBytes else { throw Failure.tooLarge }
        let source = try read(expected: baseline.id, verifying: baseline.bytes, writable: true)

        let fd = directory.fd
        let scratch = ".cairn-" + UUID().uuidString
        let temp = try Handle(openat(fd, scratch, O_CREAT | O_EXCL | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600))
        var installed = false
        defer {
            if !installed, let found = try? inspect(scratch), Identity(found) == temp.id {
                unlinkat(fd, scratch, 0)
            }
        }
        try bytes.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(temp.fd, start + offset, buffer.count - offset)
                guard n > 0 else { throw Failure.io(n == 0 ? EIO : errno) }
                offset += n
            }
        }
        if let file = source.file { try copyMetadata(from: file, to: temp) }
        guard fsync(temp.fd) == 0 else { throw Failure.io(errno) }

        Self.interleave?(.prepared)
        guard let ready = try inspect(scratch), Identity(ready) == temp.id else { throw Failure.changed }
        try validate(ready)
        _ = try read(expected: baseline.id, verifying: baseline.bytes, writable: true)
        // Pinned directory on both sides. Only a first save has a kernel
        // no-clobber guarantee. Existing files require cooperative writers.
        let flags = RENAME_NOFOLLOW_ANY | (baseline.id == nil ? RENAME_EXCL : 0)
        Self.interleave?(.beforeRename)
        guard renameatx_np(fd, scratch, fd, name, UInt32(flags)) == 0 else {
            if errno == EEXIST { throw Failure.changed }
            throw Failure.io(errno)
        }
        installed = true
        Self.interleave?(.afterRename)
        let snapshot = Snapshot(file: temp, bytes: bytes)
        let observed = try? read(expected: temp.id, verifying: bytes)
        return (snapshot, observed != nil)
    }
}
