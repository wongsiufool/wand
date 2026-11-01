//
//  OnboardingWindowController.swift
//  Wand
//
//  First-run checklist (FEAT-04, design v2 ⑫): permissions, event tap, remote checks
//

import AppKit
import WandCore

/// 640 × 600, not resizable, content top-aligned. Every row follows `AppStatus` live (the permission monitor samples
/// every second). Opens on first launch and from the menu's "Pairing Guide…"; asks for
/// notification permission the first time it appears, so a later "permission lost" notice can
/// be shown.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 640, height: 600)
    /// UserDefaults flag: the window has been shown once (first-launch auto-open).
    static let shownKey = "onboardingShown"

    private let status: AppStatus
    private let content = OnboardingContentView()
    private var shownChecklist: OnboardingChecklist?
    private var mode: OnboardingMode = .welcome

    /// "Try Again" on the event tap.
    var onRetryEventTap: (() -> Void)?
    var onOpenPairingGuide: (() -> Void)?

    init(status: AppStatus) {
        self.status = status
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = tr("onboarding.windowTitle")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.center()
        super.init(window: window)
        window.delegate = self
        content.onButton = { [weak self] button in self?.handle(button) }
        content.onLater = { [weak self] in self?.close() }
        content.onStart = { [weak self] in self?.close() }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: AppStatus.didChange, object: status)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// `.welcome` on the first launch ("Welcome to Wand", Not Now / Get Started); `.setup` from
    /// the menu's "Pairing & Setup…" (that title, Done only).
    func show(mode: OnboardingMode) {
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        prepare(mode: mode)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        PermissionNotifier.requestAuthorizationIfNeeded()
    }

    /// Title, footer and rows for `mode`, without showing the window.
    func prepare(mode: OnboardingMode) {
        self.mode = mode
        window?.title = tr(mode == .welcome ? "onboarding.windowTitle" : "onboarding.menu.title")
        content.setMode(mode)
        shownChecklist = nil
        refresh()
    }

    @objc private func refresh() {
        let checklist = OnboardingChecklist(status: status.permission, tapAttempts: status.tapAttempts,
                                            remote: status.onboardingProgress)
        guard checklist != shownChecklist else { return }
        shownChecklist = checklist
        content.render(checklist, buttons: OnboardingFooterButtons(mode: mode, footer: checklist.footer))
    }

    private func handle(_ button: OnboardingChecklist.Button) {
        switch button {
        case .openAccessibilitySettings: SystemSettings.open(.accessibility)
        case .openInputMonitoringSettings: SystemSettings.open(.inputMonitoring)
        case .retry: onRetryEventTap?()
        case .pairingGuide: onOpenPairingGuide?()
        }
    }
}

// MARK: - Content

/// The window's content, rendered from an `OnboardingChecklist`.
final class OnboardingContentView: NSView {
    var onButton: ((OnboardingChecklist.Button) -> Void)?
    var onLater: (() -> Void)?
    var onStart: (() -> Void)?

