import AppKit
import CairnFrame
import Metal
import QuartzCore
import Testing
@testable import CairnHost

/// A focused text field with Lean's edit semantics for the input-method events, and a switch to
/// make it disagree with the host's shadow.
final class EchoFieldCore: AppCore, @unchecked Sendable {
    private let lock = NSLock()
    private var text: [Unicode.Scalar] = Array("a😀b".unicodeScalars)
    private var sel = 3..<3
    private var marked: Range<Int>?
    private var received: [Event] = []
    var ignoreEdits = false
    var rejectedMark: String?
    var switchOnMark = false
    var switchOnClick = false
    private var clicked = false
    var guarded = false

    var events: [Event] { lock.withLock { received } }

    func start(size: Size, scalePercent: UInt32) {}

    private func replace(_ r: Range<Int>, _ s: String) -> Int {
        let lo = min(r.lowerBound, text.count), hi = min(max(r.upperBound, lo), text.count)
        text.replaceSubrange(lo..<hi, with: s.unicodeScalars)
        return lo
    }

    func step(_ events: [Event]) {
        lock.withLock {
            received += events
            guard !ignoreEdits else { return }
            for e in events {
                switch e {
                case let .insertText(s, r):
                    let lo = replace(r.map { Int($0.start)..<Int($0.end) } ?? marked ?? sel, s)
                    marked = nil
                    sel = (lo + s.unicodeScalars.count)..<(lo + s.unicodeScalars.count)
                case let .setMarked(s, a, n, r):
                    if s == rejectedMark { continue }
                    let lo = replace(r.map { Int($0.start)..<Int($0.end) } ?? marked ?? sel, s)
                    let len = s.unicodeScalars.count
                    marked = len == 0 ? nil : lo..<(lo + len)
                    sel = (lo + Int(a))..<(lo + Int(a + n))
                case .menuSelect(50, .init(claim: 7)):
                    text = Array("1234".unicodeScalars)
                    sel = 4..<4
                    marked = nil
                case .pointerDown where switchOnClick:
                    clicked = true
                    text = Array("ABCD".unicodeScalars)
                    sel = 4..<4
                    marked = nil
                case .unmark: marked = nil
                default: break
                }
            }
        }
    }

    func frame() throws -> Frame {
        lock.withLock {
            var u = String.UnicodeScalarView(); u.append(contentsOf: text)
            var input = textInput(String(u), UInt32(sel.lowerBound), UInt32(sel.upperBound),
                                  marked: marked.map { (UInt32($0.lowerBound), UInt32($0.upperBound)) })
            if clicked || (switchOnMark && marked != nil) { input.control = .init(claim: 2) }
            var frame = Frame(size: Size(w: 200, h: 100), draws: [], ax: [], textInput: input, cursor: .text, effects: [])
            if guarded { frame.closeDecision = .accept }
            return frame
        }
    }
}

/// An app with no text field that records what it receives.
final class KeyLogCore: AppCore, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [[Event]] = []
    var batches: [[Event]] { lock.withLock { received } }
    var events: [Event] { batches.flatMap { $0 } }
    func start(size: Size, scalePercent: UInt32) {}
    func step(_ events: [Event]) { lock.withLock { received.append(events) } }
    func frame() throws -> Frame {
        Frame(size: Size(w: 200, h: 100), draws: [], ax: [], textInput: nil, cursor: .arrow, effects: [])
    }
}

final class TestRenderer: FrameRenderer {
    let device = MTLCreateSystemDefaultDevice()!
    func configure(_ layer: CAMetalLayer) { layer.device = device }
    func draw(_ frame: Frame, to drawable: CAMetalDrawable, viewport: Viewport) {}
}

