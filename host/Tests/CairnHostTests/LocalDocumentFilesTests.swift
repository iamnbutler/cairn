import CairnFrame
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CairnHost

@Suite struct LocalDocumentFilesTests {
    private let fm = FileManager.default

    private func scratch(_ body: (URL) throws -> Void) throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        try body(dir)
    }

    private func paths(_ dir: URL) throws -> (URL, URL) {
        let parent = dir.appendingPathComponent("real")
        let alias = dir.appendingPathComponent("alias")
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: parent)
        return (parent.appendingPathComponent("book"), alias.appendingPathComponent("book"))
    }

    // Negative control. Each session observes the same initial bytes and issues
    // its own request 1. Even a fully ordered schedule loses the first edit.
    @Test func twoWorldsLoseOneEdit() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            try Data([0]).write(to: book)
            let first = World(devices: .inert)
            let second = World(devices: .inert)
            func run(_ world: World, _ id: UInt32, _ request: Request) throws -> Reply {
                let answer = Mutex<Reply?>(nil)
                let ready = DispatchSemaphore(value: 0)
                world.send = { events in
                    guard case let .reply(ticket, reply) = events.first, ticket == id else { return }
                    answer.withLock { $0 = reply }
                    ready.signal()
                }
                world.run([.request(id: id, request)], [])
                try #require(ready.wait(timeout: .now() + 10) == .success)
                return try #require(answer.withLock { $0 })
            }
            #expect(try run(first, 0, .readFile(path: book.path)) == .bytes([0]))
            #expect(try run(second, 0, .readFile(path: alias.path)) == .bytes([0]))
            #expect(try run(first, 1, .writeFile(path: book.path, data: [1])) == .done)
            #expect(try Data(contentsOf: alias) == Data([1]))
            #expect(try run(second, 1, .writeFile(path: alias.path, data: [2])) == .done)
            #expect(try Data(contentsOf: book) == Data([2]))
        }
    }

    private typealias Failure = LocalDocumentFiles.Failure
    private let files = LocalDocumentFiles.shared

    @Test func secondWindowFindsFirstOwner() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            try Data([0]).write(to: book)
            let first = files.begin()
            let second = files.begin()
            defer { files.end(first); files.end(second) }
            let observed = try files.observe(alias, for: first)
            #expect(observed.bytes == [0])
            #expect(throws: Failure.owned(first)) { try files.observe(book, for: second) }
            #expect(throws: Failure.unaccepted) { try files.write([1], to: observed.lease, for: first) }
            let lease = try files.accept(observed.lease, for: first)
            #expect(throws: Failure.stale) { try files.write([2], to: lease, for: second) }
            let receipt = try files.write([1], to: lease, for: first)
            #expect(throws: Failure.owned(first)) { try files.observe(book, for: second) }
            #expect(throws: Failure.stale) { try files.write([2], to: lease, for: first) }
            #expect(try Data(contentsOf: book) == Data([1]))

            // Both the new inode at another path and the old name are held.
            let moved = dir.appendingPathComponent("moved")
            try fm.moveItem(at: book, to: moved)
            #expect(throws: Failure.owned(first)) { try files.observe(moved, for: second) }
            #expect(throws: Failure.owned(first)) { try files.observe(book, for: second) }
            try Data([1]).write(to: book)
            #expect(throws: Failure.owned(first)) { try files.observe(book, for: second) }
            #expect(throws: Failure.changed) { try files.write([2], to: receipt, for: first) }
            files.end(first)
            let next = try files.observe(book, for: second)
            #expect(next.bytes == [1])
            #expect(throws: Failure.stale) { try files.observe(moved, for: first) }
            #expect(throws: Failure.stale) { try files.write([2], to: receipt, for: first) }
        }
    }

    @Test func finderMetadataSurvivesReplacement() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let owner = files.begin()
            defer { files.end(owner) }
            try Data([0]).write(to: book)
            try #require(chmod(book.path, 0o640) == 0)
            let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
            let info = Data([0,0,0,0,0,0,0,0,0,12] + Array(repeating: UInt8(0), count: 22))
            let attributes = ["com.apple.FinderInfo": info, "com.apple.metadata:_kMDItemUserTags": tags,
                              "org.cairn.test": Data([0, 1, 255])]
            for (key, data) in attributes {
                let result = data.withUnsafeBytes { setxattr(book.path, key, $0.baseAddress, data.count, 0, 0) }
                try #require(result == 0)
            }
            let observed = try files.observe(book, for: owner)
            var lease = try files.accept(observed.lease, for: owner)
            for bytes: [UInt8] in [[], [3], [UInt8](repeating: 4, count: 65539)] {
                var before = stat()
                try #require(lstat(book.path, &before) == 0)
                lease = try files.write(bytes, to: lease, for: owner)
                var after = stat()
                try #require(lstat(book.path, &after) == 0)
                #expect(before.st_ino != after.st_ino)
                #expect(before.st_uid == after.st_uid && before.st_gid == after.st_gid)
                #expect(after.st_mode & 0o7777 == 0o640)
                #expect(try Data(contentsOf: book) == Data(bytes))
                for (key, data) in attributes {
                    var copy = Data(count: data.count)
                    let n = copy.withUnsafeMutableBytes { getxattr(book.path, key, $0.baseAddress, $0.count, 0, 0) }
                    #expect(n == data.count)
                    #expect(copy == data)
                }
            }
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["file"])
        }
    }

    @Test func stagedSaveAsKeepsCurrentUntilPromotion() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            let destination = dir.appendingPathComponent("other")
            try Data([1]).write(to: book)
            try Data([2]).write(to: destination)
            let owner = files.begin()
            let next = files.begin()
            defer { files.end(owner); files.end(next) }
            let original = try files.observe(book, for: owner)
            let old = try files.accept(original.lease, for: owner)
            #expect(throws: Failure.owned(owner)) { try files.stage(alias, for: owner, replacing: old) }
            #expect(throws: Failure.stale) { try files.stage(destination, for: owner, replacing: nil) }
            #expect(throws: Failure.busy) { try files.observe(destination, for: owner) }

            let choice = try files.stage(destination, for: owner, replacing: old)
            #expect(choice.bytes == [2])
            #expect(throws: Failure.unaccepted) { try files.write([1], to: choice.lease, for: owner) }
            #expect(throws: Failure.busy) { try files.stage(destination, for: owner, replacing: old) }
            #expect(throws: Failure.owned(owner)) { try files.observe(destination, for: next) }
            try files.release(choice.lease, for: owner)
            let temporary = try files.observe(destination, for: next)
            #expect(throws: Failure.owned(next)) { try files.stage(destination, for: owner, replacing: old) }
            try files.release(temporary.lease, for: next)

            let retry = try files.stage(destination, for: owner, replacing: old)
            #expect(throws: Failure.stale) { try files.release(choice.lease, for: owner) }
            let candidate = try files.accept(retry.lease, for: owner)
            #expect(throws: Failure.unaccepted) { try files.promote(candidate, for: owner) }
            try Data([3]).write(to: destination)
            #expect(throws: Failure.changed) { try files.write([1], to: candidate, for: owner) }
            #expect(throws: Failure.unaccepted) { try files.promote(candidate, for: owner) }
            try files.release(candidate, for: owner)
            #expect(try Data(contentsOf: destination) == Data([3]))
            #expect(try Data(contentsOf: book) == Data([1]))

            // No edits to the source. The app explicitly requests a copy.
            let staged = try files.stage(destination, for: owner, replacing: old)
            let authorized = try files.accept(staged.lease, for: owner)
            #expect(throws: Failure.busy) { try files.write([4], to: old, for: owner) }
            let receipt = try files.write([1], to: authorized, for: owner)
            #expect(throws: Failure.busy) { try files.release(old, for: owner) }
            #expect(throws: Failure.stale) { try files.release(authorized, for: owner) }
            #expect(throws: Failure.stale) { try files.promote(authorized, for: owner) }
            #expect(throws: Failure.stale) { try files.promote(receipt, for: next) }
            #expect(throws: Failure.unaccepted) { try files.write([4], to: receipt, for: owner) }
            #expect(throws: Failure.owned(owner)) { try files.observe(book, for: next) }
            #expect(throws: Failure.owned(owner)) { try files.observe(destination, for: next) }
            let new = try files.promote(receipt, for: owner)
            #expect(throws: Failure.stale) { try files.promote(receipt, for: owner) }
            #expect(throws: Failure.stale) { try files.write([4], to: old, for: owner) }
            #expect(try files.observe(book, for: next).bytes == [1])
            _ = try files.write([5], to: new, for: owner)
            #expect(try Data(contentsOf: destination) == Data([5]))
            #expect(try Data(contentsOf: book) == Data([1]))
        }
    }

    @Test func absentNameAliasesAndUntitledSaveAs() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            let url = book.deletingLastPathComponent().appendingPathComponent("Caf\u{e9}")
            let parent = alias.deletingLastPathComponent()
            let equivalent = parent.appendingPathComponent("Cafe\u{301}")
            let upper = parent.appendingPathComponent("CAFÉ")
            let owner = files.begin()
            let next = files.begin()
            defer { files.end(owner); files.end(next) }
            let staged = try files.stage(url, for: owner, replacing: nil)
            #expect(staged.bytes == nil)
            #expect(throws: Failure.owned(owner)) { try files.observe(equivalent, for: next) }
            let sensitive = pathconf(parent.path, _PC_CASE_SENSITIVE)
            if sensitive == 0 {
                #expect(throws: Failure.owned(owner)) { try files.observe(upper, for: next) }
            } else {
                try #require(sensitive == 1)
                let distinct = try files.observe(upper, for: next)
                try files.release(distinct.lease, for: next)
            }
            let lease = try files.accept(staged.lease, for: owner)
            let receipt = try files.write([], to: lease, for: owner)
            let bound = try files.promote(receipt, for: owner)
            #expect(try Data(contentsOf: equivalent).isEmpty)
            #expect(throws: Failure.owned(owner)) { try files.observe(equivalent, for: next) }
            try files.release(bound, for: owner)
            #expect(try files.observe(equivalent, for: next).bytes == [])
        }
    }

    @Test func refusedReadAndRecheck() throws {
        try scratch { dir in
            let file = dir.appendingPathComponent("book")
            let owner = files.begin()
            defer { files.end(owner) }
            let absent = try files.observe(file, for: owner)
            #expect(throws: Failure.unaccepted) { try files.recheck(absent.lease, for: owner) }
            let allowed = try files.accept(absent.lease, for: owner)
            try Data().write(to: file)
            #expect(throws: Failure.changed) { try files.write([0], to: allowed, for: owner) }
            let empty = try files.reread(allowed, for: owner)
            #expect(empty.bytes == [])
            #expect(throws: Failure.changed) { try files.recheck(empty.lease, for: owner) }
            try fm.removeItem(at: file)
            let restored = try files.recheck(empty.lease, for: owner)
            let written = try files.write([0, 2], to: restored, for: owner)

            // Equal length, same inode, even the same modification date.
            let original = try fm.attributesOfItem(atPath: file.path)
            try Data([0, 3]).write(to: file)
            try fm.setAttributes([.modificationDate: try #require(original[.modificationDate])], ofItemAtPath: file.path)
            #expect(throws: Failure.changed) { try files.write([9], to: written, for: owner) }
            let bad = try files.reread(written, for: owner)
            #expect(bad.bytes == [0, 3])
            #expect(throws: Failure.stale) { try files.accept(written, for: owner) }
            #expect(throws: Failure.unaccepted) { try files.write([9], to: bad.lease, for: owner) }
            #expect(throws: Failure.changed) { try files.recheck(bad.lease, for: owner) }
            #expect(try Data(contentsOf: file) == Data([0, 3]))

            try fm.removeItem(at: file)
            try fm.createDirectory(at: file, withIntermediateDirectories: false)
            #expect(throws: Failure.unsafe) { try files.reread(bad.lease, for: owner) }
            #expect(throws: Failure.unaccepted) { try files.accept(bad.lease, for: owner) }
            try fm.removeItem(at: file)
            try Data([0, 2]).write(to: file)
            #expect(throws: Failure.unaccepted) { try files.write([9], to: bad.lease, for: owner) }
            let checked = try files.recheck(bad.lease, for: owner)
            try Data([8]).write(to: file, options: .atomic)
            let replacement = try files.reread(checked, for: owner)
            let accepted = try files.accept(replacement.lease, for: owner)
            #expect(throws: Failure.stale) { try files.release(replacement.lease, for: owner) }
            _ = try files.write([9], to: accepted, for: owner)
            #expect(try Data(contentsOf: file) == Data([9]))
        }
    }

    @Test func normalizationPrecedesCaseFolding() throws {
        try scratch { dir in
            // U+0345 case-folds to iota. Canonical mark ordering must
            // happen before that transform, while it is still a mark.
            let left = try #require(URL(string: dir.absoluteString + "a%CD%85%CC%80"))
            let right = try #require(URL(string: dir.absoluteString + "a%CC%80%CD%85"))
            let owner = files.begin()
            let next = files.begin()
            defer { files.end(owner); files.end(next) }
            try Data([0]).write(to: left)
            try #require(try Data(contentsOf: right) == Data([0]))
            try fm.removeItem(at: left)
            _ = try files.observe(left, for: owner)
            #expect(throws: Failure.owned(owner)) { try files.observe(right, for: next) }
        }
    }

    @Test func unsafePathsAndLinks() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let link = dir.appendingPathComponent("link")
            let pipe = dir.appendingPathComponent("pipe")
            let missing = dir.appendingPathComponent("no-parent/child")
            let owner = files.begin()
            defer { files.end(owner) }
            try Data([0]).write(to: book)
            try fm.createSymbolicLink(at: link, withDestinationURL: book)
            try #require(mkfifo(pipe.path, 0o600) == 0)
            for url in [link, pipe, dir, try #require(URL(string: "file://remote" + book.path)),
                        try #require(URL(string: book.absoluteString + "%00more")),
                        try #require(URL(string: book.absoluteString + "%2Fchild")),
                        try #require(URL(string: dir.absoluteString + "x/../file")),
                        try #require(URL(string: book.absoluteString + "?query"))] {
                #expect(throws: Failure.unsafe) { try files.observe(url, for: owner) }
            }
            #expect(throws: Failure.io(ENOENT)) { try files.observe(missing, for: owner) }
            try fm.removeItem(at: link)
            try fm.linkItem(at: book, to: link)
            #expect(throws: Failure.unsafe) { try files.observe(book, for: owner) }
            try fm.removeItem(at: link)
            let observation = try files.observe(book, for: owner)
            let lease = try files.accept(observation.lease, for: owner)
            try fm.linkItem(at: book, to: link)
            #expect(throws: Failure.unsafe) { try files.write([1], to: lease, for: owner) }
            try fm.removeItem(at: book)
            try fm.createSymbolicLink(at: book, withDestinationURL: link)
            #expect(throws: Failure.unsafe) { try files.write([1], to: lease, for: owner) }
            #expect(try fm.destinationOfSymbolicLink(atPath: book.path) == link.path)
            #expect(try Data(contentsOf: link) == Data([0]))
        }
    }

    @Test func parentSubstitutionRefusesEvenFirstSave() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            let parent = alias.deletingLastPathComponent()
            let substitute = dir.appendingPathComponent("other")
            try fm.createDirectory(at: substitute, withIntermediateDirectories: false)
            let owner = files.begin()
            defer { files.end(owner) }
            let observation = try files.observe(alias, for: owner)
            let lease = try files.accept(observation.lease, for: owner)
            try fm.removeItem(at: parent)
            try fm.createSymbolicLink(at: parent, withDestinationURL: substitute)
            #expect(throws: Failure.changed) { try files.write([1], to: lease, for: owner) }
            #expect(throws: Failure.changed) { try files.reread(lease, for: owner) }
            #expect(!fm.fileExists(atPath: book.path))
            #expect(try fm.contentsOfDirectory(atPath: substitute.path).isEmpty)
        }
    }

    @Test func movedInodeCannotBeAdoptedFromAnotherOwner() throws {
        try scratch { dir in
            let a = dir.appendingPathComponent("one")
            let b = dir.appendingPathComponent("two")
            let one = files.begin()
            let two = files.begin()
            defer { files.end(one); files.end(two) }
            try Data([0]).write(to: a)
            try Data([0]).write(to: b)
            let first = try files.accept(files.observe(a, for: one).lease, for: one)
            let second = try files.accept(files.observe(b, for: two).lease, for: two)
            try #require(rename(a.path, b.path) == 0)
            #expect(throws: Failure.changed) { try files.write([1], to: first, for: one) }
            #expect(throws: Failure.changed) { try files.write([2], to: second, for: two) }
            #expect(throws: Failure.owned(one)) { try files.reread(second, for: two) }
            #expect(throws: Failure.owned(one)) { try files.recheck(second, for: two) }
            #expect(try Data(contentsOf: b) == Data([0]))
        }
    }

    @Test func permissionFailuresKeepBytes() throws {
        try scratch { dir in
            guard geteuid() != 0 else { return } // root may bypass these checks
            let book = dir.appendingPathComponent("file")
            let owner = files.begin()
            defer { files.end(owner) }
            try Data([3]).write(to: book)
            let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
            try #require(chmod(book.path, 0) == 0)
            defer { chmod(book.path, 0o600) }
            #expect(throws: Failure.io(EACCES)) { try files.write([4], to: lease, for: owner) }
            try #require(chmod(book.path, 0o600) == 0)
            try #require(chmod(dir.path, 0o500) == 0)
            defer { chmod(dir.path, 0o700) }
            #expect(throws: Failure.io(EACCES)) { try files.write([4], to: lease, for: owner) }
            #expect(try Data(contentsOf: book) == Data([3]))
            try #require(chmod(dir.path, 0o700) == 0)
            _ = try files.write([4], to: lease, for: owner)
            #expect(try Data(contentsOf: book) == Data([4]))
        }
    }

    @Test func firstSaveDoesNotClobberLateArrival() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("file")
            let owner = files.begin()
            defer { files.end(owner) }
            let lease = try files.accept(files.observe(url, for: owner).lease, for: owner)
            LocalDocumentPath.$interleave.withValue({ step in
                if step == .beforeRename { // after the last existence check
                    do { try Data([9]).write(to: url, options: .withoutOverwriting) }
                    catch { Issue.record(error) }
                }
            }) {
                #expect(throws: Failure.changed) { try files.write([1], to: lease, for: owner) }
            }
            #expect(try Data(contentsOf: url) == Data([9]))
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["file"])
        }
    }

    @Test func changedWhilePreparingReplacement() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("file")
            let owner = files.begin()
            defer { files.end(owner) }
            try Data([0]).write(to: url)
            let lease = try files.accept(files.observe(url, for: owner).lease, for: owner)
            LocalDocumentPath.$interleave.withValue({ step in
                if step == .prepared {
                    do { try Data([9]).write(to: url) }
                    catch { Issue.record(error) }
                }
            }) {
                #expect(throws: Failure.changed) { try files.write([1], to: lease, for: owner) }
            }
            #expect(try Data(contentsOf: url) == Data([9]))
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["file"])
        }
    }

    @Test func uncertainInstallCannotPromoteOrRetry() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let url = dir.appendingPathComponent("choice")
            let moved = dir.appendingPathComponent("moved")
            let owner = files.begin()
            let other = files.begin()
            defer { files.end(owner); files.end(other) }
            try Data([0]).write(to: book)
            let old = try files.accept(files.observe(book, for: owner).lease, for: owner)
            let choice = try files.stage(url, for: owner, replacing: old)
            let candidate = try files.accept(choice.lease, for: owner)
            LocalDocumentPath.$interleave.withValue({ step in
                if step == .afterRename { #expect(rename(url.path, moved.path) == 0) }
            }) {
                #expect(throws: Failure.uncertain) { try files.write([1], to: candidate, for: owner) }
            }
            #expect(throws: Failure.unaccepted) { try files.write([2], to: candidate, for: owner) }
            #expect(throws: Failure.unaccepted) { try files.promote(candidate, for: owner) }
            for path in [book, url, moved] {
                #expect(throws: Failure.owned(owner)) { try files.observe(path, for: other) }
            }
            try files.release(candidate, for: owner)
            _ = try files.write([3], to: old, for: owner)
            #expect(try Data(contentsOf: moved) == Data([1]))
            #expect(try Data(contentsOf: book) == Data([3]))
        }
    }

    @Test func concurrentOpenAndDuplicateWrite() throws {
        try scratch { dir in
            let (book, alias) = try paths(dir)
            try Data([0]).write(to: book)
            let registry = LocalDocumentFiles.shared
            let owners = [registry.begin(), registry.begin()]
            defer { for owner in owners { registry.end(owner) } }
            let granted = Mutex<[(Int, LocalDocumentFiles.Lease)]>([])
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    let result = try registry.observe(index == 0 ? book : alias, for: owners[index])
                    granted.withLock { $0.append((index, result.lease)) }
                } catch {
                    #expect(error as? Failure == .owned(owners[1 - index]))
                }
            }
            let winners = granted.withLock { $0 }
            try #require(winners.count == 1)
            let (index, observation) = winners[0]
            let owner = owners[index]
            let lease = try registry.accept(observation, for: owner)
            let saved = Mutex<[UInt8]>([])
            DispatchQueue.concurrentPerform(iterations: 2) { n in
                let byte = UInt8(n + 1)
                do {
                    _ = try registry.write([byte], to: lease, for: owner)
                    saved.withLock { $0.append(byte) }
                } catch {
                    #expect(error as? Failure == .stale)
                }
            }
            let successes = saved.withLock { $0 }
            #expect(successes.count == 1)
            #expect(try Data(contentsOf: book) == Data(successes))
        }
    }

    @Test func retirementWaitsForPhysicalWrite() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let registry = LocalDocumentFiles.shared
            let owner = registry.begin()
            let next = registry.begin()
            defer { registry.end(owner); registry.end(next) }
            let lease = try registry.accept(registry.observe(book, for: owner).lease, for: owner)
            let entered = DispatchSemaphore(value: 0)
            let retiring = DispatchSemaphore(value: 0)
            let retired = DispatchSemaphore(value: 0)
            let proceed = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer { done.signal() }
                LocalDocumentPath.$interleave.withValue({ step in
                    if step == .beforeRename {
                        entered.signal()
                        #expect(proceed.wait(timeout: .now() + 10) == .success)
                    }
                }) {
                    do { _ = try registry.write([1], to: lease, for: owner) }
                    catch { Issue.record(error) }
                }
            }
            try #require(entered.wait(timeout: .now() + 10) == .success)
            DispatchQueue.global().async {
                retiring.signal()
                registry.end(owner)
                retired.signal()
            }
            #expect(retiring.wait(timeout: .now() + 10) == .success)
            #expect(retired.wait(timeout: .now() + 0.05) == .timedOut)
            proceed.signal()
            try #require(done.wait(timeout: .now() + 10) == .success)
            try #require(retired.wait(timeout: .now() + 10) == .success)
            #expect(try registry.observe(book, for: next).bytes == [1])
            #expect(throws: Failure.stale) { try registry.write([2], to: lease, for: owner) }
        }
    }

    @Test func perOwnerLimitBeforeReadingOrReplacing() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let large = dir.appendingPathComponent("large")
            let owner = files.begin(maxBytes: 4)
            let other = files.begin(maxBytes: 5)
            defer { files.end(owner); files.end(other) }
            try Data([0, 1]).write(to: book)
            try Data([2, 3, 4, 5, 6]).write(to: large)
            #expect(throws: Failure.tooLarge) { try files.observe(large, for: owner) }
            let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
            #expect(throws: Failure.tooLarge) { try files.stage(large, for: owner, replacing: lease) }
            #expect(try files.observe(large, for: other).bytes == [2, 3, 4, 5, 6])
            #expect(throws: Failure.tooLarge) { try files.write([5, 6, 7, 8, 9], to: lease, for: owner) }
            #expect(try Data(contentsOf: book) == Data([0, 1]))
            try Data(0...8).write(to: book)
            #expect(throws: Failure.changed) { try files.write([9], to: lease, for: owner) }
            #expect(throws: Failure.tooLarge) { try files.reread(lease, for: owner) }
            #expect(throws: Failure.tooLarge) { try files.recheck(lease, for: owner) }
            #expect(try Data(contentsOf: book) == Data(0...8))
            #expect(try Data(contentsOf: large) == Data([2, 3, 4, 5, 6]))
        }
    }

    @Test func uncertainOrdinarySaveRequiresFreshDecision() throws {
        try scratch { dir in
            let book = dir.appendingPathComponent("file")
            let owner = files.begin()
            defer { files.end(owner) }
            try Data([0]).write(to: book)
            let initial = try files.observe(book, for: owner)
            let lease = try files.accept(initial.lease, for: owner)
            LocalDocumentPath.$interleave.withValue({ step in
                if step == .afterRename {
                    do { try Data([2]).write(to: book) }
                    catch { Issue.record(error) }
                }
            }) {
                #expect(throws: Failure.uncertain) { try files.write([1], to: lease, for: owner) }
            }
            #expect(throws: Failure.unaccepted) { try files.write([1], to: lease, for: owner) }
            #expect(throws: Failure.unaccepted) { try files.accept(lease, for: owner) }
            #expect(throws: Failure.changed) { try files.recheck(lease, for: owner) }
            #expect(try Data(contentsOf: book) == Data([2]))
            let actual = try files.reread(lease, for: owner)
            #expect(actual.bytes == [2])
            let authorized = try files.accept(actual.lease, for: owner)
            _ = try files.write([3], to: authorized, for: owner)
            #expect(try Data(contentsOf: book) == Data([3]))
        }
    }

    // Use the Darwin everyone group, without resolving any local account.
    private static func setACL(_ url: URL, _ rule: String?) throws {
        let text = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:"
        let list = try #require(rule.map { acl_from_text(text + $0 + "\n") } ?? acl_init(0))
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        try #require(acl_set_file(url.path, ACL_TYPE_EXTENDED, list) == 0)
    }

    private static func aclText(_ url: URL) throws -> String? {
        guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else {
            let code = errno
            try #require(code == ENOENT && FileManager.default.fileExists(atPath: url.path))
            return nil
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let text = try #require(acl_to_text(acl, nil))
        defer { acl_free(text) }
        return String(cString: text)
    }

    @Test func exactACLDespiteChangedParentInheritance() throws {
        for rule in [nil, "deny,only_inherit,file_inherit:execute", "deny:execute"] {
            try scratch { dir in
                let owner = files.begin()
                defer { files.end(owner) }
                let book = dir.appendingPathComponent("file")
                defer { try? Self.setACL(dir, nil) }
                if let rule, rule.contains("inherit") { try Self.setACL(dir, rule) }
                try Data([1]).write(to: book)
                try #require(chmod(book.path, 0o600) == 0)
                if let rule, !rule.contains("inherit") { try Self.setACL(book, rule) }
                try Self.setACL(dir, rule == nil ? "allow,file_inherit:read" : nil)
                let before = try Self.aclText(book)
                if let rule {
                    try #require(before?.contains("deny") == true && before?.contains("execute") == true)
                    try #require(before?.contains("inherited") == rule.contains("inherit"))
                } else {
                    try #require(before == nil)
                }
                let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
                _ = try files.write([2], to: lease, for: owner)
                let after = try Self.aclText(book)
                #expect(after == before)
                #expect(try Data(contentsOf: book) == Data([2]))
            }
        }
    }

    @Test func deniedOpeningNewStageCleansOnlyThatDirectory() throws {
        try scratch { dir in
            let other = dir.appendingPathComponent(".cairn-unrelated")
            try fm.createDirectory(at: other, withIntermediateDirectories: false)
            let book = dir.appendingPathComponent("book")
            try Data([1]).write(to: book)
            let owner = files.begin()
            defer { files.end(owner) }
            let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
            try Self.setACL(dir, "deny,only_inherit,directory_inherit:read")
            defer { try? Self.setACL(dir, nil) }
            #expect(throws: Failure.io(EACCES)) { try files.write([2], to: lease, for: owner) }
            #expect(try Data(contentsOf: book) == Data([1]))
            #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == [other.lastPathComponent, "book"])
            try Self.setACL(dir, nil)
            _ = try files.write([3], to: lease, for: owner)
            #expect(try Data(contentsOf: book) == Data([3]))
        }
    }

    @Test func firstSaveIsPrivateDespiteParentACL() throws {
        try scratch { dir in
            try Self.setACL(dir, "allow,file_inherit,directory_inherit:read,execute")
            let book = dir.appendingPathComponent("new")
            let owner = files.begin()
            defer { files.end(owner) }
            let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
            _ = try LocalDocumentPath.$interleave.withValue({ step in
                if step == .prepared {
                    do {
                        let folder = try Self.stagingFolder(dir)
                        #expect(try Self.aclText(folder) == nil)
                        let staged = folder.appendingPathComponent("data")
                        #expect(try Self.aclText(staged) == nil)
                        #expect(try Data(contentsOf: staged) == Data([3]))
                    } catch { Issue.record(error) }
                }
            }) { try files.write([3], to: lease, for: owner) }
            var info = stat()
            try #require(lstat(book.path, &info) == 0)
            #expect(info.st_mode & 0o777 == 0o600)
            #expect(try Self.aclText(book) == nil)
            #expect(try Data(contentsOf: book) == Data([3]))
        }
    }

    private static func stagingFolder(_ dir: URL) throws -> URL {
        let children = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        return try #require(children.first { $0.lastPathComponent.hasPrefix(".cairn-") })
    }

    @Test func rejectMismatchedCopyAndLateModeChange() throws {
        for changeSource in [false, true] {
            try scratch { dir in
                let owner = files.begin()
                defer { files.end(owner) }
                let book = dir.appendingPathComponent("file")
                try Data([1]).write(to: book)
                try #require(chmod(book.path, 0o644) == 0)
                let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
                LocalDocumentPath.$interleave.withValue({ step in
                    guard step == .prepared else { return }
                    if changeSource {
                        #expect(chmod(book.path, 0o600) == 0)
                    } else {
                        do {
                            let staged = try Self.stagingFolder(dir)
                            let copy = staged.appendingPathComponent("data")
                            try Self.setACL(copy, "allow:read")
                        } catch { Issue.record(error) }
                    }
                }) {
                    let expected = changeSource ? Failure.changed : .unsafe
                    #expect(throws: expected) { try files.write([2], to: lease, for: owner) }
                }
                var info = stat()
                try #require(lstat(book.path, &info) == 0)
                #expect(info.st_mode & 0o777 == (changeSource ? 0o600 : 0o644))
                #expect(try Self.aclText(book) == nil)
                #expect(try Data(contentsOf: book) == Data([1]))
                #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["file"])
            }
        }
    }

    @Test func absentCyrillicAliases() throws {
        try scratch { dir in
            guard pathconf(dir.path, _PC_CASE_SENSITIVE) == 0 else { return }
            let owner = files.begin()
            defer { files.end(owner) }
            for value in 0x1C80...0x1C88 {
                let next = files.begin()
                defer { files.end(next) }
                let letter = String(try #require(Unicode.Scalar(value)))
                let a = dir.appendingPathComponent(letter)
                let b = dir.appendingPathComponent(letter.uppercased())
                try Data([1]).write(to: a)
                try #require(try Data(contentsOf: b) == Data([1]))
                try fm.removeItem(at: a)
                let seen = try files.observe(a, for: owner)
                #expect(throws: Failure.owned(owner)) { try files.stage(b, for: next, replacing: nil) }
                try files.release(seen.lease, for: owner)
            }
        }
    }

    @Test func deniedCleanupLeavesPrivateEmptyPayload() throws {
        guard geteuid() != 0 else { return }
        try scratch { dir in
            let owner = files.begin()
            defer { files.end(owner) }
            let book = dir.appendingPathComponent("file")
            try Data([1]).write(to: book)
            try #require(chmod(book.path, 0o644) == 0)
            try Self.setACL(book, "allow:read")
            let lease = try files.accept(files.observe(book, for: owner).lease, for: owner)
            LocalDocumentPath.$interleave.withValue({ step in
                guard step == .beforeRename else { return }
                do {
                    let folder = try Self.stagingFolder(dir)
                    #expect(chmod(folder.path, 0o500) == 0)
                    #expect(chmod(dir.path, 0o500) == 0)
                } catch { Issue.record(error) }
            }) {
                #expect(throws: Failure.io(EACCES)) { try files.write([2], to: lease, for: owner) }
            }
            try #require(chmod(dir.path, 0o700) == 0)
            let folder = try Self.stagingFolder(dir)
            defer { chmod(folder.path, 0o700) }
            let file = folder.appendingPathComponent("data")
            for item in [folder, file] {
                var info = stat()
                try #require(lstat(item.path, &info) == 0)
                #expect(info.st_mode & 0o077 == 0)
                #expect(try Self.aclText(item) == nil)
            }
            #expect(try Data(contentsOf: file).isEmpty)
            #expect(try Data(contentsOf: book) == Data([1]))
        }
    }
}
