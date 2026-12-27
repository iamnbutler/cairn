import AppKit
import CairnFrame
@_spi(Testing) import CairnHost
import CairnRender

/// Real linked windows, file service and AppKit command routes. Only the
/// picker, question and recent-items store are replaced.
@MainActor final class Choices: DocumentPresentation {
    var recentURLs: [URL] = []
    var failures: [DocumentFailure] = []
    var picks: [ObjectIdentifier: (String?, (URL?) -> Void)] = [:]
    var questions: [ObjectIdentifier: (DocumentChoice?) -> Void] = [:]
    func noteRecent(_ url: URL) {
        recentURLs.removeAll { $0 == url }
        recentURLs.insert(url, at: 0)
    }
    func report(_ failure: DocumentFailure, in window: NSWindow?) { failures.append(failure) }
    func pick(in window: NSWindow?, suggestion: String?,
              reply: @escaping @MainActor (URL?) -> Void) -> () -> Void {
        let id = ObjectIdentifier(window!)
        picks[id] = (suggestion, reply)
        return { [self] in picks[id] = nil; reply(nil) }
    }
    func confirm(in window: NSWindow, name: String,
                 reply: @escaping @MainActor (DocumentChoice?) -> Void) -> () -> Void {
        let id = ObjectIdentifier(window)
        questions[id] = reply
        return { [self] in questions[id] = nil; reply(nil) }
    }
}

@MainActor func pump(_ message: String, line: Int = #line, until ready: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(12)
    while !ready() {
        if Date() > deadline { throw SaveCheck.Failure("line \(line) timeout · \(message)") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    }
}

@MainActor extension DocumentWindow {
    var key: ObjectIdentifier { ObjectIdentifier(window!) }
    var shown: Frame { view.shown!.frame }
    var text: String? { shown.textInput?.text }
    func has(_ label: String) -> Bool { shown.ax.contains { $0.label == label } }
    func cell(_ k: UInt32) -> String? { shown.ax.first { $0.control == .init(claim: 16, key: k) }?.value }
    func drain(line: Int = #line) throws {
        try pump("drain \(id)", line: line) { settled || faulted }
        try SaveCheck.require(!faulted && !window.isVisible && !window.isKeyWindow, "unsafe or stopped window")
    }
    func input(_ events: Event...) throws { engine.send(events); try drain() }
    func shortcut(_ letter: String, shift: Bool = false, line: Int = #line) throws {
        let codes: [String: UInt16] = ["a": 0, "s": 1, "n": 45, "o": 31, "w": 13, "z": 6, "r": 15]
        let char = shift ? letter.uppercased() : letter
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command,.shift] : .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: codes[letter]!)!
        try SaveCheck.require(NSApp.mainMenu!.performKeyEquivalent(with: event), "line \(line) key \(char)")
    }
    func toolbar(_ claim: UInt32) throws {
        guard let b = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "^\(claim)" })?.view as? NSButton,
              b.isEnabled else { throw SaveCheck.Failure("toolbar ^\(claim)") }
        b.performClick(nil)
    }
    func snap(_ name: String) throws {
        try drain()
        try ToolbarCheck.capture(window, shown, "document-" + name)
        let url = ToolbarCheck.captureDirectory.appendingPathComponent("document-\(name)-1x.png")
        try Renderer().image(shown, scale: 1).writePNG(to: url)
    }
    func click(_ claim: UInt32, _ key: UInt32 = 0) throws {
        guard let r = shown.ax.first(where: { $0.control?.claim == claim && ($0.control!.key % 256) == key })?.rect
        else { throw SaveCheck.Failure("missing control ^\(claim)#\(key)") }
        let p = Point(x: r.x + r.w/2, y: r.y + r.h/2)
        try input(.pointerHover(p), .pointerDown(p, .primary, clicks: 1, Mods()), .pointerUp(p,.primary,Mods()))
    }
}

@MainActor final class DocumentCheck {
    let choices = Choices()
    let host: DocumentCoordinator
    let dir: URL
    let check = SaveCheck.require
    private init(_ config: CairnDocumentApp.Config, _ dir: URL) {
        self.dir = dir
        host = DocumentCoordinator(offscreen: config, presentation: choices)
        NSApp.delegate = host
    }

