import AppKit
import CairnFrame

/// Presentation of commands from a single Surface.menuBar. Use an identifier
/// unique to this layout. Each command has a stable customization slot even
/// when Lean replaces its ref with one of its mutually exclusive alternatives.
public struct NativeToolbar: Sendable {
    public enum Item: Sendable {
        case command(ControlRef, symbol: String, alternatives: [ControlRef] = [],
                     priority: NSToolbarItem.VisibilityPriority = .standard)
        case space
        case flexibleSpace

        fileprivate var id: NSToolbarItem.Identifier {
            switch self {
            case .command(let ref, _, _, _): .init(ref.label)
            case .space: .space
            case .flexibleSpace: .flexibleSpace
            }
        }
    }

    public let identifier: String
    public let items: [Item]
    /// Optional lookup masks indexed by the primary ref of a customization slot.
    /// The menu record remains the sole source of the actual command identity.
    public let slotKeyMasks: [ControlRef: UInt32]

    /// Pair with Runtime.stepBytesWithMenuKeys at the Lean boundary.
    public let queuedShortcuts: Bool

    /// Applied before AppKit restores the user's saved configuration.
    public let initialDisplayMode: NSToolbar.DisplayMode

    public init(identifier: String, items: [Item], queuedShortcuts: Bool = false,
                initialDisplayMode: NSToolbar.DisplayMode = .iconAndLabel,
                slotKeyMasks: [ControlRef: UInt32] = [:]) {
        self.slotKeyMasks = slotKeyMasks
        self.initialDisplayMode = initialDisplayMode
        self.queuedShortcuts = queuedShortcuts
        self.identifier = identifier
        self.items = items
    }
}

/// AppKit can still be validating commands against an older frame while
/// edits are in flight. Only a real key equivalent in the document view
/// may defer lookup. Menu, toolbar and AX actions always keep their ref.
@MainActor
final class CommandMenu: NSMenu {
    weak var host: SurfaceHost?
    weak var documentBar: MenuBarHost?
    weak var view: HostView?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // NSMenu's override lacks actor isolation in the SDK. Only handle
        // AppKit's main-thread keyboard dispatch here.
        if Thread.isMainThread {
            nonisolated(unsafe) let menu = self, key = event
            if let answer = MainActor.assumeIsolated({ menu.route(key) }) { return answer }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func route(_ event: NSEvent) -> Bool? {
        let origin = event.window ?? NSApp.keyWindow
        if documentBar != nil, origin?.contentView is HostView, origin !== view?.window {
            return false  // never fall through to a new owner's identical key
        }
        guard let view, let window = view.window, window.firstResponder === view,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              origin === window,
              let shown = view.shown, shown.throughSeq < view.engine.lastSeq,
              let bar = documentBar ?? host?.bar, bar.main === self else { return nil }
        return bar.queueShortcut(event) ? true : nil
    }
}

/// AppKit owns selection of the visible subset, overflow, order and persistence.
/// Change the contents of a slot in place, including while it is in overflow.
@MainActor
final class ToolbarHost: NSObject, NSToolbarDelegate {
    let toolbar: NSToolbar
    let layout: NativeToolbar
    let menus: DesktopMenus?
    private weak var bar: MenuBarHost?

    init(_ layout: NativeToolbar, window: NSWindow, persist: Bool, main: NSMenu?) {
        menus = main.flatMap { DesktopMenus($0, window: window) }
        self.layout = layout
        toolbar = NSToolbar(identifier: persist ? layout.identifier : UUID().uuidString)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = layout.initialDisplayMode
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = persist
        window.toolbarStyle = .unified
        window.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        layout.items.map(\.id)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        layout.items.compactMap { if case .command = $0 { $0.id } else { nil } } + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard case let .command(ref, symbol, alternatives, priority) = layout.items.first(where: { $0.id == id })
        else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        let button = CommandButton()
        button.refs = [ref] + alternatives
        button.mask = layout.slotKeyMasks[ref]
        button.bezelStyle = .toolbar
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = button.image == nil ? .noImage : .imageOnly
        button.target = button
        button.action = #selector(CommandButton.invoke(_:))
        item.view = button
        item.visibilityPriority = priority
        item.autovalidates = false
        button.update(item, from: bar)
        return item
    }

