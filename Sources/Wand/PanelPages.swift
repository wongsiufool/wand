//
//  PanelPages.swift
//  Wand
//
//  The panel's list view (③+), General settings and Permissions & Setup pages
//

import AppKit
import WandCore

/// The list view: the same keys and bindings as the diagram, the equivalent entry for
/// VoiceOver, keyboard users and narrow windows (design ③+). ↑↓ select; Return or Space opens
/// the picker. Selection is shared with the diagram.
final class PanelListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var manager: MenuBarManager?
    var outline: RemoteOutline = .gen23 { didSet { reload() } }
    var selectedKey: String? { didSet { syncSelection() } }
    var onSelect: ((String) -> Void)?
    var onActivate: ((String) -> Void)?

    private let table = ListTableView()
    private let filter = NSSearchField()
    private var keys: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        filter.placeholderString = tr("list.filter")
        filter.setAccessibilityLabel(tr("list.filter"))
        filter.delegate = self
        let columns: [(String, String, CGFloat)] = [("key", tr("list.column.key"), 170), ("single", tr("trigger.single"), 170),
                                                     ("double", tr("trigger.double"), 150), ("profile", tr("list.column.profile"), 80)]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        if #available(macOS 11.0, *) { table.style = .inset }
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(tr("list.a11y"))
        table.onActivate = { [weak self] in
            guard let self = self, let key = self.selectedKey, !PanelKeyName.isLocked(key) else { return }
            self.onActivate?(key)
        }
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let hint = NSTextField(labelWithString: tr("list.hint"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        for v in [filter, scroll, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            filter.topAnchor.constraint(equalTo: topAnchor, constant: 60),
            filter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            filter.widthAnchor.constraint(equalToConstant: 260),
            scroll.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -8),
            hint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reload() {
        let query = filter.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        // Center press first (fixed), then the fixed order; every key, so mappings of keys the
        // shown model lacks stay visible.
        let all = ["select"] + DiagramNavigation.order.filter { $0 != "select" }
        keys = all.filter { key in
            guard !query.isEmpty, let manager = manager else { return true }
            let label = manager.panelLabel(key)
            return [name(key), label.single, label.double ?? ""].contains { $0.lowercased().contains(query) }
        }
        table.reloadData()
        syncSelection()
    }

    private func syncSelection() {
        guard let key = selectedKey, let row = keys.firstIndex(of: key) else {
            table.deselectAll(nil)
            return
        }
        if table.selectedRow != row {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func name(_ key: String) -> String { tr(PanelKeyName.stringKey(for: key, outline: outline)) }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0, keys.indices.contains(table.clickedRow) else { return }
        let key = keys[table.clickedRow]
        if !PanelKeyName.isLocked(key) { onActivate?(key) }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    func numberOfRows(in tableView: NSTableView) -> Int { keys.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let manager = manager, let id = tableColumn?.identifier.rawValue else { return nil }
        let key = keys[row]
        let label = manager.panelLabel(key)
        let text: String
        switch id {
        case "key": text = name(key)
        case "single": text = label.single
        case "double": text = PanelKeyName.isLocked(key) || label.locked ? "—" : (label.double ?? "—")
        default:
            // FEAT-02: which layer the key's values come from in the edited profile.
            if PanelKeyName.isLocked(key) || label.locked {
                text = tr("list.fixed")
            } else if let id = manager.editingProfile, let profile = manager.configuration.app(id) {
                text = label.marker == .overridden ? profile.name : tr("profile.inherited")
            } else {
                text = tr("profile.global")
            }
        }
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 12.5, weight: id == "key" ? .medium : .regular)
        let inherited = (id == "single" && label.singleInherited) || (id == "double" && label.doubleInherited)
        let secondary = (id == "profile" && label.marker != .overridden) || (id != "key" && text == "—")
            || (id == "single" && (label.isEmpty || label.locked)) || inherited
        field.textColor = secondary ? WandColors.secondaryText : .labelColor
        let cell = ListCellView()
        cell.restingColor = field.textColor ?? .labelColor
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        // FEAT-10 (QA V2): the locked "System Volume" carries the diagram chip's lock.
        var leading = cell.leadingAnchor
        var inset: CGFloat = 4
        if id == "single", label.locked, let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) {
            let icon = NSImageView(image: lock)
            icon.contentTintColor = WandColors.secondaryText
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            leading = icon.trailingAnchor
            inset = 4
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leading, constant: inset),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        // FEAT-01: the purple "Hold" / "Repeat" tag follows the action title.
        let tag = id == "single" ? label.singleTag : id == "double" ? label.doubleTag : nil
        if let tag = tag {
            let tagView = HoldTagView(tag)
            cell.addSubview(tagView)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                tagView.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 6),
                tagView.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                tagView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.setAccessibilityLabel(PanelDiagramView.spoken(text, tag: tag))
        } else {
            field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4).isActive = true
        }
        return cell
    }

    /// P1: the selected row always shows (accent when the list has focus, a soft accent when
    /// the selection came from the diagram), never mistaken for a zebra stripe.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PanelSelectionRowView()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard keys.indices.contains(row), keys[row] != selectedKey else { return }
        onSelect?(keys[row])
    }

    func focus() { window?.makeFirstResponder(table) }
}

