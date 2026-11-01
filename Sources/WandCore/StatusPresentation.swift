import Foundation

// 菜单栏与首次引导的状态判定（设计稿 v2 ⑨ ⑪ ⑫，FEAT-04，BUG-10）。
// What the menu bar menu and the onboarding window show, decided from plain state so it can be
// tested; the App only localizes and draws.

// MARK: - Remotes seen this launch

extension AppleRemoteModel {
    /// Model number shown under the remote's name ("A2540"); nil when unknown.
    public var modelNumber: String? {
        switch self {
        case .a1513: return "A1513"
        case .a2540: return "A2540"
        case .a2854: return "A2854"
        case .unknown: return nil
        }
    }
}

/// Battery level of a remote. FEAT-07 has no reading yet, so it is always `.unavailable`.
public enum RemoteBattery: Equatable {
    case unavailable
    case percent(Int)

    /// Below 20 %: shown in orange with "· Low".
    public var isLow: Bool {
        if case .percent(let p) = self { return p < 20 }
        return false
    }
}

/// How long ago, for "Disconnected · 5 min ago".
public enum RelativeAgo: Equatable {
    case justNow
    case minutes(Int)
    case hours(Int)

    public init(seconds: TimeInterval) {
        let s = max(0, seconds)
        if s < 60 { self = .justNow } else if s < 3600 { self = .minutes(Int(s / 60)) } else { self = .hours(Int(s / 3600)) }
    }
}

/// Every remote seen since launch: connected ones, and disconnected ones kept until quit.
public struct RemoteRoster: Equatable {
    public struct Entry: Equatable {
        public let id: DeviceID
        public let model: AppleRemoteModel
        public internal(set) var isConnected: Bool
        /// When it disconnected (monotonic seconds), nil while connected.
        public internal(set) var disconnectedAt: TimeInterval?
        /// Last connect or press (monotonic seconds); orders the connected rows.
        public internal(set) var lastUsed: TimeInterval
        public var battery: RemoteBattery = .unavailable
    }

    public private(set) var entries: [DeviceID: Entry] = [:]

    public init() {}

    /// Apply the registry's current state: `connected` are the devices present now, `primary`
    /// the most recently connected or pressed one.
    public mutating func update(connected: [(id: DeviceID, model: AppleRemoteModel)], primary: DeviceID?,
                                now: TimeInterval) {
        let present = Set(connected.map(\.id))
        for (id, model) in connected {
            if var entry = entries[id] {
                if !entry.isConnected { entry.lastUsed = now }
                entry.isConnected = true
                entry.disconnectedAt = nil
                entries[id] = entry
            } else {
                entries[id] = Entry(id: id, model: model, isConnected: true, disconnectedAt: nil, lastUsed: now)
            }
        }
        for (id, entry) in entries where entry.isConnected && !present.contains(id) {
            entries[id]?.isConnected = false
            entries[id]?.disconnectedAt = now
        }
        if let primary = primary, entries[primary]?.isConnected == true, rows.first?.id != primary {
            entries[primary]?.lastUsed = now
        }
    }

    public mutating func setBattery(_ battery: RemoteBattery, for id: DeviceID) {
        entries[id]?.battery = battery
    }

    /// Menu order: connected first, most recently used first; then disconnected, most recently
    /// disconnected first. Ties by id, so the order is stable.
    public var rows: [Entry] {
        entries.values.sorted { a, b in
            if a.isConnected != b.isConnected { return a.isConnected }
            if a.isConnected {
                return a.lastUsed != b.lastUsed ? a.lastUsed > b.lastUsed : a.id < b.id
            }
            let da = a.disconnectedAt ?? 0, db = b.disconnectedAt ?? 0
            return da != db ? da > db : a.id < b.id
        }
    }

    public var connectedCount: Int { entries.values.filter(\.isConnected).count }
    public var totalCount: Int { entries.count }
}

// MARK: - Menu

/// Right side of the "Remotes" section title.
public enum RemoteSectionCount: Equatable {
    case none
    case count(Int)
    case partial(connected: Int, total: Int)

    /// "1 / 2 Connected" once a remote has dropped out; "2 Connected" for several; nothing for one.
    public init(connected: Int, total: Int) {
        if total == 0 { self = .none } else if connected < total { self = .partial(connected: connected, total: total) } else if connected >= 2 { self = .count(connected) } else { self = .none }
    }
}

