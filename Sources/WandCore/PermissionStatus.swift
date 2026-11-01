import Foundation

// 权限与运行状态（BUG-10）。
// What Wand needs from the system and whether its two system hooks actually run. The App
// samples the system every few seconds (and on wake); the decisions — what changed, what is
// wrong and why, what to retry — are made here.

/// TCC answer for a privacy service that can be "not asked yet".
public enum PermissionAccess: String, Equatable {
    case granted, denied, unknown
}

/// One sample of the system state.
public struct PermissionStatus: Equatable {
    /// Accessibility (`AXIsProcessTrusted`): needed to post synthetic input and for an active
    /// event tap.
    public var accessibility: Bool
    /// Input Monitoring (ListenEvent): needed to read the remote's HID reports and media keys.
    public var inputMonitoring: PermissionAccess
    /// The media-key event tap exists and is enabled.
    public var eventTapRunning: Bool
    /// The HID manager opened (nil = not attempted yet).
    public var hidOpen: Bool?

    public init(accessibility: Bool, inputMonitoring: PermissionAccess, eventTapRunning: Bool, hidOpen: Bool?) {
        self.accessibility = accessibility
        self.inputMonitoring = inputMonitoring
        self.eventTapRunning = eventTapRunning
        self.hidOpen = hidOpen
    }

    /// Why something does not work, most actionable first. Empty when everything runs.
    public var issues: [PermissionIssue] {
        var issues: [PermissionIssue] = []
        if !accessibility { issues.append(.accessibilityMissing) }
        if inputMonitoring != .granted { issues.append(.inputMonitoringMissing(inputMonitoring)) }
        if !eventTapRunning { issues.append(.eventTapNotRunning(cause: tapCause)) }
        if hidOpen == false { issues.append(.hidNotOpen(cause: inputMonitoring == .granted ? .unknown : .inputMonitoring)) }
        return issues
    }

    public var isHealthy: Bool { issues.isEmpty }

    /// The media-key tap is an active (filtering) tap at the HID level: it needs Accessibility
    /// and Input Monitoring. With both granted, a missing tap has another cause and is reported
    /// as such — never blamed on Input Monitoring by default.
    private var tapCause: PermissionIssue.Cause {
        if !accessibility { return .accessibility }
        if inputMonitoring != .granted { return .inputMonitoring }
        return .unknown
    }

    /// One line for the log.
    public var summary: String {
        let hid = hidOpen.map { $0 ? "open" : "failed" } ?? "pending"
        let state = "AX=\(accessibility ? "granted" : "missing") IM=\(inputMonitoring.rawValue) "
            + "tap=\(eventTapRunning ? "running" : "stopped") hid=\(hid)"
        return issues.isEmpty ? state : state + " → " + issues.map(\.description).joined(separator: "; ")
    }
}

public enum PermissionIssue: Equatable, CustomStringConvertible {
    public enum Cause: String, Equatable {
        case accessibility, inputMonitoring, unknown
    }

    case accessibilityMissing
    case inputMonitoringMissing(PermissionAccess)
    /// Permissions may be granted while the tap still does not run ("已授权但拦截未运行").
    case eventTapNotRunning(cause: Cause)
    case hidNotOpen(cause: Cause)

    public var description: String {
        switch self {
        case .accessibilityMissing: return "accessibility missing"
        case .inputMonitoringMissing(let access): return "input monitoring \(access.rawValue)"
        case .eventTapNotRunning(let cause): return "media-key tap not running (cause: \(cause.rawValue))"
        case .hidNotOpen(let cause): return "HID manager not open (cause: \(cause.rawValue))"
        }
    }
}

/// Turns samples into change notifications and retry decisions. Retries run on every sample
/// while their hook is down (the App samples every 5 s), so a permission granted in System
/// Settings takes effect without a restart.
public struct PermissionMonitorLogic {
    public enum Action: Equatable {
        /// The status differs from the last one reported.
        case statusChanged(PermissionStatus)
        /// Try creating the media-key tap again.
        case retryEventTap
        /// Try opening HID again (restart detection).
        case retryHID
    }

    public private(set) var last: PermissionStatus?

    public init() {}

    public mutating func sample(_ status: PermissionStatus) -> [Action] {
        var actions: [Action] = []
        if status != last {
            actions.append(.statusChanged(status))
            last = status
        }
        if !status.eventTapRunning { actions.append(.retryEventTap) }
        // Re-opening HID while Input Monitoring is explicitly denied cannot succeed; it is retried
        // as soon as the answer changes.
        if status.hidOpen == false && status.inputMonitoring != .denied { actions.append(.retryHID) }
        return actions
    }
}

// MARK: - Event tap repair (CX-05)

/// The media-key event tap as the repair logic sees it (App: `MediaKeyInterceptor`).
public protocol EventTapPort: AnyObject {
    /// A tap (Mach port + run-loop source) exists.
    var exists: Bool { get }
    /// The existing tap is enabled.
    var isEnabled: Bool { get }
    /// `CGEvent.tapEnable(true)` on the existing tap.
    func enable()
    /// Remove the run-loop source and invalidate the Mach port; afterwards `exists` is false.
    func destroy()
    /// Create a new tap; true when one was created.
    func create() -> Bool
}

/// Bring the tap back. A tap that exists but is disabled is first re-enabled; if it stays
/// disabled (permission revoked and re-granted leaves a dead port behind) it is destroyed and
/// created again. No tap → create one.
public enum EventTapRepair: Equatable {
    case alreadyRunning
    case reenabled
    case rebuilt
    case created
    /// Still not running; `rebuildAttempted` says whether an old tap was thrown away first.
    case failed(rebuildAttempted: Bool)

    public var isRunning: Bool {
        switch self {
        case .alreadyRunning, .reenabled, .rebuilt, .created: return true
        case .failed: return false
        }
    }

    public static func run(_ tap: EventTapPort) -> EventTapRepair {
        var rebuilding = false
        if tap.exists {
            if tap.isEnabled { return .alreadyRunning }
            tap.enable()
            if tap.isEnabled { return .reenabled }
            tap.destroy()
            rebuilding = true
        }
        guard tap.create(), tap.exists, tap.isEnabled else {
            if tap.exists { tap.destroy() }      // never keep a dead tap around between retries
            return .failed(rebuildAttempted: rebuilding)
        }
        return rebuilding ? .rebuilt : .created
    }
}

// MARK: - HID open state (CX-06)

/// Whether the HID manager that actually receives the remote's input is usable. The open result
/// comes from that manager (never from a separate probe). Input Monitoring being denied stops
/// its delivery while it still counts as "open", so a denial marks it unusable until detection
/// is restarted.
public struct HIDOpenTracker {
    public private(set) var invalidatedByDenial = false

    public init() {}

    /// `managerOpen`: the detector's last open result (nil = not started).
    public mutating func effective(managerOpen: Bool?, inputMonitoring: PermissionAccess) -> Bool? {
        if inputMonitoring == .denied { invalidatedByDenial = true }
        guard let open = managerOpen else { return invalidatedByDenial ? false : nil }
        return open && !invalidatedByDenial
    }

    /// Detection was restarted; `opened` is the restarted manager's own open result.
    public mutating func restarted(opened: Bool) -> Bool {
        if opened { invalidatedByDenial = false }
        return opened
    }
}
