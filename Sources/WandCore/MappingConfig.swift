import Foundation

// 映射配置版本化与损坏隔离（NEW-12）。
// The persisted mapping tables, their schema version, the old-bundle-id carry-over and
// per-entry decoding. The App only supplies a key-value store (UserDefaults).

/// A shortcut recorded in the panel ("learn"). Stored as JSON; field names are the format.
public struct LearnedShortcut: Codable, Equatable {
    public let keyCode: UInt16
    public let flagsRawValue: UInt64
    public let label: String

    public init(keyCode: UInt16, flagsRawValue: UInt64, label: String) {
        self.keyCode = keyCode
        self.flagsRawValue = flagsRawValue
        self.label = label
    }
}

public enum TextActionSuffix: String, Codable { case none, space, enter }

/// How newlines inside custom text are typed (FEAT-11, decision D4). Shift+Return makes a line
/// break instead of sending in chat apps where Return sends.
public enum TextNewlineMode: String, Codable, CaseIterable {
    case `return`
    case shiftReturn
}

/// Custom text bound to an input. Stored as JSON; field names are the format.
public struct TextActionSpec: Codable, Equatable {
    public let text: String
    public let suffix: TextActionSuffix
    public let newlineMode: TextNewlineMode

    public init(text: String, suffix: TextActionSuffix, newlineMode: TextNewlineMode = .return) {
        self.text = text
        self.suffix = suffix
        self.newlineMode = newlineMode
    }

    private enum CodingKeys: String, CodingKey { case text, suffix, newlineMode }

    /// `newlineMode` is optional: absent (written before FEAT-11) or unknown means `.return`, and
    /// never costs the entry its text. `text` and `suffix` stay required.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        suffix = try container.decode(TextActionSuffix.self, forKey: .suffix)
        newlineMode = (try? container.decodeIfPresent(TextNewlineMode.self, forKey: .newlineMode)) ?? .return
    }
}

/// One complete set of mappings: actions per input plus the data the data-backed actions
/// need, all keyed by `MappingTarget.storageKey`.
public struct MappingLayer: Equatable {
    public var buttonMappings: [String: RemoteAction]
    public var doubleClickMappings: [String: RemoteAction]
    public var learnedShortcuts: [String: LearnedShortcut]
    public var textActions: [String: TextActionSpec]
    /// storageKey → bundle identifier.
    public var appActions: [String: String]
    /// storageKey → trigger mode (FEAT-01); only `.hold` is stored, a missing entry is tap.
    public var triggerModes: [String: TriggerMode]

    public init(buttonMappings: [String: RemoteAction] = MappingResolver.defaultButtonMappings,
                doubleClickMappings: [String: RemoteAction] = [:],
                learnedShortcuts: [String: LearnedShortcut] = [:],
                textActions: [String: TextActionSpec] = [:],
                appActions: [String: String] = [:],
                triggerModes: [String: TriggerMode] = [:]) {
        self.buttonMappings = buttonMappings
        self.doubleClickMappings = doubleClickMappings
        self.learnedShortcuts = learnedShortcuts
        self.textActions = textActions
        self.appActions = appActions
        self.triggerModes = triggerModes.filter { $0.value == .hold }
    }

    /// The trigger mode of a target (tap unless stored as hold).
    public func mode(for target: MappingTarget) -> TriggerMode {
        triggerModes[target.storageKey] ?? .tap
    }
}

/// The key-value store the configuration lives in (UserDefaults in the App, a dictionary in
/// tests). Values are property-list types.
public protocol MappingKeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: MappingKeyValueStore {}

/// Persisted form of the mapping configuration.
///
/// Schema v1 keeps the pre-versioning keys and formats for the global layer, so upgrading loses
/// nothing and an older Wand can still read the file; it adds `mappingSchemaVersion`. Every
/// entry of every table is decoded on its own: a bad entry is dropped and logged, the rest of
/// its table survives. Only a table that is not a dictionary at all is lost as a whole.
///
/// Schema v2 (FEAT-02) leaves every v1 key as it is — the global layer, read by v1 builds too —
/// and adds `mappingProfiles`: JSON holding the app profiles' overrides only (D6) and the
/// reserved device layer. v1 → v2 is therefore lossless by construction: nothing is rewritten,
/// an empty profile list is added. Profiles decode per profile and per item, like the tables.
public enum MappingConfigStore {
    public static let currentSchemaVersion = 2
    public static let schemaVersionKey = "mappingSchemaVersion"

