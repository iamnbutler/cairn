import AppKit
import CairnFrame
import CairnRender
@_spi(Testing) import CairnHost

@MainActor
extension DocumentWindow {
    func target(_ key: UInt32, claim: UInt32 = 16) throws -> Point {
        guard let r = shown.ax.first(where: { $0.control == .init(claim: claim, key: key) })?.rect
        else { throw SaveCheck.Failure("missing ^\(claim)#\(key)") }
        return Point(x: r.x + r.w / 2, y: r.y + r.h / 2)
    }

    func mouse(_ type: NSEvent.EventType, _ p: Point, _ flags: NSEvent.ModifierFlags = []) {
        let location = view.convert(NSPoint(x: CGFloat(p.x), y: CGFloat(p.y)), to: nil)
        let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: e)
        case .leftMouseDragged: view.mouseDragged(with: e)
        case .leftMouseUp: view.mouseUp(with: e)
        case .mouseMoved: view.mouseMoved(with: e)
        default: preconditionFailure()
        }
    }

    func pressCell(_ key: UInt32, _ flags: NSEvent.ModifierFlags = []) throws {
        let point = try target(key)
        mouse(.leftMouseDown, point, flags)
        mouse(.leftMouseUp, point, flags)
        try drain()
    }

    func handle() throws -> Point {
        guard let key = shown.ax.first(where: { $0.control?.claim == 62 })?.control?.key else {
            throw SaveCheck.Failure("missing series handle")
        }
        return try target(key, claim: 62)
    }

    func expectInputs(_ expected: [UInt32: UInt32]) throws {
        // Match grid borders with the actual attributed source spans.
        var colors = Set(shown.draws.compactMap { draw -> Color? in
            if case let .textColor(i, _, color) = draw, expected.values.contains(i) { return color }
            return nil
        })
        // After navigating away the bar no longer has any colored spans.
        if expected.isEmpty {
            colors = [Color(r: 16, g: 78, b: 160), Color(r: 158, g: 40, b: 106)]
        }
        var outlines = [UInt32: Color]()
        for node in shown.ax where node.control?.claim == 16 {
            for draw in shown.draws {
                if case let .rect(r, color?, _, _) = draw, r == node.rect, colors.contains(color) {
                    outlines[node.control!.key] = color
                }
            }
        }
        try SaveCheck.require(Set(outlines.keys) == Set(expected.keys), "outlined \(outlines.keys)")
        for (key, start) in expected {
            try SaveCheck.require(shown.draws.contains {
                if case let .textColor(i, _, color) = $0 { return i == start && color == outlines[key] }
                return false
            }, "formula color mismatch at \(key)")
        }
        try SaveCheck.require(Set(outlines.values).count == Set(expected.values).count, "shared ink")
    }

    func probeGrid(inputs: [UInt32: UInt32] = [:], series: Bool = false) throws {
        if !inputs.isEmpty { try expectInputs(inputs) }
        func cellRect(_ key: UInt32) throws -> Rect {
            guard let r = shown.ax.first(where: { $0.control == .init(claim: 16, key: key) })?.rect
            else { throw SaveCheck.Failure("missing grid rectangle") }
            return r
        }
        for scale in [1, 2] {
            let rendered = try Renderer().image(shown, scale: Float(scale))
            func pixel(_ x: Int32, _ y: Int32) -> Color { rendered.pixel(Int(x) * scale, Int(y) * scale) }
            guard let origin = shown.ax.first(where: { $0.control?.claim == 16 && $0.selected })?.rect
            else { throw SaveCheck.Failure("missing grid selection") }
            let selection = pixel(origin.x, origin.y)
            if series {
                let p = try handle()
                try SaveCheck.require(pixel(p.x, p.y) == selection && pixel(p.x - 8, p.y) != selection,
                                      "invisible handle at \(scale)x")
            }
            for (key, start) in inputs {
                let r = try cellRect(key)
                let ink = pixel(r.x, r.y + 5)
                try SaveCheck.require(ink != selection && shown.draws.contains {
                    if case let .textColor(i, _, color) = $0 { return i == start && color == ink }
                    return false
                }, "painted input edge at \(key), \(scale)x")
                if inputs[key + 8] == start {
                    try SaveCheck.require(pixel(r.x + 8, r.y + r.h - 1) != ink &&
                                          pixel(r.x + 8, r.y + r.h) != ink, "heavy internal border")
                }
            }
        }
    }

    func expectCells(_ keys: [UInt32], line: Int = #line) throws {
        let actual = shown.ax.filter { $0.selected && $0.control?.claim == 16 }.compactMap { $0.control?.key }
        try SaveCheck.require(actual == keys && window.firstResponder === view &&
            shown.textInput?.control == .init(claim: 25, key: 2 * (keys[0] - 1)),
            "line \(line) expected \(keys), got \(actual) editor \(String(describing: shown.textInput?.control))")
    }
}

