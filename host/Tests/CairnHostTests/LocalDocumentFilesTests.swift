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
}
