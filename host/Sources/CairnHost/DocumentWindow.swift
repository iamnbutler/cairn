import AppKit
import CairnFrame
import CairnRender
import Synchronization

@_spi(Testing) @MainActor public final class DocumentWindow {
    public let id: UInt64
    public let view: HostView
    public private(set) var window: NSWindow!
    public private(set) var frame: DocumentFrame?
    public private(set) var committed = false
    public private(set) var faulted = false
    public var engine: Engine { view.engine }
    let surfaces: SurfaceHost
    let sizer = WindowSizer()
    private weak var app: DocumentCoordinator?
    let writer: RecoveryWriter?
    private let restoring: Bool
    /// Offscreen tests can interleave with rename and hold a real write receipt.
    public var interleaveWrite: (@Sendable (DocumentFiles.WriteBoundary) -> Void)?
    public var holdWrite: ((DocumentOutcome, @escaping @MainActor () -> Void) -> Void)?
    private var opening: DocumentLease?
    private var installed: ((DocumentOutcome) -> Void)?
    private var acceptedURL: URL?
    private var candidates: [DocumentLease: URL] = [:]
    private var pending: Set<DocumentKey> = []
    /// Main has consumed the latest publication, including all native
    /// terminal receipts, and the view accounts for the admitted sequence.
    public var settled: Bool {
        pending.isEmpty && version == engine.latest?.version &&
            view.shown?.version == version && view.shown?.throughSeq == engine.lastSeq
    }
    private var panels: [DocumentRequest] = []
    private var showing: DocumentKey?
    private var dismiss: (() -> Void)?
    private var closed = false
    private var version = 0

