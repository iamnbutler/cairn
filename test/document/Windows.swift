// Offscreen only. This executable has no live entry point or launch flags.
import AppKit
import CLean
import CairnFrame
@_spi(Testing) @testable import CairnHost
import Synchronization

private final class Counter: Sendable {
    let value = Mutex(0)
}

private func require(_ pass: Bool, _ reason: String, line: Int = #line) {
    guard !pass else { return }
    FileHandle.standardError.write(Data("windows:\(line): \(reason)\n".utf8))
    exit(2)
}

@MainActor private final class Panels: DocumentPresentation {
    var recentURLs: [URL] = []
    var failures: [DocumentFailure] = []
    var confirmations: [ObjectIdentifier: (DocumentChoice?) -> Void] = [:]
    var picks: [ObjectIdentifier: (URL?) -> Void] = [:]
    var dismissed = 0
    var notices: [Bool] = []
    var dismissNotice: (() -> Void)?
    func explainBlockedQuit(stopped: Bool, dismissed: @escaping @MainActor () -> Void) {
        notices.append(stopped)
        dismissNotice = dismissed
    }
    func noteRecent(_ url: URL) { recentURLs.append(url) }
    func report(_ failure: DocumentFailure, in window: NSWindow?) { failures.append(failure) }
    func pick(in window: NSWindow?, suggestion: String?,
              reply: @escaping @MainActor (URL?) -> Void) -> () -> Void {
        let id = ObjectIdentifier(window!)
        picks[id] = reply
        return { [self] in dismissed += 1; picks[id] = nil; reply(nil) }
    }
    func confirm(in window: NSWindow, name: String,
                 reply: @escaping @MainActor (DocumentChoice?) -> Void) -> () -> Void {
        let id = ObjectIdentifier(window)
        confirmations[id] = reply
        return { [self] in dismissed += 1; confirmations[id] = nil; reply(nil) }
    }
}

@MainActor private func until(_ reason: String, line: Int = #line, _ ready: () -> Bool) {
    let end = Date().addingTimeInterval(6)
    while !ready() {
        require(Date() < end, reason, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    }
}

@MainActor private extension DocumentWindow {
    var text: String { view.shown?.frame.textInput?.text ?? "<unfocused>" }
    var identity: ObjectIdentifier { ObjectIdentifier(window!) }

    func settle(line: Int = #line) {
        until("session \(id) failed to drain", line: line) {
            view.shown?.throughSeq == engine.lastSeq && view.shown?.version == engine.latest?.version
        }
    }

    func key(_ character: String, command: Bool = true) -> NSEvent {
        let codes: [String: UInt16] = ["q": 12, "z": 6, "s": 1, "b": 11, "n": 45, "o": 31]
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character,
            isARepeat: false, keyCode: codes[character] ?? 0)!
    }

    func type(_ c: String) { window.firstResponder?.keyDown(with: key(c, command: false)) }

    func command(_ c: String, line: Int = #line) {
        require(NSApp.mainMenu!.performKeyEquivalent(with: key(c)), "unhandled Cmd-\(c)", line: line)
    }

    func choose(_ claim: UInt32) {
        engine.send([.menuSelect(place: 9301, .init(claim: claim))])
    }

    func click() {
        let p = view.convert(NSPoint(x: 3, y: 15), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: hostNow(),
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: 1)!
            if type == .leftMouseDown { view.mouseDown(with: e) } else { view.mouseUp(with: e) }
        }
    }
}

@MainActor @main private struct Windows {
    static let panels = Panels()
    nonisolated static let fault = Mutex(false)
    static let app = LeanApp(module: runtime_initialize_cairn_Cairn_DocumentTest,
        initialize: { cairn_app_init($0, $1, $2) }, step: { cairn_app_step($0, $1) },
        frame: { s in
            let result = cairn_app_frame(s)!
            if fault.withLock({ $0 }) {
                // A valid header with a bad output request count. The reader
                // must fault this incarnation, never retry its input.
                var bytes = LeanRuntime.withBytes(result) { Array($0) }
                if bytes[8] == 6 {
                    // Short title, edited flag and no binding in this fixture.
                    let vote = 20 + Int(bytes[16]) + 2
                    let count = vote + 1 + (bytes[vote] == 0 ? 0 : 11)
                    bytes[count] = 1
                    bytes[count + 1] = 16
                }
                return LeanRuntime.bytes(bytes)
            }
            return result
        }, codec: FrameV1Codec())
    static let toolbar = NativeToolbar(identifier: "Cairn.Commands", items: [
        .command(.init(claim: 9309), symbol: "arrow.uturn.backward"),
        .command(.init(claim: 9304), symbol: "square.and.arrow.down")
    ], initialDisplayMode: .iconOnly)
    static let config = CairnDocumentApp.Config(title: "Line", size: .init(w: 480, h: 220),
        app: app, limits: .init(file: 1024, recovery: 2048), toolbar: toolbar)
    static let host = DocumentCoordinator(offscreen: config, presentation: panels)
    static var menu: NSMenu { NSApp.mainMenu! }

