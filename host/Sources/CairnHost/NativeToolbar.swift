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

    public init(identifier: String, items: [Item]) {
        self.identifier = identifier
        self.items = items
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

    init(_ layout: NativeToolbar, window: NSWindow, live: Bool, main: NSMenu?) {
        menus = main.flatMap { DesktopMenus($0, window: window) }
        self.layout = layout
        toolbar = NSToolbar(identifier: live ? layout.identifier : UUID().uuidString)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = live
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
        button.bezelStyle = .toolbar
        button.refusesFirstResponder = true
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
    private weak var bar: MenuBarHost?
    private var record: MenuRecord?

    func update(_ item: NSToolbarItem, from bar: MenuBarHost?) {
        guard let bar, let i = bar.records.firstIndex(where: {
            $0.kind == .item && $0.control.map(refs.contains) == true
        }) else {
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
        item.toolTip = next.label
        setAccessibilityLabel(next.label)
        setAccessibilityIdentifier(next.control?.label)
        setAccessibilityRole(next.checked == nil ? .button : .checkBox)
        setAccessibilityValue(next.checked.map { NSNumber(value: $0) })
        state = next.checked == true ? .on : .off
        contentTintColor = next.checked == true ? .controlAccentColor : nil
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

    init?(_ main: NSMenu, window: NSWindow) {
        guard let index = main.items.firstIndex(where: { $0.submenu?.title == "Edit" }) else { return nil }
        edit = Section(main.items[index])
        let menu = NSMenu(title: "View")
        let toggle = menu.addItem(withTitle: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)),
                                  keyEquivalent: "t")
        toggle.keyEquivalentModifierMask = [.command, .option]
        toggle.target = window
        menu.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)),
                     keyEquivalent: "").target = window
        let heading = NSMenuItem()
        heading.submenu = menu
        main.insertItem(heading, at: index + 1)
        view = Section(heading)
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
        let standard: [NSMenuItem]
        let separator = NSMenuItem.separator()
        var count = 0

        init(_ heading: NSMenuItem) {
            self.heading = heading
            menu = heading.submenu!
            standard = menu.items
        }

        func sync(_ bar: MenuBarHost, _ indices: [Int], _ kids: [Int?: [Int]]) {
            bar.sync(menu, at: 0, replacing: count, indices, kids)
            count = indices.count
            let commands = menu.items.prefix(count)
            var tail = standard.filter { item in
                item.keyEquivalent.isEmpty || !commands.contains {
                    $0.keyEquivalent.lowercased() == item.keyEquivalent.lowercased()
                        && $0.keyEquivalentModifierMask == item.keyEquivalentModifierMask
                }
            }
            if count > 0, tail.first?.isSeparatorItem == false { tail.insert(separator, at: 0) }
            if menu.items.dropFirst(count).elementsEqual(tail) { return }
            while menu.numberOfItems > count { menu.removeItem(at: count) }
            for item in tail { menu.addItem(item) }
        }
    }
}