@MainActor
@Suite(.serialized) struct HostViewTextInputTests {
    func make(_ core: EchoFieldCore) -> HostView {
        let engine = Engine(size: Size(w: 200, h: 100), scalePercent: 200, clock: false) { core }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 100))
        engine.start()
        settle(view)
        return view
    }

    func settle(_ view: HostView) {
        _ = view.engine.wait(through: view.engine.lastSeq)
        view.applyLatestFrame()
    }

    @Test func compositionRoundTrip() {
        let core = EchoFieldCore()
        let view = make(core)
        defer { view.engine.stop() }
        // "a😀b", caret at the end: UTF-16 offset 4.
        #expect(view.selectedRange() == NSRange(location: 4, length: 0))
        #expect(view.markedRange().location == NSNotFound)

        // Answers come from the shadow at once, before Lean has run.
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())
        #expect(view.markedRange() == NSRange(location: 4, length: 1))
        #expect(view.selectedRange() == NSRange(location: 5, length: 0))

        view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.hasMarkedText())
        #expect(view.attributedSubstring(forProposedRange: NSRange(location: 0, length: 5), actualRange: nil)?.string == "a😀b日")

        settle(view)
        #expect(view.shadowDivergences.isEmpty)
        #expect(view.textShadow.state?.text == "a😀b日")
        #expect(core.events.contains(.setMarked("に", selStart: 1, selLen: 0, replacing: nil)))
    }

    @Test func replacementRangeSplittingASurrogateIsSnapped() {
        let core = EchoFieldCore()
        let view = make(core)
        defer { view.engine.stop() }
        // UTF-16 2..<3 starts inside 😀; it becomes scalar range 1..<2 (the whole emoji).
        view.insertText("x", replacementRange: NSRange(location: 2, length: 1))
        settle(view)
        #expect(core.events.last == .insertText("x", replacing: ScalarRange(start: 1, end: 2)))
        #expect(view.textShadow.state?.text == "axb")
        #expect(view.shadowDivergences.isEmpty)
    }

    @Test func outOfBoundsReplacementIsClamped() {
        let core = EchoFieldCore()
        let view = make(core)
        defer { view.engine.stop() }
        view.insertText("!", replacementRange: NSRange(location: 99, length: 5))
        settle(view)
        #expect(core.events.last == .insertText("!", replacing: ScalarRange(start: 3, end: 3)))
        #expect(view.textShadow.state?.text == "a😀b!")
    }

    @Test func divergenceIsRecordedAndLeanWins() {
        let core = EchoFieldCore()
        let view = make(core)
        defer { view.engine.stop() }
        core.ignoreEdits = true
        view.insertText("z", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.textShadow.state?.text == "a😀bz")
        settle(view)
        #expect(view.shadowDivergences.count == 1)
        #expect(view.textShadow.state?.text == "a😀b")
    }

    static func keyEvent(_ s: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: hostNow(), windowNumber: 0,
                         context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0)!
    }

    // Accessibility tools type with synthesized key events (keyCode 0, the text in the event's
    // Unicode string): one per character, back to back, or several characters in one. Both must
    // land whole, as they do in an NSTextView.
    @Test func synthesizedTypingLandsWhole() {
        let core = EchoFieldCore()
        let view = make(core)
        defer { view.engine.stop() }
        view.keyDown(with: Self.keyEvent("Walk to"))
        for c in " the cairn" { view.keyDown(with: Self.keyEvent(String(c))) }
        #expect(view.textShadow.state?.text == "a😀bWalk to the cairn")
        settle(view)
        #expect(view.textShadow.state?.text == "a😀bWalk to the cairn")
        #expect(view.shadowDivergences.isEmpty)
        #expect(core.events.first == .insertText("Walk to", replacing: nil))
    }

    @Test func synthesizedTypingWithoutAFieldIsEveryKey() {
        let core = KeyLogCore()
        let engine = Engine(size: Size(w: 200, h: 100), scalePercent: 200, clock: false) { core }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 100))
        engine.start()
        defer { engine.stop() }
        settle(view)
        #expect(!view.textActive)
        view.keyDown(with: Self.keyEvent("Hi!"))
        settle(view)
        #expect(core.events == [.key(.char("h"), Mods()), .key(.char("i"), Mods()), .key(.char("!"), Mods())])
    }

    @Test func selectedRangeIsNeverNotFound() {
        let core = EchoFieldCore()
        let engine = Engine(size: Size(w: 200, h: 100), scalePercent: 200, clock: false) { core }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 100))
        // No frame yet, so no field.
        #expect(view.selectedRange() == NSRange(location: 0, length: 0))
    }
}


