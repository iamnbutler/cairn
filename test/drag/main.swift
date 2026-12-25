// Exercise AppKit's handlers, the real engine queue, CAEV and the annotated
// grid. This window is never ordered on screen. All coordinates are view-local.
import AppKit
import CairnFrame
import CairnRender
import CLean
@testable import CairnHost

func check(_ ok: Bool, _ reason: String) {
    if !ok {
        FileHandle.standardError.write(Data("drag-check: \(reason)\n".utf8))
        exit(2)
    }
}

// Make the AX pointer restore deterministic even when the real mouse is outside.
final class TestWindow: NSWindow {
    override var mouseLocationOutsideOfEventStream: NSPoint { NSPoint(x: 310, y: 445) }
}

@MainActor
func exercise() throws {
    _ = NSApplication.shared
    let app = LeanApp(module: runtime_initialize_cairn_Cairn_DragTest,
                      initialize: { cairn_app_init($0, $1, $2) },
                      step: { cairn_app_step($0, $1) }, frame: { cairn_app_frame($0) },
                      codec: FrameV1Codec())
    let engine = Engine(size: Size(w: 886, h: 609), scalePercent: 200,
                        world: World(handlers: Handlers(table: [:]), devices: .inert)) { LeanCore(app) }
    let size = NSSize(width: 886, height: 609)
    let view = HostView(engine: engine, renderer: MetalRenderer(), size: size)
    view.effectHook = { _ in true }
    let window = TestWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: true)
    window.ignoresMouseEvents = true
    window.contentView = view
    let renderer = try Renderer()
    let output = URL(fileURLWithPath: "build/drag")
    engine.start()
    defer {
        view.shutDown()
        check(engine.waitUntilStopped() && engine.failure == nil && !window.isVisible, "teardown")
    }

    func frame() -> Frame {
        guard let p = engine.wait(through: engine.lastSeq) else { exit(3) }
        return p.frame
    }
    func selection(_ expected: [UInt32]) {
        let cells = frame().ax.filter { $0.control?.claim == 9201 }
        let selected = cells.filter(\.selected).compactMap { $0.control?.key }
        check(cells.count == 128 && selected == expected, "selection \(selected), wanted \(expected)")
    }
    func widths(_ a: Int32, _ b: Int32) {
        let cells = frame().ax.filter { $0.control?.claim == 9201 }
        for row in UInt32(0)..<16 {
            let pair = cells.filter { $0.control?.key == row * 8 || $0.control?.key == row * 8 + 1 }
            check(pair.map(\.rect.w) == [a, b], "widths at row \(row) were \(pair.map(\.rect.w))")
        }
    }
    func capture(_ name: String) throws {
        try renderer.image(frame()).writePNG(to: output.appendingPathComponent("\(name).png"))
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let event = NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: x, y: y), to: nil),
                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .mouseMoved: view.mouseMoved(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        case .rightMouseDragged: view.rightMouseDragged(with: event)
        case .rightMouseUp: view.rightMouseUp(with: event)
        default: exit(4)
        }
    }

    selection([0])
    widths(104, 104)
    try capture("initial")
    mouse(.leftMouseDown, 519, 362) // E9
    mouse(.leftMouseDragged, 729, 428) // G11
    selection([68,69,70,76,77,78,84,85,86])
    mouse(.leftMouseDragged, 204, 164) // B3
    let reversed: [UInt32] = (2...8).flatMap { row in (1...4).map { UInt32(8 * row + $0) } }
    selection(reversed)
    try capture("reversed")
    mouse(.leftMouseUp, 309, 197) // C4, without a corresponding move
    selection((3...8).flatMap { row in (2...4).map { UInt32(8 * row + $0) } })

    mouse(.leftMouseDown, 146, 64)
    mouse(.leftMouseDragged, -25, 68)
    widths(56, 152)
    mouse(.leftMouseDragged, 156, 64)
    widths(114, 94)
    mouse(.leftMouseUp, 178, 64)
    widths(136, 72)
    try capture("resized")
    mouse(.leftMouseDown, 160, 98) // this was B1 before resizing
    mouse(.leftMouseUp, 204, 98)
    selection([0, 1])

    mouse(.leftMouseDown, 178, 64)
    mouse(.leftMouseDragged, 158, 64)
    widths(116, 92)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    mouse(.leftMouseUp, 200, 64)
    widths(116, 92)
    view.applyLatestFrame()
    let target = view.mirror.ordered.first { $0.node.control == ControlRef(claim: 9201, key: 127) }
    check(target?.accessibilityPerformPress() == true, "AXPress")
    selection([127])
    print("drag-check: native drag, reversed range, release, divider limits, relayout, focus loss and AXPress passed")
    func reset() {
        _ = engine.restart(size: Size(w: 886, h: 609), scalePercent: 200)
        widths(104, 104)
        selection([0])
    }

    // Check the effect *before* delivering any delayed physical up. Accumulate
    // independent failures so a bad leading move cannot hide a lost release.
    var errors: [String] = []
    func beginResize() {
        reset()
        mouse(.leftMouseDown, 146, 64)
        mouse(.leftMouseDragged, 166, 64)
        widths(124, 84)
        view.applyLatestFrame()
    }
    func expectResizeHeld(_ label: String) {
        let w = frame().ax.first { $0.control == ControlRef(claim: 9201, key: 0) }?.rect.w
        if w != 124 { errors.append("\(label) changed A from 124 to \(w ?? -1)") }
    }
    for menu in [false, true] {
        beginResize()
        let a1 = view.mirror.ordered.first { $0.node.control == ControlRef(claim: 9201, key: 0) }!
        if menu {
            // Advertise a menu only to the mirror. Exercise the actual AX action
            // and restore, without opening a native menu in the test process.
            a1.node.menu = false
            check(a1.accessibilityPerformShowMenu(), "AXShowMenu")
        } else {
            check(a1.accessibilityPerformPress(), "AXPress during drag")
        }
        expectResizeHeld(menu ? "AXShowMenu" : "AXPress")
        mouse(.leftMouseUp, 211, 64)
        expectResizeHeld("late up after AX")
    }

    beginResize()
    mouse(.leftMouseDown, 204, 98)
    expectResizeHeld("new down")
    mouse(.leftMouseUp, 204, 98)
    selection([1])

    reset()
    mouse(.leftMouseDown, 204, 98)
    mouse(.leftMouseUp, 204, 98)
    selection([1])
    // Release in the one-point gap, below threshold from down. If the engine
    // coalesces the excursion away, the old B1 selection survives instead.
    let edge = Point(x: 150, y: 98)
    engine.send([.surface(place: 9200, .pointerDown(edge, .primary, clicks: 1, Mods())),
                 .surface(place: 42, .pointerHover(edge)), .pointerMove(Point(x: 204, y: 98)),
                 .pointerMove(edge), .pointerUp(Point(x: 151, y: 98), .primary, Mods())])
    selection([0])

    beginResize()
    mouse(.rightMouseDragged, 309, 164) // tracking already in progress
    expectResizeHeld("secondary tracking")

    beginResize()
    mouse(.rightMouseDown, 99, 98)
    expectResizeHeld("right down")
    mouse(.rightMouseDragged, 309, 164)
    expectResizeHeld("secondary motion")
    mouse(.rightMouseUp, 309, 164)
    mouse(.leftMouseUp, 211, 64)
    expectResizeHeld("late up after context click")

    reset()
    mouse(.leftMouseDown, 99, 98)
    mouse(.leftMouseDragged, 204, 98)
    selection([0, 1])
    mouse(.mouseMoved, 309, 164)
    let orphan = frame().ax.filter(\.selected).compactMap { $0.control?.key }
    if orphan != [0, 1] { errors.append("buttonless move selected \(orphan)") }
    mouse(.leftMouseUp, 99, 98)
    if frame().ax.filter(\.selected).count != 2 { errors.append("late up changed selection") }

    reset()
    mouse(.leftMouseDown, 146, 64)
    mouse(.leftMouseDragged, 148, 64)
    widths(104, 104)
    mouse(.leftMouseUp, 149, 64) // exact three-point threshold, up only
    widths(107, 101)

    mouse(.leftMouseDown, 149, 64)
    mouse(.leftMouseDragged, 146, 64) // three points left while still held
    widths(104, 104)
    mouse(.leftMouseUp, 146, 64)
    widths(104, 104)

    func crossEdge(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let p = view.convert(NSPoint(x: x, y: y), to: nil)
        let event = NSEvent.enterExitEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 1, trackingNumber: 0, userData: nil)!
        if type == .mouseExited { view.mouseExited(with: event) }
        else { view.mouseEntered(with: event) }
    }
    // An enter may arrive before a real drag, up, or buttonless motion.
    // Its displaced point alone must neither drag nor break the held stream.
    for next in [NSEvent.EventType.mouseMoved, .leftMouseDragged, .leftMouseUp] {
        reset()
        crossEdge(.mouseEntered, 99, 98)
        check(frame().cursor == .pointer, "entry hover when idle")
        mouse(.leftMouseDown, 99, 98)
        mouse(.leftMouseDragged, 204, 98)
        crossEdge(.mouseExited, -10, 98)
        check(frame().cursor == .arrow, "exit clears hover")
        crossEdge(.mouseEntered, 309, 164)
        selection([0, 1])
        if next == .mouseMoved {
            mouse(next, 309, 164)
            selection([0, 1])
            mouse(.leftMouseUp, 99, 98)
            selection([0, 1])
        } else {
            if next == .leftMouseDragged {
                mouse(next, 309, 98)
                selection([0, 1, 2])
            }
            mouse(.leftMouseUp, 414, 98)
            selection([0, 1, 2, 3])
        }
    }
    check(errors.isEmpty, errors.joined(separator: "\n"))
    print("drag-check: exact threshold, re-entry, buttonless move, replacement down, AX and context interruption passed")

    if CommandLine.arguments.contains("--bench") {
        var points: [Point] = []
        for i in 0..<400 {
            let x = Int32(100 + (i * 37) % 700)
            let y = Int32(90 + (i * 53) % 500)
            points.append(Point(x: x, y: y))
        }
        let motion = points.map(Event.pointerMove), hover = points.map(Event.pointerHover)
        func burst(_ label: String, _ events: [Event]) {
            _ = frame()
            let start = hostNow()
            let seq = engine.send(events)
            check(engine.wait(through: seq, timeout: 60) != nil, "burst timeout")
            print(label, events.count, "moves", (hostNow() - start) * 1000, "ms")
        }
        reset()
        for _ in 0..<6 {
            burst("hover", hover)
            mouse(.leftMouseDown, 99, 98)
            burst("cell", motion)
            mouse(.leftMouseUp, 99, 98)
            mouse(.leftMouseDown, 10, 10)
            burst("blank", motion)
            mouse(.leftMouseUp, 10, 10)
        }
    }
}

try exercise()
