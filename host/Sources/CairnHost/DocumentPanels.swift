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
    func explainBlockedQuit(stopped: Bool, dismissed: @escaping @MainActor () -> Void)
}

@_spi(Testing) public extension DocumentPresentation {
    func explainBlockedQuit(stopped: Bool, dismissed: @escaping @MainActor () -> Void) { dismissed() }
}

@MainActor final class DocumentPanels: NSObject, DocumentPresentation {
    let type: UTType?
    private let savePanelMessage: String?
    init(_ type: UTType?, savePanelMessage: String? = nil) {
        self.type = type
        self.savePanelMessage = savePanelMessage
    }
    var recentURLs: [URL] { NSDocumentController.shared.recentDocumentURLs }
    func noteRecent(_ url: URL) { NSDocumentController.shared.noteNewRecentDocumentURL(url) }

    func panel(_ suggestion: String?) -> NSSavePanel {
        let panel: NSSavePanel
        if let suggestion {
            panel = NSSavePanel()
            panel.nameFieldStringValue = suggestion
            if let savePanelMessage { panel.message = savePanelMessage }
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = false
            panel = open
        }
        if let type { panel.allowedContentTypes = [type] }
        return panel
    }

    func pick(in window: NSWindow?, suggestion: String?,
              reply: @escaping @MainActor (URL?) -> Void) -> () -> Void {
        let panel = panel(suggestion)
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

    private var errors: [(alert: NSAlert, dismissed: @MainActor () -> Void)] = []

    @objc private func dismissError(_ sender: NSButton) {
        guard let i = errors.firstIndex(where: { $0.alert.window === sender.window }) else { return }
        let error = errors.remove(at: i)
        error.alert.window.orderOut(nil)
        error.dismissed()
    }

    // A blocked Quit can coexist with an ordinary close sheet. Never
    // replace that sheet or enter a nested modal loop.
    func explainBlockedQuit(stopped: Bool, dismissed: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Quit is unavailable."
        alert.informativeText = stopped
            ? "Close the stopped document window, then try quitting again."
            : "Finish opening the document, then try quitting again."
        show(alert, dismissed: dismissed)
    }

    private func show(_ alert: NSAlert, dismissed: @escaping @MainActor () -> Void = {}) {
        errors.append((alert, dismissed))
        let ok = alert.addButton(withTitle: "OK")
        ok.target = self
        ok.action = #selector(dismissError)
        alert.window.center()
        alert.window.makeKeyAndOrderFront(nil)
    }

    func report(_ failure: DocumentFailure, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "The document could not be opened."
        alert.informativeText = switch failure {
        case .unaccepted: "The document is incomplete or invalid. Try another copy."
        case .unsupported: "This version isn’t supported. Try a newer version of the app."
        case .stopped: "Close the stopped document window, then open this file again."
        case .tooLarge: "This file is too large to open."
        case .owned, .busy: "Another document is using this file. Try again after it closes."
        case .stale, .changed: "The file changed while it was opening. Try opening it again."
        case .unsafe: "Choose a regular file in a local folder."
        case .io: "Check that the file still exists and you have permission to read it."
        case .uncertain: "Check the file on disk before trying again."
        }
        if let window {
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        } else { show(alert) }
    }
}
