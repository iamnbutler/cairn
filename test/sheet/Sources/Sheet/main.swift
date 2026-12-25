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
func worksheet(_ app: LeanApp, _ size: Size, world: World) -> CairnApp.Config {
    let toolbar = NativeToolbar(identifier: "Worksheet.Commands", items: [
        .command(.init(claim: 4), symbol: "arrow.uturn.backward", alternatives: [.init(claim: 10)]),
        .command(.init(claim: 5), symbol: "arrow.uturn.forward", alternatives: [.init(claim: 10, key: 1)]),
        .space, .flexibleSpace, .space,
        .command(.init(claim: 7), symbol: "square.and.arrow.down", priority: .high),
        .command(.init(claim: 8), symbol: "arrow.clockwise", priority: .low),
        .space, .command(.init(claim: 11), symbol: "sidebar.right", priority: .high)
    ], queuedShortcuts: true)
    return CairnApp.Config(title: "Worksheet", size: size, toolbar: toolbar,
                           makeWorld: { _ in world }) { LeanCore(app) }
}

if CommandLine.arguments.contains("--toolbar-check") {
    exit(ToolbarCheck.run(app: app, size: size))
}
do {
    let file = try DemoFile(in: DemoFile.package.appendingPathComponent(".worksheet"))
    print("Worksheet file: \(file.url.path)")
    MainActor.assumeIsolated {
        CairnApp.main(worksheet(app, size, world: file.world()))
    }
} catch {
    print("Cannot open the private worksheet directory. Check permissions or close the other instance.")
    exit(1)
}
