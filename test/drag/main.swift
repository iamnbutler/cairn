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
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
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
}

try exercise()