    func update(_ bar: MenuBarHost?) {
        self.bar = bar
        for item in toolbar.items { (item.view as? CommandButton)?.update(item, from: bar) }
    }
}

@MainActor
private final class CommandButton: NSButton {
    var refs: [ControlRef] = []
    var mask: UInt32?

    private func index(in records: [MenuRecord]) -> Int? {
        var match: Int?
        for (i, record) in records.enumerated() where record.kind == .item {
            guard let actual = record.control else { continue }
            guard let mask else {
                if refs.contains(actual) { return i }
                continue
            }
            if refs.contains(where: { $0.claim == actual.claim && ($0.key & mask) == (actual.key & mask) }) {
                guard match == nil else { return nil }
                match = i
            }
        }
        return match
    }
    private weak var bar: MenuBarHost?
    private var record: MenuRecord?

    func update(_ item: NSToolbarItem, from bar: MenuBarHost?) {
        guard let bar, let i = index(in: bar.records) else {
            guard !item.isHidden || record != nil else { return }
            self.bar = nil
            record = nil
            item.isEnabled = false
            item.isHidden = true
            item.menuFormRepresentation = nil
            return
        }
        let next = bar.records[i]
        guard self.bar !== bar || record != next else { return }
        self.bar = bar
        record = next
        title = image == nil ? next.label : ""
        item.label = next.label
        item.paletteLabel = next.label
        var hint = next.label
        if let shortcut = next.shortcut, case .char(let key) = shortcut.key {
            let mods = shortcut.mods
            let symbols = (mods.control ? "⌃" : "") + (mods.option ? "⌥" : "")
                + (mods.shift ? "⇧" : "") + (mods.command ? "⌘" : "")
            hint += " (" + symbols + String(key).uppercased() + ")"
        }
        item.toolTip = hint
        toolTip = hint
        setAccessibilityLabel(next.label)
        setAccessibilityIdentifier(next.control?.label)
        setAccessibilityRole(next.checked == nil ? .button : .checkBox)
        setAccessibilityValue(next.checked.map { NSNumber(value: $0) })
        state = next.checked == true ? .on : .off
        contentTintColor = next.checked == true ? .controlAccentColor : .labelColor
        item.isEnabled = next.enabled
        item.isHidden = false
        // The main menu alone owns key equivalents. Give the overflow menu
        // its own target, validation and ref, including in label-only mode.
        let overflow = NSMenuItem()
        bar.configure(overflow, i, [:])
        overflow.keyEquivalent = ""
        item.menuFormRepresentation = overflow
    }

    @objc func invoke(_ sender: Any?) {
        guard isEnabled, let ref = record?.control else { return }
        bar?.select(ref)
    }
}

/// In toolbar windows reserve a single File, Edit and View in Mac menu order.
/// Lean supplies File. Edit and View retain the host's responder-chain items
/// except where Lean supplies the same key equivalent (even when disabled).
@MainActor
final class DesktopMenus {
    private var fileCount = 0
    private let edit: Section
    private let view: Section
    private(set) var headings: [NSMenuItem] = []