    static func privateHome() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["HOME"], path == env["CFFIXED_USER_HOME"], path == env["TMPDIR"],
              path == FileManager.default.currentDirectoryPath else { throw SaveCheck.Failure("private home") }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        // Foundation can shorten /private/var back to /var when resolving URLs.
        // Keep the getcwd spelling checked above and let the store enforce O_NOFOLLOW_ANY.
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard attrs[.posixPermissions] as? Int == 0o700 else { throw SaveCheck.Failure("home mode") }
        return root
    }

    static func run(_ app: LeanApp, _ size: Size, packaged: Bool = false) -> Int32 {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try SaveCheck.require(NSApp.activationPolicy() == .prohibited, "activation")
            // The system temporary directory can start with the /var symlink.
            // Use the harness's literal private parent for the no-follow store.
            let parent = ProcessInfo.processInfo.environment["WORKSHEET_OFFSCREEN"] == "1"
                ? try privateHome() : FileManager.default.temporaryDirectory
            let dir = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            if packaged {
                let store = RecoveryCheck("empty", dir, dir)
                let config = worksheet(app, size, recovery: store.config())
                try DocumentCheck(config, dir).review(config, store)
                try SaveCheck.require(try store.issues.isEmpty && store.offers.isEmpty && store.files().isEmpty,
                                      "unexpected recovery item or warning after review")
                print("worksheet app PASS")
            } else {
                try DocumentCheck(worksheet(app, size), dir).exercise()
            }
            print("worksheet documents PASS")
            return 0
        } catch {
            print("worksheet documents failed · \(error)")
            return 1
        }
    }

    func focus(_ d: DocumentWindow) throws {
        if let old = host.main, old !== d {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: old.window)
            old.window.resignMain()
        }
        d.window.becomeMain()
        host.select(d)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: d.window)
        try check(d.window.makeFirstResponder(d.view) && host.main === d, "main responder")
    }
    func installed(_ known: [DocumentWindow]) throws -> DocumentWindow {
        var next: DocumentWindow?
        try pump("missing window") {
            next = self.host.documents.values.first { d in d.window != nil && !known.contains { $0 === d } }
            return next != nil
        }
        let d = next!
        try focus(d)
        try d.drain()
        return d
    }
    func picker(_ d: DocumentWindow, save: Bool = true) throws -> (URL?) -> Void {
        try pump("picker") { self.choices.picks[d.key] != nil }
        let (suggestion, answer) = choices.picks.removeValue(forKey: d.key)!
        try check(save == (suggestion != nil) && (!save || suggestion!.hasSuffix(".sheet")), "panel suggestion")
        return answer
    }
    func question(_ d: DocumentWindow) throws -> (DocumentChoice?) -> Void {
        try pump("close question") { self.choices.questions[d.key] != nil }
        return choices.questions.removeValue(forKey: d.key)!
    }
    func item(_ title: String, in heading: String = "File") throws -> NSMenuItem {
        let m = NSApp.mainMenu!.items.first { $0.submenu?.title == heading }?.submenu
        m?.update()
        guard let item = m?.item(withTitle: title) else {
            throw SaveCheck.Failure("missing \(title) in \(m?.items.map(\.title) ?? [])")
        }
        return item
    }
    func choose(_ title: String, in heading: String = "File") throws {
        let it = try item(title, in: heading)
        try check(it.isEnabled, "disabled \(title)")
        it.menu!.performActionForItem(at: it.menu!.index(of: it))
    }

    func exercise() throws {
        try ranges()
        host.newDocument()
        let a = try installed([])
        try check(a.window.title == "Untitled" && !a.window.isDocumentEdited, "new state")
        try SaveCheck.neutral(a.shown)
        try a.click(16, 19)
        try a.snap("blank")
        try selectAll(a)
        try a.shortcut("n", shift: true)
        try a.drain()
        try check(host.documents.count == 1 && a.has("Sheet 2"), "Insert Sheet created a document")
        try a.input(.paste("Item\tCount\nBirch\t12\nElm\t8\nTotal\t=SUM(B2:B3)"))
        try a.shortcut("n")
        let b = try installed([a])
        try a.drain()
        try check(a.engine !== b.engine && b.text == "" && !b.window.isDocumentEdited, "shared engine")
        try b.input(.paste("27"))
        let x = dir.appendingPathComponent("Inventory.sheet")
        let folder = dir.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let y = folder.appendingPathComponent(x.lastPathComponent)
        try a.toolbar(59)
        try b.shortcut("s")
        let first = try picker(a), second = try picker(b)
        second(y)
        first(x)
        try a.drain()
        try b.drain()
        let original = try Data(contentsOf: x), other = try Data(contentsOf: y)
        try check(a.window.representedURL == x && b.window.representedURL == y && original != other &&
                  original.first == 4 && other.first == 4 && Set(choices.recentURLs) == [x, y], "wrong document saved")
        try check(try !item("Save").isEnabled && item("Save As…").isEnabled && item("Reopen").isEnabled, "clean validation")
        print("documents · two first saves, different windows and equal filenames")
        try focus(a)
        try a.click(16, 10)
        try a.snap("saved")
        try a.input(.insertText("12345"), .selectAll)
        try a.snap("active")
        try focus(b)
        try a.snap("inactive")
        try check(a.text == "12345" && a.window.isDocumentEdited && !b.window.isDocumentEdited, "lost draft")
        try b.shortcut("s", shift: true)
        let cancel = try picker(b)
        host.quit()
        try pump("Quit declined while choosing") {
            self.host.attempt == nil && a.settled && b.view.shown?.throughSeq == b.engine.lastSeq
        }
        try ToolbarCheck.capture(b.window, b.shown, "document-blocked-quit")
        try check(!a.committed && !b.committed && a.text == "12345" &&
                  b.has("Saving… · Quit again when done"), "missing retry after Quit with pending Save As")
        cancel(nil)
        try b.drain()
        try check(b.window.representedURL == y && b.has("Save cancelled") && a.text == "12345", "cancel retargeted")
        try focus(a)
        try a.input(.key(.escape, Mods()))
        try choose("Save As…")
        let copy = dir.appendingPathComponent("Copy.sheet")
        try picker(a)(copy)
        try a.drain()
        let bytes = try Data(contentsOf: copy)
        try check(a.window.representedURL == copy && !bytes.isEmpty && bytes.first == 4 &&
            !a.window.isDocumentEdited && choices.recentURLs.first == copy, "clean Save As")
        let alias = dir.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let duplicate = alias.appendingPathComponent("Inventory.sheet")
        for url in [copy, duplicate, x] {
            try choose("Save As…")
            try picker(a)(url)
            try a.drain()
            try check(try a.window.representedURL == copy && Data(contentsOf: x) == original &&
                Data(contentsOf: y) == other && Data(contentsOf: copy) == bytes && choices.recentURLs.first == copy,
                "rebound on conflict")
        }
        try check(a.has("File exists · Choose a new name") && a.has("Current file unchanged") &&
                  !a.has("Saved") && !a.has("All changes saved"), "missing or contradictory conflict feedback")
        try a.snap("conflict")
        try a.toolbar(11)
        try a.drain()
        try choose("Save As…")
        try picker(a)(x)
        try a.drain()
        try check(a.has("Current file unchanged") && a.has("File exists · Choose a new name"), "hidden conflict")
        try a.snap("conflict-closed")
        try a.input(.paste("18"))
        try choose("Save As…")
        try picker(a)(x)
        try a.drain()
        try check(a.has("Unsaved changes") && a.has("File exists · Choose a new name") &&
                  !a.has("Saved") && !a.has("All changes saved") && a.window.isDocumentEdited, "dirty conflict")
        try a.snap("conflict-dirty")
        try a.toolbar(11)
        try a.drain()
        try check(!a.has("Saved") && !a.has("All changes saved") && a.has("File exists · Choose a new name"), "visible dirty conflict")
        try a.snap("conflict-dirty-info")
        try choose("Save As…")
        try picker(a)(nil)
        try a.drain()
        try check(a.has("Save cancelled") && a.cell(10) == "18" && a.window.representedURL == copy, "cancel")
        let retry = dir.appendingPathComponent("Retry.sheet")
        try choose("Save As…")
        try picker(a)(retry)
        try a.drain()
        try check(try a.window.representedURL == retry && !a.window.isDocumentEdited &&
                  Data(contentsOf: retry) != bytes && Data(contentsOf: x) == original &&
                  Data(contentsOf: copy) == bytes, "retry or existing file changed")
        try a.shortcut("z")
        try a.drain()
        try a.shortcut("s")
        try a.drain()
        try check(a.cell(10) == "12" && !a.window.isDocumentEdited, "restore original value")
        try a.shortcut("o")
        let duplicateChoice = try picker(a, save: false)
        a.window.performClose(nil)
        try pump("pending Open during close") { self.host.attempt == nil && a.has("Finish opening before closing") }
        duplicateChoice(duplicate)
        try a.drain()
        try check(host.main === b && host.documents.count == 2 && a.has("Already open"), "duplicate focus")
        try focus(a)
        try choose("Open…")
        try picker(a, save: false)(nil)
        try a.drain()
        try check(a.has("Open cancelled"), "picker cancellation")
        try rejectedOpens(a, b, original)
        try clipboard(a, b)
        try drafts(a, b)
        try closing(a, b)
    }
}