    static func document(_ id: UInt64) -> DocumentWindow {
        until("missing window \(id)") { host.documents[id]?.window != nil }
        let d = host.documents[id]!
        d.settle()
        require(!d.window.isVisible && !d.window.isKeyWindow && d.id == d.frame?.session, "unsafe presentation")
        return d
    }

    static func focus(_ d: DocumentWindow) {
        if let old = host.main, old !== d {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: old.window)
            old.window.resignMain()
        }
        d.window.becomeMain()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: d.window)
        require(d.window.makeFirstResponder(d.view) && d.window.firstResponder === d.view, "responder")
        require(host.main === d, "main window routing")
    }

    static func item(_ heading: String, _ title: String) -> NSMenuItem {
        guard let m = menu.items.first(where: { $0.submenu?.title == heading })?.submenu else {
            require(false, "missing \(heading)"); fatalError()
        }
        m.update()
        guard let item = m.items.first(where: { $0.title == title }) else {
            require(false, "missing \(title) in \(m.items.map(\.title))"); fatalError()
        }
        return item
    }

    static func validate(_ d: DocumentWindow, undo: Bool) {
        let titles = menu.items.compactMap { $0.submenu?.title }
        require(titles.dropFirst().prefix(4) == ["File", "Edit", "View", "Window"], "order \(titles)")
        require(item("Edit", "Undo").isEnabled == undo, "stale menu")
        require(item("Edit", "Copy").keyEquivalent == "c", "stock command lost")
        require(item("View", "Late").isEnabled, "View lost")
        let toolbar = d.window.toolbar!
        require(toolbar.displayMode == .iconOnly && !toolbar.autosavesConfiguration, "toolbar config")
        toolbar.validateVisibleItems()
        require(toolbar.items[0].isEnabled == undo, "stale toolbar")
    }

    static func exercise(_ a: DocumentWindow, _ b: DocumentWindow) {
        let installed = menu
        focus(a)
        let staleClose = item("File", "Close")
        var plain = a.view.shown!.frame
        plain.surfaces.removeAll { $0.kind == .menuBar }
        a.surfaces.apply(plain)
        host.menus.update(a)
        require(item("Window", "Close").keyEquivalent == "w", "window without a bar lost Close")
        a.surfaces.apply(a.view.shown!.frame)
        host.menus.update(a)
        focus(b)
        focus(a)
        _ = NSApp.sendAction(staleClose.action!, to: staleClose.target, from: staleClose)
        require(host.attempt == nil && item("File", "Close") !== staleClose, "retained Close targeted new owner")
        require(a.engine !== b.engine && a.engine.world.images !== b.engine.world.images, "aliased sessions")
        for _ in 0..<4 {
            focus(a)
            validate(a, undo: false)
            a.type("a")
            a.command("z")
            a.settle()
            require(a.text == "", "queued Undo \(a.text)")
            let held = item("View", "Late")
            let target = held.target as! MenuBarHost
            let event = a.key("z")
            focus(b)
            b.type("b")
            b.settle()
            validate(b, undo: true)
            target.choose(held)
            require(!menu.performKeyEquivalent(with: event), "foreign key accepted")
            b.command("z")
            b.settle()
            require(a.text.isEmpty && b.text.isEmpty, "wrong session")
            focus(a)
            target.choose(held)
            a.settle()
            require(a.text.isEmpty && menu === installed, "stale menu callback or menu replacement")
        }
        print("windows: installed File/Edit/View, negative stale item + key, queued Undo, repeated A/B switches")
    }

    static func main() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        require(application.activationPolicy() == .prohibited, "activation policy")
        application.delegate = host
        host.newDocument()
        let a = document(1)
        a.command("n")
        let b = document(2)
        exercise(a, b)
        geometry(a, b)
        try operations(a, b)
        try adverse(a, b)
        try failedOpen(a, b)
        composition()
        try declinedBinding()
        try duplicateOpen()
        try reopenAfterClose()
        barriers()
        quit(a, b)
        cleanQuit()
        try "pass".write(toFile: "windows.pass", atomically: true, encoding: .utf8)
    }
}