    private let group = GroupBoxView()
    private let rowsStack = NSStackView()
    private let footerText = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private var later: NSButton!
    private var start: NSButton!
    private var note: NSTextField!
    private let noteIcon = NSImageView()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: OnboardingWindowController.size))

        title.stringValue = tr("onboarding.title")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let subtitle = NSTextField(wrappingLabelWithString: tr("onboarding.subtitle"))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(rowsStack)

        noteIcon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        noteIcon.contentTintColor = .secondaryLabelColor
        noteIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        note = NSTextField(wrappingLabelWithString: tr("onboarding.returnHint"))
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor

        let footerLine = SeparatorLineView()
        later = NSButton(title: tr("onboarding.later"), target: self, action: #selector(laterPressed(_:)))
        later.bezelStyle = .rounded
        start = NSButton(title: tr("onboarding.start"), target: self, action: #selector(startPressed(_:)))
        start.bezelStyle = .rounded
        start.keyEquivalent = "\r"   // default button (design QA O6)
        footerText.font = .systemFont(ofSize: 12)
        footerText.textColor = .secondaryLabelColor
        footerText.alignment = .right
        footerText.lineBreakMode = .byTruncatingTail
        footerText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [later!, start!] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        for view in [title, subtitle, group, noteIcon, note!, footerLine, later!, start!, footerText] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            subtitle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),

            group.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 16),
            group.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            group.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),
            rowsStack.topAnchor.constraint(equalTo: group.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: group.bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: group.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: group.trailingAnchor),

            noteIcon.topAnchor.constraint(equalTo: group.bottomAnchor, constant: 18),
            noteIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            noteIcon.widthAnchor.constraint(equalToConstant: 14),
            noteIcon.heightAnchor.constraint(equalToConstant: 14),
            note.topAnchor.constraint(equalTo: group.bottomAnchor, constant: 16),
            note.leadingAnchor.constraint(equalTo: noteIcon.trailingAnchor, constant: 8),
            note.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),

            footerLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerLine.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -64),
            footerLine.heightAnchor.constraint(equalToConstant: 1),
            later.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            later.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -32),
            start.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            start.centerYAnchor.constraint(equalTo: later.centerYAnchor),
            footerText.centerYAnchor.constraint(equalTo: later.centerYAnchor),
            footerText.leadingAnchor.constraint(equalTo: later.trailingAnchor, constant: 10),
            footerText.trailingAnchor.constraint(equalTo: start.leadingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setMode(_ mode: OnboardingMode) {
        title.stringValue = tr(mode == .welcome ? "onboarding.title" : "onboarding.menu.title")
    }

    func render(_ checklist: OnboardingChecklist, buttons: OnboardingFooterButtons) {
        later.isHidden = !buttons.showsLater
        start.title = tr(buttons.primary == .getStarted ? "onboarding.start" : "onboarding.menu.done")
        start.isEnabled = buttons.primaryEnabled
        // The only note left is the return hint (the NEW-04 first-press note went with the
        // swallow); opened from the menu there is no note at all, so nothing is left below the rows.
        note.stringValue = tr("onboarding.returnHint")
        note.isHidden = !buttons.showsReturnHint
        noteIcon.isHidden = !buttons.showsReturnHint
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let rows: [(String, String, OnboardingChecklist.Row)] = [
            (tr("onboarding.ax.title"), tr("onboarding.ax.detail"), checklist.accessibility),
            (tr("onboarding.im.title"),
             tr(checklist.inputMonitoring.status == .tapNotRunning ? "onboarding.im.tapDetail" : "onboarding.im.detail"),
             checklist.inputMonitoring),
            (tr("onboarding.remote.title"), tr("onboarding.remote.detail"), checklist.remote),
        ]
        for (index, (title, detail, row)) in rows.enumerated() {
            let view = OnboardingRowView(title: title, detail: detail, row: row, showsSeparator: index < rows.count - 1)
            view.onButton = { [weak self] in self?.onButton?($0) }
            rowsStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
        switch checklist.footer {
        case .requiredMissing: footerText.stringValue = tr("onboarding.requiredHint")
        case .requiredDoneTapPending: footerText.stringValue = tr("onboarding.footer.tapPending")
        case .allDone: footerText.stringValue = tr("onboarding.allReady")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    @objc private func laterPressed(_ sender: Any?) { onLater?() }
    @objc private func startPressed(_ sender: Any?) { onStart?() }
}

/// One checklist row: state icon, title · status, explanation, optional button, sub-steps.
final class OnboardingRowView: NSView {
    var onButton: ((OnboardingChecklist.Button) -> Void)?
    private let button: OnboardingChecklist.Button?
    private let showsSeparator: Bool

    override var isFlipped: Bool { true }

    init(title: String, detail: String, row: OnboardingChecklist.Row, showsSeparator: Bool) {
        button = row.button
        self.showsSeparator = showsSeparator
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let icon = OnboardingStateIcon.make(row.state, size: 22)
        let heading = NSTextField(labelWithAttributedString: Self.heading(title, status: row.status, state: row.state))
        let explanation = NSTextField(wrappingLabelWithString: detail)
        explanation.font = .systemFont(ofSize: 12)
        explanation.textColor = .secondaryLabelColor
        // The title column gives way; the button keeps its content width (design QA O1).
        for label in [heading, explanation] {
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for view in [icon, heading, explanation] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22),
            heading.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            heading.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            explanation.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            explanation.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 1),
        ]
        var trailing = trailingAnchor
        var trailingInset: CGFloat = -16
        if let button = row.button {
            let control = NSButton(title: Self.title(for: button), target: self, action: #selector(pressed(_:)))
            control.bezelStyle = .rounded
            control.controlSize = .small
            control.font = .systemFont(ofSize: 12)
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(control)
            constraints += [
                control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
                control.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            ]
            trailing = control.leadingAnchor
            trailingInset = -12
        }
        constraints += [
            heading.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: trailingInset),
            explanation.trailingAnchor.constraint(equalTo: trailing, constant: trailingInset),
        ]

        var bottom = explanation.bottomAnchor
        for (state, step) in row.steps {
            let dot = OnboardingStateIcon.makeStepDot(state)
            let key = NSTextField(labelWithString: Self.stepKey(step))
            key.font = .systemFont(ofSize: 12, weight: .medium)
            let value = NSTextField(wrappingLabelWithString: Self.stepValue(step))
            value.font = .systemFont(ofSize: 12)
            value.textColor = state == .warn ? WandColors.warnText : state == .wait ? WandColors.accentText : .secondaryLabelColor
            for view in [dot, key, value] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            constraints += [
                dot.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
                dot.topAnchor.constraint(equalTo: bottom, constant: 8),
                dot.widthAnchor.constraint(equalToConstant: 14),
                dot.heightAnchor.constraint(equalToConstant: 14),
                key.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
                key.firstBaselineAnchor.constraint(equalTo: value.firstBaselineAnchor),
                key.widthAnchor.constraint(equalToConstant: 96),
                value.leadingAnchor.constraint(equalTo: key.trailingAnchor, constant: 8),
                value.topAnchor.constraint(equalTo: bottom, constant: 7),
                value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            ]
            bottom = value.bottomAnchor
        }
        constraints.append(bottomAnchor.constraint(equalTo: bottom, constant: 12))
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard showsSeparator else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    @objc private func pressed(_ sender: Any?) {
        if let button = button { onButton?(button) }
    }

    private static func heading(_ title: String, status: OnboardingChecklist.Status, state: OnboardingState) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        let statusText: String
        switch status {
        case .granted: statusText = tr("onboarding.status.granted")
        case .notGranted: statusText = tr("onboarding.status.notGranted")
        case .tapNotRunning: statusText = tr("perm.tapNotRunning")
        case .waitingForRemote: statusText = tr("onboarding.waiting")
        case .checking: statusText = tr("onboarding.status.checking")
        case .ready: statusText = tr("onboarding.status.ready")
        }
        let color: NSColor = state == .ok ? WandColors.okText : state == .warn ? WandColors.warnText : WandColors.accentText
        text.append(NSAttributedString(string: "  · " + statusText, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: color,
        ]))
        return text
    }

    private static func title(for button: OnboardingChecklist.Button) -> String {
        switch button {
        case .openAccessibilitySettings, .openInputMonitoringSettings: return tr("onboarding.openSettings")
        case .retry: return tr("perm.retry")
        case .pairingGuide: return tr("onboarding.pairingGuide")
        }
    }

    private static func stepKey(_ step: OnboardingChecklist.Step) -> String {
        switch step {
        case .permissionGranted: return tr("onboarding.step.permission")
        case .tapFailed, .tapWaitingForAccessibility: return tr("onboarding.step.tap")
        case .deviceFound, .waitingForDevice: return tr("onboarding.step.device")
        case .keyReceived, .pressAnyKey, .keysPending: return tr("onboarding.step.keys")
        case .touchReceived, .swipePrompt, .touchPending: return tr("onboarding.step.touch")
        case .battery, .batteryPending: return tr("onboarding.step.battery")
        }
    }

    private static func stepValue(_ step: OnboardingChecklist.Step) -> String {
        switch step {
        case .permissionGranted: return tr("onboarding.value.permissionGranted")
        case .tapFailed(let attempts): return String(format: tr("onboarding.value.tapFailed"), max(1, attempts))
        case .tapWaitingForAccessibility: return tr("onboarding.value.tapWaitingAX")
        case .deviceFound(let model):
            return [model.shortName, model.modelNumber].compactMap { $0 }.joined(separator: " · ")
        case .waitingForDevice: return tr("onboarding.step.waitingDevice")
        case .keyReceived(let key): return String(format: tr("onboarding.value.keyReceived"), tr("button.\(key)"))
        case .pressAnyKey: return tr("onboarding.value.pressAnyKey")
        case .keysPending, .touchPending, .batteryPending: return tr("onboarding.step.afterConnect")
        case .touchReceived: return tr("onboarding.value.touchReceived")
        case .swipePrompt: return tr("onboarding.touchPrompt")
        case .battery(let battery):
            return battery == .unavailable ? tr("onboarding.value.batteryUnavailable") : battery.displayText
        }
    }
}

