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

@MainActor final class DocumentPanels: NSObject, DocumentPresentation {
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

    private var errors: [NSAlert] = []

    @objc private func dismissError(_ sender: NSButton) {
        guard let i = errors.firstIndex(where: { $0.window === sender.window }) else { return }
        errors.remove(at: i).window.orderOut(nil)
    }

    func report(_ failure: DocumentFailure, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "The document could not be opened."
        alert.informativeText = switch failure {
        case .unaccepted: "The document is damaged or in an unsupported format."
        case .tooLarge: "This file is too large to open."
        case .owned, .busy: "Another document is using this file. Try again after it closes."
        case .stale, .changed: "The file changed while it was opening. Try opening it again."
        case .unsafe: "Choose a regular file in a local folder."
        case .io: "Check that the file still exists and you have permission to read it."
        case .uncertain: "Check the file on disk before trying again."
        }
        let ok = alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) }
        else {
            errors.append(alert)
            ok.target = self
            ok.action = #selector(dismissError)
            alert.window.center()
            alert.window.makeKeyAndOrderFront(nil)
        }
    }
}
