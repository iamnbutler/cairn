import AppKit
import CairnFrame
@_spi(Testing) import CairnHost
import CairnRender
import Darwin

/// Entered by recovery.py or the relocated app check. The parent owns the private home, document
/// directory and executable. A crash scenario never returns on success.
@MainActor final class RecoveryCheck {
    let choices = Choices()
    let check = SaveCheck.require
    let scenario: String
    let home: URL
    let folder: URL
    var original: URL { home.appendingPathComponent("Original.sheet") }
    var offers: [String] = []
    var issues: [DocumentRecovery.Issue] = []
    var host: DocumentCoordinator!
    var held: (@MainActor () -> Void)?
    let escape = Event.key(.escape, Mods())
    let enter = Event.key(.enter, Mods())

    init(_ scenario: String, _ home: URL, _ parent: URL) {
        self.scenario = scenario
        self.home = home
        folder = parent.appendingPathComponent("Recovery")
    }

    static func run(_ app: LeanApp, _ size: Size) -> Int32 {
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        guard args.count == 4, args[1] == "--recovery-check", args[3] == env["CFFIXED_USER_HOME"],
              args[3] == env["HOME"], args[3].hasPrefix(sheetPackage.path + "/build/recovery-"),
              args[0].hasSuffix("/RecoveryChild") else { return 64 }
        let root = URL(fileURLWithPath: args[3], isDirectory: true)
        guard root.resolvingSymlinksInPath().path == args[3] else { return 65 }
        var parent = root
        if let path = env["WORKSHEET_TEMP_PARENT"] {
            guard root.lastPathComponent.hasPrefix("cairn-recovery-"),
                  path == "/private/tmp/" + root.lastPathComponent else { return 65 }
            parent = URL(fileURLWithPath: path, isDirectory: true)
        }
        return RecoveryCheck(args[2], root, parent).runOffscreen(app, size)
    }

    /// Only --app-check in the copied bundle. Keep the debug child guard independent.
    static func packaged(_ app: LeanApp, _ size: Size, _ scenario: String) -> Int32 {
        guard Bundle.main.bundleIdentifier == "com.iamnbutler.worksheet",
              ["bundle-seed", "restore-idle", "restore-edit", "restore-latest", "empty", "keep",
               "discard-item", "unavailable"].contains(scenario),
              let root = try? DocumentCheck.privateHome(),
              root.lastPathComponent.hasPrefix("worksheet-restart-") else { return 64 }
        return RecoveryCheck(scenario, root, root).runOffscreen(app, size)
    }

    func config() -> DocumentRecovery {
        WorksheetRecovery.config(folder, choose: choose, report: { [self] in issues.append($0) })
    }

    private func runOffscreen(_ app: LeanApp, _ size: Size) -> Int32 {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard NSApp.activationPolicy() == .prohibited && !NSApp.isActive else { return 66 }
        do {
            try exercise(app, size)
            try check(!NSApp.isActive, "activated")
            print("recovery PASS \(scenario)")
            return 0
        } catch {
            print("recovery FAIL \(scenario) · \(error)")
            return 1
        }
    }