@MainActor
extension DocumentCheck {
    func ranges() throws {
        let previous = choices.recentURLs
        defer { choices.recentURLs = previous }
        host.newDocument()
        let d = try installed([])
        try d.input(.paste("=SUM(B4+E8)\t1\t=SUM(B1:B6)\n\t2\t\n\t3\t\n\t4\t\n\t90\t\n\t99\t"))
        try d.pressCell(61)
        d.view.insertText("5", replacementRange: NSRange(location: NSNotFound, length: 0))
        try d.drain()
        // Press a populated cell with an uncommitted draft elsewhere.
        try d.mouse(.leftMouseDown, d.target(2))
        try d.mouse(.leftMouseDragged, d.target(18))
        try d.drain()
        try d.expectCells([2,10,18])
        try d.mouse(.leftMouseUp, d.target(18))
        try d.drain()
        func neighbors() throws {
            try check(d.cell(1) == "9" && d.cell(26) == "4" && d.cell(61) == "5", "unrelated cells")
        }
        try neighbors()
        try d.pressCell(1)
        try check(d.text == "=SUM(B4+E8)", "lost formula")
        try d.expectCells([1])
        try d.pair("inputs") { try d.probeGrid(inputs: [26: 5, 61: 8]) }
        try d.pressCell(3)
        try d.pair("input-range") {
            try d.probeGrid(inputs: [2: 5, 10: 5, 18: 5, 26: 5, 34: 5, 42: 5])
        }
        try d.toolbar(11)
        try d.drain()
        try check(!d.has("Info"), "inspector still open")
        try d.pressCell(1)
        try d.pair("inputs-wide")
        try d.pressCell(18)
        try d.expectInputs([:])
        try d.mouse(.leftMouseDown, d.target(18))
        for key: UInt32 in [10,2,26,2] {
            try d.mouse(.leftMouseDragged, d.target(key))
            try d.drain()
            try d.expectCells(key == 26 ? [18,26] : key == 10 ? [10,18] : [2,10,18])
        }
        try d.mouse(.leftMouseUp, d.target(2))
        try d.drain()
        try d.expectCells([2,10,18])
        try d.pair("range") { try d.probeGrid(series: true) }
        try check(d.view.pasteboard.name.rawValue.hasPrefix("cairn.documents."), "expected private board")
        try check(NSApp.sendAction(#selector(NSText.copy(_:)), to: d.view, from: nil), "copy")
        try pump("range copy") { d.view.pasteboard.string(forType: .string) == "1\n2\n3\n" }
        d.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        try d.drain()
        try check(d.cell(2) == "" && d.cell(10) == "" && d.cell(18) == "", "range delete")
        try neighbors()
        try d.shortcut("z")
        try d.drain()
        try d.expectCells([2,10,18])
        try check(d.cell(2) == "1" && d.cell(10) == "2" && d.cell(18) == "3", "range Undo")
        try neighbors()
        print("ranges · populated drag, both directions, reversal, copy, clear and Undo")
        try d.pressCell(26, .shift)
        try d.expectCells([18,26])
        try d.pressCell(2, .shift)
        try d.expectCells([2,10,18])
        d.view.doCommand(by: #selector(NSResponder.moveDownAndModifySelection(_:)))
        try d.drain()
        try d.expectCells([10,18])
        try d.pressCell(61, .command)
        try d.expectCells([61])
        try d.pressCell(2)
        try d.expectCells([2])
        try d.mouse(.leftMouseDown, d.target(10), .shift)
        try d.mouse(.leftMouseDragged, d.target(18), .shift)
        try d.drain()
        try d.expectCells([2,10,18])
        try d.mouse(.leftMouseUp, d.target(18))
        try d.drain()
        try d.expectCells([2,10,18])
        try d.pressCell(18)
        d.view.insertText("7", replacementRange: NSRange(location: NSNotFound, length: 0))
        try d.drain()
        let start = try d.target(34, claim: 25)
        let end = try d.target(2)
        d.mouse(.leftMouseDown, start)
        d.mouse(.leftMouseDragged, end)
        try d.drain()
        try d.expectCells([2,10,18])
        d.mouse(.leftMouseUp, end)
        try d.drain()
        try check(d.cell(18) == "7", "inline drag did not commit")
        try d.shortcut("z")
        try d.drain()
        try check(d.cell(18) == "3", "inline drag duplicated a commit")
        try d.pressCell(18)
        try d.input(.insertText("1234"))
        guard let origin = d.shown.textInput?.textOrigin else { throw SaveCheck.Failure("inline origin") }
        let first = Point(x: origin.x, y: start.y)
        d.mouse(.leftMouseDown, first)
        d.mouse(.leftMouseDragged, start)
        d.mouse(.leftMouseUp, start)
        try d.drain()
        try check(d.view.selectedRange() == NSRange(location: 0, length: 4) && d.text == "1234",
                  "inline drag lost text selection")
        try d.input(.key(.escape, Mods()))
        print("ranges · Shift-click, Shift-drag, Shift-arrow, single clicks and inline text")
        try fill(d)
    }

    func fill(_ d: DocumentWindow) throws {
        try d.pressCell(2)
        try d.pressCell(18, .shift)
        try d.expectCells([2,10,18])
        let start = try d.handle(), center = try d.target(42)
        let end = Point(x: start.x + 8, y: center.y)
        func unchanged() throws {
            try check(d.cell(34) == "90" && d.cell(42) == "99" && d.cell(3) == "199", "premature fill")
        }
        func preview() throws {
            d.mouse(.leftMouseDown, start)
            d.mouse(.leftMouseDragged, end)
            try d.drain()
            try unchanged()
            try check(d.has("Fill through B6 · Esc to cancel"), "no B6 preview")
        }
        for stop in [Event.key(.escape, Mods()), .windowFocus(false), .pointerHover(end)] {
            try preview()
            try d.input(stop)
            d.mouse(.leftMouseUp, end)
            try d.input(.windowFocus(true))
            try unchanged()
            try check(!d.has("Fill through B6 · Esc to cancel"), "stuck preview")
        }
        let diagonal = try d.target(43)
        d.mouse(.leftMouseDown, start)
        d.mouse(.leftMouseDragged, diagonal)
        d.mouse(.leftMouseUp, diagonal)
        try d.drain()
        try unchanged()
        try check(d.cell(43) == "", "diagonal spill")
        try preview()
        try d.mouse(.leftMouseUp, d.target(34))
        try d.drain()
        try unchanged()
        try preview()
        try d.pair("fill-preview", duringDrag: true)
        d.mouse(.leftMouseUp, end)
        try d.drain()
        func filled(_ doc: DocumentWindow) throws {
            try doc.expectCells([2,10,18,26,34,42])
            try check(doc.cell(26) == "4" && doc.cell(34) == "5" && doc.cell(42) == "6" &&
                      doc.cell(3) == "21" && doc.cell(43) == "" && doc.cell(1) == "9" && doc.cell(61) == "5", "fill or recalc")
        }
        try filled(d)
        try d.pair("fill")
        try d.shortcut("z")
        try d.drain()
        try d.expectCells([2,10,18])
        try unchanged()
        try d.shortcut("z", shift: true)
        try d.drain()
        try filled(d)
        let url = dir.appendingPathComponent("Series.sheet")
        try d.shortcut("s")
        try picker(d)(url)
        try d.drain()
        try check(d.window.representedURL == url && !d.window.isDocumentEdited, "series save")
        try d.shortcut("w")
        try pump("close series") { d.committed }
        host.open(url)
        let reopened = try installed([])
        try filled(reopened)
        try reopened.pressCell(3)
        try check(reopened.text == "=SUM(B1:B6)", "dependent source lost")
        try reopened.resize(864,580)
        try reopened.pressCell(65)
        try reopened.input(.paste("-0.5\t-0.25\t0"))
        try reopened.pressCell(67)
        try reopened.pressCell(65, .shift)
        let grip = try reopened.handle()
        let right = Point(x: try reopened.target(70).x, y: grip.y + 8)
        reopened.mouse(.leftMouseDown, grip)
        reopened.mouse(.leftMouseDragged, right)
        reopened.mouse(.leftMouseUp, right)
        try reopened.drain()
        try check(reopened.cell(68) == "0.25" && reopened.cell(69) == "0.5" && reopened.cell(70) == "0.75" &&
                  reopened.cell(78) == "",
                  "fractional horizontal series")
        try reopened.pair("horizontal")
        try reopened.shortcut("w")
        try question(reopened)(.discard)
        try pump("close ranges") { reopened.committed }
        print("series · preview, cancel, capture loss, release, overwrite, recalc, Undo, Redo, save/reopen, decimals")
    }
}
