import AppKit
import CairnFrame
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

    func expectInputs(_ expected: [UInt32: UInt32]) throws {
        // Match grid borders with the actual attributed source spans.
        let colors = Set(shown.draws.compactMap { draw -> Color? in
            if case let .textColor(i, _, color) = draw, expected.values.contains(i) { return color }
            return nil
        })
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
        try d.expectInputs([26: 5, 61: 8])
        try d.pair("inputs")
        try d.pressCell(3)
        try d.expectInputs([2: 5, 10: 5, 18: 5, 26: 5, 34: 5, 42: 5])
        try d.pair("input-range")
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
        try d.pair("range")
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
        try d.shortcut("w")
        try question(d)(.discard)
        try pump("close ranges") { d.committed }
        print("ranges · Shift-click, Shift-arrow and single clicks")
    }
}