private extension DocumentCheck {
    func rejectedOpens(_ a: DocumentWindow, _ b: DocumentWindow, _ good: Data) throws {
        let file = dir.appendingPathComponent("Review.sheet")
        let recent = choices.recentURLs
        for (data, reason) in [(Data([5,0]), DocumentFailure.unsupported), (Data([4,0]), .unaccepted),
                               (Data([1,0,0,0,0] + Array(repeating: 128, count: 600)), .tooLarge),
                               (Data(count: Int(workbookLimits().file) + 1), .tooLarge)] {
            try data.write(to: file)
            host.application(NSApp, open: [file])
            try pump("native rejection") { !self.choices.failures.isEmpty && self.host.documents.count == 2 }
            try check(try choices.failures.removeFirst() == reason && Data(contentsOf: file) == data &&
                      choices.recentURLs == recent, "rejected file changed, installed or wrong reason")
            try a.shortcut("o")
            try picker(a, save: false)(file)
            try a.drain()
            try check(choices.recentURLs == recent && host.documents.count == 2 && choices.failures.isEmpty &&
                a.has(reason == .unsupported ? "Unsupported version · Try a newer app" :
                      reason == .tooLarge ? "File too large · Choose another" : "Invalid workbook · Try another copy"),
                "origin feedback")
        }
        try FileManager.default.removeItem(at: file)
        try choose("Open…")
        try picker(a, save: false)(file)
        try a.drain()
        try check(a.has("Check the file and permissions") && choices.recentURLs == recent, "missing read")
        try good.write(to: file)
        host.application(NSApp, open: [file, file])
        let c = try installed([a,b])
        try check(c.window.representedURL == file && c.cell(10) == "12" &&
                  host.documents.count == 3 && choices.recentURLs.first == file, "retry after repair")
        try c.shortcut("w")
        try pump("clean close") { c.committed }
        try focus(a)
        let v1 = Data([1,0,0,0,0,2,1] + Array(repeating: 0, count: 126))
        try v1.write(to: file, options: .atomic)
        guard let menu = try item("Open Recent").submenu,
              let index = menu.items.firstIndex(where: { $0.representedObject as? URL == file })
        else { throw SaveCheck.Failure("Open Recent") }
        menu.performActionForItem(at: index)
        let d = try installed([a,b])
        try check(d !== c && d.cell(1) == "-1" && d.cell(2) == "0" && d.cell(3) == "", "stale recent")
        try d.input(.paste("23"))
        try choose("Close")
        try question(d)(.discard)
        try pump("discard") { d.committed }
        try check(try Data(contentsOf: file) == v1, "discard rewrote v1")
        print("documents · typed open errors, immediate repair, duplicate, recent with new v1 bytes")
    }

