import Foundation
import Testing
@testable import CairnTool

@Suite struct ManifestTests {
    @Test func parsesAndRendersAgain() throws {
        let text = """
            # Yap's manifest
            [package]
            name = "yap"
            version = "0.1.0-rc.2"
            description = "Dictation: \\"hold\\" and talk"
            license = "MIT"
            libs = ["Yap", "YapAbi"]  # both linked

            [dependencies]
            cairn = "^0.1.0"
            """
        let m = try Manifest.parse(text)
        #expect(m.name == "yap")
        #expect(m.version == "0.1.0-rc.2")
        #expect(m.description == "Dictation: \"hold\" and talk")
        #expect(m.libs == ["Yap", "YapAbi"])
        #expect(m.lean == "lean" && m.swift == "." && m.claims == "claims.lock")
        #expect(m.dependencies.map(\.name) == ["cairn"])
        #expect(try Manifest.parse(m.render()) == m)
    }

    @Test(arguments: [
        ("[package]\nname = \"a\"\nversion = \"0.1.0\"\nedition = \"2\"\n", "unknown key `edition`"),
        ("[package]\nname = \"a\"\nversion = \"0.1.0\"\n[registry]\n", "unknown table [registry]"),
        ("[package]\nname = \"Yap\"\nversion = \"0.1.0\"\n", "isn't a package name"),
        ("[package]\nname = \"a\"\nversion = \"0.1.0+build\"\n", "isn't a version"),
        ("[package]\nname = \"a\"\nversion = \"0.1.0\"\n[dependencies]\ncairn = \"latest\"\n", "isn't a version range"),
        ("[package]\nname = \"a\"\nname = \"b\"\n", "appears twice"),
        ("[package]\nname = 'a'\n", "values are"),
        ("name = \"a\"\n", "before any [table]"),
    ])
    func refuses(_ text: String, _ message: String) {
        #expect {
            _ = try Manifest.parse(text)
        } throws: { error in
            (error as? CairnError)?.description.contains(message) == true
        }
    }

    /// `kind`, as Cargo has it: a manifest from before kinds is a lib, and render writes it.
    @Test func kindIsLibOrBin() throws {
        let old = try Manifest.parse("[package]\nname = \"a\"\nversion = \"0.1.0\"\n")
        #expect(old.kind == .lib)
        #expect(old.render().contains("version = \"0.1.0\"\nkind = \"lib\"\n"))
        let app = try Manifest.parse("[package]\nname = \"yap\"\nversion = \"0.1.0\"\nkind = \"bin\"\n")
        #expect(app.kind == .bin)
        #expect(try Manifest.parse(app.render()) == app)
        #expect(app != old)
        #expect {
            _ = try Manifest.parse("[package]\nname = \"a\"\nversion = \"0.1.0\"\nkind = \"app\"\n")
        } throws: { error in
            (error as? CairnError)?.description == "cairn.toml: `kind` is \"lib\" or \"bin\", not \"app\""
        }
    }

    @Test func requireAddsOrUpdates() {
        var m = Manifest(name: "yap", version: "0.1.0")
        m.require("cairn", "^0.1.0")
        m.require("other", "^1.0.0")
        m.require("cairn", "^0.2.0")
        #expect(m.dependencies.map { "\($0.name) \($0.range)" } == ["cairn ^0.2.0", "other ^1.0.0"])
    }
}

@Suite struct LakefileTests {
    @Test func leanNameScopeAndRequire() {
        var lake = Lakefile(format: .lean, text: """
            import Lake
            open Lake DSL

            package yap where
              leanOptions := #[⟨`weak.cairn.claims.scope, "yap"⟩]

            require cairn from git "https://github.com/iamnbutler/cairn" @ "v0.1.0" / "lean"

            lean_lib Yap
            """)
        #expect(lake.name == "yap")
        #expect(lake.scope == "yap")
        lake.require("cairn", owner: "iamnbutler", range: "^0.1.0")
        #expect(lake.text.contains("require \"iamnbutler\" / \"cairn\" @ \"^0.1.0\"\n"))
        #expect(!lake.text.contains("from git"))
        lake.require("extra", owner: "iamnbutler", range: "^1.0.0")
        #expect(lake.text.contains("@ \"^0.1.0\"\nrequire \"iamnbutler\" / \"extra\" @ \"^1.0.0\"\n"))
    }

    @Test func leanRequireAfterPackageBlock() {
        var lake = Lakefile(format: .lean, text: "import Lake\nopen Lake DSL\n\npackage «my_app» where\n  version := v!\"0.1.0\"\n\nlean_lib MyApp\n")
        #expect(lake.name == "my_app")
        #expect(lake.scope == nil)
        lake.require("cairn", owner: "o", range: "^0.1.0")
        #expect(lake.text == "import Lake\nopen Lake DSL\n\npackage «my_app» where\n  version := v!\"0.1.0\"\n\nrequire \"o\" / \"cairn\" @ \"^0.1.0\"\n\nlean_lib MyApp\n")
    }