/// Hold the unnumbered step between versions 1 and 2. With automatic clocks
/// disabled the step comes from the first frame's wake instead of startup.
private final class AXClockCore: AppCore, @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let published = DispatchSemaphore(value: 0)
    let boot: Bool
    private var initial = true

    init(boot: Bool) { self.boot = boot }
    func start(size: Size, scalePercent: UInt32) {}
    func step(_ events: [Event]) {
        if initial {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            initial = false
        }
    }
    func frame() throws -> Frame {
        let field = AxNode(control: .init(claim: 42), role: .textField,
                           rect: Rect(x: initial ? 0 : 50, y: 0, w: 40, h: 20), label: "Name", menu: false)
        return Frame(size: Size(w: 200, h: 100), draws: [], ax: [field],
                     wake: initial && !boot ? HostClock.monoMs() : nil)
    }
}

@MainActor @Suite(.serialized) struct AXAdmissionTests {
    @Test(arguments: [false, true])
    func unnumberedStep(boot: Bool) throws {
        let core = AXClockCore(boot: boot)
        let engine = Engine(size: Size(w: 200, h: 100), scalePercent: 200, world: World(devices: .inert),
                            clock: boot) { core }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 200, height: 100))
        engine.onPublish = { if $0.version == 2 { core.published.signal() } }
        engine.start()
        defer { core.release.signal(); view.shutDown(); _ = engine.waitUntilStopped() }
        try #require(core.started.wait(timeout: .now() + 5) == .success)
        view.applyLatestFrame()
        let field = try #require(view.mirror.byKey["^42"])
        func refused() {
            #expect(!field.accessibilityPerformPress())
            #expect(!field.accessibilityPerformShowMenu())
            field.setAccessibilityFocused(true)
            #expect(engine.lastSeq == 0)
        }
        refused()
        core.release.signal()
        try #require(core.published.wait(timeout: .now() + 5) == .success)
        #expect(engine.latest?.throughSeq == view.shown?.throughSeq)
        #expect(engine.latest?.version != view.shown?.version)
        refused()
        view.applyLatestFrame()
        #expect(view.mirror.byKey["^42"] === field && field.node.rect.x == 50)
        view.isHidden = true
        refused()
        view.isHidden = false
        let real = field.node
        field.node.rect = Rect(x: 0, y: 0, w: 40, h: 20)
        refused()
        field.node = real
        #expect(field.accessibilityPerformPress())
        #expect(engine.lastSeq == 3)
        try #require(engine.wait(through: 3) != nil)
        view.applyLatestFrame()
        engine.stop()
        #expect(!field.accessibilityPerformPress())
        #expect(engine.lastSeq == 3)
    }
}

