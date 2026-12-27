import AppKit
import CairnFrame
@_spi(Testing) import CairnHost
import CairnRender
import UniformTypeIdentifiers

@MainActor
extension DocumentWindow {
    func resize(_ w: Int, _ h: Int) throws {
        window.setContentSize(NSSize(width: w, height: h))
        try input(.resize(.init(w: Int32(w), h: Int32(h))))
        try SaveCheck.require(shown.size == Size(w: Int32(w), h: Int32(h)), "content size")
    }

    func pair(_ name: String, duringDrag: Bool = false, probe: () throws -> Void = {}) throws {
        if !duringDrag { try input(.pointerExit) }
        let baseline = shown
        for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            try drain()
            let night = appearance == .darkAqua
            let paper = night ? Color(r: 30, g: 32, b: 35) : Color(r: 255, g: 255, b: 255)
            try SaveCheck.require(!NSApp.isActive && !window.isVisible && window.effectiveAppearance
                .bestMatch(from: [.aqua,.darkAqua]) == appearance && shown.ax == baseline.ax &&
                shown.textInput == baseline.textInput && shown.draws.contains { draw in
                    if case let .rect(r, fill, _, _) = draw {
                        return r.w == baseline.size.w && r.h == baseline.size.h && fill == paper
                    }
                    return false
                }, "appearance, focus or geometry changed at \(name)\(suffix)")
            try probe()
            try ToolbarCheck.capture(window, shown, name + suffix)
        }
        window.appearance = NSAppearance(named: .aqua)
        try drain()
    }

    func chartValues() -> [String] {
        var children = view.accessibilityChildren() ?? []
        var values = [String]()
        while let child = children.popLast() {
            guard let element = child as? NSAccessibilityElement else { continue }
            if element.accessibilityRole() == .staticText,
               let value = element.accessibilityValue() as? String, value.contains(", "),
               !element.isAccessibilityFocused(), (element.accessibilityIdentifier() ?? "").isEmpty {
                values.append(value)
            }
            children.append(contentsOf: element.accessibilityChildren() ?? [])
        }
        return values
    }
}

@MainActor
extension DocumentCheck {
    func selectAll(_ d: DocumentWindow) throws {
        let select = try item("Select All", in: "Edit")
        try check(select.action == #selector(NSResponder.selectAll(_:)) && select.keyEquivalent == "a" &&
                  select.keyEquivalentModifierMask == .command, "Edit > Select All")
        // An unordered NSWindow cannot be NSApp.keyWindow. Bind just the
        // stock item's responder for the duration of these dispatches.
        let previous = select.target
        select.target = d.window.firstResponder
        defer { select.target = previous }
        for keyboard in [false, true] {
            try d.click(16, 19)
            func all() throws {
                if keyboard { try d.shortcut("a") }
                else { try choose("Select All", in: "Edit") }
                try d.drain()
            }
            try all()
            try check(d.shown.ax.filter { $0.control?.claim == 16 && $0.selected }.count == 128 &&
                      !d.window.isDocumentEdited && d.window.firstResponder === d.view, "Select All missed grid")
            try d.click(16, 19)
            try d.input(.insertText("Orchid"))
            try all()
            try check(d.text == "Orchid" && d.view.selectedRange() == NSRange(location: 0, length: 6) &&
                      d.shown.ax.filter { $0.selected && $0.control?.claim == 16 }.isEmpty &&
                      d.shown.textInput?.control.claim == 25, "Select All missed inline editor")
            try d.input(.insertText("Mint"))
            try d.shortcut("z")
            try d.drain()
            try check(d.text == "Orchid", "lost draft Undo")
            try d.input(.key(.escape, Mods()))
            try check(d.cell(19) == "" && !d.window.isDocumentEdited, "Escape changed book")
        }
        try d.click(25, 36)
        try d.input(.insertText("=1+2"))
        try d.shortcut("a")
        try d.drain()
        try check(d.text == "=1+2" && d.view.selectedRange() == NSRange(location: 0, length: 4) &&
                  d.shown.textInput.map({ $0.control.key % 256 == 36 }) == true && d.window.firstResponder === d.view,
                  "formula bar Select All")
        try d.input(.key(.escape, Mods()))
        print("Edit > Select All and ⌘A · 128 cells, inline and bar text, draft Undo and Escape")
    }

