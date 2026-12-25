import AppKit
import CairnFrame

/// Runs one app: its window, if it has one, and its other surfaces (status items, panels; see
/// `SurfaceHost`). An app whose first frame has no window runs as an accessory: no Dock icon and
/// no main menu (docs/surfaces.md, decision 4). An executable describes its app and calls
/// `CairnApp.main`:
///
/// ```swift
/// CairnApp.main(CairnApp.Config(title: "Counter", size: Size(w: 480, h: 320)) { LeanCore(counter) })
/// ```
///
/// Flags every app gets:
/// - `--stats`: print latency percentiles to stderr every two seconds and at quit.
/// - `--latency N`: post N synthetic pointer moves and clicks through the real window and
///   AppKit event path, print input → frame and input → present, and quit.
@MainActor
public enum CairnApp {
    public struct Config {
        public var title: String
        public var size: Size
        public var toolbar: NativeToolbar?
        public var makeCore: () -> AppCore
        public var makeRenderer: () -> FrameRenderer
        /// The world the app's effects and subscriptions reach, given whether the debug socket is
        /// on (driven detached): an app that records or types swaps in fakes then.
        public var makeWorld: (_ debug: Bool) -> World

        public init(title: String, size: Size, toolbar: NativeToolbar? = nil,
                    makeRenderer: @escaping () -> FrameRenderer = { MetalRenderer() },
                    makeWorld: @escaping (_ debug: Bool) -> World = { _ in World() },
                    makeCore: @escaping () -> AppCore) {
            self.title = title
            self.size = size
            self.toolbar = toolbar
            self.makeCore = makeCore
            self.makeRenderer = makeRenderer
            self.makeWorld = makeWorld
        }

        /// Build the same window for the live app and detached tools. The caller owns
        /// the window, applies frames to surfaces and decides whether to show it.
        @MainActor
        public func makeWindow(view: HostView, surfaces: SurfaceHost, first: Frame?,
                               persistToolbar: Bool = true) -> NSWindow {
            Self.makeWindow(title: title, toolbar: toolbar, view: view, surfaces: surfaces,
                            first: first, persistToolbar: persistToolbar)
        }

        @MainActor
        static func makeWindow(title fallback: String, toolbar: NativeToolbar?, view: HostView,
                               surfaces: SurfaceHost, first: Frame?, persistToolbar: Bool) -> NSWindow {
            let size = view.bounds.size
            let title = first?.surfaces.first { $0.kind == .window }?.title ?? ""
            let rect = NSRect(origin: .zero, size: size)
            let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
            let window = toolbar == nil
                ? NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
                : ToolbarWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
            // The delegate owns the window. AppKit's default for a window made in code is to
            // release it on close as well, which frees it under this strong reference.
            window.isReleasedWhenClosed = false
            window.title = title.isEmpty ? fallback : title
            if let toolbar {
                surfaces.attach(toolbar, to: window, view: view, persist: persistToolbar)
                window.setContentSize(size)
            }
            window.contentView = view
            window.makeFirstResponder(view)
            return window
        }
    }

    public static func main(_ config: Config) -> Never {
        let app = NSApplication.shared
        let delegate = Delegate(config: config)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(0)
    }

    /// The host's main menu: the app menu (Hide, Quit), Edit and Window. The app's own menus go
    /// in it (`MenuBarHost`). `install`: make its Window menu the app's windows menu.
    public static func menu(title: String, install: Bool = true) -> NSMenu {
        let main = CommandMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: title)
        appMenu.addItem(withTitle: "Hide \(title)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(title)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        if install { NSApplication.shared.windowsMenu = window }
        return main
    }

    @MainActor
    final class Delegate: NSObject, NSApplicationDelegate {
        let config: Config
        var window: NSWindow?
        var view: HostView!
        var surfaces: SurfaceHost!
        var hasWindow = true
        var statsTimer: Timer?
        var debug: DebugServer?
        /// Keeps the window at least the app's minimum size (^1010).
        var sizer: WindowSizer?
        var closing: NSObjectProtocol?
        private var reissuing = false

        init(config: Config) { self.config = config }

