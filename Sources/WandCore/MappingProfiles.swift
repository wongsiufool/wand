import Foundation

// FEAT-02: per-app mapping profiles (decisions D6, D7). A profile overrides single items —
// one button × click / double click, with its trigger mode and the data a data-backed action
// needs (learned shortcut, text, app) — and inherits everything else from the global layer.
// Resolution is app > device > global; the device layer exists in the model only (no UI).

/// Everything one trigger of one button is bound to: the unit of an override (D6) and of the
/// snapshot a press takes.
public struct MappingItem: Equatable, Codable {
    public var action: RemoteAction
    /// Stored as given; `effectiveMode` applies what the action supports.
    public var mode: TriggerMode
    public var learnedShortcut: LearnedShortcut?
    public var text: TextActionSpec?
    /// The app an `.openApp` action opens.
    public var appBundleID: String?

    public init(action: RemoteAction, mode: TriggerMode = .tap, learnedShortcut: LearnedShortcut? = nil,
                text: TextActionSpec? = nil, appBundleID: String? = nil) {
        self.action = action
        self.mode = mode
        self.learnedShortcut = learnedShortcut
        self.text = text
        self.appBundleID = appBundleID
    }

    public var effectiveMode: TriggerMode { ActionHold.effectiveMode(mode, for: action) }

    /// A data-backed action without its data would look configured and do nothing.
    public var isComplete: Bool {
        switch action {
        case .learnedShortcut: return learnedShortcut != nil
        case .customText: return text != nil
        case .openApp: return !(appBundleID ?? "").isEmpty
        default: return true
        }
    }

    /// Only the data the action uses (a profile never stores another action's leftovers).
    public var trimmed: MappingItem {
        MappingItem(action: action, mode: mode == .hold ? .hold : .tap,
                    learnedShortcut: action == .learnedShortcut ? learnedShortcut : nil,
                    text: action == .customText ? text : nil,
                    appBundleID: action == .openApp ? appBundleID : nil)
    }

    // The JSON form: `action` as its stored rawValue, `mode` only when hold, data only when set.
    private enum CodingKeys: String, CodingKey { case action, mode, learnedShortcut, text, appBundleID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .action)
        guard let action = RemoteAction.parse(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "unknown action \(raw)")
        }
        self.action = action
        mode = (try? c.decodeIfPresent(TriggerMode.self, forKey: .mode)) ?? .tap
        learnedShortcut = try? c.decodeIfPresent(LearnedShortcut.self, forKey: .learnedShortcut)
        text = try? c.decodeIfPresent(TextActionSpec.self, forKey: .text)
        appBundleID = try? c.decodeIfPresent(String.self, forKey: .appBundleID)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action.rawValue, forKey: .action)
        if mode == .hold { try c.encode(mode, forKey: .mode) }
        try c.encodeIfPresent(learnedShortcut, forKey: .learnedShortcut)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(appBundleID, forKey: .appBundleID)
    }
}

extension TriggerMode: Codable {}

extension MappingLayer {
    /// The item a target is bound to in this layer.
    public func item(for target: MappingTarget) -> MappingItem {
        let key = target.storageKey
        let action: RemoteAction
        switch target {
        case .button(let button): action = buttonMappings[button] ?? .none
        case .doubleClick(let button): action = doubleClickMappings[button] ?? .none
        }
        return MappingItem(action: action, mode: mode(for: target), learnedShortcut: learnedShortcuts[key],
                           text: textActions[key], appBundleID: appActions[key])
    }
}

extension MappingLayer {
    /// Writes an item into the global tables. The action, its mode and the data it carries are
    /// written; data of other kinds is kept (re-picking "Custom Text" brings its text back).
    public mutating func setItem(_ item: MappingItem, for target: MappingTarget) {
        let key = target.storageKey
        switch target {
        case .button(let button): buttonMappings[button] = item.action
        case .doubleClick(let button): doubleClickMappings[button] = item.action
        }
        triggerModes[key] = item.mode == .hold ? .hold : nil
        if let shortcut = item.learnedShortcut { learnedShortcuts[key] = shortcut }
        if let text = item.text { textActions[key] = text }
        if let app = item.appBundleID, !app.isEmpty { appActions[key] = app }
    }
}

