import AppKit
import CairnFrame
import UniformTypeIdentifiers

/// One linked module, one document session per native window.
@MainActor public enum CairnDocumentApp {
    public struct Config {
        let title: String
        let size: Size
        let app: LeanApp
        let limits: DocumentLimits
        let toolbar: NativeToolbar?
        let contentType: UTType?
        let untitled: String

        public init(title: String, size: Size, app: LeanApp, limits: DocumentLimits,
                    toolbar: NativeToolbar? = nil, contentType: UTType? = nil,
                    untitled: String = "Untitled") {
            self.title = title
            self.size = size
            self.app = app
            self.limits = limits
            self.toolbar = toolbar
            self.contentType = contentType
            self.untitled = untitled
        }
    }

    public static func main(_ config: Config) -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let host = DocumentCoordinator(config, presentation: DocumentPanels(config.contentType), board: nil)
        application.delegate = host
        withExtendedLifetime(host) { application.run() }
        exit(0)
    }
}

/// The test entry point is deliberately incapable of activating the
/// application, showing windows or using the user's board and recents.
@_spi(Testing) @MainActor public final class DocumentCoordinator: NSObject, NSApplicationDelegate {
    let config: CairnDocumentApp.Config
    let presentation: DocumentPresentation
    let board: NSPasteboard?
    var offscreen: Bool { board != nil }
    let menus: DocumentMenus
    let files = DocumentFiles()
    public private(set) var documents: [UInt64: DocumentWindow] = [:]
    public private(set) weak var main: DocumentWindow?
    public private(set) var quitCommitted = false
    public private(set) var finished = false
    private var launching: Set<UInt64> = []
    private var retiring: [UInt64: DocumentWindow] = [:]
    private var nextID: UInt64 = 0
    private var nextAttempt: UInt64 = 0
    private var cascade = NSPoint.zero
    private var picker: UUID?
    private var launched = false

    fileprivate init(_ config: CairnDocumentApp.Config, presentation: DocumentPresentation, board: NSPasteboard?) {
        self.config = config
        self.presentation = presentation
        self.board = board
        menus = DocumentMenus(config)
        super.init()
        menus.coordinator = self
        menus.select(nil)
    }

    public convenience init(offscreen config: CairnDocumentApp.Config, presentation: DocumentPresentation) {
        self.init(config, presentation: presentation,
                  board: NSPasteboard(name: .init("cairn.documents." + UUID().uuidString)))
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !launched else { return }
        launched = true
        if nextID == 0 { newDocument() }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if documents.isEmpty && launching.isEmpty { newDocument() }
        return true
    }

    public func newDocument() { spawn(.new(config.untitled)) }
    public func open(_ url: URL) { spawn(.open(url)) }
    public func recover(_ hint: String, bytes: [UInt8]) { spawn(.recovered(hint, bytes)) }

    func pickDocument() {
        guard picker == nil, !quitCommitted else { return }
        let key = UUID()
        picker = key
        _ = presentation.pick(in: nil, suggestion: nil) { [weak self] url in
            guard let self, self.picker == key else { return }
            self.picker = nil
            if let url { self.open(url) }
        }
    }

    func spawn(_ source: DocumentFiles.Source, reply: ((DocumentOutcome) -> Void)? = nil) {
        guard !quitCommitted else { reply?(.failed(.busy)); return }
        if attempt?.scope == .application { abort() }
        nextID += 1
        let id = nextID
        launching.insert(id)
        files.begin(id, source: source, limits: config.limits) { [weak self] result in
            guard let self else { return }
            self.launching.remove(id)
            let done: (DocumentOutcome) -> Void = { [weak self] outcome in
                if let reply { reply(outcome) }
                else if case .failed(let failure) = outcome {
                    self?.presentation.report(failure, in: self?.main?.window)
                }
            }
            switch result {
            case .failure(let failure):
                if case .owned(let owner) = failure, let existing = self.documents[owner], existing.ready {
                    self.show(existing)
                    reply?(.failed(failure))
                } else { done(.failed(failure)) }
            case .success(let seed):
                let document = DocumentWindow(self, id: id, seed: seed, installed: done)
                self.documents[id] = document
                document.engine.start()
            }
        }
    }

