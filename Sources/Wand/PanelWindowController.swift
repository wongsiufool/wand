//
//  PanelWindowController.swift
//  Wand
//
//  The remote panel (design v23 ①, ARCH-08): sidebar + content (diagram / list / settings)
//  + inspector in a split view, sized to the screen and adaptive to the window width
//

import AppKit
import WandCore

final class PanelWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuDelegate {
    private weak var manager: MenuBarManager?
    private let appStatus: AppStatus
    private let split = NSSplitViewController()
    private let sidebar = PanelSidebarViewController()
    private let content: PanelContentViewController
    private let inspector: PanelInspectorViewController
    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!

    private var page: PanelPage = .mapping
    private var showsList = false
    private var selectedKey: String? = "siri"
    private var selector = DiagramRemoteSelector()
    private var lastPressSeen: (DeviceID, TimeInterval)?
    private var switchNotice: String?
    private var noticeTimer: Timer?
    private var justUsedTimer: Timer?
    private var lastColumns: PanelWindowMetrics.Columns?
    private let viewMode = NSSegmentedControl()
    /// Kept alive while its menu is open (FEAT-02).
    private var addProfileMenu: AddProfileMenu?

    init(manager: MenuBarManager) {
        self.manager = manager
        appStatus = manager.appStatus
        content = PanelContentViewController(manager: manager)
        inspector = PanelInspectorViewController(manager: manager)
        let visible = NSScreen.main?.visibleFrame.size ?? PanelWindowMetrics.defaultSize
        let size = PanelWindowMetrics.initialSize(visibleFrame: visible)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = PanelWindowMetrics.minimumSize
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        if #available(macOS 11.0, *) { window.toolbarStyle = .unified }
        super.init(window: window)
        window.delegate = self
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged), name: AppStatus.didChange, object: appStatus)
        statusChanged()
        // F1: setting the split view controller as content shrinks the window to its fitting
        // size; size it again once everything is in place, then center.
        window.layoutIfNeeded()
        window.setContentSize(size)
        applyColumns(force: true)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        noticeTimer?.invalidate()
        justUsedTimer?.invalidate()
    }

    private func build() {
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 260
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 460
        if #available(macOS 14.0, *) {
            inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        } else {
            // macOS 11–13: an ordinary item with its own separator line (drawn by the inspector).
            inspectorItem = NSSplitViewItem(viewController: inspector)
        }
        // P2: a fixed width per breakpoint (300 / 280, set in applyColumns); content wraps.
        inspectorItem.minimumThickness = 300
        inspectorItem.maximumThickness = 300
        inspectorItem.canCollapse = true
        // Collapsing either side column gives its space to the content, never resizes the window.
        inspectorItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        split.splitViewItems = [sidebarItem, contentItem, inspectorItem]
        split.splitView.autosaveName = "WandPanelSplit"
        window?.contentViewController = split

        sidebar.onSelectPage = { [weak self] page in self?.show(page) }
        // FEAT-02: app profiles.
        sidebar.onSelectProfile = { [weak self] id in self?.editProfile(id) }
        sidebar.onAddProfile = { [weak self] row in self?.showAddProfileMenu(at: row) }
        sidebar.onDeleteProfile = { [weak self] id in self?.confirmDeleteProfile(id) }
        manager?.onActiveProfileChanged = { [weak self] _ in self?.refreshProfiles() }
        refreshProfiles()
        content.diagram.onSelect = { [weak self] key in self?.select(key) }
        content.diagram.onActivate = { [weak self] key in self?.activate(key) }
        content.diagram.labelProvider = { [weak manager] key in manager?.panelLabel(key) ?? .init(single: "", double: nil, isEmpty: true) }
        content.list.onSelect = { [weak self] key in self?.select(key) }
        content.list.onActivate = { [weak self] key in self?.activate(key) }
        content.onChooseRemote = { [weak self] choice in
            self?.selector.choose(choice)
            self?.statusChanged()
        }
        content.onOpenPairingGuide = { [weak manager] in manager?.showPairingGuide() }
        content.general.onReset = { [weak self] in self?.mappingsChanged() }
        content.general.onVolumeKeysChanged = { [weak self] in
            self?.mappingsChanged()
            self?.inspector.rebuild()
        }
        content.permissions.onOpenSetup = { [weak manager] in manager?.showOnboarding() }
        content.permissions.onRetry = { [weak manager] in manager?.onRetryEventTap?() }
        inspector.onChange = { [weak self] in self?.mappingsChanged() }

        let toolbar = NSToolbar(identifier: "WandPanelToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar

        show(.mapping)
        select(selectedKey)
        window?.initialFirstResponder = content.diagram
    }

    // MARK: Pages and selection

    func show(_ page: PanelPage) {
        self.page = page
        sidebar.select(page, profile: manager?.editingProfile)
        content.show(page: page, list: showsList)
        setViewModeItemShown(page == .mapping)
        // Settings pages have no inspector.
        let collapse = page != .mapping
        if inspectorItem.isCollapsed != collapse { inspectorItem.isCollapsed = collapse }
        switch page {
        case .mapping:
            window?.title = tr("panel.section.mapping")
            if let id = manager?.editingProfile, let profile = manager?.configuration.app(id) {
                setSubtitle(String(format: tr("panel.subtitle.app"), profile.name))
            } else {
                setSubtitle(tr("panel.subtitle.global"))
            }
        case .general:
            window?.title = tr("settings.general")
            setSubtitle(tr("settings.subtitle"))
            content.general.refresh()
        case .permissions:
            window?.title = tr("sidebar.permissions")
            setSubtitle(tr("perm.subtitle"))
        }
    }

    /// The diagram / list switch only exists on the mapping page.
    private func setViewModeItemShown(_ shown: Bool) {
        guard let toolbar = window?.toolbar else { return }
        let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.viewModeItem }
        if shown, index == nil, let more = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.moreItem }) {
            toolbar.insertItem(withItemIdentifier: Self.viewModeItem, at: more)
        } else if !shown, let index = index {
            toolbar.removeItem(at: index)
        }
    }

    private func setSubtitle(_ text: String) {
        if #available(macOS 11.0, *) { window?.subtitle = text }
    }

    func select(_ key: String?) {
        selectedKey = key
        content.diagram.selectedKey = key
        content.list.selectedKey = key
        inspector.show(key: key, outline: selector.outline)
    }

    /// Space / Return / double-click on a key: open its click action's picker.
    private func activate(_ key: String) {
        select(key)
        if inspectorItem.isCollapsed { inspectorItem.isCollapsed = false }
        DispatchQueue.main.async { [weak self] in self?.inspector.openPicker(.single) }
    }

    private func mappingsChanged() {
        content.diagram.reload()
        content.list.reload()
        refreshProfiles()
    }

    // MARK: App profiles (FEAT-02)

    private func refreshProfiles() {
        guard let manager = manager else { return }
        sidebar.setProfiles(manager.appProfiles.map {
            .init(bundleID: $0.bundleID, name: $0.name, count: $0.overriddenButtons.count, isActive: manager.activeProfile == $0.bundleID)
        })
    }

    /// The sidebar chose a profile (nil = global): the diagram, list and inspector show it.
    func editProfile(_ id: String?) {
        guard let manager = manager else { return }
        inspector.cancelLearning()
        manager.editingProfile = id
        sidebar.select(.mapping, profile: manager.editingProfile)
        show(.mapping)
        mappingsChanged()
        inspector.show(key: selectedKey, outline: selector.outline, force: true)
    }

    private func showAddProfileMenu(at row: NSView) {
        guard let manager = manager else { return }
        let builder = AddProfileMenu(existing: Set(manager.appProfiles.map(\.bundleID)))
        builder.onChoose = { [weak self] id, name in
            self?.manager?.addProfile(bundleID: id, name: name)
            self?.editProfile(id)
        }
        addProfileMenu = builder
        builder.makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: row.bounds.height + 4), in: row)
    }

    private func confirmDeleteProfile(_ id: String) {
        guard let manager = manager, let profile = manager.configuration.app(id), let window = window else { return }
        let alert = NSAlert()
        alert.messageText = String(format: tr("profile.delete.title"), profile.name)
        alert.informativeText = tr("profile.delete.body")
        alert.addButton(withTitle: tr("profile.delete.confirm"))
        alert.addButton(withTitle: tr("alert.cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let wasEditing = manager.editingProfile == id
            manager.removeProfile(id)
            if wasEditing { self?.editProfile(nil) } else { self?.mappingsChanged() }
        }
    }

    @objc private func copyProfile(_ sender: Any?) {
        guard let manager = manager, let source = manager.editingProfile, let window = window,
              let anchor = window.contentView else { return }
        let builder = AddProfileMenu(existing: Set(manager.appProfiles.map(\.bundleID)))
        builder.onChoose = { [weak self] id, name in
            self?.manager?.addProfile(bundleID: id, name: name, copyingFrom: source)
            self?.editProfile(id)
        }
        addProfileMenu = builder
        let point = NSPoint(x: anchor.bounds.maxX - 260, y: anchor.bounds.maxY - 52)
        builder.makeMenu().popUp(positioning: nil, at: point, in: anchor)
    }

    /// Asks first (design v2.5: the warning lives in the confirmation, not in a red menu item).
    @objc private func revertAllOverrides(_ sender: Any?) {
        guard let manager = manager, let id = manager.editingProfile, let profile = manager.configuration.app(id),
              let window = window else { return }
        let alert = NSAlert()
        alert.messageText = String(format: tr("profile.revertAll.title"), profile.name, profile.overriddenButtons.count)
        alert.informativeText = tr("profile.revertAll.body")
        alert.addButton(withTitle: tr("profile.revertAll.confirm"))
        alert.addButton(withTitle: tr("alert.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            manager.revertAllOverrides(of: id)
            self?.mappingsChanged()
            self?.inspector.rebuild()
        }
    }

    @objc private func deleteEditedProfile(_ sender: Any?) {
        guard let id = manager?.editingProfile else { return }
        confirmDeleteProfile(id)
    }

    /// The More menu: the profile actions when an app profile is shown, then Reset (design ③).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if page == .mapping, let manager = manager, let id = manager.editingProfile, let profile = manager.configuration.app(id) {
            let items: [(String, Selector, Bool)] = [
                (String(format: tr("profile.copyAs"), profile.name), #selector(copyProfile(_:)), true),
                (tr("profile.revertAll"), #selector(revertAllOverrides(_:)), !profile.overrides.isEmpty),
                (String(format: tr("profile.delete"), profile.name), #selector(deleteEditedProfile(_:)), true),
            ]
            for (title, action, enabled) in items {
                let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let reset = NSMenuItem(title: tr("settings.reset.button"), action: #selector(resetFromMenu), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)
    }

    @objc private func toggleInspector(_ sender: Any?) {
        inspectorItem.animator().isCollapsed.toggle()
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        setListMode(sender.selectedSegment == 1)
        if showsList { content.list.focus() } else { window?.makeFirstResponder(content.diagram) }
    }

    /// Diagram or list (the toolbar's view switch).
    func setListMode(_ list: Bool) {
        showsList = list
        viewMode.selectedSegment = list ? 1 : 0
        content.show(page: page, list: list)
    }

    // MARK: Status

    @objc private func statusChanged() {
        let now = appStatus.now
        let roster = appStatus.roster
        let connected = roster.rows.filter(\.isConnected).map {
            DiagramRemoteSelector.Remote(id: $0.id, model: $0.model, lastUsed: max($0.lastUsed, appStatus.lastPress[$0.id] ?? 0))
        }
        if let change = selector.update(connected: connected),
           let from = roster.entries[change.from], let to = roster.entries[change.to] {
            showNotice(String(format: tr("remotes.switched"), appStatus.displayName(of: from), appStatus.displayName(of: to)))
        }
        if let device = appStatus.lastPressedDevice, let time = appStatus.lastPress[device],
           lastPressSeen.map({ $0.0 != device || $0.1 != time }) ?? true {
            lastPressSeen = (device, time)
            selector.pressed(device)
        }
        let outline = selector.outline
        if content.diagram.outline != outline {
            content.diagram.outline = outline
            content.list.outline = outline
            inspector.show(key: selectedKey, outline: outline)
        }

        // Sidebar remotes (row logic: PanelRemoteRow, WandCore).
        let multi = roster.connectedCount >= 2
        let entries = roster.rows
        let panelRows = PanelRemoteRow.rows(entries: entries, lastPress: appStatus.lastPress, now: now,
                                            cursorDevice: appStatus.cursorDevice, shown: selector.shownDevice)
        var refreshAt: TimeInterval?
        for row in panelRows where row.justUsed {
            if let t = appStatus.lastPress[row.id] { refreshAt = min(refreshAt ?? .infinity, t + PanelRemoteRow.justUsedSeconds) }
        }
        let rows = zip(entries, panelRows).map { entry, row -> PanelSidebarViewController.RemoteRow in
            let status = [entry.model.modelNumber, row.justUsed ? tr("remotes.justUsed") : RemoteRowStatus(entry, now: now).displayText]
                .compactMap { $0 }.joined(separator: " · ")
            return .init(name: appStatus.displayName(of: entry), model: entry.model, status: status, isConnected: entry.isConnected,
                         battery: entry.isConnected ? entry.battery : nil, justUsed: row.justUsed,
                         drivesCursor: row.drivesCursor, isShown: row.isShown)
        }
        sidebar.setRemotes(rows, summary: summary(connected: roster.connectedCount, total: roster.totalCount))
        justUsedTimer?.invalidate()
        if let at = refreshAt {
            justUsedTimer = Timer.scheduledTimer(withTimeInterval: max(0.1, at - now + 0.05), repeats: false) { [weak self] _ in self?.statusChanged() }
        }

        // Permissions.
        let banner = PermissionBanner(appStatus.permission)
        sidebar.setPermissionsOK(banner == .none && appStatus.permission?.eventTapRunning != false)
        content.permissions.status = appStatus.permission
        content.setBanner(banner)

        // Context row.
        let choices = roster.rows.filter(\.isConnected).map { (id: $0.id, name: appStatus.displayName(of: $0)) }
        let note: PanelContentViewController.Note
        if let notice = switchNotice {
            note = .info(notice)
        } else if roster.connectedCount == 0 {
            note = .noRemote
        } else if multi {
            note = .plain(String(format: tr("panel.context.shared"), roster.connectedCount))
        } else {
            note = .none
        }
        content.setContext(remotes: choices, choice: selector.choice, locked: selector.isLocked, note: note)
        content.diagram.reload()
    }

    private func summary(connected: Int, total: Int) -> String {
        switch RemoteSectionCount(connected: connected, total: total) {
        case .none: return ""
        case .count(let n): return String(format: tr("menu.remotes.count"), n)
        case let .partial(c, t): return String(format: tr("menu.remotes.partial"), c, t)
        }
    }

    private func showNotice(_ text: String) {
        switchNotice = text
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            self?.switchNotice = nil
            self?.statusChanged()
        }
    }

    // MARK: Window

    func windowDidResize(_ notification: Notification) { applyColumns(force: false) }

    /// Width breakpoints (design §3): sidebar and inspector widths, the sidebar collapsing below 980.
    private func applyColumns(force: Bool) {
        guard let window = window else { return }
        let columns = PanelWindowMetrics.columns(forWindowWidth: window.frame.width)
        guard force || columns != lastColumns else { return }
        let sidebarChanged = lastColumns?.sidebarVisible != columns.sidebarVisible
        lastColumns = columns
        if force || sidebarChanged { sidebarItem.isCollapsed = !columns.sidebarVisible }
        let splitView = split.splitView
        inspectorItem.minimumThickness = columns.inspectorWidth
        inspectorItem.maximumThickness = columns.inspectorWidth
        if !sidebarItem.isCollapsed { splitView.setPosition(columns.sidebarWidth, ofDividerAt: 0) }
        if !inspectorItem.isCollapsed { splitView.setPosition(splitView.bounds.width - columns.inspectorWidth, ofDividerAt: 1) }
    }

    func windowWillClose(_ notification: Notification) {
        inspector.cancelLearning()
        selector.panelClosed()
    }

    func windowDidResignKey(_ notification: Notification) {
        inspector.cancelLearning()
    }

    // MARK: Toolbar

    private static let viewModeItem = NSToolbarItem.Identifier("viewMode")
    private static let moreItem = NSToolbarItem.Identifier("more")
    private static let inspectorItemID = NSToolbarItem.Identifier("inspector")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var items: [NSToolbarItem.Identifier] = [.toggleSidebar]
        if #available(macOS 11.0, *) { items.append(.sidebarTrackingSeparator) }
        items += [.flexibleSpace, Self.viewModeItem, Self.moreItem, Self.inspectorItemID]
        return items
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.viewModeItem:
            viewMode.segmentCount = 2
            viewMode.trackingMode = .selectOne
            viewMode.setImage(NSImage(systemSymbolName: "rectangle.portrait", accessibilityDescription: tr("toolbar.diagram")), forSegment: 0)
            viewMode.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: tr("toolbar.list")), forSegment: 1)
            viewMode.setToolTip(tr("toolbar.diagram"), forSegment: 0)
            viewMode.setToolTip(tr("toolbar.list"), forSegment: 1)
            viewMode.selectedSegment = showsList ? 1 : 0
            viewMode.target = self
            viewMode.action = #selector(viewModeChanged(_:))
            viewMode.setAccessibilityLabel(tr("toolbar.viewMode"))
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = viewMode
            item.label = tr("toolbar.viewMode")
            return item
        case Self.moreItem:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: tr("toolbar.more"))
            item.label = tr("toolbar.more")
            item.toolTip = tr("toolbar.more")
            item.showsIndicator = false
            let menu = NSMenu()
            menu.delegate = self
            menuNeedsUpdate(menu)
            item.menu = menu
            return item
        case Self.inspectorItemID:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: tr("toolbar.inspector"))
            item.label = tr("toolbar.inspector")
            item.toolTip = tr("toolbar.inspector")
            item.target = self
            item.action = #selector(toggleInspector(_:))
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    @objc private func resetFromMenu() {
        show(.general)
        content.general.confirmReset()
    }
}

