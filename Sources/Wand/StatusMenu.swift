//
//  StatusMenu.swift
//  Wand
//
//  Menu bar icon and its menu (design v2 ⑨ / ⑪)
//

import AppKit
import ServiceManagement
import WandCore

/// The menu bar item: template icon, 8 pt orange dot while a permission is missing, and the
/// menu — permission prompts, one row per remote seen this launch, then the fixed items.
/// Rebuilt from `AppStatus` whenever the menu opens (`menuNeedsUpdate`). Uses no macOS 14+ menu
/// API (sectionHeader, subtitle, badge): section titles are disabled items with an attributed
/// title, device rows are custom views. Main thread only.
final class StatusMenuController: NSObject, NSMenuDelegate {
    static let menuWidth: CGFloat = 300

    let menu = NSMenu()
    private let statusItem: NSStatusItem?
    private let status: AppStatus
    private var badge: NSView?

    var onOpenPanel: (() -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onQuit: (() -> Void)?

    /// `statusItem` is nil when only the menu is wanted (offscreen rendering).
    init(statusItem: NSStatusItem?, status: AppStatus) {
        self.statusItem = statusItem
        self.status = status
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        if let button = statusItem?.button {
            button.image = StatusIcon.make(knockout: false)
            button.title = ""
        }
        statusItem?.menu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged),
                                               name: AppStatus.didChange, object: status)
        rebuild()
        updateButton()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    @objc private func statusChanged() {
        updateButton()
    }

