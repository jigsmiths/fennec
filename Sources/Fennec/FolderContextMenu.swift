import AppKit
import FennecCore

@MainActor
enum FolderContextMenu {
    static func make(for entries: [FileEntry]) -> NSMenu {
        let menu = NSMenu()
        if entries.isEmpty {
            add(to: menu, [
                item("New Folder", #selector(MainWindowController.newFolder(_:))),
                .separator(),
                item("Get Info", #selector(MainWindowController.getInfo(_:))),
                item("Recalculate Folder Stats", #selector(MainWindowController.recalculateFolderStats(_:))),
                item("Add to Sidebar", #selector(MainWindowController.addToSidebar(_:))),
                item("Copy as Pathname", #selector(MainWindowController.copyPath(_:))),
                item("Copy Enclosing Folder Path", #selector(MainWindowController.copyEnclosingFolderPath(_:))),
                .separator(),
                item("Paste", #selector(MainWindowController.paste(_:))),
                .separator(),
                item("Show Hidden Files", #selector(MainWindowController.toggleHiddenFiles(_:))),
            ])
            return menu
        }

        menu.addItem(item("Open", #selector(MainWindowController.openSelection(_:))))
        if let openWith = openWithItem(for: entries) { menu.addItem(openWith) }
        if entries.count == 1, entries[0].isBrowsable {
            menu.addItem(item("Open in Other Pane", #selector(MainWindowController.openInOtherPane(_:))))
        }
        if entries.allSatisfy(\.isBrowsable) {
            menu.addItem(item("Add to Sidebar", #selector(MainWindowController.addToSidebar(_:))))
        }
        add(to: menu, [
            .separator(),
            item("Quick Look", #selector(MainWindowController.toggleQuickLook(_:))),
            item("Get Info", #selector(MainWindowController.getInfo(_:))),
        ])
        if entries.contains(where: \.isDirectory) {
            menu.addItem(item("Recalculate Folder Stats", #selector(MainWindowController.recalculateFolderStats(_:))))
        }
        menu.addItem(item("Rename", #selector(MainWindowController.renameSelection(_:))))
        menu.addItem(item("Compress", #selector(MainWindowController.compress(_:))))
        if entries.allSatisfy({ ArchiveFormat(url: $0.url) != nil }) {
            menu.addItem(item("Expand", #selector(MainWindowController.expandArchives(_:))))
        }
        add(to: menu, [
            .separator(),
            item("Copy", #selector(MainWindowController.copy(_:))),
            item("Cut", #selector(MainWindowController.cut(_:))),
            item("Copy as Pathname", #selector(MainWindowController.copyPath(_:))),
            item("Copy Enclosing Folder Path", #selector(MainWindowController.copyEnclosingFolderPath(_:))),
            .separator(),
            shareItem(for: entries),
            .separator(),
            item("Move to Trash", #selector(MainWindowController.moveToTrash(_:))),
        ])
        return menu
    }

    static func makeForTrash(_ entries: [FileEntry]) -> NSMenu {
        let menu = NSMenu()
        if entries.isEmpty {
            menu.addItem(item("Empty Trash…", #selector(MainWindowController.emptyTrash(_:))))
            return menu
        }
        add(to: menu, [
            item("Open", #selector(MainWindowController.openSelection(_:))),
            item("Quick Look", #selector(MainWindowController.toggleQuickLook(_:))),
            item("Get Info", #selector(MainWindowController.getInfo(_:))),
            .separator(),
            item("Put Back", #selector(MainWindowController.putBack(_:))),
            item("Move To…", #selector(MainWindowController.moveTo(_:))),
            .separator(),
            item("Copy", #selector(MainWindowController.copy(_:))),
            item("Copy as Pathname", #selector(MainWindowController.copyPath(_:))),
            .separator(),
            item("Delete Immediately…", #selector(MainWindowController.deleteImmediately(_:))),
        ])
        return menu
    }

    private static func shareItem(for entries: [FileEntry]) -> NSMenuItem {
        let picker = NSSharingServicePicker(items: entries.map { $0.url as NSURL })
        let item = picker.standardShareMenuItem
        item.representedObject = picker
        return item
    }

    private static func openWithItem(for entries: [FileEntry]) -> NSMenuItem? {
        guard let first = entries.first, entries.allSatisfy({ !$0.isBrowsable }) else { return nil }
        let workspace = NSWorkspace.shared
        let apps = workspace.urlsForApplications(toOpen: first.url)
        guard !apps.isEmpty else { return nil }
        let defaultApp = workspace.urlForApplication(toOpen: first.url)?.standardizedFileURL

        let submenu = NSMenu()
        var others: [NSMenuItem] = []
        var seen = Set<String>()
        for app in apps where seen.insert(app.standardizedFileURL.path).inserted {
            let isDefault = app.standardizedFileURL == defaultApp
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let appItem = item(isDefault ? "\(name) (default)" : name, #selector(MainWindowController.openWith(_:)))
            appItem.representedObject = app
            let icon = workspace.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            appItem.image = icon
            if isDefault {
                submenu.addItem(appItem)
                submenu.addItem(.separator())
            } else {
                others.append(appItem)
            }
        }
        others.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.forEach(submenu.addItem)

        let holder = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        holder.submenu = submenu
        return holder
    }

    private static func add(to menu: NSMenu, _ items: [NSMenuItem]) {
        items.forEach(menu.addItem)
    }

    private static func item(_ title: String, _ action: Selector) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: "")
    }
}