/// One app's profile: only its overrides, keyed by `MappingTarget.storageKey` (D6).
public struct AppProfile: Equatable {
    public let bundleID: String
    /// Shown in the sidebar; refreshed from the installed app when it can be found.
    public var name: String
    public var overrides: [String: MappingItem]

    public init(bundleID: String, name: String, overrides: [String: MappingItem] = [:]) {
        self.bundleID = bundleID
        self.name = name
        self.overrides = overrides
    }
}

extension AppProfile {
    /// Buttons with at least one overridden trigger (the sidebar count, the legend, the dot).
    public var overriddenButtons: Set<String> {
        Set(overrides.keys.map { $0.hasPrefix("double:") ? String($0.dropFirst("double:".count)) : $0 })
    }
}

/// Where a resolved item came from.
public enum MappingSource: Equatable {
    case global
    case app(bundleID: String)
    case device(String)
}

/// All mapping layers: the global layer, app profiles in sidebar order, and the reserved
/// per-remote layer (D7: model only, keyed by remote serial; nothing writes it yet).
public struct MappingConfiguration: Equatable {
    public var global: MappingLayer
    public var apps: [AppProfile]
    public var devices: [String: [String: MappingItem]]

    public init(global: MappingLayer = MappingLayer(), apps: [AppProfile] = [], devices: [String: [String: MappingItem]] = [:]) {
        self.global = global
        self.apps = apps
        self.devices = devices
    }

    public func app(_ bundleID: String) -> AppProfile? {
        apps.first { $0.bundleID == bundleID }
    }

    /// D7: app > device > global, item by item.
    public func resolve(_ target: MappingTarget, app bundleID: String? = nil, device: String? = nil) -> (item: MappingItem, source: MappingSource) {
        let key = target.storageKey
        if let bundleID = bundleID, let item = app(bundleID)?.overrides[key] { return (item, .app(bundleID: bundleID)) }
        if let device = device, let item = devices[device]?[key] { return (item, .device(device)) }
        return (global.item(for: target), .global)
    }

    /// A press's snapshot (FEAT-02): both bindings of a button, resolved for the profile in
    /// effect at that moment; no double binding when the double click resolves to nothing.
    public func bindings(for button: String, app bundleID: String? = nil, device: String? = nil) -> (single: InputBinding, double: InputBinding?) {
        let single = resolve(.button(button), app: bundleID, device: device).item
        let doubleTarget = MappingTarget.doubleClick(button)
        let double = resolve(doubleTarget, app: bundleID, device: device).item
        return (InputBinding(item: single, storageKey: button),
                double.action == .none ? nil : InputBinding(item: double, storageKey: doubleTarget.storageKey))
    }

    // MARK: Editing an app profile

    public mutating func addApp(_ bundleID: String, name: String, copyingFrom source: String? = nil) {
        guard app(bundleID) == nil, !bundleID.isEmpty else { return }
        apps.append(AppProfile(bundleID: bundleID, name: name, overrides: source.flatMap { app($0)?.overrides } ?? [:]))
    }

    public mutating func removeApp(_ bundleID: String) {
        apps.removeAll { $0.bundleID == bundleID }
    }

    /// Sets (or, with nil, reverts) one override; an incomplete item is not stored.
    public mutating func setOverride(_ item: MappingItem?, for target: MappingTarget, app bundleID: String) {
        guard let index = apps.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        if let item = item, item.isComplete {
            apps[index].overrides[target.storageKey] = item.trimmed
        } else {
            apps[index].overrides[target.storageKey] = nil
        }
    }

    public mutating func revertAll(app bundleID: String) {
        guard let index = apps.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        apps[index].overrides.removeAll()
    }
}

/// Which app profile is in effect for the frontmost app (FEAT-02 audit constraints): none —
/// the global layer — when no app is frontmost or it has no bundle id, when Wand itself (its
/// panel) is frontmost, or when the frontmost app has no profile. An app that quit is no
/// longer frontmost, so its profile ends with it.
public enum ActiveProfile {
    public static func bundleID(frontmost: String?, own: String?, profiles: [AppProfile]) -> String? {
        guard let frontmost = frontmost, !frontmost.isEmpty, frontmost != own else { return nil }
        return profiles.contains { $0.bundleID == frontmost } ? frontmost : nil
    }
}
