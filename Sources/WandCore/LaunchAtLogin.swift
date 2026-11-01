import Foundation

// FEAT-03: launch at login. macOS 13+ registers the app itself (SMAppService.mainApp); macOS
// 11–12 enable the bundled login-item helper (Contents/Library/LoginItems + SMLoginItemSetEnabled),
// which only launches Wand. The decisions — what the menu item shows and does, how a 12 → 13
// upgrade moves over, never two instances — are here; the App performs them.

/// Which mechanism this system uses (decision D1: macOS 11 stays supported).
public enum LoginItemMechanism: Equatable {
    /// macOS 13+: SMAppService.mainApp.
    case appService
    /// macOS 11–12: the helper app via SMLoginItemSetEnabled.
    case helper

    public init(osMajorVersion: Int) {
        self = osMajorVersion >= 13 ? .appService : .helper
    }
}

/// The real registration, as read back from the system (never assumed from a click).
public enum LoginItemRegistration: Equatable {
    case enabled
    /// Registered, but switched off in System Settings ▸ Login Items (13+).
    case requiresApproval
    case notRegistered
}

/// The menu's "Launch at Login" item (design N2): registered → checked, a click unregisters;
/// not registered → unchecked, a click registers; pending approval → "(Pending Approval)", a
/// click opens Login Items settings; Wand not in /Applications → greyed out with a tooltip.
/// macOS 11–12 behave the same (through the helper).
public struct LaunchAtLoginItem: Equatable {
    public enum Action: Equatable { case register, unregister, openSettings, none }

    public let isOn: Bool
    public let isEnabled: Bool
    /// Append "(Pending Approval)".
    public let pendingApproval: Bool
    /// Wand must be in /Applications before it can be registered.
    public let needsApplicationsFolder: Bool
    /// What a click does.
    public let action: Action

    public init(registration: LoginItemRegistration, inApplicationsFolder: Bool) {
        isOn = registration == .enabled
        pendingApproval = registration == .requiresApproval
        // An item already on can always be switched off, wherever Wand is.
        needsApplicationsFolder = !inApplicationsFolder && registration != .enabled
        switch registration {
        case .enabled: action = .unregister
        case .requiresApproval: action = .openSettings
        case .notRegistered: action = needsApplicationsFolder ? .none : .register
        }
        isEnabled = action != .none
    }
}

/// What to do at launch so the login item survives a macOS 12 → 13 upgrade without starting
/// Wand twice: on 13+, a helper still enabled from 12 is switched off and the app registers
/// itself instead (only if it is not registered already).
public enum LaunchAtLoginMigration {
    public enum Step: Equatable {
        case disableHelper
        case registerAppService
        case clearHelperFlag
    }

    /// `helperFlag`: Wand turned the helper on under 11–12 (it cannot be queried, so it is
    /// recorded when enabling succeeds); `appService`: the 13+ registration, nil before 13.
    public static func plan(mechanism: LoginItemMechanism, helperFlag: Bool,
                            appService: LoginItemRegistration?) -> [Step] {
        guard mechanism == .appService, helperFlag else { return [] }
        var steps: [Step] = [.disableHelper]
        if appService == .notRegistered { steps.append(.registerAppService) }
        steps.append(.clearHelperFlag)
        return steps
    }
}

/// Never two instances (FEAT-03 acceptance): a bundled Wand that finds an older running copy
/// with its bundle identifier hands over to it and quits — but only once that copy has had a
/// moment to finish quitting (R1: "Quit & Reopen" and update restarts start the new Wand while
/// the old one is still listed as running; handing over to it then left no Wand at all).
public enum SingleInstance {
    public struct Instance: Equatable {
        public let pid: Int32
        /// Process start time (seconds since 1970).
        public let launchDate: Double

        public init(pid: Int32, launchDate: Double) {
            self.pid = pid
            self.launchDate = launchDate
        }

        /// Started before `other` (pid breaks a tie).
        public func isOlder(than other: Instance) -> Bool {
            (launchDate, pid) < (other.launchDate, other.pid)
        }
    }

    public enum Decision: Equatable {
        /// No older instance (left): start normally.
        case proceed
        /// An older instance is still running after the wait: activate it and quit.
        case handOver(to: Int32)
    }

    public static let defaultTimeout: Double = 2
    public static let defaultStep: Double = 0.1

    /// `me` is this process (R2: always included, even when launched by running the binary
    /// directly and so missing from the system's list); `others` lists the other live
    /// instances each time it is called (terminated ones left out). While an older one is
    /// listed, `wait(step)` is called (the App runs its run loop), for up to `timeout`.
    public static func resolve(me: Instance, others: () -> [Instance], wait: (Double) -> Void,
                               timeout: Double = defaultTimeout, step: Double = defaultStep) -> Decision {
        var waited = 0.0
        while true {
            let older = others().filter { $0.pid != me.pid && $0.isOlder(than: me) }
            guard let oldest = older.min(by: { $0.isOlder(than: $1) }) else { return .proceed }
            if waited >= timeout { return .handOver(to: oldest.pid) }
            wait(step)
            waited += step
        }
    }
}
