import AppKit
import CSheet
import CairnCapture
import CairnFrame
import CairnHost
import Foundation
import UniformTypeIdentifiers

let app = LeanApp(
    module: runtime_initialize_sheet_Worksheet_Abi,
    initialize: { w, h, scale in cairn_app_init(w, h, scale) },
    step: { cairn_app_step($0, $1) },
    frame: { cairn_app_frame($0) },
    codec: FrameV1Codec())

let size = Size(w: 944, h: 728)
let worksheetType = "com.iamnbutler.worksheet.sheet"
if CommandLine.arguments.contains("--recovery-check") ||
    CommandLine.arguments.first?.hasSuffix("/RecoveryChild") == true {
    exit(RecoveryCheck.run(app, size))
}
if CommandLine.arguments.dropFirst() == ["--sample-bytes"] {
    LeanRuntime.enter(module: app.module)
    let bytes = LeanRuntime.withBytes(worksheet_sample(0)) { Data($0) }
    cairn_lean_thread_end()
    guard !bytes.isEmpty else { exit(1) }
    FileHandle.standardOutput.write(bytes)
    exit(0)
}
if CommandLine.arguments.dropFirst() == ["--app-check"] {
    let env = ProcessInfo.processInfo.environment
    guard env["WORKSHEET_OFFSCREEN"] == "1", env["WORKSHEET_CAPTURES"]?.hasPrefix("/") == true
    else { exit(64) }
    if let scenario = env["WORKSHEET_RESTART"] {
        exit(RecoveryCheck.packaged(app, size, scenario))
    }
    exit(DocumentCheck.run(app, size, packaged: true))
}
if let code = MapCapture.main(CommandLine.arguments, size: size, core: { ReplayCore(app) }) {
    exit(code)
}
if CommandLine.arguments.contains("--save-check") {
    exit(SaveCheck.run(app: app, size: size))
}
@MainActor
func worksheetToolbar() -> NativeToolbar {
    return NativeToolbar(identifier: "Worksheet.WorkbookCommands.v5", items: [
        .command(.init(claim: 31), symbol: "arrow.uturn.backward", alternatives: [.init(claim: 38), .init(claim: 41)]),
        .command(.init(claim: 32), symbol: "arrow.uturn.forward", alternatives: [.init(claim: 38, key: 1)]),
        .space, .command(.init(claim: 24), symbol: "plus.rectangle.on.rectangle", priority: .high),
        .command(.init(claim: 46), symbol: "tablecells", priority: .high),
        .command(.init(claim: 47), symbol: "chart.bar", priority: .high),
        .command(.init(claim: 39), symbol: "function", priority: .high),
        .flexibleSpace, .space,
        .command(.init(claim: 59), symbol: "square.and.arrow.down", priority: .high),
        .command(.init(claim: 61), symbol: "arrow.clockwise", priority: .low),
        .space, .command(.init(claim: 48), symbol: "paintbrush", priority: .high),
        .command(.init(claim: 11), symbol: "sidebar.right", priority: .high)
    ], queuedShortcuts: true, initialDisplayMode: .iconOnly,
       slotKeyMasks: [.init(claim: 46): 0, .init(claim: 47): 0,
                      .init(claim: 39): 0, .init(claim: 31): 7, .init(claim: 32): 255, .init(claim: 24): 255,
                      .init(claim: 59): 255, .init(claim: 61): 255])
}

func workbookLimits() -> DocumentLimits {
    DocumentLimits(file: worksheet_file_limit(0), recovery: worksheet_recovery_limit(0))
}

@MainActor
func worksheet(_ app: LeanApp, _ size: Size, recovery: DocumentRecovery? = nil) -> CairnDocumentApp.Config {
    // A command-line build has no exported type declaration. Resolve the
    // extension dynamically there. A packaged app declares our own type.
    let bundled = Bundle.main.bundleIdentifier == "com.iamnbutler.worksheet"
    let type = bundled ? UTType(exportedAs: worksheetType, conformingTo: .data)
                       : UTType(filenameExtension: "sheet", conformingTo: .data)
    let sample = bundled ? Bundle.main.url(forResource: "Sample", withExtension: "sheet")
        .flatMap { try? Data(contentsOf: $0) } : nil
    return .init(title: "Worksheet", size: size, app: app, limits: workbookLimits(),
                 toolbar: worksheetToolbar(), contentType: type,
                 savePanelMessage: "Choose a new filename. Worksheet won’t replace an existing file.",
                 recovery: recovery, darkFrame: { worksheet_dark_frame($0) },
                 template: sample.map { ("New from Sample", Array($0)) })
}

if CommandLine.arguments.contains("--document-check") {
    exit(DocumentCheck.run(app, size))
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
if ProcessInfo.processInfo.environment["WORKSHEET_OFFSCREEN"] != nil { exit(64) }
CairnDocumentApp.main(worksheet(app, size, recovery: WorksheetRecovery.live()))
