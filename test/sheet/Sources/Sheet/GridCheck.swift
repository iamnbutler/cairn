import AppKit
import CairnFrame
import CairnHost
import CairnRender
import Synchronization

/// Observe only the separate, untimed pass, after engine coalescing.
final class GridTrace: BoundaryCodec {
    let events = Mutex<[Event]>([])
    let base: any BoundaryCodec

    init(_ base: any BoundaryCodec) { self.base = base }

    func encode(_ input: [Event]) -> [UInt8] {
        events.withLock { $0.append(contentsOf: input) }
        return base.encode(input)
    }

    func decodeFrame(_ bytes: UnsafeRawBufferPointer) throws -> Frame {
        try base.decodeFrame(bytes)
    }

    func take() -> [Event] {
        events.withLock { recorded in
            defer { recorded.removeAll() }
            return recorded.filter { if case .clock = $0 { false } else { true } }
        }
    }
}

/// Linked worksheet, native event delivery and private clipboard. Never show the window.
@MainActor
enum GridCheck {
    static func element(_ view: HostView, _ id: String) throws -> NSAccessibilityElement {
        var children = view.accessibilityChildren() ?? []
        while let child = children.popLast() {
            guard let item = child as? NSAccessibilityElement else { continue }
            if item.accessibilityIdentifier() == id { return item }
            children.append(contentsOf: item.accessibilityChildren() ?? [])
        }
        throw SaveCheck.Failure("no AX element \(id)")
    }

    static func run(app: LeanApp, size: Size) -> Int32 {
        do {
            try exercise(app, size)
            if CommandLine.arguments.contains("--bench") {
                var traced = app
                traced.codec = GridTrace(app.codec)
                try exercise(traced, size)
            }
            print("worksheet grid PASS")
            return 0
        } catch {
            print("worksheet grid failed: \(error)")
            return 1
        }
    }