    func review(_ config: CairnDocumentApp.Config, _ store: RecoveryCheck) throws {
        guard let info = Bundle.main.infoDictionary, Bundle.main.bundleIdentifier == "com.iamnbutler.worksheet",
              let types = info["UTExportedTypeDeclarations"] as? [[String: Any]],
              types.first?["UTTypeIdentifier"] as? String == worksheetType,
              let icon = Bundle.main.url(forResource: "Worksheet", withExtension: "icns"),
              let mark = NSImage(contentsOf: icon), mark.isValid else {
            throw SaveCheck.Failure("unexpected bundle or missing artwork")
        }
        for suggestion in [nil, "Untitled.sheet", "Walks.sheet"] {
            let panel = CairnDocumentApp.panel(config, suggestion: suggestion)
            try check((panel is NSOpenPanel) == (suggestion == nil) && !panel.isVisible &&
                      panel.allowedContentTypes.map(\.identifier) == [worksheetType] &&
                      panel.allowedContentTypes.first?.preferredFilenameExtension == "sheet" &&
                      !panel.allowsOtherFileTypes, "panel filter \(panel.allowedContentTypes)")
            print("panel", panel.allowedContentTypes.map { ($0.identifier, $0.preferredFilenameExtension ?? "unregistered") })
            if let suggestion { try check(panel.nameFieldStringValue == suggestion, "save name") }
        }
        print("Worksheet.app · native Open, Save, Save As panels · \(worksheetType)")
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let a = try installed([])
        try SaveCheck.neutral(a.shown)
        try check(a.shown.ax.filter { $0.control?.claim == 16 }.allSatisfy { $0.value.isEmpty } &&
                  a.has("Sheet 1") && a.has("Info") && !a.has("Empty") && !a.has("Selected A1") &&
                  !a.has("Document") && !a.window.isDocumentEdited && a.window.title == "Untitled",
                  "startup must be blank")
        try check(try item("Quit Worksheet", in: "Worksheet").keyEquivalent == "q" &&
                  item("Close").keyEquivalent == "w" && item("Open…").keyEquivalent == "o", "native commands")
        try check(try store.files().isEmpty, "blank created recovery data")
        try a.pair("launch")
        try a.click(16,19)
        try a.pair("blank")
        a.window.resignMain()
        try a.input(.windowFocus(false))
        try a.pair("blank-inactive")
        try focus(a)
        try a.resize(864,580)
        try a.pair("minimum")
        try a.click(16, 1)
        try a.input(.key(.tab, Mods(shift: true)))
        try check(a.shown.ax.contains { $0.control?.claim == 12 && $0.focused && $0.checked == true },
                  "keyboard focus on Gridlines")
        try a.pair("focus")
        try a.input(.key(.tab, Mods()))
        try selectAll(a)
        try a.input(.insertText("=SUM(A1:B2)+12.50"))
        try a.pair("edit")
        try a.input(.key(.escape, Mods()))
        try a.click(25,36)
        let long = "=SUM(A1:B2)" + String(repeating: "+12.5", count: 18)
        try a.input(.insertText(long))
        try check(a.text == long, "long draft")
        try a.pair("formula")
        let slots = try store.files()
        try check(slots.count == 1, "missing formula checkpoint")
        let draft = try Data(contentsOf: slots[0])
        try choose("New from Sample")
        let sample = try installed([a])
        try focus(sample)
        a.window.resignMain()
        try a.input(.windowFocus(false))
        try a.pair("edit-inactive")
        try check(a.text == long && sample.cell(11) == "9.50" &&
                  sample.cell(44) == "2.75" && sample.window.representedURL == nil &&
                  sample.window.isDocumentEdited && choices.recentURLs.isEmpty, "shared or bound sample")
        try check(try store.files() == slots && Data(contentsOf: slots[0]) == draft,
                  "template changed the original recovery slot")
        try sample.pair("sample")
        try sample.input(.paste("11"))
        try check(try sample.cell(44) == "4.25" && store.files().count == 2,
                  "sample edit or independent checkpoint missing")
        try sample.shortcut("z")
        try sample.drain()
        try check(sample.cell(44) == "2.75", "sample undo")
        try sample.input(.selectAll, .key(.delete, Mods()))
        try SaveCheck.neutral(sample.shown)
        let labels = ["Walk", "Plan km", "Actual km", "Lakeside", "Meadow", "Lookout", "Ridge", "Total"]
        try check(sample.shown.ax.filter { $0.control?.claim == 16 }.allSatisfy { $0.value.isEmpty } &&
                  sample.shown.ax.allSatisfy { !labels.contains($0.label) && !labels.contains($0.value) } &&
                  sample.shown.draws.allSatisfy {
                      if case .text(_, _, _, let text) = $0 { return !labels.contains(text) }
                      return true
                  }, "sample residue")
        try sample.shortcut("z")
        try sample.drain()
        try sample.click(16,11)
        try sample.shortcut("s")
        try picker(sample)(dir.appendingPathComponent("Walks.sheet"))
        try sample.drain()
        try check(sample.cell(44) == "2.75" && !sample.window.isDocumentEdited, "sample first save")
        try sample.shortcut("w")
        try pump("close sample") { sample.committed }
        try check(try store.files() == slots && Data(contentsOf: slots[0]) == draft,
                  "sample save changed draft recovery")
        try focus(a)
        try a.input(.key(.escape, Mods()))
        try a.shortcut("o")
        try picker(a, save: false)(dir.appendingPathComponent("Walks.sheet"))
        let read = try installed([a])
        try read.click(16,44)
        try check(read.text == "=SUM(D2:D5)" && read.cell(44) == "2.75" &&
                  read.window.representedURL?.lastPathComponent == "Walks.sheet", "reopen")
        try read.pair("reopened")
        let saved = dir.appendingPathComponent("Walks.sheet")
        let snapshot = try Data(contentsOf: saved)
        try read.resize(1200, 728)
        try read.click(16, 1)
        for _ in 1...3 { try read.input(.key(.right, Mods(shift: true))) }
        for _ in 1...4 { try read.input(.key(.down, Mods(shift: true))) }
        try read.toolbar(46)
        try read.drain()
        try check(read.has("Name Table") && read.has("Info"), "table naming or panel switch")
        try read.pair("insert")
        try read.toolbar(47)
        try read.drain()
        try read.click(51, 5)
        try read.click(51, 5)
        try check(read.chartValues().contains("Meadow, D3, -1.00, exact -1"), "sample series")
        try read.pair("inspect")
        try read.shortcut("w")
        try question(read)(.discard)
        try pump("close reopened") { read.committed }
        try check(try Data(contentsOf: saved) == snapshot, "discard changed sample file")
        try focus(a)
        try items(a)
        host.quit()
        try question(a)(.discard)
        try pump("review teardown") { self.host.finished }
        try check(!NSApp.isActive && choices.failures.isEmpty, "activated or refused")
    }
}