    public enum Key {
        public static let buttonMappings = "buttonMappings"
        public static let doubleClickMappings = "doubleClickMappings"
        public static let learnedShortcuts = "learnedShortcuts"
        public static let textActions = "textActions"
        public static let appActions = "appActions"
        /// FEAT-01: `[storageKey: "hold"]`. A key of its own, so v1 readers simply ignore it.
        public static let triggerModes = "triggerModes"
        /// FEAT-02 (v2): `{"apps": [{bundleID, name, overrides: {storageKey: item}}], "devices": {…}}`.
        public static let profiles = "mappingProfiles"
        /// Set once the carry-over from com.mavrick.app has run.
        public static let legacyDomainMigrated = "legacyDomainMigrated"
    }

    /// Keys carried over from the pre-rename bundle id (com.mavrick.app).
    public static let legacyDomainKeys = [Key.buttonMappings, Key.doubleClickMappings, Key.learnedShortcuts,
                                          Key.textActions, Key.appActions, "dpadStep", "tapToClickEnabled"]

    public struct LoadResult {
        public let configuration: MappingConfiguration
        /// Schema version found in the store (0 = written before versioning).
        public let storedSchemaVersion: Int
        /// One line per entry dropped or repaired, for the log.
        public let problems: [String]
        /// Whether the store should be rewritten (migration, repairs, version bump).
        public let needsSave: Bool
    }

    // MARK: Legacy bundle id

    /// One-time carry-over from the app's previous bundle id after the rename to Wand. Gated by
    /// a dedicated sentinel (not a business key, which load writes back every launch); copies
    /// per key, only keys the new domain does not have yet. Returns the keys copied.
    @discardableResult
    public static func migrateLegacyDomain(into current: MappingKeyValueStore,
                                           from legacy: MappingKeyValueStore?) -> [String] {
        guard (current.object(forKey: Key.legacyDomainMigrated) as? Bool) != true, let legacy = legacy else { return [] }
        var copied: [String] = []
        for key in legacyDomainKeys where current.object(forKey: key) == nil && legacy.object(forKey: key) != nil {
            current.set(legacy.object(forKey: key), forKey: key)
            copied.append(key)
        }
        current.set(true, forKey: Key.legacyDomainMigrated)
        return copied
    }

    // MARK: Load

    public static func load(from store: MappingKeyValueStore) -> LoadResult {
        var problems: [String] = []
        let storedVersion = store.object(forKey: schemaVersionKey) as? Int ?? 0
        if storedVersion > currentSchemaVersion {
            problems.append("schema v\(storedVersion) is newer than v\(currentSchemaVersion); reading the v\(currentSchemaVersion) keys only")
        }

        let savedButtons = actionTable(store.object(forKey: Key.buttonMappings), table: Key.buttonMappings, &problems)
        let doubles = actionTable(store.object(forKey: Key.doubleClickMappings), table: Key.doubleClickMappings, &problems) ?? [:]
        var layer = MappingLayer(
            buttonMappings: MappingResolver.resolveButtonMappings(saved: savedButtons),
            doubleClickMappings: MappingResolver.resolveDoubleClickMappings(saved: doubles),
            learnedShortcuts: jsonTable(store.object(forKey: Key.learnedShortcuts), table: Key.learnedShortcuts, &problems),
            textActions: jsonTable(store.object(forKey: Key.textActions), table: Key.textActions, &problems),
            appActions: stringTable(store.object(forKey: Key.appActions), table: Key.appActions, &problems)
                .filter { key, value in
                    if value.isEmpty { problems.append("\(Key.appActions)[\(key)]: empty bundle id dropped") }
                    return !value.isEmpty
                },
            triggerModes: stringTable(store.object(forKey: Key.triggerModes), table: Key.triggerModes, &problems)
                .compactMapValues { raw in
                    guard let mode = TriggerMode(rawValue: raw) else {
                        problems.append("\(Key.triggerModes): unknown mode \"\(raw)\", dropped")
                        return nil
                    }
                    return mode
                }
        )
        reportUnknownNewlineModes(store.object(forKey: Key.textActions), &problems)
        repairDanglingActions(&layer, &problems)
        let (apps, devices) = profiles(store.object(forKey: Key.profiles), &problems)

        // Also rewrite when resolution changed a table (migrated rawValues, backfilled defaults).
        let needsSave = storedVersion < currentSchemaVersion || !problems.isEmpty
            || encodeActions(layer.buttonMappings) != (store.object(forKey: Key.buttonMappings) as? [String: String])
            || (doubles.isEmpty ? false : encodeActions(layer.doubleClickMappings) != doubles)
        return LoadResult(configuration: MappingConfiguration(global: layer, apps: apps, devices: devices),
                          storedSchemaVersion: storedVersion, problems: problems, needsSave: needsSave)
    }