    @Test func tomlRequire() {
        var lake = Lakefile(format: .toml, text: """
            name = "hello"
            defaultTargets = ["Hello"]

            [[require]]
            name = "cairn"
            scope = "old"
            version = "^0.1.0"

            [[lean_lib]]
            name = "Hello"
            """)
        #expect(lake.name == "hello")
        lake.require("cairn", owner: "carl", range: "^0.2.0")
        #expect(lake.text.contains("[[require]]\nname = \"cairn\"\nscope = \"carl\"\nversion = \"^0.2.0\"\n\n[[lean_lib]]"))
        lake.require("yap", owner: "carl", range: "^0.1.0")
        #expect(lake.text.hasSuffix("\n[[require]]\nname = \"yap\"\nscope = \"carl\"\nversion = \"^0.1.0\"\n"))
    }
}

@Suite struct PublishTests {
    @Test func framesLittleEndianSections() {
        let body = Publish.frame([Data([1, 2, 3]), Data(), Data([9])])
        #expect(Array(body) == [3, 0, 0, 0, 1, 2, 3, 0, 0, 0, 0, 1, 0, 0, 0, 9])
    }

    /// Five sections, and the last, docs, empty: the registry builds docs from source and
    /// refuses a publish that carries any (nextpm#23).
    @Test func bodySendsNoDocs() throws {
        let metadata = Publish.Metadata(
            name: "hello", version: "1.0.0", kind: "lib", revision: String(repeating: "a", count: 40), toolchain: "leanprover/lean4:v4.35.0",
            description: nil, license: nil, lean: "lean", libs: ["Hello"], dependencies: [:], readme: nil)
        let body = Array(try Publish.body(metadata: metadata, pack: Data([1]), index: Data([2, 2]), claims: Data([3, 3, 3])))
        var sections: [[UInt8]] = []
        var at = 0
        while at < body.count {
            let size = body[at..<at + 4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            sections.append(Array(body[at + 4..<at + 4 + size]))
            at += 4 + size
        }
        #expect(sections.count == 5)
        #expect(sections[1...3] == [[1], [2, 2], [3, 3, 3]])
        #expect(sections[4].isEmpty)
    }

    /// The claims export is a sixth section, sent only when there is one: a registry from before
    /// it takes exactly five.
    @Test func bodySendsTheClaimsExportAsASixthSection() throws {
        let metadata = Publish.Metadata(
            name: "hello", version: "1.0.0", kind: "lib", revision: String(repeating: "a", count: 40), toolchain: "t",
            description: nil, license: nil, lean: "lean", libs: ["Hello"], dependencies: [:], readme: nil)
        func sections(_ body: Data) -> [[UInt8]] {
            let bytes = Array(body)
            var out: [[UInt8]] = []
            var at = 0
            while at < bytes.count {
                let size = bytes[at..<at + 4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
                out.append(Array(bytes[at + 4..<at + 4 + size]))
                at += 4 + size
            }
            return out
        }
        let export = Data(#"{"scope":"hello","claims":[]}"#.utf8)
        let six = sections(try Publish.body(metadata: metadata, pack: Data([1]), index: Data([2]), claims: Data([3]), export: export))
        #expect(six.count == 6)
        #expect(six[4].isEmpty)
        #expect(six[5] == Array(export))
        #expect(sections(try Publish.body(metadata: metadata, pack: Data([1]), index: Data([2]), claims: Data([3]))).count == 5)
    }

    /// A registry says in config.json whether it takes the export; one that says nothing doesn't.
    @Test func configSaysWhetherTheRegistryTakesTheExport() throws {
        let old = try JSONDecoder().decode(Registry.Config.self, from: Data(#"{"kind":"cairn","api":"a","git":"g","registry":"r"}"#.utf8))
        #expect(!old.takes(Publish.exportSection))
        let new = try JSONDecoder().decode(Registry.Config.self, from: Data(
            #"{"kind":"cairn","api":"a","git":"g","registry":"r","publish":{"sections":["metadata","pack","index","claims.lock","docs","claims.json"]}}"#.utf8))
        #expect(new.takes(Publish.exportSection))
    }

    /// The metadata says the package's kind, so the registry can refuse a dependency on an app.
    @Test func metadataSendsKind() throws {
        let metadata = Publish.Metadata(
            name: "yap", version: "0.1.0", kind: "bin", revision: String(repeating: "a", count: 40), toolchain: "t",
            description: nil, license: nil, lean: "lean", libs: ["Yap"], dependencies: ["cairn": "^0.1.0"], readme: nil)
        let body = try Publish.body(metadata: metadata, pack: Data(), index: Data(), claims: Data())
        let size = Int(body[0]) | Int(body[1]) << 8 | Int(body[2]) << 16 | Int(body[3]) << 24
        let json = String(decoding: body[4..<4 + size], as: UTF8.self)
        #expect(json.contains("\"kind\":\"bin\""))
        #expect(json.contains("\"swift\":false"))
    }

    /// The metadata says whether the version has a Swift package, so the site prints a
    /// Package.swift line only for one that does.
    @Test func metadataSendsSwift() throws {
        var metadata = Publish.Metadata(
            name: "cairn", version: "0.2.0", kind: "lib", revision: String(repeating: "a", count: 40), toolchain: "t",
            description: nil, license: nil, lean: "lean", libs: ["Cairn"], dependencies: [:], readme: nil)
        metadata.swift = true
        let body = try Publish.body(metadata: metadata, pack: Data(), index: Data(), claims: Data())
        let size = Int(body[0]) | Int(body[1]) << 8 | Int(body[2]) << 16 | Int(body[3]) << 24
        #expect(String(decoding: body[4..<4 + size], as: UTF8.self).contains("\"swift\":true"))
        #expect(Publish.swiftManifest(".") == "Package.swift")
        #expect(Publish.swiftManifest("./") == "Package.swift")
        #expect(Publish.swiftManifest("app") == "app/Package.swift")
        #expect(Publish.swiftManifest("./app/") == "app/Package.swift")
    }

    @Test func artifactsFromOutputs() {
        let outputs = "\"2026-03-17\"\n[\"55b6cf8474f10fe7\",\"7526447641c97ec1.ltar\"]\n"
        #expect(Publish.artifacts(outputs) == ["55b6cf8474f10fe7", "7526447641c97ec1"])
    }

    @Test func platform() {
        #expect(Publish.platform("Lean (version 4.35.0, arm64-apple-darwin24.6.0, commit abc, Release)") == "arm64-apple-darwin24.6.0")
    }


    @Test(arguments: [("0.1.0", true), ("0.1.0-rc.1", true), ("01.0.0", false), ("0.1", false), ("0.1.0+b", false)])
    func versions(_ text: String, _ ok: Bool) {
        #expect(Names.version(text) == ok)
    }
}

/// `cairn build`'s link step (bin/cairn-link) and the libraries a dependency contributes.
@Suite struct LinkTests {
    func project(_ text: String) throws -> Project {
        Project(root: URL(filePath: "/work/app"), manifest: try Manifest.parse(text))
    }

    /// An app links its own `libs` with Cairn's cairn-link; cairn-link adds its dependencies'.
    /// A lib that isn't an app (`YapCore`) goes into the app's archive.
    @Test func appLinksItsLibs() throws {
        let app = try project("[package]\nname = \"yap\"\nversion = \"0.1.0\"\nkind = \"bin\"\nlibs = [\"Yap\", \"YapCore\"]\n")
        #expect(app.links)
        #expect(try Project.pick(app: nil, among: ["Yap"]) == "Yap")
        #expect(app.linkCommand(app: "Yap", apps: ["Yap"]) == ["/work/app/lean/.lake/packages/cairn/bin/cairn-link",
                                    "--lib", "Yap", "--lib", "YapCore", "--out", "/work/app/.cairn/lib/libyap.a"])
    }

    /// A package of several apps (cairn#173, cairn_examples) links one at a time, `--app`, into
    /// an archive of its own, with the libs that aren't apps.
    @Test func severalApps() throws {
        let pkg = try project("[package]\nname = \"cairn_examples\"\nversion = \"0.1.0\"\nkind = \"bin\"\nlibs = [\"Counter\", \"Shared\", \"Todo\"]\n")
        let apps = ["Counter", "Todo"]
        #expect(try Project.pick(app: "Todo", among: apps) == "Todo")
        #expect(throws: CairnError("this package has several apps (Counter, Todo); pick one with --app")) {
            try Project.pick(app: nil, among: apps)
        }
        #expect(throws: CairnError("`Shared` isn't an app of this package; its apps (the `libs` that define cairn_app_init) are Counter, Todo")) {
            try Project.pick(app: "Shared", among: apps)
        }
        #expect(throws: CairnError("no library in cairn.toml's `libs` defines cairn_app_init, an app's exports (docs/runtime.md)")) {
            try Project.pick(app: nil, among: [])
        }
        #expect(pkg.linked(app: "Todo", apps: apps) == ["Shared", "Todo"])
        #expect(pkg.linkCommand(app: "Todo", apps: apps) == ["/work/app/lean/.lake/packages/cairn/bin/cairn-link",
                                    "--lib", "Shared", "--lib", "Todo", "--out", "/work/app/.cairn/lib/libcairn_examples_todo.a"])
        #expect(pkg.archive(app: "Counter", apps: ["Counter"]).lastPathComponent == "libcairn_examples.a")
    }

