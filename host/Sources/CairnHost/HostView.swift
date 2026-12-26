import AppKit
import CairnFrame
import QuartzCore

/// The window's only view. It turns AppKit input into `Event`s for the engine, hosts the Metal
/// layer the render thread paints, and answers AppKit (text input, accessibility, cursor) from
/// the last published frame. It never calls Lean and never waits for it.
public final class HostView: NSView {
    public let engine: Engine
    let metalLayer = CAMetalLayer()
    private let renderLoop: RenderLoop
    let mirror = AXMirror()
    private let hop = MainHop()

    /// The last frame the main thread has applied (AX, cursor, text input).
    public private(set) var shown: Published?
    /// The focused field as the input system sees it, ahead of Lean by the edits in flight.
    public internal(set) var textShadow = TextInputShadow()
    /// Every time the shadow's prediction disagreed with Lean (most recent last, capped).
    /// Document diagnostics omit the text of both fields. Selection and
    /// marked positions refer to the original values.
    public private(set) var shadowDivergences: [ShadowDivergence] = []
    /// Runs before each effect; returning true means it was handled and the host's own handling is
    /// skipped. The debug socket uses it to record effects and keep them off the user's clipboard
    /// and speakers (docs/conformance.md).
    public var effectHook: ((Effect) -> Bool)?
    /// Where `badge` and `announce` go: AppKit, or a recorder in the trusted-base fuzzer.
    public var notices: NoticeSystem = .live
    /// The pasteboard `setClipboard` writes and Paste reads: the general one, or a private one
    /// under the debug socket.
    public lazy var pasteboard: NSPasteboard = .general
    /// Runs after each applied frame, with it: the app's other surfaces follow it (`SurfaceHost`).
    public var onApply: ((Frame) -> Void)?
    private var scroll = ScrollAccumulator()
    private var cursor: Cursor = .arrow
    private var tracking: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []
    /// Secure event input, on while a secure field has focus in the key window.
    var secureInput = SecureInputGate()
    /// The open control menu, popped up at its control (docs/surfaces.md, "Menus on controls").
    public private(set) lazy var controlMenu = ControlMenuHost(live: true) { [unowned self] in self.send($0) }
    /// Set by `shutDown`: no frame is applied after it.
    public private(set) var isShutDown = false

