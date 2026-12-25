import AppKit
import CairnFrame
import UniformTypeIdentifiers

/// Asynchronous native boundaries. The disposable child uses this same
/// interface with in-memory recents and explicitly driven completions.
@_spi(Testing) @MainActor public protocol DocumentPresentation: AnyObject {
    var recentURLs: [URL] { get }
    func noteRecent(_ url: URL)
    func pick(in window: NSWindow?, suggestion: String?, reply: @escaping @MainActor (URL?) -> Void) -> () -> Void
    func confirm(in window: NSWindow, name: String,
                 reply: @escaping @MainActor (DocumentChoice?) -> Void) -> () -> Void
    func report(_ failure: DocumentFailure, in window: NSWindow?)
}

@MainActor final class DocumentPanels: DocumentPresentation {
    let type: UTType?
    init(_ type: UTType?) { self.type = type }
    var recentURLs: [URL] { NSDocumentController.shared.recentDocumentURLs }
    func noteRecent(_ url: URL) { NSDocumentController.shared.noteNewRecentDocumentURL(url) }

    func pick(in window: NSWindow?, suggestion: String?,
              reply: @escaping @MainActor (URL?) -> Void) -> () -> Void {
        let panel: NSSavePanel
        if let suggestion {
            panel = NSSavePanel()
            panel.nameFieldStringValue = suggestion
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = false
            panel = open
        }
        if let type { panel.allowedContentTypes = [type] }
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            reply(response == .OK ? panel.url : nil)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
        return { panel.cancel(nil) }
    }

    func confirm(in window: NSWindow, name: String,
                 reply: @escaping @MainActor (DocumentChoice?) -> Void) -> () -> Void {
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(name)”?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { result in
            switch result {
            case .alertFirstButtonReturn: reply(.save)
            case .alertSecondButtonReturn: reply(.discard)
            default: reply(nil)
            }
        }
        return { window.endSheet(alert.window, returnCode: .cancel) }
    }

    func report(_ failure: DocumentFailure, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "The document could not be opened."
        alert.informativeText = String(describing: failure)
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) }
        else { alert.window.makeKeyAndOrderFront(nil) }
    }
}