/// A list cell whose text turns white on the accent selection ("Not set" included), and back
/// to its own color otherwise.
private final class ListCellView: NSTableCellView {
    var restingColor: NSColor = .labelColor

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : restingColor
            for case let tag as HoldTagView in subviews { tag.isEmphasized = backgroundStyle == .emphasized }
            for case let icon as NSImageView in subviews {
                icon.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : WandColors.secondaryText
            }
        }
    }
}

/// Selection that always shows (design QA P1 / P13): accent with focus, a soft accent without.
final class PanelSelectionRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 4, dy: 1)
        (isEmphasized ? NSColor.controlAccentColor : NSColor.controlAccentColor.withAlphaComponent(0.18)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized ? .emphasized : .normal
    }
}

private final class ListTableView: NSTableView {
    var onActivate: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(Int(event.keyCode)) { onActivate?() } else { super.keyDown(with: event) }
    }
}

/// A row of a settings group: title + description on the left, a control on the right.
private func settingsRow(_ title: String, _ detail: String, control: NSView) -> NSView {
    let t = NSTextField(labelWithString: title)
    t.font = .systemFont(ofSize: 13)
    let d = NSTextField(wrappingLabelWithString: detail)
    d.font = .systemFont(ofSize: 11.5)
    d.textColor = .secondaryLabelColor
    let text = NSStackView(views: [t, d])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    d.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let row = NSStackView(views: [text, control])
    row.orientation = .horizontal
    row.distribution = .fill
    row.alignment = .centerY
    row.spacing = 16
    control.setContentHuggingPriority(.required, for: .horizontal)
    control.setContentCompressionResistancePriority(.required, for: .horizontal)
    return row
}

private func settingsSection(_ title: String, rows: [NSView]) -> [NSView] {
    let header = NSTextField(labelWithString: title)
    header.font = .systemFont(ofSize: 12, weight: .semibold)
    header.textColor = .secondaryLabelColor
    let box = PanelGroupBox()
    let stack = NSStackView(views: rows)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    box.setContent(stack)
    return [header, box]
}

/// General settings (design: "General"): trackpad, direction clicks, profile reset.
final class PanelGeneralView: NSView {
    weak var manager: MenuBarManager? { didSet { refresh() } }
    var onReset: (() -> Void)?
    /// FEAT-10: the volume keys' labels change in the diagram and the list.
    var onVolumeKeysChanged: (() -> Void)?

