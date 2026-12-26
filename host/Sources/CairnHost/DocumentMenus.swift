import AppKit
import CairnFrame

/// Install once, before attaching any toolbar. Keep the original stock
/// commands across switches. Give each ownership interval a fresh target,
/// even on A -> B -> A with identical claim refs.
@MainActor final class DocumentMenus: NSObject {
    let main: CommandMenu
    private let desktop: DesktopMenus
    private weak var owner: DocumentWindow?
    private var epoch = 0
    private var bar: MenuBarHost?
    private var recent = NSMenuItem()
    private var templateItem = NSMenuItem()
    private var closeItem = NSMenuItem()
    private weak var closeOwner: DocumentWindow?
    private var emptyFile: NSMenuItem?
    weak var coordinator: DocumentCoordinator?

    init(_ config: CairnDocumentApp.Config) {
        let menu = CairnApp.menu(title: config.title) as! CommandMenu
        let windowMenu = menu.items.first { $0.submenu?.title == "Window" }?.submenu
        if let stock = windowMenu?.item(withTitle: "Close") { windowMenu?.removeItem(stock) }
        NSApp.mainMenu = menu
        main = menu
        desktop = DesktopMenus(menu, window: nil, toolbar: config.toolbar != nil)!
    }

    func select(_ document: DocumentWindow?) {
        if let document, document.faulted {
            select(nil)
            installClose(document, file: nil)
            return
        }
        if owner !== document || (document == nil && closeOwner != nil) {
            clear()
            owner = document
            desktop.target(document?.window)
            main.view = document?.view
        }
        if let document { update(document) }
        else if emptyFile == nil {
            let file = NSMenu(title: "File")
            file.addItem(withTitle: "New", action: #selector(new), keyEquivalent: "n").target = self
            file.addItem(withTitle: "Open…", action: #selector(open), keyEquivalent: "o").target = self
            let item = NSMenuItem()
            item.submenu = file
            main.insertItem(item, at: 1)
            emptyFile = item
            installRecent()
        }
    }

    private func clear() {
        epoch += 1
        if let emptyFile { main.removeItem(emptyFile) }
        emptyFile = nil
        templateItem.menu?.removeItem(templateItem)
        recent.menu?.removeItem(recent)
        closeItem.menu?.removeItem(closeItem)
        closeOwner = nil
        bar?.remove()
        bar = nil
        main.documentBar = nil
    }

    func update(_ document: DocumentWindow) {
        guard owner === document else { return }
        guard let surface = document.surfaces.surfaces.first(where: { $0.kind == .menuBar }) else {
            clear()
            installClose(document, file: nil)
            return
        }
        if bar?.place != surface.place {
            clear()
            let target = MenuBarHost(place: surface.place, main: main) { [weak self, weak document, epoch] events in
                guard let self, self.epoch == epoch, let document, self.owner === document else { return 0 }
                return document.view.sendEditing(events)
            }
            target.desktop = desktop
            bar = target
            main.documentBar = target
        }
        guard bar?.records != surface.status.menu || closeOwner !== document else { return }
        templateItem.menu?.removeItem(templateItem)
        recent.menu?.removeItem(recent)
        closeItem.menu?.removeItem(closeItem)
        bar?.update(surface.status.menu)
        let file = main.items.first(where: { $0.submenu?.title == "File" })?.submenu
        installClose(document, file: file)
        installRecent()
    }

    private func installClose(_ document: DocumentWindow, file: NSMenu?) {
        closeItem.menu?.removeItem(closeItem)
        closeOwner = document
        closeItem = NSMenuItem(title: "Close", action: #selector(closeDocument), keyEquivalent: "w")
        closeItem.target = self
        let window = main.items.first { $0.submenu?.title == "Window" }?.submenu
        (file ?? window)?.addItem(closeItem)
    }

    func installRecent() {
        templateItem.menu?.removeItem(templateItem)
        recent.menu?.removeItem(recent)
        guard let file = main.items.first(where: { $0.submenu?.title == "File" })?.submenu,
              let coordinator else { return }
        if let template = coordinator.config.template {
            templateItem = NSMenuItem(title: template.title, action: #selector(newFromTemplate), keyEquivalent: "")
            templateItem.target = self
            file.insertItem(templateItem, at: min(1, file.numberOfItems))
        }
        let urls = coordinator.presentation.recentURLs
        guard !urls.isEmpty else { return }
        let menu = NSMenu(title: "Open Recent")
        let names = Dictionary(grouping: urls, by: \.lastPathComponent)
        for url in urls {
            let title = names[url.lastPathComponent]?.count == 1 ? url.lastPathComponent : url.path
            let item = menu.addItem(withTitle: title, action: #selector(reopen), keyEquivalent: "")
            item.target = self
            item.representedObject = url
        }
        recent = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        recent.submenu = menu
        file.insertItem(recent, at: min(templateItem.menu == nil ? 2 : 3, file.numberOfItems))
    }

    @objc private func newFromTemplate(_ sender: NSMenuItem) {
        guard sender === templateItem, sender.menu != nil, let coordinator,
              let template = coordinator.config.template else { return }
        // Import an independent, unbound copy. Only the linked app decodes it.
        coordinator.recover("", bytes: template.bytes)
    }

    @objc private func reopen(_ sender: NSMenuItem) {
        guard recent.menu != nil, sender.menu === recent.submenu,
              let url = sender.representedObject as? URL else { return }
        coordinator?.open(url)
    }

    @objc private func closeDocument(_ sender: NSMenuItem) {
        guard sender === closeItem, sender.menu != nil, let owner = closeOwner,
              owner === coordinator?.main, owner.ready || owner.faulted else { return }
        owner.window.performClose(sender)
    }

    @objc private func new() { if owner == nil { coordinator?.newDocument() } }
    @objc private func open() { if owner == nil { coordinator?.pickDocument() } }
}
