//
//  PanelSidebar.swift
//  Wand
//
//  The panel's sidebar: where to go (mapping profiles, settings) and the remotes (design ①, ⑧)
//

import AppKit
import WandCore

/// A page of the panel.
enum PanelPage: Equatable {
    case mapping
    case general
    case permissions
}

final class PanelSidebarViewController: NSViewController {
    var onSelectPage: ((PanelPage) -> Void)?
    /// FEAT-02: a mapping profile was chosen (nil = global); the page is `.mapping`.
    var onSelectProfile: ((String?) -> Void)?
    /// "Add App Profile…" was clicked (the row, for anchoring the menu).
    var onAddProfile: ((NSView) -> Void)?
    /// A profile row's context menu asked to delete it.
    var onDeleteProfile: ((String) -> Void)?

    /// One app profile row: bundle id, name, overridden keys.
    struct ProfileRow: Equatable {
        var bundleID: String
        var name: String
        var count: Int
        var isActive: Bool
    }

    private var profileRows: [String: SidebarRow] = [:]
    private var addProfileRow: SidebarRow?
    private var selectedPage: PanelPage = .mapping
    private var selectedProfile: String?

    private let pageStack = NSStackView()
    private let remoteStack = NSStackView()
    private let remoteSummary = NSTextField(labelWithString: "")
    private var rows: [PanelPage: SidebarRow] = [:]
    private var permissionRow: SidebarRow?

    override func loadView() {
        let root = NSView()
        pageStack.orientation = .vertical
        pageStack.alignment = .leading
        pageStack.spacing = 2

        pageStack.addArrangedSubview(sectionLabel(tr("sidebar.section.mapping")))
        add(.mapping, symbol: "globe", title: tr("profile.global"))
        let addRow = SidebarRow(symbol: "plus", title: tr("profile.add"), secondary: true)
        addRow.onPress = { [weak self, weak addRow] in
            guard let self = self, let row = addRow else { return }
            self.onAddProfile?(row)
        }
        addProfileRow = addRow
        pageStack.addArrangedSubview(addRow)
        addRow.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
        pageStack.setCustomSpacing(14, after: addRow)
        pageStack.addArrangedSubview(sectionLabel(tr("sidebar.section.settings")))
        add(.general, symbol: "slider.horizontal.3", title: tr("settings.general"))
        add(.permissions, symbol: "lock.shield", title: tr("sidebar.permissions"))
        permissionRow = rows[.permissions]

        let separator = NSBox()
        separator.boxType = .separator
        let remotesHeader = sectionLabel(tr("remotes.section"))
        remoteSummary.font = .systemFont(ofSize: 11)
        remoteSummary.textColor = .secondaryLabelColor
        let header = NSStackView(views: [remotesHeader, NSView(), remoteSummary])
        header.orientation = .horizontal
        remoteStack.orientation = .vertical
        remoteStack.alignment = .leading
        remoteStack.spacing = 0
        remoteStack.setAccessibilityElement(true)
        remoteStack.setAccessibilityRole(.list)
        remoteStack.setAccessibilityLabel(tr("remotes.section"))

        for v in [pageStack, separator, header, remoteStack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            pageStack.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 10),
            pageStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            pageStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            separator.bottomAnchor.constraint(equalTo: header.topAnchor, constant: -10),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            header.bottomAnchor.constraint(equalTo: remoteStack.topAnchor, constant: -4),
            remoteStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            remoteStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            remoteStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            separator.topAnchor.constraint(greaterThanOrEqualTo: pageStack.bottomAnchor, constant: 16),
        ])
        view = root
        select(.mapping)
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func add(_ page: PanelPage, symbol: String, title: String) {
        let row = SidebarRow(symbol: symbol, title: title)
        row.onPress = { [weak self] in
            self?.select(page, profile: nil)
            if page == .mapping { self?.onSelectProfile?(nil) }
            self?.onSelectPage?(page)
        }
        rows[page] = row
        pageStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    /// FEAT-02: the app profiles, listed under Global in sidebar order (design ③).
    func setProfiles(_ profiles: [ProfileRow]) {
        profileRows.values.forEach { $0.removeFromSuperview() }
        profileRows.removeAll()
        guard let global = rows[.mapping] else { return }
        var index = pageStack.arrangedSubviews.firstIndex(of: global).map { $0 + 1 } ?? 1
        for profile in profiles {
            let row = SidebarRow(image: AppIcons.icon(forBundleID: profile.bundleID), title: profile.name)
            row.setTrailingText(profile.count > 0 ? "\(profile.count)" : "",
                                label: String(format: tr("profile.count.a11y"), profile.count))
            row.toolTip = profile.isActive ? String(format: tr("profile.activeTip"), profile.name) : nil
            row.onPress = { [weak self] in
                self?.select(.mapping, profile: profile.bundleID)
                self?.onSelectProfile?(profile.bundleID)
                self?.onSelectPage?(.mapping)
            }
            let menu = NSMenu()
            let delete = NSMenuItem(title: String(format: tr("profile.delete"), profile.name), action: #selector(deleteFromMenu(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = profile.bundleID
            menu.addItem(delete)
            row.menu = menu
            pageStack.insertArrangedSubview(row, at: index)
            row.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
            profileRows[profile.bundleID] = row
            index += 1
        }
        select(selectedPage, profile: selectedProfile)
    }

    @objc private func deleteFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onDeleteProfile?(id)
    }

    func select(_ page: PanelPage, profile: String? = nil) {
        selectedPage = page
        selectedProfile = page == .mapping ? profile : nil
        for (p, row) in rows { row.isSelected = p == page && (p != .mapping || selectedProfile == nil) }
        for (id, row) in profileRows { row.isSelected = page == .mapping && selectedProfile == id }
    }

    /// The status icon after "Permissions & Setup": a green check, or orange when something is off.
    func setPermissionsOK(_ ok: Bool) {
        permissionRow?.setTrailing(symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                   tint: ok ? .systemGreen : .systemOrange,
                                   label: tr(ok ? "sidebar.permissions.ok" : "sidebar.permissions.bad"))
    }

    struct RemoteRow {
        var name: String
        var model: AppleRemoteModel
        var status: String
        var isConnected: Bool
        var battery: RemoteBattery?
        var justUsed: Bool
        var drivesCursor: Bool
        var isShown: Bool
    }

    func setRemotes(_ remotes: [RemoteRow], summary: String) {
        remoteSummary.stringValue = summary
        remoteStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for remote in remotes {
            let row = SidebarRemoteRow(remote)
            remoteStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: remoteStack.widthAnchor).isActive = true
        }
        if remotes.isEmpty {
            let none = NSTextField(wrappingLabelWithString: tr("sidebar.remotes.none"))
            none.font = .systemFont(ofSize: 11)
            none.textColor = .secondaryLabelColor
            remoteStack.addArrangedSubview(none)
        }
    }
}

