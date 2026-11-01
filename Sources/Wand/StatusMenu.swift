//
//  StatusMenu.swift
//  Wand
//
//  Menu bar icon and its menu (design v2 ⑨ / ⑪)
//

import AppKit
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
            button.image = StatusIcon.make()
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
            let dot = StatusIcon.makeBadge()
            dot.frame.origin = StatusIcon.badgeOrigin(in: button.bounds, flipped: button.isFlipped)
            dot.autoresizingMask = [.minXMargin, .minYMargin]
            button.addSubview(dot)
            badge = dot
        } else if !visible {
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
        menu.addItem(actionItem(tr("menu.pairingGuide"), #selector(openOnboarding)))

        menu.addItem(.separator())
        // FEAT-03 placeholder: shown, not functional yet.
        let login = NSMenuItem(title: tr("menu.launchAtLogin"), action: nil, keyEquivalent: "")
        login.isEnabled = false
        login.state = .off
        menu.addItem(login)
        let debugOn = WandLog.isEnabled(.trace)
        let debug = actionItem(tr("menu.debugLog"), #selector(toggleDebugLogging))
        debug.state = debugOn ? .on : .off
        menu.addItem(debug)
        if debugOn { menu.addItem(actionItem(tr("menu.revealLog"), #selector(revealLogFile))) }

        menu.addItem(.separator())
        menu.addItem(actionItem(tr("menu.quit"), #selector(quit), key: "q"))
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
    static func make() -> NSImage {
        let pt: CGFloat = 18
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
            return true
        }
        image.isTemplate = true
        return image
    }

    static let badgeSize: CGFloat = 8

    /// The 8 pt orange dot: a layer-backed subview, never drawn into the template image.
    static func makeBadge() -> NSView {
        let dot = NSView(frame: NSRect(x: 0, y: 0, width: badgeSize, height: badgeSize))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = badgeSize / 2
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        dot.setAccessibilityElement(false)
        return dot
    }

    /// Top-right of the icon.
    static func badgeOrigin(in bounds: NSRect, flipped: Bool) -> NSPoint {
        let x = bounds.midX + 2
        return NSPoint(x: x, y: flipped ? 2 : bounds.height - badgeSize - 2)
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
            let battery = NSTextField(labelWithString: entry.battery.displayText)
            battery.font = .monospacedDigitSystemFont(ofSize: entry.battery == .unavailable ? 11 : 11.5, weight: .regular)
            battery.textColor = entry.battery.isLow ? .systemOrange : .secondaryLabelColor
            battery.translatesAutoresizingMaskIntoConstraints = false
            battery.setContentCompressionResistancePriority(.required, for: .horizontal)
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
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5)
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
