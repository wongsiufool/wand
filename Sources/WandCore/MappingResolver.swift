import Foundation

/// Pure rules for turning persisted mapping dictionaries (button key → action rawValue)
/// into live mappings. Persistence (UserDefaults read/write) stays in the app target.
public enum MappingResolver {
    /// Factory button mappings, used on first launch and by "reset to defaults".
    public static let defaultButtonMappings: [String: RemoteAction] = [
        "playPause": .enter,
        "menu": .esc,
        "select": .leftClick,
        "volumeUp": .up,
        "volumeDown": .down,
        "siri": .space,
        "tv": .ctrlC,
        "power": .none,
        "mute": .none,
        // 方向环点击默认平移光标；在面板里可改绑任意动作
        "dpadUp": .cursorUp,
        "dpadDown": .cursorDown,
        "dpadLeft": .cursorLeft,
        "dpadRight": .cursorRight
    ]

    /// Resolve the persisted "buttonMappings" value. `saved == nil` (nothing stored, or not a
    /// [String: String]) yields the defaults. Otherwise: parse migrates pre-reorg rawValues and
    /// drops unrecognized ones, missing default buttons are backfilled, and "select" is forced
    /// to leftClick (it is hard-wired to click/drag in the HID handler and locked in the panel).
    public static func resolveButtonMappings(saved: [String: String]?) -> [String: RemoteAction] {
        guard let saved = saved else { return defaultButtonMappings }
        var mappings: [String: RemoteAction] = [:]
        for (button, actionRaw) in saved {
            if let action = RemoteAction.parse(actionRaw) {
                mappings[button] = action
            }
        }
        for (button, action) in defaultButtonMappings where mappings[button] == nil {
            mappings[button] = action
        }
        mappings["select"] = .leftClick
        return mappings
    }

    /// Resolve the persisted "doubleClickMappings" value: parse (with migration) each entry and
    /// drop unrecognized ones. No defaults are backfilled.
    public static func resolveDoubleClickMappings(saved: [String: String]) -> [String: RemoteAction] {
        var mappings: [String: RemoteAction] = [:]
        for (button, raw) in saved {
            if let action = RemoteAction.parse(raw) { mappings[button] = action }
        }
        return mappings
    }
}