    /// Each app's executable: the only one, the one named after the app, or `Cairn<App>`.
    @Test func productForApp() throws {
        #expect(try SwiftPackage.product(for: "Counter", among: ["Host"]) == "Host")
        #expect(try SwiftPackage.product(for: "Counter", among: ["CairnCounter", "CairnTodo"]) == "CairnCounter")
        #expect(try SwiftPackage.product(for: "Todo", among: ["Todo", "CairnTodo"]) == "Todo")
        #expect(throws: CairnError.self) { try SwiftPackage.product(for: nil, among: ["A", "B"]) }
        #expect(throws: CairnError.self) { try SwiftPackage.product(for: "Clock", among: ["A", "B"]) }
        #expect(throws: CairnError.self) { try SwiftPackage.product(for: "A", among: []) }
    }

    /// A lib has nothing to link: the apps that depend on it link its `libs`. Cairn's own
    /// cairn.toml lists `Cairn`, and `make lean` writes its library.
    @Test(arguments: [
        "[package]\nname = \"cairn\"\nversion = \"0.1.2\"\nkind = \"lib\"\nlibs = [\"Cairn\"]\n",
        "[package]\nname = \"cairn_batteries\"\nversion = \"0.1.0\"\nlibs = [\"Batteries\"]\n",
        "[package]\nname = \"tool\"\nversion = \"0.1.0\"\nkind = \"bin\"\nlibs = []\n",
    ])
    func libsAndEmptyAppsLinkNothing(_ text: String) throws {
        #expect(try !project(text).links)
    }

