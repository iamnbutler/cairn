import AppKit
import CairnFrame

/// Native Copy/Cut can produce zero or more effects. Wait for their actual
/// main-thread delivery, including interception. Chain writers by board name
/// so another window can't publish a later copy before intervening reads.
@MainActor
final class ClipboardCopy {
    private static var tail: [NSPasteboard.Name: ClipboardCopy] = [:]
    let board: NSPasteboard
    private var name: NSPasteboard.Name { board.name }
    private var after: [() -> Void] = []
    private var waiting = false
    private var finished = false

    private init(_ board: NSPasteboard) { self.board = board }

    static func send(_ event: Event, from view: HostView) {
        let board = view.pasteboard
        let previous = tail[board.name]
        let engine = view.engine
        let ticket = ClipboardCopy(board)
        guard let seq = engine.reserve(event, copy: ticket, blocked: previous != nil) else { return }
        tail[board.name] = ticket
        view.textShadow.taint(seq: seq)
        if let previous {
            ticket.waiting = true
            previous.after.append { [weak engine] in
                ticket.waiting = false
                if ticket.finished { ticket.finish() }
                else { engine?.resolve(seq, event) }
            }
        }
    }

    static func paste(into view: HostView) {
        let board = view.pasteboard
        guard let previous = tail[board.name] else {
            view.sendEditing([.paste(board.string(forType: .string) ?? "")])
            return
        }
        let engine = view.engine
        guard let seq = engine.reserve(.paste(""), copy: nil, blocked: true) else { return }
        view.textShadow.taint(seq: seq)
        previous.after.append { [weak engine] in
            engine?.resolve(seq, .paste(board.string(forType: .string) ?? ""))
        }
    }

    func finish() {
        finished = true
        guard !waiting else { return }
        if Self.tail[name] === self { Self.tail[name] = nil }
        let callbacks = after
        after = []
        for callback in callbacks { callback() }
    }
}