    init(_ app: DocumentCoordinator, id: UInt64, seed: DocumentBootstrap, slot: RecoverySlot? = nil,
         installed: @escaping (DocumentOutcome) -> Void) {
        self.id = id
        self.app = app
        self.installed = installed
        if case let .open(_, observation) = seed { opening = observation.lease }
        let config = app.config
        restoring = slot != nil
        writer = app.recovery.map { RecoveryWriter($0, slot: slot) }
        let images = ImageStore()
        let world = World(devices: app.offscreen ? .inert : .live, images: images)
        // An ordinary file effect must not bypass another session's lease.
        // Use a terminal reply even in offscreen mode.
        world.handlers = Self.handlers(world.handlers, offscreen: app.offscreen)
        let scale = HostView.percent(NSScreen.main?.backingScaleFactor ?? 2)
        // Sample appearance on Main. Only the owning Lean thread consumes
        // the session, with exactly one frame export per publication.
        let dark = Mutex(NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        var program = config.app
        if let darkFrame = config.darkFrame {
            let lightFrame = program.frame
            program.frame = { state in
                let night = dark.withLock { $0 }
                return night ? darkFrame(state) : lightFrame(state)
            }
        }
        let engine = Engine(size: config.size, scalePercent: scale, world: world,
                            app: writer?.wrapping(program) ?? program,
                            id: id, limits: config.limits, seed: seed)
        view = HostView(engine: engine, renderer: MetalRenderer(images: images),
                        size: WindowSizer.clamp(config.size))
        if config.darkFrame != nil {
            view.onAppearance = { night in
                dark.withLock { current in
                    let changed = current != night
                    current = night
                    return changed
                }
            }
        }
        surfaces = SurfaceHost(engine: engine, mode: app.offscreen ? .detached : .live) {
            MetalRenderer(images: images, clearColor: Color(r: 0, g: 0, b: 0, a: 0))
        }
        surfaces.documentMode = true
        if let board = app.board {
            view.pasteboard = board
            view.controlMenu.live = false
            view.effectHook = { if case .setClipboard = $0 { false } else { true } }
        }
        engine.onDocument = { [weak self] frame, publication in self?.publish(frame, publication) }
        engine.onDocumentFault = { [weak self] in self?.fail() }
        engine.onDocumentStopped = { [weak self] in self?.stopped() }
        engine.onRefusal = { [weak self] in
            guard let self, !self.closed else { return }
            self.app?.abort(containing: self)
            if self.app?.offscreen == false { NSSound.beep() }
        }
        view.onApply = { [weak self] frame in self?.apply(frame) }
    }

    static func handlers(_ base: Handlers, offscreen: Bool) -> Handlers {
        var handlers = base
        let files: Set<UInt8> = [0, 1, 4, 5, 6, 15]
        for kind in base.table.keys where offscreen || files.contains(kind) {
            handlers.table[kind] = { _, reply in
                reply(.failed(.denied, "Request unavailable in this document host"))
            }
        }
        return handlers
    }

    private func install(_ app: DocumentCoordinator, _ frame: DocumentFrame) {
        let config = app.config
        window = CairnApp.Config.makeWindow(title: config.title, toolbar: config.toolbar, view: view,
            surfaces: surfaces, first: frame.frame, persistToolbar: !app.offscreen)
        window.tabbingMode = .disallowed
        window.title = frame.title
        window.isDocumentEdited = frame.edited
        window.delegate = sizer
        sizer.shouldClose = { [weak self] in
            guard let self else { return false }
            if self.faulted || self.committed { return true }
            self.app?.close(self)
            return false
        }
        sizer.didClose = { [weak self] in self?.tearDown() }
        sizer.becameMain = { [weak self] in
            if let self { self.app?.select(self) }
        }
        sizer.resignedMain = { [weak self] in
            if let self { self.app?.resign(self) }
        }
        view.applyLatestFrame()
        app.show(self)
        finishInstall(.spawned(id))
    }

    private func finishInstall(_ result: DocumentOutcome) {
        let reply = installed
        installed = nil
        reply?(result)
    }

    private func apply(_ frame: Frame) {
        guard let window, !closed, !faulted, let index = frame.windowIndex else { return }
        surfaces.apply(frame)
        sizer.apply(frame.surfaces[index].minSize, to: window)
        app?.menus.update(self)
    }

    // Unlike rendering, document effects cannot skip a publication.
    private func publish(_ output: DocumentFrame, _ p: Published) {
        guard let app, !closed, output.session == id, version < p.version else { return }
        if let releaseThrough, p.throughSeq >= releaseThrough {
            finishInstall(.failed(rejection))
            tearDown()
            return
        }
        frame = output
        version = p.version
        if let binding = output.binding, let url = candidates.removeValue(forKey: binding) {
            opening = nil
            acceptedURL = url
            app.presentation.noteRecent(url)
            app.menus.installRecent()
        }
        if window == nil, restoring && (!output.edited || output.binding != nil || !output.requests.isEmpty) {
            finishInstall(.failed(.unaccepted))
            tearDown()
            return
        }
        if window == nil, opening == nil { install(app, output) }
        if let window {
            if let writer {
                let subtitle = writer.failed.withLock { $0 } ? "Recovery unavailable" : ""
                if window.subtitle != subtitle { window.subtitle = subtitle }
            }
            if window.representedURL != acceptedURL { window.representedURL = acceptedURL }
            if window.title != output.title { window.title = output.title }
            if window.isDocumentEdited != output.edited { window.isDocumentEdited = output.edited }
        }
        for refusal in output.refusals { engine.submit(refusal) }
        for request in output.requests where pending.insert(request.key).inserted {
            switch request.command {
            case .new:
                app.spawn(.new(app.config.untitled)) { [weak self] in self?.reply(request, $0) }
            case .open, .destination, .confirm:
                panels.append(request)
            default: run(request)
            }
        }
        presentNext()
        if output.requestsQuit && ready { app.quit() }
        app.evaluate(self, vote: output.vote)
    }

    private func reply(_ request: DocumentRequest, _ outcome: DocumentOutcome) {
        guard !closed, pending.remove(request.key) != nil else { return }
        engine.submit(request.reply(outcome))
    }

    private func run(_ request: DocumentRequest, destination: URL? = nil) {
        let probe = app?.offscreen == true ? interleaveWrite : nil
        app?.files.run(request, destination: destination, interleave: probe) { [weak self] receipt in
            guard let self, !self.closed else { return }
            if case let .file(_, old) = request.key.target {
                // Validation can reread, accept or recheck a file and
                // still elect to release it before installing any window.
                switch receipt.outcome {
                case .advanced(let next):
                    let previous = self.candidates.removeValue(forKey: old)
                    self.candidates[next] = receipt.accepted ?? previous
                    if self.opening == old { self.opening = next }
                case .observed(let observation):
                    self.candidates[old] = nil
                    if self.opening == old { self.opening = observation.lease }
                case .released:
                    self.candidates[old] = nil
                default: break
                }
            }
            if case .write = request.command, self.app?.offscreen == true, let hold = self.holdWrite {
                hold(receipt.outcome) { [weak self] in self?.reply(request, receipt.outcome) }
                return
            }
            self.reply(request, receipt.outcome)
            guard case let .file(op, l) = request.key.target, self.opening == l,
                  [.release, .releaseUnsupported, .releaseOversize].contains(op) else { return }
            switch receipt.outcome {
            case .released:
                if op == .releaseUnsupported { self.rejection = .unsupported }
                if op == .releaseOversize { self.rejection = .tooLarge }
            case let .failed(error): self.rejection = error
            default: self.rejection = .stale
            }
            self.releaseThrough = self.engine.lastSeq
        }
    }

    private var rejection = DocumentFailure.unaccepted
    private var releaseThrough: UInt64?

    private func presentNext() {
        guard let app, showing == nil, !closed, !panels.isEmpty else { return }
        let request = panels.removeFirst()
        let key = request.key
        if let a = key.attempt, app.attempt(for: self) != a {
            reply(request, .cancelled)
            presentNext()
            return
        }
        guard let window else {
            reply(request, .failed(.unaccepted))
            presentNext()
            return
        }
        showing = key
        let cancel: () -> Void
        switch request.command {
        case .confirm(_, let name):
            cancel = app.presentation.confirm(in: window, name: name) { [weak self] choice in
                guard let self, self.complete(key) else { return }
                self.reply(request, choice.map(DocumentOutcome.choice) ?? .cancelled)
                self.presentNext()
            }
        default:
            var suggestion: String?
            if case .destination(_, _, let name) = request.command { suggestion = name }
            cancel = app.presentation.pick(in: window, suggestion: suggestion) { [weak self] url in
                guard let self, self.complete(key), let app = self.app else { return }
                if let url {
                    if case .open = request.command {
                        app.spawn(.open(url)) { [weak self] in self?.reply(request, $0) }
                    } else {
                        self.run(request, destination: url)
                    }
                } else { self.reply(request, .cancelled) }
                self.presentNext()
            }
        }
        if showing == key { dismiss = cancel }
    }

    private func complete(_ key: DocumentKey) -> Bool {
        guard !closed, showing == key else { return false }
        showing = nil
        dismiss = nil
        return true
    }

    func revoke(_ attempt: DocumentAttempt) {
        engine.submit(.revoke(attempt))
        // Revoke first. A synchronous dismissal callback or retained reply
        // cannot start a second file job. Already dispatched jobs stay live.
        if let key = showing, key.attempt == attempt {
            let cancel = dismiss
            showing = nil
            dismiss = nil
            if pending.remove(key) != nil { engine.submit(.reply(key, .cancelled)) }
            cancel?()
        }
        let retired = panels.filter { $0.key.attempt == attempt }
        panels.removeAll { $0.key.attempt == attempt }
        for request in retired { reply(request, .cancelled) }
        presentNext()
    }

    var ready: Bool { window != nil && !closed && !faulted && !committed && engine.acceptsInput }

    func approval(_ attempt: DocumentAttempt) -> Engine.Approval? {
        guard ready, pending.isEmpty, let vote = frame?.vote,
              vote.attempt == attempt, vote.decision == .accept else { return nil }
        return .init(engine: engine, session: id, version: version)
    }

    func finishClose() {
        committed = true
        view.applyPendingEffects()
        window.close()
    }

    private(set) var ownerStopped = false

    private func stopped() {
        ownerStopped = true
        if closed { app?.stopped(self); return }
        if !committed { fail() }
    }

    private func fail() {
        guard !faulted, !closed, !committed else { return }
        faulted = true
        app?.abort(containing: self)
        if let window {
            surfaces.tearDown()
            window.title += " — Session stopped"
            if app?.main === self { app?.select(self) }
            cancelPanel()
            view.shutDown()
        } else {
            finishInstall(.failed(.unaccepted))
            tearDown()
        }
    }

    private func cancelPanel() {
        let cancel = dismiss
        dismiss = nil
        showing = nil
        cancel?()
    }

    func tearDown() {
        guard !closed else { return }
        closed = true
        cancelPanel()
        surfaces.tearDown()
        view.shutDown()
        window?.delegate = nil
        app?.retire(self)
        finishInstall(.failed(.stale))
    }
}

private extension DocumentKey {
    var attempt: DocumentAttempt? {
        switch target {
        case .confirm(let a), .destination(_, let a?): a
        default: nil
        }
    }
}
