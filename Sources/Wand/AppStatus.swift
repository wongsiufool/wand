//
//  AppStatus.swift
//  Wand
//
//  What the menu bar menu and the onboarding window show: permissions, remotes, checks
//

import AppKit
import WandCore

/// One observable place for the state the menu and the onboarding window display (design v2
/// ⑨ ⑪ ⑫). Fed by the app delegate; posts `didChange` on every change. Main thread only.
final class AppStatus {
    static let didChange = Notification.Name("WandAppStatusDidChange")

    private(set) var permission: PermissionStatus?
    /// Automatic event-tap retries since the tap last ran (shown in onboarding).
    private(set) var tapAttempts = 0
    private(set) var roster = RemoteRoster()
    /// Button / touch checks per remote and connection (CX-11).
    private(set) var checks = OnboardingCheckLedger()
    /// When each remote was last pressed ("Just used" in the panel, the diagram follows it).
    private(set) var lastPress: [DeviceID: TimeInterval] = [:]
    private(set) var lastPressedDevice: DeviceID?
    /// The remote whose trackpad drives the pointer (NFR-07), nil when none.
    private(set) var cursorDevice: DeviceID?
    /// Remotes in the order first seen this run (for "(2)" names).
    private(set) var seenOrder: [DeviceID] = []

    private let clock: MonotonicClock
    var now: TimeInterval { clock.now }

    init(clock: MonotonicClock = SystemClock()) {
        self.clock = clock
    }

    func permissionChanged(_ status: PermissionStatus) {
        permission = status
        if status.eventTapRunning { tapAttempts = 0 }
        changed()
    }

    func tapRetried(attempts: Int) {
        tapAttempts = attempts
        changed()
    }

    /// Re-read the remotes from the registry (connected set and most recently used).
    func remotesChanged(_ registry: DeviceRegistry) {
        let connected = registry.devices.map { (id: $0.id, model: $0.model) }
        roster.update(connected: connected, primary: registry.status.primary, now: now)
        checks.sync(connected: Set(connected.map(\.id)))
        for remote in connected where !seenOrder.contains(remote.id) { seenOrder.append(remote.id) }
        changed()
    }

    /// The trackpad started following another MultitouchSupport device (or none).
    func cursorDeviceChanged(_ id: DeviceID?) {
        guard id != cursorDevice else { return }
        cursorDevice = id
        changed()
    }

    /// Display name with "(2)" for a second remote of the same model.
    func displayName(of entry: RemoteRoster.Entry) -> String {
        let ordered = seenOrder.compactMap { id in roster.entries[id].map { (id: id, model: $0.model) } }
        guard let n = RemoteNaming.ordinals(ordered)[entry.id] else { return entry.model.shortName }
        return "\(entry.model.shortName) (\(n))"
    }

    /// A remote's connection ended: its checks start over when it connects again.
    func remoteDisconnected(_ id: DeviceID) {
        checks.disconnected(id)
        changed()
    }

    /// Battery reading for a remote (FEAT-07 will call this; nothing can read it yet).
    func setBattery(_ battery: RemoteBattery, for id: DeviceID) {
        roster.setBattery(battery, for: id)
        changed()
    }

    func buttonAccepted(_ storageKey: String, device: DeviceID) {
        lastPress[device] = now
        lastPressedDevice = device
        _ = checks.button(storageKey, device: device)
        changed()
    }

    /// A valid touch from the remote that owns this trackpad (nil: none known; ignored).
    func touchActivity(device: DeviceID?) {
        guard let device = device else { return }
        // Touches arrive every frame: note the activity at most once a second.
        let first = checks.touch(device: device)
        if first || now - (lastTouch[device] ?? -.infinity) >= 1 {
            lastTouch[device] = now
            changed()
        }
    }

    /// When each remote's touch surface was last used (throttled to 1 s).
    private(set) var lastTouch: [DeviceID: TimeInterval] = [:]

    /// The connected remotes for the onboarding window's device list (3b), with their last
    /// press, touch or connection as "activity".
    var onboardingRemotes: [OnboardingRemote] {
        // In the order first seen (connection order): the window keeps rows where they appeared.
        let rank = Dictionary(seenOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return roster.rows.filter(\.isConnected).sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }.map { entry in
            OnboardingRemote(id: entry.id, model: entry.model, battery: entry.battery,
                             activity: max(entry.lastUsed, lastPress[entry.id] ?? 0, lastTouch[entry.id] ?? 0))
        }
    }