    private let tapSwitch = NSSwitch()
    private let scrollSpeed = NSSegmentedControl(labels: [tr("settings.scroll.slow"), tr("settings.scroll.medium"), tr("settings.scroll.fast")],
                                                 trackingMode: .selectOne, target: nil, action: nil)
    private let stepSlider = NSSlider(value: 20, minValue: WandTunables.dpadStepRange.lowerBound,
                                      maxValue: WandTunables.dpadStepRange.upperBound, target: nil, action: nil)
    private let stepValue = NSTextField(labelWithString: "20 pt")
    private let volumeMapped = NSButton(radioButtonWithTitle: tr("settings.volume.mapped"), target: nil, action: nil)
    private let volumeSystem = NSButton(radioButtonWithTitle: tr("settings.volume.system"), target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        tapSwitch.target = self
        tapSwitch.action = #selector(tapChanged)
        tapSwitch.setAccessibilityLabel(tr("settings.tap"))
        scrollSpeed.target = self
        scrollSpeed.action = #selector(scrollChanged)
        scrollSpeed.setAccessibilityLabel(tr("settings.scroll"))
        stepSlider.target = self
        stepSlider.action = #selector(stepChanged)
        stepSlider.setAccessibilityLabel(tr("settings.step"))
        stepSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        stepValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        stepValue.textColor = .secondaryLabelColor
        let stepControl = NSStackView(views: [stepSlider, stepValue])
        stepControl.spacing = 8
        let reset = NSButton(title: tr("settings.reset.button"), target: self, action: #selector(confirmReset))
        reset.bezelStyle = .rounded
        // FEAT-10: what the remote's volume keys do (design: two radios with a detail line each).
        volumeMapped.target = self
        volumeMapped.action = #selector(volumeKeysChanged(_:))
        volumeSystem.target = self
        volumeSystem.action = #selector(volumeKeysChanged(_:))
        let volumeChoice = NSStackView(views: [radioRow(volumeMapped, detail: tr("settings.volume.mapped.detail")),
                                               radioRow(volumeSystem, detail: tr("settings.volume.system.detail"))])
        volumeChoice.orientation = .vertical
        volumeChoice.alignment = .leading
        volumeChoice.spacing = 10
        volumeChoice.setAccessibilityElement(true)
        volumeChoice.setAccessibilityRole(.radioGroup)
        volumeChoice.setAccessibilityLabel(tr("settings.volume"))
        // FEAT-01: "Repeat" follows the system key-repeat settings; this only points there.
        let keyboard = NSButton(title: tr("settings.repeat.button"), target: self, action: #selector(openKeyboardSettings))
        keyboard.bezelStyle = .rounded

        var views: [NSView] = []
        views += settingsSection(tr("settings.section.trackpad"), rows: [
            settingsRow(tr("settings.tap"), tr("settings.tap.detail"), control: tapSwitch),
            settingsRow(tr("settings.scroll"), tr("settings.scroll.detail"), control: scrollSpeed),
        ])
        views += settingsSection(tr("settings.section.dpad"), rows: [
            settingsRow(tr("settings.step"), tr("settings.step.detail"), control: stepControl),
            settingsRow(tr("settings.repeat"), tr("settings.repeat.detail"), control: keyboard),
        ])
        views += settingsSection(tr("settings.volume"), rows: [volumeChoice])
        views += settingsSection(tr("settings.section.profiles"), rows: [
            settingsRow(tr("settings.reset"), tr("settings.reset.detail"), control: reset),
        ])
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(20, after: views[1])
        stack.setCustomSpacing(20, after: views[3])
        stack.setCustomSpacing(20, after: views[5])
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // The page is at most 640 wide; the trailing pin is weak so the cap never sizes the window.
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        trailing.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 68),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            trailing,
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
        ])
        for v in views where v is PanelGroupBox { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func refresh() {
        guard let manager = manager else { return }
        tapSwitch.state = manager.tapToClickEnabled ? .on : .off
        scrollSpeed.selectedSegment = ScrollSpeed.allCases.firstIndex(of: manager.scrollSpeed) ?? 1
        stepSlider.doubleValue = Double(manager.dpadStep)
        stepValue.stringValue = "\(Int(manager.dpadStep)) pt"
        volumeMapped.state = manager.volumeKeys == .mappings ? .on : .off
        volumeSystem.state = manager.volumeKeys == .system ? .on : .off
    }

    /// A radio button with its explanation underneath, indented to the title.
    private func radioRow(_ radio: NSButton, detail: String) -> NSView {
        radio.font = .systemFont(ofSize: 13)
        let d = NSTextField(wrappingLabelWithString: detail)
        d.font = .systemFont(ofSize: 11.5)
        d.textColor = WandColors.secondaryText
        let stack = NSStackView(views: [radio, d])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        d.translatesAutoresizingMaskIntoConstraints = false
        d.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 20).isActive = true
        return stack
    }

