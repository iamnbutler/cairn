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
    CairnApp.Config(title: "Worksheet", size: size, makeWorld: { _ in world }) { LeanCore(app) }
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