    /// The remote check of the onboarding window: the most recently used connected remote, with
    /// that remote's own checks of its current connection.
    var onboardingProgress: OnboardingRemoteProgress {
        let current = roster.rows.first { $0.isConnected }
        let own = checks.checks(for: current?.id)
        return OnboardingRemoteProgress(model: current?.model, firstButton: own.firstButton, touchSeen: own.touchSeen,
                                        battery: current?.battery ?? .unavailable)
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

// MARK: - Display text shared by the menu and the onboarding window

extension AppleRemoteModel {
    /// "Siri Remote (2nd gen)", without the model number.
    var shortName: String { tr("remote.name.\(rawValue)") }
}

extension RemoteBattery {
    /// "78%", "15% · Low" or "Battery unavailable".
    var displayText: String {
        switch self {
        case .unavailable: return tr("battery.unavailable")
        case .percent(let p): return String(format: tr(isLow ? "battery.low" : "battery.percent"), p)
        }
    }
}

extension RelativeAgo {
    var displayText: String {
        switch self {
        case .justNow: return tr("time.justNow")
        case .minutes(let n): return String(format: tr("time.minutesAgo"), n)
        case .hours(let n): return String(format: tr("time.hoursAgo"), n)
        }
    }
}

extension RemoteRowStatus {
    var displayText: String {
        switch self {
        case .connected: return tr("remote.status.connected")
        case .disconnected(let ago): return String(format: tr("remote.status.disconnectedAgo"), ago.displayText)
        }
    }
}

/// Opens the Privacy & Security pane for a permission.
enum SystemSettings {
    static func open(_ prompt: PermissionPrompt) {
        let anchor = prompt == .accessibility ? "Privacy_Accessibility" : "Privacy_ListenEvent"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
           NSWorkspace.shared.open(url) {
            return
        }
        // Fall back to the System Settings (System Preferences) main window.
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// Text colors that keep 4.5:1 on window / card backgrounds (design QA O2). Icons and dots keep
/// the system colors; colored text uses these.
enum WandColors {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        }
    }

    static let okText = dynamic(light: 0x1A7F37, dark: 0x4CD964)
    static let warnText = dynamic(light: 0x8A4B00, dark: 0xFFCB70)
    static let accentText = dynamic(light: 0x0060CC, dark: 0x5EAEFF)
    /// Small secondary text (11–12 pt) that must reach 4.5:1: the panel's legend, empty chips,
    /// device-row subtitles, "Default: …" (design QA P6; the onboarding window's sec token).
    static let secondaryText = dynamic(light: 0x626267, dark: 0xA6A6AD)
    /// The popover background of the action picker (F4): opaque, not a material.
    static let pickerBackground = dynamic(light: 0xF7F7F9, dark: 0x2B2B2F)
    /// Grouped card: controlBackgroundColor in light mode, window color + 5 % white in dark.
    static let cardBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x2A / 255.0, green: 0x2A / 255.0, blue: 0x2D / 255.0, alpha: 1)
            : NSColor.controlBackgroundColor
    }
    /// Menu bar permission dot (design QA M5).
    static let badge = dynamic(light: 0xE07B00, dark: 0xFF9F0A)
    /// FEAT-01 "Hold" / "Repeat" tags: purple text (4.5:1 on the tint) on systemPurple at low opacity.
    static let holdText = dynamic(light: 0x8034B0, dark: 0xD9A6FF)
    static let holdFill = NSColor.systemPurple.withAlphaComponent(0.14)
    /// The picker's search-match marker (design QA F2): yellow tint, dark text in light mode,
    /// light yellow text in dark mode.
    static let markBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 214 / 255, blue: 10 / 255, alpha: 0.28)
            : NSColor(srgbRed: 1, green: 204 / 255, blue: 0, alpha: 0.35)
    }
    static let markText = dynamic(light: 0x1D1D1F, dark: 0xFFE27A)
}

/// The purple "Hold" / "Repeat" tag of the diagram, the list and the legend (FEAT-01).
enum HoldTagStyle {
    static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let height: CGFloat = 15

    static func title(_ tag: ActionHold.Tag) -> String { tr(tag == .hold ? "mode.hold" : "mode.repeat") }

    static func size(_ text: String) -> CGSize {
        CGSize(width: ceil((text as NSString).size(withAttributes: [.font: font]).width + 10), height: height)
    }

    /// Draws the tag with its left edge at `x`, vertically centred on `midY`; `emphasized`: on a
    /// selected (accent) row, white on translucent white.
    static func draw(_ text: String, x: CGFloat, midY: CGFloat, emphasized: Bool = false) {
        let size = size(text)
        let rect = CGRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height)
        (emphasized ? NSColor.white.withAlphaComponent(0.22) : WandColors.holdFill).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: emphasized ? NSColor.white : WandColors.holdText]
        let h = (text as NSString).size(withAttributes: attrs).height
        (text as NSString).draw(at: CGPoint(x: rect.minX + 5, y: rect.midY - h / 2), withAttributes: attrs)
    }
}

/// The tag as a view (list cells).
final class HoldTagView: NSView {
    private let text: String
    var isEmphasized = false { didSet { needsDisplay = true } }

    init(_ tag: ActionHold.Tag) {
        text = HoldTagStyle.title(tag)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { HoldTagStyle.size(text) }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        HoldTagStyle.draw(text, x: 0, midY: bounds.midY, emphasized: isEmphasized)
    }
}