    // MARK: Icon

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        let rows = status.roster.rows
        button.appearsDisabled = status.roster.connectedCount == 0
        button.toolTip = rows.first(where: \.isConnected).map {
            String(format: tr("menu.tooltip.justUsed"), $0.model.shortName)
        } ?? "Wand"
        setBadge(!PermissionPrompt.prompts(for: status.permission).isEmpty, on: button)
    }

    private func setBadge(_ visible: Bool, on button: NSStatusBarButton) {
        if visible, badge == nil {
            // The icon gets a 1.5 pt hole around the dot so the two read as separate shapes.
            button.image = StatusIcon.make(knockout: true)
            let dot = StatusBadgeView()
            dot.frame = StatusIcon.badgeFrame(in: button.bounds, flipped: button.isFlipped)
            dot.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            button.addSubview(dot)
            badge = dot
        } else if !visible, badge != nil {
            button.image = StatusIcon.make(knockout: false)
            badge?.removeFromSuperview()
            badge = nil
        }
    }

    // MARK: Menu content

    func rebuild() {
        menu.removeAllItems()
        let now = status.now

        let prompts = PermissionPrompt.prompts(for: status.permission)
        for prompt in prompts {
            let item = NSMenuItem()
            item.view = PermissionPromptView(prompt: prompt, width: Self.menuWidth) { [weak self] in
                self?.menu.cancelTracking()
                SystemSettings.open(prompt)
            }
            menu.addItem(item)
        }
        if !prompts.isEmpty { menu.addItem(.separator()) }

        let roster = status.roster
        menu.addItem(sectionHeader(tr("menu.remotes"),
                                   right: RemoteSectionCount(connected: roster.connectedCount, total: roster.totalCount)))
        if roster.totalCount == 0 {
            let item = NSMenuItem()
            item.view = MenuNoteView(text: tr("menu.remotes.none"), width: Self.menuWidth)
            menu.addItem(item)
        } else {
            for entry in roster.rows {
                let item = NSMenuItem()
                item.view = RemoteRowView(entry: entry, status: RemoteRowStatus(entry, now: now), width: Self.menuWidth)
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        menu.addItem(actionItem(tr("menu.openPanel"), #selector(openPanel), key: ","))
        menu.addItem(actionItem(tr("menu.pairingSetup"), #selector(openOnboarding)))

        menu.addItem(.separator())
        menu.addItem(launchAtLoginItem())
        let debugOn = WandLog.isEnabled(.trace)
        let debug = actionItem(tr("menu.debugLog"), #selector(toggleDebugLogging))
        debug.state = debugOn ? .on : .off
        menu.addItem(debug)
        if debugOn { menu.addItem(actionItem(tr("menu.revealLog"), #selector(revealLogFile))) }

        menu.addItem(.separator())
        menu.addItem(actionItem(tr("menu.quit"), #selector(quit), key: "q"))
    }

    /// Launch at Login shows the real registration (switching it is FEAT-03, a later batch):
    /// on when registered, "(Pending Approval)" opening Login Items settings, a tooltip when
    /// Wand is not in /Applications.
    private func launchAtLoginItem() -> NSMenuItem {
        let registration: LaunchAtLoginItem.Registration
        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled: registration = .enabled
            case .requiresApproval: registration = .requiresApproval
            default: registration = .notRegistered
            }
        } else {
            registration = .unsupported
        }
        let state = LaunchAtLoginItem(registration: registration,
                                      inApplicationsFolder: Bundle.main.bundlePath.hasPrefix("/Applications/"))
        let title = tr("menu.launchAtLogin") + (state.pendingApproval ? tr("menu.launchAtLogin.pending") : "")
        let item = NSMenuItem(title: title, action: state.pendingApproval ? #selector(openLoginItems) : nil, keyEquivalent: "")
        item.target = self
        item.isEnabled = state.isEnabled
        item.state = state.isOn ? .on : .off
        if state.needsApplicationsFolder { item.toolTip = tr("menu.launchAtLogin.needsApplications") }
        return item
    }

    @objc private func openLoginItems() {
        if #available(macOS 13.0, *) { SMAppService.openSystemSettingsLoginItems() }
    }

    private func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// Disabled item with an 11 pt semibold secondary title and the count right-aligned.
    private func sectionHeader(_ title: String, right: RemoteSectionCount) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        let rightText: String
        switch right {
        case .none: rightText = ""
        case .count(let n): rightText = String(format: tr("menu.remotes.count"), n)
        case let .partial(connected, total): rightText = String(format: tr("menu.remotes.partial"), connected, total)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: Self.menuWidth - 40)]
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ])
        if !rightText.isEmpty {
            text.append(NSAttributedString(string: "\t" + rightText, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        item.attributedTitle = text
        return item
    }

    // MARK: Actions

    @objc private func openPanel() { onOpenPanel?() }
    @objc private func openOnboarding() { onOpenOnboarding?() }
    @objc private func quit() { onQuit?() }

    @objc private func toggleDebugLogging() {
        let on = !WandLog.isEnabled(.trace)
        WandLog.debugLoggingOverride = on
        rmDebug("🐞 debug logging \(on ? "on" : "off") (menu, this launch only)")
    }

    @objc private func revealLogFile() {
        let file = WandLog.fileURL
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(file.deletingLastPathComponent())
        }
    }
}

// MARK: - Icon

enum StatusIcon {
    /// Procedurally drawn Siri Remote silhouette — a tall rounded body with the trackpad punched
    /// out near the top (even-odd fill). A template image, so macOS tints it for the menu bar.
    static let imageSize: CGFloat = 18
    static let badgeSize: CGFloat = 8
    /// Badge center in the (flipped) icon image: just right of the body's top corner.
    private static let badgeCenter = CGPoint(x: 16, y: 4)
    private static let knockoutRadius: CGFloat = 4 + 1.5

    static func make(knockout: Bool) -> NSImage {
        let pt: CGFloat = imageSize
        let image = NSImage(size: NSSize(width: pt, height: pt), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = rect.width

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

            // Remote body: a slim, tall rounded bar.
            let body = CGRect(x: 0.34 * s, y: 0.10 * s, width: 0.32 * s, height: 0.80 * s)
            // Trackpad: a circle cut out near the top (y is small = top in this flipped context).
            let padR: CGFloat = 0.11 * s
            let trackpad = CGRect(x: 0.50 * s - padR, y: 0.30 * s - padR,
                                  width: 2 * padR, height: 2 * padR)

            let path = CGMutablePath()
            path.addPath(CGPath(roundedRect: body, cornerWidth: 0.16 * s, cornerHeight: 0.16 * s, transform: nil))
            path.addEllipse(in: trackpad)

            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
            if knockout {
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: CGRect(x: badgeCenter.x - knockoutRadius, y: badgeCenter.y - knockoutRadius,
                                           width: 2 * knockoutRadius, height: 2 * knockoutRadius))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Where the 8 pt dot goes in a button that centers the icon image.
    static func badgeFrame(in bounds: NSRect, flipped: Bool) -> NSRect {
        let imageOrigin = CGPoint(x: bounds.midX - imageSize / 2, y: (bounds.height - imageSize) / 2)
        let centerFromTop = imageOrigin.y + badgeCenter.y
        let center = CGPoint(x: imageOrigin.x + badgeCenter.x, y: flipped ? centerFromTop : bounds.height - centerFromTop)
        return NSRect(x: center.x - badgeSize / 2, y: center.y - badgeSize / 2, width: badgeSize, height: badgeSize)
    }
}

/// The 8 pt orange permission dot: its own view over the template icon (never drawn into it),
/// #E07B00 light / #FF9F0A dark.
final class StatusBadgeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        WandColors.badge.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

// MARK: - Item views

/// One remote, 44 pt: body tile, name, "A2540 · Connected" with a status dot, battery.
/// Not clickable and never highlighted.
final class RemoteRowView: NSView {
    private let entry: RemoteRoster.Entry

    init(entry: RemoteRoster.Entry, status: RemoteRowStatus, width: CGFloat) {
        self.entry = entry
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 44))

        let name = NSTextField(labelWithString: entry.model.shortName)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.textColor = entry.isConnected ? .labelColor : .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let subText = [entry.model.modelNumber, status.displayText].compactMap { $0 }.joined(separator: " · ")
        let sub = NSTextField(labelWithString: subText)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor

        let tile = RemoteTileView(model: entry.model, dimmed: !entry.isConnected)
        let dot = StatusDotView(filled: entry.isConnected)
        for view in [tile, name, dot, sub] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 15),
            tile.heightAnchor.constraint(equalToConstant: 28),
            name.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 10),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            dot.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: sub.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            sub.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),
            sub.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
        ]
        // Battery only for connected remotes; "Battery unavailable" until FEAT-07 can read it.
        if entry.isConnected {
            let battery = BatteryView(entry.battery)
            battery.translatesAutoresizingMaskIntoConstraints = false
            battery.setContentCompressionResistancePriority(.required, for: .horizontal)
            battery.setContentHuggingPriority(.required, for: .horizontal)
            addSubview(battery)
            constraints += [
                battery.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                battery.centerYAnchor.constraint(equalTo: centerYAnchor),
                name.trailingAnchor.constraint(lessThanOrEqualTo: battery.leadingAnchor, constant: -8),
            ]
        } else {
            constraints.append(name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(constraints)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([entry.model.shortName, subText, entry.isConnected ? entry.battery.displayText : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Battery: 22 × 11 icon, 5 pt gap, "78%" (11.5 secondary); below 20 % an orange icon and
/// "15% · Low" in the warning text color; "Battery unavailable" (11 secondary) without a reading.
final class BatteryView: NSView {
    private let battery: RemoteBattery
    private let label: NSTextField

    init(_ battery: RemoteBattery) {
        self.battery = battery
        label = NSTextField(labelWithString: battery.displayText)
        super.init(frame: .zero)
        let hasReading = battery != .unavailable
        label.font = .monospacedDigitSystemFont(ofSize: hasReading ? 11.5 : 11, weight: .regular)
        label.textColor = battery.isLow ? WandColors.warnText : .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hasReading ? 27 : 0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard case .percent(let percent) = battery else { return }
        let color: NSColor = battery.isLow ? .systemOrange : .secondaryLabelColor
        let icon = NSRect(x: 0.6, y: (bounds.height - 11) / 2 + 0.6, width: 18, height: 9.8)
        let outline = NSBezierPath(roundedRect: icon, xRadius: 2.6, yRadius: 2.6)
        color.setStroke()
        outline.lineWidth = 1.1
        outline.stroke()
        color.setFill()
        let level = max(1.5, 14.6 * CGFloat(min(100, max(0, percent))) / 100)
        NSBezierPath(roundedRect: NSRect(x: 2.2, y: icon.minY + 1.6, width: level, height: 6.6), xRadius: 1.4, yRadius: 1.4).fill()
        let nub = NSBezierPath()
        nub.move(to: NSPoint(x: 20.3, y: icon.midY - 1.7))
        nub.line(to: NSPoint(x: 20.3, y: icon.midY + 1.7))
        nub.lineWidth = 1.4
        nub.lineCapStyle = .round
        nub.stroke()
    }
}

/// The small remote body: black for 1st gen, aluminium for 2nd / 3rd gen (real-world colors,
/// not inverted in dark mode), with the trackpad / clickpad.
final class RemoteTileView: NSView {
    private let model: AppleRemoteModel
    private let dimmed: Bool

    init(model: AppleRemoteModel, dimmed: Bool) {
        self.model = model
        self.dimmed = dimmed
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let gen1 = model == .a1513
        NSGraphicsContext.current?.saveGraphicsState()
        if dimmed { NSGraphicsContext.current?.cgContext.setAlpha(0.55) }
        let body = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        if gen1 {
            NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1).setFill()
            body.fill()
        } else {
            NSGradient(starting: NSColor(srgbRed: 0.89, green: 0.90, blue: 0.91, alpha: 1),
                       ending: NSColor(srgbRed: 0.79, green: 0.80, blue: 0.81, alpha: 1))?.draw(in: body, angle: -90)
        }
        (gen1 ? NSColor(srgbRed: 0.33, green: 0.33, blue: 0.36, alpha: 1)
              : NSColor(srgbRed: 0.64, green: 0.65, blue: 0.67, alpha: 1)).setStroke()
        body.lineWidth = 1
        body.stroke()
        let padSize = bounds.width - 4
        let pad = NSRect(x: 2, y: bounds.height - 3 - padSize, width: padSize, height: padSize)
        NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1).setFill()
        (gen1 ? NSBezierPath(roundedRect: pad, xRadius: 3, yRadius: 3) : NSBezierPath(ovalIn: pad)).fill()
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

/// 7 pt status dot: filled green when connected, a hollow ring when not.
final class StatusDotView: NSView {
    private let filled: Bool

    init(filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        if filled {
            NSColor.systemGreen.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        } else {
            NSColor.secondaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        }
    }
}

/// A wrapped secondary-color paragraph (the "no remote connected" hint).
final class MenuNoteView: NSView {
    init(text: String, width: CGFloat) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = width - 28
        let height = ceil(label.fittingSize.height) + 10
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        label.frame = NSRect(x: 14, y: 6, width: width - 28, height: height - 10)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// "Allow Accessibility Access…" with an explanation, on a soft orange background; clickable,
/// highlights like a menu item.
final class PermissionPromptView: NSView {
    private let action: () -> Void
    private let title: NSTextField
    private let detail: NSTextField
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true; updateColors() } }

    init(prompt: PermissionPrompt, width: CGFloat, action: @escaping () -> Void) {
        self.action = action
        let ax = prompt == .accessibility
        title = NSTextField(labelWithString: tr(ax ? "menu.grantAX" : "menu.grantIM"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail = NSTextField(wrappingLabelWithString: tr(ax ? "menu.grantAX.detail" : "menu.grantIM.detail"))
        detail.font = .systemFont(ofSize: 11.5)
        detail.preferredMaxLayoutWidth = width - 50
        let height = max(48, ceil(detail.fittingSize.height) + 32)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemOrange
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        icon.frame = NSRect(x: 14, y: height - 24, width: 18, height: 16)
        title.frame = NSRect(x: 38, y: height - 25, width: width - 50, height: 18)
        detail.frame = NSRect(x: 38, y: 7, width: width - 50, height: height - 32)
        [icon, title, detail].forEach(addSubview)
        updateColors()

        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title.stringValue)
        setAccessibilityHelp(detail.stringValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateColors() {
        title.textColor = hovered ? .selectedMenuItemTextColor : .labelColor
        detail.textColor = hovered ? .selectedMenuItemTextColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        // 2 pt above and below: 4 pt between two prompts (design QA M7).
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), xRadius: 5, yRadius: 5)
        (hovered ? NSColor.selectedContentBackgroundColor : NSColor.systemOrange.withAlphaComponent(0.10)).setFill()
        box.fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking = tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) {
        hovered = false
        action()
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}
