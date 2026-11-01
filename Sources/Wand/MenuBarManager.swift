//
//  MenuBarManager.swift
//  Wand
//
//  Manages the menu bar icon and menu
//

import AppKit
import Carbon.HIToolbox
import WandCore

/// Shared localization shorthand — used across the menu bar, panel, and model names.
func tr(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

// LearnedShortcut / TextActionSpec and their persistence live in WandCore (MappingConfig).
extension LearnedShortcut {
    var cgFlags: CGEventFlags { CGEventFlags(rawValue: flagsRawValue) }
}

/// Localized menu/panel title; the case set and persistence live in WandCore.
extension RemoteAction {
    var isModifierKey: Bool {
        switch self {
        case .leftCtrl, .rightCtrl, .leftCmd, .rightCmd, .leftOpt, .rightOpt, .leftShift, .rightShift: return true
        default: return false
        }
    }

    /// The panel's short form (design QA D5): modifiers as symbols ("右 ⌘"); the picker keeps
    /// `displayTitle` ("右 Cmd").
    var panelTitle: String { isModifierKey ? tr("action.short.\(rawValue)") : displayTitle }

    var displayTitle: String {
        switch self {
        case .enter: return "Enter"
        case .tab: return "Tab"
        case .space: return "Space"
        case .backspace: return "Backspace"
        case .delete: return "Delete"
        case .esc: return "Esc"
        case .up: return tr("action.up")
        case .down: return tr("action.down")
        case .left: return tr("action.left")
        case .right: return tr("action.right")
        case .leftCtrl: return tr("action.leftCtrl")
        case .rightCtrl: return tr("action.rightCtrl")
        case .leftCmd: return tr("action.leftCmd")
        case .rightCmd: return tr("action.rightCmd")
        case .leftOpt: return tr("action.leftOpt")
        case .rightOpt: return tr("action.rightOpt")
        case .leftShift: return tr("action.leftShift")
        case .rightShift: return tr("action.rightShift")
        case .fn: return "Fn"
        case .leftClick: return tr("action.leftClick")
        case .rightClick: return tr("action.rightClick")
        case .cursorUp: return tr("action.cursorUp")
        case .cursorDown: return tr("action.cursorDown")
        case .cursorLeft: return tr("action.cursorLeft")
        case .cursorRight: return tr("action.cursorRight")
        case .pageUp: return tr("action.pageUp")
        case .pageDown: return tr("action.pageDown")
        case .f1: return "F1"; case .f2: return "F2"; case .f3: return "F3"; case .f4: return "F4"
        case .f5: return "F5"; case .f6: return "F6"; case .f7: return "F7"; case .f8: return "F8"
        case .f9: return "F9"; case .f10: return "F10"; case .f11: return "F11"; case .f12: return "F12"
        case .cmdC: return "Cmd+C"
        case .cmdV: return "Cmd+V"
        case .cmdX: return "Cmd+X"
        case .cmdZ: return "Cmd+Z"
        case .cmdShiftZ: return "Cmd+Shift+Z"
        case .cmdA: return "Cmd+A"
        case .cmdS: return "Cmd+S"
        case .cmdW: return "Cmd+W"
        case .cmdF: return "Cmd+F"
        case .ctrlC: return "Ctrl+C"
        case .shiftTab: return "Shift+Tab"
        case .cmdF1: return "Cmd+F1"
        case .cmdF2: return "Cmd+F2"
        case .cmdF3: return "Cmd+F3"
        case .cmdF4: return "Cmd+F4"
        case .cmdF5: return "Cmd+F5"
        case .cmdF6: return "Cmd+F6"
        case .cmdF7: return "Cmd+F7"
        case .cmdF8: return "Cmd+F8"
        case .cmdF9: return "Cmd+F9"
        case .cmdF10: return "Cmd+F10"
        case .cmdF11: return "Cmd+F11"
        case .cmdF12: return "Cmd+F12"
        case .learnedShortcut: return tr("action.learnedShortcut")
        case .customText: return tr("action.customText")
        case .openApp: return tr("action.openApp")
        case .none: return tr("action.none")
        }
    }
}

/// Discovers installed .app bundles to populate the panel's app picker (NEW-22). Scanning
/// touches the disk and reads every Info.plist, so it runs on a background queue; the main
/// thread only reads the last result. Refreshed at launch and whenever the panel opens.
enum InstalledApps {
    struct App {
        let name: String
        let bundleID: String
    }

    /// Posted on the main thread when a scan finished with a different app list.
    static let didChangeNotification = Notification.Name("WandInstalledAppsDidChange")

    private static let searchRoots: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    private static let scanQueue = DispatchQueue(label: "com.wand.app-scan", qos: .utility)
    /// Last scan result (main thread only). Empty until the first scan finishes.
    private static var cache: [App] = []
    /// Bundle ID → display name for apps outside the scanned roots (main thread only).
    private static var extraNames: [String: String] = [:]
    /// Whether a scan is running (main thread only); a refresh meanwhile is coalesced into it.
    private static var scanning = false

    /// Installed apps from the last scan; never touches the disk.
    static func all() -> [App] {
        dispatchPrecondition(condition: .onQueue(.main))
        return cache
    }

    /// Rescan in the background; `all()` keeps returning the previous list until it finishes.
    static func refresh() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !scanning else { return }
        scanning = true
        scanQueue.async {
            let apps = scan()
            DispatchQueue.main.async {
                scanning = false
                let changed = apps.map(\.bundleID) != cache.map(\.bundleID) || apps.map(\.name) != cache.map(\.name)
                cache = apps
                extraNames.removeAll()
                if changed {
                    rmDebug("📦 installed apps scanned: \(apps.count)")
                    NotificationCenter.default.post(name: didChangeNotification, object: nil)
                }
            }
        }
    }

    /// Resolve a bundle ID to a display name from the scan, falling back to a Launch Services
    /// lookup (no directory scan; remembered) for apps outside the scanned roots, then to the
    /// bare identifier if it isn't installed at all.
    static func displayName(forBundleID id: String) -> String {
        dispatchPrecondition(condition: .onQueue(.main))
        if let app = cache.first(where: { $0.bundleID == id }) { return app.name }
        if let name = extraNames[id] { return name }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? id
        extraNames[id] = name
        return name
    }

    private static func scan() -> [App] {
        var seen = Set<String>()
        var apps: [App] = []
        for root in searchRoots {
            for url in bundles(in: root) {
                guard let id = Bundle(url: url)?.bundleIdentifier, seen.insert(id).inserted else { continue }
                apps.append(App(name: FileManager.default.displayName(atPath: url.path), bundleID: id))
            }
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return apps
    }

    /// One level deep: picks up /Applications/Utilities/* without descending into app bundles.
    private static func bundles(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [URL] = []
        for entry in entries {
            if entry.pathExtension == "app" {
                result.append(entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let nested = (try? fm.contentsOfDirectory(
                    at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                )) ?? []
                result.append(contentsOf: nested.filter { $0.pathExtension == "app" })
            }
        }
        return result
    }
}

class MenuBarManager {
    
    private let statusItem: NSStatusItem
    /// What the menu, the onboarding window and the panel's permission banner show.
    let appStatus: AppStatus
    /// Menu bar icon and menu (design v2 ⑨ / ⑪).
    private var statusMenu: StatusMenuController?
    private var remotePanelController: PanelWindowController?
    private var pairingGuideController: PairingGuideController?
    private var onboardingController: OnboardingWindowController?

    /// "Try Again" in the onboarding window (set by the app delegate).
    var onRetryEventTap: (() -> Void)?
    private(set) var isConnected = false
    private(set) var remoteModel: AppleRemoteModel = .unknown
    
    /// Every mapping layer (global + app profiles, FEAT-02), as stored (MappingConfigStore).
    private(set) var configuration = MappingConfiguration()
    /// The profile the panel edits: nil = global, else an app profile's bundle id.
    var editingProfile: String? {
        didSet { if let id = editingProfile, configuration.app(id) == nil { editingProfile = nil } }
    }
    /// The app profile in effect for the frontmost app (nil = global), for display; each press
    /// resolves its own (`bindings(for:)`), so a switch never waits for this.
    private(set) var activeProfile: String?
    /// The active profile changed (toolbar subtitle, sidebar marker).
    var onActiveProfileChanged: ((String?) -> Void)?

    /// Runs mapped actions (synthetic keys, text, clicks, cursor nudges, opening apps).
    var actionExecutor: ActionExecutor?

    /// Called (with a reason, for the log) after anything an action reads at execute time
    /// changes: mappings, their side-table data, reset, the dpad step. The input pipeline drops
    /// parked double-click singles on it so they never mix old and new configuration (NEW-07).
    var onConfigurationChanged: ((String) -> Void)?

    /// Tap to click, scroll speed, distance per direction click (General settings).
    private(set) var tunables = WandTunables.factory
    /// The tunables changed (the trackpad picks up the scroll speed).
    var onTunablesChanged: ((WandTunables) -> Void)?

    var scrollSpeed: ScrollSpeed { tunables.scrollSpeed }
    /// How far each trackpad direction click nudges the cursor.
    var dpadStep: CGFloat { CGFloat(tunables.dpadStep) }
    /// Whether a light tap (no physical press) on the trackpad triggers a click.
    var tapToClickEnabled: Bool { tunables.tapToClick }

    func setDpadStep(_ value: CGFloat) {
        tunables.dpadStep = min(max(Double(value), WandTunables.dpadStepRange.lowerBound), WandTunables.dpadStepRange.upperBound)
        UserDefaults.standard.set(tunables.dpadStep, forKey: WandTunables.Key.dpadStep)
        onTunablesChanged?(tunables)
        onConfigurationChanged?("dpad step changed")
    }

    func setTapToClickEnabled(_ enabled: Bool) {
        tunables.tapToClick = enabled
        UserDefaults.standard.set(enabled, forKey: WandTunables.Key.tapToClick)
        onTunablesChanged?(tunables)
    }

    func setScrollSpeed(_ speed: ScrollSpeed) {
        tunables.scrollSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: WandTunables.Key.scrollSpeed)
        onTunablesChanged?(tunables)
    }

    /// FEAT-10: what the remote's volume + / − do (global, not per profile).
    var volumeKeys: VolumeKeyMode { tunables.volumeKeys }

    /// The key shows the locked "System Volume" (its mappings stay stored, in every profile).
    func isVolumeLocked(_ key: String) -> Bool {
        volumeKeys == .system && (key == "volumeUp" || key == "volumeDown")
    }

    func setVolumeKeys(_ mode: VolumeKeyMode) {
        guard mode != tunables.volumeKeys else { return }
        tunables.volumeKeys = mode
        UserDefaults.standard.set(mode.rawValue, forKey: WandTunables.Key.volumeKeys)
        onTunablesChanged?(tunables)
        onConfigurationChanged?("volume keys: \(mode.rawValue)")
    }

    init(statusItem: NSStatusItem, appStatus: AppStatus) {
        self.statusItem = statusItem
        self.appStatus = appStatus

        migrateFromLegacyDomain()
        loadConfiguration()
        InstalledApps.refresh()
        // Swipe-to-action was removed (gliding is purely cursor movement now) — drop the
        // stale persisted mappings so they don't linger in the prefs domain.
        UserDefaults.standard.removeObject(forKey: "swipeMappings")
        let defaults = UserDefaults.standard
        tunables = WandTunables.load(tapToClick: defaults.object(forKey: WandTunables.Key.tapToClick) as? Bool,
                                     scrollSpeed: defaults.string(forKey: WandTunables.Key.scrollSpeed),
                                     dpadStep: defaults.object(forKey: WandTunables.Key.dpadStep) as? Double,
                                     volumeKeys: defaults.string(forKey: WandTunables.Key.volumeKeys))
        let statusMenu = StatusMenuController(statusItem: statusItem, status: appStatus)
        statusMenu.onOpenPanel = { [weak self] in self?.showRemotePanel() }
        statusMenu.onOpenOnboarding = { [weak self] in self?.showOnboarding() }
        statusMenu.onQuit = { [weak self] in self?.quitApp() }
        self.statusMenu = statusMenu
    }
    
    /// One-time carry-over from the app's previous bundle id (com.mavrick.app) after the rename
    /// to Wand (com.wand.app). UserDefaults is keyed by bundle id, so without this the rename
    /// would look like a fresh install and drop every saved mapping. Rules: MappingConfigStore.
    private func migrateFromLegacyDomain() {
        let copied = MappingConfigStore.migrateLegacyDomain(into: UserDefaults.standard,
                                                            from: UserDefaults(suiteName: "com.mavrick.app"))
        if !copied.isEmpty { rmDebug("🔀 已从旧 bundle id com.mavrick.app 迁移: \(copied.joined(separator: ", "))") }
    }

    /// Load every mapping table (NEW-12): versioned, each entry decoded on its own, actions whose
    /// data is missing reset to none. Decoding and migration rules live in MappingConfigStore.
    private func loadConfiguration() {
        let result = MappingConfigStore.load(from: UserDefaults.standard)
        for problem in result.problems { rmDebug("NEW-12 ⚠️ mapping config: \(problem)") }
        configuration = result.configuration
        if result.needsSave {
            MappingConfigStore.save(result.configuration, to: UserDefaults.standard)
            rmDebug("NEW-12 mapping config saved as schema v\(MappingConfigStore.currentSchemaVersion) (was v\(result.storedSchemaVersion))")
        }
    }

    private func saveConfiguration() {
        MappingConfigStore.save(configuration, to: UserDefaults.standard)
    }

    /// First-run checklist (FEAT-04); also what the menu's "Pairing & Setup…" opens. Its
    /// "Pairing Guide…" button opens the detailed pairing steps.
    func showOnboarding(mode: OnboardingMode = .setup) {
        if onboardingController == nil {
            let controller = OnboardingWindowController(status: appStatus)
            controller.onRetryEventTap = { [weak self] in self?.onRetryEventTap?() }
            controller.onOpenPairingGuide = { [weak self] in self?.showPairingGuide() }
            onboardingController = controller
        }
        onboardingController?.show(mode: mode)
    }

    func showPairingGuide() {
        if pairingGuideController == nil {
            pairingGuideController = PairingGuideController()
        }
        NSApp.activate(ignoringOtherApps: true)
        pairingGuideController?.showWindow(nil)
    }

    func showRemotePanel() {
        InstalledApps.refresh()   // background; the picker shows the cached list meanwhile
        if remotePanelController == nil {
            remotePanelController = PanelWindowController(manager: self)
        }
        // This is an accessory app (no Dock icon), so its windows don't come forward on their
        // own — a pinch fired while another app is active would open the panel behind it.
        NSApp.activate(ignoringOtherApps: true)
        remotePanelController?.showWindow(nil)
        remotePanelController?.window?.makeKeyAndOrderFront(nil)
    }

    func updateConnectionStatus(connected: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isConnected = connected
        }
    }

    func updateRemoteModel(_ model: AppleRemoteModel) {
        remoteModel = model
    }

    // MARK: - Mappings (the profile the panel edits)

    /// The item a target resolves to in the edited profile (an override, or inherited).
    func item(for target: MappingTarget) -> MappingItem {
        configuration.resolve(target, app: editingProfile).item
    }

    /// An app profile overrides this target (always false while editing global).
    func isOverridden(_ target: MappingTarget) -> Bool {
        guard let id = editingProfile else { return false }
        return configuration.app(id)?.overrides[target.storageKey] != nil
    }

    /// What the global layer has for a target ("Global: Enter").
    func globalItem(for target: MappingTarget) -> MappingItem { configuration.global.item(for: target) }

    func mapping(for target: MappingTarget) -> RemoteAction { item(for: target).action }

    /// Changes one item of the edited profile: in an app profile any edit creates (or updates)
    /// that item's override, starting from what it inherited (D6).
    private func updateItem(_ target: MappingTarget, reason: String, _ change: (inout MappingItem) -> Void) {
        var item = self.item(for: target)
        change(&item)
        if let id = editingProfile {
            configuration.setOverride(item, for: target, app: id)
        } else {
            configuration.global.setItem(item, for: target)
        }
        saveConfiguration()
        onConfigurationChanged?("\(reason): \(editingProfile ?? "global") \(target.storageKey)")
    }

    func setMapping(_ action: RemoteAction, for target: MappingTarget) {
        updateItem(target, reason: "mapping changed") { $0.action = action }
    }

    // MARK: - Data-backed actions

    func learnedShortcut(for target: MappingTarget) -> LearnedShortcut? { item(for: target).learnedShortcut }

    func setLearnedShortcut(_ shortcut: LearnedShortcut, for target: MappingTarget) {
        updateItem(target, reason: "learned shortcut") {
            $0.learnedShortcut = shortcut
            $0.action = .learnedShortcut
        }
    }

    func textAction(for target: MappingTarget) -> TextActionSpec? { item(for: target).text }

    func setTextAction(_ spec: TextActionSpec, for target: MappingTarget) {
        updateItem(target, reason: "text") {
            $0.text = spec
            $0.action = .customText
        }
    }

    func appAction(for target: MappingTarget) -> String? { item(for: target).appBundleID }

    func setAppAction(bundleID: String, for target: MappingTarget) {
        updateItem(target, reason: "app") {
            $0.appBundleID = bundleID
            $0.action = .openApp
        }
    }

    // MARK: - Trigger mode (FEAT-01)

    /// Tap or hold, as stored (the effective mode also depends on the action: text and apps
    /// always tap).
    func triggerMode(for target: MappingTarget) -> TriggerMode { item(for: target).mode }

    func setTriggerMode(_ mode: TriggerMode, for target: MappingTarget) {
        updateItem(target, reason: "trigger mode changed") { $0.mode = mode }
    }

    /// The effective mode for the target's current action.
    func effectiveMode(for target: MappingTarget) -> TriggerMode { item(for: target).effectiveMode }

    // MARK: - App profiles (FEAT-02)

    var appProfiles: [AppProfile] { configuration.apps }

    /// Reverts an override of the edited app profile: the item inherits again.
    func revert(_ target: MappingTarget) {
        guard let id = editingProfile else { return }
        configuration.setOverride(nil, for: target, app: id)
        saveConfiguration()
        onConfigurationChanged?("override reverted: \(id) \(target.storageKey)")
    }

    func addProfile(bundleID: String, name: String, copyingFrom source: String? = nil) {
        configuration.addApp(bundleID, name: name, copyingFrom: source)
        saveConfiguration()
        refreshActiveProfile()
        onConfigurationChanged?("profile added: \(bundleID)")
    }

    func removeProfile(_ bundleID: String) {
        configuration.removeApp(bundleID)
        if editingProfile == bundleID { editingProfile = nil }
        saveConfiguration()
        refreshActiveProfile()
        onConfigurationChanged?("profile removed: \(bundleID)")
    }

    func revertAllOverrides(of bundleID: String) {
        configuration.revertAll(app: bundleID)
        saveConfiguration()
        onConfigurationChanged?("overrides reverted: \(bundleID)")
    }

    /// The frontmost app's profile, or global (Wand's own panel, no bundle id, no profile).
    static func profileFor(frontmost: NSRunningApplication?, in configuration: MappingConfiguration) -> String? {
        ActiveProfile.bundleID(frontmost: frontmost?.bundleIdentifier, own: Bundle.main.bundleIdentifier, profiles: configuration.apps)
    }

    /// The frontmost app changed (or quit): update the displayed active profile.
    func refreshActiveProfile() {
        let id = Self.profileFor(frontmost: NSWorkspace.shared.frontmostApplication, in: configuration)
        guard id != activeProfile else { return }
        activeProfile = id
        rmDebug("FEAT-02 active profile: \(id ?? "global")")
        onActiveProfileChanged?(id)
    }

    // MARK: - Pressing (the runtime path)

    /// A press's snapshot: the button's bindings for the app frontmost right now, read at the
    /// press itself (no lag behind a focus switch), app > device > global.
    func bindings(for button: String) -> (single: InputBinding, double: InputBinding?) {
        configuration.bindings(for: button, app: Self.profileFor(frontmost: NSWorkspace.shared.frontmostApplication, in: configuration))
    }

    /// Title for a data-backed action, showing what it's actually bound to rather than the
    /// generic case name. Falls back to the generic title when nothing is configured yet.
    func displayTitle(for action: RemoteAction, target: MappingTarget, item: MappingItem? = nil) -> String {
        let item = item ?? self.item(for: target)
        switch action {
        case .learnedShortcut:
            return item.learnedShortcut?.label ?? action.displayTitle
        case .customText:
            return item.text?.text ?? action.displayTitle
        case .openApp:
            guard let id = item.appBundleID else { return action.displayTitle }
            return String(format: tr("button.action.openApp.named"), InstalledApps.displayName(forBundleID: id))
        default:
            return action.displayTitle
        }
    }

    /// Mappings, every side table, the app profiles and the tunables back to
    /// `MappingLayer.factory` / `WandTunables.factory`: what a first launch gets (ARCH-03).
    func resetMappingsToDefaults() {
        configuration = MappingConfiguration(global: MappingLayer.factory)
        editingProfile = nil
        tunables = .factory
        for key in [WandTunables.Key.dpadStep, WandTunables.Key.tapToClick, WandTunables.Key.scrollSpeed, WandTunables.Key.volumeKeys] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        saveConfiguration()
        refreshActiveProfile()
        onTunablesChanged?(tunables)
        onConfigurationChanged?("mappings reset to defaults")
    }

    /// FEAT-01: a hold binding went down for `holder` (held or repeated until `endHold`).
    func beginHold(_ binding: InputBinding, holder: InputHoldID) {
        actionExecutor?.beginHold(binding.action, context: context(for: binding.item), holder: holder)
    }

    func endHold(_ holder: InputHoldID) {
        actionExecutor?.endHold(holder)
    }

    /// Execute a press's binding as one tap, with the data of its snapshot (FEAT-02).
    func execute(_ binding: InputBinding) {
        actionExecutor?.execute(binding.action, context: context(for: binding.item))
    }

    private func context(for item: MappingItem) -> ActionExecutor.Context {
        let shortcut = item.learnedShortcut.map {
            ActionShortcut(keyCode: $0.keyCode, modifiers: ActionModifiers(rawValue: $0.flagsRawValue))
        }
        let text = item.text.map { spec -> (String, ActionTextSuffix) in
            switch spec.suffix {
            case .none: return (spec.text, .none)
            case .space: return (spec.text, .space)
            case .enter: return (spec.text, .enter)
            }
        }
        return ActionExecutor.Context(
            shortcut: shortcut, text: text, newline: item.text?.newlineMode ?? .return,
            appBundleID: item.appBundleID, dpadStep: dpadStep)
    }

    private func quitApp() {
        NSStatusBar.system.removeStatusItem(statusItem)
        NSApp.terminate(nil)
    }
}