enum OnboardingStateIcon {
    /// 22 pt row icon: green check, orange warning, spinner while in progress.
    static func make(_ state: OnboardingState, size: CGFloat) -> NSView {
        switch state {
        case .wait:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = true
            spinner.startAnimation(nil)
            return spinner
        case .ok, .warn, .todo:
            let image = NSImageView()
            let name = state == .warn ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
            image.image = NSImage(systemSymbolName: name, accessibilityDescription: state == .warn ? "!" : "✓")
            image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size - 3, weight: .regular)
            image.contentTintColor = state == .warn ? .systemOrange : state == .ok ? .systemGreen : .tertiaryLabelColor
            return image
        }
    }

    static func makeStepDot(_ state: OnboardingState) -> NSView { StepDotView(state: state) }
}

/// 14 pt sub-step dot: filled green / orange, accent ring while waiting, grey ring not started.
final class StepDotView: NSView {
    private let state: OnboardingState

    init(state: OnboardingState) {
        self.state = state
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        switch state {
        case .ok, .warn:
            (state == .ok ? NSColor.systemGreen : NSColor.systemOrange).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        case .wait, .todo:
            (state == .wait ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).setStroke()
            let ring = NSBezierPath(ovalIn: rect)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

/// White (dark: raised grey) rounded group with a hairline border.
final class GroupBoxView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        WandColors.cardBackground.setFill()
        box.fill()
        NSColor.separatorColor.setStroke()
        box.lineWidth = 1
        box.stroke()
    }
}

final class SeparatorLineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}