private extension Windows {
    static func geometry(_ a: DocumentWindow, _ b: DocumentWindow) {
        for d in [a, b, a] {
            focus(d)
            let w = d.window!
            let size = d === b ? NSSize(width: 530, height: 250) : w.contentMinSize
            w.setContentSize(size)
            d.settle()
            let top = w.frame.maxY
            let rect = d.view.shown!.frame.textInput!.rect
            let toggle = item("View", "Hide Toolbar")
            require(toggle.target === w, "wrong toolbar owner")
            for hidden in [true, false, true, false] {
                let m = toggle.menu!
                m.update()
                m.performActionForItem(at: m.index(of: toggle))
                d.settle()
                require(w.toolbar!.isVisible != hidden && d.view.bounds.size == size &&
                        w.frame.maxY == top && w.contentLayoutRect.size == size &&
                        w.firstResponder === d.view && d.view.shown?.frame.textInput?.rect == rect,
                        "toolbar drift at \(size)")
            }
        }
        a.click()
        a.type("a")
        a.settle()
        let before = a.view.shown!.frame.textInput!
        focus(b)
        a.settle()
        let inactive = a.view.shown!.frame
        require(inactive.textInput == before && !inactive.draws.contains {
            if case .rect(let r, _, _, _) = $0 { r == before.caret } else { false }
        }, "inactive caret or changed IME geometry")
        focus(a)
        a.engine.send([.selectAll])
        a.settle()
        let selection = a.view.shown!.frame.textInput
        focus(b)
        a.settle()
        require(a.view.shown!.frame.textInput == selection && a.view.shown!.frame.draws.contains {
            if case .rect(_, let c, _, _) = $0 { c == Color(r: 128, g: 128, b: 128, a: 77) } else { false }
        }, "inactive selection")
        let board = a.view.pasteboard
        board.clearContents()
        board.setString("9988", forType: .string)
        require(board.name == b.view.pasteboard.name, "different boards")
        require(NSApp.sendAction(#selector(NSText.copy(_:)), to: a.view, from: nil), "Copy")
        b.click()
        require(NSApp.sendAction(#selector(NSText.paste(_:)), to: b.view, from: nil), "Paste")
        b.engine.send([.selectAll])
        require(NSApp.sendAction(#selector(NSText.cut(_:)), to: b.view, from: nil), "Cut")
        require(NSApp.sendAction(#selector(NSText.paste(_:)), to: a.view, from: nil), "Paste back")
        a.settle()
        b.settle()
        require(a.text == "a" && b.text.isEmpty && board.string(forType: .string) == "a", "clipboard order")
        let held = a.view.mirror.byKey["^9302"]!
        a.engine.send([.pointerExit])
        require(!held.accessibilityPerformPress(), "admitted stale AX")
        focus(a)
        a.settle()
        require(held.accessibilityPerformPress(), "current AX refused")
        a.settle()
        validate(a, undo: true)
        print("windows: minimum-size toolbar, click, AX freshness, inactive selection, shared private clipboard")
    }

    static func pick(_ d: DocumentWindow) -> (URL?) -> Void {
        until("missing picker") { panels.picks[d.identity] != nil }
        return panels.picks.removeValue(forKey: d.identity)!
    }

    static func confirm(_ d: DocumentWindow) -> (DocumentChoice?) -> Void {
        until("missing confirmation \(d.id)") { panels.confirmations[d.identity] != nil }
        return panels.confirmations.removeValue(forKey: d.identity)!
    }

    static func operations(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let path = root.appendingPathComponent("Line.test")
        let stale = root.appendingPathComponent("Retired.test")
        let folder = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let invalid = folder.appendingPathComponent(path.lastPathComponent)
        a.engine.send([.key(.enter, Mods())])
        a.command("s")
        let save = pick(a)
        focus(b)
        save(path)
        save(stale)
        until("promotion") { a.frame?.binding == 4 && a.frame?.edited == false }
        require(panels.recentURLs == [path] && a.window.title == path.lastPathComponent &&
                !FileManager.default.fileExists(atPath: stale.path), "bad binding")
        require(try String(contentsOf: path, encoding: .utf8) == "a", "saved wrong view")
        b.command("o")
        pick(b)(path)
        until("owned Open didn't select existing") { host.main === a }
        require(host.documents.count == 2, "duplicate owner")
        try Data([255]).write(to: invalid)
        host.open(invalid)
        until("did not reject invalid open") { panels.failures == [.unaccepted] }
        require(panels.recentURLs == [path], "invalid recent")
        // The two failed opens consumed incarnations 3 and 4.
        try "live".write(to: invalid, atomically: true, encoding: .utf8)
        host.open(invalid)
        let other = document(5)
        require(other.text == "live" && panels.recentURLs == [path, invalid], "accepted open")
        let recents = item("File", "Open Recent").submenu!
        require(Set(recents.items.map(\.title)) == Set([path.path, invalid.path]), "ambiguous recents")
        require(a.window.representedURL == path && other.window.representedURL == invalid &&
                a.window.title == other.window.title, "same basename confused authority")
        other.choose(9304)
        pick(other)(nil)
        other.settle()
        require(other.window.representedURL == invalid && panels.recentURLs == [path, invalid],
                "cancel changed identity")
        // Run the live policy over inert success handlers. Even if
        // offscreen blocks everything, a missing live denial fails here.
        let inert = Handlers(table: Handlers.standard.table.mapValues { _ in { _, reply in reply(.done) } })
        let live = DocumentWindow.handlers(inert, offscreen: false)
        for handlers in [live, other.engine.world.handlers] {
            for request in [Request.writeFile(path: path.path, data: [0]), .readFile(path: path.path),
                            .listDir(path: folder.path), .makeDir(path: folder.path),
                            .appendFile(path: path.path, data: [1]), .deleteFile(path: path.path)] {
                let denied = Mutex(false)
                handlers.table[request.kindCode]!(request) { result in
                    if case .failed(.denied, _) = result { denied.withLock { $0 = true } }
                }
                require(denied.withLock { $0 }, "ordinary file operation did not terminate with denial")
            }
        }
        live.table[2]!(.playSound(name: "unused")) { require($0 == .done, "non-file handler changed") }
        require(try String(contentsOf: path, encoding: .utf8) == "a", "ordinary file effect bypassed owner")
        // No device or file access. An ordinary World reply bigger than
        // the document envelope still owes its original id one answer.
        let calls = Counter()
        other.engine.world.handlers.table[0] = { _, reply in
            calls.value.withLock { $0 += 1 }
            reply(.bytes(Array(repeating: 17, count: DocumentLimits.envelope)))
        }
        other.choose(9310)
        until("missing correlated failure") {
            other.frame?.frame.surfaces.last?.status.menu.contains { $0.label == "Errors 1" } == true
        }
        require(calls.value.withLock { $0 } == 1 && other.engine.acceptsInput, "retried handler or stopped")
        other.window.performClose(nil)
        afterVote(other, hover: true)
        until("clean close") { other.committed && other.view.isShutDown }
        focus(b)
        b.type("b")
        b.settle()
        require(b.text == "b" && !b.view.isShutDown, "surviving window")
        b.window.performClose(nil)
        confirm(b)(.save)
        until("save picker") { panels.picks[b.identity] != nil }
        let obsolete = panels.picks[b.identity]!
        b.window.performClose(nil)
        let decline = confirm(b)
        require(panels.dismissed > 0, "obsolete picker still up")
        obsolete(stale)
        decline(nil)
        until("ordinary decline") { host.attempt == nil }
        b.settle()
        require(!FileManager.default.fileExists(atPath: stale.path), "retired picker resurrected")
        print("windows: promoted Save As, collision, rejected then accepted Open, recents, close, obsolete picker")
    }

    static func quit(_ a: DocumentWindow, _ b: DocumentWindow) {
        focus(b)
        b.command("q")
        let no = confirm(b)
        until("no clean vote") { a.frame?.vote?.decision == .accept }
        no(nil)
        until("veto ignored") { host.attempt == nil }
        require(!host.quitCommitted && !a.committed && !b.committed, "partial close")
        focus(a)
        a.type("a")
        focus(b)
        b.type("b")
        a.settle()
        b.settle()
        require(a.text == "aa" && b.text == "bb", "stranded after veto")
        a.choose(9308)
        let discard = confirm(a)
        let cancel = confirm(b)
        discard(.discard)
        until("discard") { a.frame?.vote?.decision == .accept }
        cancel(nil)
        until("cancel after discard") { host.attempt == nil }
        require(a.frame?.edited == true && !a.committed, "discard was irreversible")
        host.quit()
        confirm(a)(.discard)
        let waitForB = confirm(b)
        until("missing provisional discard") { a.frame?.vote?.decision == .accept }
        a.engine.send([.insertText("new")])
        waitForB(.discard)
        until("new draft did not abort") { host.attempt == nil }
        require(!host.quitCommitted && a.engine.acceptsInput && b.engine.acceptsInput, "draft sealed")
        host.quit()
        confirm(a)(.discard)
        confirm(b)(.discard)
        afterVote(b, hover: true)
        until("retry did not quit") { host.finished }
        require(a.committed && b.committed && host.documents.isEmpty, "partial retry")
        print("windows: Cmd-Q dirty veto, both edited, Lean Quit withdrawn, successful atomic retry")
    }
}

private extension Windows {
    static func adverse(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        host.quit()
        let expired = confirm(b)
        host.newDocument()
        require(host.attempt == nil, "did not revoke on membership change")
        expired(.discard)
        host.quit()
        host.quit()
        require(host.attempt == nil && panels.notices == [false], "missing or duplicate startup explanation")
        panels.dismissNotice?()
        let broken = document(6)
        focus(b)
        host.quit()
        let stale = confirm(b)
        until("no clean vote from third window") { broken.frame?.vote?.decision == .accept }
        fault.withLock { $0 = true }
        broken.engine.send([.pointerExit])
        until("terminal fault") { broken.faulted && host.attempt == nil }
        fault.withLock { $0 = false }
        require(broken.engine.failure == .frame && !a.committed, "bad output retried or partially closed")
        stale(.discard)
        b.window.performClose(nil)
        let declineClose = confirm(b)
        let closing = host.attempt
        host.quit()
        host.quit()
        require(host.attempt == closing && closing?.scope == .window &&
                panels.notices == [false, true] && !broken.committed, "blocked Quit displaced close")
        panels.dismissNotice?()
        host.quit()
        require(panels.notices == [false, true, true], "notice not dismissible")
        panels.dismissNotice?()
        declineClose(nil)
        until("lost pending sheet reply") { host.attempt == nil }
        host.select(broken)
        let fallback = item("Window", "Close")
        require(fallback.isEnabled && fallback.keyEquivalent == "w", "stopped owner lost Close")
        fallback.menu!.performActionForItem(at: fallback.menu!.index(of: fallback))
        until("faulted document stuck") { host.documents[6] == nil }

        host.recover("Only a hint", bytes: [120])
        let d = document(7)
        require(d.frame?.binding == nil && d.window.representedURL == nil && d.frame?.edited == true, "recovery bound")
        d.settle()
        let marker = "private-marked-sentinel"
        let tooLong = marker + String(repeating: "x", count: 524288)
        d.view.setMarkedText(tooLong, selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        d.settle()
        let record = d.view.shadowDivergences.last
        require(d.text == "x" && !d.view.hasMarkedText() && record?.expected?.text == "" &&
                record?.actual?.text == "" && record?.expected?.marked?.count == tooLong.utf8.count &&
                record?.description.contains(marker) == false, "marked text leaked or failed to reconcile")
        let oversize = String(repeating: "j", count: DocumentLimits.envelope)
        var events = Array(repeating: Event.pointerExit, count: 4300)
        events += [.paste(oversize), .insertText("!")]
        d.engine.send(events)
        d.window.performClose(nil)
        d.settle()
        until("oversized paste left a close active") { host.attempt == nil }
        require(d.text.contains("!") && d.engine.failure == nil, "lost legal edit")
        d.engine.send([.selectAll, .paste(String(repeating: "x", count: 1025)), .key(.enter, Mods())])
        d.command("s")
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Small.test")
        pick(d)(path)
        until("refused write not released") {
            d.frame?.binding == nil && d.settled &&
            d.view.shown?.frame.surfaces.last?.status.menu.contains { $0.label == "Save As" && $0.enabled } == true
        }
        require(!FileManager.default.fileExists(atPath: path.path), "oversize write touched disk")
        // Revoke after selection but before the successful stage receipt
        // can reach Main. World must issue exactly one abandoned release.
        d.window.performClose(nil)
        confirm(d)(.save)
        let retired = pick(d)
        retired(path)
        host.quit()
        let cancel = confirm(b)
        cancel(nil)
        until("staged close did not abort") { host.attempt == nil }
        until("abandoned stage did not drain") {
            d.settled &&
            d.view.shown?.frame.surfaces.last?.status.menu.contains { $0.label == "Save As" && $0.enabled } == true
        }
        d.engine.send([.selectAll, .insertText("ok"), .key(.enter, Mods())])
        d.command("s")
        let duplicate = pick(d)
        duplicate(path)
        until("successful save following refusal") { d.frame?.edited == false }
        duplicate(nil)
        d.engine.send([.selectAll, .insertText("issued")])
        d.window.performClose(nil)
        confirm(d)(.save)
        // No Main pumping until Lean has issued the write. Withdraw its
        // close before the host can run the published command.
        require(d.engine.wait(through: d.engine.lastSeq) != nil, "write not published")
        host.quit()
        retired(nil)
        retired(path)
        confirm(b)(nil)
        until("issued receipt lost after revoke") { host.attempt == nil && d.frame?.edited == false }
        require(try String(contentsOf: path, encoding: .utf8) == "issued", "retired picker superseded write")
        d.engine.send([.selectAll, .insertText("after"), .key(.enter, Mods())])
        d.command("s")
        d.window.performClose(nil)
        until("close overtook queued save") { d.committed }
        require(try String(contentsOf: path, encoding: .utf8) == "after", "wrong saved data")
        duplicate(path)
        require(host.documents.count == 2 && a.engine.acceptsInput && b.engine.acceptsInput, "late callback")
        host.quit()
        let decline = confirm(b)
        let seq = a.engine.restart(size: .init(w: 300, h: 170), scalePercent: 100)
        require(seq > a.engine.lastSeq, "incarnation restarted")
        until("restart failed to invalidate votes") { host.attempt == nil }
        decline(.discard)
        require(a.engine.acceptsInput && b.engine.acceptsInput, "restart stranded owner")
        print("windows: fault during Quit, unbound recovery, 4302 inputs, oversized paste and write, retry, restart")
    }

    static func failedOpen(_ a: DocumentWindow, _ b: DocumentWindow) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let invalid = root.appendingPathComponent("Invalid.test")
        try Data([0xff]).write(to: invalid)
        let recent = panels.recentURLs, reports = panels.failures
        func has(_ d: DocumentWindow, _ message: String) -> Bool {
            d.frame?.frame.surfaces.last?.status.menu.contains { $0.label == message } == true
        }
        for (url, message) in [(invalid, "Invalid document"),
                               (root.appendingPathComponent("Missing.test"), "Read error \(ENOENT)")] {
            focus(b)
            b.command("o")
            let send = pick(b)
            focus(a)
            send(url)
            until("missing originating failure \(message)") { has(b, message) }
            require(!has(a, message) && panels.failures == reports && recent == panels.recentURLs &&
                    host.documents.count == 2, "failure crossed windows or installed refused document")
        }
        b.window.performClose(nil)
        let veto = confirm(b)
        let closing = host.attempt
        host.open(invalid)
        until("hidden open never rejected") { panels.failures.count > reports.count }
        require(host.attempt == closing && closing?.scope == .window && !host.quitCommitted,
                "hidden Quit cancelled unrelated close")
        veto(nil)
        until("ordinary close veto") { host.attempt == nil }
        print("windows: rejected format and absent file delivered only to initiating Lean session")
    }

    // Keep Main out of the run loop between the vote and a real
    // intervening input. The coordinator must await the next publication.
    static func afterVote(_ d: DocumentWindow, hover: Bool) {
        let e = d.engine
        guard let vote = e.wait(through: e.lastSeq) else { require(false, "missing vote"); return }
        if hover {
            e.send([.pointerHover(.init(x: 8, y: 19))])
        } else {
            require(vote.frame.wake != nil, "expected a scheduled clock")
            let end = Date().addingTimeInterval(3)
            while e.latest?.version == vote.version && Date() < end {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        require(e.wait(through: e.lastSeq)!.version > vote.version, "no fresh frame after vote")
    }

    static func cleanQuit() {
        let h = DocumentCoordinator(offscreen: config, presentation: panels)
        NSApp.delegate = h
        h.newDocument()
        h.newDocument()
        until("two clean windows") { h.documents.count == 2 && h.documents.values.allSatisfy { $0.settled } }
        let a = h.documents[1]!, b = h.documents[2]!
        h.quit()
        afterVote(a, hover: true)
        afterVote(b, hover: false)
        until("stale clean votes stranded Quit") { h.finished }
        require(a.committed && b.committed, "partial clean Quit")
        print("windows: fresh votes after hover, clock wake and accepted sheets")
    }

    static func composition() {
        let count = host.documents.count
        host.newDocument()
        until("editor") { host.documents.count > count && host.documents.values.allSatisfy { $0.ready } }
        let d = host.main!, v = d.view
        focus(d)
        let replace = NSRange(location: 1, length: 3)
        let sel = NSRange(location: 2, length: 4)
        for marking in [true, false] {
            d.engine.send([.selectAll, .insertText("123456789")])
            d.settle()
            v.setMarkedText("private-mark", selectedRange: sel, replacementRange: .init(location: 3, length: 2))
            d.settle()
            let state = v.textShadow.state, input = v.shown?.frame.textInput
            require(state?.marked == 3..<15 && state?.selection == 5..<9, "prior mark")
            func edit(_ s: String) {
                if marking { v.setMarkedText(s, selectedRange: sel, replacementRange: replace) }
                else { v.insertText(s, replacementRange: replace) }
            }
            edit("private-marked-sentinel" + String(repeating: "x", count: 524288))
            d.settle()
            require(v.textShadow.state == state && v.shown?.frame.textInput == input &&
                v.selectedRange() == NSRange(location: 5, length: 4) && v.hasMarkedText() &&
                v.shown!.frame.draws.contains {
                    if case .text(_, _, _, "Edit too large") = $0 { true } else { false }
                }, "explicit refusal changed mark or selection")
            edit("smaller")
            let prediction = v.textShadow.state
            d.settle()
            require(v.textShadow.state == prediction && d.text.hasPrefix("1smaller") &&
                    v.hasMarkedText() == marking, "smaller replacement failed")
        }
        d.window.performClose(nil)
        confirm(d)(.discard)
        until("composition close") { d.committed }
        dependentRange()
    }

    static func dependentRange() {
        let count = host.documents.count
        host.newDocument()
        until("range editor") { host.documents.count > count && host.documents.values.allSatisfy { $0.ready } }
        let d = host.main!, v = d.view, e = d.engine
        let mark = String(repeating: "界", count: 174763)
        focus(d)
        for published in [false, true] {
            for marking in [false, true] {
                e.send([.selectAll, .insertText("1234"), .key(.enter, Mods())])
                d.settle()
                let first = NSRange(location: 1, length: 1)
                let sel = NSRange(location: 0, length: 0)
                func compose() { v.setMarkedText(mark, selectedRange: sel, replacementRange: first) }
                if published {
                    compose()
                    require(e.wait(through: e.lastSeq) != nil, "unpublished composition")
                }
                // The same gate as a reserved Paste keeps the complete
                // burst in one queue until even the close is admitted.
                let gate = e.reserve(.pointerExit, copy: nil, blocked: true)!
                if !published { compose() }
                if marking {
                    v.setMarkedText("7", selectedRange: sel, replacementRange: .init(location: 2, length: 1))
                } else {
                    v.insertText("7", replacementRange: .init(location: 1, length: mark.utf16.count))
                }
                e.send([.key(.enter, Mods())])
                d.window.performClose(nil)
                e.resolve(gate, .pointerExit)
                d.settle()
                require(d.text == "1234" && v.textShadow.state?.text == "1234" && !v.hasMarkedText(),
                        "replacement targeted the old draft")
                until("dependent refusal did not cancel close") { host.attempt == nil }
                v.insertText("7", replacementRange: .init(location: 2, length: 1))
                d.settle()
                require(d.text == "1274", "fresh explicit retry failed")
            }
        }
        taintedRange(d)
        d.window.performClose(nil)
        confirm(d)(.discard)
        until("range close") { d.committed }
        print("windows: stale explicit ranges refused in queued and published bursts, fresh retry delivered")
    }

    static func taintedRange(_ d: DocumentWindow) {
        let v = d.view, e = d.engine
        let board = v.pasteboard
        board.clearContents()
        board.setString("99", forType: .string)
        let last = NSRange(location: 3, length: 1)
        for published in [false, true] {
            e.send([.selectAll, .insertText("1234"), .key(.home, Mods())])
            d.settle()
            func paste() { v.paste(nil) }
            if published {
                paste()
                require(e.wait(through: e.lastSeq) != nil, "paste not published")
            }
            let gate = e.reserve(.pointerExit, copy: nil, blocked: true)!
            if !published { paste() }
            require(v.textShadow.tainted && !v.textShadow.predicted &&
                    v.attributedSubstring(forProposedRange: last, actualRange: nil)?.string == "4",
                    "expected old range before adoption")
            v.insertText("7", replacementRange: last)
            d.window.performClose(nil)
            e.resolve(gate, .pointerExit)
            d.settle()
            require(d.text == "991234", "replacement hit the wrong digit after Paste")
            until("tainted range crossed close") { host.attempt == nil && d.settled }

            v.undo(nil)
            v.setMarkedText("7", selectedRange: .init(location: 0, length: 0),
                            replacementRange: .init(location: 5, length: 1))
            d.settle()
            require(d.text == "1234" && !v.hasMarkedText(), "stale mark after Undo")
            e.send([.key(.finish, Mods())])
            d.settle()
            v.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            v.insertText("7", replacementRange: last)
            d.settle()
            require(d.text == "123", "stale range after Backspace")
            v.insertText("7", replacementRange: .init(location: 2, length: 1))
            d.settle()
            require(d.text == "127", "fresh retry lost")
            d.click()
            v.insertText("8", replacementRange: .init(location: 1, length: 1))
            d.settle()
            require(d.text == "187", "caret-only change refused valid range")
        }
        print("windows: tainted Paste, Undo and Backspace ranges refused, same-field click and retry preserved")
    }

    static func declinedBinding() throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Repair.test")
        try Data("reject after accept".utf8).write(to: url)
        let recent = panels.recentURLs
        var replies: [DocumentOutcome] = []
        host.spawn(.open(url)) { replies.append($0) }
        until("release of advanced opening lease stranded child") { !replies.isEmpty }
        require(replies == [.failed(.unaccepted)] && panels.recentURLs == recent && host.documents.count == 2,
                "rejected binding installed or became recent")
        try Data("repaired".utf8).write(to: url)
        host.spawn(.open(url)) { replies.append($0) }
        until("repair never completed") { replies.count == 2 }
        let d = host.main!
        require(replies.last == .spawned(d.id) && d.window.representedURL == url && d.text == "repaired" &&
                panels.recentURLs == recent + [url], "opening reservation leaked")
        d.window.performClose(nil)
        until("repaired close") { d.committed }
    }

    static func duplicateOpen() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url = root.appendingPathComponent("Twice.test")
        let reports = panels.failures, recent = panels.recentURLs
        var replies: [DocumentOutcome] = []
        func burst() {
            replies = []
            host.spawn(.open(url)) { replies.append($0) }
            host.open(url)
            host.spawn(.open(url)) { replies.append($0) }
            host.open(url)
            until("missing terminal replies") { replies.count >= 2 }
        }
        try Data([255]).write(to: url)
        burst()
        require(replies == [.failed(.unaccepted), .failed(.unaccepted)] && host.documents.count == 2 &&
                panels.failures == reports + [.unaccepted] && panels.recentURLs == recent,
                "duplicate invalid opens diverged")
        try Data("line".utf8).write(to: url)
        burst()
        let d = host.main!
        require(replies == [.spawned(d.id), .failed(.owned(d.id))] && host.documents.count == 3 &&
                panels.failures == reports + [.unaccepted] && panels.recentURLs == recent + [url],
                "duplicate valid opens diverged")
        d.window.performClose(nil)
        until("duplicate close") { d.committed }

        // Retire synchronously from the primary reply. A waiter cannot
        // focus a dead owner or report it as a live collision.
        let other = root.appendingPathComponent("Retiring.test")
        try Data("line".utf8).write(to: other)
        replies = []
        host.spawn(.open(other)) { outcome in
            replies.append(outcome)
            if case .spawned(let id) = outcome { host.documents[id]?.window.close() }
        }
        host.spawn(.open(other)) { replies.append($0) }
        until("missing retired reply") { replies.count >= 2 }
        require(replies.count == 2 && replies.last == .failed(.stale) && host.documents.count == 2,
                "phantom owner after retirement")
        print("windows: duplicate validation, one native notice, repair, late release and retired owner")
    }

    static func reopenAfterClose() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let folder = root.appendingPathComponent("Reopen")
        let alias = root.appendingPathComponent("Alias")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        for i in 0..<3 {
            let file = folder.appendingPathComponent("Old\(i).test")
            let other = folder.appendingPathComponent("Other\(i).test")
            let request = i == 1 ? alias.appendingPathComponent(file.lastPathComponent) : file
            try Data("original".utf8).write(to: file)
            try Data("other".utf8).write(to: other)
            let count = host.documents.count
            host.open(file)
            until("initial open") { host.main?.window.representedURL == file }
            let old = host.main!
            // Hold delivery of the stopped callback to Main. This keeps the
            // old reservation live without blocking the serial file worker.
            let release = old.engine.onDocumentStopped!
            var stopped = false
            old.engine.onDocumentStopped = { stopped = true }
            old.window.performClose(nil)
            until("old owner running") { old.committed && stopped }
            let reports = panels.failures
            var outcomes: [DocumentOutcome] = []
            host.spawn(.open(request)) { outcomes.append($0) }
            host.open(request)
            host.spawn(.open(request)) { outcomes.append($0) }
            host.open(request)
            host.open(other)
            until("unrelated open blocked") { host.main?.window.representedURL == other }
            let live = host.main!
            require(outcomes.isEmpty && reports == panels.failures, "retiring owner reported as stale")
            let notices = panels.notices.count
            host.quit()
            require(panels.notices.count == notices + 1 && host.attempt == nil, "Quit missed deferred Open")
            panels.dismissNotice?()
            let recent = panels.recentURLs
            if i == 2 { try FileManager.default.removeItem(at: file) }
            else { try Data("new bytes".utf8).write(to: file, options: .atomic) }
            release()
            until("reopen replies lost") { outcomes.count >= 2 }
            if i == 2 {
                require(outcomes == [.failed(.io(ENOENT)), .failed(.io(ENOENT))] &&
                        panels.failures == reports + [.io(ENOENT)] && panels.recentURLs == recent,
                        "deletion hidden or duplicate notice")
            } else {
                let fresh = host.main!
                require(fresh.id != old.id && outcomes == [.spawned(fresh.id), .failed(.owned(fresh.id))] &&
                        fresh.text == "new bytes" && fresh.window.representedURL == request &&
                        panels.recentURLs == recent + [request] && panels.failures == reports,
                        "reopen did not reobserve the requested URL")
                fresh.window.performClose(nil)
                until("reopened close") { fresh.committed }
            }
            live.window.performClose(nil)
            until("unrelated close") { live.committed }
            require(host.documents.count == count && outcomes.count == 2, "orphan or multiple replies")
        }
        print("windows: held owner cleanup, independent Open, joined same-path and alias retries, deletion")
    }

    static func barriers() {
        // Hold publication callbacks outside the engine lock set. Verify
        // actual pending timers and queued input cannot pass the last seal.
        for wake in [false, true] {
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let attempt = DocumentAttempt(id: 1, scope: .application)
            let engines = [UInt64(91), 92].map { id in
                let e = Engine(size: .init(w: 320, h: 140), scalePercent: 100,
                    world: World(devices: .inert), app: app, id: id, limits: config.limits, seed: .new("T"))
                e.onPublish = { p in
                    if p.throughSeq == 1 {
                        entered.signal()
                        _ = release.wait(timeout: .now() + 4)
                    }
                }
                e.start()
                require(e.submit(.close(attempt)), "no barrier")
                return e
            }
            for _ in engines { require(entered.wait(timeout: .now() + 4) == .success, "no vote") }
            let approvals = engines.enumerated().map { i, e in
                Engine.Approval(engine: e, session: 91 + UInt64(i), version: e.latest!.version)
            }
            require(!Engine.commit(approvals, for: .init(id: 1, scope: .window)), "wrong scope")
            if wake {
                require(engines[1].waitForPendingWake(timeout: 3), "wake didn't arrive")
            } else {
                engines[1].send([.insertText("queued")])
            }
            require(!Engine.commit(approvals.reversed(), for: attempt), "seal crossed new input")
            for engine in engines {
                require(engine.acceptsInput, "partially sealed")
                engine.submit(.revoke(attempt))
                engine.send([.insertText("!")])
                release.signal()
            }
            for engine in engines {
                let latest = engine.wait(through: engine.lastSeq)
                require(latest?.frame.textInput?.text.hasSuffix("!") == true, "input failed after race")
                engine.stop()
                require(engine.waitUntilStopped(), "cleanup")
            }
        }
        print("windows: ordered multi-engine seal rejected wrong scope, queued edit and due wake")
    }
}