    init?(_ main: NSMenu, window: NSWindow?, toolbar: Bool = true) {
        guard let index = main.items.firstIndex(where: { $0.submenu?.title == "Edit" }) else { return nil }
        edit = Section(main.items[index])
        let menu = NSMenu(title: "View")
        if toolbar {
            let toggle = menu.addItem(withTitle: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)),
                                      keyEquivalent: "t")
            toggle.keyEquivalentModifierMask = [.command, .option]
            toggle.target = window
            menu.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)),
                         keyEquivalent: "").target = window
        }
        let heading = NSMenuItem()
        heading.submenu = menu
        main.insertItem(heading, at: index + 1)
        view = Section(heading)
    }

    func target(_ window: NSWindow?) {
        for stock in view.standard { stock.item.target = window }
    }

    func sync(_ bar: MenuBarHost, _ indices: inout [Int], _ kids: [Int?: [Int]]) {
        guard let main = bar.main else { return }
        func take(_ title: String) -> [Int] {
            guard let i = indices.firstIndex(where: { bar.records[$0].label == title }) else { return [] }
            return [indices.remove(at: i)]
        }
        let file = take("File")
        bar.sync(main, at: 1, replacing: fileCount, file, kids)
        fileCount = file.count
        headings = file.isEmpty ? [] : [main.items[1]]
        for section in [edit, view] {
            let parent = take(section.menu.title).first
            section.sync(bar, parent.flatMap { kids[$0] } ?? [], kids)
            section.heading.identifier = parent.flatMap { bar.records[$0].place }.map { .init("^\($0)") }
            if parent != nil { headings.append(section.heading) }
        }
    }

    @MainActor
    private final class Section {
        let heading: NSMenuItem
        let menu: NSMenu
        // AppKit clears duplicate key equivalents on insertion into an
        // installed menu. Compare against the original keys and remove
        // conflicting stock commands *before* inserting Lean's commands.
        struct Stock {
            let item: NSMenuItem
            let key: String
            let mask: NSEvent.ModifierFlags
        }
        let standard: [Stock]
        let separator = NSMenuItem.separator()
        var commands: [NSMenuItem] = []
        var suppressed: Set<Int> = []

        init(_ heading: NSMenuItem) {
            self.heading = heading
            menu = heading.submenu!
            standard = menu.items.map { Stock(item: $0, key: $0.keyEquivalent, mask: $0.keyEquivalentModifierMask) }
        }

        func sync(_ bar: MenuBarHost, _ indices: [Int], _ kids: [Int?: [Int]]) {
            let keys = indices.compactMap { bar.records[$0].shortcut.map(MenuHost.keyEquivalent) }
            let conflicts = Set(standard.indices.filter { i in
                let stock = standard[i]
                return !stock.key.isEmpty && keys.contains {
                    $0.0.lowercased() == stock.key.lowercased() && $0.1 == stock.mask
                }
            })
            for i in conflicts where standard[i].item.menu === menu {
                menu.removeItem(standard[i].item)
                suppressed.insert(i)
            }

            // Never replace a range that includes another owner's items.
            if !menu.items.prefix(commands.count).elementsEqual(commands, by: { $0 === $1 }) {
                for item in commands where item.menu === menu { menu.removeItem(item) }
                commands.removeAll()
            }
            bar.sync(menu, at: 0, replacing: commands.count, indices, kids)
            commands = Array(menu.items.prefix(indices.count))

            // Restore just the items we took out, beside their original
            // neighbors. System additions can arrive after the initial snapshot.
            var anchor = menu.numberOfItems
            for i in standard.indices.reversed() {
                let stock = standard[i]
                if !conflicts.contains(i), suppressed.remove(i) != nil, stock.item.menu == nil {
                    stock.item.keyEquivalent = stock.key
                    stock.item.keyEquivalentModifierMask = stock.mask
                    menu.insertItem(stock.item, at: anchor)
                }
                if stock.item.menu === menu { anchor = menu.index(of: stock.item) }
            }
            let first = menu.items.dropFirst(commands.count).first { $0 !== separator }
            let divide = !commands.isEmpty && first?.isSeparatorItem == false
            if separator.menu === menu && (!divide || menu.index(of: separator) != commands.count) {
                menu.removeItem(separator)
            }
            if divide && separator.menu == nil { menu.insertItem(separator, at: commands.count) }
        }
    }
}
