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

// Scroll speed options
enum ScrollSpeed: String, CaseIterable {
    case slow = "Slow"
    case medium = "Medium"
    case fast = "Fast"
    
    var scale: CGFloat {
        switch self {
        case .slow: return 150.0
        case .medium: return 300.0
        case .fast: return 500.0
        }
    }
}

class MenuBarManager {
    
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let statusMenuItem: NSMenuItem
    private var remotePanelController: RemotePanelController?
    private var pairingGuideController: PairingGuideController?
    private(set) var isConnected = false
    private(set) var remoteModel: AppleRemoteModel = .unknown
    
    // Button mappings (stored in UserDefaults)
    private var buttonMappings: [String: RemoteAction] = [:]
    private var doubleClickMappings: [String: RemoteAction] = [:]

    // Side tables for the data-backed actions, all keyed by MappingTarget.storageKey.
    private var learnedShortcuts: [String: LearnedShortcut] = [:]
    private var textActions: [String: TextActionSpec] = [:]
    private var appActions: [String: String] = [:]   // storageKey -> bundle identifier

    // Scroll speed (used for trackpad scroll scale; no menu, native multitouch)
    private(set) var scrollSpeed: ScrollSpeed = .medium

    /// Runs mapped actions (synthetic keys, text, clicks, cursor nudges, opening apps).
    var actionExecutor: ActionExecutor?

    /// Called (with a reason, for the log) after anything an action reads at execute time
    /// changes: mappings, their side-table data, reset, the dpad step. The input pipeline drops
    /// parked double-click singles on it so they never mix old and new configuration (NEW-07).
    var onConfigurationChanged: ((String) -> Void)?

    /// How far each trackpad direction click nudges the cursor. User-tunable via the panel slider.
    private(set) var dpadStep: CGFloat = 20

    func setDpadStep(_ value: CGFloat) {
        dpadStep = max(5, min(80, value))
        UserDefaults.standard.set(Double(dpadStep), forKey: "dpadStep")
        onConfigurationChanged?("dpad step changed")
    }

    /// Whether a light tap (no physical press) on the trackpad triggers a click. User-tunable.
    private(set) var tapToClickEnabled: Bool = true

