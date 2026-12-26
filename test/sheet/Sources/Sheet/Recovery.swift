import AppKit
import CairnHost
import CSheet

@MainActor
enum WorksheetRecovery {
    static func config(_ folder: URL,
                       choose: @escaping @MainActor @Sendable (String, Date, UUID) -> DocumentRecovery.Choice,
                       report: @escaping @MainActor @Sendable (DocumentRecovery.Issue) -> Void) -> DocumentRecovery {
        DocumentRecovery(directory: folder, project: { worksheet_checkpoint($0, $1) },
                         inspect: { worksheet_inspect($0) }, choose: choose, report: report)
    }

    static func live() -> DocumentRecovery {
        config(URL.applicationSupportDirectory.appendingPathComponent("com.iamnbutler.worksheet.recovery"),
               choose: choose, report: report)
    }

    static func alert(_ summary: String, _ date: Date, _ id: UUID, confirming: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.icon = NSImage(systemSymbolName: confirming ? "trash" : "clock.arrow.circlepath",
                             accessibilityDescription: nil)
        let when = date.formatted(date: .numeric, time: .shortened)
        let item = "\(summary)\n\(when) · #\(id.uuidString.prefix(6))"
        if confirming {
            alert.alertStyle = .warning
            alert.messageText = "Discard this recovery copy?"
            alert.informativeText = "\(item)\n\nThis can’t be undone. Saved files won’t change."
            alert.addButton(withTitle: "Keep for Later").keyEquivalent = "\u{1b}"
            let discard = alert.addButton(withTitle: "Discard")
            discard.hasDestructiveAction = true
            discard.keyEquivalent = "\u{8}"
            discard.keyEquivalentModifierMask = [.command, .shift]
        } else {
            alert.alertStyle = .informational
            alert.messageText = "Restore your worksheet?"
            alert.informativeText = "\(item)\n\nRestore opens an untitled copy. A saved file may be newer. Choose Keep for Later to decide next time."
            alert.addButton(withTitle: "Restore").keyEquivalent = "\r"
            alert.addButton(withTitle: "Keep for Later").keyEquivalent = "\u{1b}"
            let discard = alert.addButton(withTitle: "Discard…")
            discard.keyEquivalent = "\u{8}"
            discard.keyEquivalentModifierMask = .command
        }
        return alert
    }

    private static func choose(_ summary: String, _ date: Date, _ id: UUID) -> DocumentRecovery.Choice {
        switch alert(summary, date, id).runModal() {
        case .alertFirstButtonReturn: return .restore
        case .alertThirdButtonReturn:
            let confirmation = alert(summary, date, id, confirming: true)
            return confirmation.runModal() == .alertSecondButtonReturn ? .discard : .keep
        default: return .keep
        }
    }

    private static func report(_ issue: DocumentRecovery.Issue) {
        let alert = NSAlert()
        alert.messageText = "Worksheet recovery"
        switch issue {
        case .unavailable:
            alert.informativeText = "Recovery is unavailable. Check for another running copy of Worksheet and save your work frequently."
        case .invalid:
            alert.informativeText = "Some recovery copies couldn’t be read. They were left in place. They may need a newer version of Worksheet."
        case .changed:
            alert.informativeText = "A recovery copy changed or couldn’t be accessed. Check the recovery folder before trying again."
        case .cleanup:
            alert.informativeText = "A recovery copy couldn’t be removed. It may appear again next time you open Worksheet."
        }
        alert.runModal()
    }
}
