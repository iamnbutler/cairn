import AppKit
import CSheet
import CairnCapture
import CairnFrame
import CairnHost
import Foundation

let app = LeanApp(
    module: runtime_initialize_sheet_Worksheet_Abi,
    initialize: { w, h, scale in cairn_app_init(w, h, scale) },
    step: { cairn_app_step($0, $1) },
    frame: { cairn_app_frame($0) },
    codec: FrameV1Codec())

let size = Size(w: 944, h: 728)
if let code = MapCapture.main(CommandLine.arguments, size: size, core: { LeanCore(app) }) {
    exit(code)
}
if CommandLine.arguments.contains("--save-check") {
    exit(SaveCheck.run(app: app, size: size))
}
@MainActor
func worksheet(_ app: LeanApp, _ size: Size, world: World) -> CairnApp.Config {
    // The worksheet currently uses a light paper palette, including its tabs.
    NSApplication.shared.appearance = NSAppearance(named: .aqua)
    let toolbar = NativeToolbar(identifier: "Worksheet.WorkbookCommands.v4", items: [
        .command(.init(claim: 31), symbol: "arrow.uturn.backward", alternatives: [.init(claim: 38), .init(claim: 41)]),
        .command(.init(claim: 32), symbol: "arrow.uturn.forward", alternatives: [.init(claim: 38, key: 1)]),
        .space, .command(.init(claim: 24), symbol: "plus.rectangle.on.rectangle", priority: .high),
        .command(.init(claim: 46), symbol: "tablecells", priority: .high),
        .command(.init(claim: 47), symbol: "chart.bar", priority: .high),
        .command(.init(claim: 39), symbol: "function", priority: .high),
        .flexibleSpace, .space,
        .command(.init(claim: 29), symbol: "square.and.arrow.down", priority: .high),
        .command(.init(claim: 37), symbol: "arrow.clockwise", priority: .low),
        .space, .command(.init(claim: 48), symbol: "paintbrush", priority: .high),
        .command(.init(claim: 11), symbol: "sidebar.right", priority: .high)
    ], queuedShortcuts: true, initialDisplayMode: .iconOnly,
       slotKeyMasks: [.init(claim: 46): 0, .init(claim: 47): 0,
                      .init(claim: 39): 0, .init(claim: 31): 7, .init(claim: 32): 255, .init(claim: 24): 255,
                      .init(claim: 29): 255, .init(claim: 37): 255])
    return CairnApp.Config(title: "Worksheet", size: size, toolbar: toolbar,
                           makeWorld: { _ in world }) { LeanCore(app) }
}

if CommandLine.arguments.contains("--grid-check") {
    exit(GridCheck.run(app: app, size: size))
}
if CommandLine.arguments.contains("--toolbar-check") {
    exit(ToolbarCheck.run(app: app, size: size))
}

/// Reached only after capture and the named checks have declined the arguments.
/// AppKit uses single-dash options, including -NS... and -psn_...
func unsupportedOption(_ arguments: [String]) -> String? {
    arguments.dropFirst().first { $0.hasPrefix("--") }
}

if let option = unsupportedOption(CommandLine.arguments) {
    FileHandle.standardError.write(Data("Unknown Worksheet option \(option)\n".utf8))
    exit(64)
}
do {
    let file = try DemoFile(in: DemoFile.package.appendingPathComponent(".worksheet"))
    MainActor.assumeIsolated {
        CairnApp.main(worksheet(app, size, world: file.world()))
    }
} catch {
    print("Cannot open the private worksheet directory. Check permissions or close the other instance.")
    exit(1)
}