    func clipboard(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        try focus(a)
        try a.click(16, 10)
        try b.click(16, 2)
        let board = a.view.pasteboard
        try check(board.name == b.view.pasteboard.name, "private board")
        board.clearContents()
        try check(board.setString("stale", forType: .string), "board")
        a.view.doCommand(by: #selector(NSText.copy(_:)))
        try check(NSApp.sendAction(#selector(NSText.paste(_:)), to: b.view, from: nil), "cross-window Paste")
        b.view.doCommand(by: #selector(NSText.cut(_:)))
        try check(NSApp.sendAction(#selector(NSText.paste(_:)), to: a.view, from: nil), "Paste back")
        try a.drain()
        try b.drain()
        try check(a.cell(10) == "12" && b.cell(2) == "" && board.string(forType: .string) == "12\n", "ordered selectors")
        var effects: [String] = []
        a.view.effectHook = { effect in
            if case let .setClipboard(text) = effect { effects.append(text) }
            return true
        }
        try a.input(.copy, .surface(place: 1, .copy), .cut, .surface(place: 1, .copy))
        try check(effects == ["12\n","12\n","12\n","\n"] && a.cell(10) == "", "raw split lost effect \(effects)")
        try a.shortcut("z")
        try a.drain()
        try check(a.cell(10) == "12", "undo cut")
        print("documents · ordered cross-window clipboard, raw split and undo")
    }

    func drafts(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        try focus(a)
        try a.shortcut("s")
        try a.drain()
        try a.click(16, 3)
        let nr = NSRange(location: NSNotFound, length: 0)
        a.view.setMarkedText("界", selectedRange: NSRange(location: 1, length: 0), replacementRange: nr)
        try a.drain()
        let prior = a.shown.textInput
        let huge = String(repeating: "私", count: 342)
        a.view.setMarkedText(huge, selectedRange: NSRange(location: 0, length: 1),
                             replacementRange: NSRange(location: 0, length: 1))
        try a.drain()
        guard let refusal = a.view.shadowDivergences.last else { throw SaveCheck.Failure("no IME refusal") }
        try check(a.shown.textInput == prior && a.text == "界" && a.view.hasMarkedText() &&
                  a.view.textShadow.state == prior.map(FieldState.init) && refusal.expected?.marked == 0..<342 &&
                  refusal.expected?.text == "" && refusal.actual?.text == "" &&
                  !refusal.description.contains("私") && !refusal.description.contains("界"), "IME loss or diagnostic leak")
        a.view.insertText("19", replacementRange: nr)
        try a.drain()
        try check(a.text == "19", "retry")
        try a.shortcut("z")
        try a.drain()
        try a.input(.key(.escape, Mods()))
        try a.input(.insertText("=1"))
        let start = a.shown.textInput
        try a.input(.paste(String(repeating: "9", count: 100_000)))
        try check(a.shown.textInput == start, "oversize paste")
        try a.input(.insertText(String(repeating: "4", count: 1021)), .insertText("3"), .insertText("5"))
        try check(a.text == "=1" + String(repeating: "4", count: 1021) + "3", "cumulative growth")
        try a.input(.selectAll, .insertText("7"), .key(.enter, Mods()))
        try a.shortcut("s")
        try a.drain()
        try check(a.cell(3) == "7" && !a.window.isDocumentEdited, "save after limit")
        try a.click(16, 1)
        let extend = Mods(shift: true)
        try a.input(.key(.right, extend), .key(.down, extend), .key(.down, extend))
        try choose("Table", in: "Insert")
        try a.drain()
        a.window.setContentSize(NSSize(width: 864, height: 580))
        try a.input(.resize(.init(w: 864, h: 580)))
        try a.click(53)
        try a.input(.selectAll, .insertText("   "))
        try choose("Close")
        try question(a)(.save)
        try pump("invalid name close") { self.host.attempt == nil && a.settled }
        try check(!a.committed && a.text == "   " && a.shown.textInput?.control.claim == 54, "invalid draft lost")
        try check(a.has("Choose a name with visible text"), "name guidance")
        try a.snap("small")
        try a.input(.selectAll, .insertText("Trees"))
        try a.snap("rename")
        try a.input(.key(.enter, Mods()))
        try check(a.has("Trees"), "rename retry")
        try a.snap("items")
        try focus(b)
        try b.input(.paste("82"))
        print("documents · metadata-only IME refusal, retry, large paste, cumulative limit, invalid table name")
    }

    func closing(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        let url = a.window.representedURL!, other = b.window.representedURL!
        let x = try Data(contentsOf: url), y = try Data(contentsOf: other)
        try focus(a)
        try a.shortcut("w")
        try question(a)(nil)
        try pump("cancel close") { self.host.attempt == nil && a.settled }
        try check(!a.committed && a.window.isDocumentEdited && a.has("Close cancelled"), "Close ignored Cancel")
        try a.shortcut("n")
        let c = try installed([a,b])
        try c.input(.insertText("734"))
        try c.shortcut("w")
        try question(c)(.save)
        try picker(c)(nil)
        try pump("cancel destination") { self.host.attempt == nil && c.settled }
        try check(c.text == "734" && c.window.isDocumentEdited && !c.committed, "close picker lost draft")
        try c.shortcut("w")
        try question(c)(.save)
        let target = dir.appendingPathComponent("Entry.sheet")
        try picker(c)(target)
        try pump("first save close") { c.committed }
        host.open(target)
        let reopened = try installed([a,b])
        try check(reopened.cell(1) == "734", "draft not saved on close")
        try reopened.shortcut("w")
        try pump("close saved") { reopened.committed }

        host.quit()
        try question(a)(.discard)
        let cancel = try question(b)
        try pump("provisional vote") { a.frame?.vote?.decision == .accept }
        try check(!a.committed && !b.committed, "early close")
        cancel(nil)
        try pump("quit cancelled") { self.host.attempt == nil && a.settled && b.settled }
        try check(try a.window.isDocumentEdited && b.window.isDocumentEdited && !a.committed && !b.committed &&
                  Data(contentsOf: url) == x && Data(contentsOf: other) == y, "provisional discard")
        host.quit()
        let saveB = try question(b), saveA = try question(a)
        saveA(.save)
        saveB(.save)
        try pump("quit writes") { self.host.finished }
        try check(try host.quitCommitted && a.committed && b.committed && Data(contentsOf: url) != x &&
                  Data(contentsOf: other) != y && choices.failures.isEmpty, "Quit lost a write")
        print("documents · cancelled close and first save, saved live draft, Quit veto then two committed saves")
    }
}
