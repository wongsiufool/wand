//
//  PanelViews.swift
//  Wand
//
//  Panel pieces of design v2: permission banner (⑪) and shortcut recording field (⑩)
//

import AppKit
import WandCore

/// Orange banner above the remote picture while Accessibility or Input Monitoring is missing:
/// "<title>: <consequence>" and a button to the right Privacy pane. Hidden when nothing is
/// missing; follows `AppStatus`, so it disappears within a second of granting.
final class PermissionBannerView: NSView {
    private let text = NSTextField(labelWithString: "")
    private let button: NSButton
    private var pane: PermissionPrompt?

    /// Darkened / lightened orange so the text keeps 4.5:1 on the soft orange background.
    private static let warnText = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.80, blue: 0.44, alpha: 1)
            : NSColor(srgbRed: 0.54, green: 0.29, blue: 0.0, alpha: 1)
    }

    init() {
        button = NSButton(title: tr("onboarding.openSettings"), target: nil, action: nil)
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(openSettings)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 12)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemOrange
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, text, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Show the banner for `banner`; returns whether it is visible.
    @discardableResult
    func show(_ banner: PermissionBanner) -> Bool {
        pane = banner.settingsPane
        isHidden = banner == .none
        let title: String
        let body: String
        switch banner {
        case .none: return false
        case .accessibility: title = tr("panel.perm.ax.title"); body = tr("panel.perm.ax.body")
        case .inputMonitoring: title = tr("panel.perm.im.title"); body = tr("panel.perm.im.body")
        case .both: title = tr("panel.perm.both.title"); body = tr("panel.perm.ax.body")
        }
        let string = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Self.warnText,
        ])
        string.append(NSAttributedString(string: tr("panel.perm.separator") + body, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Self.warnText,
        ]))
        text.attributedStringValue = string
        setAccessibilityLabel(title + " " + body)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor.systemOrange.withAlphaComponent(0.12).setFill()
        box.fill()
        NSColor.systemOrange.withAlphaComponent(0.35).setStroke()
        box.lineWidth = 1
        box.stroke()
    }

    @objc private func openSettings() {
        if let pane = pane { SystemSettings.open(pane) }
    }
}

/// The recording field of "Learn Shortcut" (design v2 ⑩, 260 × 32): red dot while recording,
/// key caps (dashed while only held), placeholder text, "Esc to cancel" chip while recording,
/// green check and "Record Again" once saved or cancelled.
final class ShortcutFieldView: NSView {
    static let size = NSSize(width: 260, height: 32)

    var onRecordAgain: (() -> Void)?

    private let stack = NSStackView()
    private var recording = false

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Lay the field out for `phase` with these caps and placeholder text.
    func render(_ phase: ShortcutLearnField.Phase, caps: [String], text: String) {
        recording = phase == .waiting || phase == .holding
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if recording {
            stack.addArrangedSubview(DotView(color: .systemRed, diameter: 8))
            stack.setCustomSpacing(8, after: stack.arrangedSubviews[0])
        } else if phase == .saved {
            let check = NSImageView()
            check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            check.contentTintColor = .systemGreen
            check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            stack.addArrangedSubview(check)
            stack.setCustomSpacing(8, after: check)
        }
        for cap in caps { stack.addArrangedSubview(KeyCapView(cap, dashed: phase == .holding)) }
        if !text.isEmpty {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12.5)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            stack.addArrangedSubview(label)
        }
        // Right-hand accessory, pinned to the trailing edge.
        subviews.filter { $0 !== stack }.forEach { $0.removeFromSuperview() }
        let accessory: NSView
        if recording {
            let chip = NSTextField(labelWithString: tr("learn.escCancel"))
            chip.font = .systemFont(ofSize: 10.5)
            chip.textColor = .secondaryLabelColor
            chip.wantsLayer = true
            chip.layer?.borderWidth = 1
            chip.layer?.cornerRadius = 4
            chip.layer?.borderColor = NSColor.separatorColor.cgColor
            accessory = chip
        } else {
            let again = NSButton(title: tr("learn.recordAgain"), target: self, action: #selector(recordAgain))
            again.bezelStyle = .rounded
            again.controlSize = .small
            again.font = .systemFont(ofSize: 11.5)
            accessory = again
        }
        accessory.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accessory)
        NSLayoutConstraint.activate([
            accessory.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            accessory.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -6),
        ])
        setAccessibilityLabel((caps + [text]).filter { !$0.isEmpty }.joined(separator: " "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if recording {
            // Focus ring look: accent border plus a soft halo.
            let halo = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.controlAccentColor.withAlphaComponent(0.25).setStroke()
            halo.lineWidth = 3
            halo.stroke()
        }
        let field = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 7, yRadius: 7)
        NSColor.textBackgroundColor.setFill()
        field.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        field.lineWidth = 1
        field.stroke()
    }

    @objc private func recordAgain() { onRecordAgain?() }
}

/// One key cap ("⌘", "K", "Right ⌘"); dashed border while the key is only held.
final class KeyCapView: NSView {
    private let label: NSTextField
    private let dashed: Bool

    init(_ text: String, dashed: Bool) {
        label = NSTextField(labelWithString: text)
        self.dashed = dashed
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 22),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let cap = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor.quaternaryLabelColor.setFill()
        cap.fill()
        NSColor.tertiaryLabelColor.setStroke()
        cap.lineWidth = 1
        if dashed { cap.setLineDash([3, 2], count: 2, phase: 0) }
        cap.stroke()
    }
}

final class DotView: NSView {
    private let color: NSColor

    init(color: NSColor, diameter: CGFloat) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        widthAnchor.constraint(equalToConstant: diameter).isActive = true
        heightAnchor.constraint(equalToConstant: diameter).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
