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

/// Never two instances (FEAT-03 acceptance): a bundled Wand that finds another running copy
/// with its bundle identifier hands over to it and quits. The oldest instance (lowest launch
/// date, then pid) stays.
public enum SingleInstance {
    public struct Instance: Equatable {
        public let pid: Int32
        public let launchDate: Double

        public init(pid: Int32, launchDate: Double) {
            self.pid = pid
            self.launchDate = launchDate
        }
    }

    /// The instance that should keep running, among `running` (which includes this one).
    public static func survivor(_ running: [Instance]) -> Instance? {
        running.min { ($0.launchDate, $0.pid) < ($1.launchDate, $1.pid) }
    }

    public static func shouldQuit(me: Int32, running: [Instance]) -> Bool {
        guard let survivor = survivor(running) else { return false }
        return survivor.pid != me
    }
}