/// What a device row shows under the name.
public enum RemoteRowStatus: Equatable {
    case connected
    case disconnected(RelativeAgo)

    public init(_ entry: RemoteRoster.Entry, now: TimeInterval) {
        if entry.isConnected { self = .connected } else { self = .disconnected(RelativeAgo(seconds: now - (entry.disconnectedAt ?? now))) }
    }
}

/// A permission the menu asks for in its first item(s).
public enum PermissionPrompt: Equatable {
    case accessibility, inputMonitoring

    /// Missing permissions, Accessibility first (without it no mapping works at all).
    public static func prompts(for status: PermissionStatus?) -> [PermissionPrompt] {
        guard let status = status else { return [] }
        var prompts: [PermissionPrompt] = []
        if !status.accessibility { prompts.append(.accessibility) }
        if status.inputMonitoring != .granted { prompts.append(.inputMonitoring) }
        return prompts
    }

    /// Permissions that were granted in `old` and are not in `new`: revoked while running.
    /// Nothing at launch (no `old`), so a first run with missing permissions does not notify.
    public static func revoked(from old: PermissionStatus?, to new: PermissionStatus) -> [PermissionPrompt] {
        guard let old = old else { return [] }
        var revoked: [PermissionPrompt] = []
        if old.accessibility && !new.accessibility { revoked.append(.accessibility) }
        if old.inputMonitoring == .granted && new.inputMonitoring != .granted { revoked.append(.inputMonitoring) }
        return revoked
    }
}

// MARK: - Onboarding checklist (⑫)

public enum OnboardingState: Equatable {
    case ok, warn, wait, todo
}

/// What the remote check has seen so far this launch.
public struct OnboardingRemoteProgress: Equatable {
    /// The remote shown (most recently used connected one), nil when none is connected.
    public var model: AppleRemoteModel?
    /// Storage key of the first accepted press ("playPause"), nil until one arrives.
    public var firstButton: String?
    public var touchSeen: Bool
    public var battery: RemoteBattery

    public init(model: AppleRemoteModel? = nil, firstButton: String? = nil, touchSeen: Bool = false,
                battery: RemoteBattery = .unavailable) {
        self.model = model
        self.firstButton = firstButton
        self.touchSeen = touchSeen
        self.battery = battery
    }
}

/// The onboarding window's "buttons readable" / "touch works" checks, per remote and per
/// connection (CX-11): remote B never inherits what remote A passed, and a remote that
/// disconnects and connects again is checked again.
public struct OnboardingCheckLedger: Equatable {
    public struct Checks: Equatable {
        public var firstButton: String?
        public var touchSeen = false

        public init(firstButton: String? = nil, touchSeen: Bool = false) {
            self.firstButton = firstButton
            self.touchSeen = touchSeen
        }
    }

    /// Checks of the connection in progress, by remote.
    private var sessions: [DeviceID: Checks] = [:]

    public init() {}

    /// The remotes connected now: new ones start unchecked, gone ones are forgotten.
    public mutating func sync(connected: Set<DeviceID>) {
        sessions = sessions.filter { connected.contains($0.key) }
        for id in connected where sessions[id] == nil { sessions[id] = Checks() }
    }

    /// This remote's connection ended (its next connection starts unchecked).
    public mutating func disconnected(_ id: DeviceID) {
        sessions[id] = nil
    }

    /// An accepted press on `id`; true when it is that connection's first.
    public mutating func button(_ storageKey: String, device id: DeviceID) -> Bool {
        guard var checks = sessions[id], checks.firstButton == nil else { return false }
        checks.firstButton = storageKey
        sessions[id] = checks
        return true
    }

    /// A valid touch from `id`'s trackpad; true when it is that connection's first.
    public mutating func touch(device id: DeviceID) -> Bool {
        guard var checks = sessions[id], !checks.touchSeen else { return false }
        checks.touchSeen = true
        sessions[id] = checks
        return true
    }

    public func checks(for id: DeviceID?) -> Checks {
        id.flatMap { sessions[$0] } ?? Checks()
    }
}

public struct OnboardingChecklist: Equatable {
    public enum Status: Equatable {
        /// `waitingForRemote`: no remote connected yet (design QA O10); `checking`: connected,
        /// buttons / touch not seen yet.
        case granted, notGranted, tapNotRunning, waitingForRemote, checking, ready
        /// Two or more remotes (3b): "Ready · 1 / 2 checked" or "Checking · 0 / 3 checked".
        case remotes(ready: Bool, checked: Int, total: Int)
    }