    // MARK: Profiles (v2)

    private struct ProfilesFile: Codable {
        struct App: Codable {
            var bundleID: String
            var name: String
            var overrides: [String: MappingItem]
        }
        var apps: [App]
        var devices: [String: [String: MappingItem]]
    }

    /// Decodes the profiles: a profile without a bundle id, an undecodable or incomplete item
    /// is dropped on its own (reported); the rest survives.
    static func profiles(_ raw: Any?, _ problems: inout [String]) -> ([AppProfile], [String: [String: MappingItem]]) {
        guard let raw = raw else { return ([], [:]) }
        guard let data = raw as? Data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            problems.append("\(Key.profiles): not a JSON object, profiles reset")
            return ([], [:])
        }
        func items(_ raw: Any?, _ owner: String) -> [String: MappingItem] {
            guard let dict = raw as? [String: Any] else { return [:] }
            var result: [String: MappingItem] = [:]
            for (key, value) in dict {
                // (a bare string or number is not a valid top-level JSON object: it would raise)
                guard JSONSerialization.isValidJSONObject(value), let itemData = try? JSONSerialization.data(withJSONObject: value),
                      let item = try? JSONDecoder().decode(MappingItem.self, from: itemData) else {
                    problems.append("\(Key.profiles)[\(owner)][\(key)]: undecodable, dropped")
                    continue
                }
                guard item.isComplete else {
                    problems.append("\(Key.profiles)[\(owner)][\(key)]: \(item.action.rawValue) has no data, dropped")
                    continue
                }
                result[key] = item.trimmed
            }
            return result
        }
        var apps: [AppProfile] = []
        for entry in object["apps"] as? [Any] ?? [] {
            guard let app = entry as? [String: Any], let id = app["bundleID"] as? String, !id.isEmpty else {
                problems.append("\(Key.profiles): app profile without a bundle id, dropped")
                continue
            }
            guard !apps.contains(where: { $0.bundleID == id }) else {
                problems.append("\(Key.profiles)[\(id)]: duplicate profile, dropped")
                continue
            }
            apps.append(AppProfile(bundleID: id, name: app["name"] as? String ?? id, overrides: items(app["overrides"], id)))
        }
        var devices: [String: [String: MappingItem]] = [:]
        for (device, value) in object["devices"] as? [String: Any] ?? [:] {
            devices[device] = items(value, "device \(device)")
        }
        return (apps, devices)
    }

    public static func saveProfiles(_ configuration: MappingConfiguration, to store: MappingKeyValueStore) {
        let file = ProfilesFile(apps: configuration.apps.map { .init(bundleID: $0.bundleID, name: $0.name, overrides: $0.overrides) },
                                devices: configuration.devices)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(file) { store.set(data, forKey: Key.profiles) }
        stampVersion(store)
    }

    /// TextActionSpec falls back to `.return` for an unknown `newlineMode` on its own; this only
    /// reports it (the entry and its text are kept).
    static func reportUnknownNewlineModes(_ raw: Any?, _ problems: inout [String]) {
        guard let data = raw as? Data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for (key, entry) in object {
            guard let entry = entry as? [String: Any], let mode = entry["newlineMode"] else { continue }
            if (mode as? String).flatMap(TextNewlineMode.init(rawValue:)) == nil {
                problems.append("\(Key.textActions)[\(key)]: unknown newlineMode \"\(mode)\" → return")
            }
        }
    }

    /// An input bound to a data-backed action whose data is missing would look configured and
    /// do nothing. It is reset to `.none`, which the panel shows as unassigned.
    static func repairDanglingActions(_ layer: inout MappingLayer, _ problems: inout [String]) {
        func dataMissing(_ action: RemoteAction, _ key: String) -> Bool {
            switch action {
            case .learnedShortcut: return layer.learnedShortcuts[key] == nil
            case .customText: return layer.textActions[key] == nil
            case .openApp: return layer.appActions[key] == nil
            default: return false
            }
        }
        for (button, action) in layer.buttonMappings where dataMissing(action, button) {
            layer.buttonMappings[button] = RemoteAction.none
            problems.append("\(Key.buttonMappings)[\(button)]: \(action.rawValue) has no data → none")
        }
        for (button, action) in layer.doubleClickMappings {
            let key = MappingTarget.doubleClick(button).storageKey
            if dataMissing(action, key) {
                layer.doubleClickMappings[button] = RemoteAction.none
                problems.append("\(Key.doubleClickMappings)[\(button)]: \(action.rawValue) has no data → none")
            }
        }
    }

    /// `[button: action rawValue]`, keeping each string entry on its own. Unknown actions are
    /// reported here (MappingResolver drops them).
    static func actionTable(_ raw: Any?, table: String, _ problems: inout [String]) -> [String: String]? {
        guard let raw = raw else { return nil }
        guard let dict = raw as? [String: Any] else {
            problems.append("\(table): not a dictionary (\(type(of: raw))), table reset")
            return nil
        }
        var result: [String: String] = [:]
        for (key, value) in dict {
            guard let string = value as? String else {
                problems.append("\(table)[\(key)]: not a string, dropped")
                continue
            }
            if RemoteAction.parse(string) == nil {
                problems.append("\(table)[\(key)]: unknown action \"\(string)\", dropped")
                continue
            }
            result[key] = string
        }
        return result
    }

    static func stringTable(_ raw: Any?, table: String, _ problems: inout [String]) -> [String: String] {
        guard let raw = raw else { return [:] }
        guard let dict = raw as? [String: Any] else {
            problems.append("\(table): not a dictionary (\(type(of: raw))), table reset")
            return [:]
        }
        var result: [String: String] = [:]
        for (key, value) in dict {
            if let string = value as? String { result[key] = string } else { problems.append("\(table)[\(key)]: not a string, dropped") }
        }
        return result
    }

    /// A JSON object (stored as Data) whose values decode one by one.
    static func jsonTable<T: Decodable>(_ raw: Any?, table: String, _ problems: inout [String]) -> [String: T] {
        guard let raw = raw else { return [:] }
        guard let data = raw as? Data else {
            problems.append("\(table): not data (\(type(of: raw))), table reset")
            return [:]
        }
        guard let entries = try? JSONDecoder().decode([String: LossyValue<T>].self, from: data) else {
            problems.append("\(table): not a JSON object, table reset")
            return [:]
        }
        var result: [String: T] = [:]
        for (key, entry) in entries {
            if let value = entry.value { result[key] = value } else { problems.append("\(table)[\(key)]: undecodable, dropped") }
        }
        return result
    }

    // MARK: Save

    public static func encodeActions(_ table: [String: RemoteAction]) -> [String: String] {
        table.mapValues(\.rawValue)
    }

    /// Write the whole configuration: the global layer in its v1 keys, then the profiles.
    public static func save(_ configuration: MappingConfiguration, to store: MappingKeyValueStore) {
        saveProfiles(configuration, to: store)
        let layer = configuration.global
        saveButtonMappings(layer.buttonMappings, to: store)
        saveDoubleClickMappings(layer.doubleClickMappings, to: store)
        saveLearnedShortcuts(layer.learnedShortcuts, to: store)
        saveTextActions(layer.textActions, to: store)
        saveAppActions(layer.appActions, to: store)
        saveTriggerModes(layer.triggerModes, to: store)
    }

    public static func saveTriggerModes(_ table: [String: TriggerMode], to store: MappingKeyValueStore) {
        store.set(table.filter { $0.value == .hold }.mapValues(\.rawValue), forKey: Key.triggerModes)
        stampVersion(store)
    }

    public static func saveButtonMappings(_ table: [String: RemoteAction], to store: MappingKeyValueStore) {
        store.set(encodeActions(table), forKey: Key.buttonMappings)
        stampVersion(store)
    }

    public static func saveDoubleClickMappings(_ table: [String: RemoteAction], to store: MappingKeyValueStore) {
        store.set(encodeActions(table), forKey: Key.doubleClickMappings)
        stampVersion(store)
    }

    public static func saveLearnedShortcuts(_ table: [String: LearnedShortcut], to store: MappingKeyValueStore) {
        if let data = try? JSONEncoder().encode(table) { store.set(data, forKey: Key.learnedShortcuts) }
        stampVersion(store)
    }

    public static func saveTextActions(_ table: [String: TextActionSpec], to store: MappingKeyValueStore) {
        if let data = try? JSONEncoder().encode(table) { store.set(data, forKey: Key.textActions) }
        stampVersion(store)
    }

    public static func saveAppActions(_ table: [String: String], to store: MappingKeyValueStore) {
        store.set(table, forKey: Key.appActions)
        stampVersion(store)
    }

    /// Record the schema this build writes, never lowering one written by a newer build.
    private static func stampVersion(_ store: MappingKeyValueStore) {
        let stored = store.object(forKey: schemaVersionKey) as? Int ?? 0
        if stored < currentSchemaVersion { store.set(currentSchemaVersion, forKey: schemaVersionKey) }
    }
}

/// Decodes to nil instead of throwing, so one bad value does not fail its whole container.
struct LossyValue<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