/// The content column: the context row (remote picker, or the permission banner in its place
/// — v23), then the diagram, the list, or a settings page.
final class PanelContentViewController: NSViewController {
    enum Note: Equatable {
        case none
        case plain(String)
        case info(String)
        case noRemote
    }

    let diagram = PanelDiagramView()
    let list = PanelListView()
    let general = PanelGeneralView()
    let permissions = PanelPermissionsView()
    var onChooseRemote: ((DiagramRemoteSelector.Choice) -> Void)?
    var onOpenPairingGuide: (() -> Void)?

    private weak var manager: MenuBarManager?
    private let banner = PermissionBannerView()
    private let contextRow = NSStackView()
    private let remotePopup = NSPopUpButton()
    private let noteIcon = NSImageView()
    private let noteLabel = NSTextField(labelWithString: "")
    private let guideButton = NSButton(title: tr("onboarding.pairingGuide"), target: nil, action: nil)
    private var page: PanelPage = .mapping
    private var showsList = false
    private var bannerVisible = false

    init(manager: MenuBarManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
        list.manager = manager
        general.manager = manager
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let root = ContentBackgroundView()
        remotePopup.controlSize = .small
        remotePopup.font = .systemFont(ofSize: 12)
        remotePopup.target = self
        remotePopup.action = #selector(remoteChosen)
        remotePopup.setAccessibilityLabel(tr("panel.context.picker"))
        noteLabel.font = .systemFont(ofSize: 11.5)
        noteLabel.lineBreakMode = .byTruncatingTail
        noteIcon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        noteIcon.contentTintColor = WandColors.accentText
        guideButton.isBordered = false
        guideButton.attributedTitle = NSAttributedString(string: tr("onboarding.pairingGuide"), attributes: [
            .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: WandColors.accentText,
        ])
        guideButton.target = self
        guideButton.action = #selector(openGuide)
        contextRow.orientation = .horizontal
        contextRow.spacing = 8
        contextRow.alignment = .centerY
        for v in [remotePopup, noteIcon, noteLabel, guideButton] as [NSView] { contextRow.addArrangedSubview(v) }
        for v in [diagram, list, general, permissions, contextRow, banner] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        var constraints: [NSLayoutConstraint] = []
        for v in [diagram, list, general, permissions] as [NSView] {
            constraints += [v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                            v.topAnchor.constraint(equalTo: root.topAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)]
        }
        constraints += [
            contextRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            contextRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            contextRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 60),
            contextRow.heightAnchor.constraint(equalToConstant: 26),
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            banner.topAnchor.constraint(equalTo: root.topAnchor, constant: DiagramLayout.contextRowFrameY),
            banner.heightAnchor.constraint(equalToConstant: 38),
        ]
        NSLayoutConstraint.activate(constraints)
        view = root
        banner.isHidden = true
        show(page: page, list: showsList)
    }

    func show(page: PanelPage, list showsList: Bool) {
        self.page = page
        self.showsList = showsList
        guard isViewLoaded else { return }
        diagram.isHidden = !(page == .mapping && !showsList)
        list.isHidden = !(page == .mapping && showsList)
        general.isHidden = page != .general
        permissions.isHidden = page != .permissions
        updateTopRow()
    }

    /// The permission banner replaces the context row (v23: top 58, height 38; the scale formula
    /// is unchanged). One line; long text truncates, the full text is the tooltip.
    func setBanner(_ state: PermissionBanner) {
        _ = view
        bannerVisible = banner.show(state)
        banner.toolTip = banner.accessibilityLabel()
        updateTopRow()
    }

    private func updateTopRow() {
        let onMapping = page == .mapping
        banner.isHidden = !(bannerVisible && onMapping)
        contextRow.isHidden = !onMapping || bannerVisible || showsList
    }

    func setContext(remotes: [(id: DeviceID, name: String)], choice: DiagramRemoteSelector.Choice?, locked: Bool, note: Note) {
        _ = view
        // Connected remotes, then "Preview when not connected: 2nd/3rd gen, 1st gen".
        let suffix = tr(locked ? "panel.context.chosen" : "panel.context.auto")
        var entries: [(String, DiagramRemoteSelector.Choice)] = remotes.map { ("\($0.name)  \(suffix)", .device($0.id)) }
        let previews: [(String, DiagramRemoteSelector.Choice)] = [(tr("panel.context.preview.gen23"), .preview(.gen23)),
                                                                  (tr("panel.context.preview.gen1"), .preview(.gen1))]
        remotePopup.removeAllItems()
        for (title, choice) in entries {
            remotePopup.addItem(withTitle: title)
            remotePopup.lastItem?.representedObject = ChoiceBox(choice)
        }
        if !entries.isEmpty { remotePopup.menu?.addItem(.separator()) }
        for (title, choice) in previews {
            remotePopup.addItem(withTitle: title)
            remotePopup.lastItem?.representedObject = ChoiceBox(choice)
        }
        entries += previews
        let shown = choice ?? .preview(diagram.outline)
        if let item = remotePopup.itemArray.first(where: { ($0.representedObject as? ChoiceBox)?.choice == shown }) {
            remotePopup.select(item)
        }
        noteIcon.isHidden = true
        guideButton.isHidden = true
        noteLabel.isHidden = false
        switch note {
        case .none:
            noteLabel.isHidden = true
        case .plain(let text):
            noteLabel.stringValue = text
            noteLabel.textColor = .secondaryLabelColor
        case .info(let text):
            noteLabel.stringValue = text
            noteLabel.textColor = WandColors.accentText
            noteIcon.isHidden = false
        case .noRemote:
            noteLabel.stringValue = tr("panel.context.noRemote")
            noteLabel.textColor = .secondaryLabelColor
            guideButton.isHidden = false
        }
    }

    @objc private func remoteChosen() {
        guard let box = remotePopup.selectedItem?.representedObject as? ChoiceBox else { return }
        onChooseRemote?(box.choice)
    }

    @objc private func openGuide() { onOpenPairingGuide?() }
}

private final class ChoiceBox: NSObject {
    let choice: DiagramRemoteSelector.Choice
    init(_ choice: DiagramRemoteSelector.Choice) { self.choice = choice }
}

/// The content column's background (design: under-page / control background).
private final class ContentBackgroundView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.withAlphaComponent(0.6).setFill()
        bounds.fill()
    }
}