    func show(_ document: DocumentWindow) {
        if offscreen { select(document); return }
        if document.window.screen == nil || !document.window.isVisible {
            document.window.center()
            cascade = document.window.cascadeTopLeft(from: cascade)
        }
        document.window.makeKeyAndOrderFront(nil)
    }

    public func select(_ document: DocumentWindow) {
        guard documents[document.id] === document, document.ready else { return }
        main = document
        menus.select(document)
    }

    func resign(_ document: DocumentWindow) {
        guard main === document else { return }
        main = nil
        menus.select(nil)
    }

    private var participants: [UInt64: DocumentWindow] = [:]
    public private(set) var attempt: DocumentAttempt?

    func attempt(for document: DocumentWindow) -> DocumentAttempt? {
        participants[document.id] === document ? attempt : nil
    }

    private func begin(_ scope: DocumentAttempt.Scope, _ members: [UInt64: DocumentWindow]) {
        guard !quitCommitted, !members.isEmpty, members.values.allSatisfy(\.ready) else { return }
        abort()
        nextAttempt += 1
        let fresh = DocumentAttempt(id: nextAttempt, scope: scope)
        participants = members
        attempt = fresh
        for document in members.values {
            if !document.engine.submit(.close(fresh)) { abort(); return }
        }
    }

    func close(_ document: DocumentWindow) {
        guard documents[document.id] === document else { return }
        begin(.window, [document.id: document])
    }

    private var quitNotice: UUID?

    public func quit() {
        guard !quitCommitted else { return }
        guard launching.isEmpty, picker == nil, documents.values.allSatisfy(\.ready) else {
            guard quitNotice == nil else { return }
            let key = UUID()
            quitNotice = key
            let stopped = documents.values.contains { $0.faulted || !$0.engine.acceptsInput }
            presentation.explainBlockedQuit(stopped: stopped) { [weak self] in
                if self?.quitNotice == key { self?.quitNotice = nil }
            }
            return
        }
        if documents.isEmpty {
            quitCommitted = true
            finishIfReady()
        } else { begin(.application, documents) }
    }

    func abort(containing document: DocumentWindow) {
        if participants[document.id] === document { abort() }
    }

    private func abort() {
        guard let old = attempt else { return }
        let previous = participants
        attempt = nil
        participants = [:]
        for document in previous.values { document.revoke(old) }
    }

    func evaluate(_ document: DocumentWindow, vote: DocumentVote?) {
        guard let a = attempt(for: document), let vote, vote.attempt == a else { return }
        if vote.decision == .decline { abort(); return }
        let members = participants
        let approvals = members.values.compactMap { $0.approval(a) }
        guard approvals.count == members.count else { return }
        // Main actor owns the full membership check. Do not yield or call
        // AppKit between this check and the ordered engine lock set.
        guard members.allSatisfy({ documents[$0.key] === $0.value }),
              a.scope == .window || (documents.count == members.count && launching.isEmpty && picker == nil)
        else { abort(); return }
        // A queued event, wake or newer frame invalidates this snapshot.
        // Its publication will re-evaluate the attempt with fresh votes.
        // Decline, revocation and terminal failure abort independently.
        guard Engine.commit(approvals, for: a) else { return }
        participants = [:]
        attempt = nil
        quitCommitted = a.scope == .application
        for member in members.values { member.finishClose() }
    }

    func retire(_ document: DocumentWindow) {
        guard documents[document.id] === document else { return }
        abort(containing: document)
        documents[document.id] = nil
        retiring[document.id] = document
        resign(document)
        if offscreen, main == nil, let next = documents.values.first(where: \.ready) { select(next) }
        if document.ownerStopped { stopped(document) }
    }

    func stopped(_ document: DocumentWindow) {
        let id = document.id
        guard retiring[id] === document else { return }
        files.end(id) { [weak self] in
            self?.retiring[id] = nil
            self?.finishIfReady()
        }
    }

    private func finishIfReady() {
        guard quitCommitted, documents.isEmpty, retiring.isEmpty, !finished else { return }
        finished = true
        if let board { board.releaseGlobally() }
        else { DispatchQueue.main.async { NSApp.terminate(nil) } }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if finished && !offscreen { return .terminateNow }
        // terminateLater can block completion delivery on Main.
        quit()
        return .terminateCancel
    }
}
