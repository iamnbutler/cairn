import AppKit
import CairnFrame
import CairnHost
import CairnRender

/// Real AppKit controls and the linked app. Never order the window onto a screen.
@MainActor
enum ToolbarCheck {
    static func run(app: LeanApp, size: Size) -> Int32 {
        do {
            try replay(app, size)
            print("worksheet toolbar PASS")
            return 0
        } catch {
            print("worksheet toolbar failed: \(error)")
            return 1
        }
    }

    static func replay(_ app: LeanApp, _ size: Size) throws {
        let require = SaveCheck.require
        NSApplication.shared.setActivationPolicy(.prohibited)
        let world = World(devices: .inert)
        world.holdRequests()
        let config = worksheet(app, size, world: world)
        let engine = Engine(size: size, scalePercent: 200, world: config.makeWorld(true), makeCore: config.makeCore)
        let view = HostView(engine: engine, renderer: config.makeRenderer(),
                            size: NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
        let board = NSPasteboard.withUniqueName()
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
        try require(!window.isVisible && !window.isKeyWindow, "window shown")
        guard let toolbar = window.toolbar else { throw SaveCheck.Failure("no NSToolbar attached to worksheet window") }
        try require(!toolbar.autosavesConfiguration && toolbar.allowsUserCustomization, "toolbar configuration")
        try require(window.title == "Bakery sales", "missing document title")
        var frame = first
        func settle(_ events: [Event] = []) throws {
            guard let p = engine.wait(through: engine.send(events)) else { throw SaveCheck.Failure("frame timeout") }
            view.applyLatestFrame()
            frame = p.frame
            window.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        try settle([.reply(id: 0, .failed(.notFound, "new"))])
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
        func menu(_ id: String) throws {
            guard let (m, index) = surfaces.bar?.find(id), m.items[index].isEnabled else {
                throw SaveCheck.Failure("menu item \(id)")
            }
            m.performActionForItem(at: index)
        }
        func key(_ char: String, enabled: Bool = true) throws {
            let mask: NSEvent.ModifierFlags = char == "Z" ? [.command, .shift] : .command
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mask,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char,
                isARepeat: false, keyCode: char.lowercased() == "z" ? 6 : char == "s" ? 1 : 15)!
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
        func value() -> String? { frame.ax.first { $0.control == ControlRef(claim: 2, key: 18) }?.value }
        func shown(_ text: String) -> Bool { frame.ax.contains { $0.label == text } }
        func request(_ id: UInt32) throws -> Request {
            guard frame.effects.count == 2, frame.effects[0] == .focus(.init(claim: 3)),
                  case .request(id, let request) = frame.effects[1] else {
                throw SaveCheck.Failure("expected only request \(id), got \(frame.effects)")
            }
            return request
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
            try require(b.image != nil && !slot.isHidden && slot.label == label && slot.toolTip == label &&
                        slot.paletteLabel == label && b.accessibilityLabel() == label &&
                        b.isEnabled == expected && slot.isEnabled == expected &&
                        entry.title == label && entry.isEnabled == expected &&
                        slot.menuFormRepresentation?.title == label && slot.menuFormRepresentation?.isEnabled == expected,
                        "toolbar/menu validation for \(label)")
        }
        try require(main.items.compactMap { $0.submenu?.title }.dropFirst().prefix(4) ==
                    ["File", "Edit", "View", "Window"], "menu order")
        guard let edit = main.items[2].submenu else { throw SaveCheck.Failure("no Edit") }
        print("installed Edit", edit.items.map { $0.title })
        try require(edit.items.prefix(7).map(\.title) == ["Undo", "Redo", "", "Cut", "Copy", "Paste", "Select All"],
                    "Edit responder commands")
        try require(edit.items.filter { $0.title == "Undo" || $0.title == "Redo" }.count == 2, "duplicate history")
        let late = edit.addItem(withTitle: "Late command", action: nil, keyEquivalent: "")
        try require(surfaces.bar?.barCount == 2 && shown("New worksheet"), "bootstrap")
        try enabled(4, "Undo", false)
        try enabled(5, "Redo", false)
        try enabled(7, "Save", true)
        try enabled(8, "Reopen", false)
        let emptyHistory = engine.lastSeq
        try key("z", enabled: false)
        try key("Z", enabled: false)
        try require(engine.lastSeq == emptyHistory, "disabled Edit shortcut fell through")
        let undo = try button(4)
        let save = try button(7)
        try settle([.paste("511")])
        try require(!undo.refusesFirstResponder, "toolbar refuses keyboard focus")
        print("toolbar · full keyboard access", NSApp.isFullKeyboardAccessEnabled,
              "Undo accepts focus", undo.acceptsFirstResponder, "key view", undo.canBecomeKeyView)
        try capture(window, frame, "edited")
        try once { try press(4) }
        try require(value() == "328", "toolbar undo")
        try once { try menu("^5") }
        try require(value() == "511", "menu redo")
        try once { try key("z") }
        try require(value() == "328", "key undo")
        try once { try key("Z") }
        try require(value() == "511", "key redo")

        // Draft Undo and Redo use the same slots as worksheet history.
        guard let heldOverflow = try item(4).menuFormRepresentation,
              let (history, undoIndex) = surfaces.bar?.find("^4") else {
            throw SaveCheck.Failure("sheet commands")
        }
        let heldUndo = history.items[undoIndex]
        try settle([.insertText("67")])
        try require(try button(4) === undo && undo.accessibilityIdentifier() == "^10", "draft slot")
        try enabled(7, "Save", false)
        for stale in [heldOverflow, heldUndo] {
            try once { surfaces.bar?.choose(stale) }
            try require(frame.textInput?.text == "67" && value() == "511", "held item retargeted")
        }
        try once { try press(4) }
        try require(frame.textInput?.text == "511" && value() == "511", "draft undo")
        try once { try key("Z") }
        try require(frame.textInput?.text == "67" && value() == "511", "draft redo")
        try once { try menu("^10") }
        try require(value() == "511" && frame.textInput?.text == "511", "menu targeted wrong history")
        try once { try menu("^10#1") }
        try require(value() == "511" && frame.textInput?.text == "67", "draft menu redo")
        try settle([.key(.escape, Mods())])
        try require(undo.accessibilityIdentifier() == "^4", "sheet history restored")
        print("toolbar · click, Edit and ⌘Z/⇧⌘Z dispatched once, draft took priority")

        // Deliver ⌘S, then press the still-enabled native button before applying
        // its resulting frame. The runtime must reject this stale menuSelect.
        let seq = engine.lastSeq
        try key("s")
        guard let pending = engine.wait(through: seq + 1)?.frame else { throw SaveCheck.Failure("⌘S") }
        frame = pending
        guard case .writeFile(DemoFile.name, let snapshot) = try request(1) else {
            throw SaveCheck.Failure("expected write")
        }
        try require(engine.lastSeq == seq + 1 && surfaces.bar?.lastSeq == seq + 1 && shown("Saving…"),
                    "one ⌘S")
        try once { try press(7) }
        try require(frame.ax == pending.ax && frame.effects.isEmpty && shown("Saving…"), "stale Save")
        try enabled(7, "Save", false)
        try enabled(8, "Reopen", false)
        let blocked = engine.lastSeq
        save.performClick(nil)
        try key("s", enabled: false)
        try key("r", enabled: false)
        try require(engine.lastSeq == blocked, "disabled shortcut fell through")
        try capture(window, frame, "saving")
        try once { try press(4) }
        try require(value() == "328" && shown("Saving…"), "pending undo")
        try settle([.reply(id: 1, .done)])
        try require(value() == "328" && shown("Unsaved changes"), "late write")
        try once { try press(5) }
        try once { try menu("^7") }
        try require(try request(2) == .writeFile(path: DemoFile.name, data: snapshot), "File Save")
        try settle([.reply(id: 2, .failed(.denied, "held"))])
        try enabled(7, "Retry", true)
        try require(try button(7) === save, "rebuilt Save")
        try capture(window, frame, "retry")
        try once { try press(7) }
        try require(try request(3) == .writeFile(path: DemoFile.name, data: snapshot), "toolbar Retry")
        try settle([.reply(id: 3, .done)])
        try enabled(7, "Save", false)
        try enabled(8, "Reopen", true)
        try capture(window, frame, "saved")
        print("toolbar · ⌘S, stale and disabled Save, held Undo, File Save and toolbar Retry")

        try once { try key("r") }
        try require(try request(4) == .readFile(path: DemoFile.name), "⌘R")
        try settle([.paste("79"), .reply(id: 4, .bytes([1, 0]))])
        try enabled(8, "Recheck", true)
        try capture(window, frame, "recheck")
        try once { try press(8) }
        try require(try request(5) == .readFile(path: DemoFile.name), "toolbar Recheck")
        try settle([.reply(id: 5, .bytes(snapshot))])
        try require(value() == "79", "recheck replaced live edits")
        try enabled(7, "Save", true)
        try once { try press(7) }
        guard case .writeFile(DemoFile.name, let latest) = try request(6) else {
            throw SaveCheck.Failure("toolbar Save")
        }
        try require(latest != snapshot, "missing new revision")
        try settle([.reply(id: 6, .done)])
        try once { try menu("^8") }
        try require(try request(7) == .readFile(path: DemoFile.name), "File Reopen")
        try settle([.reply(id: 7, .bytes(snapshot))])
        try require(value() == "511" && shown("Safe to close"), "File Reopen did not replace cells")
        print("toolbar · ⌘R, toolbar Recheck, toolbar Save and File Reopen")

        let defaults = toolbar.itemIdentifiers
        toolbar.removeItem(at: 1)
        try settle([.paste("42")])
        try require(toolbar.itemIdentifiers == defaults.filter { $0.rawValue != "^5" }, "restored removed item")
        toolbar.insertItem(withItemIdentifier: .init("^5"), at: 0)
        try settle()
        let customized = toolbar.itemIdentifiers
        try require(customized.first?.rawValue == "^5", "lost customized order")
        // Disappear for a frame, then reapply the linked app's actual menu.
        surfaces.apply(Frame(surfaces: frame.surfaces.filter { $0.kind != .menuBar }))
        try require(surfaces.bar == nil && main.items[1].submenu === edit &&
                    edit.items.first?.keyEquivalent == "z" && edit.items.first?.action?.description == "undo:",
                    "stale File or Edit")
        try require(edit.items.contains(late) && edit.items[0].keyEquivalentModifierMask == .command &&
                    edit.items[1].keyEquivalent == "z" && edit.items[1].keyEquivalentModifierMask == [.command, .shift],
                    "removed extra item or failed to restore stock modifiers")
        try require(try item(4).isHidden && !undo.isEnabled, "stale toolbar")
        try settle()
        try require(toolbar.itemIdentifiers == customized && !undo.isHidden && undo.isEnabled,
                    "lost customization on reattach")
        try once { try press(4) }
        try require(value() == "511", "restored toolbar Undo")
        try once { try press(5) }
        try require(value() == "42", "customized Redo")
        guard let viewMenu = main.items[3].submenu else { throw SaveCheck.Failure("no View") }
        guard let toggle = viewMenu.items.first(where: { $0.action == #selector(NSWindow.toggleToolbarShown(_:)) }),
              let customize = viewMenu.items.first(where: { $0.action == #selector(NSWindow.runToolbarCustomizationPalette(_:)) }),
              let i = frame.windowIndex else { throw SaveCheck.Failure("View toolbar commands") }
        let sizer = WindowSizer()
        window.delegate = sizer
        let minimum = frame.surfaces[i].minSize
        sizer.apply(minimum, to: window)
        let proposed = sizer.windowWillResize(window, to: NSSize(width: 100, height: 100))
        window.setFrame(NSRect(origin: window.frame.origin, size: proposed), display: false)
        try settle()
        func dimensions(_ name: String) throws {
            print(name, "frame", window.frame.size, "view", view.bounds.size, "min", window.minSize,
                  window.contentMinSize, "app", frame.size)
            try require(frame.size == minimum &&
                        view.bounds.size == NSSize(width: CGFloat(frame.size.w), height: CGFloat(frame.size.h)),
                        "invalid content size")
        }
        try dimensions("minimum")
        for hidden in [true, false, true, false] {
            viewMenu.update()
            try require(toggle.isEnabled && customize.isEnabled, "View toolbar commands")
            viewMenu.performActionForItem(at: viewMenu.index(of: toggle))
            try settle()
            sizer.apply(minimum, to: window)
            try settle()
            try require(toolbar.isVisible != hidden && window.firstResponder === view, "toolbar visibility or focus")
            try dimensions(hidden ? "hidden" : "shown")
        }
        toolbar.itemIdentifiers = defaults
        window.delegate = nil
        window.contentMinSize = .zero
        window.setContentSize(NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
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
        // Deliberately omit the live minimum-size delegate to force overflow.
        window.setContentSize(NSSize(width: 230, height: CGFloat(size.h)))
        try settle()
        let clippedUndo = try item(4)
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
        try menu("^4")
        try press(4)
        _ = undo.accessibilityPerformPress()
        try require(engine.lastSeq == staleSeq + 3, "missing stale menu, button or AX press")
        try settle()
        try require(value() == "511" && frame.textInput?.text == "6", "stale sheet Undo changed the draft")
        try enabled(7, "Save", false)
        type("\r", code: 36)
        try singleKey("s")
        try settle()
        guard case .writeFile(DemoFile.name, let fresh) = try request(8) else {
            throw SaveCheck.Failure("fast Save")
        }
        try require(value() == "6" && shown("Saving…"), "fast Save missed the commit")
        try settle([.reply(id: 8, .done)])
        try once { try menu("^8") }
        try require(try request(9) == .readFile(path: DemoFile.name), "extra write after Return")
        try settle([.reply(id: 9, .bytes(fresh))])
        try require(value() == "6", "fast Save wrote stale bytes")
        try require(view.shadowDivergences.isEmpty, "rapid input diverged")
        print("toolbar · no-gap typing/Undo, Undo/Redo, Return/Save and stale menu, toolbar and AX presses")
        try require(!window.isVisible && !window.isKeyWindow, "window shown by test")
    }

    /// The never-shown window cache includes titlebar controls but omits
    /// CAMetalLayer. Save the two sources alongside the same-frame composite.
    static func capture(_ window: NSWindow, _ frame: Frame, _ name: String) throws {
        guard let root = window.contentView?.superview else { throw SaveCheck.Failure("missing frame view") }
        let out = DemoFile.package.appendingPathComponent("build/toolbar-check")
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
    }
}