    func setTapToClickEnabled(_ enabled: Bool) {
        tapToClickEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "tapToClickEnabled")
    }

    init(statusItem: NSStatusItem) {
        self.statusItem = statusItem
        self.menu = NSMenu()
        self.statusMenuItem = NSMenuItem(title: tr("status.disconnected"), action: nil, keyEquivalent: "")

        migrateFromLegacyDomain()
        loadConfiguration()
        InstalledApps.refresh()
        // Swipe-to-action was removed (gliding is purely cursor movement now) — drop the
        // stale persisted mappings so they don't linger in the prefs domain.
        UserDefaults.standard.removeObject(forKey: "swipeMappings")
        if UserDefaults.standard.object(forKey: "dpadStep") != nil {
            dpadStep = CGFloat(UserDefaults.standard.double(forKey: "dpadStep"))
        }
        if UserDefaults.standard.object(forKey: "tapToClickEnabled") != nil {
            tapToClickEnabled = UserDefaults.standard.bool(forKey: "tapToClickEnabled")
        }
        setupMenuBar()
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

    private func saveAppActions() {
        MappingConfigStore.saveAppActions(appActions, to: UserDefaults.standard)
    }
    
    /// Procedurally draw the menu-bar icon — a Siri Remote silhouette: a tall rounded body
    /// with the trackpad punched out as a circle near the top (even-odd fill). Rendered as a
    /// template image so macOS tints it to match the menu bar in light/dark mode.
    private static func makeRemoteIcon() -> NSImage {
        let pt: CGFloat = 18
        let image = NSImage(size: NSSize(width: pt, height: pt), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = rect.width

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

            // Remote body: a slim, tall rounded bar.
            let body = CGRect(x: 0.34 * s, y: 0.10 * s, width: 0.32 * s, height: 0.80 * s)
            // Trackpad: a circle cut out near the top (y is small = top in this flipped context).
            let padR: CGFloat = 0.11 * s
            let trackpad = CGRect(x: 0.50 * s - padR, y: 0.30 * s - padR,
                                  width: 2 * padR, height: 2 * padR)

            let path = CGMutablePath()
            path.addPath(CGPath(roundedRect: body, cornerWidth: 0.16 * s, cornerHeight: 0.16 * s, transform: nil))
            path.addEllipse(in: trackpad)

            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        return image
    }

    private func setupMenuBar() {
        // Configure the button (the visible icon in menu bar)
        guard let button = statusItem.button else {
            return
        }
        
        button.image = Self.makeRemoteIcon()
        button.title = ""
        
        rebuildMenu()
        statusItem.menu = menu
    }
    
    private func rebuildMenu() {
        menu.removeAllItems()
        
        // Title
        let titleItem = NSMenuItem(title: tr("menu.title"), action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        
        menu.addItem(NSMenuItem.separator())
        
        // Status
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        
        menu.addItem(NSMenuItem.separator())

        // Pairing help sits right under the status line — a disconnected user is looking there.
        let pairingItem = NSMenuItem(title: tr("menu.pairingGuide"), action: #selector(openPairingGuide), keyEquivalent: "")
        pairingItem.target = self
        menu.addItem(pairingItem)

        let panelItem = NSMenuItem(title: tr("menu.openPanel"), action: #selector(openRemotePanel), keyEquivalent: ",")
        panelItem.target = self
        menu.addItem(panelItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: tr("menu.quit"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }
    
    @objc private func openRemotePanel() {
        showRemotePanel()
    }

    @objc private func openPairingGuide() {
        if pairingGuideController == nil {
            pairingGuideController = PairingGuideController()
        }
        NSApp.activate(ignoringOtherApps: true)
        pairingGuideController?.showWindow(nil)
    }

    func showRemotePanel() {
        InstalledApps.refresh()   // background; the picker shows the cached list meanwhile
        if remotePanelController == nil {
            remotePanelController = RemotePanelController(manager: self)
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
            self.statusMenuItem.title = connected ? tr("status.connected") : tr("status.disconnected")
            self.statusItem.button?.appearsDisabled = !connected
            self.remotePanelController?.updateConnectionStatus(connected)
        }
    }

    func updateRemoteModel(_ model: AppleRemoteModel) {
        remoteModel = model
        remotePanelController?.updateRemoteModel(model)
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
        rebuildMenu()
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

    func resetMappingsToDefaults() {
        buttonMappings = MappingResolver.defaultButtonMappings
        // Also clear double-click bindings and every side table, or stale learned shortcuts /
        // text / app bindings would survive a "reset to defaults".
        doubleClickMappings = [:]
        learnedShortcuts = [:]
        textActions = [:]
        appActions = [:]
        // Tunables are part of "defaults" too — reset them and their persisted values.
        dpadStep = 20
        tapToClickEnabled = true
        UserDefaults.standard.removeObject(forKey: "dpadStep")
        UserDefaults.standard.removeObject(forKey: "tapToClickEnabled")
        saveMappings()
        saveDoubleClickMappings()
        saveLearnedShortcuts()
        saveTextActions()
        saveAppActions()
        onConfigurationChanged?("mappings reset to defaults")
        rebuildMenu()
    }

    func getMapping(for button: String) -> RemoteAction {
        return buttonMappings[button] ?? .none
    }

    func getDoubleClickMapping(for button: String) -> RemoteAction { doubleClickMappings[button] ?? .none }

    /// Execute a mapped action. `storageKey` resolves the data-backed actions — it's
    /// `MappingTarget.storageKey`, which the HID path already passes as its button name.
    /// Everything fires as a single tap; there is no press-and-hold anymore.
    func execute(_ action: RemoteAction, storageKey: String) {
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
        actionExecutor?.execute(action, context: ActionExecutor.Context(
            shortcut: shortcut, text: text, appBundleID: appActions[storageKey], dpadStep: dpadStep))
    }

    @objc private func quitApp() {
        NSStatusBar.system.removeStatusItem(statusItem)
        NSApp.terminate(nil)
    }
}