    static func exercise(_ app: LeanApp, _ size: Size) throws {
        let require = SaveCheck.require
        NSApplication.shared.setActivationPolicy(.prohibited)
        let world = World(devices: .inert)
        world.holdRequests()
        let config = CairnApp.Config(title: "Worksheet", size: size, toolbar: worksheetToolbar()) {
            ReplayCore(app)
        }
        let engine = Engine(size: size, scalePercent: 200, world: world, makeCore: config.makeCore)
        let view = HostView(engine: engine, renderer: config.makeRenderer(),
                            size: NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
        let board = NSPasteboard(name: .init("cairn.grid.\(UUID().uuidString)"))
        view.pasteboard = board
        view.effectHook = { if case .setClipboard = $0 { false } else { true } }
        let surfaces = SurfaceHost(engine: engine, mode: .live) { MetalRenderer() }
        NSApp.mainMenu = CairnApp.menu(title: config.title)
        view.onApply = { surfaces.apply($0) }
        engine.start()
        defer {
            view.shutDown()
            _ = engine.waitUntilStopped()
            board.releaseGlobally()
        }
        guard var frame = engine.wait(through: 0)?.frame else { throw SaveCheck.Failure("startup") }
        let window = config.makeWindow(view: view, surfaces: surfaces, first: frame, persistToolbar: false)
        window.ignoresMouseEvents = true
        func settle(_ events: [Event] = []) throws {
            guard let p = engine.wait(through: engine.send(events)) else { throw SaveCheck.Failure("frame timeout") }
            view.applyLatestFrame()
            frame = p.frame
            try require(!window.isVisible && !window.isKeyWindow, "window shown")
        }
        try settle()
        func node(_ claim: UInt32, _ key: UInt32 = 0) throws -> AxNode {
            guard let n = frame.ax.first(where: { $0.control == .init(claim: claim, key: key) }) else {
                throw SaveCheck.Failure("missing ^\(claim)#\(key)")
            }
            return n
        }
        func entry(_ role: UInt32 = 0) throws -> AxNode {
            let fields = frame.ax.filter { item in
                guard let ref = item.control else { return false }
                return ref.claim == 25 && ref.key % 2 == role
            }
            guard fields.count == 1 else { throw SaveCheck.Failure("editor role \(role)") }
            return fields[0]
        }
        func cell(_ key: UInt32) throws -> AxNode { try node(16, key) }
        func center(_ node: AxNode) -> Point {
            let r = node.rect
            return Point(x: r.x + r.w / 2, y: r.y + r.h / 2)
        }
        func mouse(_ type: NSEvent.EventType, _ point: Point, _ clicks: Int = 1) {
            let local = NSPoint(x: CGFloat(point.x), y: CGFloat(point.y))
            let e = NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: e)
            case .leftMouseDragged: view.mouseDragged(with: e)
            case .leftMouseUp: view.mouseUp(with: e)
            case .mouseMoved: view.mouseMoved(with: e)
            default: preconditionFailure()
            }
        }
        func click(_ n: AxNode, _ count: Int = 1) {
            mouse(.leftMouseDown, center(n), count)
            mouse(.leftMouseUp, center(n), count)
        }
        func type(_ char: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
            window.firstResponder?.keyDown(with: e)
        }
        func send(_ selector: Selector) throws {
            try require(NSApp.sendAction(selector, to: view, from: nil), "edit action \(selector)")
        }
        if CommandLine.arguments.contains("--bench") {
            try benchmark(engine, frame, app.codec as? GridTrace)
            return
        }
        try ToolbarCheck.capture(window, frame, "grid-opening")
        try click(cell(1))
        type("6", 22)
        type("7", 26)
        try settle()
        try require(frame.textInput?.text == "67", "A1 draft")
        try ToolbarCheck.capture(window, frame, "grid-draft")
        try click(cell(2))
        try settle()
        try ToolbarCheck.capture(window, frame, "grid-click")
        print("click B1 · A1=\(try cell(1).value.debugDescription), B1 selected=\(try cell(2).selected)")
        try require(try cell(1).value == "67" && cell(2).selected, "click dropped A1")
        if CommandLine.arguments.contains("--clipboard-order") {
            func drainPaste() throws {
                let target = engine.lastSeq
                let deadline = hostNow() + 10
                while (view.shown?.throughSeq ?? 0) < target && hostNow() < deadline {
                    view.applyLatestFrame()
                    _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
                }
                guard let shown = view.shown, shown.throughSeq >= target else { throw SaveCheck.Failure("paste timeout") }
                frame = shown.frame
            }
            for cut in [false, true] {
                try click(cell(1))
                try settle()
                board.clearContents()
                try require(board.setString("9988", forType: .string), "seed")
                try send(cut ? #selector(NSText.cut(_:)) : #selector(NSText.copy(_:)))
                try click(cell(cut ? 4 : 2))
                try send(#selector(NSText.paste(_:)))
                try click(cell(3))
                type("8", 28)
                try drainPaste()
                let value = try cell(cut ? 4 : 2).value
                let copied = board.string(forType: .string)
                print("no-gap cut=\(cut) destination=\(value) board=\(copied.debugDescription)")
                try require(try cell(1).value == (cut ? "" : "67") && value == "67" && copied == "67\n" &&
                    entry().label == "C1" && frame.textInput?.text == "8", "clipboard ordering")
                try settle([.key(.escape, Mods())])
            }
            try click(node(24))
            try settle()
            let mixed = "\t0\t\"5\"\" pipe\"\t=1+1\n\t\t\t\n"
            for cut in [false, true] {
                try click(cell(13))
                try settle([.paste("erase")])
                try click(cell(1))
                try settle([.paste(mixed)])
                board.clearContents()
                try send(cut ? #selector(NSText.cut(_:)) : #selector(NSText.copy(_:)))
                try click(cell(5))
                try send(#selector(NSText.paste(_:)))
                try click(cell(17))
                type("8", 28)
                try drainPaste()
                try require(try cell(3).value == (cut ? "" : "5\" pipe") && cell(5).value.isEmpty &&
                    cell(6).value == "0" && cell(7).value == "5\" pipe" && cell(8).value == "2" &&
                    cell(13).value.isEmpty && board.string(forType: .string) == mixed &&
                    entry().control?.key == 288 && frame.textInput?.text == "8", "mixed no-gap ordering")
                print("no-gap mixed Sheet 2 cut=\(cut) source and trailing blank row preserved")
                try settle([.key(.escape, Mods())])
            }
            try click(cell(1))
            try settle()
            let amount = "-" + String(repeating: "8", count: 60)
            try settle([.paste(amount + "\t1")])
            let expected = "-" + String(repeating: "8", count: 59) + "7"
            guard let total = frame.ax.first(where: { $0.control?.claim == 55 && $0.value == expected })
            else { throw SaveCheck.Failure("missing overflow total") }
            board.clearContents()
            try require(board.setString("9988", forType: .string), "clipboard seed")
            try click(total)
            try send(#selector(NSText.copy(_:)))
            try click(cell(6))
            try send(#selector(NSText.paste(_:)))
            try drainPaste()
            print("no-gap summary destination", try cell(6).value, "board", board.string(forType: .string) ?? "")
            try require(try cell(6).value == expected && board.string(forType: .string) == expected,
                        "overflow clipboard ordering")

            // Copy must transfer a number, even if its display is rounded,
            // decorated or a fraction. B1 starts as 23 and C1 sums it.
            let whole = String(repeating: "7", count: 60)
            let positive = whole + ".125"
            let negative = "=-" + whole + "-1/3"
            let denominator = "1" + String(repeating: "0", count: 35)
            let third = "-2" + String(repeating: "3", count: 59) + "2/3"
            let tiny = "0." + String(repeating: "0", count: 34) + "1"
            func roundTrip(_ input: String, _ style: UInt32, _ exact: String, _ result: String) throws {
                try click(cell(1))
                try settle([.paste(input + "\t23\t=SUM(B1)")])
                try click(cell(1))
                try settle()
                guard let format = frame.ax.first(where: {
                    $0.control?.claim == 50 && $0.control!.key % 256 == style
                }) else { throw SaveCheck.Failure("missing number style") }
                click(format)
                try settle()
                guard let target = frame.ax.first(where: {
                    $0.control?.claim == 55 && $0.control!.key % 256 == 3
                }) else { throw SaveCheck.Failure("missing overflow for style \(style)") }
                board.clearContents()
                try require(board.setString("9988", forType: .string), "unrelated seed")
                click(target)
                try send(#selector(NSText.copy(_:)))
                try click(cell(2))
                try send(#selector(NSText.paste(_:)))
                try drainPaste()
                let copied = board.string(forType: .string)
                print("exact copy", style, copied ?? "", "B1", try cell(2).value, "SUM", try cell(3).value)
                try require(try copied == exact && target.value == exact && frame.textInput?.text == exact &&
                            cell(2).value == result && cell(3).value == result, "lossy numeric Copy style \(style)")
                try settle([.undo])
                try require(try cell(2).value == "23" && cell(3).value == "23", "Copy added history")
            }
            for style: UInt32 in 0...4 { try roundTrip(positive, style, positive, positive) }
            try roundTrip(negative, 0, "=" + third, third)
            try roundTrip(tiny, 0, tiny, "1/" + denominator)
            print("exact amount · every number style, signed ratio, 35 places, immediate Paste, dependent sum and Undo")

            try click(cell(1))
            try settle([.paste("=D1*D1\t42\t=SUM(B1)\t" + String(repeating: "7", count: 600))])
            try click(cell(5))
            try settle([.paste("77"), .undo])
            try click(cell(1))
            try settle()
            let product = try cell(1).value
            guard product.utf8.count == 1200,
                  let full = frame.ax.first(where: { $0.control?.claim == 55 && $0.value == product })
            else { throw SaveCheck.Failure("missing full product") }
            board.clearContents()
            try require(board.setString("9988", forType: .string), "large clipboard seed")
            click(full)
            try send(#selector(NSText.copy(_:)))
            try click(cell(2))
            try send(#selector(NSText.paste(_:)))
            try drainPaste()
            try require(try board.string(forType: .string) == product && cell(2).value == "42" &&
                        cell(3).value == "42", "oversized amount changed cells or lost precision")
            try settle([.redo])
            try require(try cell(5).value == "77", "oversized Paste lost Redo")
            print("exact amount · full 1200 bytes copied, Paste refused, 42 and Redo preserved")
            return
        }
        try settle([.undo])
        try require(try cell(1).value.isEmpty && cell(1).selected, "single undo")
        type("6", 22)
        type("7", 26)
        type("\u{1b}", 53)
        try click(cell(2))
        try settle()
        try require(try cell(1).value.isEmpty && cell(2).selected, "Escape wrote A1")

        func selection(_ expected: [UInt32]) throws {
            let selected = frame.ax.filter { $0.selected && $0.control?.claim == 16 }.compactMap { $0.control?.key }
            try require(selected == expected, "selection \(selected), expected \(expected)")
        }
        func has(_ label: String) -> Bool { frame.ax.contains { $0.label == label } }
        func at(_ p: Point, _ dx: Int32, _ dy: Int32 = 0) -> Point { Point(x: p.x + dx, y: p.y + dy) }
        func menu(_ id: String) throws {
            guard let (m, i) = surfaces.bar?.find(id) else { throw SaveCheck.Failure("menu \(id)") }
            m.update()
            try require(m.items[i].isEnabled, "disabled \(id)")
            m.performActionForItem(at: i)
        }
        func paste(_ text: String?) throws {
            board.clearContents()
            if let text { try require(board.setString(text, forType: .string), "seed board") }
            try send(#selector(NSText.paste(_:)))
            try settle()
        }
        func drag(_ start: Point, _ end: Point) {
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, end)
            mouse(.leftMouseUp, end)
        }
        func snapshot(_ name: String, small: Bool = false) throws {
            try ToolbarCheck.capture(window, frame, name)
            if small {
                let url = sheetPackage.appendingPathComponent("build/toolbar-check/\(name)-1x.png")
                try Renderer().image(frame, scale: 1).writePNG(to: url)
            }
        }
        func windowSize(_ w: Int32, _ h: Int32) throws {
            window.setContentSize(NSSize(width: CGFloat(w), height: CGFloat(h)))
            try settle()
            try require(frame.size == Size(w: w, h: h), "offscreen window size \(frame.size)")
        }

        if CommandLine.arguments.contains("--editor-identity") {
            // The old A1 range is legal for B1 and the bytes are identical.
            // The actual control ref is what distinguishes these targets.
            let last = NSRange(location: 3, length: 1)
            func replace(_ value: String, mark: Bool) {
                if mark {
                    view.setMarkedText(value, selectedRange: NSRange(location: 1, length: 0), replacementRange: last)
                } else {
                    view.insertText(value, replacementRange: last)
                }
            }
            var stale = 0
            for published in [false, true] {
                for mark in [false, true] {
                    try click(cell(1))
                    try settle([.paste("1234\t1234")])
                    try click(cell(1))
                    try settle()
                    try require(try cell(1).value == "1234" && cell(2).value == "1234" &&
                        frame.textInput?.control == .init(claim: 25) && frame.textInput?.text == "1234", "A1 basis")
                    try click(cell(2))
                    let seq = engine.lastSeq
                    if published { try require(engine.wait(through: seq) != nil, "pending B1 publication") }
                    try require((view.shown?.throughSeq ?? 0) < seq, "B1 already adopted")
                    replace("7", mark: mark)
                    type("\r", 36)
                    try settle()
                    let a = try cell(1).value, b = try cell(2).value
                    print("unadopted B1", "published", published, "mark", mark, "after Return", a, b)
                    guard a == "1234", b == "1234", !view.hasMarkedText() else {
                        stale += 1
                        continue
                    }
                    try selection([10])
                    try click(cell(2))
                    try settle()
                    try require(frame.textInput?.control == .init(claim: 25, key: 2), "B1 identity")
                    replace("9", mark: mark)
                    try settle()
                    try require(frame.textInput?.text == "1239" && view.hasMarkedText() == mark, "fresh correction")
                    if mark { view.insertText("9", replacementRange: NSRange(location: NSNotFound, length: 0)) }
                    type("\r", 36)
                    try settle()
                    try require(try cell(2).value == "1239" && cell(1).value == "1234", "fresh commit")
                    try menu("^31")
                    try settle()
                    try require(try cell(2).value == "1234" && frame.textInput?.control == .init(claim: 25, key: 2),
                                "Undo must restore B1 focus")
                }
            }
            try require(stale == 0, "\(stale) stale corrections committed to B1")
            // Valid predictions at the same editor can build on one another.
            // Rendering the inline editor must not change B1's primary ref.
            try click(cell(2), 2)
            try settle()
            try require(frame.textInput?.control == .init(claim: 25, key: 2), "inline B1")
            replace("6", mark: true)
            replace("8", mark: true)
            try settle()
            try require(frame.textInput?.text == "1238" && view.hasMarkedText() &&
                        frame.textInput?.control == .init(claim: 25, key: 2), "consecutive explicit marks")
            view.insertText("8", replacementRange: NSRange(location: NSNotFound, length: 0))
            try click(node(25, 3))
            try settle()
            try require(frame.textInput?.text == "1238" && frame.textInput?.control == .init(claim: 25, key: 3),
                        "B1 entry bar")
            try click(node(25, 2))
            try settle()
            try require(frame.textInput?.control == .init(claim: 25, key: 2), "return to B1")
            type("\u{1b}", 53)
            try settle()
            try click(cell(1))
            try settle()
            try click(cell(2))
            type("9", 25)
            type("\r", 36)
            try settle()
            try require(try cell(1).value == "1234" && cell(2).value == "9", "implicit typing after click")
            try require(view.shadowDivergences.isEmpty, "unexpected replacement divergence")
            print("grid · stale insert and mark blocked, fresh explicit and rapid implicit accepted")

            // A replacement can be based on a predicted mark that Lean refused.
            // Check both an impossible span and a stale but numerically valid span.
            try click(cell(1))
            try settle()
            try paste("1234")
            let middle = NSRange(location: 1, length: 1)
            let longMark = String(repeating: "界", count: 342)
            func startReplacement() throws {
                try click(cell(1), 2)
                view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
                try settle()
                try require(try node(25).label == "A1" && frame.textInput?.selection.start == 4, "replacement baseline")
            }
            func predictMark(_ text: String) {
                view.setMarkedText(text, selectedRange: NSRange(location: 0, length: 0), replacementRange: middle)
            }
            for published in [false, true] {
                for target in [NSRange(location: 1, length: 342), NSRange(location: 2, length: 1)] {
                    try startReplacement()
                    predictMark(longMark)
                    if published {
                        let seq = engine.lastSeq
                        try require(engine.wait(through: seq) != nil && (view.shown?.throughSeq ?? 0) < seq,
                                    "first refusal should be published but unapplied")
                    }
                    view.insertText("7", replacementRange: target)
                    type("\r", 36)
                    try settle()
                    try require(try cell(1).value == "1234" && frame.textInput?.text == "1234" &&
                                !view.hasMarkedText(), "stale IME target \(target) committed")
                    print("grid · unapplied replacement", target, "published", published, "Return", try cell(1).value)
                }
            }
            try startReplacement()
            let originalInput = frame.textInput
            let beforeRefusal = view.shadowDivergences.count
            predictMark(longMark)
            try settle()
            try require(frame.textInput == originalInput && view.shadowDivergences.count == beforeRefusal + 1 &&
                        view.textShadow.state == frame.textInput.map(FieldState.init), "explicit refusal")
            predictMark("9")
            try settle()
            try require(view.hasMarkedText() && frame.textInput?.text == "1934", "first explicit retry")
            let noRange = NSRange(location: NSNotFound, length: 0)
            view.insertText("9", replacementRange: noRange)
            type("\r", 36)
            try settle()
            try require(try cell(1).value == "1934", "explicit retry commit")
            try menu("^31")
            try settle()
            try startReplacement()
            predictMark("8")
            predictMark("90")
            view.insertText("5", replacementRange: NSRange(location: 1, length: 2))
            try settle()
            try require(frame.textInput?.text == "1534" && !view.hasMarkedText() &&
                        view.shadowDivergences.count == beforeRefusal + 1, "valid chained replacements")
            type("\u{1b}", 53)
            try settle()
            try require(try cell(1).value == "1234", "Escape after chained replacements")
            print("grid · acknowledged retry and sequential explicit marks")
            try click(cell(1))
            try settle([.paste("1234")])
            try menu("^24")
            try settle([.paste("1234")])
            let other = frame.textInput?.control
            try require(other == .init(claim: 25, key: 256), "A1 identity on second sheet")
            for mark in [false, true] {
                let tab = try node(35, mark ? 1 : 0)
                click(tab)
                let seq = engine.lastSeq
                try require(engine.wait(through: seq) != nil && (view.shown?.throughSeq ?? 0) < seq,
                            "expected unadopted sheet switch")
                replace("7", mark: mark)
                type("\r", 36)
                try settle()
                try require(try cell(1).value == "1234" && !view.hasMarkedText(), "stale cross-tab correction")
                try click(cell(1))
                try settle()
            }
            try click(node(35, 0))
            type("8", 28)
            type("\r", 36)
            try settle()
            try require(try cell(1).value == "8", "implicit typing on new tab")
            print("grid · A1 explicit corrections rejected across tabs and implicit typing delivered")
            try click(cell(1))
            try settle()
            let w = try cell(1).rect.w
            let divider = try center(node(43))
            let moves = (0..<400).map { i in Event.pointerMove(at(divider, Int32(4 + i * 7 % 63))) }
            try settle([.pointerDown(divider, .primary, clicks: 1, Mods())] + moves +
                [.pointerUp(at(divider, 52), .primary, Mods())])
            try require(try cell(1).rect.w == w + 52, "burst release width")
            try menu("^31")
            try settle()
            try require(try cell(1).rect.w == w && cell(1).value == "8", "resize was split into writes")
            try menu("^31")
            try settle()
            try require(try cell(1).value == "1234" && cell(1).rect.w == w, "lost predrag history")
            print("grid · 400 held moves undo as one change and preserve prior history")
            return
        }

        // interpretKeyEvents forwards Return as insertNewline: on macOS,
        // even when the physical key was shifted. Exercise both key codes.
        for (code, characters) in [(UInt16(36), "\r"), (UInt16(76), "\u{3}")] {
            for upwards in [true, false] {
                let mods: NSEvent.ModifierFlags = upwards ? .shift : []
                let dest: UInt32 = upwards ? 12 : 28
                try click(cell(20))
                type(characters, code, mods)
                try settle()
                try selection([dest])
                try click(cell(20))
                type("5", 23)
                type(characters, code, mods)
                try settle()
                try selection([dest])
                try require(try cell(20).value == "5", "Return dropped D3")
                try menu("^31")
                try settle()
                try selection([20])
                try require(try cell(20).value.isEmpty, "Return Undo")
                type("-", 27)
                type(characters, code, mods)
                try settle()
                try require(try cell(20).value == "-", "Return lost label")
                try menu("^31")
                try settle()
                let edge: UInt32 = upwards ? 4 : 124
                try click(cell(edge))
                type("7", 26)
                type(characters, code, mods)
                try settle()
                try selection([edge])
                try require(try cell(edge).value == "7", "Return failed at sheet edge")
                try menu("^31")
                try settle()
                try require(try cell(edge).value.isEmpty, "edge Undo")
            }
        }
        try click(cell(20))
        view.doCommand(by: NSSelectorFromString("insertNewline:"))
        try settle()
        try selection([28])
        try click(cell(20))
        view.doCommand(by: NSSelectorFromString("insertLineBreak:"))
        try settle()
        try selection([12])
        try click(cell(2))
        try settle()
        print("grid · Return, Shift-Return and keypad Enter through the input client")

        // The passive value bar reports the real replacement range without
        // drawing text focus. Edit the populated cell, then re-enter the bar.
        func caretPainted() -> Bool {
            frame.draws.contains { if case let .rect(r, _, _, _) = $0 { r == frame.textInput?.caret } else { false } }
        }
        func highlights() -> Int {
            frame.draws.filter {
                if case let .rect(_, fill, _, _) = $0 { fill?.a == 77 } else { false }
            }.count
        }
        try paste("456")
        try require(frame.textInput?.selection.start == 0 && frame.textInput?.selection.end == 3 &&
                    highlights() == 0 && !caretPainted(), "passive bar selection")
        try click(cell(2), 2)
        try settle()
        try require(highlights() == 1 && frame.textInput?.text == "456", "two text highlights")
        let replacement = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("７", selectedRange: NSRange(location: 1, length: 0), replacementRange: replacement)
        try settle()
        try require(try view.hasMarkedText() && entry(1).value == "７" && caretPainted(), "live mark")
        view.insertText("7", replacementRange: replacement)
        try settle()
        try require(!view.hasMarkedText() && frame.textInput?.text == "7" && caretPainted(), "inline insertion")
        type("\u{1b}", 53)
        try settle()
        try require(try cell(2).value == "456" && highlights() == 0 && !caretPainted(), "reverted passive bar")
        try click(entry())
        try settle()
        try require(caretPainted() && frame.textInput?.selection.start == 3, "bar caret")
        type("\u{1b}", 53)
        try menu("^31")
        try settle()
        try require(try cell(2).value.isEmpty && cell(2).selected, "passive re-entry added history")

        // AppKit has several selectors for one Delete. A line command in
        // text mode expands to extend-and-delete. Never extend a grid first.
        try paste("11\t12\n21\t22\n31\t32\n41\t42")
        let neighbors: [UInt32] = [2,3,10,11,18,19,26,27]
        let original = ["11","12","21","22","31","32","41","42"]
        func checkDelete(_ selectionKeys: [UInt32], _ command: String) throws {
            if selectionKeys.count == 1 { try click(cell(10)) }
            else { try drag(center(cell(19)), center(cell(10))) }
            view.doCommand(by: NSSelectorFromString(command))
            try settle()
            let got = try neighbors.map { try cell($0).value }
            try require(got == zip(neighbors, original).map { selectionKeys.contains($0.0) ? "" : $0.1 },
                        "\(command) cleared wrong cells \(got)")
            try selection(selectionKeys)
            try menu("^31")
            try settle()
            try selection(selectionKeys)
            try require(try neighbors.map { try cell($0).value } == original, "Undo after \(command)")
        }
        for selector in ["deleteToBeginningOfLine:", "deleteToEndOfLine:", "deleteWordBackward:",
                         "deleteWordForward:", "deleteToBeginningOfParagraph:", "deleteToEndOfParagraph:"] {
            try checkDelete([10], selector)
            try checkDelete([10,11,18,19], selector)
        }
        for inline in [false, true] {
            try click(cell(10), inline ? 2 : 1)
            try settle()
            if !inline { try click(entry()) }
            view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
            view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
            view.doCommand(by: NSSelectorFromString(inline ? "deleteToBeginningOfLine:" : "deleteToEndOfLine:"))
            try settle()
            try require(frame.textInput?.text == (inline ? "1" : "2"), "editor line deletion")
            type("\u{1b}", 53)
            try settle()
            try require(try neighbors.map { try cell($0).value } == original, "text Delete changed cells")
        }
        try menu("^31")
        try settle()
        try selection([2])

        let nr = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("５", selectedRange: NSRange(location: 1, length: 0), replacementRange: nr)
        try settle()
        let live = frame.textInput
        for phase in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            mouse(phase, Point(x: 939, y: 420))
            try settle()
            try require(frame.textInput == live && view.hasMarkedText(), "blank inspector lost composition")
        }
        for _ in 0..<2 {
            try menu("^11")
            try settle()
            try require(try entry().focused && entry().label == "B1" && view.hasMarkedText() &&
                        frame.textInput?.text == "５", "inspector moved active editor")
        }
        let oversized = String(repeating: "界", count: 342)
        try paste(oversized)
        try require(frame.textInput == live && view.hasMarkedText() && has("Use one line · 128 label or 1,024 source bytes."),
                    "oversized composition destroyed mark")
        // An explicit IME replacement makes an optimistic local prediction
        // before Lean applies the byte limit. Expect exactly this refusal.
        let prior = live.map(FieldState.init)
        try require(view.shadowDivergences.isEmpty && view.textShadow.state == prior, "pre-refusal prediction")
        view.setMarkedText(oversized, selectedRange: NSRange(location: 0, length: 1),
                           replacementRange: NSRange(location: 0, length: 1))
        let refusedSeq = engine.lastSeq
        try settle()
        let refusal = view.shadowDivergences.last
        try require(try view.shadowDivergences.count == 1 && refusal?.throughSeq == refusedSeq &&
                    refusal?.expected?.text == oversized && refusal?.expected?.marked == 0..<342 &&
                    refusal?.actual == prior && view.textShadow.state == prior && view.hasMarkedText() &&
                    frame.textInput == live && entry().label == "B1" && entry().focused,
                    "refused IME replacement did not reconcile")
        view.insertText("67", replacementRange: nr)
        type("\u{7f}", 51)
        try settle()
        try require(try entry().label == "B1" && frame.textInput?.text == "6", "inline Delete after retry")
        try menu("^38")
        try settle()
        try menu("^38#1")
        try settle()
        try require(frame.textInput?.text == "6", "field history after retry")
        type("\u{1b}", 53)
        try settle()
        try require(try cell(2).value.isEmpty && cell(2).selected && !view.hasMarkedText(), "Esc after retry")
        try click(entry())
        try settle()
        let almost = String(repeating: "4", count: 1023)
        try paste(almost)
        let limit = frame.textInput.map(FieldState.init)
        try paste("é")
        try require(frame.textInput.map(FieldState.init) == limit && has("Use one line · 128 label or 1,024 source bytes."), "bar cumulative byte limit")
        try paste("7")
        try require(frame.textInput?.text == almost + "7", "smaller retry")
        try menu("^38")
        try settle()
        try require(frame.textInput?.text == almost, "retry undo")
        type("\u{1b}", 53)
        try settle()
        print("grid · native deletion selectors, marked inspector, UTF-8 limits and retry")

        // Exercise actual Tab, Shift-Tab, Return and an invalid click without
        // forcing focus or calling the sheet machine.
        type("4", 21)
        type("\t", 48)
        try settle()
        try require(try cell(2).value == "4" && cell(3).selected, "Tab")
        type("\u{19}", 48, .shift)
        try settle()
        try selection([2])
        type("5", 23)
        type("\r", 36)
        try settle()
        try require(try cell(2).value == "5" && cell(10).selected, "Return")
        type("-", 27)
        try settle()
        try paste(String(repeating: "x", count: 128))
        try require(try entry().label == "B2" && frame.textInput?.text == "-" &&
                    has("Use one line · 128 label or 1,024 source bytes."), "invalid label")
        try snapshot("grid-invalid")
        type("2", 19)
        try click(cell(11))
        try settle()
        try require(try cell(10).value == "-2" && cell(11).selected, "invalid retry")
        try click(cell(10), 2)
        try settle()
        try require(try node(25, 18).label == "B2" && node(25, 18).focused && node(25, 19).value == "-2", "double click")
        view.doCommand(by: #selector(NSResponder.moveRight(_:)))
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        try settle()
        let selected = frame.textInput
        try paste(nil)
        try require(frame.textInput == selected, "empty board deleted editor selection")
        try paste("3\t4\n")
        try require(frame.textInput == selected && has("Paste one line in the editor."), "editor pasted a grid")
        try send(#selector(NSText.copy(_:)))
        try settle()
        try require(board.string(forType: .string) == "2", "substring copy")
        try send(#selector(NSText.cut(_:)))
        try settle()
        try require(frame.textInput?.text == "-" && board.string(forType: .string) == "2", "substring cut")
        try menu("^38")
        try settle()
        try require(frame.textInput?.text == "-2", "field undo")
        try paste("6")
        try require(try entry(1).value == "-6" && frame.textInput?.text == "-6", "editor paste")
        try click(entry(1))
        try settle()
        try require(try node(25, 19).focused && node(25, 19).label == "Value at B2" && entry().value == "-6" &&
                    frame.textInput?.text == "-6", "bar lost shared draft")
        type("\u{7f}", 51)
        try settle()
        try require(try entry().value == "-" && frame.textInput?.text == "-", "bar Delete did not edit text")
        try menu("^38")
        try settle()
        try menu("^38#1")
        try settle()
        try require(try frame.textInput?.text == "-" && entry(1).focused, "bar menu history")
        try settle([.key(.escape, Mods())])
        try require(try cell(10).value == "-2", "draft changed B2")
        print("grid · native edit, click veto, Tab, Return, editor clipboard, bar and field history")

        let minSize = Size(w: 864, h: 580)
        for size in [minSize, size, Size(w: 1440, h: 920), Size(w: 1440, h: 1800)] {
            try windowSize(size.w, size.h)
            for open in [true, false] {
                let a = try cell(1).rect
                let h = try cell(128).rect
                try require(has("Inspector") == open && a.h == (size.h < 620 ? 26 : 28) && h.h == a.h && h.y - a.y == 15 * a.h &&
                            a.w >= 74 && a.w <= 154 && h.w == a.w && h.x == a.x + 7 * a.w, "grid density")
                print("grid", size, "inspector", open, "first/last", a, h)
                for j in UInt32(0)..<16 {
                    let row = try node(20, 8 + j)
                    try require(row.label == String(j + 1) && row.rect.y == a.y + Int32(j) * a.h, "numeric row header")
                }
                for j in UInt32(0)..<8 {
                    let grip = try node(43, j).rect
                    let x = a.x + (Int32(j) + 1) * a.w
                    try require(grip.x == x - 5 && grip.w == 10 && grip.y + grip.h == a.y &&
                                center(node(20, j)).x == x - (a.w + 1) / 2, "grip \(j) \(grip)")
                }
                try menu("^11")
                try settle()
            }
        }
        try windowSize(minSize.w, minSize.h)
        for back in [false,true] {
            let key: UInt32 = back ? 1 : 128
            try click(cell(key))
            type("-", 27)
            type(back ? "\u{19}" : "\t", 48, back ? .shift : [])
            try settle()
            try require(try node(12).focused && entry().value == "-" && frame.textInput == nil, "boundary Tab")
            type("\t", 48)
            try settle()
            try require(try entry().focused && entry().label == (back ? "A1" : "H16") &&
                        frame.textInput?.text == "-", "missing draft after boundary Tab")
            type("\u{1b}", 53)
            try settle()
            try require(try cell(key).value.isEmpty, "boundary Tab committed draft")
        }
        // A 640-point column can exceed the 599-point viewport. AX reports
        // the visible clip, textInput.rect the full field. Check both and
        // AppKit's returned single-character geometry in view coordinates.
        let digits = "=" + String(repeating: "6+", count: 49) + "6"
        let wheelPoint = Point(x: 255, y: 236)
        func imeRect(_ range: NSRange) -> NSRect {
            let screen = view.firstRect(forCharacterRange: range, actualRange: nil)
            return view.convert(window.convertFromScreen(screen), from: nil)
        }
        func inspectCaret(_ stage: String, wide: Bool) throws {
            guard let f = frame.textInput else { throw SaveCheck.Failure("missing text input") }
            let ax = try entry(), clip = ax.rect
            let rc = imeRect(view.selectedRange())
            let mark = view.hasMarkedText() ? imeRect(view.markedRange()) : rc
            let ok = f.caret.x >= clip.x && f.caret.x + f.caret.w <= clip.x + clip.w &&
                f.caret.y >= clip.y && f.caret.y + f.caret.h <= clip.y + clip.h &&
                [mark,rc].allSatisfy { r in r.minX >= CGFloat(clip.x) && r.maxX <= CGFloat(clip.x + clip.w) &&
                    r.minY >= CGFloat(clip.y) && r.maxY <= CGFloat(clip.y + clip.h) }
            try require(ok && (wide ? f.rect.w == 640 : f.rect.w == clip.w) && f.text.count == 100 && ax.focused,
                        "\(ax.label) \(stage) clip \(clip), caret \(f.caret), IME \(rc), mark \(mark)")
            print("editor", ax.label, stage, "clip", clip.x, clip.x + clip.w, "caret", f.caret.x,
                  "IME", rc.minX, rc.maxX, "mark", mark.minX, mark.maxX)
        }
        func wheel(_ p: Point, dx: Int32, dy: Int32) throws {
            let whereInWindow = view.convert(NSPoint(x: CGFloat(p.x), y: CGFloat(p.y)), to: nil)
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                             wheel1: -dy, wheel2: -dx, wheel3: 0)!
            cg.location = CGPoint(x: whereInWindow.x, y: (NSScreen.screens.first?.frame.height ?? 0) - whereInWindow.y)
            view.scrollWheel(with: NSEvent(cgEvent: cg)!)
            try settle()
        }
        // Measure the pre-press text. Both points of a one-point move
        // must hit exactly the same character boundary.
        func index(_ p: Point) -> Int {
            let local = NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            return view.characterIndex(for: window.convertPoint(toScreen: view.convert(local, to: nil)))
        }
        var misses = 0
        func pressText(_ text: String, bar: Bool = false, pan: Int32 = 0,
                       refusal: (message: String, paste: String?)? = nil) throws {
            if bar { try click(entry(1)) }
            for framed in [false, true] {
                let pairs = refusal == nil ? [(0,0), (1,1), (2,2), (0,2), (2,0)] : [(1,1), (0,0), (1,0), (2,2)]
                for (from, to) in pairs {
                    func refuse() throws {
                        guard let refusal else { return }
                        if let source = refusal.paste { try paste(source) }
                        else {
                            type("\r", 36)
                            try settle()
                        }
                        try require(has(refusal.message) && frame.textInput?.text == text, "expected refusal")
                    }
                    try refuse()
                    let prior = frame.textInput?.rect
                    view.doCommand(by: pan == 0 ? #selector(NSResponder.moveToEndOfLine(_:)) :
                        #selector(NSResponder.moveToBeginningOfLine(_:)))
                    try settle()
                    let kept = refusal.map { has($0.message) && frame.textInput?.rect == prior } ?? true
                    // Repeat the refusal after End so a failed keyboard check cannot hide a pointer bug.
                    try refuse()
                    let full = try entry(bar ? 1 : 0)
                    let fieldRect = frame.textInput?.rect
                    if pan != 0 { try wheel(wheelPoint, dx: pan, dy: 0) }
                    let field = try entry(bar ? 1 : 0), r = field.rect
                    try require(field.focused && frame.textInput?.text == text &&
                        (pan == 0 || frame.textInput?.rect != fieldRect), "expected focused field or partial pan \(r)")
                    let points = (0...text.count).compactMap { i -> Point? in
                        let slot = imeRect(NSRange(location: i, length: 0))
                        let p = Point(x: Int32(slot.minX), y: r.y + r.h / 2)
                        guard p.x >= r.x + 7 && p.x < r.x + r.w - 7 else { return nil }
                        return index(p) == i && index(at(p, 1)) == i ? p : nil
                    }
                    try require(points.count >= 3, "need distinct visible digits in \(r)")
                    var samples = [points[0], points[points.count / 2], points[points.count - 1]]
                    if let refusal {
                        samples[2] = points[0]
                        for (i, x) in [r.x + 40, r.x + r.w / 2].enumerated() {
                            let p = Point(x: x, y: r.y + r.h / 2)
                            samples[i] = index(p) == index(at(p, 1)) ? p : at(p, -1)
                            try require(index(samples[i]) == index(at(samples[i], 1)), "unaligned bar press")
                        }
                        try require(caretPainted() && has(refusal.message), "missing error or caret")
                    }
                    let p = samples[from], q = at(samples[to], 1)
                    let a = index(p), b = index(q), lo = min(a,b), hi = max(a,b)
                    let expected = NSRange(location: lo, length: hi - lo)
                    let edited = String(text.prefix(lo)) + "0" + text.dropFirst(hi)
                    let before = frame.textInput
                    mouse(.leftMouseDown, p)
                    if framed { try settle() }
                    let down = frame.textInput?.rect
                    // A visible boundary just inside the bar's 10pt padding
                    // has to scroll by exactly the inset deficit to show its caret.
                    let inset = refusal != nil && from == 2 ? max(0, r.x + 10 - p.x) : 0
                    let stable = !framed || (down == before?.rect &&
                        frame.textInput?.textOrigin == before.map { at($0.textOrigin, inset) } &&
                        view.selectedRange() == NSRange(location: a, length: 0))
                    if from != to {
                        mouse(.leftMouseDragged, at(p, 0, -40))
                        if framed { try settle() }
                    }
                    mouse(.leftMouseDragged, q)
                    if framed { try settle() }
                    let moved = !framed || (view.selectedRange() == expected && frame.textInput?.rect == before?.rect)
                    mouse(.leftMouseUp, q)
                    try settle()
                    let actual = view.selectedRange()
                    let feedback = refusal.map { has($0.message) } ?? true
                    let revealed = try entry(bar ? 1 : 0).rect == full.rect && frame.textInput?.rect == fieldRect
                    if let refusal, framed && from == 1 && to == 1 {
                        print("bar press", bar ? "mirror" : "primary", refusal.message, "width", r.w,
                              "down", down?.w ?? 0, "up", frame.textInput?.rect.w ?? 0,
                              "prepress", a, b, "selection", actual)
                        if !bar && refusal.paste == nil { try snapshot("grid-bar-invalid") }
                    }
                    if framed && from == 1 && pan == 0 {
                        let selected = frame.textInput
                        try paste(nil)
                        try require(frame.textInput == selected, "empty board shifted the caret")
                    }
                    type("0", 29)
                    try settle()
                    let inserted = frame.textInput?.text == edited && (refusal == nil || has("Return to apply · Esc to cancel"))
                    try menu("^38")
                    try settle()
                    try require(frame.textInput?.text == text, "wrong Undo after \(field.label) gesture")
                    if !kept || !feedback || !stable || !moved || !revealed || actual != expected ||
                        !inserted || view.selectedRange() != expected {
                        print("press miss", field.label, "digits", text.count, "pan", pan, "framed", framed,
                              "at", p.x, q.x, "wanted", expected, "got", actual, "insert", inserted)
                        misses += 1
                    }
                }
            }
            // No up. A hover ends the hold. A subsequent drag sample alone
            // must not extend the old selection or move its caret.
            let target = try entry(bar ? 1 : 0)
            let mid = center(target), other = at(mid, 16)
            mouse(.leftMouseDown, mid)
            try settle()
            let old = view.selectedRange()
            mouse(.mouseMoved, other)
            mouse(.leftMouseDragged, other)
            mouse(.leftMouseUp, other)
            try settle()
            try require(old.length == 0 && view.selectedRange() == old, "lost up extended text")
            print("text press", target.label, text.count, "characters pan", pan, "misses so far", misses)
        }
        func verifyEditor(wide: Bool) throws {
            view.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
            try settle()
            try inspectCaret("home", wide: wide)
            view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
            try settle()
            try inspectCaret("end", wide: wide)
            let boundary = imeRect(NSRange(location: 97, length: 0))
            let local = NSPoint(x: boundary.minX, y: boundary.midY)
            let screen = window.convertPoint(toScreen: view.convert(local, to: nil))
            try require(view.characterIndex(for: screen) == 97, "text index disagrees with IME")
            let p = Point(x: Int32(local.x), y: Int32(local.y))
            mouse(.leftMouseDown, p)
            mouse(.leftMouseUp, p)
            try settle()
            try require(frame.textInput?.selection.start == 97 && frame.textInput?.selection.end == 97,
                        "visible click mapped to wrong digit")
            view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
            view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
            try settle()
            try inspectCaret("shift", wide: wide)
            view.setMarkedText("７", selectedRange: .init(location: 1, length: 0), replacementRange: nr)
            try settle()
            try inspectCaret("marked", wide: wide)
            for state in ["hidden", "restored"] {
                try menu("^11")
                try settle()
                try require(view.hasMarkedText() && frame.textInput?.marked?.start == 99, "lost wide mark")
                try inspectCaret(state, wide: wide)
            }
            view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            try settle()
        }
        // At minimum size the message shares a row with the bar. Losing
        // it on down can move a long draft by several digits before up.
        let number = String((0..<100).map { Character(String($0 % 9 + 1)) })
        let errors: [(String, String?)] = [("Use one line · 128 label or 1,024 source bytes.", String(repeating: "a", count: 129)),
                                           ("Use one line · 128 label or 1,024 source bytes.", oversized),
                                           ("Paste one line in the editor.", "1\n2")]
        for mirror in [false, true] {
            for error in errors {
                try click(cell(1), mirror ? 2 : 1)
                try settle()
                try click(entry(mirror ? 1 : 0))
                try settle()
                let value = error.1 == nil ? number + "x" : number
                try paste(value)
                let ordinary = try entry(mirror ? 1 : 0).rect
                try pressText(value, bar: mirror, refusal: error)
                try send(#selector(NSText.selectAll(_:)))
                type("8", 28)
                try settle()
                try require(try frame.textInput?.text == "8" && !has(error.0) &&
                            entry(mirror ? 1 : 0).rect == ordinary, "corrected bar")
                type("\r", 36)
                try settle()
                try require(try cell(1).value == "8", "bar correction did not commit")
                try menu("^31")
                try settle()
                try require(try cell(1).value.isEmpty, "bar correction Undo")
            }
        }
        try require(misses == 0, "bar refusal press misses \(misses)")
        // AppKit may let an IME consume a click. Exercise the pointer records
        // that reach Lean after a native explicit mark of the same digit.
        func documentCommands(_ enabled: Bool) throws {
            for id in ["^59", "^30"] {
                guard let (m, i) = surfaces.bar?.find(id) else { throw SaveCheck.Failure("missing \(id)") }
                m.update()
                try require(m.items[i].isEnabled == enabled, "\(id) during composition")
            }
        }
        try paste(number)
        for role in [UInt32(0), 1] {
            for framed in [false, true] {
                try click(cell(1), role == 0 ? 1 : 2)
                try settle()
                try click(entry(role))
                view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
                try settle()
                let idle = try entry(role)
                try documentCommands(true)
                view.setMarkedText("1", selectedRange: NSRange(location: 1, length: 0),
                                   replacementRange: NSRange(location: 99, length: 1))
                try settle()
                let field = try entry(role)
                let origin = frame.textInput?.textOrigin
                try require(field.focused && frame.textInput?.text == number &&
                            view.markedRange() == NSRange(location: 99, length: 1), "same digit mark")
                try documentCommands(false)
                let mid = center(field)
                let p = index(mid) == index(at(mid, 1)) ? mid : at(mid, -1)
                let q = at(p, 1), i = index(p)
                try require(i > 0 && i < number.count && index(q) == i, "unaligned marked click")
                let caret = NSRange(location: i, length: 0)
                let down: [Event] = [.pointerHover(p), .pointerDown(p, .primary, clicks: 1, Mods())]
                let release: [Event] = [.pointerMove(q), .pointerUp(q, .primary, Mods())]
                var stable = field.rect == idle.rect
                if framed {
                    try settle(down)
                    stable = stable && frame.textInput?.rect == field.rect && frame.textInput?.textOrigin == origin &&
                        view.selectedRange() == caret
                    try settle(release)
                } else {
                    try settle(down + release)
                }
                let actual = view.selectedRange()
                let after = try entry(role)
                try require(!view.hasMarkedText() && after.focused && after.control == idle.control, "mark survived click")
                try documentCommands(true)
                type("0", 29)
                try settle()
                let inserted = frame.textInput?.text == String(number.prefix(i)) + "0" + number.dropFirst(i)
                try require(has("Return to apply · Esc to cancel"), "missing hint after correction")
                try documentCommands(false)
                try menu("^38")
                try settle()
                print("same digit mark", role, "framed", framed, "widths", idle.rect.w, field.rect.w, after.rect.w,
                      "prepress", i, "selection", actual, "insert", inserted)
                if !stable || after.rect != field.rect || actual != caret || !inserted ||
                    frame.textInput?.text != number || view.selectedRange() != caret { misses += 1 }
                type("\u{1b}", 53)
                try settle()
                try require(try cell(1).value == number, "composition changed committed value")
            }
        }
        try menu("^31")
        try settle()
        try require(try cell(1).value.isEmpty && misses == 0, "same digit press misses \(misses)")
        for last in [false,true] {
            view.doCommand(by: NSSelectorFromString(last ? "moveToEndOfDocument:" : "moveToBeginningOfDocument:"))
            try settle()
            let grab = try center(node(43, last ? 7 : 0))
            drag(grab, at(grab, 950))
            try settle()
            view.insertText(digits, replacementRange: nr)
            try settle()
            try inspectCaret("insert", wide: true)
            try verifyEditor(wide: true)
        }
        try menu("^45") // H, leaving A at 640.
        try settle()
        func partialEditor(_ key: UInt32, _ dx: Int32) throws {
            view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
            try settle()
            if key == 2 { view.doCommand(by: #selector(NSResponder.moveRight(_:))) }
            try settle([.paste(digits), .scroll(wheelPoint, dx: -5000, dy: 0), .scroll(wheelPoint, dx: dx, dy: 0)])
            let partial = try cell(key)
            let left = key == 1
            try require(partial.rect.w > 0 && partial.rect.w < (left ? 640 : 74) &&
                        (left ? partial.rect.x == 48 : partial.rect.x + partial.rect.w == 647),
                        "expected a partially visible column \(partial.rect)")
            click(partial, 2)
            try settle()
            try require(try entry().label == (left ? "A1" : "B1") && frame.textInput?.text == digits,
                        "double click did not open partial cell")
            try require(try entry().rect.x == frame.textInput?.rect.x &&
                        (left ? entry().rect.w == 599 : entry().rect.w == 74), "double-click failed to reveal")
            try pressText(digits)
            try pressText(digits, pan: left ? 41 : -30)
            try verifyEditor(wide: left)
            try menu("^31")
            try settle()
        }
        try partialEditor(1, 117)
        try partialEditor(2, 80)
        for text in ["1234567", "-1234567890", String(repeating: "é", count: 58), digits] {
            try paste(text)
            if text == digits || text.contains("é") {
                try click(entry())
                try settle()
                try pressText(text)
                type("\u{1b}", 53)
                try settle()
            }
            try click(cell(2), 2)
            try settle()
            if text == "1234567" {
                let r = try entry().rect
                let bounds = imeRect(NSRange(location: 0, length: 7))
                try require(r.w == 74 && bounds.minX >= CGFloat(r.x + 6) && bounds.maxX <= CGFloat(r.x + r.w - 6),
                            "seven digits scrolled unnecessarily \(bounds)")
            } else {
                try pressText(text, bar: text == digits || text.contains("é"))
            }
            type("\u{1b}", 53)
            try settle()
            try menu("^31")
            try settle()
        }
        try require(misses == 0, "text press misses \(misses)")
        view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
        try settle()
        try menu("^45")
        try settle()
        try click(cell(19))
        try settle([.pointerExit])
        try snapshot("grid-c3", small: true)
        func checkRules(frozen: Bool) throws {
            let cells = try (UInt32(1)...8).map { try cell($0).rect }.filter { $0.w > 0 }
            guard let first = cells.first, let last = cells.last else { throw SaveCheck.Failure("no row 1") }
            let row = try node(20, 8).rect
            try require(first.x == row.x + row.w, "row 1 has a leading gap")
            for scale in [1, 2] {
                let image = try Renderer().image(frame, scale: Float(scale))
                let end = Int(last.x + last.w) * scale
                func check(_ part: String, _ start: Int32, _ bottom: Int32) throws {
                    let x = Int(start) * scale, y = Int(bottom) * scale - 1
                    let rule = image.pixel(x + 12 * scale, y), paper = image.pixel(1, y)
                    try require(rule != paper && image.pixel(x - 1, y) != rule &&
                        (x..<end).allSatisfy { image.pixel($0, y) == rule } &&
                        (end..<(end + 5 * scale)).allSatisfy { image.pixel($0, y) == paper },
                        "\(part) rule gap or overhang at \(start)..<\(last.x + last.w), \(scale)x")
                }
                try check("header", first.x, first.y)
                if frozen { try check("frozen", row.x, first.y + first.h + 1) }
            }
        }
        try checkRules(frozen: false)
        let grip = try center(node(43))
        let initialWidth = try cell(1).rect.w
        mouse(.mouseMoved, grip)
        try settle()
        try require(frame.cursor == .pointer, "grip hover")
        try snapshot("grid-hover")
        let grab = at(grip, -4)
        mouse(.leftMouseDown, grab)
        mouse(.leftMouseDragged, at(grab, 2))
        mouse(.leftMouseUp, at(grab, 2))
        try settle()
        try require(try cell(1).rect.w == initialWidth, "jitter changed width")
        mouse(.leftMouseDown, grab)
        mouse(.leftMouseDragged, at(grab, -200))
        try settle()
        try require(try cell(1).rect.w == 40 && cell(2).rect.w == initialWidth, "minimum width")
        mouse(.leftMouseDragged, at(grab, 950))
        try settle()
        try require(try cell(1).rect.w == 599 && cell(2).rect.w == 0, "maximum extends past viewport")
        mouse(.leftMouseDragged, at(grab, 9))
        try settle()
        try require(try cell(1).rect.w == initialWidth + 9, "resize did not reverse from clamp")
        try menu("^11")
        try settle()
        mouse(.leftMouseUp, at(grab, 53))
        try settle()
        try require(try cell(1).rect.w == initialWidth + 53 && cell(2).rect.w != initialWidth, "retargeted grip")
        type("7", 26)
        try settle()
        try require(try entry().label == "C3" && frame.textInput?.text == "7", "typing directly after resize")
        type("\u{1b}", 53)
        try menu("^11")
        try settle()
        try require(try cell(1).rect.w == initialWidth + 53 && cell(2).rect.w == initialWidth &&
                    cell(19).selected, "manual width lost")
        // No click, setFocus or first responder call between the release and typing.
        type("7", 26)
        type("8", 28)
        try settle()
        try require(try entry().focused && entry().label == "C3" && frame.textInput?.text == "78", "lost resize focus")
        try snapshot("grid-resized-edit", small: true)
        type("\r", 36)
        try settle()
        try paste("7\t-3\n0\t9\n")
        try selection([27,28,35,36])
        try menu("^31")
        try settle()
        try require(try cell(19).value == "78" && cell(27).value.isEmpty && cell(1).rect.w == initialWidth + 53,
                    "Undo after resize")
        try menu("^31")
        try settle()
        try require(try cell(19).value.isEmpty && cell(1).rect.w == initialWidth + 53, "phantom resize history")
        try click(node(43), 2)
        try settle()
        try require(try cell(1).rect.w == initialWidth, "reset width")
        // The press is three points right of the divider. A one-sample release
        // must use the true displacement, even for H.
        let last = try at(center(node(43, 7)), 3)
        mouse(.leftMouseDown, last)
        mouse(.leftMouseUp, at(last, -14))
        try settle()
        try require(try cell(8).rect.w == initialWidth - 14 && cell(7).rect.w == initialWidth, "last divider up-only")
        try click(node(43, 7), 2)
        try settle()
        let a1 = try center(cell(1)), c3 = try center(cell(19))
        let e5 = try center(cell(37))
        mouse(.leftMouseDown, c3)
        mouse(.leftMouseDragged, e5)
        try settle()
        try selection([19,20,21,27,28,29,35,36,37])
        mouse(.leftMouseDragged, at(a1, -500, -500))
        try settle()
        try selection([1,2,3,9,10,11,17,18,19])
        mouse(.leftMouseUp, at(a1, 0, 1000))
        try settle()
        try selection((2...15).flatMap { row in (1...3).map { UInt32(row * 8 + $0) } })
        mouse(.leftMouseDown, c3)
        mouse(.leftMouseUp, e5)
        try settle()
        try selection([19,20,21,27,28,29,35,36,37])
        // Excursion crosses a cell edge then returns one point over it. Dropping
        // the middle sample would leave the old selection or produce a click.
        let edge = try at(a1, cell(1).rect.w / 2 - 1)
        try settle([.pointerDown(edge, .primary, clicks: 1, Mods()), .pointerMove(c3),
                    .pointerMove(edge), .pointerUp(at(edge, 1), .primary, Mods())])
        try selection([1,2])
        try drag(center(node(20, 2)), center(node(20)))
        try settle()
        try selection((0...15).flatMap { row in (1...3).map { UInt32(row * 8 + $0) } })
        try drag(center(node(20, 9)), center(node(20, 10)))
        try settle()
        try selection(Array(9...24))
        print("grid · density, grips, hysteresis, cross-boundary ranges and headers")

        // No buttonless, AX, crossing or stale-up point is an extra sample.
        func beginHold() throws {
            mouse(.leftMouseDown, grip)
            mouse(.leftMouseDragged, at(grip, 19))
            try settle()
            try require(try cell(1).rect.w == initialWidth + 19, "held sample")
        }
        func finishHold() throws {
            mouse(.leftMouseUp, at(grip, 100))
            try settle()
            try require(try cell(1).rect.w == initialWidth, "cancel failed to restore predrag width")
            try click(node(43), 2)
            try settle()
        }
        try beginHold()
        let target = try element(view, "^16#19")
        try require(!target.accessibilityPerformShowMenu(), "cell advertised a nonexistent menu")
        try require(target.accessibilityPerformPress(), "AX press during hold")
        try settle()
        try selection([19])
        try finishHold()
        try beginHold()
        mouse(.mouseMoved, e5)
        try settle()
        try finishHold()
        try beginHold()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try settle()
        try finishHold()
        try settle([.windowFocus(true)])
        func cross(_ kind: NSEvent.EventType, _ p: Point) {
            let local = NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            let e = NSEvent.enterExitEvent(with: kind, location: view.convert(local, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                trackingNumber: 0, userData: nil)!
            if kind == .mouseExited { view.mouseExited(with: e) } else { view.mouseEntered(with: e) }
        }
        mouse(.leftMouseDown, c3)
        mouse(.leftMouseDragged, a1)
        cross(.mouseExited, at(a1, -300))
        cross(.mouseEntered, e5)
        try settle()
        try selection([1,2,3,9,10,11,17,18,19])
        mouse(.leftMouseDragged, e5)
        try settle()
        try selection([19,20,21,27,28,29,35,36,37])
        mouse(.mouseMoved, a1)
        mouse(.leftMouseUp, a1)
        try settle()
        try selection([19,20,21,27,28,29,35,36,37])

        // Reverse both axes. A prefilled destination detects missing trailing
        // fields, omitted empty rows, and blank/zero confusion.
        try click(cell(1))
        try settle()
        let block = "0\t-42\t\n15\t\t9\n\t\t\n"
        try paste(block)
        drag(c3, a1)
        try settle()
        try require(has("Selected C3:A1"), "direction lost")
        try menu("^11")
        try settle()
        try selection([1,2,3,9,10,11,17,18,19])
        try menu("^11")
        try settle()
        try paste(nil)
        try send(#selector(NSText.copy(_:)))
        try settle()
        try require(board.string(forType: .string) == block, "reversed grid copy")
        try click(cell(37))
        try settle([.paste("1\t1\t1\n1\t1\t1\n1\t1\t1")])
        try click(cell(37))
        try send(#selector(NSText.paste(_:)))
        try settle()
        let dest: [UInt32] = [37,38,39,45,46,47,53,54,55]
        let written = ["0","-42","","15","","9","","",""]
        func values() throws -> [String] { try dest.map { try cell($0).value } }
        try selection(dest)
        try require(try values() == written, "paste lost blank or number")
        try menu("^31")
        try settle()
        try require(try values() == Array(repeating: "1", count: 9), "grid paste Undo")
        try paste(nil)
        try menu("^32")
        try settle()
        try require(try values() == written, "no-text destroyed redo")
        try send(#selector(NSText.cut(_:)))
        try settle()
        try require(try values().allSatisfy(\.isEmpty) && board.string(forType: .string) == block, "grid Cut")
        try menu("^31")
        try settle()
        try require(try values() == written, "grid Cut Undo")
        type("\u{7f}", 51)
        try settle()
        try selection(dest)
        try require(try values().allSatisfy(\.isEmpty), "Delete did not clear range")
        try menu("^31")
        try settle()
        try require(try values() == written, "Delete Undo")
        try drag(center(cell(54)), center(cell(55)))
        try settle()
        try send(#selector(NSText.copy(_:)))
        try settle()
        try require(board.string(forType: .string) == "\t\n", "empty columns")
        try drag(center(cell(10)), center(cell(18)))
        try settle()
        try send(#selector(NSText.copy(_:)))
        try settle()
        try require(board.string(forType: .string) == "\n\n", "empty rows")
        try click(cell(1))
        try settle()
        try send(#selector(NSText.paste(_:)))
        try settle()
        try require(try cell(1).value.isEmpty && cell(9).value.isEmpty, "two blank rows round-trip")
        try menu("^31")
        try settle()
        try paste("\n")
        try require(try cell(1).value.isEmpty && cell(9).value == "15", "one blank row")
        try menu("^31")
        try settle()
        try paste("\"7\n8\"")
        try require(try cell(1).value == "0" && cell(9).value == "15" && has("Nothing pasted. Quote fields and double inner quotes."),
                    "multiline quote wrote cells")
        try paste("\"-987654\"")
        drag(grip, at(grip, -50))
        try settle([.pointerExit])
        try require(try cell(1).rect.w == 40 && cell(1).value == "-987654" && has("##") &&
                    frame.textInput?.text == "-987654", "narrow number or sign clipped")
        try snapshot("grid-overflow")
        try menu("^45#2")
        try settle()
        try require(try cell(1).rect.w == 52, "keyboard width")
        try menu("^45")
        try settle()
        print("grid · AX interruption, re-entry, lost up, grid clipboard, Delete, overflow")

        // The first data row stays fixed while the body scrolls. Drive the
        // View/Table commands from the real native menu and use Lean geometry.
        try paste("1\t2\t3\t4\t5\t6\t7\t8\n" +
            (2...16).map { r in (1...8).map { String(r * 10 + $0) }.joined(separator: "\t") }.joined(separator: "\n"))
        try click(cell(19))
        try settle()
        try menu("^21")
        try settle()
        try click(node(44, 1))
        try settle()
        try require(try node(44, 1).checked == true && entry().focused, "freeze checkbox")
        let first = try cell(1).rect
        try checkRules(frozen: true)
        let scroll = try center(cell(33))
        try wheel(center(node(12)), dx: 0, dy: 108)
        try require(try cell(9).rect.h == 36, "scrolled from inspector")
        try wheel(scroll, dx: 0, dy: 108)
        try require(try cell(1).rect == first && cell(9).rect.h == 0 && cell(33).rect.y == first.y + first.h + 1 &&
                    node(20, 12).rect.y == cell(33).rect.y, "freeze or vertical alignment")
        // One point above, on, and below the frozen rule. The next visible
        // row is 5. Never select just the hidden row 2 at the divider.
        for header in [false, true] {
            for delta in Int32(-1)...1 {
                let start = try center(header ? node(20, 8) : cell(3))
                let x = try header ? start.x : center(cell(1)).x
                let end = Point(x: x, y: first.y + first.h + delta)
                mouse(.leftMouseDown, start)
                mouse(.leftMouseDragged, end)
                try settle()
                let cols: UInt32 = header ? 8 : 3
                let rows: UInt32 = delta > 0 ? 5 : 1
                let expected = (0..<rows).flatMap { r in (1...cols).map { $0 + r * 8 } }
                try selection(expected)
                mouse(.leftMouseUp, end)
                try settle()
                try selection(expected)
                type("\u{7f}", 51)
                try settle()
                try require(try cell(1).value.isEmpty && cell(9).value == (delta > 0 ? "" : "21") &&
                            cell(33).value == (delta > 0 ? "" : "51") && cell(41).value == "61",
                            "frozen rule Delete crossed into a different row")
                try menu("^31")
                try settle()
                try selection(expected)
                try require(try cell(1).value == "1" && cell(9).value == "21" && cell(33).value == "51",
                            "frozen rule Undo failed")
                try settle([.scroll(scroll, dx: 0, dy: -5000), .scroll(scroll, dx: 0, dy: 108)])
            }
        }
        try menu("^44")
        try settle()
        try require(try cell(1).rect.h == 0, "unfreeze did nothing")
        try menu("^44")
        try settle()
        let b = try center(node(43, 1))
        drag(b, at(b, 88))
        try settle()
        try checkRules(frozen: true)
        try wheel(scroll, dx: 5000, dy: 5000)
        try checkRules(frozen: true)
        let h16 = try cell(128).rect
        try require(try h16.w == initialWidth && h16.h == 36 && cell(8).rect.x == h16.x &&
                    cell(8).rect.y == first.y && center(node(20, 7)).x == center(cell(128)).x &&
                    node(20, 23).rect.y == h16.y, "last row or column unreachable")
        try drag(center(cell(128)), center(cell(102)))
        try settle([.pointerExit])
        try selection([102,103,104,110,111,112,118,119,120,126,127,128])
        try snapshot("grid-frozen", small: true)
        try settle([.windowFocus(false)])
        try snapshot("grid-frozen-inactive")
        try settle([.windowFocus(true)])
        try click(cell(128), 2)
        try settle()
        try require(try node(25, 254).label == "H16" && frame.textInput?.rect == h16, "scrolled editor geometry")
        try snapshot("grid-frozen-editor")
        try settle([.key(.escape, Mods())])
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        view.doCommand(by: #selector(NSResponder.moveUpAndModifySelection(_:)))
        try settle()
        try selection([119,120,127,128])
        try require(has("Selected H16:G15"), "Shift anchor")
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        try settle()
        try selection([118])
        try settle([.scroll(scroll, dx: -5000, dy: -5000)])
        try require(try cell(1).rect == first && cell(128).rect.h == 0, "negative scroll")
        try settle([.key(.right, Mods()), .key(.right, Mods()), .key(.down, Mods())])
        try require(try cell(128).rect == h16 && cell(128).selected, "keyboard did not reveal H16")
        view.doCommand(by: NSSelectorFromString("moveToBeginningOfDocumentAndModifySelection:"))
        try settle()
        try require(try has("Selected H16:A1") && cell(1).rect == first, "extend to A1")
        view.doCommand(by: NSSelectorFromString("moveToEndOfDocumentAndModifySelection:"))
        try settle()
        try selection([128])
        try require(try cell(128).rect == h16, "extend back to H16")
        try require(view.shadowDivergences.count == 1, "extra shadow divergence")
        print("grid · scrolled frozen geometry, last cell, Shift arrows, reveal")
    }
    /// Precompute every input. Exclude setup, release, drawing and presentation.
    private static func benchmark(_ engine: Engine, _ frame: Frame, _ trace: GridTrace?) throws {
        let cells = frame.ax.filter { $0.control?.claim == 16 }
        guard cells.count == 128, let grip = frame.ax.first(where: { $0.control == .init(claim: 43) }) else {
            throw SaveCheck.Failure("benchmark geometry")
        }
        func center(_ rect: Rect) -> Point { Point(x: rect.x + rect.w / 2, y: rect.y + rect.h / 2) }
        let a1 = center(cells[0].rect), divider = center(grip.rect)
        let blank = Point(x: 2, y: 2)
        let require = SaveCheck.require
        func burst(_ events: [Event]) throws -> (Frame, Double) {
            let t = trace == nil ? hostNow() : 0
            let seq = engine.send(events)
            guard let publication = engine.wait(through: seq, timeout: 60) else {
                throw SaveCheck.Failure("burst timeout")
            }
            let elapsed = trace == nil ? (hostNow() - t) * 1000 : 0
            try require(publication.throughSeq >= seq, "unpublished burst")
            return (publication.frame, elapsed)
        }
        func selection(_ f: Frame) -> [UInt32] {
            f.ax.filter(\.selected).compactMap { $0.control?.key }
        }
        func columns(_ f: Frame) -> [Int32] {
            f.ax.filter { $0.control?.claim == 16 }.prefix(8).map(\.rect.w)
        }
        func atOrigin(_ f: Frame) -> Bool {
            selection(f) == [1] && columns(f) == columns(frame) &&
                f.textInput?.text == "" && f.ax.contains { $0.focused && $0.label == "Value at A1" }
        }
        func hovering(_ f: Frame, _ point: Point) -> Bool {
            f.draws.contains { draw in
                guard case let .rect(r, fill, _, _) = draw, fill == Color(r: 248, g: 249, b: 250) else { return false }
                return r.x <= point.x && point.x < r.x + r.w && r.y <= point.y && point.y < r.y + r.h
            }
        }
        // Establish arrow motion before the measured even-length round trip.
        let (right, _) = try burst([.key(.right, Mods())])
        let (left, _) = try burst([.key(.left, Mods())])
        try require(selection(right) == [2] && atOrigin(left), "arrow control")
        for n in [8, 400] {
            let points = (0..<n).map { center(cells[($0 * 37 + 1) % 128].rect) }
            let hover = points.map(Event.pointerHover), motion = points.map(Event.pointerMove)
            let resize = (0..<n).map { i in Event.pointerMove(Point(x: divider.x + Int32(4 + i * 7 % 63), y: divider.y)) }
            let arrows = (0..<n).map { Event.key($0.isMultiple(of: 2) ? .right : .left, Mods()) }
            let typing = (0..<n).map { _ in Event.insertText("1") }
            let end = points[n - 1]
            let expected = cells.filter { center($0.rect).x <= end.x && center($0.rect).y <= end.y }.compactMap { $0.control?.key }
            var resized = columns(frame)
            resized[0] += Int32(4 + (n - 1) * 7 % 63)
            if let trace {
                if n != 400 { continue }
                for (name, source, events) in [("hover", nil as Point?, hover), ("cell", a1, motion),
                                              ("resize", divider, resize), ("blank", blank, motion)] {
                    if let source { _ = try burst([.pointerDown(source, .primary, clicks: 1, Mods())]) }
                    _ = trace.take()
                    _ = try burst(events)
                    let actual = trace.take()
                    try require(actual == (source == nil ? [.pointerMove(end)] : events),
                                "unexpected \(name) delivery or order, \(actual.count) records")
                    if let source {
                        let (released, _) = try burst([.pointerUp(source, .primary, Mods())])
                        try require(atOrigin(released), "trace release")
                    }
                    print("delivered", name, n, actual.count)
                }
                continue
            }
            for _ in 0..<6 {
                let (start, _) = try burst([.pointerHover(a1), .pointerDown(a1, .primary, clicks: 1, Mods()),
                                            .pointerUp(a1, .primary, Mods())])
                try require(atOrigin(start), "benchmark setup")
                let (moved, arrowTime) = try burst(arrows)
                try require(atOrigin(moved), "arrow round trip")
                print("burst", "arrow", n, arrowTime)
                let (over, hoverTime) = try burst(hover)
                try require(atOrigin(over) && hovering(over, end), "hover endpoint")
                print("burst", "hover", n, hoverTime)
                let (typed, editTime) = try burst(typing)
                try require(typed.textInput?.text == String(repeating: "1", count: n) &&
                            typed.ax.contains { $0.focused && $0.label == "A1" }, "typed burst")
                print("burst", "edit", n, editTime)
                let (cancelled, _) = try burst([.key(.escape, Mods())])
                try require(atOrigin(cancelled), "benchmark escape")
                for (name, source, events) in [("cell", a1, motion), ("resize", divider, resize), ("blank", blank, motion)] {
                    _ = try burst([.pointerDown(source, .primary, clicks: 1, Mods())])
                    let (held, elapsed) = try burst(events)
                    let (release, _) = try burst([.pointerUp(source, .primary, Mods())])
                    switch name {
                    case "cell":
                        try require(expected.count > 1 && selection(held) == expected, "held range")
                    case "resize":
                        try require(columns(held).prefix(7) == resized.prefix(7) && selection(held) == [1], "held divider")
                    default:
                        try require(atOrigin(held) && hovering(held, end), "non-control hold")
                    }
                    try require(atOrigin(release), "\(name) release did not reset")
                    print("burst", name, n, elapsed)
                }
            }
        }
    }
}
