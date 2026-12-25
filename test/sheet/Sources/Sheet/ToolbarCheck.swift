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
        _ = NSApplication.shared
        let world = World(devices: .inert)
        world.holdRequests()
        let config = worksheet(app, size, world: world)
        let engine = Engine(size: size, scalePercent: 200, world: config.makeWorld(true), makeCore: config.makeCore)
        let view = HostView(engine: engine, renderer: config.makeRenderer(),
                            size: NSSize(width: CGFloat(size.w), height: CGFloat(size.h)))
        let board = NSPasteboard.withUniqueName()
        view.pasteboard = board
        view.effectHook = { _ in true }
        let surfaces = SurfaceHost(engine: engine, mode: .detached) { MetalRenderer() }
        view.onApply = { surfaces.apply($0) }
        engine.start()
        defer {
            view.shutDown()
            _ = engine.waitUntilStopped()
            board.releaseGlobally()
        }
        guard let first = engine.wait(through: 0)?.frame else { throw SaveCheck.Failure("startup") }
        let window = config.makeWindow(view: view, surfaces: surfaces, first: first)
        view.applyLatestFrame()
        try require(!window.isVisible && !window.isKeyWindow, "window shown")
        try require(window.toolbar != nil, "no NSToolbar attached to worksheet window")
    }
}