    /// What `cairn doc` links a dependency's modules under. Cairn 0.1.3's cairn.toml lists no libs.
    @Test func linkedLibs() throws {
        let old = try Manifest.parse("[package]\nname = \"cairn\"\nversion = \"0.1.3\"\nlibs = []\n")
        #expect(old.linkedLibs == ["Cairn"])
        let new = try Manifest.parse("[package]\nname = \"cairn\"\nversion = \"0.1.4\"\nlibs = [\"Cairn\"]\n")
        #expect(new.linkedLibs == ["Cairn"])
        let geo = try Manifest.parse("[package]\nname = \"geo\"\nversion = \"0.1.0\"\nlibs = [\"Geo\"]\n")
        #expect(geo.linkedLibs == ["Geo"])
        let none = try Manifest.parse("[package]\nname = \"proofs\"\nversion = \"0.1.0\"\n")
        #expect(none.linkedLibs.isEmpty)
    }

    /// The repository's own cairn.toml: Cairn links `Cairn` into apps.
    @Test func cairnDeclaresCairn() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../cairn.toml").standardizedFileURL
        let m = try Manifest.parse(String(contentsOf: root, encoding: .utf8))
        #expect(m.name == "cairn" && m.kind == .lib && m.libs == ["Cairn"])
    }
}

/// `cairn new` asks whether the package is a library or an app, unless a flag says.
@Suite struct NewTests {
    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cairn-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func manifest(_ dir: URL, _ name: String) throws -> Manifest {
        try Manifest.parse(String(contentsOf: dir.appending(path: "\(name)/cairn.toml"), encoding: .utf8))
    }

    @Test func flagsSayWhich() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var commands = Commands()
        commands.cwd = dir
        commands.ask = { _ in Issue.record("asked with a flag"); return nil }
        try commands.new(["kit", "--lib"])
        try commands.new(["tool", "--bin"])
        #expect(try manifest(dir, "kit").kind == .lib)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "kit/Package.swift").path))
        #expect(try manifest(dir, "tool").kind == .bin)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "tool/Package.swift").path))
        #expect(throws: CairnError.self) { try commands.new(["both", "--lib", "--bin"]) }
    }

    /// An app's template imports `Cairn` (the linked library) and declares its initializer with
    /// Lean's mangling of the package name. `make new-check` builds one end to end.
    @Test func appTemplate() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var commands = Commands()
        commands.cwd = dir
        try commands.new(["my_app", "--bin"])
        let app = dir.appending(path: "my_app")
        let read = { (path: String) in try String(contentsOf: app.appending(path: path), encoding: .utf8) }
        #expect(try read("lean/MyApp.lean").hasPrefix("module\n\npublic import Cairn\n"))
        #expect(try read("lean/lakefile.lean").contains("roots := #[`MyApp.Abi, `MyApp]"))
        #expect(try read("Sources/CMyApp/include/my_app.h").contains("runtime_initialize_my__app_MyApp_Abi"))
        #expect(try read("Sources/MyApp/main.swift").contains("module: runtime_initialize_my__app_MyApp_Abi"))
    }

    @Test func asksUntilItKnows() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var answers = ["maybe", "app"]
        var commands = Commands()
        commands.cwd = dir
        commands.ask = { _ in answers.isEmpty ? nil : answers.removeFirst() }
        try commands.new(["yap"])
        #expect(try manifest(dir, "yap").kind == .bin)
        #expect(answers.isEmpty)
        commands.ask = { _ in nil }
        #expect {
            try commands.new(["quiet"])
        } throws: { error in
            (error as? CairnError)?.description.contains("--lib") == true
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "quiet").path))
    }
}