        func applicationDidFinishLaunching(_ note: Notification) {
            let size = NSSize(width: CGFloat(config.size.w), height: CGFloat(config.size.h))
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            // Off unless CAIRN_DEBUG_SOCKET or --debug-socket asks for it (docs/conformance.md).
            debug = DebugServer.requested(title: config.title) { [weak self] in self?.terminate() }
            let engine = Engine(size: config.size, scalePercent: HostView.percent(scale),
                                world: config.makeWorld(debug != nil), makeCore: config.makeCore)
            view = HostView(engine: engine, renderer: debug?.renderer ?? config.makeRenderer(), size: size)
            surfaces = SurfaceHost(engine: engine, mode: debug == nil ? .live : .detached) {
                MetalRenderer(clearColor: Color(r: 0, g: 0, b: 0, a: 0))
            }
            view.onApply = { [surfaces, weak self] frame in
                surfaces?.apply(frame)
                if let self, let window = self.window, let i = frame.windowIndex {
                    self.sizer?.apply(frame.surfaces[i].minSize, to: window)
                }
            }
            // Install recording before even the first publication can emit quit.
            debug?.connect(view: view, surfaces: surfaces)
            engine.recordQuit = debug != nil
            engine.onClose = { [weak self] origin in
                guard let self else { return }
                self.view.applyPendingEffects()
                if origin == .window, let window = self.window {
                    window.close()  // already committed, continue through windowWillClose
                } else {
                    self.terminate()
                }
            }
            engine.start()
            // Whether there is a window is the app's first frame's to say.
            let first = engine.wait(through: 0)
            hasWindow = first.map { $0.frame.windowIndex != nil } ?? true
            if hasWindow {
                NSApp.setActivationPolicy(.regular)
                NSApp.mainMenu = CairnApp.menu(title: config.title)
                let window = config.makeWindow(view: view, surfaces: surfaces, first: first?.frame)
                window.center()
                window.setFrameAutosaveName("cairn.\(config.title)")
                // After the saved frame is restored: it may be smaller than the app's minimum.
                let sizer = WindowSizer()
                sizer.shouldClose = { engine.shouldClose(.window) }
                self.sizer = sizer
                window.delegate = sizer
                if let first, let i = first.frame.windowIndex {
                    sizer.apply(first.frame.surfaces[i].minSize, to: window)
                }
                self.window = window
                closing = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.windowWillClose() }
                }
            } else {
                NSApp.setActivationPolicy(.accessory)  // no Dock icon, no main menu
            }
            view.applyLatestFrame()
            if let debug {
                // Driven only through the socket: shown without taking focus from the person at the
                // keyboard, and deaf to the real mouse.
                debug.attach(window: window)
            } else if let window {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }

            let args = CommandLine.arguments
            if args.contains("--stats") {
                statsTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [engine] _ in
                    FileHandle.standardError.write((engine.stats.report + "\n").data(using: .utf8)!)
                }
            }
            if let i = args.firstIndex(of: "--latency") {
                let n = i + 1 < args.count ? Int(args[i + 1]) ?? 200 : 200
                LatencyProbe(view: view, count: n).start()
            }
        }

        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            if reissuing || view?.engine.shouldClose(.application) == true { return .terminateNow }
            // terminateLater can block the main queue that must deliver completion.
            return .terminateCancel
        }

        /// Only while reissuing a committed close or performing explicit teardown.
        private func terminate() {
            reissuing = true
            defer { reissuing = false }
            NSApp.terminate(nil)
        }

        /// The app's window is the app (docs/host.md, "Closing the window"): closing it stops
        /// everything that could still reach the window or the view (the engine and the app's
        /// subscriptions, the render loop, the stats timer, frame hops already queued), then quits.
        func windowWillClose() {
            if let closing { NotificationCenter.default.removeObserver(closing) }
            closing = nil
            statsTimer?.invalidate()
            statsTimer = nil
            view.shutDown()
            // Not left to "last window closed": a panel or status item may still be up.
            DispatchQueue.main.async { [weak self] in self?.terminate() }
        }

        func applicationWillTerminate(_ note: Notification) {
            if CommandLine.arguments.contains("--stats") {
                FileHandle.standardError.write((view.engine.stats.report + "\n").data(using: .utf8)!)
            }
        }

        func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { hasWindow }
    }
}

/// Feeds synthetic mouse events to the view at a steady rate, through the host's input mapping
/// (not the HID system or AppKit's dispatch, which won't deliver clicks to an inactive window),
/// then prints the engine's latency stats. Moves alternate with clicks in the window's empty
/// bottom-left corner.
@MainActor
final class LatencyProbe {
    let view: HostView
    let count: Int
    var sent = 0

    init(view: HostView, count: Int) { self.view = view; self.count = count }

    func start() {
        // Let the first frame land and the display link settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            view.engine.stats.reset()
            tick()
        }
    }

    private func tick() {
        guard let window = view.window else { return }
        if sent >= count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                print("latency over \(count) synthetic events (\(view.engine.stats.summary(.inputToFrame).count) batches):")
                print(view.engine.stats.report)
                NSApp.terminate(nil)
            }
            return
        }
        let h = view.bounds.height
        let p = view.convert(NSPoint(x: 10 + CGFloat(sent % 50), y: h - 10), to: nil)
        let type: NSEvent.EventType = sent % 4 == 3 ? .leftMouseDown : (sent % 4 == 0 && sent > 0 ? .leftMouseUp : .mouseMoved)
        let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: sent, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        if let e {
            switch type {
            case .leftMouseDown: view.mouseDown(with: e)
            case .leftMouseUp: view.mouseUp(with: e)
            default: view.mouseMoved(with: e)
            }
        }
        sent += 1
        // ~ 3 events per 60 Hz frame on average, uncorrelated with the display link.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.0047) { [self] in tick() }
    }
}

/// AppKit can subtract the entire unified titlebar when hiding the toolbar,
/// then add it back after WindowSizer has grown the content to the minimum.
/// Preserve the old content and top edge across a normal View menu toggle.
private final class ToolbarWindow: NSWindow {
    override func toggleToolbarShown(_ sender: Any?) {
        let old = frame
        let content = contentRect(forFrameRect: old)
        let preserve = !styleMask.contains(.fullScreen) && !isZoomed && !inLiveResize
        let shown = toolbar?.isVisible
        super.toggleToolbarShown(sender)
        guard preserve, shown != toolbar?.isVisible else { return }
        var target = frameRect(forContentRect: content)
        target.origin.y = old.maxY - target.height
        if isVisible {
            guard let screen, screen.visibleFrame.contains(target) else { return }
        }
        if frame != target { setFrame(target, display: isVisible) }
    }
}