/// A selectable sidebar row (height 30, accent background when selected).
final class SidebarRow: NSButton {
    var onPress: (() -> Void)?
    var isSelected = false { didSet { refresh() } }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let trailing = NSImageView()

    private let trailingText = NSTextField(labelWithString: "")
    /// "Add App Profile…": secondary text, never selected.
    private var isSecondary = false
    /// An app icon (full colour) instead of a tinted symbol.
    private var keepsIconColors = false

    convenience init(image: NSImage?, title: String) {
        self.init(symbol: "app", title: title)
        keepsIconColors = true
        icon.image = image
        refresh()
    }

    convenience init(symbol: String, title: String, secondary: Bool) {
        self.init(symbol: symbol, title: title)
        isSecondary = secondary
        refresh()
    }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(pressed)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = title
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailingText.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        for v in [icon, label, trailing, trailingText] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.heightAnchor.constraint(equalToConstant: 18),
            trailingText.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            trailingText.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingText.leadingAnchor, constant: -6),
        ])
        setAccessibilityLabel(title)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setTrailing(symbol: String, tint: NSColor, label text: String) {
        trailing.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        trailing.contentTintColor = tint
        setAccessibilityLabel("\(label.stringValue), \(text)")
        refresh()
    }

    /// The override count at the row's end (design: NSTextField at the row end).
    func setTrailingText(_ text: String, label a11y: String) {
        trailingText.stringValue = text
        setAccessibilityLabel(text.isEmpty ? label.stringValue : "\(label.stringValue), \(a11y)")
        refresh()
    }

    private func refresh() {
        label.textColor = isSelected ? .alternateSelectedControlTextColor : (isSecondary ? WandColors.secondaryText : .labelColor)
        trailingText.textColor = isSelected ? .alternateSelectedControlTextColor : WandColors.secondaryText
        icon.contentTintColor = keepsIconColors ? nil
            : isSelected ? .alternateSelectedControlTextColor : (isSecondary ? WandColors.secondaryText : WandColors.accentText)
        setAccessibilityValue(isSelected ? tr("sidebar.selected") : nil)
        needsDisplay = true
    }

    @objc private func pressed() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// A remote in the sidebar (height 44): tile, name, model · status, battery; a pointer icon on
/// the remote that drives the cursor (≥ 2 connected), an eye on the one the diagram shows.
private final class SidebarRemoteRow: NSView {
    private let isShown: Bool

    init(_ remote: PanelSidebarViewController.RemoteRow) {
        isShown = remote.isShown
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 44).isActive = true

        let tile = RemoteTileView(model: remote.model, dimmed: !remote.isConnected)
        let name = NSTextField(labelWithString: remote.name)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.textColor = remote.isConnected ? .labelColor : .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        let dot = StatusDotView(filled: remote.isConnected)
        let status = NSTextField(labelWithString: remote.status)
        status.font = .systemFont(ofSize: 11, weight: remote.justUsed ? .semibold : .regular)
        status.textColor = remote.justUsed ? WandColors.accentText : WandColors.secondaryText
        status.lineBreakMode = .byTruncatingTail
        var trailing: [NSView] = []
        if remote.drivesCursor {
            let cursor = NSImageView(image: NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: tr("remotes.cursor.a11y")) ?? NSImage())
            cursor.contentTintColor = .secondaryLabelColor
            cursor.toolTip = tr("remotes.cursor.tooltip")
            trailing.append(cursor)
        }
        if remote.isShown {
            let eye = NSImageView(image: NSImage(systemSymbolName: "eye", accessibilityDescription: tr("remotes.shown.a11y")) ?? NSImage())
            eye.contentTintColor = WandColors.accentText
            trailing.append(eye)
        }
        let trailingStack = NSStackView(views: trailing)
        trailingStack.spacing = 4
        for v in [tile, name, dot, status, trailingStack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 15),
            tile.heightAnchor.constraint(equalToConstant: 28),
            name.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 9),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -4),
            dot.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            status.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),
            status.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
            status.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -4),
            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var parts = [remote.name, remote.status]
        if case .percent(let p)? = remote.battery { parts.append(String(format: tr("battery.percent"), p)) }
        if remote.drivesCursor { parts.append(tr("remotes.cursor.a11y")) }
        if remote.isShown { parts.append(tr("remotes.shown.a11y")) }
        setAccessibilityLabel(parts.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// P7: the shown remote's rowSoft background, drawn (not a layer color resolved once) so it
    /// follows light and dark.
    override func draw(_ dirtyRect: NSRect) {
        guard isShown else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}