/// A stand-in for the public registry: answers by path and records each request.
final class FakeRegistry: @unchecked Sendable {
    struct Seen { var method: String; var path: String; var authorization: String? }
    let lock = NSLock()
    var seen: [Seen] = []
    var answers: [String: (Int, String)]

    init(_ answers: [String: (Int, String)]) { self.answers = answers }

    var transport: Registry.Transport {
        { [self] request in
            let url = request.url!
            let path = url.path(percentEncoded: false) + (url.query.map { "?\($0)" } ?? "")
            let (status, body) = lock.withLock {
                seen.append(Seen(method: request.httpMethod ?? "GET", path: path, authorization: request.value(forHTTPHeaderField: "authorization")))
                return answers["\(request.httpMethod ?? "GET") \(path)"] ?? (404, #"{"error":{"status":404,"message":"Not found"}}"#)
            }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func registry(token: String? = nil) -> Registry {
        Registry(url: URL(string: "https://reg.test")!, token: token, transport: transport)
    }

    var requests: [Seen] { lock.withLock { seen } }
}

/// One public registry that anyone reads; only writes carry the token.
@Suite struct RegistryTests {
    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cairn-reg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func publicByDefaultAndReservoirHasNoCredential() {
        let r = Registry.current([:], saved: URL(filePath: "/nonexistent/credentials"))
        #expect(r.url.absoluteString == "https://cairn.registry.nexthub.sh")
        #expect(r.token == nil)
        #expect(r.reservoir == "https://cairn.registry.nexthub.sh/api/v1")
        #expect(r.git("carl", "hello") == "https://cairn.registry.nexthub.sh/git/carl/hello.git")
        let local = Registry.current(["CAIRN_REGISTRY": "http://cairn.registry.nexthub.localhost:9876"], saved: URL(filePath: "/nonexistent"))
        #expect(local.reservoir == "http://cairn.registry.nexthub.localhost:9876/api/v1")
        #expect(Registry(url: local.url, token: "nx_t").reservoir == local.reservoir)
    }

    /// A saved token goes only to the registry it was saved for; CAIRN_TOKEN overrides it.
    @Test func savedTokenStaysWithItsRegistry() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "credentials")
        try Registry(token: "nx_saved").save(to: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        #expect(Registry.current([:], saved: file).token == "nx_saved")
        #expect(Registry.current(["CAIRN_REGISTRY": "https://cairn.registry.nexthub.sh/"], saved: file).token == "nx_saved")
        #expect(Registry.current(["CAIRN_REGISTRY": "https://other.test"], saved: file).token == nil)
        #expect(Registry.current(["CAIRN_TOKEN": "nx_ci"], saved: file).token == "nx_ci")
    }

    @Test func readsSendNoTokenAndWritesNeedOne() async throws {
        let fake = FakeRegistry([
            "GET /config.json": (200, #"{"kind":"cairn","api":"https://reg.test/api/v1","git":"https://reg.test/git","registry":"r1"}"#),
            "GET /-/whoami": (200, #"{"username":"carl"}"#),
        ])
        let reader = fake.registry(token: "nx_t")
        #expect(try await reader.config().kind == "cairn")
        #expect(try await reader.whoami() == "carl")
        #expect(fake.requests.map(\.authorization) == [nil, "Bearer nx_t"])
        await #expect {
            try await fake.registry().send("PUT", "api/v1/packages/carl/hello/versions/1.0.0", write: true)
        } throws: { error in
            (error as? CairnError)?.description.contains("cairn login") == true
        }
        #expect(fake.requests.count == 2)
    }

    /// A Reservoir answer, which the registry passes through for a name it lacks, has no `yanked`.
    @Test func versionsFromReservoir() async throws {
        let fake = FakeRegistry([
            "GET /api/v1/packages/leanprover-community/batteries/versions?yanked=true": (200, #"{"schemaVersion":"1.2.0","data":[{"version":"0.0.0","revision":"130eb02e","tag":null}]}"#),
        ])
        let versions = try await fake.registry().versions("leanprover-community", "batteries")
        #expect(versions.map(\.version) == ["0.0.0"] && versions.allSatisfy { !$0.yanked })
    }

    /// A name has one owner, which `GET /api/v1/names/<name>` answers; a 404 is no owner.
    @Test func ownerOfANameFromTheNamesRoute() async throws {
        let fake = FakeRegistry([
            "GET /api/v1/names/hello": (200, #"{"data":{"owner":"carl","name":"hello"}}"#),
        ])
        #expect(try await fake.registry().owner(of: "hello") == "carl")
        #expect(try await fake.registry().owner(of: "nope") == nil)
        #expect(try await fake.registry().owner(of: "Bad/name") == nil)
        #expect(fake.requests.map(\.path) == ["/api/v1/names/hello", "/api/v1/names/nope"])
        #expect(fake.requests.allSatisfy { $0.authorization == nil })
        let broken = FakeRegistry(["GET /api/v1/names/hello": (500, #"{"error":{"status":500,"message":"down"}}"#)])
        await #expect(throws: CairnError.self) { try await broken.registry().owner(of: "hello") }
    }

    /// `cairn add` and `cairn publish` against the stand-in, in a package `cairn new` made.
    func package() throws -> (URL, Commands) {
        let dir = try scratch()
        var commands = Commands()
        commands.shell.echo = false
        commands.cwd = dir
        try commands.new(["kit", "--lib"])
        commands.cwd = dir.appending(path: "kit")
        return (dir, commands)
    }

    @Test func addNeedsNoLogin() async throws {
        let (dir, base) = try package()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeRegistry([
            "GET /api/v1/names/hello": (200, #"{"data":{"owner":"carl","name":"hello"}}"#),
            "GET /api/v1/packages/carl/hello/versions?yanked=true": (200, #"{"data":[{"version":"1.3.0-rc.1","revision":"b","yanked":false},{"version":"1.2.0","revision":"a","yanked":false}]}"#),
            "GET /api/v1/packages/acme/wave/versions?yanked=true": (200, #"{"data":[{"version":"0.3.0","revision":"c","yanked":false}]}"#),
        ])
        var commands = base
        commands.registry = { fake.registry() }
        try await commands.add(["hello"])
        try await commands.add(["acme/wave"])
        let lakefile = try String(contentsOf: commands.cwd.appending(path: "lean/lakefile.lean"), encoding: .utf8)
        #expect(lakefile.contains("require \"carl\" / \"hello\" @ \"^1.2.0\""))
        #expect(lakefile.contains("require \"acme\" / \"wave\" @ \"^0.3.0\""))
        #expect(fake.requests.allSatisfy { $0.authorization == nil })
        #expect(!fake.requests.contains { $0.path.hasPrefix("/api/v1/names/wave") })
        #expect(!fake.requests.contains { $0.path.contains("?q=") })
        await #expect {
            try await commands.add(["nope"])
        } throws: { error in
            (error as? CairnError)?.description == "nope isn't in https://reg.test"
        }
    }

    func tagged(_ commands: Commands) throws {
        let git = ["git", "-c", "user.name=t", "-c", "user.email=t@t.test", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
        try commands.shell.run(["git", "add", "-A"], in: commands.cwd)
        try commands.shell.run(git + ["commit", "-qm", "kit"], in: commands.cwd)
        try commands.shell.run(git + ["tag", "v0.1.0"], in: commands.cwd)
    }

    /// The owner is --owner, else the token's login; a publish with no token stops first.
    @Test func publishOwnerIsTheTokensLoginOrTheFlag() async throws {
        let (dir, base) = try package()
        defer { try? FileManager.default.removeItem(at: dir) }
        try tagged(base)
        let fake = FakeRegistry(["GET /-/whoami": (200, #"{"username":"carl"}"#)])
        var commands = base
        commands.registry = { fake.registry() }
        await #expect {
            try await commands.publish(["--dry-run"])
        } throws: { error in
            (error as? CairnError)?.description.contains("`cairn login`") == true
        }
        #expect(fake.requests.isEmpty)

        commands.registry = { fake.registry(token: "nx_t") }
        try await commands.publish(["--dry-run"])
        #expect(fake.requests.map { "\($0.method) \($0.path) \($0.authorization ?? "-")" } == [
            "GET /-/whoami Bearer nx_t",
            "GET /api/v1/packages/carl/kit/versions?yanked=true -",
        ])

        let flagged = FakeRegistry([:])
        commands.registry = { flagged.registry(token: "nx_t") }
        try await commands.publish(["--owner", "acme", "--dry-run"])
        #expect(flagged.requests.map(\.path) == ["/api/v1/packages/acme/kit/versions?yanked=true"])
        await #expect(throws: CairnError.self) { try await commands.publish(["--owner"]) }
    }
}

@Suite struct ChecksTests {
    @Test func argumentsSplitOptionsFlagsAndPositionals() throws {
        let a = try Arguments(["Fixture", "--iterations", "200", "-v", "--product", "A", "--product", "B"],
                              options: ["--iterations", "--product"], flags: ["-v"], usage: "u")
        #expect(a.positionals == ["Fixture"])
        #expect(try a.number("--iterations") == 200)
        #expect(a.options["--product"] == ["A", "B"])
        #expect(a.flags == ["-v"])
        #expect(throws: CairnError.self) { try Arguments(["--seed"], options: ["--seed"], usage: "u") }
        #expect(throws: CairnError.self) { try Arguments(["--nope"], options: [], usage: "u") }
        #expect(throws: CairnError.self) { try Arguments(["--n", "x"], options: ["--n"], usage: "u").number("--n") }
    }

    /// The conformance generator's initializer, as Lean's module system names it.
    @Test func initializerFollowsLeanMangling() {
        let fixture = Project(root: URL(filePath: "/tmp/fixture"), manifest: Manifest(name: "fixture", version: "0.1.0"))
        #expect(fixture.initializer(of: "Fixture.Conformance") == "runtime_initialize_fixture_Fixture_Conformance")
        let demo = Project(root: URL(filePath: "/tmp/demo"), manifest: Manifest(name: "demo_app", version: "0.1.0"))
        #expect(demo.initializer(of: "DemoApp.Conformance") == "runtime_initialize_demo__app_DemoApp_Conformance")
    }

    @Test func declaresExeReadsTheLakefile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cairn-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "lean"), withIntermediateDirectories: true)
        let project = Project(root: dir, manifest: Manifest(name: "fixture", version: "0.1.0"))
        try "package fixture\n\nlean_exe fuzzer where\n  root := `F\n".write(to: dir.appending(path: "lean/lakefile.lean"), atomically: true, encoding: .utf8)
        #expect(!project.declaresExe("fuzz"))
        try "package fixture\n\nlean_exe fuzz where\n  root := `FuzzMain\n".write(to: dir.appending(path: "lean/lakefile.lean"), atomically: true, encoding: .utf8)
        #expect(project.declaresExe("fuzz"))
    }

    @Test func executablesFromSwiftPackageDescribe() {
        let json = #"{"products": [{"name": "Fixture", "type": {"executable": null}}, {"name": "Lib", "type": {"library": ["automatic"]}}]}"#
        #expect(SwiftPackage.executables(Data(json.utf8)) == ["Fixture"])
        #expect(SwiftPackage.executables(Data("nope".utf8)) == [])
    }
}

/// Lake's git dependencies on the registry's dumb HTTP (#196): when `cairn` turns lazy fetches
/// off for Lake, and the prefetch of a stale checkout.
@Suite struct LazyFetchTests {
    static let registries = [URL(string: "https://reg.test")!, Registry.standard]

    static func manifest(_ urls: [(String, String)]) -> LakeManifest? {
        let packages = urls.map { name, url in
            #"{"url": "\#(url)", "type": "git", "subDir": "lean", "rev": "\#(String(repeating: "a", count: 40))", "name": "\#(name)", "inherited": false}"#
        }
        return LakeManifest.parse(Data(#"{"version": "1.3.0", "packagesDir": ".lake/packages", "packages": [\#(packages.joined(separator: ","))], "name": "app"}"#.utf8))
    }

    @Test func parsesGitPackages() throws {
        let path = #"{"packages": [{"type": "path", "name": "cairn", "dir": "../.."}, {"type": "git", "name": "x", "url": "u", "rev": "r"}], "packagesDir": "deps"}"#
        let m = try #require(LakeManifest.parse(Data(path.utf8)))
        #expect(m.names == ["cairn", "x"])
        #expect(m.git == [LakeManifest.Git(name: "x", url: "u", rev: "r")])
        #expect(m.packagesDir == "deps")
        #expect(LakeManifest.parse(Data("nope".utf8)) == nil)
    }

    @Test func lakefileRequiresAndUrls() {
        let lean = Lakefile(format: .lean, text: """
            package app
            require "iamnbutler" / "cairn" @ "^0.2.0"
            require «cairn_json» from git "https://cairn.registry.nexthub.sh/git/iamnbutler/cairn_json.git" @ "v0.1.0" / "lean"
            require Cli from git "https://github.com/leanprover/lean4-cli" @ "main"
            """)
        #expect(lean.requires == ["cairn", "cairn_json", "Cli"])
        #expect(lean.urls == ["https://cairn.registry.nexthub.sh/git/iamnbutler/cairn_json.git", "https://github.com/leanprover/lean4-cli"])
        let toml = Lakefile(format: .toml, text: "name = \"app\"\n\n[[require]]\nname = \"cairn\"\nscope = \"iamnbutler\"\n\n[[lean_lib]]\nname = \"App\"\n")
        #expect(toml.requires == ["cairn"])
    }

    /// Off only when every git package is on a registry, the manifest lists every require, and
    /// the lakefile names no other git URL: GIT_NO_LAZY_FETCH breaks a GitHub checkout.
    @Test func safeOnlyWhenEveryGitDependencyIsOnARegistry() {
        let regs = Self.registries
        let lakefile = Lakefile(format: .lean, text: "package app\nrequire \"iamnbutler\" / \"cairn\" @ \"^0.2.0\"\nrequire \"iamnbutler\" / \"cairn_json\"\n")
        let pairs = Self.manifest([("cairn_json", "https://cairn.registry.nexthub.sh/git/iamnbutler/cairn_json.git"),
                                   ("cairn", "https://cairn.registry.nexthub.sh/git/iamnbutler/cairn.git")])
        #expect(LazyFetch.safe(pairs, lakefile: lakefile, registries: regs))
        let local = Self.manifest([("cairn", "https://reg.test/git/o/cairn.git"), ("cairn_json", "https://reg.test/git/o/cairn_json.git")])
        #expect(LazyFetch.safe(local, lakefile: lakefile, registries: regs))
        let mixed = Self.manifest([("cairn", "https://reg.test/git/o/cairn.git"), ("Cli", "https://github.com/leanprover/lean4-cli")])
        #expect(!LazyFetch.safe(mixed, lakefile: Lakefile(format: .lean, text: "require cairn\nrequire Cli\n"), registries: regs))
        // A require the manifest doesn't list yet: Lake resolves it, maybe from GitHub.
        #expect(!LazyFetch.safe(Self.manifest([("cairn", "https://reg.test/git/o/cairn.git")]), lakefile: lakefile, registries: regs))
        #expect(!LazyFetch.safe(nil, lakefile: lakefile, registries: regs))
        let github = Lakefile(format: .lean, text: "require \"iamnbutler\" / \"cairn\"\nrequire cairn_json from git \"https://github.com/iamnbutler/cairn_json\"\n")
        #expect(!LazyFetch.safe(pairs, lakefile: github, registries: regs))
        #expect(!LazyFetch.served("https://reg.test.evil/git/o/x.git", by: regs))
    }

    /// The bug itself, on localhost: a bare repository served over dumb HTTP, a partial-clone
    /// checkout of its first commit (as Lake fetches it), and a manifest that names the second.
    /// Plain `git fetch` there forks without end (#196). The prefetch must fetch the revision once.
    @Test(.timeLimit(.minutes(1))) func prefetchFetchesAStaleCheckoutOverDumbHTTP() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cairn-lazy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var shell = Shell()
        shell.echo = false
        // Every git here runs with lazy fetches off, so a mistake in this test can't fork without end.
        func git(_ args: String..., in at: URL) throws -> String {
            try shell.capture(["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main"] + args, in: at, env: LazyFetch.off).text
        }
        let src = dir.appending(path: "src"), bare = dir.appending(path: "srv/git/o/x.git")
        let checkout = dir.appending(path: "lean/.lake/packages/x")
        for d in [src, bare, checkout] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        _ = try git("init", "-q", in: src)
        try "one\n".write(to: src.appending(path: "a"), atomically: true, encoding: .utf8)
        _ = try git("add", "a", in: src)
        _ = try git("commit", "-qm", "one", in: src)
        let one = try git("rev-parse", "HEAD", in: src)
        _ = try git("init", "-q", "--bare", in: bare)
        _ = try git("push", "-q", bare.path, "HEAD:main", in: src)
        _ = try git("update-server-info", in: bare)

        // Dumb HTTP reads refs and loose objects separately. Let Git reuse a loopback
        // connection within each fetch, even when opening a new connection is slow.
        let serve = """
            import sys
            from functools import partial
            from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

            class Handler(SimpleHTTPRequestHandler):
                protocol_version = "HTTP/1.1"

            handler = partial(Handler, directory=sys.argv[1])
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as httpd:
                print("port", httpd.server_port)
                httpd.serve_forever()
            """
        let server = Process()
        server.executableURL = URL(filePath: "/usr/bin/env")
        server.arguments = ["python3", "-u", "-c", serve, dir.appending(path: "srv").path]
        let out = Pipe()
        server.standardOutput = out
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        var banner = ""
        while !banner.contains("\n") {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            banner += String(decoding: chunk, as: UTF8.self)
        }
        let port = try #require(banner.firstMatch(of: /port (\d+)/).map { String($0.1) })
        let registry = URL(string: "http://127.0.0.1:\(port)")!

        _ = try git("init", "-q", in: checkout)
        _ = try git("remote", "add", "origin", "\(registry.absoluteString)/git/o/x.git", in: checkout)
        _ = try git("fetch", "-q", "--filter=tree:0", "origin", one, in: checkout)
        _ = try git("checkout", "-q", "--detach", one, in: checkout)
        #expect(try git("config", "remote.origin.promisor", in: checkout) == "true")

        try "two\n".write(to: src.appending(path: "a"), atomically: true, encoding: .utf8)
        _ = try git("commit", "-qam", "two", in: src)
        let two = try git("rev-parse", "HEAD", in: src)
        _ = try git("push", "-q", bare.path, "HEAD:main", in: src)
        _ = try git("update-server-info", in: bare)

        let manifest = try #require(LakeManifest.parse(Data(
            #"{"packagesDir": ".lake/packages", "packages": [{"type": "git", "name": "x", "url": "\#(registry.absoluteString)/git/o/x.git", "rev": "\#(two)"}]}"#.utf8)))
        let lean = dir.appending(path: "lean")
        #expect(LazyFetch.prefetch(manifest, lean: lean, registries: [registry], shell: shell) == ["x"])
        #expect(try git("rev-parse", "--verify", "\(two)^{tree}", in: checkout).count == 40)
        // Now it has the commit: nothing to fetch.
        #expect(LazyFetch.prefetch(manifest, lean: lean, registries: [registry], shell: shell) == [])
    }
}