    func choose(_ summary: String, _ date: Date, _ id: UUID) -> DocumentRecovery.Choice {
        offers.append(summary)
        if scenario == "scan" {
            print("OFFER \(id.uuidString)")
            return .keep
        }
        if scenario == "replace-during-choice" {
            // Same filename and bytes. Only the pinned inode distinguishes it.
            let file = folder.appendingPathComponent(id.uuidString + ".recovery")
            do { try Data(contentsOf: file).write(to: file, options: .atomic) }
            catch { issues.append(.invalid) }
            return .discard
        }
        if scenario == "keep-save" { return .keep }
        if scenario == "keep" {
            do {
                for confirming in [false,true] {
                    let alert = WorksheetRecovery.alert(summary, date, id, confirming: confirming)
                    alert.layout()
                    let w = alert.window
                    try check(!w.isVisible && !w.isKeyWindow && alert.buttons.allSatisfy { $0.isEnabled },
                              "visible alert or disabled choice")
                    if confirming {
                        try check(alert.buttons[0].keyEquivalent == "\u{1b}" &&
                                  alert.buttons[1].hasDestructiveAction && alert.buttons[1].keyEquivalent == "\u{8}" &&
                                  alert.buttons[1].keyEquivalentModifierMask == [.command, .shift],
                                  "discard default")
                    } else {
                        try check(alert.buttons.map(\.title) == ["Restore","Keep for Later","Discard…"] &&
                                  alert.buttons.map(\.keyEquivalent) == ["\r","\u{1b}","\u{8}"] &&
                                  alert.buttons.last?.keyEquivalentModifierMask == .command, "choice actions")
                    }
                    guard let view = w.contentView?.superview,
                          let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                    else { throw SaveCheck.Failure("no alert") }
                    view.cacheDisplay(in: view.bounds, to: image)
                    // Offscreen alerts have no composited window material.
                    // Flatten the native view cache onto the system background.
                    guard let context = NSGraphicsContext(bitmapImageRep: image) else {
                        throw SaveCheck.Failure("alert background")
                    }
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    NSColor.windowBackgroundColor.setFill()
                    view.bounds.fill(using: .destinationOver)
                    NSGraphicsContext.restoreGraphicsState()
                    let name = confirming ? "confirm" : "offer"
                    let out = ToolbarCheck.captureDirectory
                    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    try image.representation(using: .png, properties: [:])!.write(to:
                        out.appendingPathComponent("recovery-\(name).png"))
                }
            } catch { issues.append(.invalid) }
            return .keep
        }
        return scenario == "discard-item" ? .discard : .restore
    }

