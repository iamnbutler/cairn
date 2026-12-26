import AppKit
import CairnFrame
import CairnHost
import CairnRender

/// Real AppKit controls and the linked app. Never order the window onto a screen.
@MainActor
enum ToolbarCheck {
    static func run(app: LeanApp, size: Size) -> Int32 {
        do {
            try replay(app, size, objectsOnly: true)
            try replay(app, size, formulasOnly: true)
            try replay(app, size)
            print("worksheet toolbar PASS")
            return 0
        } catch {
            print("worksheet toolbar failed: \(error)")
            return 1
        }
    }

    static func replay(_ app: LeanApp, _ size: Size, formulasOnly: Bool = false, objectsOnly: Bool = false) throws {
        let require = SaveCheck.require
        try require(unsupportedOption(["Sheet"]) == nil &&
                    unsupportedOption(["Sheet", "-NSDocumentRevisionsDebugMode", "YES", "-psn_0_1"]) == nil &&
                    unsupportedOption(["Sheet", "-ApplePersistenceIgnoreState", "YES", "--probe"]) == "--probe" &&
                    unsupportedOption(["Sheet", "--toolbar-chek"]) == "--toolbar-chek",
                    "unrecognized double-dash option must not open the live app")
        NSApplication.shared.setActivationPolicy(.prohibited)
        let world = World(devices: .inert)
        world.holdRequests()
        let mailbox = ReplayMailbox()
        let config = CairnApp.Config(title: "Worksheet", size: size, toolbar: worksheetToolbar()) {
            ReplayCore(app, mailbox: mailbox)
        }
        let engine = Engine(size: size, scalePercent: 200, world: world, makeCore: config.makeCore)
        let view = HostView(engine: engine, renderer: config.makeRenderer(),
                            size: NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
        let board = NSPasteboard(name: .init("cairn.grid.\(UUID().uuidString)"))
        view.pasteboard = board
        view.effectHook = { _ in true }
        let surfaces = SurfaceHost(engine: engine, mode: .live) { MetalRenderer() }
        let old = NSApp.mainMenu
        let oldWindows = NSApp.windowsMenu
        NSApp.mainMenu = CairnApp.menu(title: config.title)
        defer { NSApp.mainMenu = old; NSApp.windowsMenu = oldWindows }
        view.onApply = { surfaces.apply($0) }
        engine.start()
        defer {
            view.shutDown()
            _ = engine.waitUntilStopped()
            board.releaseGlobally()
        }
        guard let first = engine.wait(through: 0)?.frame else { throw SaveCheck.Failure("startup") }
        let window = config.makeWindow(view: view, surfaces: surfaces, first: first, persistToolbar: false)
        window.ignoresMouseEvents = true
        try require(!window.isVisible && !window.isKeyWindow, "window shown")
        guard let toolbar = window.toolbar else { throw SaveCheck.Failure("no NSToolbar attached to worksheet window") }
        try require(toolbar.displayMode == .iconOnly, "fresh toolbar mode")
        try require(!toolbar.autosavesConfiguration && toolbar.allowsUserCustomization, "toolbar configuration")
        try require(window.title == "Untitled", "missing document title")
        var frame = first
        func settle(_ events: [Event] = []) throws {
            guard let p = engine.wait(through: engine.send(events)) else { throw SaveCheck.Failure("frame timeout") }
            view.applyLatestFrame()
            frame = p.frame
            window.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        try settle()
        guard let main = surfaces.bar?.main else { throw SaveCheck.Failure("menu bar") }
        func item(_ claim: UInt32) throws -> NSToolbarItem {
            guard let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == "^\(claim)" }) else {
                throw SaveCheck.Failure("missing toolbar item ^\(claim)")
            }
            return item
        }
        func button(_ claim: UInt32) throws -> NSButton {
            guard let button = try item(claim).view as? NSButton else { throw SaveCheck.Failure("missing button") }
            return button
        }
        func press(_ claim: UInt32) throws {
            let b = try button(claim)
            try require(b.isEnabled, "disabled ^\(claim)")
            b.performClick(nil)
        }
        func menu(_ name: String) throws {
            let id = frame.surfaces.first { $0.kind == .menuBar }?.status.menu.compactMap(\.control)
                .first { ControlRef(claim: $0.claim, key: $0.key % 256).label == name }?.label ?? name
            guard let (m, index) = surfaces.bar?.find(id), m.items[index].isEnabled else {
                throw SaveCheck.Failure("menu item \(id)")
            }
            m.performActionForItem(at: index)
        }
        func key(_ char: String, enabled: Bool = true) throws {
            let mask: NSEvent.ModifierFlags = (char == "Z" || char == "N" || char == "F") ? [.command, .shift] :
                char == "i" ? [.command, .option] : .command
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mask,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char,
                isARepeat: false, keyCode: char == "F" ? 3 : char == "N" ? 45 : char.lowercased() == "z" ? 6 : char == "s" ? 1 : char == "i" ? 34 : 15)!
            let handled = main.performKeyEquivalent(with: event)
            if !handled { view.keyDown(with: event) }
            try require(!enabled || handled, "menu did not handle ⌘\(char)")
        }
        func singleKey(_ char: String) throws {
            let seq = engine.lastSeq
            try key(char)
            try require(engine.lastSeq == seq + 1 && surfaces.bar?.lastSeq == seq + 1, "expected one ⌘\(char)")
        }
        func type(_ char: String, code: UInt16) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
            window.firstResponder?.keyDown(with: event)
        }
        func once(_ action: () throws -> Void) throws {
            let seq = engine.lastSeq
            try action()
            try require(engine.lastSeq == seq + 1 && surfaces.bar?.lastSeq == seq + 1, "expected one menuSelect")
            try settle()
            try require(window.firstResponder === view, "lost focus")
        }
        func value() -> String? {
            if let cell = frame.ax.first(where: { $0.control == ControlRef(claim: 16, key: 18) }) { return cell.value }
            // B3 is now a real field. Check the inspector's committed value instead.
            guard frame.ax.contains(where: { $0.label == "B3" && $0.role == .textField }),
                  let i = frame.ax.firstIndex(where: { $0.label == "Value" || $0.label == "Original" }),
                  frame.ax.indices.contains(i + 1) else { return nil }
            return frame.ax[i + 1].label
        }
        func shown(_ text: String) -> Bool { frame.ax.contains { $0.label == text } }
        func request(_ id: Int) throws -> ReplayMailbox.Operation {
            let ops = mailbox.requests.withLock { $0 }
            guard ops.count == id, let op = ops.last, frame.effects.allSatisfy({
                if case let .focus(field) = $0 { return field == frame.textInput?.control }
                return false
            }) else { throw SaveCheck.Failure("expected document operation \(id), got \(ops.count)") }
            return op
        }
        func enabled(_ claim: UInt32, _ label: String, _ expected: Bool) throws {
            let slot = try item(claim)
            let b = try button(claim)
            guard let (m, index) = surfaces.bar?.find(b.accessibilityIdentifier()) else {
                throw SaveCheck.Failure("missing menu for \(label)")
            }
            m.update()
            let entry = m.items[index]
            toolbar.validateVisibleItems()
            try require(b.image != nil && !slot.isHidden && slot.label == label && slot.toolTip?.hasPrefix(label) == true && b.toolTip == slot.toolTip &&
                        slot.paletteLabel == label && b.accessibilityLabel() == label &&
                        b.isEnabled == expected && slot.isEnabled == expected &&
                        entry.title == label && entry.isEnabled == expected &&
                        slot.menuFormRepresentation?.title == label && slot.menuFormRepresentation?.isEnabled == expected,
                        "toolbar/menu validation for \(label)")
        }
        try require(main.items.compactMap { $0.submenu?.title }.dropFirst().prefix(8) ==
                    ["File", "Edit", "View", "Insert", "Sheet", "Table", "Format", "Window"], "menu order \(main.items.map { $0.submenu?.title })")
        guard let edit = main.items[2].submenu else { throw SaveCheck.Failure("no Edit") }
        print("installed Edit", edit.items.map { $0.title })
        try require(edit.items.prefix(8).map(\.title) == ["Undo", "Redo", "Clear Contents", "", "Cut", "Copy", "Paste", "Select All"],
                    "Edit responder commands")
        try require(edit.items.filter { $0.title == "Undo" || $0.title == "Redo" }.count == 2, "duplicate history")
        let late = edit.addItem(withTitle: "Late command", action: nil, keyEquivalent: "")
        try require(surfaces.bar?.barCount == 7 && shown("Not saved"), "bootstrap")
        try enabled(31, "Undo", false)
        try enabled(32, "Redo", false)
        try enabled(59, "Save", true)
        try enabled(61, "Reopen", false)
        try require(try button(31).toolTip == "Undo (⌘Z)" && button(59).toolTip == "Save (⌘S)" &&
                    button(39).toolTip == "Formula… (⇧⌘F)", "shortcut discoverability")
        let emptyHistory = engine.lastSeq
        try key("z", enabled: false)
        try key("Z", enabled: false)
        try require(engine.lastSeq == emptyHistory, "disabled Edit shortcut fell through")
        let undo = try button(31)
        let save = try button(59)
        func node(_ claim: UInt32, _ key: UInt32 = 0) throws -> AxNode {
            guard let n = frame.ax.first(where: { $0.control == .init(claim: claim, key: key) }) else {
                throw SaveCheck.Failure("missing canvas control ^\(claim)#\(key)")
            }
            return n
        }
        func click(_ claim: UInt32, _ key: UInt32 = 0) throws {
            let r = try node(claim, key).rect
            let p = Point(x: r.x + r.w / 2, y: r.y + r.h / 2)
            try settle([.pointerMove(p), .pointerDown(p, .primary, clicks: 1, Mods()), .pointerUp(p, .primary, Mods())])
        }
        func checkRange(_ open: Bool) throws {
            try SaveCheck.neutral(frame)
            let cells = frame.ax.filter { $0.control?.claim == 16 }
            let lines = frame.ax.first { $0.control?.claim == 12 }
            try require(cells.count == 128 && cells.filter(\.selected).compactMap { $0.control?.key } == [44, 45, 52, 53]
                        && cells.allSatisfy { $0.rect.w >= 72 && $0.rect.h >= 23 && $0.rect.x >= 0 &&
                            $0.rect.y >= 0 && $0.rect.x + $0.rect.w <= frame.size.w && $0.rect.y + $0.rect.h <= frame.size.h },
                        "clipped grid or wrong AX range")
            try require(try node(25, 86).label == "Value at D6" && frame.textInput?.text == "145" &&
                        shown("Pasted D6:E7") && (open ? shown("Count") && shown("Sum") && shown("4") &&
                        !shown("Count  4") && !shown("Sum  480") : shown("Count  4") && shown("Sum  480")), "selection and totals")
            try require(shown("Info") == open && (lines != nil) == open && (!open ||
                        (lines?.role == .checkbox && shown("69") && shown("188") && shown("480") && shown("Minimum") && shown("Maximum"))),
                        "inspector details or AX")
        }
        guard let viewMenu = main.items[3].submenu else { throw SaveCheck.Failure("no View") }
        guard let toggle = viewMenu.items.first(where: { $0.action == #selector(NSWindow.toggleToolbarShown(_:)) }),
              let customize = viewMenu.items.first(where: { $0.action == #selector(NSWindow.runToolbarCustomizationPalette(_:)) }),
              let i = frame.windowIndex else { throw SaveCheck.Failure("View toolbar commands") }
        let sizer = WindowSizer()
        window.delegate = sizer
        let minimum = frame.surfaces[i].minSize
        sizer.apply(minimum, to: window)
        func resize(_ size: Size) throws {
            window.setContentSize(NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
            try settle()
            try require(frame.size == size, "resize mismatch")
        }
        func cycle(_ mode: NSToolbar.DisplayMode, minimumSize: Bool) throws {
            toolbar.displayMode = mode
            try resize(size)
            if minimumSize {
                let proposed = sizer.windowWillResize(window, to: NSSize(width: 100, height: 100))
                window.setFrame(NSRect(origin: window.frame.origin, size: proposed), display: false)
                try settle()
            }
            let expected = minimumSize ? minimum : size
            let bounds = NSSize(width: CGFloat(expected.w), height: CGFloat(expected.h))
            let original = window.frame
            for hidden in [true, false, true, false] {
                viewMenu.update()
                try require(toggle.isEnabled && customize.isEnabled, "View toolbar commands")
                viewMenu.performActionForItem(at: viewMenu.index(of: toggle))
                try settle()
                sizer.apply(minimum, to: window)
                try settle()
                try require(toolbar.isVisible != hidden && window.firstResponder === view, "toolbar visibility or focus")
                try require(window.frame.maxY == original.maxY && window.frame.minX == original.minX &&
                            window.contentRect(forFrameRect: window.frame).size == bounds &&
                            window.contentLayoutRect.size == bounds && view.bounds.size == bounds &&
                            frame.size == expected && view.shown?.frame.size == expected,
                            "toolbar changed content or top edge at \(expected), frame \(window.frame), view \(view.bounds)")
                try checkRange(true)
            }
            try require(original == window.frame, "toolbar frame drift")
            print("toolbar · two View hide/show cycles, mode", mode.rawValue, "content", bounds)
        }
        func probe(lines: Bool, scale: Int) throws {
            let image = try Renderer().image(frame, scale: Float(scale))
            let d6 = try node(16, 44).rect, e7 = try node(16, 53).rect, a1 = try node(16, 1).rect
            func pixel(_ x: Int32, _ y: Int32) -> Color { image.pixel(Int(x) * scale, Int(y) * scale) }
            let x = e7.x + e7.w - 1, y = e7.y + e7.h - 1
            let border = pixel(d6.x, d6.y)
            let paper = pixel(a1.x + 4, a1.y + 4)
            let tint = pixel(e7.x + 4, e7.y + 4)
            try require(border == pixel(x, y) && border == pixel(x, d6.y) && border == pixel(d6.x, y)
                        && border.g > border.r && Int(paper.g) - Int(border.g) > 100
                        && paper == pixel(d6.x + 4, d6.y + 4) && tint != paper && tint != border,
                        "range outline, origin or fill")
            try require((pixel(a1.x + a1.w - 1, a1.y + 4) != paper) == lines &&
                        (pixel(a1.x + 4, a1.y + a1.h - 1) != paper) == lines, "gridlines did not change")
            try require((pixel(d6.x + d6.w - 1, d6.y + 5) != paper) == lines &&
                        (pixel(d6.x + 5, d6.y + d6.h - 1) != paper) == lines, "rules within selection")
            if scale == 1 {
                try image.writePNG(to: sheetPackage.appendingPathComponent("build/toolbar-check/range-1x.png"))
            }
        }
        try enabled(11, "Hide Inspector", true)
        func paste(_ text: String) throws {
            board.clearContents()
            try require(board.setString(text, forType: .string) &&
                        NSApp.sendAction(#selector(NSText.paste(_:)), to: view, from: nil), "private Paste")
            try settle([.pointerExit])
        }
        if objectsOnly {
            try resize(minimum)
            let sum = "-665666667776.75"
            try paste("-789123456789\t123456789012\t0.25")
            let open = shown(sum)
            try capture(window, frame, "summary")
            try once { try press(11) }
            let closed = shown("Sum  " + sum)
            try capture(window, frame, "summary-closed")
            print("signed sum", sum, "inspector", open, "footer", closed,
                  frame.ax.map(\.label).filter { $0.hasPrefix("Sum") })
            try require(open && closed, "signed summary overflowed prematurely")
            try once { try press(11) }
            let implicit = NSRange(location: NSNotFound, length: 0)
            func control(_ claim: UInt32, _ index: UInt32) throws -> AxNode {
                guard let n = frame.ax.first(where: {
                    $0.control?.claim == claim && $0.control!.key % 256 == index
                }) else { throw SaveCheck.Failure("missing object control ^\(claim)/\(index)") }
                return n
            }
            func choose(_ claim: UInt32, _ index: UInt32 = 0) throws {
                let n = try control(claim, index)
                try click(claim, n.control!.key)
            }
            func snap(_ name: String) throws {
                try settle([.pointerExit])
                try require(!window.isVisible && !window.isKeyWindow, "object capture visible")
                try capture(window, frame, name)
            }
            for height: Int32 in [580, 639, 640, 728] {
                try resize(Size(w: 864, h: height))
                for closed in [false, true] {
                    let text = closed ? "Sum  " + sum : sum
                    try require(shown(text) && frame.draws.contains { d in
                        guard case let .text(p, f, _, str) = d, str == text, f.size == 12, f.weight == 600,
                              f.tabular else { return false }
                        let w = TextSystem.shared.shape(f, str)
                        return p.x + w.width <= 848 && p.y + w.descent < height &&
                            (closed ? p.y > height - 37 : p.x >= 676 && p.y < height - 37)
                    }, "signed sum missing or clipped \(height), closed \(closed)")
                    try once { try press(11) }
                }
            }
            try resize(minimum)
            let huge = "-" + String(repeating: "9", count: 88)
            try paste(huge + "\t0")
            for closed in [false, true] {
                let copy = try control(55, 0)
                try require(copy.value == huge && shown("###"), "lost unabridged AX value")
                let element = try GridCheck.element(view, copy.control!.label)
                try require((element.accessibilityValue() as? String) == huge, "native AX overflow")
                try snap(closed ? "overflow-closed" : "overflow")
                try choose(55)
                try require(try control(55, 0).focused && shown("⌘C") && control(55, 0).value == huge,
                            "no visible Copy focus")
                if !closed { try snap("overflow-focused") }
                try enabled(31, "Undo", false)
                edit.update()
                try require(!edit.items[2].isEnabled, "Clear Contents enabled on read-only total")
                try settle([.cut, .key(.backspace, Mods()), .key(.delete, Mods()), .paste("8"), .insertText("9")])
                try require(try control(55, 0).focused && control(55, 0).value == huge, "edits reached worksheet")
                try settle([.key(.escape, Mods())])
                try enabled(31, "Undo", true)
                try require(frame.textInput?.text == huge, "overflow changed editor")
                try once { try press(11) }
            }
            print("summary · measured complete signed total and real overflow with full AX")
            try resize(size)
            try once { try press(24) }
            let data = "Trail\tAscent\tChange\nOak\t24\t=B2-30\nFern\t42\t=B3-30\nHill\t30\t=B4-30\nLake\t\t\nElm\t16\t=B6-30\nPine\t\t=1/0\nPark\t\tLater"
            try paste(data)
            try snap("objects-before")
            try enabled(46, "Table", true)
            try enabled(47, "Chart", true)
            try enabled(48, "Format", true)
            guard let insert = main.items[4].submenu else { throw SaveCheck.Failure("no Insert menu") }
            try require(insert.items.map(\.title) == ["Sheet", "Table", "Chart", "Formula…"], "Insert order")
            // No frame adoption between the text event and these two real commands.
            view.insertText("=SU", replacementRange: implicit)
            try press(46)
            try menu("^47")
            try settle()
            func blocked(_ str: String) throws {
                try enabled(46, "Table", false)
                try enabled(47, "Chart", false)
                try require(frame.textInput?.text == str && !shown("Items"), "stored a draft or inserted an object")
            }
            try blocked("=SU")
            let beforeFormat = frame.textInput
            let address = try node(25, 257).rect
            try once { try press(48) }
            let after = try node(25, 257).rect
            try require(address.x == after.x && address.y == after.y && address.h == after.h &&
                        frame.textInput?.text == beforeFormat?.text && frame.textInput?.selection.start == beforeFormat?.selection.start &&
                        frame.textInput?.selection.end == beforeFormat?.selection.end,
                        "Format lost proposal or moved the address field")
            try once { try press(48) }
            try blocked("=SU")
            view.setMarkedText("M", selectedRange: NSRange(location: 1, length: 0), replacementRange: implicit)
            try settle()
            try blocked("=SUM")
            try settle([.key(.tab, Mods()), .key(.tab, Mods(shift: true))])
            try blocked("=SUM")
            view.unmarkText()
            try settle()
            try settle([.key(.escape, Mods())])
            try once { try press(39) }
            try blocked("=")
            try settle([.key(.escape, Mods())])
            try require(frame.ax.filter { $0.control?.claim == 16 && $0.selected }.count == 24, "proposal source")
            try once { try press(46) }
            try enabled(46, "Table", false)
            try require(shown("Table   1 of 1") && shown("-8") && shown("112"), "linked totals")
            try choose(53)
            let session = frame.textInput?.control
            try require(session?.claim == 54, "table field")
            view.insertText("   ", replacementRange: implicit)
            type("\r", code: 36)
            try settle()
            try require(frame.textInput?.control == session && frame.textInput?.text == "   ", "invalid table name lost focus")
            try once { try menu("^44") }
            try settle([.selectAll])
            view.insertText("Sheet 2", replacementRange: implicit)
            try settle()
            try require(frame.textInput?.control == session && frame.textInput?.text == "Sheet 2", "name after freeze")
            try once { try press(31) }
            try require(frame.textInput?.text == "   ", "name draft Undo")
            try once { try press(32) }
            type("\r", code: 36)
            try settle()
            try require(try control(53, 0).label == "Rename Sheet 2", "equal tab and table name")
            try choose(53)
            try require(frame.textInput?.control != session, "reused name session")
            // Hold the last adopted table editor while opening an identically named sheet.
            guard let renameSheet = frame.surfaces.first(where: { $0.kind == .menuBar })?.status.menu
                .compactMap(\.control).first(where: { $0.claim == 33 && $0.key % 256 == 0 })
            else { throw SaveCheck.Failure("missing sheet rename") }
            let queued = engine.send([.key(.enter, Mods()), .menuSelect(place: 9, renameSheet)])
            try require(engine.wait(through: queued) != nil && (view.shown?.throughSeq ?? 0) < queued,
                        "sheet name unexpectedly adopted")
            view.insertText("x", replacementRange: NSRange(location: 6, length: 1))
            try settle()
            try require(frame.textInput?.control.claim == 56 && frame.textInput?.text == "Sheet 2",
                        "late table edit migrated to sheet name")
            type("\u{1b}", code: 53)
            try settle()
            try choose(53)
            view.insertText("Elevation", replacementRange: implicit)
            type("\r", code: 36)
            try settle()
            try require(shown("Elevation") && shown("Sheet 2"), "rename changed sheet")
            try choose(51, 3)
            try require(!shown("Numeric sums"), "totals still visible")
            try choose(51, 3)
            try choose(51, 1)
            try choose(51, 1)
            try choose(51, 2)
            try choose(51, 2)
            try snap("table")
            try once { try menu("^47") }
            try require(shown("Chart   2 of 2") && shown("Bars"), "menu chart")
            try choose(51, 5)
            func bars() -> [Rect] {
                frame.draws.compactMap { draw in
                    guard case let .rect(r, c, _, _) = draw, r.h == 10,
                        c == Color(r: 5, g: 119, b: 133) || c == Color(r: 184, g: 79, b: 45)
                    else { return nil }
                    return r
                }
            }
            func chartText(_ label: String) -> Bool {
                guard let left = try? control(49, 0).rect.x else { return false }
                return frame.draws.contains { draw in
                    guard case let .text(p, font, _, text) = draw, text == label else { return false }
                    let ink = TextSystem.shared.shape(font, text)
                    return p.x >= left && p.x + ink.width <= frame.size.w - 16 &&
                        p.y + ink.descent < frame.size.h - 37
                }
            }
            let original = bars()
            try require(chartText("Trail") && chartText("Oak") && chartText("Change"), "named categories")
            try require(original.map(\.w) == [24, 48, 56] && original[0].x + 24 == original[1].x &&
                        original[2].x + 56 == original[1].x, "expected common signed baseline \(original)")
            try require(["Text", "Blank", "#DIV/0!", "0", "Later"].allSatisfy(shown), "mixed value kinds")
            try snap("chart")
            try click(16, 10)
            try settle([.insertText("37"), .key(.enter, Mods())])
            let changed = bars()
            try require(try changed.map(\.w) == [28, 48, 56] && changed[0].x == original[1].x &&
                        node(16, 11).value == "7", "chart did not cross baseline after dependency edit")
            try snap("chart-changed")
            try once { try press(31) }
            try require(bars() == original, "chart undo")
            try once { try press(32) }
            try require(bars() == changed, "chart redo")
            try choose(51, 4)
            try require(shown("Dots") && bars().isEmpty, "chart type")
            try resize(minimum)
            try snap("chart-small")
            try Renderer().image(frame, scale: 1).writePNG(to: sheetPackage.appendingPathComponent(
                "build/toolbar-check/chart-small-1x.png"))
            try settle([.windowFocus(false)])
            try snap("chart-inactive")
            try settle([.windowFocus(true)])
            try choose(52)
            try choose(49, 3)
            try require(shown("Elevation") && shown("5"), "table total after recalculation")
            try snap("table-small")
            try click(16, 10)
            try settle([.key(.down, Mods(shift: true)), .key(.down, Mods(shift: true))])
            try once { try press(48) }
            for index: UInt32 in [3, 5, 6, 9, 15] { try choose(50, index) }
            try require(try node(16, 10).value == "$37.00" && node(16, 26).value == "$30.00" &&
                        node(16, 11).value == "7" && node(16, 42).value == "16", "format range")
            try snap("format-small")
            try resize(size)
            try snap("format")
            try once { try menu("^48") }
            try choose(49, 2)
            try choose(49, 4)
            let stale = try GridCheck.element(view, control(51, 0).control!.label)
            try choose(51)
            try require(!stale.accessibilityPerformPress() && shown("Table   1 of 1"), "stale removal")
            try once { try press(31) }
            try require(shown("Dots") && !stale.accessibilityPerformPress(), "undo removal")
            try once { try press(32) }
            try choose(51)
            try require(try !shown("Items") && node(16, 10).value == "$37.00" && node(16, 11).value == "7",
                        "removal changed cells")
            try snap("objects-removed")
            try once { try menu("^46") }
            try once { try press(47) }
            try require(shown("Chart   2 of 2") && !stale.accessibilityPerformPress(), "reinsertion reused identity")
            try once { try press(31) }
            try once { try press(31) }
            try once { try press(31) }
            try once { try press(31) }
            if !shown("Dots") { try choose(49, 4) }
            try require(shown("Dots") && shown("Chart   2 of 2"), "original descriptors")
            try once { try menu("^33#1") }
            try require(shown("Dots"), "duplicate lost chart")
            try once { try menu("^33#3") }
            try once { try menu("^33#2") }
            try require(!shown("Items"), "empty page inherited chart")
            try once { try press(31) }
            try require(shown("Dots"), "undo page removal")
            try once { try press(32) }
            try click(35, 1)
            try require(shown("Dots"), "original page lost chart")
            try once { try press(59) }
            guard case .write(let disk) = try request(1), disk.first == 4
                else { throw SaveCheck.Failure("missing v4") }
            try settle([.reply(id: 1, .done)])
            try click(35, 0)
            try once { try press(61) }
            try require(try request(2) == .read, "v4 read")
            try settle([.reply(id: 2, .bytes(disk))])
            try require(try shown("Dots") && node(16, 10).value == "$37.00", "reopened object and style")
            try click(16, 11)
            try require(frame.textInput?.text == "=B2-30", "formula after reopening")
            try snap("objects-reopened")

            // Saturate both axes. Test the row in the diagram separately from
            // A16 in the grid and the last sum separately from the source cells.
            try once { try press(24) }
            let headings = (1...8).map { "Set \($0)" }.joined(separator: "\t")
            let values = (2...16).map { row in
                (1...8).map { String(row * 100 + $0) }.joined(separator: "\t")
            }
            try paste(([headings] + values).joined(separator: "\n"))
            for claim: UInt32 in [46, 47] {
                try once { try press(claim) }
                let isTable = claim == 46
                for height: Int32 in [580, 619, 620, 621, 639, 640, 641, 728] {
                    try resize(Size(w: 864, h: height))
                    let remove = try control(51, 0).rect
                    let lines = try node(12).rect
                    let freeze = try control(44, 1)
                    let last = try node(16, 121).rect
                    try require(last.y + last.h <= height - 37 && last.h >= 26 &&
                                remove.h > 0 && remove.y + remove.h < lines.y &&
                                lines.y + lines.h <= height - 37 && freeze.control!.key > 256,
                                "panel crowded at \(height)")
                    try require(isTable || (chartText("Cell") && chartText("Set 1") && chartText("A2")),
                                "missing coordinate heading")
                    let bottom = isTable ? "13620" : "1601"
                    try require(frame.draws.contains { draw in
                        guard case let .text(p, font, _, text) = draw, text == bottom, p.x >= 750 else { return false }
                        let ink = TextSystem.shared.shape(font, text)
                        return p.y + ink.descent < remove.y && p.x + ink.width <= 848
                    }, "last value missing from ^\(claim) at \(height)")
                    if height == 580 { try snap(isTable ? "table-full" : "chart-full") }
                }
            }
            try resize(minimum)
            try choose(51, 5)
            try require(chartText("Cell") && chartText("Set 2") && chartText("B2") &&
                        chartText("1602") && !chartText("Set 1"), "numeric column mislabeled as category")
            try snap("chart-next")

            try once { try press(24) }
            try paste("Region\t2023\t2024\nEast\t10\t20\nWest\t5\t7")
            try once { try press(47) }
            try require(["Region", "East", "2023", "2024"].allSatisfy(chartText) &&
                        bars().map(\.w) == [52, 104], "horizontal period axis")
            try snap("period-across")
            try once { try press(31) }
            try once { try menu("^46") }
            try require(["2023", "2024", "15", "27"].allSatisfy(chartText), "period header and totals")
            try snap("period-headers")
            try choose(51, 1)
            try require(chartText("2038") && chartText("2051"), "numeric header toggle")
            try once { try press(31) }
            try once { try press(47) }
            try require(bars().map(\.w) == [104, 52] && chartText("2023"), "header entered scale")
            try choose(51, 5)
            try require(bars().map(\.w) == [104, 36] && chartText("2024"), "next period series")
            try snap("period-chart")
            try once { try press(24) }
            try paste("Year\tSales\n2023\t10\n2024\t20\n2025\t15")
            try once { try menu("^47") }
            try require(["Year", "Sales", "2023", "2024", "2025"].allSatisfy(chartText) &&
                        bars().map(\.w) == [52, 104, 78], "direct period categories")
            try snap("period-axis")
            print("objects · menu and toolbar, no-gap drafts, table and chart, signed bars \(original) → \(changed), private v4")
            return
        }
        if formulasOnly {
            let implicit = NSRange(location: NSNotFound, length: 0)
            func draft(_ text: String) throws {
                guard let f = frame.textInput, f.text.utf8.elementsEqual(text.utf8),
                      let node = frame.ax.first(where: { $0.control == f.control }),
                      node.focused, node.value.utf8.elementsEqual(text.utf8) else {
                    throw SaveCheck.Failure("expected draft \(text.prefix(28)), got \(frame.textInput?.text.prefix(28) ?? "none")")
                }
            }
            func offer(_ name: String = "SUM") throws -> AxNode {
                guard let n = frame.ax.first(where: { $0.control?.claim == 40 && $0.label == "Insert \(name) function" })
                else { throw SaveCheck.Failure("missing \(name) suggestion for \(frame.textInput?.text ?? "")") }
                return n
            }
            func center(_ n: AxNode) -> Point {
                Point(x: n.rect.x + n.rect.w/2, y: n.rect.y + n.rect.h/2)
            }
            func mouse(_ kind: NSEvent.EventType, _ p: Point, clicks: Int = 1) {
                let local = NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))
                let e = NSEvent.mouseEvent(with: kind, location: view.convert(local, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
                switch kind {
                case .leftMouseDown: view.mouseDown(with: e)
                case .leftMouseDragged: view.mouseDragged(with: e)
                case .leftMouseUp: view.mouseUp(with: e)
                default: preconditionFailure()
                }
            }
            func tap(_ n: AxNode) throws {
                mouse(.leftMouseDown, center(n))
                mouse(.leftMouseUp, center(n))
                try settle()
            }
            func esc() throws {
                view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                try settle()
            }
            func confirm() throws { type("\r", code: 36); try settle() }
            func input(_ str: String) throws {
                view.insertText(str, replacementRange: implicit)
                try settle()
            }
            func snap(_ name: String) throws {
                try settle([.pointerExit])
                try require(!window.isVisible && !window.isKeyWindow, "visible capture")
                try capture(window, frame, "formula-" + name)
            }
            func finishButton(_ label: String) throws -> AxNode {
                guard let n = frame.ax.first(where: { $0.control?.claim == 41 && $0.label == label })
                else { throw SaveCheck.Failure("missing " + label) }
                return n
            }
            try enabled(39, "Formula…", true)
            try click(16, 3)
            try paste("99")
            try input("=")
            try tap(node(16, 1))
            try tap(node(16, 9))
            try draft("=A2")
            try esc()
            try require(try node(16, 3).value == "99", "pick Cancel wrote C1")
            try input("=SU")
            try require(!shown("Apply formula"), "Apply competing with SUM")
            try tap(node(16, 1))
            try draft("=SU")
            try tap(offer())
            try tap(node(16, 1))
            try tap(node(16, 9))
            try draft("=SUM(A2")
            let again = try center(node(16, 17))
            mouse(.leftMouseDown, again, clicks: 2)
            mouse(.leftMouseUp, again, clicks: 2)
            try settle()
            try draft("=SUM(A3")
            let first = try center(node(16, 1))
            mouse(.leftMouseDown, again)
            mouse(.leftMouseDragged, first)
            mouse(.leftMouseUp, first)
            try settle()
            try draft("=SUM(A3:A1")
            try input(")")
            try confirm()
            try require(try node(16, 3).value == "0", "retargeted result")
            try once { try key("z") }
            try require(try node(16, 3).value == "99", "retarget needs multiple worksheet Undos")
            try once { try key("z") }
            try click(16, 1)
            try paste("1\t2")
            for split in [true, false] {
                if split {
                    for part in ["=", "1", "+", "2"] { try input(part) }
                } else { try input("=1+2") }
                try draft("=1+2")
                try confirm()
                try require(try node(16, 1).value == "3" && node(16, 9).value.isEmpty, "typed into wrong cell")
                try once { try key("z") }
                try require(try node(16, 1).selected && node(16, 2).selected && node(16, 1).value == "1",
                            "split entry Undo")
            }
            try paste("2\tNotes\n3\t\n4\t")
            try click(16, 3)
            type("=", code: 24)
            try settle()
            try require(frame.ax.filter { $0.control?.claim == 40 }.count == 5, "bare equals")
            try snap("picker")
            type("S", code: 1)
            type("U", code: 32)
            try settle()
            try draft("=SU")
            let old = try offer()
            let stale = try GridCheck.element(view, old.control!.label)
            try require(stale.accessibilityLabel() == "Insert SUM function", "completion AX")
            try snap("prefix")
            try tap(old)
            try draft("=SUM(")
            try require(!stale.accessibilityPerformPress(), "stale second completion")
            try once { try key("z") }
            try draft("=SU")
            type("\t", code: 48)
            try settle()
            try draft("=SUM(")
            let a1 = try center(node(16, 1)), a3 = try center(node(16, 17))
            mouse(.leftMouseDown, a1)
            mouse(.leftMouseDragged, a3)
            try settle()
            try draft("=SUM(")
            mouse(.leftMouseUp, a3)
            try settle()
            try draft("=SUM(A1:A3")
            try input(" )")
            let authored = "=SUM(A1:A3 )"
            try draft(authored)
            try require(shown("Result   9") && shown("Original") && shown("Empty"), "preview mutated cell")
            try snap("range")
            try confirm()
            try require(try node(16, 3).value == "9", "SUM result")
            try click(16, 1)
            try input("7.50")
            try confirm()
            try require(try node(16, 3).value == "14.5", "stale calculation")
            try once { try key("z") }
            try require(try node(16, 3).value == "9", "Undo dependency")
            try once { try key("Z") }
            try click(16, 3)
            try draft(authored)
            try once { try key("s") }
            guard case .write(let bytes) = try request(1), bytes.first == 4 else {
                throw SaveCheck.Failure("v4 write")
            }
            try settle([.reply(id: 1, .done)])
            try once { try key("r") }
            try require(try request(2) == .read, "reopen request")
            try settle([.reply(id: 2, .bytes(bytes))])
            try require(try node(16, 3).value == "14.5", "reopened result")
            try draft(authored)
            try snap("reopened")
            try click(16, 1)
            try draft("7.50")
            try input("=C1")
            try require(shown("#CYCLE!   Circular reference"), "preview missed indirect cycle")
            try snap("cycle-preview")
            try confirm()
            try require(try node(16, 3).value == "#CYCLE!" && node(16, 1).value == "#CYCLE!", "cycle")
            try snap("cycle")
            try click(16, 1)
            try input("7.50")
            try confirm()
            try require(try node(16, 3).value == "14.5", "cycle did not clear")
            print("formula · =SU → SUM by pointer and Tab, A1:A3 drag, 9 → 14.5, Undo/Redo, v4 literal \(authored), cycle repaired")

            // Occupied neighbors in both directions. Select the entire first
            // column using only the keyboard and review a safe destination.
            try settle([.key(.home, Mods(command: true)), .key(.pageDown, Mods(shift: true))])
            func column() throws {
                let cells = frame.ax.filter { $0.control?.claim == 16 && $0.selected }
                try require(cells.count == 16 && cells.allSatisfy { $0.label.hasPrefix("A") }, "lost source selection")
            }
            try column()
            guard let currency = frame.ax.first(where: { $0.control?.claim == 50 && $0.label == "Currency" }),
                  let table = main.items[6].submenu else { throw SaveCheck.Failure("missing metadata controls") }
            let oldFormat = try GridCheck.element(view, currency.control!.label)
            try once { try key("F") }
            try draft("=")
            table.update()
            let writes = table.items.filter { !$0.isSeparatorItem }
            try require(writes.count == 4 && writes.allSatisfy { !$0.isEnabled } &&
                        !oldFormat.accessibilityPerformPress() &&
                        !frame.ax.contains { [50, 43, 44].contains($0.control?.claim ?? 0) },
                        "proposal metadata controls")
            for col: UInt32 in 0..<8 {
                let heading = try center(node(20, col)), cell = try center(node(16, col+1))
                try require(heading.x == cell.x, "heading moved during proposal")
            }
            try require(shown("A1:A16 → D1") && shown("Value at D1"), "destination preview")
            try snap("reuse")
            if try finishButton("Cancel formula").control!.key % 256 == 0 {
                try esc()
                try once { try press(39) }
            }
            let oldCancel = try finishButton("Cancel formula").control!
            guard let held = try item(31).menuFormRepresentation, let barMenu = surfaces.bar else {
                throw SaveCheck.Failure("proposal overflow item")
            }
            try require(try oldCancel.key % 256 != 0 && frame.textInput!.control.key >= 256 &&
                        button(31).accessibilityIdentifier() == oldCancel.label, "unscoped proposal Undo")
            try enabled(31, "Undo", true)
            try once { try press(31) }
            try column()
            table.update()
            try require(table.items.filter { !$0.isSeparatorItem && $0.isEnabled }.count == 4 &&
                        frame.ax.contains { $0.control?.claim == 50 && $0.label == "Currency" && $0.checked == false && $0.control != currency.control }, "metadata not restored")
            try once { try press(39) }
            barMenu.choose(held)
            try settle([.menuSelect(place: 9, oldCancel)])
            try draft("=")
            try once { try key("z") }
            try column()
            try once { try key("F") }
            try input("S")
            try once { try key("z") }
            try draft("=")
            try settle([.key(.backspace, Mods())])
            try draft("")
            try enabled(59, "Save", false)
            try enabled(61, "Reopen", false)
            try enabled(32, "Redo", false)
            try settle([.undo])
            try draft("=")
            try enabled(32, "Redo", true)
            try once { try key("Z") }
            try draft("")
            try settle([.undo, .undo])
            try column()
            try once { try key("F") }
            let cancelControl = try finishButton("Cancel formula").control!
            try once { try menu(cancelControl.label) }
            try column()
            try once { try key("F") }
            try confirm()
            try draft("=SUM(A1:A16)")
            try require(try node(16, 4).value.isEmpty && node(16, 2).value == "Notes", "premature write")
            try esc()
            try column()
            try once { try press(39) }
            try tap(offer())
            try tap(finishButton("Cancel formula"))
            try column()
            try once { try press(39) }
            try tap(offer())
            try click(16, 7)
            try column()
            try require(try node(16, 4).value.isEmpty, "click-away wrote formula")
            try once { try key("F") }
            try confirm()
            try confirm()
            try require(try node(16, 4).value == "14.5" && node(16, 2).value == "Notes" &&
                        node(16, 3).value == "14.5", "keyboard range insertion")
            try settle([.key(.backspace, Mods())])
            try require(try node(16, 4).value.isEmpty, "Delete formula")
            try once { try key("z") }
            try require(try node(16, 4).value == "14.5", "restore formula")
            print("formula · ⇧⌘F, safe destination D1, Cancel and click-away restore A1:A16, Delete and Undo")

            try click(16, 5)
            // Exercise the actual key equivalent with the preceding edit still
            // in flight, then use Up/Down and Return in the first responder.
            try once { try press(39) }
            try draft("=")
            try esc()
            type("=", code: 24)
            type("m", code: 46)
            try singleKey("F")
            try settle()
            try require(try offer("MIN").selected, "queued picker at =m")
            type("\u{F701}", code: 125)
            try settle()
            try require(try offer("MAX").selected, "highlight MAX")
            try confirm()
            try draft("=MAX(")
            try esc()
            for invalid in ["==S", "=_1=ma"] {
                try input(invalid)
                try require(!frame.ax.contains { $0.control?.claim == 40 }, "second equals completed")
                try esc()
            }
            for (text, code) in [("=LOG10(5)", "#PARSE!"), ("=ABS(1)", "#PARSE!"), ("=A17", "#REF!")] {
                try click(16, 5)
                try input(text)
                if code == "#REF!" {
                    try require(shown("Invalid reference “A17” · Use A1–H16"), "missing reference diagnostic")
                    try snap("diagnostic")
                }
                try confirm()
                try require(try node(16, 5).value == code, "formula diagnostic \(text)")
            }
            try click(16, 5)
            try settle([.key(.backspace, Mods())])
            try click(16, 6)
            try tap(node(25, frame.textInput!.control.key))
            try input("=SU (B1:B2)")
            try settle([.key(.home, Mods())] + Array(repeating: .key(.right, Mods()), count: 3))
            try tap(offer())
            try draft("=SUM (B1:B2)")
            try require(!frame.ax.contains { $0.control?.claim == 40 }, "chooser reopened")
            try confirm()
            try require(try node(16, 6).value == "0", "Return consumed after completion")
            try once { try key("z") }
            try click(16, 6)
            try input("=😀e\u{301}+suZZ (A1)+8")
            let name = NSRange(location: 6, length: 4)
            view.setMarkedText("す", selectedRange: NSRange(location: 1, length: 0), replacementRange: name)
            try settle()
            try draft("=😀e\u{301}+す (A1)+8")
            try enabled(39, "Formula…", false)
            try require(view.markedRange() == NSRange(location: 6, length: 1) &&
                        frame.textInput?.marked?.start == 5 && !frame.ax.contains { $0.control?.claim == 40 },
                        "composition or stale suggestions")
            view.insertText("su", replacementRange: NSRange(location: 6, length: 1))
            try settle()
            try tap(offer())
            try draft("=😀e\u{301}+SUM (A1)+8")
            try require(view.selectedRange() == NSRange(location: 9, length: 0), "UTF-16 replacement caret")
            try once { try key("z") }
            try draft("=😀e\u{301}+su (A1)+8")
            try esc()
            try click(16, 6)
            try input("=1+suZZ(A1)")
            try settle([.key(.home, Mods())] + Array(repeating: .key(.right, Mods()), count: 5))
            let firstChoice = try offer()
            let firstAX = try GridCheck.element(view, firstChoice.control!.label)
            try settle([.key(.left, Mods())])
            try require(try offer().control != firstChoice.control && !firstAX.accessibilityPerformPress(),
                        "same text at another caret")
            try tap(offer())
            try draft("=1+SUM(A1)")
            try once { try key("z") }
            try draft("=1+suZZ(A1)")
            try require(view.selectedRange() == NSRange(location: 4, length: 0), "pre-completion caret")
            try esc()
            print("formula · no second = suggestions, #PARSE! vs #REF!, Unicode IME and mid-name replacement, stale AX")

            // Derive expectations from pre-press AppKit hit testing, then
            // cross-check the frame's caret against the whole shaped line.
            func screen(_ p: Point) -> NSPoint {
                window.convertPoint(toScreen: view.convert(NSPoint(x: CGFloat(p.x), y: CGFloat(p.y)), to: nil))
            }
            func index(_ p: Point) -> Int { view.characterIndex(for: screen(p)) }
            func checkGeometry(_ text: String) throws {
                try draft(text)
                guard let f = frame.textInput,
                      let font = frame.draws.compactMap({ draw -> Font? in
                          if case let .text(o, ft, _, t) = draw, o == f.textOrigin,
                             text.utf8.elementsEqual(t.utf8) { return ft }
                          return nil
                      }).first else { throw SaveCheck.Failure("no whole-line draw") }
                let offsets = TextSystem.shared.shape(font, text).offsets
                let caret = Int(f.selection.end)
                let utf16 = text.unicodeScalars.prefix(caret).reduce(0) { $0 + $1.utf16.count }
                let ime = view.firstRect(forCharacterRange: NSRange(location: utf16, length: 0), actualRange: nil)
                try require(offsets.count == text.unicodeScalars.count + 1 &&
                            f.textOrigin.x + offsets[caret] == f.caret.x &&
                            abs(ime.minX - screen(Point(x: f.caret.x, y: f.caret.y)).x) < 1 &&
                            view.selectedRange().location == utf16, "IME, caret or selection geometry")
            }
            let digits = String((0..<118).map { Character(String($0 % 10)) })
            for scale in [1, 2] {
                try resize(scale == 1 ? minimum : size)
                try settle([.scale(percent: UInt32(scale * 100))])
                try click(16, 6)
                try tap(node(25, frame.textInput!.control.key))
                try input("=😀e\u{301}+SU")
                try checkGeometry("=😀e\u{301}+SU")
                try esc()
                for drag in [false, true] {
                    try tap(node(25, frame.textInput!.control.key))
                    let long = "=1+" + digits + "+SU"
                    try input(long)
                    _ = try offer()
                    try checkGeometry(long)
                    let before = frame.textInput!
                    try require(before.textOrigin.x < before.rect.x, "bar did not scroll")
                    let mid = before.rect.x + before.rect.w / 2
                    func at(_ x: Int32) -> Point { Point(x: x, y: before.rect.y + before.rect.h/2) }
                    let x = index(at(mid)) == index(at(mid+1)) ? mid : mid-1
                    let p = at(x), q = at(x + (drag ? 81 : 1))
                    let a = index(p), b = index(q)
                    try require(a > 0 && b < long.count && (drag ? b > a+2 : a == b), "prepress sample")
                    mouse(.leftMouseDown, p)
                    try settle()
                    try require(frame.textInput?.textOrigin == before.textOrigin &&
                                !frame.ax.contains { $0.control?.claim == 40 }, "shift on dismissal")
                    mouse(.leftMouseDragged, q)
                    try settle()
                    mouse(.leftMouseUp, q)
                    try settle()
                    let range = NSRange(location: a, length: b-a)
                    try require(view.selectedRange() == range && frame.textInput?.textOrigin == before.textOrigin &&
                                index(q) == b, "caret moved before release")
                    if drag && scale == 2 {
                        try snap("selection")
                        try settle([.windowFocus(false)])
                        try snap("inactive")
                        try settle([.windowFocus(true)])
                    }
                    type("0", code: 29)
                    try settle()
                    try draft(String(long.prefix(a)) + "0" + long.dropFirst(b))
                    try once { try key("z") }
                    try draft(long)
                    try require(view.selectedRange() == range, "Undo failed to restore caret/drag")
                    print("formula · \(scale)× bar \(before.rect.w) prepress \(a) → \(b), release and Undo \(range)")
                    try esc()
                }
            }
            try resize(minimum)
            try click(16, 128)
            let bottom = try node(16, 128).rect
            try require(bottom.h >= 23 && bottom.y + bottom.h <= minimum.h, "H16 initially clipped")
            try once { try press(39) }
            try require(try node(16, 128).rect == bottom && shown("Value at H16"), "H16 command")
            try esc()
            try tap(node(25, frame.textInput!.control.key))
            try input("=1+2")
            try require(try node(16, 128).rect == bottom, "H16 typing")
            try tap(finishButton("Apply formula"))
            try require(try node(16, 128).value == "3", "Apply")
            try tap(node(25, frame.textInput!.control.key))
            try draft("=1+2")
            try require(try node(16, 128).rect == bottom, "H16 editing")
            try esc()
            try once { try key("z") }
            try click(16, 6)
            try snap("small-idle")
            try once { try press(39) }
            try input("SUM(A1:A3)+MAX(A1,A2)")
            try require(shown("Result   22"), "minimum result preview")
            try snap("small")
            try settle([.scale(percent: 100)])
            try Renderer().image(frame, scale: 1).writePNG(to: sheetPackage.appendingPathComponent(
                "build/toolbar-check/formula-small-1x.png"))
            try esc()
            // Inspect the actual draw and clip, independently of its AX value.
            func applyValue(_ expected: String?) throws {
                let button = try finishButton("Apply formula")
                let element = try GridCheck.element(view, button.control!.label)
                try require(element.accessibilityLabel() == "Apply formula" &&
                            button.value == (expected ?? "") &&
                            (element.accessibilityValue() as? String) == expected, "preview AX value")
            }
            func checkPreview(_ number: String, fits: Bool) throws -> Int32 {
                let full = "Result   " + number
                var edges: [Int32] = []
                for draw in frame.draws {
                    switch draw {
                    case let .pushClip(r): edges.append(r.x + r.w)
                    case .popClip: _ = edges.popLast()
                    case let .text(p, font, _, text) where text.hasPrefix("Result"):
                        guard let edge = edges.min() else { throw SaveCheck.Failure("missing preview clip") }
                        let available = edge - p.x - 4
                        let width = TextSystem.shared.shape(font, full).width
                        try require((width <= available) == fits &&
                                    text == (fits ? full : "Result too wide") && shown(text) &&
                                    TextSystem.shared.shape(font, text).width <= available,
                                    "preview overflow \(text.prefix(25)) width \(width) into \(available)")
                        try applyValue(fits ? nil : full)
                        return available
                    default: break
                    }
                }
                throw SaveCheck.Failure("no result draw")
            }
            func previewWidths(_ borrowed: Bool) throws -> Int32 {
                try once { try press(39) }
                try draft("=")
                try require(frame.ax.contains { $0.label.hasPrefix("A1:A16 → ") } == borrowed, "range label during width test")
                try input("22")
                let room = try checkPreview("22", fits: true)
                let font = Font(size: 12, weight: 600, tabular: true)
                func digits(_ n: Int) -> String { String(repeating: "9", count: n) }
                guard let last = (1...95).last(where: {
                    TextSystem.shared.shape(font, "Result   " + digits($0)).width <= room
                }), last > 20, last < 95 else { throw SaveCheck.Failure("missing width boundary") }
                for (value, fits) in [(digits(last), true), (digits(last+1), false), (digits(95), false),
                                      ("1/" + String(repeating: "3", count: 90), false), ("7", true)] {
                    try settle([.selectAll])
                    try input("=" + value)
                    try require(try checkPreview(value, fits: fits) == room, "unstable preview width")
                    if borrowed && value == digits(95) { try snap("wide") }
                }
                for text in ["=" + digits(95), "=1+"] {
                    try settle([.selectAll])
                    try input(text)
                    if text == "=1+" { try applyValue(nil) }
                    else { _ = try checkPreview(digits(95), fits: false) }
                }
                try esc()
                print("formula · \(room)pt preview fits \(last) digits, overflow announced in AX")
                return room
            }
            let openWidth = try previewWidths(false)
            try once { try press(11) }
            let closedWidth = try previewWidths(false)
            try once { try press(11) }
            try settle([.key(.home, Mods(command: true)), .key(.pageDown, Mods(shift: true))])
            try column()
            let proposalWidth = try previewWidths(true)
            try column()
            try require(proposalWidth < openWidth && openWidth < closedWidth, "preview allocation")
            try click(16, 1)
            try paste(Array(repeating: "1\t2\t3\t4\t5\t6\t7\t8", count: 16).joined(separator: "\n"))
            try once { try key("F") }
            try require(try shown("Clear a destination and leave it outside the selection.") &&
                        node(16, 1).value == "1" && node(16, 128).value == "8" &&
                        frame.ax.filter { $0.control?.claim == 16 && $0.selected }.count == 128, "full refusal")
            // An unchanged invalid source can be inspected without making
            // navigation an implicit edit. A divergent draft needs confirmation.
            for saved in ["=SUM(", "=A17"] {
                try click(16, 3)
                try paste(saved)
                try tap(node(25, frame.textInput!.control.key))
                try draft(saved)
                try tap(node(16, 9))
                try require(try node(16, 9).selected, "unchanged error held selection")
            }
            let firstSheet = try node(16, 3).value
            try once { try press(24) }
            try click(16, 3)
            try input("=SUM(")
            try once { try key("N") }
            try draft("=SUM(")
            try once { try press(24) }
            try draft("=SUM(")
            guard let plus = frame.ax.first(where: { $0.control?.claim == 24 }),
                  let tab = frame.ax.first(where: { $0.control?.claim == 35 && $0.label == "Sheet 1" })
            else { throw SaveCheck.Failure("no navigation controls") }
            try tap(plus)
            try draft("=SUM(")
            try tap(tab)
            try draft("=SUM(")
            try once { try menu("^33#1") }
            try draft("=SUM(")
            try tap(finishButton("Apply formula"))
            try require(try node(16, 3).value == "#PARSE!", "explicit Apply of an error")
            try tap(tab)
            try require(try node(16, 3).value == firstSheet && firstSheet == "#REF!", "wrong sheet after Apply")
            try click(16, 3)
            let large = "=" + String(repeating: "1", count: 1019) + "+"
            try input(large)
            try tap(node(16, 1))
            try draft(large + "A1")
            let prev = frame.textInput
            let b2 = try center(node(16, 10))
            mouse(.leftMouseDown, try center(node(16, 1)))
            mouse(.leftMouseDragged, b2)
            mouse(.leftMouseUp, b2)
            try settle()
            try require(frame.textInput == prev && shown("Use one line · 128 label or 1,024 source bytes."),
                        "overlong repick moved caret")
            try tap(node(16, 9))
            try draft(large + "A2")
            try esc()
            try require(try node(16, 3).value == firstSheet, "repick committed before confirmation")
            print("formula · unchanged errors, malformed sheet navigation, explicit Apply and retry of refused pick")
            try require(!window.isVisible && !window.isKeyWindow, "formula replay showed window")
            return
        }
        func blank() throws {
            try SaveCheck.neutral(frame)
            try require(frame.ax.filter { $0.control?.claim == 16 }.allSatisfy { $0.value.isEmpty } &&
                        !shown("Sum") && shown("A") && shown("H") && shown("16") &&
                        frame.ax.filter(\.selected).map(\.label) == ["A1"], "empty worksheet")
        }
        try blank()
        try capture(window, frame, "opening")
        try resize(minimum)
        try blank()
        func checkGuidance(_ text: String) throws {
            guard let label = frame.ax.first(where: { $0.label == text }),
                  let font = frame.draws.compactMap({ draw -> Font? in
                      if case let .text(_, font, _, string) = draw, text == string { return font }
                      return nil
                  }).first else { throw SaveCheck.Failure("missing guidance \(text)") }
            let width = TextSystem.shared.shape(font, text).offsets.last ?? 0
            try require(width > 0 && label.rect.w + 1 >= width &&
                        label.rect.x + width <= frame.size.w - 16 && label.rect.y >= frame.size.h - 36 &&
                        !shown("Save your edits"), "clipped footer guidance \(text)")
        }
        try require(!shown("Save to disk") && shown("Not saved"), "redundant new file guidance")
        try capture(window, frame, "blank-minimum")
        try resize(size)
        func clearEnabled(_ enabled: Bool) throws {
            edit.update()
            guard let clear = edit.item(withTitle: "Clear Contents") else { throw SaveCheck.Failure("Clear Contents") }
            try require(clear.keyEquivalent.isEmpty && clear.isEnabled == enabled, "Clear Contents validation")
        }
        try clearEnabled(false)
        let nr = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("５", selectedRange: NSRange(location: 1, length: 0), replacementRange: nr)
        try settle()
        let mark = frame.textInput?.marked
        let box = try node(12).rect
        let at = Point(x: box.x + box.w / 2, y: box.y + box.h / 2)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: kind, location: view.convert(NSPoint(x: CGFloat(at.x), y: CGFloat(at.y)), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            if kind == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            try settle()
            try require(mark != nil && frame.textInput?.marked?.start == mark?.start &&
                        frame.textInput?.marked?.end == mark?.end && view.hasMarkedText(), "composition lost at \(kind)")
        }
        view.insertText("6", replacementRange: nr)
        try settle()
        try require(!view.hasMarkedText() && frame.textInput?.text == "6", "commit composition")
        try click(12)
        try settle([.key(.tab, Mods(shift: true))])
        for on in [false, true] {
            type(" ", code: 49)
            try settle()
            try require(try node(12).focused && node(12).checked == on && node(25).value == "6", "checkbox Space")
        }
        // Return from Gridlines to the same draft and append.
        try settle([.key(.tab, Mods()), .key(.right, Mods())])
        let point = Point(x: 895, y: 420)
        try settle([.pointerDown(point, .primary, clicks: 1, Mods()), .pointerUp(point, .primary, Mods())])
        type("7", code: 26)
        try settle()
        try require(frame.textInput?.text == "67", "typing after inspector background")
        try settle([.key(.escape, Mods())])
        try blank()
        try settle([.pointerDown(point, .primary, clicks: 1, Mods()), .pointerUp(point, .primary, Mods())])
        try paste("127\t-38\t0\t253\n42\t128\t572\t61\n126807\t592\t-196\t97")
        try SaveCheck.neutral(frame)
        try require(shown("Count") && shown("12") && shown("Sum") && shown("128445") && shown("126807") &&
                    shown("Pasted A1:D3") && shown("Unsaved changes"), "arbitrary paste")
        try capture(window, frame, "numbers")
        try resize(minimum)
        try require(!shown("######") && shown("126807"), "six-digit values hidden")
        try checkGuidance("Unsaved changes")
        try capture(window, frame, "numbers-minimum")
        // A real negative six-digit value and a nine-digit sum fit without
        // clipping the sign or substituting an overflow marker in the inspector.
        try paste("-987654\t123456789\n-333333\t0")
        try require(shown("-987654") && shown("122135802") && shown("123456789") &&
                    shown("Sum") && !shown("Sum  122135802") && node(16, 2).value == "123456789", "numeric detail hidden")
        let details = Set(["-987654", "122135802", "123456789"])
        var checked = Set<String>()
        for draw in frame.draws {
            if case let .text(p, font, _, text) = draw, font.size != 15, details.contains(text) {
                // Grid and inspector can now both fit the same value, in different
                // fonts. Compare each run with the AX box at its own baseline.
                let width = TextSystem.shared.shape(font, text).width
                let visible = frame.ax.filter { n in
                    let r = n.rect
                    return ((n.role == .text && n.label == text) || (n.control?.claim == 16 && n.value == text)) &&
                        r.x <= p.x && p.x < r.x + r.w && r.y <= p.y && p.y < r.y + r.h
                }
                try require(!visible.isEmpty && visible.allSatisfy { p.x + width <= $0.rect.x + $0.rect.w + 1 },
                            "clipped \(text) at \(p), \(width) vs \(visible.map(\.rect))")
                if font.size == 12 { checked.insert(text) }
            }
        }
        try require(checked == details, "missing inspector details \(checked)")
        try checkGuidance("Unsaved changes")
        try once { try key("z") }
        try resize(size)
        let filled = frame.ax.filter { $0.control?.claim == 16 }
        try clearEnabled(true)
        try once { try menu("^30") }
        let empty = frame.ax.filter { $0.control?.claim == 16 }
        try require(empty.allSatisfy { $0.value.isEmpty } && empty.map(\.selected) == filled.map(\.selected) &&
                    shown("Count") && shown("Sum") && frame.ax.filter { $0.label == "0" }.count == 2, "clear selected range")
        try clearEnabled(false)
        try SaveCheck.neutral(frame)
        try capture(window, frame, "cleared")
        try once { try key("z") }
        try require(frame.ax.filter { $0.control?.claim == 16 } == filled, "undo clear")
        try once { try key("Z") }
        try clearEnabled(false)
        try click(16, 1)
        try blank()
        // Both committed directions are available. Moving the insertion
        // point is not a change to the value.
        try paste("511")
        try paste("512")
        try once { try key("z") }
        func clickBar() throws {
            guard let field = frame.textInput?.control, field.claim == 25 else {
                throw SaveCheck.Failure("missing entry bar")
            }
            let rect = try node(25, field.key).rect
            let local = NSPoint(x: CGFloat(rect.x + rect.w / 2), y: CGFloat(rect.y + rect.h / 2))
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: view.convert(local, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                if kind == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
            try settle()
        }
        try clickBar()
        try require(frame.textInput?.text == "511" && frame.textInput?.selection.start == 3, "caret after click")
        try enabled(31, "Undo", true)
        try enabled(32, "Redo", true)
        try enabled(59, "Save", true)
        try clearEnabled(true)
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        try settle()
        try require(frame.textInput?.selection.end == 2 && node(16, 1).selected, "caret arrow left field")
        try once { try key("z") }
        try blank()
        try once { try key("Z") }
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        try settle()
        try require(try node(16, 1).selected && node(16, 1).value == "511", "shift-left at grid edge")
        try enabled(31, "Undo", true)
        try enabled(32, "Redo", true)
        try enabled(59, "Save", true)
        try clearEnabled(true)
        try clickBar()
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        try settle()
        try require(frame.textInput?.selection.start == 2 && frame.textInput?.selection.end == 3 &&
                    node(16, 1).value == "511", "shift-left changed cell")
        try enabled(32, "Redo", true)
        try once { try key("Z") }
        try require(try node(16, 1).value == "512", "redo after text selection")
        try clickBar()
        type("\r", code: 36)
        try settle()
        try once { try press(31) }
        try require(try node(16, 1).value == "511", "unchanged Return created undo step")
        try clickBar()
        type("8", code: 28)
        try singleKey("Z")
        try settle()
        try require(frame.textInput?.text == "5118" && node(16, 1).value == "511", "rapid Redo erased bar draft")
        try singleKey("z")
        try singleKey("Z")
        try settle()
        try require(frame.textInput?.text == "5118", "rapid bar Undo and Redo")
        type("\u{1b}", code: 53)
        try settle()
        try clickBar()
        try once { try menu("^30") }
        try blank()
        print("toolbar · click then Undo, Shift-Left then Redo, arrows, unchanged Return and Clear")
        try paste(SaveCheck.fixture())
        try click(16, 18)
        try require(value() == "328", "fixture did not enter the sheet")
        print("toolbar · marked down/up, keyboard Gridlines, background input, arbitrary paste, Clear Contents and Undo")
        try settle([.insertText("360"), .key(.enter, Mods())])
        try click(16, 44)
        board.clearContents()
        try require(board.setString("145\t69\r\n188\t78\r\n", forType: .string) &&
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: view, from: nil), "private Paste")
        try settle([.pointerExit])
        try checkRange(true)
        let narrow = try node(16, 44).rect.w
        try capture(window, frame, "range")
        try probe(lines: true, scale: 2)
        try settle([.scale(percent: 100)])
        try probe(lines: true, scale: 1)
        try settle([.scale(percent: 200)])
        try once { try press(11) }
        try enabled(11, "Show Inspector", true)
        try checkRange(false)
        try require(try node(16, 44).rect.w > narrow, "inspector space not returned to sheet")
        try capture(window, frame, "closed")
        try once { try key("i") }
        try checkRange(true)
        let active = frame
        try settle([.windowFocus(false)])
        try require(active.draws != frame.draws && active.textInput == frame.textInput &&
                    active.ax == frame.ax, "inactive focus changed logical selection")
        try capture(window, frame, "inactive")
        try settle([.windowFocus(true)])
        try require(active.draws == frame.draws, "active appearance did not return")
        let on = try node(12)
        try click(12)
        try checkRange(true)
        try require(try node(12).checked == false && on.checked == true, "checkbox did not toggle")
        try settle([.pointerExit])
        try capture(window, frame, "no-lines")
        try probe(lines: false, scale: 2)
        try once { try menu("^11") }
        try checkRange(false)
        try once { _ = try button(11).accessibilityPerformPress() }
        try require(try node(12).checked == false, "lost display setting")
        try click(12)
        try settle([.pointerExit])
        for mode in [NSToolbar.DisplayMode.labelOnly, .iconAndLabel, .iconOnly] {
            try cycle(mode, minimumSize: false)
            try cycle(mode, minimumSize: true)
        }
        try checkRange(true)
        try capture(window, frame, "minimum")
        try once { try press(11) }
        try checkRange(false)
        try capture(window, frame, "minimum-closed")
        try once { try key("i") }
        try resize(Size(w: 1440, h: 920))
        try checkRange(true)
        try capture(window, frame, "wide")
        try resize(size)
        try once { try press(31) }
        try require(try node(16, 44).value == "93" && value() == "360" && shown("Undone · D6"), "range undo")
        try once { try press(31) }
        try require(value() == "328" && shown("Undone · B3"), "edit undo")
        print("toolbar · private Paste, AX selection, inspector via toolbar/⌥⌘I/View/AX, gridlines and undo")
        try settle([.paste("511")])
        try require(!undo.refusesFirstResponder, "toolbar refuses keyboard focus")
        print("toolbar · full keyboard access", NSApp.isFullKeyboardAccessEnabled,
              "Undo accepts focus", undo.acceptsFirstResponder, "key view", undo.canBecomeKeyView)
        try capture(window, frame, "edited")
        try once { try press(31) }
        try require(value() == "328", "toolbar undo")
        // Sheet redo exists. A fresh draft has no field redo to offer.
        try settle([.insertText("42")])
        try enabled(32, "Redo", false)
        try key("Z", enabled: false)
        try settle([.menuSelect(place: 9, .init(claim: 32)), .redo])
        try require(value() == "328" && frame.textInput?.text == "42", "sheet redo discarded live draft")
        try settle([.key(.escape, Mods())])
        try enabled(32, "Redo", true)
        try once { try menu("^32") }
        try require(value() == "511", "menu redo")
        try once { try key("z") }
        try require(value() == "328", "key undo")
        try once { try key("Z") }
        try require(value() == "511", "key redo")

        // Draft Undo and Redo use the same slots as worksheet history.
        guard let heldOverflow = try item(31).menuFormRepresentation,
              let (history, undoIndex) = surfaces.bar?.find("^31") else {
            throw SaveCheck.Failure("sheet commands")
        }
        let heldUndo = history.items[undoIndex]
        try settle([.insertText("67")])
        try clearEnabled(false)
        let draft = frame.textInput
        func element(_ id: String) throws -> NSAccessibilityElement {
            try GridCheck.element(view, id)
        }
        let heldCheck = try element("^12"), heldCell = try element("^16#23")
        try require(heldCheck.accessibilityPerformPress(), "idle checkbox AX press")
        try settle()
        try singleKey("i")
        let hide = engine.lastSeq
        let checkSent = heldCheck.accessibilityPerformPress()
        let cellSent = heldCell.accessibilityPerformPress()
        try settle()
        try require(!checkSent && !cellSent && engine.lastSeq == hide &&
                    !heldCheck.accessibilityPerformPress() && frame.textInput?.text == "67" &&
                    frame.ax.filter(\.selected).map(\.label) == ["B3"],
                    "stale AX press over draft, selected \(frame.ax.filter(\.selected).map(\.label))")
        print("toolbar · stale checkbox and cell AX presses rejected while closing inspector")
        try require(try frame.textInput?.text == "67" && !shown("Info") && node(25, 34).label == "B3", "lost draft")
        try once { try menu("^11") }
        try require(try node(12).checked == false, "draft reset gridlines")
        try require(try element("^12").accessibilityPerformPress(), "fresh AX retry")
        try settle()
        try require(frame.textInput == draft && window.firstResponder === view, "draft focus or selection")
        window.setContentSize(NSSize(width: 1000, height: 728))
        let resizing = engine.lastSeq
        try require(!heldCell.accessibilityPerformPress() && engine.lastSeq == resizing, "AX press during resize")
        try settle()
        try require(frame.textInput?.text == "67" && value() == "511", "resize changed draft")
        try resize(size)
        try capture(window, frame, "draft")
        try require(try button(31) === undo && undo.accessibilityIdentifier() == "^38", "draft slot")
        try settle([.menuSelect(place: 9, .init(claim: 10)), .menuSelect(place: 9, .init(claim: 10, key: 1))])
        try require(frame.effects.isEmpty && frame.textInput?.text == "67" && value() == "511", "retired history")
        try enabled(59, "Save", false)
        for stale in [heldOverflow, heldUndo] {
            try once { surfaces.bar?.choose(stale) }
            try require(frame.textInput?.text == "67" && value() == "511", "held item retargeted")
        }
        try once { try press(31) }
        try require(frame.textInput?.text == "511" && value() == "511", "draft undo")
        try once { try key("Z") }
        try require(frame.textInput?.text == "67" && value() == "511", "draft redo")
        try once { try menu("^38") }
        try require(value() == "511" && frame.textInput?.text == "511", "menu targeted wrong history")
        try once { try menu("^38#1") }
        try require(value() == "511" && frame.textInput?.text == "67", "draft menu redo")
        try settle([.key(.escape, Mods())])
        try require(undo.accessibilityIdentifier() == "^31", "sheet history restored")
        print("toolbar · click, Edit and ⌘Z/⇧⌘Z dispatched once, draft took priority")

        try clickBar()
        try enabled(59, "Save", true)
        // Deliver ⌘S, then press the still-enabled native button before applying
        // its resulting frame. The runtime must reject this stale menuSelect.
        let seq = engine.lastSeq
        try key("s")
        guard let pending = engine.wait(through: seq + 1)?.frame else { throw SaveCheck.Failure("⌘S") }
        frame = pending
        guard case .write(let snapshot) = try request(1) else {
            throw SaveCheck.Failure("expected write")
        }
        try require(engine.lastSeq == seq + 1 && surfaces.bar?.lastSeq == seq + 1 && shown("Saving…"),
                    "one ⌘S")
        try once { try press(59) }
        try require(frame.ax == pending.ax && frame.effects.isEmpty && shown("Saving…"), "stale Save")
        try enabled(59, "Save", false)
        try enabled(61, "Reopen", false)
        let blocked = engine.lastSeq
        save.performClick(nil)
        try key("s", enabled: false)
        try key("r", enabled: false)
        try require(engine.lastSeq == blocked, "disabled shortcut fell through")
        try capture(window, frame, "saving")
        try once { try press(31) }
        try require(value() == "328" && shown("Saving…"), "pending undo")
        try settle([.reply(id: 1, .done)])
        try require(value() == "328" && shown("Unsaved changes"), "late write")
        try once { try press(32) }
        try once { try menu("^59") }
        try require(try request(2) == .write(snapshot), "File Save")
        try settle([.reply(id: 2, .failed(.denied, "held"))])
        try enabled(59, "Retry", true)
        try require(try button(59) === save, "rebuilt Save")
        try capture(window, frame, "retry")
        try once { try press(59) }
        try require(try request(3) == .write(snapshot), "toolbar Retry")
        try settle([.reply(id: 3, .done)])
        try enabled(59, "Save", false)
        try enabled(61, "Reopen", true)
        try capture(window, frame, "saved")
        print("toolbar · ⌘S, stale and disabled Save, held Undo, File Save and toolbar Retry")

        try once { try key("r") }
        try require(try request(4) == .read, "⌘R")
        try settle([.paste("79"), .reply(id: 4, .bytes([1, 0]))])
        try enabled(61, "Recheck", true)
        try capture(window, frame, "recheck")
        try once { try press(61) }
        try require(try request(5) == .recheck, "toolbar Recheck")
        try settle([.reply(id: 5, .bytes(snapshot))])
        try require(value() == "79", "recheck replaced live edits")
        try enabled(59, "Save", true)
        try once { try press(59) }
        guard case .write(let latest) = try request(6) else {
            throw SaveCheck.Failure("toolbar Save")
        }
        try require(latest != snapshot, "missing new revision")
        try clickBar()
        let pendingCaret = frame.textInput
        try settle([.reply(id: 6, .done)])
        try require(pendingCaret == frame.textInput && shown("Saved"), "pending acknowledgement lost caret")
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        try settle()
        try require(shown("Saved") && !shown("Document"), "selection dirtied a saved file")
        try enabled(59, "Save", false)
        try enabled(61, "Reopen", true)
        try once { try menu("^61") }
        try require(try request(7) == .read, "File Reopen")
        try settle([.reply(id: 7, .bytes(snapshot))])
        try require(value() == "511" && shown("Saved"), "File Reopen did not replace cells")
        try settle([.key(.right, Mods())])
        try require(try node(16, 19).selected, "reopen left arrows in field")
        try click(16, 18)
        print("toolbar · ⌘R, toolbar Recheck, toolbar Save and File Reopen")

        let defaults = toolbar.itemIdentifiers
        toolbar.removeItem(at: 1)
        try settle([.paste("42")])
        try require(toolbar.itemIdentifiers == defaults.filter { $0.rawValue != "^32" }, "restored removed item")
        toolbar.insertItem(withItemIdentifier: .init("^32"), at: 0)
        try settle()
        let customized = toolbar.itemIdentifiers
        try require(customized.first?.rawValue == "^32", "lost customized order")
        // Disappear for a frame, then reapply the linked app's actual menu.
        surfaces.apply(Frame(surfaces: frame.surfaces.filter { $0.kind != .menuBar }))
        try require(surfaces.bar == nil && main.items[1].submenu === edit &&
                    edit.items.first?.keyEquivalent == "z" && edit.items.first?.action?.description == "undo:",
                    "stale File or Edit")
        try require(edit.items.contains(late) && edit.items[0].keyEquivalentModifierMask == .command &&
                    edit.items[1].keyEquivalent == "z" && edit.items[1].keyEquivalentModifierMask == [.command, .shift],
                    "removed extra item or failed to restore stock modifiers")
        try require(try item(31).isHidden && !undo.isEnabled, "stale toolbar")
        try settle()
        try require(toolbar.itemIdentifiers == customized && !undo.isHidden && undo.isEnabled,
                    "lost customization on reattach")
        try once { try press(31) }
        try require(value() == "511", "restored toolbar Undo")
        try once { try press(32) }
        try require(value() == "42", "customized Redo")
        toolbar.itemIdentifiers = defaults
        try settle()
        try require(toolbar.isVisible && toolbar.itemIdentifiers == defaults, "restore toolbar")
        try require(frame.ax.allSatisfy { !["Undo", "Redo", "Save", "Reopen", "Bakery sales"].contains($0.label) } &&
                    toolbar.itemIdentifiers.contains(.init("^11")), "duplicated commands or missing inspector")
        toolbar.displayMode = .labelOnly
        try settle()
        func labelButton(_ node: NSView) -> NSView? {
            if node.accessibilityRole() == .button && node.accessibilityLabel() == "Undo" { return node }
            for child in node.subviews {
                if let hit = labelButton(child) { return hit }
            }
            return nil
        }
        try capture(window, frame, "labels")
        guard let root = view.superview, let label = labelButton(root), label.isAccessibilityEnabled() else {
            throw SaveCheck.Failure("no accessible label-only Undo")
        }
        // The viewer can answer false even when it sent the action. Check
        // the actual event count and resulting value instead.
        try once { _ = label.accessibilityPerformPress() }
        try require(value() == "511", "label-only undo")
        try once { try key("Z") }
        toolbar.displayMode = .iconAndLabel
        window.delegate = nil
        window.contentMinSize = .zero
        // Deliberately omit the live minimum-size delegate to force overflow.
        window.setContentSize(NSSize(width: 230, height: CGFloat(size.h)))
        try settle()
        let clippedUndo = try item(31)
        guard !clippedUndo.isVisible, !clippedUndo.isHidden, let overflow = clippedUndo.menuFormRepresentation,
              overflow.isEnabled && overflow.title == "Undo" else { throw SaveCheck.Failure("overflow") }
        let clipped = NSMenu()
        clipped.addItem(overflow)
        try once { clipped.performActionForItem(at: 0) }
        clipped.removeAllItems()
        window.setContentSize(NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
        try settle()
        try require(value() == "511" && clippedUndo.isVisible, "overflow undo and resize")
        try require(view.shadowDivergences.isEmpty, "text input diverged")
        print("toolbar · customized, hidden, restored, label-only AX press and overflow Undo")
        try require(edit.items.contains(late) && edit.items.filter { $0.title == "Undo" || $0.title == "Redo" }.count == 2,
                    "duplicate or lost items after reattachment")
        print("toolbar · installed Edit replaced and restored stock commands and kept late items")

        // Do not apply frames between paired inputs. The first can be in
        // Lean's queue or already processed when the shortcut arrives.
        try settle([.paste("510"), .paste("511")])
        type("9", code: 25)
        try singleKey("z")
        try singleKey("z")
        try settle()
        try require(value() == "510" && frame.textInput?.text == "510", "draft then committed Undo")
        try once { try key("Z") }
        try require(value() == "511", "redo after mixed Undo")
        type("6", code: 22)
        try singleKey("z")
        try settle()
        try require(value() == "511" && frame.textInput?.text == "511", "fast draft Undo")
        try settle([.key(.escape, Mods())])
        try singleKey("z")
        try singleKey("Z")
        try settle()
        try require(value() == "511", "fast Redo")
        type("6", code: 22)
        let staleSeq = engine.lastSeq
        try menu("^31")
        try press(31)
        _ = undo.accessibilityPerformPress()
        try require(engine.lastSeq == staleSeq + 3, "missing stale menu, button or AX press")
        try settle()
        try require(value() == "511" && frame.textInput?.text == "6", "stale sheet Undo changed the draft")
        try enabled(59, "Save", false)
        type("\r", code: 36)
        try singleKey("s")
        try settle()
        // Return's only optional effect is focus on this same editor.
        // Save lives in the ordered typed outbox, never in ordinary effects.
        guard frame.textInput?.control.claim == 25, frame.effects.count <= 1,
              case let .write(fresh) = try request(8) else {
            throw SaveCheck.Failure("fast Save")
        }
        try require(value() == "6" && shown("Saving…"), "fast Save missed the commit")
        try settle([.reply(id: 8, .done)])
        try once { try menu("^61") }
        try require(try request(9) == .read, "extra write after Return")
        try settle([.reply(id: 9, .bytes(fresh))])
        try require(value() == "6", "fast Save wrote stale bytes")
        try require(view.shadowDivergences.isEmpty, "rapid input diverged")
        print("toolbar · no-gap typing/Undo, Undo/Redo, Return/Save and stale menu, toolbar and AX presses")
        try require(try element("^16#23").accessibilityPerformPress(), "fresh cell AX retry")
        try settle()
        try require(frame.ax.filter(\.selected).map(\.label) == ["G3"], "fresh AX press missed cell")
        // Use the installed menus, toolbar and actual window geometry. The private
        // World holds requests until the corresponding replies below.
        func workbook() throws {
            func tab(_ name: String) throws -> UInt32 {
                guard let key = frame.ax.first(where: { $0.control?.claim == 35 && $0.label == name })?.control?.key
                else { throw SaveCheck.Failure("missing sheet \(name)") }
                return key
            }
            func selectFormat(_ name: String) throws {
                guard let key = frame.ax.first(where: { $0.control?.claim == 50 && $0.label == name })?.control?.key
                else { throw SaveCheck.Failure("missing format \(name)") }
                try click(50, key)
            }
            func checkActive(_ name: String) throws {
                try require(try node(35, tab(name)).checked == true, "inactive tab \(name)")
            }
            try once { try press(24) }
            try checkActive("Sheet 2")
            try once { try menu("^33") }
            try settle([.insertText("\u{17B4}"), .key(.enter, Mods())])
            try require(shown("Enter a visible name without direction controls.") && shown("Sheet 2"),
                        "invisible name accepted")
            try settle([.selectAll, .insertText("Materials"), .key(.enter, Mods())])
            try checkActive("Materials")
            try paste("Item\tUnits\tRate\tAmount\nPaper\t3\t12.50\t=B2*C2\nInk\t2\t8.75\t=B3*C3\nBinding\t4\t1.20\t=B4*C4\nTotal\t\t\t=SUM(D2:D4)\n")
            try require(try node(16, 36).value == "59.8", "initial formula total")
            try click(16, 11)
            try settle([.key(.right, Mods(shift: true)), .key(.down, Mods(shift: true)),
                        .key(.down, Mods(shift: true)), .key(.down, Mods(shift: true)), .pointerExit])
            try capture(window, frame, "workbook-general")
            try selectFormat("Currency")
            try require(try node(16, 11).value == "$12.50" && node(16, 36).value == "$59.80",
                        "format missing from cells")
            try once { try press(31) }
            try require(try node(16, 36).value == "59.8", "Undo format")
            try once { try press(32) }
            try click(16, 11)
            try require(frame.textInput?.text == "12.50", "source replaced with currency")
            try settle([.insertText("12.500"), .key(.enter, Mods())])
            try once { try press(31) }
            try require(frame.textInput?.text == "12.50", "spelling Undo")
            try once { try press(32) }
            try click(16, 11)
            try require(frame.textInput?.text == "12.500", "spelling Redo")
            try settle([.insertText("10"), .key(.enter, Mods())])
            try require(try node(16, 36).value == "$52.30", "formula dependency")
            try once { try press(31) }
            try click(16, 36)
            try settle([.pointerExit])
            try require(try node(16, 36).value == "$59.80" && frame.textInput?.text == "=SUM(D2:D4)", "Undo formula")
            try capture(window, frame, "workbook-formatted")
            // Press New Sheet before the app has adopted its frame. A queued
            // toolbar press and a retained overflow item must still name Materials.
            guard let overflow = try item(31).menuFormRepresentation,
                  let bar = surfaces.bar else { throw SaveCheck.Failure("missing overflow") }
            try singleKey("N")
            try press(31)
            bar.choose(overflow)
            try settle()
            try checkActive("Sheet 2")
            try once { try menu("^33#2") }
            try checkActive("Sheet 1")
            try once { try key("z") }
            try checkActive("Sheet 2")
            try click(35, tab("Materials"))
            try checkActive("Materials")
            try once { try press(59) }
            guard case .write(let bytes) = try request(10), bytes.first == 4
            else { throw SaveCheck.Failure("missing v4 snapshot") }
            try settle([.reply(id: 8, .done)])
            try require(shown("Saving…"), "stale save completion")
            try settle([.reply(id: 10, .done)])
            try click(35, tab("Sheet 1"))
            try once { try press(61) }
            try require(try request(11) == .read, "Reopen all sheets")
            try settle([.reply(id: 11, .bytes(bytes)), .pointerExit])
            try checkActive("Materials")
            try require(try node(16, 36).value == "$59.80" && frame.textInput?.text == "=SUM(D2:D4)" &&
                        shown("Saved") && shown("Sheet 2"), "persisted format, formula or tabs")
            try capture(window, frame, "workbook-reopened")
            try resize(minimum)
            try capture(window, frame, "workbook-small")
            try Renderer().image(frame, scale: 1).writePNG(to: sheetPackage.appendingPathComponent(
                "build/toolbar-check/workbook-small-1x.png"))
            try settle([.windowFocus(false)])
            try capture(window, frame, "workbook-inactive")
            try settle([.windowFocus(true)])
            try resize(size)
            try click(16, 11)
            try require(frame.textInput?.text == "12.500", "reopen lost exact spelling")
            try once { try menu("^33#1") }
            try checkActive("Sheet 3")
            try require(try node(16, 36).value == "$59.80", "copy lost sheet styles")
            // Hold both kinds of capture through a real Sheet menu action.
            for claim: UInt32 in [43, 16] {
                let r = try node(claim, claim == 43 ? 0 : 1).rect
                let down = Point(x: r.x + r.w / 2, y: r.y + r.h / 2)
                let end = Point(x: down.x + 120, y: down.y + 90)
                try settle([.pointerDown(down, .primary, clicks: 1, Mods()), .pointerMove(end)])
                try once { try menu(claim == 43 ? "^33#1" : "^33#2") }
                try checkActive(claim == 43 ? "Sheet 4" : "Sheet 1")
                let w = try node(16, 1).rect.w
                let selected = frame.ax.filter(\.selected).map(\.label)
                try settle([.pointerMove(end), .pointerUp(end, .primary, Mods())])
                try require(try node(16, 1).rect.w == w && frame.ax.filter(\.selected).map(\.label) == selected,
                            "cross-page drag reached a new sheet")
            }
            for _ in 5...16 { try once { try press(24) } }
            try resize(minimum)
            try checkActive("Sheet 15")
            try capture(window, frame, "workbook-tabs")
            try resize(size)
            for cell in ["Sheet 15", "other"] {
                try paste(cell)
                try once { try menu("^33") }
                try settle([.insertText("X")])
                try singleKey("z")
                try singleKey("z")
                try settle()
                try require(try node(16, 1).value == cell && frame.textInput?.control.claim == 56 &&
                            frame.textInput?.text == "Sheet 15", "rename Undo reached cells")
                try enabled(31, "Undo", false)
                try once { try menu("^38#1") }
                try require(frame.textInput?.text == "X", "rename Redo failed")
                try settle([.key(.escape, Mods())])
            }
            print("toolbar · active sheet, Rename, exact spelling, format, dependency, Undo, stale slots and v4 Reopen")
        }
        toolbar.displayMode = .iconOnly
        try settle()
        try workbook()
        // amounts.sheet was encoded by Sheet.Workbook. Rows 1–4 use regular,
        // bold italic, bold and italic tabular amounts. Read through File → Reopen.
        func money() throws {
            try once { try press(59) }
            guard case .write = try request(12) else { throw SaveCheck.Failure("money Save") }
            try settle([.reply(id: 12, .done)])
            let bytes = try Data(contentsOf: sheetPackage.appendingPathComponent("amounts.sheet"))
            try once { try press(61) }
            try require(try request(13) == .read, "money Reopen")
            try settle([.reply(id: 13, .bytes(Array(bytes))), .pointerExit])
            let amounts = ["$123.45", "$1234.50", "-$0.20", "-$1234.50", "$100000.00"]
            for windowSize in [minimum, size] {
                try resize(windowSize)
                for scale in [1, 2] {
                    try settle([.scale(percent: UInt32(scale * 100))])
                    let image = try Renderer().image(frame, scale: Float(scale))
                    var overflow = 0
                    for row in 0..<4 {
                        for (col, amount) in amounts.enumerated() {
                            let cell = try node(16, UInt32(1 + row * 8 + col))
                            let r = cell.rect
                            let runs: [(Point, Font, String)] = frame.draws.compactMap { draw in
                                guard case let .text(p, font, _, value) = draw,
                                    p.y > r.y, p.y < r.y + r.h, p.x >= r.x, p.x < r.x + r.w else { return nil }
                                return (p, font, value)
                            }
                            guard runs.count == 1, let (point, font, text) = runs.first else {
                                throw SaveCheck.Failure("amount runs at \(cell.label)")
                            }
                            let shaped = TextSystem.shared.shape(font, text)
                            var regular = font, compact = font
                            regular.size = 13
                            compact.size = 12
                            let expected = TextSystem.shared.shape(regular, amount).width
                            let standard = expected <= r.w - 10
                            let fits = standard || TextSystem.shared.shape(compact, amount).width <= r.w - 8
                            let inset: Int32 = standard || !fits ? 5 : 4
                            try require(cell.value == amount && font.tabular && font == (inset == 5 ? regular : compact) &&
                                (font.weight == 700) == (row == 1 || row == 2) && font.italic == (row == 1 || row == 3) &&
                                text == (fits ? amount : "###") && point.x >= r.x + inset &&
                                point.x + shaped.width <= r.x + r.w - inset &&
                                point.y - shaped.ascent >= r.y && point.y + shaped.descent <= r.y + r.h,
                                "wrong amount or bounds \(cell.label) \(text) \(r) \(point) width \(expected)")
                            if col <= 2 || (row == 0 && col == 3) {
                                try require(text == amount, "ordinary amount hidden \(amount)")
                            }
                            if !fits { overflow += 1 }
                            // Verify the on-screen ink itself is within the cell.
                            let xs = (Int(r.x + 2) * scale)..<(Int(r.x + r.w - 2) * scale)
                            let ys = (Int(r.y + 2) * scale)..<(Int(r.y + r.h - 2) * scale)
                            let ink = xs.filter { x in ys.contains { y in image.pixel(x, y).r < 120 } }
                            try require(!ink.isEmpty && ink.first != xs.lowerBound && ink.last != xs.upperBound - 1,
                                        "missing or clipped ink at \(cell.label)")
                        }
                    }
                    try require((windowSize != minimum || overflow > 0) && frame.textInput?.text == "123.45",
                                "amount overflow or source")
                    let name = "amounts-\(windowSize.w)-\(scale)x"
                    if scale == 2 { try capture(window, frame, name) }
                    else {
                        try image.writePNG(to: sheetPackage.appendingPathComponent("build/toolbar-check/\(name).png"))
                    }
                    print("toolbar · \(name) verified 20 formatted runs, \(overflow) true overflows")
                }
            }
            try click(16, 5)
            try require(frame.textInput?.text == "100000.00", "overflow lost source")
            try click(16, 41)
            try require(shown("Type") && shown("Text") && frame.textInput?.text == "1,000", "text not distinguished")
            try capture(window, frame, "text-type")
            try settle([.key(.finish, Mods(shift: true))])
            try require(shown("Numbers") && shown("Text") && shown("Errors") && shown("Numeric sum") &&
                        shown("0.5"), "mixed summary")
            try resize(minimum)
            try capture(window, frame, "mixed-summary")
            try resize(size)
        }
        try money()

        func widening() throws {
            try click(16, 1)
            try paste("-12345.67")
            let grip = try node(43).rect
            let p = Point(x: grip.x + grip.w / 2, y: grip.y + grip.h / 2)
            let initial = try node(16, 1).rect.w
            let amount = "-$12345.67"
            let advance = TextSystem.shared.shape(Font(size: 13, tabular: true), amount).width
            let tight = TextSystem.shared.shape(Font(size: 12, tabular: true), amount).width
            var readable = false
            var narrow = false
            try settle([.pointerDown(p, .primary, clicks: 1, Mods())])
            for width in Int32(74)...102 {
                try settle([.pointerMove(Point(x: p.x + width - initial, y: p.y))])
                let cell = try node(16, 1)
                let r = cell.rect
                let runs: [(Point, Font, String)] = frame.draws.compactMap { draw in
                    guard case let .text(pt, font, _, str) = draw,
                          pt.x >= r.x, pt.x < r.x + r.w, pt.y > r.y, pt.y < r.y + r.h else { return nil }
                    return (pt, font, str)
                }
                guard runs.count == 1, let (pt, font, str) = runs.first else {
                    throw SaveCheck.Failure("missing amount during width sweep")
                }
                let fits = width - 10 >= advance || width - 8 >= tight
                let inset: Int32 = font.size == 12 ? 4 : font.size == 13 ? 5 : 7
                let right = pt.x + TextSystem.shared.shape(font, str).width
                try require(r.w == width && cell.value == amount && frame.textInput?.text == "-12345.67" &&
                            str == (fits ? amount : "###") && pt.x >= r.x + inset && right <= r.x + width - inset &&
                            (!readable || fits), "widening to \(width) hid or clipped \(str)")
                if !fits { narrow = true }
                readable = fits
            }
            try settle([.pointerUp(Point(x: p.x + 102 - initial, y: p.y), .primary, Mods())])
            try require(narrow && readable, "width sweep needs both overflow and a full amount")
            print("toolbar · 74–102 pt sweep, compact advance \(advance), no disappearing amounts")
        }
        try widening()

        func mixedPanel() throws {
            try once { try press(24) }
            let rows = ["123456789012\t-1\t0\t=H16\t=H16\t\t\t",
                        "1,000\t50%\t$12.50\tPaper\t\t\t\t",
                        "=1/0\t=Z1\t=1+\t\t\t\t\t"] +
                       Array(repeating: String(repeating: "\t", count: 7), count: 13)
            try paste(rows.joined(separator: "\n") + "\n")
            try once { try press(59) }
            guard case .write(let mixedFile) = try request(14) else {
                throw SaveCheck.Failure("mixed Save")
            }
            try settle([.reply(id: 14, .failed(.denied, "held")), .pointerExit])
            try resize(minimum)
            try enabled(59, "Retry", true)
            try once { try press(11) }
            for text in ["Save failed · Retry", "Unsaved changes", "Blank results  2", "Errors  3",
                         "Numeric sum  123456789011"] {
                try require(frame.draws.contains { draw in
                    guard case let .text(p, font, _, str) = draw, text == str else { return false }
                    let ink = TextSystem.shared.shape(font, text)
                    return p.y - ink.ascent >= 580 - 36 && p.y + ink.descent <= 580 && p.x + ink.width <= 864 - 16
                }, "missing denied-save footer \(text)")
            }
            try capture(window, frame, "mixed-denied")
            try once { try press(11) }
            try once { try press(59) }
            try require(try request(15) == .write(mixedFile), "mixed Retry")
            try settle([.reply(id: 15, .done), .pointerExit])
            for h: Int32 in [580, 639, 640, 728] {
                try resize(Size(w: 864, h: h))
                let required = ["Count", "Text", "Numbers", "Errors", "Blank results", "Numeric sum",
                                "123456789011"]
                try require(shown("Saved") && !shown("Document") && required.allSatisfy(shown) &&
                            frame.draws.contains { draw in
                                guard case let .text(p, font, _, text) = draw, text == "Saved" else { return false }
                                let ink = TextSystem.shared.shape(font, text)
                                return p.y - ink.ascent >= h - 36 && p.y + ink.descent <= h
                            }, "missing mixed selection details at \(h)")
                for text in required {
                    let inside = frame.draws.contains { draw in
                        guard case let .text(p, font, _, str) = draw, str == text, p.x > 650 else { return false }
                        let ink = TextSystem.shared.shape(font, text)
                        return p.y - ink.ascent >= 36 && p.y + ink.descent <= h - 37 - 8 && p.x + ink.width <= 864 - 16
                    }
                    try require(inside, "clipped inspector detail \(text) at \(h)")
                }
                if h == 580 || h == 640 { try capture(window, frame, "mixed-\(h)") }
                if h == 580 {
                    try once { try press(11) }
                    try require(shown("Numeric sum  123456789011"), "collapsed numeric summary")
                    try capture(window, frame, "mixed-closed")
                    try once { try press(11) }
                }
            }
            try resize(size)
            print("toolbar · mixed selection and document guidance inside 580, 639, 640 and 728 pt")
        }
        try mixedPanel()
        let attached = try element("^16#23")
        window.contentView = nil
        let detachedSeq = engine.lastSeq
        try require(!attached.accessibilityPerformPress() && engine.lastSeq == detachedSeq, "detached AX press")
        try require(!window.isVisible && !window.isKeyWindow, "window shown by test")
    }

    /// The never-shown window cache includes titlebar controls but omits
    /// CAMetalLayer. Save the two sources alongside the same-frame composite.
    static var captureDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["WORKSHEET_CAPTURES"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return sheetPackage.appendingPathComponent("build/toolbar-check")
    }

    static func capture(_ window: NSWindow, _ frame: Frame, _ name: String) throws {
        guard let root = window.contentView?.superview else { throw SaveCheck.Failure("missing frame view") }
        let out = captureDirectory
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func save(_ bitmap: NSBitmapImageRep, _ suffix: String) throws {
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw SaveCheck.Failure("encoding \(suffix)")
            }
            try data.write(to: out.appendingPathComponent("\(name)-\(suffix).png"))
        }
        let image = try Renderer().image(frame, scale: Float(window.backingScaleFactor))
        try image.writePNG(to: out.appendingPathComponent("\(name)-content.png"))
        root.layoutSubtreeIfNeeded()
        guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
            throw SaveCheck.Failure("missing window bitmap")
        }
        root.cacheDisplay(in: root.bounds, to: bitmap)
        guard let cached = bitmap.cgImage, cached.width == image.width, cached.height > image.height,
              let strip = cached.cropping(to: CGRect(x: 0, y: 0, width: cached.width, height: cached.height - image.height)),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw SaveCheck.Failure("titlebar") }
        try save(NSBitmapImageRep(cgImage: strip), "titlebar")
        context.cgContext.draw(image.cgImage(), in: window.contentLayoutRect)
        try save(bitmap, "combined")
        if name.hasPrefix("document-recovery-") || ProcessInfo.processInfo.environment["WORKSHEET_CAPTURES"] != nil {
            let scale: CGFloat = window.backingScaleFactor == 2 ? 1 : 2
            guard let other = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(root.bounds.width * scale), pixelsHigh: Int(root.bounds.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw SaveCheck.Failure("second scale")
            }
            other.size = root.bounds.size
            root.cacheDisplay(in: root.bounds, to: other)
            guard let graphics = NSGraphicsContext(bitmapImageRep: other) else {
                throw SaveCheck.Failure("second scale context")
            }
            let render = try Renderer().image(frame, scale: Float(scale))
            graphics.cgContext.draw(render.cgImage(), in: window.contentLayoutRect)
            try save(other, "combined-\(Int(scale))x")
        }
    }
}