    @objc private func volumeKeysChanged(_ sender: NSButton) {
        manager?.setVolumeKeys(sender === volumeSystem ? .system : .mappings)
        refresh()
        onVolumeKeysChanged?()
    }

    @objc private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard") { NSWorkspace.shared.open(url) }
    }

    @objc private func tapChanged() { manager?.setTapToClickEnabled(tapSwitch.state == .on) }

    @objc private func scrollChanged() {
        let all = ScrollSpeed.allCases
        guard all.indices.contains(scrollSpeed.selectedSegment) else { return }
        manager?.setScrollSpeed(all[scrollSpeed.selectedSegment])
    }

    @objc private func stepChanged() {
        manager?.setDpadStep(CGFloat(stepSlider.doubleValue.rounded()))
        stepValue.stringValue = "\(Int(stepSlider.doubleValue.rounded())) pt"
    }

    /// "Reset to Defaults…": asks first (also from the toolbar's More menu).
    @objc func confirmReset() {
        let alert = NSAlert()
        alert.messageText = tr("settings.reset.confirm.title")
        alert.informativeText = tr("settings.reset.confirm.body")
        alert.addButton(withTitle: tr("settings.reset.confirm.ok"))
        alert.addButton(withTitle: tr("alert.cancel"))
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.manager?.resetMappingsToDefaults()
            self?.refresh()
            self?.onReset?()
        }
        if let window = window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }
}

/// Permissions & Setup: the state of each permission and the media-key interception, with a
/// way to fix each, and the Pairing & Setup window.
final class PanelPermissionsView: NSView {
    var status: PermissionStatus? { didSet { refresh() } }
    var onOpenSetup: (() -> Void)?
    var onRetry: (() -> Void)?

    private let rows = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 14
        let box = PanelGroupBox()
        box.setContent(rows)
        let header = NSTextField(labelWithString: tr("perm.section"))
        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let setup = NSButton(title: tr("menu.pairingSetup"), target: self, action: #selector(openSetup))
        setup.bezelStyle = .rounded
        let stack = NSStackView(views: [header, box, setup])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(18, after: box)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        trailing.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 68),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            trailing,
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            box.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func refresh() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let ax = status?.accessibility ?? AXIsProcessTrusted()
        let im = status?.inputMonitoring == .granted
        let tap = status?.eventTapRunning ?? false
        addRow(tr("perm.ax"), ok: ax, detail: tr(ax ? "perm.granted" : "perm.ax.missing")) { SystemSettings.open(.accessibility) }
        addRow(tr("perm.im"), ok: im, detail: tr(im ? "perm.granted" : "perm.im.missing")) { SystemSettings.open(.inputMonitoring) }
        if ax && im {
            addRow(tr("perm.tap"), ok: tap, detail: tr(tap ? "perm.tap.running" : "perm.tapNotRunning"), buttonTitle: tr("perm.retry")) { [weak self] in
                self?.onRetry?()
            }
        }
    }

    private func addRow(_ title: String, ok: Bool, detail: String, buttonTitle: String = tr("onboarding.openSettings"), action: @escaping () -> Void) {
        let icon = NSImageView(image: NSImage(systemSymbolName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                              accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = ok ? .systemGreen : .systemOrange
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13)
        let d = NSTextField(labelWithString: detail)
        d.font = .systemFont(ofSize: 11.5)
        d.textColor = ok ? WandColors.okText : WandColors.warnText
        let text = NSStackView(views: [t, d])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        var views: [NSView] = [icon, text, NSView()]
        if !ok {
            let button = ClosureButton(title: buttonTitle, handler: action)
            views.append(button)
        }
        let row = NSStackView(views: views)
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 10
        row.setAccessibilityElement(true)
        row.setAccessibilityLabel("\(title), \(detail)")
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }

    @objc private func openSetup() { onOpenSetup?() }
}

final class ClosureButton: NSButton {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .small
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }
}
