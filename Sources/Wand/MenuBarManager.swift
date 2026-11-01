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
    
    // Button mappings (stored in UserDefaults)
    private var buttonMappings: [String: RemoteAction] = [:]
    private var doubleClickMappings: [String: RemoteAction] = [:]

    // Side tables for the data-backed actions, all keyed by MappingTarget.storageKey.
    private var learnedShortcuts: [String: LearnedShortcut] = [:]
    private var textActions: [String: TextActionSpec] = [:]
    private var appActions: [String: String] = [:]   // storageKey -> bundle identifier
    /// storageKey → .hold (FEAT-01); missing means tap.
    private var triggerModes: [String: TriggerMode] = [:]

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
                                     dpadStep: defaults.object(forKey: WandTunables.Key.dpadStep) as? Double)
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
        let layer = result.configuration.global
        buttonMappings = layer.buttonMappings
        doubleClickMappings = layer.doubleClickMappings
        learnedShortcuts = layer.learnedShortcuts
        textActions = layer.textActions
        appActions = layer.appActions
        triggerModes = layer.triggerModes
        if result.needsSave {
            MappingConfigStore.save(result.configuration, to: UserDefaults.standard)
            rmDebug("NEW-12 mapping config saved as schema v\(MappingConfigStore.currentSchemaVersion) (was v\(result.storedSchemaVersion))")
        }
    }

    private func saveMappings() {
        MappingConfigStore.saveButtonMappings(buttonMappings, to: UserDefaults.standard)
    }

    private func saveLearnedShortcuts() {
        MappingConfigStore.saveLearnedShortcuts(learnedShortcuts, to: UserDefaults.standard)
    }

    private func saveDoubleClickMappings() {
        MappingConfigStore.saveDoubleClickMappings(doubleClickMappings, to: UserDefaults.standard)
    }

    private func saveTextActions() {
        MappingConfigStore.saveTextActions(textActions, to: UserDefaults.standard)
    }

    private func saveTriggerModes() {
        MappingConfigStore.saveTriggerModes(triggerModes, to: UserDefaults.standard)
    }

    private func saveAppActions() {
        MappingConfigStore.saveAppActions(appActions, to: UserDefaults.standard)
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

    // MARK: - Mappings

    func mapping(for target: MappingTarget) -> RemoteAction {
        switch target {
        case .button(let key):      return buttonMappings[key] ?? .none
        case .doubleClick(let key): return doubleClickMappings[key] ?? .none
        }
    }

    func setMapping(_ action: RemoteAction, for target: MappingTarget) {
        switch target {
        case .button(let key):      buttonMappings[key] = action;      saveMappings()
        case .doubleClick(let key): doubleClickMappings[key] = action; saveDoubleClickMappings()
        }
        // Side-table setters (shortcut / text / app) store their data first and then land here.
        onConfigurationChanged?("mapping changed: \(target.storageKey)")
    }

    /// The actions offered for one input. Every input gets the full list; the data-backed
    /// placeholders only appear once their data (shortcut / text / app) has been configured.
    func availableActions(for target: MappingTarget) -> [RemoteAction] {
        let key = target.storageKey
        return RemoteAction.allCases.filter { action in
            switch action {
            case .learnedShortcut: return learnedShortcuts[key] != nil
            case .customText:      return textActions[key] != nil
            case .openApp:         return appActions[key] != nil
            default:               return true
            }
        }
    }

    // MARK: - Data-backed actions

    func learnedShortcut(for target: MappingTarget) -> LearnedShortcut? { learnedShortcuts[target.storageKey] }

    func setLearnedShortcut(_ shortcut: LearnedShortcut, for target: MappingTarget) {
        learnedShortcuts[target.storageKey] = shortcut
        saveLearnedShortcuts()
        setMapping(.learnedShortcut, for: target)
    }

    func textAction(for target: MappingTarget) -> TextActionSpec? { textActions[target.storageKey] }

    func setTextAction(_ spec: TextActionSpec, for target: MappingTarget) {
        textActions[target.storageKey] = spec
        saveTextActions()
        setMapping(.customText, for: target)
    }

    // MARK: - Trigger mode (FEAT-01)

    /// Tap or hold, as stored (the effective mode also depends on the action: text and apps
    /// always tap).
    func triggerMode(for target: MappingTarget) -> TriggerMode { triggerModes[target.storageKey] ?? .tap }

    func setTriggerMode(_ mode: TriggerMode, for target: MappingTarget) {
        triggerModes[target.storageKey] = mode == .hold ? .hold : nil
        saveTriggerModes()
        onConfigurationChanged?("trigger mode changed: \(target.storageKey)")
    }

    /// The effective mode for the target's current action.
    func effectiveMode(for target: MappingTarget) -> TriggerMode {
        ActionHold.effectiveMode(triggerMode(for: target), for: mapping(for: target))
    }

    func appAction(for target: MappingTarget) -> String? { appActions[target.storageKey] }

    func setAppAction(bundleID: String, for target: MappingTarget) {
        appActions[target.storageKey] = bundleID
        saveAppActions()
        setMapping(.openApp, for: target)
    }

    /// Title for a data-backed action, showing what it's actually bound to rather than the
    /// generic case name. Falls back to the generic title when nothing is configured yet.
    func displayTitle(for action: RemoteAction, target: MappingTarget) -> String {
        switch action {
        case .learnedShortcut:
            return learnedShortcut(for: target)?.label ?? action.displayTitle
        case .customText:
            return textAction(for: target)?.text ?? action.displayTitle
        case .openApp:
            guard let id = appAction(for: target) else { return action.displayTitle }
            return String(format: tr("button.action.openApp.named"), InstalledApps.displayName(forBundleID: id))
        default:
            return action.displayTitle
        }
    }

    /// Mappings, every side table and the tunables back to `MappingLayer.factory` /
    /// `WandTunables.factory`: the same values a first launch gets (ARCH-03).
    func resetMappingsToDefaults() {
        let factory = MappingLayer.factory
        buttonMappings = factory.buttonMappings
        doubleClickMappings = factory.doubleClickMappings
        learnedShortcuts = factory.learnedShortcuts
        textActions = factory.textActions
        appActions = factory.appActions
        triggerModes = factory.triggerModes
        tunables = .factory
        for key in [WandTunables.Key.dpadStep, WandTunables.Key.tapToClick, WandTunables.Key.scrollSpeed] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        saveMappings()
        saveDoubleClickMappings()
        saveLearnedShortcuts()
        saveTextActions()
        saveAppActions()
        saveTriggerModes()
        onTunablesChanged?(tunables)
        onConfigurationChanged?("mappings reset to defaults")
    }

    func getMapping(for button: String) -> RemoteAction {
        return buttonMappings[button] ?? .none
    }

    func getDoubleClickMapping(for button: String) -> RemoteAction { doubleClickMappings[button] ?? .none }

    /// FEAT-01: a hold binding went down for `holder` (held or repeated until `endHold`).
    func beginHold(_ action: RemoteAction, storageKey: String, holder: InputHoldID) {
        actionExecutor?.beginHold(action, context: context(for: storageKey), holder: holder)
    }

    func endHold(_ holder: InputHoldID) {
        actionExecutor?.endHold(holder)
    }

    /// Execute a mapped action as one tap. `storageKey` resolves the data-backed actions — it's
    /// `MappingTarget.storageKey`, which the HID path already passes as its button name.
    func execute(_ action: RemoteAction, storageKey: String) {
        actionExecutor?.execute(action, context: context(for: storageKey))
    }

    private func context(for storageKey: String) -> ActionExecutor.Context {
        let shortcut = learnedShortcuts[storageKey].map {
            ActionShortcut(keyCode: $0.keyCode, modifiers: ActionModifiers(rawValue: $0.flagsRawValue))
        }
        let text = textActions[storageKey].map { spec -> (String, ActionTextSuffix) in
            switch spec.suffix {
            case .none: return (spec.text, .none)
            case .space: return (spec.text, .space)
            case .enter: return (spec.text, .enter)
            }
        }
        return ActionExecutor.Context(
            shortcut: shortcut, text: text, newline: textActions[storageKey]?.newlineMode ?? .return,
            appBundleID: appActions[storageKey], dpadStep: dpadStep)
    }

    private func quitApp() {
        NSStatusBar.system.removeStatusItem(statusItem)
        NSApp.terminate(nil)
    }
}
