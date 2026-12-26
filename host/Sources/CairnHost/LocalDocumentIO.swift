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

    // Foundation's standardizedFileURL can drop /private only once the
    // leaf exists. Parse the same literal bytes before and after creation.
    static func literalName(_ url: URL, directory: Bool = false) throws -> (parent: String, name: String) {
        guard url.isFileURL, url.baseURL == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              (parts.host ?? "").isEmpty, parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              let path = parts.percentEncodedPath.removingPercentEncoding,
              path.utf8.first == 47, !path.utf8.contains(0) else { throw Failure.unsafe }
        // Split on bytes. A combining mark can share a Character with '/'.
        var components = path.utf8.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        if directory && components.last == "" { components.removeLast() }
        guard let leaf = components.last,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "..namedfork" })
        else { throw Failure.unsafe }
        return ("/" + components.dropLast().joined(separator: "/"), leaf)
    }

    init(_ url: URL, maxBytes: UInt32, noFollowParent: Bool = false) throws {
        self.maxBytes = maxBytes
        let (parent, leaf) = try Self.literalName(url)
        self.parent = parent
        name = leaf
        let flags = O_DIRECTORY | O_RDONLY | O_CLOEXEC | (noFollowParent ? O_NOFOLLOW_ANY : 0)
        directory = try Handle(open(parent, flags))
        var volume = statfs()
        guard fstatfs(directory.fd, &volume) == 0 else { throw Failure.io(errno) }
        let localAPFS = withUnsafeBytes(of: volume.f_fstypename) { $0.starts(with: "apfs\0".utf8) }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, localAPFS else { throw Failure.unsafe }
        let sensitive = fpathconf(directory.fd, _PC_CASE_SENSITIVE)
        guard sensitive >= 0 else { throw Failure.unsafe }
        // Canonically order marks before folding (U+0345 becomes a letter).
        let normalized = leaf.decomposedStringWithCanonicalMapping
        if sensitive == 0 {
            // Foundation's fold misses these historic Cyrillic forms that
            // APFS equates with their modern capitals. Fold via those capitals.
            let mapped = normalized.unicodeScalars.map { scalar in
                (0x1C80...0x1C88).contains(scalar.value) ? scalar.properties.uppercaseMapping : String(scalar)
            }.joined()
            key = mapped.folding(options: .caseInsensitive, locale: nil)
        } else {
            key = normalized
        }
    }

    func sameName(as other: Self) -> Bool {
        directory.id == other.directory.id && key == other.key
    }

    private func checkParent() throws {
        var info = stat()
        guard stat(parent, &info) == 0 else { throw Failure.io(errno) }
        guard Identity(info) == directory.id else { throw Failure.changed }
    }

    private func inspect(_ leaf: String, in folder: Handle? = nil) throws -> stat? {
        var info = stat()
        if fstatat((folder ?? directory).fd, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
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
        if let verifying, before.st_size != verifying.count { throw Failure.changed }
        guard before.st_size >= 0, before.st_size <= maxBytes else { throw Failure.tooLarge }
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

    // The external ACL representation preserves entry order, permissions
    // and flags (including inherited). Compare the bytes, not account names.
    private func acl(_ file: Handle, copyingTo target: Handle? = nil) throws -> [UInt8]? {
        guard let list = acl_get_fd(file.fd) else {
            if errno == ENOENT { return nil } // no extended ACL on this fd
            throw Failure.io(errno)
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        let size = acl_size(list)
        guard size > 0 else { throw Failure.unsafe }
        var bytes = [UInt8](repeating: 0, count: size)
        let n = bytes.withUnsafeMutableBytes { acl_copy_ext($0.baseAddress, list, size) }
        guard n == size else { throw Failure.unsafe }
        if let target, acl_set_fd(target.fd, list) != 0 { throw Failure.io(errno) }
        return bytes
    }

    private func clearACL(_ file: Handle) throws {
        guard let empty = acl_init(0) else { throw Failure.io(errno) }
        defer { acl_free(UnsafeMutableRawPointer(empty)) }
        guard acl_set_fd(file.fd, empty) == 0 else { throw Failure.io(errno) }
        guard try acl(file) == nil else { throw Failure.unsafe }
    }

    private struct Metadata: Equatable {
        let uid: uid_t
        let gid: gid_t
        let mode: mode_t
        let acl: [UInt8]?
        let finderInfo: [UInt8]?
        let tags: [UInt8]?
    }

    private func metadata(_ file: Handle) throws -> Metadata {
        let info = try file.info()
        return try Metadata(uid: info.st_uid, gid: info.st_gid, mode: info.st_mode,
                            acl: acl(file), finderInfo: attribute("com.apple.FinderInfo", file),
                            tags: attribute("com.apple.metadata:_kMDItemUserTags", file))
    }

    private func copyMetadata(from source: Handle, to temp: Handle) throws {
        // COPYFILE_ACL can discard inherited entries and retain permissions
        // from the destination. Install the complete original separately.
        let flags = copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR)
        guard fcopyfile(source.fd, temp.fd, nil, flags) == 0,
              futimes(temp.fd, nil) == 0 else { throw Failure.io(errno) }
        _ = try acl(source, copyingTo: temp)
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

        let original = try source.file.map(metadata)

        // A 0600 sibling alone can still inherit an everyone-read ACL. Remove
        // inheritance from an empty directory before creating the payload.
        let fd = directory.fd
        let scratch = ".cairn-" + UUID().uuidString
        guard mkdirat(fd, scratch, 0o700) == 0 else { throw Failure.io(errno) }
        // A deny-list ACL may allow mkdir but deny opening its child.
        // Pin the new entry before open. Only try rmdir on this exact empty directory.
        guard let created = try inspect(scratch), created.st_mode & S_IFMT == S_IFDIR,
              created.st_uid == geteuid() else { throw Failure.unsafe }
        let folder: Handle
        do {
            folder = try Handle(openat(fd, scratch, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC))
        } catch {
            if let found = try? inspect(scratch), Identity(found) == Identity(created) {
                unlinkat(fd, scratch, AT_REMOVEDIR)
            }
            throw error
        }
        guard folder.id == Identity(created) else { throw Failure.changed }
        defer {
            if let found = try? inspect(scratch), Identity(found) == folder.id {
                unlinkat(fd, scratch, AT_REMOVEDIR)
            }
        }
        try clearACL(folder)
        let privateDir = try folder.info()
        guard privateDir.st_uid == geteuid(), privateDir.st_mode & 0o777 == 0o700 else { throw Failure.unsafe }

        let temp = try Handle(openat(folder.fd, "data", O_CREAT | O_EXCL | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600))
        var installed = false
        defer {
            if !installed {
                // Even if deletion has been denied, try to leave no payload.
                _ = ftruncate(temp.fd, 0)
                _ = fchmod(temp.fd, 0o600)
                try? clearACL(temp)
                if let found = try? inspect("data", in: folder), Identity(found) == temp.id {
                    unlinkat(folder.fd, "data", 0)
                }
            }
        }
        let initial = try metadata(temp)
        guard initial.uid == geteuid(), initial.mode & 0o7777 == 0o600, initial.acl == nil else {
            throw Failure.unsafe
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
        guard let ready = try inspect("data", in: folder), Identity(ready) == temp.id else {
            throw Failure.changed
        }
        try validate(ready)
        _ = try read(expected: baseline.id, verifying: baseline.bytes, writable: true)
        // Pinned directory on both sides. Only a first save has a kernel
        // no-clobber guarantee. Existing files require cooperative writers.
        let flags = RENAME_NOFOLLOW_ANY | (baseline.id == nil ? RENAME_EXCL : 0)
        Self.interleave?(.beforeRename)
        guard try source.file.map(metadata) == original else { throw Failure.changed }
        guard try metadata(temp) == (original ?? initial) else { throw Failure.unsafe }
        guard renameatx_np(folder.fd, "data", fd, name, UInt32(flags)) == 0 else {
            if errno == EEXIST { throw Failure.changed }
            throw Failure.io(errno)
        }
        installed = true
        Self.interleave?(.afterRename)
        let snapshot = Snapshot(file: temp, bytes: bytes)
        let observed = try? read(expected: temp.id, verifying: bytes)
        let installedMetadata = try? metadata(temp)
        return (snapshot, observed != nil && installedMetadata == (original ?? initial))
    }
}

extension LocalDocumentPath {
    /// Recovery has stricter permissions than explicitly opened files. Pin
    /// the store and its generation across read, replace and unlink.
    static func requirePrivate(_ file: Handle, mode: mode_t) throws {
        let info = try file.info()
        guard info.st_uid == geteuid(), info.st_mode & 0o7777 == mode else { throw Failure.unsafe }
        if let list = acl_get_fd(file.fd) {
            acl_free(UnsafeMutableRawPointer(list))
            throw Failure.unsafe
        }
        guard errno == ENOENT else { throw Failure.unsafe }
    }

    func privateSnapshot(in folder: Handle, matching expected: Snapshot?) throws -> Snapshot {
        guard directory.id == folder.id else { throw Failure.changed }
        try Self.requirePrivate(folder, mode: 0o700)
        let id = try identity()
        if let expected, expected.id != id { throw Failure.changed }
        let current = try read(expected: id, verifying: expected?.bytes)
        if let file = current.file { try Self.requirePrivate(file, mode: 0o600) }
        return current
    }

    func removePrivate(in folder: Handle, matching expected: Snapshot) throws {
        let pinned = try privateSnapshot(in: folder, matching: expected)
        guard pinned.file != nil else { return }
        guard unlinkat(directory.fd, name, 0) == 0 else { throw Failure.io(errno) }
    }
}