    public init(engine: Engine, renderer: FrameRenderer, size: NSSize) {
        self.engine = engine
        renderLoop = RenderLoop(engine: engine, renderer: renderer, layer: metalLayer,
                                viewport: Viewport(size: size, scale: 2))
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        renderer.configure(metalLayer)
        metalLayer.contentsGravity = .topLeft  // a stale drawable during live resize isn't stretched
        metalLayer.isOpaque = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)  // frame colours are sRGB
        let hop = self.hop
        engine.onPublish = { [weak self] _ in
            hop.request { self?.applyLatestFrame() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        engine.abandonClipboard()
        renderLoop.stop()
        secureInput.set(false)
    }

    public override var isFlipped: Bool { true }
    public override func makeBackingLayer() -> CALayer { metalLayer }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    // MARK: Window, size and scale

    /// A standalone offscreen view can serve AX. A view removed from
    /// its window cannot dispatch held elements until reattached.
    private(set) var detached = false

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detached = window == nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        updateSecureInput()
        guard !isShutDown, let window else { return }
        updateViewport()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.send([.windowFocus(true)]); self?.updateSecureInput() }
        })
        observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.send([.windowFocus(false)]); self?.updateSecureInput() }
        })
        renderLoop.start(link: displayLink(target: renderLoop, selector: #selector(RenderLoop.tick)))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let old = logicalSize
        super.setFrameSize(newSize)
        if logicalSize != old {
            updateViewport(seq: send([.resize(logicalSize)]))
        }
    }

    var onAppearance: ((Bool) -> Bool)?

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let window, !isShutDown, let onAppearance else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if onAppearance(dark) {
            // Refresh at the current scale even when only appearance changed.
            send([.scale(percent: Self.percent(window.backingScaleFactor))])
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateViewport(seq: send([.scale(percent: Self.percent(window?.backingScaleFactor ?? 2))]))
    }

    static func percent(_ scale: CGFloat) -> UInt32 { UInt32((scale * 100).rounded()) }

    var logicalSize: Size { Size(w: Int32(bounds.width.rounded(.down)), h: Int32(bounds.height.rounded(.down))) }

    /// `seq`: the event that tells Lean about this size; frames before it are drawn only if
    /// the wait gets long (the live-resize policy in docs/host.md).
    private func updateViewport(seq: UInt64? = nil) {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        renderLoop.setViewport(Viewport(size: bounds.size, scale: scale), seq: seq)
    }

    // MARK: Sending

    /// Enqueues events for Lean; returns the last one's sequence number.
    @discardableResult
    func send(_ events: [Event], time: Double = hostNow()) -> UInt64 {
        engine.send(events, time: time)
    }

    /// Sends events that may change the focused field in ways the shadow doesn't model.
    @discardableResult
    func sendEditing(_ events: [Event], time: Double = hostNow()) -> UInt64 {
        let seq = engine.send(events, time: time)
        textShadow.taint(seq: seq)
        return seq
    }

    func recordDivergence(_ d: ShadowDivergence) {
        shadowDivergences.append(engine.isDocument ? d.withoutText() : d)
        if shadowDivergences.count > 100 { shadowDivergences.removeFirst() }
        FileHandle.standardError.write("cairn: text input shadow diverged \(d.diagnostic)\n".data(using: .utf8)!)
    }

    private func point(_ e: NSEvent) -> Point { point(convert(e.locationInWindow, from: nil)) }
    private func point(_ p: NSPoint) -> Point { Point(x: Int32(p.x.rounded(.down)), y: Int32(p.y.rounded(.down))) }

    /// AppKit stamps events with seconds since boot, the same clock as `hostNow()`.
    private func time(_ e: NSEvent) -> Double { e.timestamp > 0 ? min(e.timestamp, hostNow()) : hostNow() }

    // MARK: Pointer

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    /// While composing, the input method sees mouse events first (a click can commit or close
    /// the composition). Only then: Korean IMEs swallow every click otherwise.
    private func imeTakes(_ e: NSEvent) -> Bool {
        hasMarkedText() && inputContext?.handleEvent(e) == true
    }

    // Entering by click can skip mouseMoved. Supply hover first, never a drag
    // sample for a previous press whose up was lost. AX clicks do the same.
    public override func mouseDown(with e: NSEvent) {
        if imeTakes(e) { return }
        let p = point(e)
        sendEditing([.pointerHover(p), .pointerDown(p, .primary, clicks: UInt32(max(1, e.clickCount)), KeyMapping.mods(e.modifierFlags))], time: time(e))
    }
    public override func mouseUp(with e: NSEvent) {
        if imeTakes(e) { return }
        sendEditing([.pointerUp(point(e), .primary, KeyMapping.mods(e.modifierFlags))], time: time(e))
    }
    public override func rightMouseDown(with e: NSEvent) {
        let p = point(e)
        controlMenu.clickPoint = p
        sendEditing([.pointerHover(p), .pointerDown(p, .secondary, clicks: UInt32(max(1, e.clickCount)), KeyMapping.mods(e.modifierFlags))], time: time(e))
    }
    public override func rightMouseUp(with e: NSEvent) {
        sendEditing([.pointerUp(point(e), .secondary, KeyMapping.mods(e.modifierFlags))], time: time(e))
    }
    public override func mouseMoved(with e: NSEvent) { send([.pointerHover(point(e))], time: time(e)) }
    public override func mouseDragged(with e: NSEvent) {
        if imeTakes(e) { return }
        sendEditing([.pointerMove(point(e))], time: time(e))  // a drag can select text
    }
    public override func flagsChanged(with e: NSEvent) {
        if hasMarkedText() { _ = inputContext?.handleEvent(e) }  // some IMEs commit on a modifier
        super.flagsChanged(with: e)
    }
    public override func rightMouseDragged(with e: NSEvent) { send([.pointerHover(point(e))], time: time(e)) }
    public override func mouseEntered(with e: NSEvent) { engine.entered(point(e), time: time(e)) }
    public override func mouseExited(with e: NSEvent) { send([.pointerExit], time: time(e)) }

    public override func scrollWheel(with e: NSEvent) {
        if e.phase == .began || e.phase == .mayBegin { scroll.reset() }
        guard let d = scroll.add(deltaX: e.scrollingDeltaX, deltaY: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas)
        else { return }
        send([.scroll(point(e), dx: d.dx, dy: d.dy)], time: time(e))
    }

    /// A click at a node's centre, for accessibility presses: it goes through Lean's hit testing
    /// like any other click. The pointer is then put back where the mouse really is.
    func click(at rect: Rect, shown: Published) -> Bool {
        let c = Point(x: rect.x + rect.w / 2, y: rect.y + rect.h / 2)
        var events: [Event] = [.pointerHover(c), .pointerDown(c, .primary, clicks: 1, Mods()), .pointerUp(c, .primary, Mods())]
        if let w = window {
            let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            events.append(bounds.contains(p) ? .pointerHover(point(p)) : .pointerExit)
        }
        guard let seq = engine.sendAccessibility(events, shown: shown) else { return false }
        textShadow.taint(seq: seq)
        return true
    }

    /// A secondary click at a node's centre, for `AXShowMenu`: it opens the control's menu the way
    /// a right click does, through Lean's hit testing. The pointer is then put back.
    func secondaryClick(at rect: Rect, shown: Published) -> Bool {
        let c = Point(x: rect.x + rect.w / 2, y: rect.y + rect.h / 2)
        var events: [Event] = [.pointerHover(c), .pointerDown(c, .secondary, clicks: 1, Mods()),
                               .pointerUp(c, .secondary, Mods())]
        if let w = window {
            let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            events.append(bounds.contains(p) ? .pointerHover(point(p)) : .pointerExit)
        }
        guard let seq = engine.sendAccessibility(events, shown: shown) else { return false }
        textShadow.taint(seq: seq)
        return true
    }

    // MARK: Cursor

    public override func resetCursorRects() { addCursorRect(bounds, cursor: Self.nsCursor(cursor)) }
    public override func cursorUpdate(with event: NSEvent) { Self.nsCursor(cursor).set() }

    static func nsCursor(_ c: Cursor) -> NSCursor {
        switch c {
        case .arrow: .arrow
        case .pointer: .pointingHand
        case .text: .iBeam
        }
    }

    private func setCursor(_ c: Cursor) {
        guard c != cursor else { return }
        cursor = c
        window?.invalidateCursorRects(for: self)
        if let w = window, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) {
            Self.nsCursor(c).set()
        }
    }

    // MARK: Keys

    /// Whether keys go through the input system: the shadow has a focused field (it leads the
    /// frame while edits are in flight).
    var textActive: Bool { textShadow.state != nil }

    public override var inputContext: NSTextInputContext? { textActive ? super.inputContext : nil }

    public override func keyDown(with e: NSEvent) {
        // A shortcut the main menu owns arrives here only when its item didn't take it (say,
        // Paste with nothing to paste); it was the menu's, so it isn't also a key for Lean.
        if Self.menuOwns(e) { return }
        if let k = KeyMapping.menuKey(keyCode: e.keyCode, mods: KeyMapping.mods(e.modifierFlags)) {
            sendEditing([k], time: time(e))  // the context-menu key, even in a field
            return
        }
        if textActive {
            currentKeyEvent = e  // the original event: rebuilt ones break Korean input
            interpretKeyEvents([e])
            currentKeyEvent = nil
        } else {
            // Every character, not just the first: a synthesized event can carry a whole string.
            let evs = KeyMapping.keys(keyCode: e.keyCode, charactersIgnoringModifiers: e.charactersIgnoringModifiers,
                                      mods: KeyMapping.mods(e.modifierFlags))
            if !evs.isEmpty { sendEditing(evs, time: time(e)) }
        }
    }

    var currentKeyEvent: NSEvent?

    /// Whether a main-menu item has this key equivalent (with these modifiers).
    static func menuOwns(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods.contains(.command) || mods.contains(.control), let menu = NSApp.mainMenu,
              let key = e.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return false }
        func search(_ m: NSMenu) -> Bool {
            m.items.contains { item in
                if let sub = item.submenu, search(sub) { return true }
                return item.keyEquivalent.lowercased() == key
                    && item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                        .subtracting(.shift) == mods.subtracting(.shift)
            }
        }
        return search(menu)
    }

    // MARK: Edit menu

    // Always enabled: the frame says nothing about what can be copied or undone, so Lean ignores
    // what doesn't apply (docs/trusted.md).
    @objc func copy(_ sender: Any?) { ClipboardCopy.send(.copy, from: self) }
    @objc func cut(_ sender: Any?) { ClipboardCopy.send(.cut, from: self) }
    @objc func paste(_ sender: Any?) {
        ClipboardCopy.paste(into: self)
    }
    public override func selectAll(_ sender: Any?) { sendEditing([.selectAll]) }
    @objc func undo(_ sender: Any?) { sendEditing([.undo]) }
    @objc func redo(_ sender: Any?) { sendEditing([.redo]) }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)), #selector(copy(_:)), #selector(cut(_:)), #selector(selectAll(_:)),
             #selector(undo(_:)), #selector(redo(_:)): true
        default: true
        }
    }

    // MARK: Frames

    /// The window is closing: stop the engine (and with it the app's subscriptions) and the
    /// render loop, and stop listening to the window. A frame hop already on its way to the main
    /// thread lands on nothing: `applyLatestFrame` does nothing from here on, so no effect runs
    /// and `onApply` is not called. Idempotent.
    public func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        updateSecureInput()
        engine.stop()
        engine.abandonClipboard()
        renderLoop.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        onApply = nil
    }

    /// On the main thread, after one or more frames were published. Tools and tests that run
    /// without a run loop call it directly.
    public func applyLatestFrame() {
        guard !isShutDown, let p = engine.latest else { return }
        let previous = shown
        shown = p
        applyPendingEffects()
        setCursor(p.frame.cursor)
        textInputDidChange(p, previousFrame: previous?.frame.textInput)
        updateSecureInput()
        mirror.update(p.frame, host: self)
        controlMenu.update(p.frame.windowIndex.map { p.frame.surfaces[$0] }, through: p.throughSeq, view: self)
        onApply?(p.frame)
    }

    /// Secure input follows the focused field, the window's key state and the view's life
    /// (`SecureInputGate`).
    func updateSecureInput() {
        secureInput.set(SecureInputGate.wanted(textInput: shown?.frame.textInput,
                                               windowKey: window?.isKeyWindow ?? false,
                                               live: !isShutDown && window != nil))
    }

    /// Both the ordinary frame hop and the final close call this on main.
    /// Whichever goes first takes the effects once, in publication order.
    func applyPendingEffects() {
        guard !isShutDown else { return }
        let (effects, copies) = engine.takeDelivery()
        for (effect, copy) in effects { run(effect, copy: copy) }
        for copy in copies { copy.finish() }
    }

    private func run(_ effect: Effect, copy: ClipboardCopy?) {
        if effectHook?(effect) == true { return }
        switch effect {
        case .setClipboard(let s):
            guard !isShutDown else { return }
            let board = copy?.board ?? pasteboard
            board.clearContents()
            board.setString(s, forType: .string)
        case .beep:
            NSSound.beep()
        case .focus:
            break  // Lean's runtime already moved the focus (docs/runtime.md)
        case .setTimer, .cancelTimer:
            break  // Lean's runtime keeps the timers; the frame's `wake` drives the clock
        case .request, .cancelRequest:
            break  // the engine's World already ran it (docs/effects.md)
        case .quit:
            NSApp.terminate(nil)
        case .scrollTo:
            break  // Lean's runtime already moved the offset (docs/runtime.md)
        case .badge(let label):
            Notices.badge(label, notices)
        case let .announce(text, priority):
            Notices.announce(text, priority, element: window ?? NSApp as Any, notices)
        }
    }

    // MARK: Accessibility

    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityChildren() -> [Any]? { onMain(nil) { mirror.roots } }
    public override var accessibilityFocusedUIElement: Any? { onMain(self) { mirror.focused ?? self } }
    public override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        onMain(nil) { mirror.hitTest(screenPoint: point) } ?? super.accessibilityHitTest(point)
    }

    /// A rect in this view's logical points, in screen coordinates (y up), for AX and IME.
    func screenRect(_ r: CGRect) -> CGRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(r, to: nil))
    }
}

/// Hops from the Lean thread to the main thread at most once per run-loop turn, however many
/// frames are published meanwhile (the main thread always reads the newest).
final class MainHop: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled = false

    func request(_ body: @escaping @MainActor () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [self] in
            lock.lock()
            scheduled = false
            lock.unlock()
            MainActor.assumeIsolated { body() }
        }
    }
}