    public enum Button: Equatable {
        case openAccessibilitySettings, openInputMonitoringSettings, retry, pairingGuide
    }

    public enum Step: Equatable {
        case permissionGranted
        /// The tap could not be created; `attempts` automatic retries so far.
        case tapFailed(attempts: Int)
        case tapWaitingForAccessibility
        case deviceFound(AppleRemoteModel)
        case waitingForDevice
        case keyReceived(String)
        case pressAnyKey
        case keysPending
        case touchReceived
        case swipePrompt
        case touchPending
        /// No remote yet: battery is checked after connecting (design QA O3).
        case batteryPending
        case battery(RemoteBattery)
        /// Several remotes (3b): the expanded one's prompts.
        case pressThisRemote
        case swipeThisRemote
        /// Another remote's touch surface moves the pointer; this one's is not checked
        /// (11.2 item 13: only one works at a time).
        case noCursor
    }

    /// One sub-step line: state dot, key, value.
    public struct StepLine: Equatable {
        public let state: OnboardingState
        public let step: Step

        public init(_ state: OnboardingState, _ step: Step) {
            self.state = state
            self.step = step
        }
    }

    public struct Row: Equatable {
        public let state: OnboardingState
        public let status: Status
        public let button: Button?
        public let steps: [(OnboardingState, Step)]

        public static func == (a: Row, b: Row) -> Bool {
            a.state == b.state && a.status == b.status && a.button == b.button
                && a.steps.map(\.0) == b.steps.map(\.0) && a.steps.map(\.1) == b.steps.map(\.1)
        }
    }

    public enum Footer: Equatable {
        /// Accessibility or Input Monitoring still missing.
        case requiredMissing
        /// Both granted; the media-key tap is not running yet.
        case requiredDoneTapPending
        /// Several remotes: permissions and tap fine, no remote checked yet (no hint).
        case remotesPending
        case allDone
    }

    public let accessibility: Row
    public let inputMonitoring: Row
    public let remote: Row
    public let footer: Footer
    /// Two or more remotes connected: the device list replacing the remote row's steps (3b).
    public let remotes: OnboardingMultiSummary?

    public init(status: PermissionStatus?, tapAttempts: Int, remote progress: OnboardingRemoteProgress,
                remotes multi: OnboardingMultiSummary? = nil) {
        let ax = status?.accessibility ?? false
        let im = status?.inputMonitoring ?? .unknown
        let tap = status?.eventTapRunning ?? false

        accessibility = ax
            ? Row(state: .ok, status: .granted, button: nil, steps: [])
            : Row(state: .warn, status: .notGranted, button: .openAccessibilitySettings, steps: [])

        if im != .granted {
            inputMonitoring = Row(state: .warn, status: .notGranted, button: .openInputMonitoringSettings, steps: [])
        } else if tap {
            inputMonitoring = Row(state: .ok, status: .granted, button: nil, steps: [])
        } else {
            inputMonitoring = Row(state: .warn, status: .tapNotRunning, button: ax ? .retry : nil, steps: [
                (.ok, .permissionGranted),
                ax ? (.warn, .tapFailed(attempts: tapAttempts)) : (.warn, .tapWaitingForAccessibility),
            ])
        }

        var steps: [(OnboardingState, Step)] = []
        if let model = progress.model {
            steps.append((.ok, .deviceFound(model)))
            steps.append(progress.firstButton.map { (.ok, .keyReceived($0)) } ?? (.wait, .pressAnyKey))
            steps.append(progress.touchSeen ? (.ok, .touchReceived) : (.wait, .swipePrompt))
        } else {
            steps.append((.wait, .waitingForDevice))
            steps.append(progress.firstButton.map { (.ok, .keyReceived($0)) } ?? (.todo, .keysPending))
            steps.append(progress.touchSeen ? (.ok, .touchReceived) : (.todo, .touchPending))
        }
        if progress.model == nil {
            steps.append((.todo, .batteryPending))
        } else if case .percent = progress.battery {
            steps.append((progress.battery.isLow ? .warn : .ok, .battery(progress.battery)))
        } else {
            steps.append((.todo, .battery(.unavailable)))
        }
        // "Pairing Guide…" stays in every state, in the same place (design QA O5).
        let ready = progress.model != nil && progress.firstButton != nil && progress.touchSeen
        let status: Status = ready ? .ready : progress.model == nil ? .waitingForRemote : .checking
        if let multi = multi, multi.total >= 2 {
            remotes = multi
            remote = Row(state: multi.isReady ? .ok : .wait,
                         status: .remotes(ready: multi.isReady, checked: multi.readyCount, total: multi.total),
                         button: .pairingGuide, steps: [])
        } else {
            remotes = nil
            remote = Row(state: ready ? .ok : .wait, status: status, button: .pairingGuide, steps: steps)
        }

        let permissionsFooter: Footer = !(ax && im == .granted) ? .requiredMissing : (tap ? .allDone : .requiredDoneTapPending)
        // With several remotes "All set" also waits for the Siri Remote row (D, "已就绪判定").
        if permissionsFooter == .allDone, let multi = remotes, !multi.isReady {
            footer = .remotesPending
        } else {
            footer = permissionsFooter
        }
    }
}

