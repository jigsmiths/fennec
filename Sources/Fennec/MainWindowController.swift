import AppKit
import FennecCore
import Quartz

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    var onClose: (() -> Void)?
    var onStateChange: (() -> Void)?

    private let sidebar = SidebarViewController()
    private let panes: PanesViewController
    private let preview = PreviewViewController()
    private let splitController = NSSplitViewController()
    private var previewItem: NSSplitViewItem!
    private var viewModeItem: NSToolbarItemGroup?
    private var operations: OperationsController!
    private let statusBar = StatusBarView()
    private let operationsStatus = OperationsStatusView()
    private var operationsItem: NSToolbarItem?
    private var finder: FileFinderController?
    private var finderIndex: FinderIndex?
    private var goToFolderPanel: GoToFolderController?
    var sharedFinderIndex: FinderIndex?

    private static let viewModeID = NSToolbarItem.Identifier("viewMode")
    private static let previewToggleID = NSToolbarItem.Identifier("previewToggle")
    private static let splitToggleID = NSToolbarItem.Identifier("splitToggle")
    private static let operationsID = NSToolbarItem.Identifier("operations")
    private static let previewWidthSetKey = "previewWidthSet"
    private static let goToFolderPathKey = "goToFolderLastPath"

    private var folder: FolderViewController { panes.active.folder }

    var activeFolder: URL { panes.active.currentFolder }

    var windowState: WindowState {
        panes.state(frame: window?.frame, previewVisible: !previewItem.isCollapsed)
    }

    init(state: WindowState) {
        panes = PanesViewController(state: state)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)
        operations = OperationsController(window: window)
        panes.configurePane = { [weak self] pane in self?.configure(pane) }
        panes.onActivePaneChange = { [weak self] in self?.activePaneChanged() }
        panes.onStateChange = { [weak self] in self?.stateChanged() }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 320
        previewItem = NSSplitViewItem(inspectorWithViewController: preview)
        previewItem.minimumThickness = 220
        previewItem.maximumThickness = 520
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(NSSplitViewItem(viewController: PanesContainer(panes, statusBar: statusBar)))
        splitController.addSplitViewItem(previewItem)
        splitController.splitView.identifier = NSUserInterfaceItemIdentifier("FennecSplit")
        splitController.splitView.autosaveName = "FennecSplit"
        panes.start()

        window.delegate = self
        window.contentViewController = splitController
        // Only once the split is in the window: that restores the autosaved (shared) collapsed state, but each
        // window keeps its own preview setting.
        previewItem.isCollapsed = !state.previewVisible
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1200, height: 720))
        updateMinimumSize(split: state.panes.count == 2)
        place(window, frame: state.frame)

        let toolbar = NSToolbar(identifier: "FennecToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        sidebar.onNavigate = { [weak self] url in self?.panes.active.navigate(to: url) }
        operations.onJobsChanged = { [weak self] in self?.updateOperationsItem() }
        operations.onPlaced = { [weak self] urls in self?.reloadPanes(showing: urls) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The split view restores its saved divider positions when the window appears, so set the default after that.
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        applyDefaultPreviewWidth()
        activePaneChanged()
    }

    private func place(_ window: NSWindow, frame: CGRect?) {
        if let frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(frame, display: false)
        } else if let key = NSApp.keyWindow {
            window.setFrameTopLeftPoint(NSPoint(x: key.frame.minX + 24, y: key.frame.maxY - 24))
        } else {
            window.center()
        }
    }

    private func updateMinimumSize(split: Bool) {
        window?.minSize = NSSize(width: split ? 780 : 600, height: 360)
    }

    private func stateChanged() {
        updateMinimumSize(split: panes.isSplit)
        onStateChange?()
    }

    private func configure(_ pane: PaneController) {
        let folder = pane.folder
        folder.onOpenFolder = { [weak pane] url in pane?.navigate(to: url) }
        folder.onOpenFiles = { [weak self] urls in self?.openOrExpand(urls) }
        folder.onSelectionChange = { [weak self, weak pane] entries in
            guard let self, pane === self.panes.active else { return }
            self.selectionChanged(entries)
        }
        folder.onQuickLook = { [weak self] in self?.toggleQuickLook(nil) }
        folder.onRename = { [weak self, weak pane] url, name in
            guard let pane else { return }
            self?.rename(url, to: name, in: pane)
        }
        folder.onTransfer = { [weak self] urls, destination, mode in
            self?.operations.transfer(urls, to: destination, mode: mode)
        }
        pane.onNavigate = { [weak self, weak pane] in
            guard let self else { return }
            if pane === self.panes.active { self.activePaneChanged() }
            self.stateChanged()
        }
    }

    private func activePaneChanged() {
        let url = activeFolder
        sidebar.highlight(url)
        window?.title = PathBarView.segments(for: url).last?.name ?? url.lastPathComponent
        viewModeItem?.selectedIndex = folder.viewMode == .grid ? 1 : 0
        selectionChanged(folder.selectedEntries)
    }

    private func reloadPanes(showing urls: [URL]) {
        for pane in panes.panes {
            let path = pane.currentFolder.standardizedFileURL.path
            let here = urls.filter { $0.deletingLastPathComponent().standardizedFileURL.path == path }
            if !here.isEmpty { pane.folder.reload(selecting: here) }
        }
    }

    @objc func toggleSplit(_ sender: Any?) {
        panes.toggleSplit()
    }

    @objc func openInOtherPane(_ sender: Any?) {
        let selected = folder.selectedEntries
        let target = selected.count == 1 && selected[0].isBrowsable ? selected[0].url : activeFolder
        if let other = panes.other {
            other.navigate(to: target)
        } else {
            panes.openSplit(at: target)
        }
    }

    @objc func copyToOtherPane(_ sender: Any?) {
        transferToOtherPane(.copy)
    }

    @objc func moveToOtherPane(_ sender: Any?) {
        transferToOtherPane(.move)
    }

    private func transferToOtherPane(_ mode: TransferMode) {
        guard let other = panes.other, !selectedURLs.isEmpty else { return }
        operations.transfer(selectedURLs, to: other.currentFolder, mode: mode)
    }

    @objc func goBack(_ sender: Any?) {
        panes.active.goBack()
    }

    @objc func goForward(_ sender: Any?) {
        panes.active.goForward()
    }

    @objc func goUp(_ sender: Any?) {
        panes.active.goUp()
    }

    @objc func goToPlace(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { panes.active.navigate(to: url) }
    }

    @objc func goToFolder(_ sender: Any?) {
        guard let window else { return }
        goToFolderPanel?.close()
        let pane = panes.active
        let lastPath = UserDefaults.standard.string(forKey: Self.goToFolderPathKey) ?? ""
        let panel = GoToFolderController(base: pane.currentFolder, includeHidden: panes.showsHidden, text: lastPath)
        panel.onGo = { [weak pane] target in
            guard let pane else { return }
            switch target {
            case .folder(let url):
                pane.navigate(to: url)
                UserDefaults.standard.set(PathEntry.abbreviated(url) + "/", forKey: Self.goToFolderPathKey)
            case .item(let url):
                pane.navigate(to: url.deletingLastPathComponent(), selecting: url)
                UserDefaults.standard.set(PathEntry.abbreviated(url), forKey: Self.goToFolderPathKey)
            case .notFound:
                break
            }
        }
        panel.show(over: window)
        goToFolderPanel = panel
    }

    @objc func openSelection(_ sender: Any?) {
        folder.openSelection()
    }

    @objc func findFiles(_ sender: Any?) {
        guard let window else { return }
        finder?.close()
        let pane = panes.active
        let folder = pane.currentFolder, includeHidden = panes.showsHidden
        let index: FinderIndex
        let relativePath: String
        if let shared = sharedFinderIndex, let path = shared.relativePath(of: folder, includeHidden: includeHidden) {
            (index, relativePath) = (shared, path)
        } else if let cached = finderIndex, let path = cached.relativePath(of: folder, includeHidden: includeHidden) {
            (index, relativePath) = (cached, path)
        } else {
            index = FinderIndex(root: folder, includeHidden: includeHidden)
            finderIndex = index
            relativePath = ""
        }
        let finder = FileFinderController(index: index, folder: relativePath)
        finder.onChoose = { [weak self, weak pane] url, isBrowsable, open in
            guard let pane else { return }
            if !open {
                pane.navigate(to: url.deletingLastPathComponent(), selecting: url)
            } else if isBrowsable {
                pane.navigate(to: url)
            } else {
                self?.openOrExpand([url])
            }
        }
        finder.show(over: window)
        self.finder = finder
    }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        panes.setShowHidden(!panes.showsHidden)
    }

    @objc func showAsList(_ sender: Any?) {
        setViewMode(.list)
    }

    @objc func showAsGrid(_ sender: Any?) {
        setViewMode(.grid)
    }

    @objc private func viewModeChanged(_ sender: NSToolbarItemGroup) {
        setViewMode(sender.selectedIndex == 1 ? .grid : .list)
    }

    private func setViewMode(_ mode: ViewMode) {
        folder.setViewMode(mode)
        viewModeItem?.selectedIndex = mode == .grid ? 1 : 0
    }

    @objc func togglePreview(_ sender: Any?) {
        let show = previewItem.isCollapsed
        WindowDefaults.previewVisible = show
        if show, !UserDefaults.standard.bool(forKey: Self.previewWidthSetKey) {
            // Not animated: the divider can't be positioned while the pane is still sliding in.
            previewItem.isCollapsed = false
            applyDefaultPreviewWidth()
        } else {
            previewItem.animator().isCollapsed = !show
        }
        if show { preview.show(folder.selectedEntries, includeHidden: panes.showsHidden) }
        onStateChange?()
    }

    private func applyDefaultPreviewWidth() {
        guard !previewItem.isCollapsed, !UserDefaults.standard.bool(forKey: Self.previewWidthSetKey) else { return }
        let splitView = splitController.splitView
        splitView.layoutSubtreeIfNeeded()
        splitView.setPosition(splitView.bounds.width - 300 - splitView.dividerThickness, ofDividerAt: 1)
        UserDefaults.standard.set(true, forKey: Self.previewWidthSetKey)
    }

    private func selectionChanged(_ entries: [FileEntry]) {
        statusBar.showContents(itemCount: folder.itemCount, selection: entries)
        if !previewItem.isCollapsed { preview.show(entries, includeHidden: panes.showsHidden) }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else if !folder.selectedEntries.isEmpty {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    // AppKit declares these hooks without actor isolation but calls them on the main thread.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    private var selectedURLs: [URL] { folder.selectedEntries.map(\.url) }

    @objc func copy(_ sender: Any?) {
        FileClipboard.write(selectedURLs, cut: false)
    }

    @objc func cut(_ sender: Any?) {
        FileClipboard.write(selectedURLs, cut: true)
    }

    @objc func paste(_ sender: Any?) {
        let clipboard = FileClipboard.read()
        paste(clipboard.urls, mode: clipboard.isCut ? .move : .copy)
    }

    @objc func pasteAsMove(_ sender: Any?) {
        paste(FileClipboard.read().urls, mode: .move)
    }

    private func paste(_ urls: [URL], mode: TransferMode) {
        guard let destination = folder.currentDirectory, !urls.isEmpty else { return }
        operations.transfer(urls, to: destination, mode: mode)
        if mode == .move { FileClipboard.clear() }
    }

    @objc func moveToTrash(_ sender: Any?) {
        operations.trash(selectedURLs)
    }

    @objc func deleteImmediately(_ sender: Any?) {
        operations.deleteImmediately(selectedURLs)
    }

    private var inTrash: Bool { folder.currentDirectory.map(FinderTrash.isTrash) ?? false }

    private var canPutBack: Bool {
        inTrash && !selectedURLs.isEmpty && selectedURLs.allSatisfy { TrashLedger.shared.original(of: $0) != nil }
    }

    @objc func putBack(_ sender: Any?) {
        operations.putBack(selectedURLs)
    }

    @objc func moveTo(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty, let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Move"
        panel.message = urls.count == 1 ? "Move “\(urls[0].lastPathComponent)” to:" : "Move \(urls.count) items to:"
        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url else { return }
            operations.transfer(urls, to: destination, mode: .move)
        }
    }

    @objc func emptyTrash(_ sender: Any?) {
        operations.emptyTrash()
    }

    private func openOrExpand(_ urls: [URL]) {
        let archives = inTrash ? [] : urls.filter { ArchiveFormat(url: $0) != nil }
        operations.expand(archives)
        for url in urls where !archives.contains(url) {
            NSWorkspace.shared.open(url)
        }
    }

    private var selectedArchives: [URL] {
        let urls = selectedURLs
        return urls.allSatisfy { ArchiveFormat(url: $0) != nil } ? urls : []
    }

    @objc func compress(_ sender: Any?) {
        operations.compress(selectedURLs)
    }

    @objc func expandArchives(_ sender: Any?) {
        operations.expand(selectedArchives)
    }

    @objc func openWith(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL, !selectedURLs.isEmpty else { return }
        NSWorkspace.shared.open(selectedURLs, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private var selectedOrFolderURLs: [URL] {
        let selected = selectedURLs
        return selected.isEmpty ? folder.currentDirectory.map { [$0] } ?? [] : selected
    }

    @objc func getInfo(_ sender: Any?) {
        let entries = folder.selectedEntries
        InfoWindowController.show(entries.isEmpty
            ? folder.currentDirectory.map { [DirectoryLoader.entry(at: $0)] } ?? []
            : entries)
    }

    @objc func recalculateFolderStats(_ sender: Any?) {
        FolderStatsService.shared.recalculate(foldersToMeasure)
    }

    private var foldersToMeasure: [URL] {
        let entries = folder.selectedEntries
        if entries.isEmpty { return folder.currentDirectory.map { [$0] } ?? [] }
        return entries.filter(\.isDirectory).map(\.url)
    }

    @objc func addToSidebar(_ sender: Any?) {
        PinnedFolders.update { $0.add(foldersToPin.map(\.path)) }
    }

    private var foldersToPin: [URL] {
        let entries = folder.selectedEntries
        if entries.isEmpty { return folder.currentDirectory.map { [$0] } ?? [] }
        return entries.allSatisfy(\.isBrowsable) ? entries.map(\.url) : []
    }

    @objc func copyPath(_ sender: Any?) {
        FileClipboard.writePaths(selectedOrFolderURLs)
    }

    @objc func copyEnclosingFolderPath(_ sender: Any?) {
        FileClipboard.writePaths(FileInfoFormatting.enclosingFolders(of: selectedOrFolderURLs))
    }

    @objc func share(_ sender: Any?) {
        guard !selectedURLs.isEmpty else { return }
        let (view, rect) = folder.shareAnchor()
        NSSharingServicePicker(items: selectedURLs.map { $0 as NSURL }).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    @objc func renameSelection(_ sender: Any?) {
        folder.renameSelection()
    }

    @objc func newFolder(_ sender: Any?) {
        let folder = folder
        guard let directory = folder.currentDirectory else { return }
        Task {
            if let created = await operations.newFolder(in: directory) {
                folder.reload(selecting: [created], thenRename: true)
            }
        }
    }

    private func rename(_ url: URL, to name: String, in pane: PaneController) {
        Task {
            let renamed = await operations.rename(url, to: name)
            pane.folder.reload(selecting: [renamed ?? url])
        }
    }

    private func updateOperationsItem() {
        operationsStatus.show(operations.visibleJobs)
        operationsItem?.isHidden = operations.visibleJobs.isEmpty
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let history = panes.active.history
        switch menuItem.action {
        case #selector(goBack(_:)): return history.canGoBack
        case #selector(goForward(_:)): return history.canGoForward
        case #selector(goUp(_:)): return history.canGoUp
        case #selector(toggleQuickLook(_:)): return !folder.selectedEntries.isEmpty
        case #selector(putBack(_:)): return canPutBack
        case #selector(moveToTrash(_:)): return !inTrash && !folder.selectedEntries.isEmpty
        case #selector(newFolder(_:)): return !inTrash
        case #selector(compress(_:)):
            let urls = selectedURLs
            menuItem.title = urls.count == 1 ? "Compress “\(urls[0].lastPathComponent)”"
                : urls.count > 1 ? "Compress \(urls.count) Items" : "Compress"
            return !inTrash && !urls.isEmpty
        case #selector(expandArchives(_:)): return !inTrash && !selectedArchives.isEmpty
        case #selector(recalculateFolderStats(_:)): return !inTrash && !foldersToMeasure.isEmpty
        case #selector(addToSidebar(_:)):
            let pins = foldersToPin
            return !inTrash && !pins.isEmpty && !pins.allSatisfy { PinnedFolders.favorites.contains($0.path) }
        case #selector(copy(_:)), #selector(cut(_:)), #selector(deleteImmediately(_:)),
             #selector(share(_:)), #selector(openWith(_:)), #selector(moveTo(_:)):
            return !folder.selectedEntries.isEmpty
        case #selector(getInfo(_:)), #selector(copyPath(_:)), #selector(copyEnclosingFolderPath(_:)):
            return !selectedOrFolderURLs.isEmpty
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)):
            return panes.isSplit && !folder.selectedEntries.isEmpty
        case #selector(renameSelection(_:)): return !inTrash && folder.selectedEntries.count == 1
        case #selector(paste(_:)), #selector(pasteAsMove(_:)):
            return !inTrash && FileClipboard.hasFiles && folder.currentDirectory != nil
        case #selector(toggleSplit(_:)):
            menuItem.state = panes.isSplit ? .on : .off
        case #selector(toggleHiddenFiles(_:)):
            menuItem.state = panes.showsHidden ? .on : .off
        case #selector(showAsList(_:)):
            menuItem.state = folder.viewMode == .list ? .on : .off
        case #selector(showAsGrid(_:)):
            menuItem.state = folder.viewMode == .grid ? .on : .off
        case #selector(togglePreview(_:)):
            menuItem.title = previewItem.isCollapsed ? "Show Preview" : "Hide Preview"
        default: break
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func windowDidMove(_ notification: Notification) {
        onStateChange?()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        onStateChange?()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.operationsID, Self.viewModeID,
         Self.splitToggleID, Self.previewToggleID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch id {
        case Self.viewModeID:
            let images = ["list.bullet", "square.grid.2x2"].compactMap {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)
            }
            let group = NSToolbarItemGroup(
                itemIdentifier: id, images: images, selectionMode: .selectOne,
                labels: ["List", "Grid"], target: self, action: #selector(viewModeChanged(_:)))
            group.label = "View"
            group.selectedIndex = folder.viewMode == .grid ? 1 : 0
            viewModeItem = group
            return group
        case Self.previewToggleID:
            return button(id, "Preview", "sidebar.right", #selector(togglePreview(_:)))
        case Self.splitToggleID:
            return button(id, "Split Panes", "rectangle.split.2x1", #selector(toggleSplit(_:)))
        case Self.operationsID:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Operations"
            item.view = operationsStatus
            item.isHidden = operations.visibleJobs.isEmpty
            operationsItem = item
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = action
        return item
    }
}

extension MainWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        folder.selectedEntries.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let entries = folder.selectedEntries
        return index < entries.count ? entries[index].url as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        folder.forwardKey(event)
        return true
    }
}