@MainActor private extension DocumentCheck {
    func items(_ a: DocumentWindow) throws {
        try a.resize(1512,800)
        try a.click(16,1)
        try a.input(.paste("Route\tDistance\nLakeshore\t-1234567.89\nMeadow\t1234567.89"))
        try a.toolbar(47)
        try a.pair("items-wide")
        try check(a.chartValues().contains("Lakeshore, B2, -1234567.89") &&
                  a.chartValues().contains("Meadow, B3, 1234567.89") && !a.has("###"), "wide amounts")
        try a.resize(864,580)
        let wheel = Point(x: 320, y: 240)
        try a.input(.scroll(wheel, dx: 5000, dy: 0))
        try check(try GridCheck.element(a.view, "^16#128").accessibilityFrame().width == 74,
                  "scroll clipped H16")
        try a.input(.scroll(wheel, dx: -5000, dy: 0), .key(.finish, Mods(command: true)))
        try a.drain()
        let edge = try GridCheck.element(a.view, "^16#128").accessibilityFrame()
        let c = try GridCheck.element(a.view, "^16#3").accessibilityFrame()
        try check(edge.width == 74 && edge.height == 26 && c.width == 74 &&
                  a.shown.ax.first { $0.control == .init(claim: 16, key: 2) }?.rect.w == 0,
                  "expected six full columns C:H, got \(c), \(edge)")
        try a.input(.insertText("=B3+B2"))
        try check(a.shown.textInput?.rect.w == 74, "H16 editor clipped")
        try a.pair("edit-edge")
        try a.input(.key(.escape, Mods()), .key(.home, Mods(command: true)))
        try a.toolbar(24)
        try a.drain()
        let huge = String(repeating: "7", count: 64)
        try a.input(.paste("Stream\tChange\nHill\t-1234567.89\nMill\t0\nWood\t\nRock\t=1/0\nDale\t" + huge +
                           "\nBay\t0.47"))
        try a.toolbar(46)
        try a.drain()
        try a.toolbar(47)
        try a.drain()
        try check(a.has("Count  13") && a.has("Errors  1") &&
                  a.shown.ax.contains { $0.label == "Select exact sum for Copy" && $0.value.count > 60 },
                  "mixed overflow summary")
        try a.pair("overflow")
        let values = a.chartValues()
        for label in ["Hill, B2, -1234567.89", "Mill, B3, 0", "Wood, B4, Blank", "Rock, B5, #DIV/0!", "Dale, B6, " + huge] {
            try check(values.contains(label), "AX \(label) in \(values)")
        }
        guard let overflow = a.shown.ax.first(where: { $0.control?.claim == 55 && $0.value == huge }),
              let id = overflow.control else { throw SaveCheck.Failure("overflow not selectable") }
        let element = try GridCheck.element(a.view, id.label)
        try check(element.accessibilityValue() as? String == huge && element.accessibilityPerformPress(), "AX exact")
        try a.drain()
        a.view.doCommand(by: #selector(NSText.copy(_:)))
        try a.drain()
        try pump("exact copy") { a.view.pasteboard.string(forType: .string) == huge }
        try a.input(.key(.escape, Mods()))
        try a.click(49)
        try a.click(16,10)
        try a.click(50,3)
        try a.click(16,50)
        try a.click(50,4)
        try a.click(49,2)
        try check(a.chartValues().contains { $0.hasPrefix("Hill, B2, -$1234567.89") } &&
                  a.chartValues().contains { $0.hasPrefix("Bay, B7, 47.00%") }, "units \(a.chartValues())")
        try a.pair("inspect-units")
        print("Items · native AX categories, amounts, zero, blank, error, overflow and exact Copy")
        try yearLabels(a)
    }

    func yearLabels(_ a: DocumentWindow) throws {
        for across in [false,true] {
            try a.toolbar(24)
            try a.drain()
            try a.input(.paste(across ? "Region\t2023\t2024\nEast\t10\t20\nWest\t5\t7"
                                     : "Year\tDistance\n2023\t10\n2024\t20"))
            try a.toolbar(47)
            try a.drain()
            let name = across ? "East" : "Distance"
            try check(a.chartValues().contains("2023, B2, 10"), "year category")
            try a.click(16,across ? 2 : 9)
            try a.click(49)
            try a.click(50,3)
            try a.click(49,2)
            let fallback = { @MainActor in
                a.chartValues().contains("B2, 10") && a.chartValues().contains { $0.hasSuffix(", " + name) }
            }
            try check(fallback(), "formatted fallback \(a.chartValues())")
            try a.pair(across ? "currency-row" : "currency-column")
            try a.shortcut("z")
            try a.drain()
            try check(a.chartValues().contains("2023, B2, 10"), "year undo")
            try a.input(.paste("2111"))
            try check(fallback(), "edited fallback \(a.chartValues())")
            try a.pair(across ? "year-row" : "year-column")
        }
        for _ in 1..<8 {
            try a.click(16,10)
            try a.toolbar(47)
            try a.drain()
        }
        try check(a.has("Sheet limit · 8 items") && (try !item("Chart", in: "Insert").isEnabled), "item capacity")
        try a.pair("limit")
        for _ in 5...16 { try a.toolbar(24); try a.drain() }
        try check(try !item("Sheet", in: "Insert").isEnabled && !a.has("New Sheet"), "sheet capacity")
        let tabs = a.shown.ax.filter { $0.control?.claim == 35 }.sorted { $0.rect.x < $1.rect.x }
        try check(tabs.count == 16, "missing tabs")
        var edge: Int32 = 0
        for (i, tab) in tabs.enumerated() {
            let r = tab.rect
            try check(tab.label == "Sheet \(i+1)" && r.x > edge && r.x + r.w <= 856 &&
                      a.shown.draws.contains {
                          guard case let .text(p, font, _, text) = $0,
                                text == String(i+1), p.y > r.y, p.y < r.y + r.h else { return false }
                          return p.x >= r.x && p.x + TextSystem.shared.shape(font, text).width <= r.x + r.w
                      }, "shortened tab ink \(tab.label)")
            edge = r.x + r.w
        }
        try a.pair("tabs")
    }
}