// MARK: - Panel permission banner (⑪ PanelPerm)

/// Which banner the panel shows above the remote picture; `.none` hides it.
public enum PermissionBanner: Equatable {
    case none, accessibility, inputMonitoring, both

    public init(_ status: PermissionStatus?) {
        let prompts = PermissionPrompt.prompts(for: status)
        switch (prompts.contains(.accessibility), prompts.contains(.inputMonitoring)) {
        case (true, true): self = .both
        case (true, false): self = .accessibility
        case (false, true): self = .inputMonitoring
        case (false, false): self = .none
        }
    }

    /// The pane its button opens: Accessibility whenever that one is missing.
    public var settingsPane: PermissionPrompt? {
        switch self {
        case .none: return nil
        case .accessibility, .both: return .accessibility
        case .inputMonitoring: return .inputMonitoring
        }
    }
}

// MARK: - Onboarding window footer (design QA O4 / O6 / O11 / D2)

/// How the checklist window was opened: by itself on the first launch, or from the menu's
/// "Pairing & Setup…".
public enum OnboardingMode: Equatable {
    case welcome, setup
}

public struct OnboardingFooterButtons: Equatable {
    /// The default (right, Return) button.
    public enum Primary: Equatable { case getStarted, done }

    /// "Not Now" on the left.
    public let showsLater: Bool
    public let primary: Primary
    public let primaryEnabled: Bool
    /// The "come back from Pairing & Setup…" note under the checklist.
    public let showsReturnHint: Bool

    public init(showsLater: Bool, primary: Primary, primaryEnabled: Bool, showsReturnHint: Bool) {
        self.showsLater = showsLater
        self.primary = primary
        self.primaryEnabled = primaryEnabled
        self.showsReturnHint = showsReturnHint
    }

    public init(mode: OnboardingMode, footer: OnboardingChecklist.Footer) {
        switch mode {
        case .setup:
            // ⑫+ from the menu: only "Done", no return hint.
            self.init(showsLater: false, primary: .done, primaryEnabled: true, showsReturnHint: false)
        case .welcome:
            // "Get Started" waits for both permissions (the tap may still be down); "Not Now"
            // goes once everything is ready.
            self.init(showsLater: footer != .allDone, primary: .getStarted,
                      primaryEnabled: footer != .requiredMissing, showsReturnHint: true)
        }
    }
}

// MARK: - Launch at Login menu item (display only; FEAT-03 is a later batch)

public struct LaunchAtLoginItem: Equatable {
    /// `SMAppService.mainApp.status`, reduced; `.unsupported` before macOS 13.
    public enum Registration: Equatable { case enabled, requiresApproval, notRegistered, unsupported }

    public let isOn: Bool
    public let isEnabled: Bool
    /// Append "(Pending Approval)"; clicking opens System Settings ▸ Login Items.
    public let pendingApproval: Bool
    /// Wand must be in /Applications before it can be registered.
    public let needsApplicationsFolder: Bool

    public init(registration: Registration, inApplicationsFolder: Bool) {
        isOn = registration == .enabled
        pendingApproval = registration == .requiresApproval
        needsApplicationsFolder = !inApplicationsFolder && registration != .enabled
        // Only "pending approval" does something today; switching on / off is FEAT-03.
        isEnabled = pendingApproval
    }
}
