import AppKit
import CairnFrame
import Testing
@testable import CairnHost

@MainActor
@Suite(.serialized) struct NativeToolbarTests {
    /// The same factory the app delegate uses, without entering NSApplication.run.
    private func withWindow(_ layout: NativeToolbar?,
                            check: (NSWindow, SurfaceHost, KeyLogCore, Engine) throws -> Void) throws {
        _ = NSApplication.shared
        let core = KeyLogCore()
        let config = CairnApp.Config(title: "Test", size: Size(w: 800, h: 400), toolbar: layout) { core }
        let engine = Engine(size: config.size, scalePercent: 200, world: World(devices: .inert),
                            clock: false, makeCore: config.makeCore)
        let surfaces = SurfaceHost(engine: engine, mode: .detached) { TestRenderer() }
        let view = HostView(engine: engine, renderer: TestRenderer(), size: NSSize(width: 800, height: 400))
        engine.start()
        defer { view.shutDown(); _ = engine.waitUntilStopped() }
        let window = config.makeWindow(view: view, surfaces: surfaces, first: engine.wait(through: 0)?.frame)
        try check(window, surfaces, core, engine)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func initialModeAndRestoration() throws {
        let items: [NativeToolbar.Item] = [.command(.init(claim: 1), symbol: "star")]
        let normal = NativeToolbar(identifier: "Default", items: items)
        let compact = NativeToolbar(identifier: "Compact", items: items, initialDisplayMode: .iconOnly)
        try withWindow(normal) { window, _, _, _ in
            #expect(window.toolbar?.displayMode == .iconAndLabel)
        }
        // Persist just this choice in a private plist. Detached tests have
        // unique toolbar identifiers and never autosave to user defaults.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try withWindow(compact) { window, _, _, _ in
            let toolbar = try #require(window.toolbar)
            #expect(!toolbar.autosavesConfiguration && toolbar.displayMode == .iconOnly)
            toolbar.displayMode = .iconAndLabel
            #expect(toolbar.displayMode == .iconAndLabel)
            try PropertyListEncoder().encode([toolbar.displayMode.rawValue]).write(to: url)
        }
        try withWindow(compact) { window, host, _, _ in
            let toolbar = try #require(window.toolbar)
            let saved = try PropertyListDecoder().decode([NSToolbar.DisplayMode.RawValue].self, from: Data(contentsOf: url))
            toolbar.displayMode = try #require(NSToolbar.DisplayMode(rawValue: saved[0]))
            host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(menu: [
                .init(kind: .item, label: "Mark", control: .init(claim: 1))
            ]))]))
            #expect(toolbar.displayMode == .iconAndLabel)
        }
    }

    @Test func legacy() throws {
        try withWindow(nil) { window, host, _, _ in
            host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(menu: [
                .init(kind: .submenu, label: "Go")
            ]))]))
            #expect(type(of: window) == NSWindow.self)
            #expect(window.toolbar == nil)
            #expect(window.contentView?.bounds.size == NSSize(width: 800, height: 400))
            #expect(window.title == "Test")
            let main = try #require(host.bar?.main)
            #expect(main.items.compactMap { $0.submenu?.title } == ["App", "Edit", "Go", "Window"])
            #expect(main.items[1].submenu?.items.first?.action == #selector(HostView.undo(_:)))
        }
    }

    @Test(arguments: [false, true])
    func pendingShortcuts(optIn: Bool) throws {
        let ref = ControlRef(claim: 42)
        let layout = NativeToolbar(identifier: "Keys", items: [.command(ref, symbol: "star")],
                                   queuedShortcuts: optIn)
        try withWindow(layout) { window, host, core, engine in
            let view = try #require(window.contentView as? HostView)
            let sc = Shortcut(key: .char("k"), mods: .init(command: true))
            @MainActor func apply(_ enabled: Bool) {
                _ = engine.wait(through: engine.lastSeq)
                view.applyLatestFrame()
                host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(menu: [
                    .init(kind: .submenu, label: "File"),
                    .init(kind: .item, label: "Mark", control: ref, parent: 0, enabled: enabled, shortcut: sc)
                ]))]))
            }
            apply(false)
            let bar = try #require(host.bar)
            let main = try #require(bar.main)
            let (menu, index) = try #require(bar.find(ref.label))
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            @MainActor func key(_ c: String = "k", flags: NSEvent.ModifierFlags = .command, in w: NSWindow? = nil) {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: (w ?? window).windowNumber, context: nil,
                    characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: c == "a" ? 0 : 40)!
                _ = main.performKeyEquivalent(with: e)
            }
            let base = engine.lastSeq
            key() // disabled, up to date
            #expect(engine.lastSeq == base)
            let pending = engine.send([.insertText("1")])
            key("k", flags: [.command, .option])
            key("j")
            key(in: panel)
            window.makeFirstResponder(nil)
            key()
            window.makeFirstResponder(view)
            menu.items[index].isHidden = true
            key()
            menu.items[index].isHidden = false
            #expect(engine.lastSeq == pending)
            key()
            _ = engine.wait(through: engine.lastSeq)
            #expect(engine.lastSeq == pending + (optIn ? 1 : 0))
            if optIn {
                #expect(core.events.last == .surface(place: 50, .key(sc.key, sc.mods)))
            }
            // A stock shortcut must still reach the responder. The detached
            // window is never key, so give Select All its usual target here.
            let edit = try #require(main.items.first { $0.submenu?.title == "Edit" }?.submenu)
            let select = try #require(edit.items.first { $0.keyEquivalent == "a" })
            select.target = view
            key("a")
            _ = engine.wait(through: engine.lastSeq)
            #expect(core.events.last == .selectAll)
            apply(true)
            let before = engine.lastSeq
            key()
            _ = engine.wait(through: engine.lastSeq)
            #expect(engine.lastSeq == before + 1)
            #expect(core.events.last == .menuSelect(place: 50, ref))
        }
    }

    @Test func contextualSlots() throws {
        let undo = ControlRef(claim: 2), redo = ControlRef(claim: 3)
        let exact = ControlRef(claim: 4)
        let layout = NativeToolbar(identifier: "Slots", items: [
            .command(undo, symbol: "arrow.left", alternatives: [.init(claim: 5)]),
            .command(redo, symbol: "arrow.right", alternatives: [.init(claim: 5, key: 1)]),
            .command(exact, symbol: "star")
        ], slotKeyMasks: [undo: 255, redo: 255])
        try withWindow(layout) { window, host, core, engine in
            let toolbar = try #require(window.toolbar)
            @MainActor func show(_ refs: [ControlRef], enabled: Bool = true) {
                let items = refs.map { MenuRecord(kind: .item, label: $0.label,
                    control: $0, parent: 0, enabled: enabled) }
                host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(
                    menu: [.init(kind: .submenu, label: "Edit")] + items))]))
            }
            let a = ControlRef(claim: 5, key: 256), b = ControlRef(claim: 5, key: 512)
            show([a, .init(claim: 5, key: 257), .init(claim: 4, key: 256)])
            let items = toolbar.items
            let button = try #require(items[0].view as? NSButton)
            let old = try #require(items[0].menuFormRepresentation)
            #expect(button.accessibilityIdentifier() == a.label && items[2].isHidden)
            #expect(items[1].menuFormRepresentation?.identifier?.rawValue == "^5#257")
            show([b], enabled: false)
            #expect(!button.isEnabled && items[1].isHidden && button.accessibilityIdentifier() == b.label)
            show([b, a])
            #expect(items[0].isHidden && !button.isEnabled)
            show([b])
            let bar = try #require(host.bar)
            bar.choose(old)
            button.performClick(nil)
            _ = engine.wait(through: engine.lastSeq)
            #expect(Array(core.events.suffix(2)) == [.menuSelect(place: 50, a), .menuSelect(place: 50, b)])
        }
    }

    @Test func followsRecordsAndCustomization() throws {
        let ref = ControlRef(claim: 70, key: 3)
        let layout = NativeToolbar(identifier: "Toggle", items: [
            .space, .command(ref, symbol: "sidebar.right"), .flexibleSpace
        ])
        try withWindow(layout) { window, host, core, engine in
            let toolbar = try #require(window.toolbar)
            #expect(!toolbar.autosavesConfiguration && toolbar.identifier != layout.identifier)
            @MainActor func show(_ place: UInt32, _ label: String, _ enabled: Bool, _ checked: Bool) {
                host.apply(Frame(surfaces: [.init(kind: .menuBar, place: place, status: .init(menu: [
                    .init(kind: .submenu, label: "View"),
                    .init(kind: .item, label: label, control: ref, parent: 0, enabled: enabled, checked: checked)
                ]))]))
                toolbar.validateVisibleItems()
            }

            show(50, "Inspector", true, false)
            _ = engine.wait(through: engine.lastSeq)
            let initial = core.events
            let base = engine.lastSeq
            let main = try #require(host.bar?.main)
            #expect(main.items.compactMap { $0.submenu?.title } == ["App", "Edit", "View", "Window"])
            #expect(host.bar?.barCount == 1)
            let item = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == ref.label })
            let button = try #require(item.view as? NSButton)
            #expect(button.state == .off && button.accessibilityIdentifier() == ref.label)
            button.performClick(nil)
            _ = engine.wait(through: engine.lastSeq)
            #expect(core.events == initial + [.menuSelect(place: 50, ref)])

            show(50, "Close Inspector", false, true)
            #expect(item.view === button && button.accessibilityLabel() == "Close Inspector")
            #expect(item.menuFormRepresentation?.state == .on && button.state == .on && !button.isEnabled)
            #expect(button.accessibilityRole() == .checkBox && (button.accessibilityValue() as? NSNumber) == 1)
            button.performClick(nil)
            #expect(engine.lastSeq == base + 1)

            toolbar.itemIdentifiers = [item.itemIdentifier, .space]
            let order = toolbar.itemIdentifiers
            host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50)]))
            #expect(item.isHidden && !button.isEnabled && main.items[2].submenu?.items.count == 2)
            host.apply(Frame(surfaces: []))
            #expect(host.bar == nil && item.isHidden)
            button.performClick(nil)
            #expect(engine.lastSeq == base + 1)
            show(51, "Inspector", true, true)
            #expect(!item.isHidden && toolbar.itemIdentifiers == order && item.view === button)
            button.performClick(nil)
            _ = engine.wait(through: engine.lastSeq)
            #expect(core.events == initial + [.menuSelect(place: 50, ref), .menuSelect(place: 51, ref)])
        }
    }
}