extension HostViewTextInputTests {
    @Test func diagnosticOmitsLegacyFieldContents() throws {
        let core = EchoFieldCore()
        let view = make(core)
        let board = NSPasteboard(name: .init("cairn.input." + UUID().uuidString))
        view.pasteboard = board
        defer { view.shutDown(); board.releaseGlobally() }
        core.ignoreEdits = true
        let marker = "private-legacy-sentinel"
        view.setMarkedText(marker, selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(view)
        let record = try #require(view.shadowDivergences.last)
        #expect(record.expected?.text.contains(marker) == true)
        #expect(record.actual?.text == "a😀b")
        #expect(!record.diagnostic.contains(marker))
        #expect(!record.diagnostic.contains("a😀b"))
        #expect(record.diagnostic.contains("mark=3..<26"))
        #expect(record.diagnostic.contains("sel=6..<6"))
        #expect(record.diagnostic.contains("^1 bytes=6"))
    }
}

extension HostViewTextInputTests {
    @Test func preserveShiftOnlyForInterpretedReturn() {
        let core = EchoFieldCore(), view = make(core)
        defer { view.shutDown() }
        for code: UInt16 in [36, 76, 0] {
            view.currentKeyEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                timestamp: hostNow(), windowNumber: 0, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)
            view.doCommand(by: NSSelectorFromString("insertNewline:"))
            view.doCommand(by: NSSelectorFromString("insertNewlineIgnoringFieldEditor:"))
            view.currentKeyEvent = nil
            view.doCommand(by: NSSelectorFromString("insertNewline:"))
            settle(view)
            #expect(Array(core.events.suffix(3)) == [
                .key(.enter, Mods(shift: code != 0)), .key(.enter, Mods(option: true)), .key(.enter, Mods())
            ])
        }
    }

    @Test func replacementAfterToolbarFreeMenu() throws {
        _ = NSApplication.shared
        for marked in [false, true] {
            for changesText in [false, true] {
                let core = EchoFieldCore(), v = make(core), e = v.engine
                let board = NSPasteboard(name: .init("cairn.menu." + UUID().uuidString))
                v.pasteboard = board
                defer { v.shutDown(); _ = e.waitUntilStopped(); board.releaseGlobally() }
                let surfaces = SurfaceHost(engine: e, mode: .detached) { TestRenderer() }
                let config = CairnApp.Config(title: "Menu", size: Size(w: 200, h: 100)) { core }
                let window = config.makeWindow(view: v, surfaces: surfaces, first: v.shown?.frame)
                window.ignoresMouseEvents = true
                #expect(window.toolbar == nil && !window.isVisible && !window.isKeyWindow)
                e.send([.insertText("559934", replacing: .init(start: 0, end: 3))])
                settle(v)
                let ref = ControlRef(claim: changesText ? 7 : 8)
                surfaces.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(menu: [
                    .init(kind: .submenu, label: "Edit"),
                    .init(kind: .item, label: changesText ? "Undo" : "Show Info", control: ref, parent: 0)
                ]))]))
                let (menu, index) = try #require(surfaces.bar?.find(ref.label))
                let gate = try #require(e.reserve(.pointerExit, copy: nil, blocked: true))
                menu.performActionForItem(at: index)
                #expect(surfaces.bar?.lastSeq == gate + 1)
                #expect(!v.textShadow.tainted && !v.textShadow.predicted && v.textShadow.state?.text == "559934")
                let range = NSRange(location: 3, length: 1)
                if marked {
                    v.setMarkedText("7", selectedRange: .init(location: 1, length: 0), replacementRange: range)
                } else {
                    v.insertText("7", replacementRange: range)
                }
                e.resolve(gate, .pointerExit)
                settle(v)
                #expect(core.events.contains(.menuSelect(place: 50, ref)))
                let expected = changesText ? "1234" : "559734"
                #expect(v.shown?.frame.textInput?.text == expected)
                #expect(v.textShadow.state?.text == expected)
                #expect(changesText == (core.events.last == .menuSelect(place: 50, ref)))
                #expect(v.hasMarkedText() == (marked && !changesText))
                #expect(v.shown?.throughSeq == e.lastSeq)
                v.insertText("8", replacementRange: range)
                settle(v)
                #expect(v.textShadow.state?.text == (changesText ? "1238" : "559834"))
            }
        }
    }

    @Test func explicitRangesRequireThePredictedField() {
        let mark = String(repeating: "界", count: 342)
        for published in [false, true] {
            for range in [NSRange(location: 2, length: 1), NSRange(location: 1, length: 342)] {
                let core = EchoFieldCore()
                core.rejectedMark = mark
                core.guarded = true
                let v = make(core), e = v.engine
                let board = NSPasteboard(name: .init("cairn.range." + UUID().uuidString))
                v.pasteboard = board
                defer { v.shutDown(); board.releaseGlobally() }
                e.send([.insertText("1234", replacing: .init(start: 0, end: 3))])
                settle(v)
                func compose() {
                    v.setMarkedText(mark, selectedRange: .init(location: 0, length: 0),
                                    replacementRange: .init(location: 1, length: 1))
                }
                if published {
                    compose()
                    #expect(e.wait(through: e.lastSeq) != nil)
                }
                let gate = e.reserve(.pointerExit, copy: nil, blocked: true)!
                if !published { compose() }
                v.insertText("7", replacementRange: range)
                e.send([.key(.enter, Mods())])
                #expect(!e.shouldClose(.window))
                e.resolve(gate, .pointerExit)
                settle(v)
                #expect(e.acceptsInput)
                #expect(v.textShadow.state?.text == "1234")
                #expect(v.shown?.throughSeq == e.lastSeq)
                v.insertText("7", replacementRange: .init(location: 2, length: 1))
                settle(v)
                #expect(v.textShadow.state?.text == "1274")
            }
        }
    }

    @Test func explicitRangesUseExactBytesAndIncarnation() {
        let core = EchoFieldCore()
        let decomposed = "e\u{301}"
        core.rejectedMark = decomposed
        let v = make(core), e = v.engine
        let board = NSPasteboard(name: .init("cairn.range." + UUID().uuidString))
        v.pasteboard = board
        defer { v.shutDown(); board.releaseGlobally() }
        e.send([.insertText("é34", replacing: .init(start: 0, end: 3))])
        settle(v)
        let first = NSRange(location: 0, length: 1), sel = NSRange(location: 0, length: 0)
        v.setMarkedText(decomposed, selectedRange: sel, replacementRange: first)
        v.setMarkedText("7", selectedRange: sel, replacementRange: .init(location: 2, length: 1))
        settle(v)
        #expect(v.textShadow.state?.text == "é34")
        // Valid consecutive replacements against a prediction still work.
        v.setMarkedText("文", selectedRange: sel, replacementRange: first)
        v.setMarkedText("字", selectedRange: sel, replacementRange: first)
        v.insertText("1", replacementRange: first)
        settle(v)
        #expect(v.textShadow.state?.text == "134")
        v.setMarkedText("1", selectedRange: sel, replacementRange: first)
        let seq = e.restart(size: .init(w: 200, h: 100), scalePercent: 100)
        #expect(e.wait(through: seq) != nil)
        v.insertText("2", replacementRange: first)
        settle(v)
        #expect(v.textShadow.state?.text == "134")
        v.insertText("5", replacementRange: .init(location: NSNotFound, length: 0))
        settle(v)
        #expect(v.textShadow.state?.text == "534")
        // A different field can contain the exact same bytes.
        core.switchOnMark = true
        v.setMarkedText("5", selectedRange: sel, replacementRange: first)
        v.insertText("9", replacementRange: first)
        settle(v)
        #expect(v.textShadow.state?.text == "534")
        #expect(v.textShadow.state?.control == ControlRef(claim: 2))
        // The raw Engine API still forwards explicit ranges unchanged.
        e.send([.insertText("9", replacing: .init(start: 0, end: 1))])
        settle(v)
        #expect(v.textShadow.state?.text == "934")
    }
}