    func window(_ count: Int) throws -> DocumentWindow {
        try pump("window \(count)") {
            !self.host.reviewingRecovery && self.host.documents.count == count &&
                self.host.documents.values.allSatisfy { $0.window != nil || $0.faulted }
        }
        let w = host.documents.values.max { $0.id < $1.id }!
        try check(!w.faulted, "faulted")
        host.select(w)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w.window)
        try check(w.window.makeFirstResponder(w.view), "focus")
        try w.drain()
        return w
    }

    func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "recovery" }
    }

    func picker(_ w: DocumentWindow, _ url: URL) throws {
        try pump("save panel") { self.choices.picks[w.key] != nil }
        choices.picks.removeValue(forKey: w.key)!.1(url)
        try w.drain()
    }

    func save(_ w: DocumentWindow, _ url: URL) throws {
        try w.shortcut("s", shift: true)
        try picker(w, url)
        try check(w.window.representedURL == url && !w.window.isDocumentEdited, "Save As")
    }

    func answer(_ w: DocumentWindow, _ choice: DocumentChoice?) throws {
        try pump("question") { self.choices.questions[w.key] != nil }
        choices.questions.removeValue(forKey: w.key)!(choice)
    }

    func quit(_ documents: [DocumentWindow] = []) throws {
        host.quit()
        for w in documents { try answer(w, .discard) }
        try pump("joined quit") { self.host.finished }
        try check(host.quitCommitted && choices.failures.isEmpty, "Quit")
    }

    func crash(_ count: Int = 1) throws -> Never {
        try check(try !NSApp.isActive && files().count == count && issues.isEmpty && choices.failures.isEmpty &&
            host.documents.values.allSatisfy { !$0.faulted && !$0.window.isVisible && $0.window.subtitle.isEmpty },
            "checkpoint boundary")
        FileHandle.standardOutput.write(Data("CHECKPOINT \(scenario)\n".utf8))
        _exit(73)
    }

    func advance(_ w: DocumentWindow, _ events: [Event]) throws {
        let through = w.engine.send(events)
        try pump("editor while receipt held") { w.view.shown?.throughSeq == through }
    }

    func hold(_ w: DocumentWindow) {
        w.holdWrite = { [weak self] outcome, reply in
            guard let self else { return }
            switch (self.scenario, outcome) {
            case ("io-before", .failed(.io(EACCES))), ("io-after", .failed(.io(EACCES))),
                 ("uncertain-before", .failed(.uncertain)), ("uncertain-after", .failed(.uncertain)):
                break
            case (_, .advanced) where !self.scenario.hasPrefix("io-") && !self.scenario.hasPrefix("uncertain-"):
                break
            default: self.issues.append(.invalid)
            }
            self.held = reply
        }
    }

    func exercise(_ app: LeanApp, _ size: Size) throws {
        if scenario == "storage" { return try storage() }
        let recovery = config()
        host = DocumentCoordinator(offscreen: worksheet(app, size, recovery: recovery), presentation: choices)
        NSApp.delegate = host
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let expected = ["restore-projection": "42", "restore-provisional": "17", "restore-five": "5"]
        if let value = expected[scenario] {
            _ = try window(2)
            let pair = Array(host.documents.values)
            for w in pair { try w.drain() }
            try check(offers.count == 2 && issues.isEmpty && pair.allSatisfy {
                $0.window.representedURL == nil && $0.window.isDocumentEdited &&
                $0.frame?.binding == nil && $0.frame?.requests.isEmpty == true
            } && pair.contains { $0.text == "29" } && pair.contains { $0.cell(1) == value }, "wrong pair")
            try quit(pair)
            return
        }
        let w = try window(1)
        try check(choices.recentURLs.isEmpty && w.window.representedURL == nil && w.frame?.binding == nil &&
                  w.frame?.requests.isEmpty == true, "bootstrap gained authority")
        if scenario == "replace-during-choice" {
            try check(offers.count == 1 && issues == [.changed] && !w.window.isDocumentEdited, "stale discard")
            try quit()
            return
        }
        if scenario == "invalid" || scenario == "unavailable" {
            try check(offers.isEmpty && issues.count == 1 && !w.window.isDocumentEdited, "unsafe restore")
            if scenario == "unavailable" {
                try w.input(.insertText("92"))
                try check(w.window.subtitle == "Recovery unavailable" && w.text == "92", "hidden failure")
                if CommandLine.arguments.dropFirst() == ["--app-check"] {
                    w.window.becomeMain()
                    try w.pair("recovery-warning")
                    try w.resize(864, 580)
                    try w.pair("recovery-warning-minimum")
                    try check(issues == [.unavailable] && w.window.subtitle == "Recovery unavailable" &&
                              w.text == "92", "warning or draft lost")
                } else {
                    try w.snap("recovery-unavailable")
                }
                try quit([w])
            } else { try quit() }
            return
        }
        try check(issues.isEmpty, "startup issues \(issues)")
        if scenario == "scan" {
            try check(!offers.isEmpty && !w.window.isDocumentEdited, "large store startup")
            try quit()
            return
        }
        if scenario == "empty" || scenario == "keep" || scenario == "discard-item" {
            try check(!w.window.isDocumentEdited && offers.count == (scenario == "empty" ? 0 : 1), "unexpected offer")
            try SaveCheck.neutral(w.shown)
            try quit()
            return
        }
        if scenario == "keep-save" {
            try check(offers.count == 1 && !w.window.isDocumentEdited, "Keep did not defer")
            host.open(original)
            let open = try window(2)
            try check(open.window.representedURL == original && open.cell(1) == "7", "open")
            try open.input(.paste("81"))
            try open.shortcut("s")
            try open.drain()
            try check(!open.window.isDocumentEdited, "bound save")
            try quit()
            return
        }
        if scenario.hasPrefix("restore-") {
            try check(offers.count == 1 && w.window.isDocumentEdited && w.window.title.contains("Recovered"),
                      "missing recovery \(offers)")
            return try restore(w)
        }
        try check(offers.isEmpty && !w.window.isDocumentEdited, "initial state")
        switch scenario {
        case "bundle-seed":
            try SaveCheck.neutral(w.shown)
            try w.input(.paste("7"))
            try save(w, original)
            try check(try files().isEmpty, "clean save")
            try w.input(.insertText("=2+4"))
            try check(w.text == "=2+4" && w.window.isDocumentEdited, "no live formula")
            w.window.becomeMain()
            try w.pair("recovery-before")
            try crash()
        case "lost", "late", "minus", "repeat":
            try w.input(.paste("7"))
            try save(w, original)
            try check(try files().isEmpty, "clean save")
            if scenario == "minus" {
                try w.input(.insertText("-"))
                try check(w.text == "-" && w.window.isDocumentEdited, "partial")
                try crash()
            }
            try w.input(.paste("alpha"))
            hold(w)
            try w.shortcut("s")
            try pump("installed alpha") { self.held != nil }
            try check(try Data(contentsOf: original).range(of: Data("alpha".utf8)) != nil, "not installed")
            try advance(w, [.insertText("bravo")])
            try check(w.text == "bravo" && w.cell(1) == nil, "live bravo")
            if scenario == "lost" { try crash() }
            held!()
            try w.drain()
            try check(w.text == "bravo" && w.window.isDocumentEdited, "old receipt erased bravo")
            if scenario == "repeat" {
                let before = try Data(contentsOf: files()[0])
                try w.input(escape)
                try check(try files().isEmpty, "cancelled bravo")
                try w.input(.insertText("bravo"))
                try check(try Data(contentsOf: files()[0]) != before, "repeated draft lost identity")
            }
            try crash()
        case "table", "chart", "book", "tables":
            try w.input(.paste("Notes\t31"))
            try w.shortcut("n", shift: true)
            try w.drain()
            try w.input(.paste("Project\tHours\nDraft\t12\nReview\t8\nCombined\t=SUM(B2:B3)"))
            try check(w.cell(26) == "20", "formula")
            if scenario == "tables" {
                try w.click(16, 1)
                try w.input(.key(.down, Mods(shift: true)))
                try w.toolbar(46)
                try w.drain()
                try w.click(16, 2)
                try w.input(.key(.down, Mods(shift: true)))
            } else {
                try w.toolbar(47)
                try w.drain()
            }
            try w.toolbar(46)
            try w.drain()
            if scenario == "table" || scenario == "tables" {
                try w.click(53)
                try w.input(.selectAll, .insertText("Field notes"), .key(.left, Mods(shift: true)))
                try check(w.shown.textInput?.control.claim == 54, "not table name")
                if scenario == "table" { try w.snap("recovery-before") }
            } else if scenario == "chart" { try w.click(49, 3) }
            try crash()
        case "proposal":
            try w.input(.paste("3\t4"))
            try w.toolbar(39)
            try w.drain()
            try w.input(.key(.down, Mods()))
            try check(w.text == "=", "formula not proposed")
            try crash()
        case "picked":
            try w.input(.paste("3\t4\t99"))
            try w.click(16, 3)
            try w.input(.insertText("="))
            try w.click(16, 1)
            try check(w.text == "=A1", "reference pick")
            try crash()
        case "marked":
            try w.input(.setMarked("界🪨é", selStart: 1, selLen: 2))
            try check(w.shown.textInput?.marked != nil, "mark")
            try crash()
        case "sheet":
            try w.input(.menuSelect(place: 9, .init(claim: 33)), .selectAll, .insertText("Research"))
            try check(w.shown.textInput?.control.claim == 56, "sheet editor")
            try crash()
        case "veto", "projection", "provisional", "pending5", "late5",
             "io-before", "io-after", "uncertain-before", "uncertain-after": try veto(w)
        case "cost": try measure(w)
        default: throw SaveCheck.Failure("unknown scenario")
        }
    }

    func veto(_ a: DocumentWindow) throws {
        let projected = scenario != "veto" && scenario != "provisional"
        let denied = scenario.hasPrefix("io-")
        let target = denied ? home.appendingPathComponent("Source/Original.sheet") : original
        let parent = target.deletingLastPathComponent().path
        defer { if denied { chmod(parent, 0o700) } }
        try a.input(.paste("5"))
        try save(a, target)
        if projected { try a.input(.insertText("17")) }
        else { try a.input(.paste("17")) }
        host.newDocument()
        let b = try window(2)
        try b.input(.insertText("29"))
        try check(try files().count == 2, "not independent")
        if projected { hold(a) }
        if denied {
            a.interleaveWrite = { step in
                if step == .beforeRename { chmod(parent, 0o500) }
            }
        } else if scenario.hasPrefix("uncertain-") {
            // Keep the installed bytes but change identity before confirmation.
            a.interleaveWrite = { step in
                if step == .afterRename { try? Data(contentsOf: target).write(to: target, options: .atomic) }
            }
        }
        host.quit()
        try answer(a, scenario == "provisional" ? .discard : .save)
        if projected {
            try pump("projected receipt") { self.held != nil }
            if denied { try check(chmod(parent, 0o700) == 0, "restore test directory") }
            try check(issues.isEmpty, "unexpected write outcome")
        } else {
            try pump("A accepts") { a.frame?.vote?.decision == .accept }
            try check(try files().count == (scenario == "veto" ? 1 : 2), "provisional cleanup")
        }
        try answer(b, nil)
        try pump("B veto") { self.host.attempt == nil && b.settled }
        try check(!a.committed && !b.committed && b.text == "29", "lost veto")
        if projected {
            if scenario.hasSuffix("-before") {
                held!()
                try a.drain()
                try check(a.text == "17", "failed receipt ended draft")
                try a.input(escape)
            } else {
                try advance(a, scenario == "projection" ? [escape, .paste("42")] : [escape])
                if scenario == "pending5" {
                    try check(a.cell(1) == "5", "Escape lost original")
                    try crash(2)
                }
                held!()
                try a.drain()
            }
            try check(a.cell(1) == (scenario == "projection" ? "42" : "5") &&
                      a.window.isDocumentEdited == !denied, "wrong local revision")
        } else { try a.drain() }
        try crash(scenario == "veto" || denied ? 1 : 2)
    }

    func restore(_ w: DocumentWindow) throws {
        switch scenario {
        case "restore-idle", "restore-edit", "restore-latest":
            let expected = scenario == "restore-latest" ? "=2+42" : "=2+4"
            try check(w.text == expected && w.shown.textInput?.selection.start == UInt32(expected.count) &&
                      w.shown.textInput?.selection.end == UInt32(expected.count), "restored formula or caret")
            w.window.becomeMain()
            if scenario == "restore-idle" {
                try w.pair("recovery-restored")
                try crash()
            }
            if scenario == "restore-edit" {
                w.window.appearance = NSAppearance(named: .darkAqua)
                try w.drain()
                try w.input(.insertText("2"))
                try check(w.text == "=2+42" && w.window.representedURL == nil, "first edit after restore")
                try w.pair("recovery-first-edit")
                try crash()
            }
            try w.pair("recovery-latest")
            try w.input(enter)
            try check(w.cell(1) == "44", "lost first edit")
            try save(w, home.appendingPathComponent("Recovered.sheet"))
            try check(try files().isEmpty, "Save As did not clear restored checkpoint")
            try w.pair("recovery-saved")
            try quit()
            return
        case "restore-bravo", "restore-save", "restore-discard":
            try check(w.text == "bravo" && w.shown.textInput?.selection.start == 5, "bravo")
            if scenario == "restore-bravo" { try crash() }
            if scenario == "restore-save" {
                try w.input(enter)
                try save(w, home.appendingPathComponent("Recovered.sheet"))
                try check(try files().isEmpty, "Save As did not clear")
                try quit()
                return
            }
        case "restore-stale":
            try check(w.text == "-", "missing stale draft")
            try w.input(escape)
            try w.shortcut("s")
            try picker(w, original)
            try check(try w.cell(1) == "7" && w.window.representedURL == nil &&
                w.has("File exists · Choose a new name") && files().count == 1, "clobbered newer save")
        case "restore-minus":
            try check(w.text == "-" && w.shown.textInput?.selection.start == 1, "minus")
            try w.input(escape)
            try check(try w.cell(1) == "7" && w.window.isDocumentEdited && files().count == 1, "lost fallback")
            try crash()
        case "restore-cancelled":
            try check(w.cell(1) == "7" && w.text != "-", "deleted draft resurrected")
        case "restore-tables":
            try check(w.text == "Field notes" && w.shown.textInput?.control.claim == 54, "second table")
            try w.input(enter)
            try check(w.has("Field notes") && w.cell(2) == "Hours" && w.has("Sheet 2"), "table name")
            try save(w, home.appendingPathComponent("Recovered.sheet"))
            try quit()
            return
        case "restore-table", "restore-book", "restore-chart":
            try check(w.cell(26) == "20" && w.cell(1) == "Project" && w.has("Sheet 2"), "wrong page")
            if scenario == "restore-table" {
                try check(w.text == "Field notes" && w.shown.textInput?.control.claim == 54 &&
                          w.shown.textInput?.selection.start == 10 && w.shown.textInput?.selection.end == 11, "name selection")
                try w.snap("recovery-active")
                try w.input(.windowFocus(false))
                try w.snap("recovery-inactive")
                w.window.setContentSize(NSSize(width: 864, height: 580))
                try w.input(.windowFocus(true), .resize(.init(w: 864, h: 580)))
                try w.snap("recovery-small")
                try w.input(enter)
                try check(w.has("Field notes") && w.cell(1) == "Project" && w.has("Sheet 2"), "wrong rename")
                try w.snap("recovery-applied")
            } else if scenario == "restore-chart" {
                try check(w.has("Switch chart type"), "wrong active object")
                try w.snap("recovery-chart")
            }
            try save(w, home.appendingPathComponent("Recovered.sheet"))
            try quit()
            return
        case "restore-proposal":
            try check(w.text == "=" && w.cell(9) == "", "proposal committed")
            try w.input(enter)
            try check(w.text == "=COUNT(A1:B1)" && w.cell(9) == "", "highlight lost")
            try w.input(escape)
            try check(w.cell(9) == "" && w.cell(1) == "3" && w.cell(2) == "4", "created cell")
        case "restore-picked":
            try w.click(16, 2)
            try check(w.text == "=B1", "lost reference span")
            try w.input(escape)
            try check(w.cell(3) == "99", "overwrote source")
        case "restore-marked":
            try check(w.text == "界🪨é" && w.shown.textInput?.marked == nil &&
                w.shown.textInput?.selection.start == 1 && w.shown.textInput?.selection.end == 3, "scalar mark")
        case "restore-sheet":
            try check(w.shown.textInput?.control.claim == 56 && w.text == "Research", "sheet target")
            try w.input(enter)
            try check(w.has("Research") && w.cell(1) == "", "rename")
        case "restore-veto": try check(w.text == "29", "wrong window")
        default: throw SaveCheck.Failure("unknown restore")
        }
        try quit([w])
    }

    func measure(_ w: DocumentWindow) throws {
        func send(_ event: Event, _ stage: String) throws {
            let through = w.engine.send([event])
            do { try w.drain() }
            catch {
                throw SaveCheck.Failure("\(stage) failed at \(through), admitted \(w.engine.lastSeq), " +
                    "published \(w.engine.latest?.throughSeq ?? 0), shown \(w.view.shown?.throughSeq ?? 0) · \(error)")
            }
        }
        let row = (1...8).map(String.init).joined(separator: "\t")
        let grid = Array(repeating: row, count: 16).joined(separator: "\n")
        for i in 0..<4 {
            if i > 0 { try w.shortcut("n", shift: true); try w.drain() }
            try send(.paste(grid), "populate \(i)")
        }
        let before = try files()[0]
        let pin = try FileHandle(forReadingFrom: before)
        defer { try? pin.close() }
        var identity = stat(), observed = stat()
        try check(fstat(pin.fileDescriptor, &identity) == 0, "stat checkpoint")
        for i in 0..<12 { try send(.pointerHover(.init(x: Int32(i), y: 74)), "hover \(i)") }
        try check(lstat(before.path, &observed) == 0 && observed.st_ino == identity.st_ino, "idle rewrote checkpoint")
        let start = Date()
        for i in 0..<12 { try send(.insertText("8"), "edit \(i)") }
        let elapsed = Date().timeIntervalSince(start)
        try check(w.text == String(repeating: "8", count: 12) &&
                  lstat(before.path, &observed) == 0 && observed.st_ino != identity.st_ino, "burst lost edits")
        print("4 × 128 populated cells, 12 hover frames same inode, 12 drained edits including checkpoint and frame \(elapsed)s")
        try quit([w])
    }

    func storage() throws {
        let limit = workbookLimits().recovery
        func refuses(_ message: String, _ body: () throws -> Void) throws {
            do { try body() } catch { return }
            throw SaveCheck.Failure("accepted " + message)
        }
        for suffix in ["/../Recovery", "/./Recovery", "//Recovery", "/Recovery//", "/%2e%2e/Recovery",
                       "/Recovery%2fchild", "/Recovery%00", "/Recovery?query", "/Recovery#fragment", "/..namedfork"] {
            let base = URL(fileURLWithPath: home.path, isDirectory: false).absoluteString
            let candidate = URL(string: base + suffix)!
            try refuses("nonliteral root " + suffix) { _ = try RecoveryDirectory(candidate, limit: limit) }
        }
        let store = try RecoveryDirectory(folder, limit: limit)
        try refuses("second writer") { _ = try RecoveryDirectory(folder, limit: limit) }
        let slot = try RecoverySlot(store)
        let file = folder.appendingPathComponent(slot.id.uuidString + ".recovery")
        let a = Array("alpha".utf8), b = Array("bravo".utf8)
        try slot.apply(1, a)
        let stale = try RecoverySlot(store, existing: slot.id)
        do {
            try slot.apply(2, b, failAfterRename: true)
            throw SaveCheck.Failure("no uncertain receipt")
        } catch DocumentFailure.uncertain {}
        try check(try Data(contentsOf: file) == Data(b), "rename didn't happen")
        try refuses("stale delete") { try stale.retire() }
        try refuses("stale replace") { try slot.apply(1, a) }
        try refuses("oversize") { try slot.apply(3, Array(repeating: 7, count: Int(limit)+1)) }
        try check(try Data(contentsOf: file) == Data(b), "fallback changed")
        try slot.apply(4, a)
        try slot.apply(6, [0])
        try refuses("write held across save") { try slot.apply(5, b) }
        try slot.apply(7, b)
        try slot.retire()
        try refuses("write held across discard") { try slot.apply(8, a) }
        try check(try files().isEmpty, "resurrected")
        try Data(b).write(to: original)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: file, withDestinationURL: original)
        try refuses("symlink") { _ = try RecoverySlot(store, existing: slot.id) }
        try fm.removeItem(at: file)
        try fm.linkItem(at: original, to: file)
        try refuses("hardlink") { _ = try RecoverySlot(store, existing: slot.id) }
        try fm.removeItem(at: file)
        try check(mkfifo(file.path, 0o600) == 0, "fifo")
        try refuses("fifo") { _ = try RecoverySlot(store, existing: slot.id) }
        try fm.removeItem(at: file)
        try Data(a).write(to: file)
        try check(chmod(file.path, 0o644) == 0, "permissions")
        try refuses("public item") { _ = try RecoverySlot(store, existing: slot.id) }
        let alias = home.appendingPathComponent("Alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        try refuses("symlink root") { _ = try RecoveryDirectory(alias, limit: limit) }
        try refuses("symlink ancestor") { _ = try RecoveryDirectory(alias.appendingPathComponent("New"), limit: limit) }
        try check(!fm.fileExists(atPath: folder.appendingPathComponent("New").path), "created via symlink")
        try check(chmod(folder.path, 0o755) == 0, "directory mode")
        try refuses("public directory") { _ = try RecoveryDirectory(folder, limit: limit) }
        try check(try Data(contentsOf: original) == Data(b), "link target changed")
    }
}
