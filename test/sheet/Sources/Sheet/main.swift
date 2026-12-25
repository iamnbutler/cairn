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
MainActor.assumeIsolated {
    CairnApp.main(CairnApp.Config(title: "Worksheet", size: size) { LeanCore(app) })
}