extension HostViewTextInputTests {
    @Test func clickChangesTheTargetOfImplicitTextOnly() {
        for published in [false, true] {
            let core = EchoFieldCore()
            core.switchOnClick = true
            let v = make(core), e = v.engine
            let board = NSPasteboard(name: .init("cairn.click." + UUID().uuidString))
            v.pasteboard = board
            defer { v.shutDown(); board.releaseGlobally() }
            e.send([.insertText("1234", replacing: .init(start: 0, end: 3))])
            settle(v)
            let gate = published ? nil : e.reserve(.pointerExit, copy: nil, blocked: true)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: hostNow(), windowNumber: 0, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { v.mouseDown(with: event) } else { v.mouseUp(with: event) }
            }
            if published { #expect(e.wait(through: e.lastSeq) != nil) }
            let last = NSRange(location: 3, length: 1)
            #expect(v.attributedSubstring(forProposedRange: last, actualRange: nil)?.string == "4")
            v.insertText("7", replacementRange: last)
            v.insertText("!", replacementRange: .init(location: NSNotFound, length: 0))
            if let gate { e.resolve(gate, .pointerExit) }
            settle(v)
            #expect(v.textShadow.state?.text == "ABCD!")
            v.insertText("7", replacementRange: last)
            settle(v)
            #expect(v.textShadow.state?.text == "ABC7!")
        }
    }
}
