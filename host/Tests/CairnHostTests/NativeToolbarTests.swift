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

    @Test func legacy() throws {
        try withWindow(nil) { window, host, _, _ in
            host.apply(Frame(surfaces: [.init(kind: .menuBar, place: 50, status: .init(menu: [
                .init(kind: .submenu, label: "Go")
            ]))]))
            #expect(window.toolbar == nil)
            #expect(window.title == "Test")
            let main = try #require(host.bar?.main)
            #expect(main.items.compactMap { $0.submenu?.title } == ["App", "Edit", "Go", "Window"])
            #expect(main.items[1].submenu?.items.first?.action == #selector(HostView.undo(_:)))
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
