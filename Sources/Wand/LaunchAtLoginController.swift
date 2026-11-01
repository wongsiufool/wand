//
//  LaunchAtLoginController.swift
//  Wand
//
//  Launch at Login (FEAT-03): SMAppService on macOS 13+, the bundled helper on 11–12
//

import AppKit
import ServiceManagement
import WandCore

/// Registers / unregisters Wand as a login item and reads the real state back. macOS 13+:
/// `SMAppService.mainApp`. macOS 11–12: `SMLoginItemSetEnabled` with the helper at
/// Contents/Library/LoginItems/WandLoginHelper.app, which only launches Wand (the helper's state
/// cannot be queried, so a successful enable is recorded in UserDefaults). Main thread only.
final class LaunchAtLoginController {
    static let helperBundleID = "com.wand.app.LoginHelper"
    /// The helper was enabled by this Wand (11–12), recorded because it cannot be queried.
    static let helperFlagKey = "launchAtLoginHelperEnabled"

    let mechanism = LoginItemMechanism(osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isInApplicationsFolder: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    var registration: LoginItemRegistration {
        switch mechanism {
        case .appService: return appServiceRegistration ?? .notRegistered
        case .helper: return defaults.bool(forKey: Self.helperFlagKey) ? .enabled : .notRegistered
        }
    }

    var menuItem: LaunchAtLoginItem {
        LaunchAtLoginItem(registration: registration, inApplicationsFolder: isInApplicationsFolder)
    }

    private var appServiceRegistration: LoginItemRegistration? {
        guard #available(macOS 13.0, *) else { return nil }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        default: return .notRegistered
        }
    }

    /// The menu item was clicked: do what `LaunchAtLoginItem.action` says.
    func perform(_ action: LaunchAtLoginItem.Action) {
        switch action {
        case .register: setEnabled(true)
        case .unregister: setEnabled(false)
        case .openSettings: openLoginItemsSettings()
        case .none: break
        }
    }

    private func setEnabled(_ enabled: Bool) {
        switch mechanism {
        case .appService:
            guard #available(macOS 13.0, *) else { return }
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                rmDebug("FEAT-03 login item \(enabled ? "registered" : "unregistered") (SMAppService, status \(SMAppService.mainApp.status.rawValue))")
            } catch {
                rmDebug("FEAT-03 ⚠️ SMAppService \(enabled ? "register" : "unregister") failed: \(error.localizedDescription)")
            }
        case .helper:
            if SMLoginItemSetEnabled(Self.helperBundleID as CFString, enabled) {
                defaults.set(enabled, forKey: Self.helperFlagKey)
                rmDebug("FEAT-03 login item helper \(enabled ? "enabled" : "disabled")")
            } else {
                rmDebug("FEAT-03 ⚠️ SMLoginItemSetEnabled(\(enabled)) failed")
            }
        }
    }

    private func openLoginItemsSettings() {
        if #available(macOS 13.0, *) {
            SMAppService.openSystemSettingsLoginItems()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preferences.users") {
            NSWorkspace.shared.open(url)
        }
    }

    /// At launch: a macOS 12 → 13 upgrade moves the login item from the helper to
    /// SMAppService (helper off first, so login never starts Wand twice).
    func migrateIfNeeded() {
        let steps = LaunchAtLoginMigration.plan(mechanism: mechanism, helperFlag: defaults.bool(forKey: Self.helperFlagKey),
                                                appService: appServiceRegistration)
        for step in steps {
            switch step {
            case .disableHelper:
                let ok = SMLoginItemSetEnabled(Self.helperBundleID as CFString, false)
                rmDebug("FEAT-03 migration: helper disabled (\(ok ? "ok" : "failed"))")
            case .registerAppService:
                setEnabled(true)
            case .clearHelperFlag:
                defaults.removeObject(forKey: Self.helperFlagKey)
            }
        }
    }

    /// Another Wand with this bundle identifier already runs (a login item racing a manual
    /// start, or the helper and SMAppService both firing): the newer one hands over and quits.
    /// Returns true when this process should quit.
    static func handOverToRunningInstance() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
        let instances = running.map {
            SingleInstance.Instance(pid: $0.processIdentifier, launchDate: $0.launchDate?.timeIntervalSince1970 ?? 0)
        }
        guard SingleInstance.shouldQuit(me: me, running: instances),
              let survivor = SingleInstance.survivor(instances) else { return false }
        rmDebug("FEAT-03 another Wand (pid \(survivor.pid)) is already running; quitting this one")
        running.first { $0.processIdentifier == survivor.pid }?.activate(options: [])
        return true
    }
}
