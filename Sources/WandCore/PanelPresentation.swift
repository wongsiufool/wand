import CoreGraphics
import Foundation

// ARCH-08: what the panel says about keys and remotes (design v23 §5, 11.2 items 9–11).

/// Localization key of a button's display name. The data key stays the same on every model
/// (exports are unaffected); only the shown name differs (11.2 item 10): the first generation's
/// voice key is on the front ("Siri/Voice Button"), and its back key is labelled MENU.
public enum PanelKeyName {
    public static func stringKey(for key: String, outline: RemoteOutline) -> String {
        if outline == .gen1, key == "siri" || key == "menu" { return "button.\(key).gen1" }
        return "button.\(key)"
    }

    /// The center press is the only click / drag source and is not mappable (11.2 item 11).
    public static func isLocked(_ key: String) -> Bool { key == "select" }
}

/// What a key is bound to, as text, for labels, the list and VoiceOver.
public struct PanelBindingText: Equatable {
    public var single: String
    /// nil when no double-click action is set.
    public var double: String?

    public init(single: String, double: String? = nil) {
        self.single = single
        self.double = double
    }
}

/// VoiceOver for the diagram (design §5): one button element per key, labelled like
/// "Play/Pause, click Enter, double-click Shift+Tab"; the center press is marked unavailable
/// with the reason. The view turns each item into an NSAccessibilityElement one to one.
public struct DiagramAccessibilityItem: Equatable {
    public let key: String
    public let label: String
    public let isEnabled: Bool
    /// In the diagram view's coordinates (flipped).
    public let frame: CGRect
}

public struct DiagramAccessibilityStrings {
    /// "%1$@, click %2$@"
    public var single: String
    /// "%1$@, click %2$@, double-click %3$@"
    public var singleAndDouble: String
    /// "%@, unavailable: fixed to mouse click and drag"
    public var locked: String

    public init(single: String, singleAndDouble: String, locked: String) {
        self.single = single
        self.singleAndDouble = singleAndDouble
        self.locked = locked
    }
}

public enum DiagramAccessibility {
    public static func items(layout: DiagramLayout, strings: DiagramAccessibilityStrings,
                             name: (String) -> String, binding: (String) -> PanelBindingText) -> [DiagramAccessibilityItem] {
        DiagramNavigation.keys(of: layout.geometry).map { key in
            let keyName = name(key)
            let label: String
            if PanelKeyName.isLocked(key) {
                label = format(strings.locked, [keyName])
            } else {
                let text = binding(key)
                label = text.double.map { format(strings.singleAndDouble, [keyName, text.single, $0]) }
                    ?? format(strings.single, [keyName, text.single])
            }
            return DiagramAccessibilityItem(key: key, label: label, isEnabled: !PanelKeyName.isLocked(key),
                                            frame: layout.accessibilityFrame(for: key))
        }
    }

    /// Positional `%@` / `%n$@` substitution (WandCore has no Foundation String(format:) for
    /// objects on every platform this is tested on, and the inputs are plain strings).
    static func format(_ template: String, _ args: [String]) -> String {
        var out = template
        for (i, arg) in args.enumerated() { out = out.replacingFirst("%\(i + 1)$@", with: arg) }
        for arg in args where out.contains("%@") { out = out.replacingFirst("%@", with: arg) }
        return out
    }
}

private extension String {
    func replacingFirst(_ target: String, with replacement: String) -> String {
        guard let range = range(of: target) else { return self }
        return replacingCharacters(in: range, with: replacement)
    }
}

/// Which remote the diagram shows (11.2 item 9, design ⑧ / ⑧+): it follows the remote last
/// pressed until the user picks one from the popup, which locks it until the panel closes.
/// When the remote shown disconnects, it switches to the most recently used one still
/// connected (and says so); with none left it keeps the last outline.
public struct DiagramRemoteSelector: Equatable {
    public struct Remote: Equatable {
        public let id: DeviceID
        public let model: AppleRemoteModel
        public let lastUsed: Double

        public init(id: DeviceID, model: AppleRemoteModel, lastUsed: Double) {
            self.id = id
            self.model = model
            self.lastUsed = lastUsed
        }
    }

    public enum Choice: Equatable {
        case device(DeviceID)
        /// "Preview when not connected": an outline without a device.
        case preview(RemoteOutline)
    }

    /// The remote shown disconnected and the diagram moved to another one.
    public struct Switch: Equatable {
        public let from: DeviceID
        public let to: DeviceID

        public init(from: DeviceID, to: DeviceID) {
            self.from = from
            self.to = to
        }
    }

    public private(set) var choice: Choice?
    public private(set) var isLocked = false
    public private(set) var outline: RemoteOutline = .gen23
    private var connected: [Remote] = []

    public init() {}

    /// The device shown, if the choice is a connected device.
    public var shownDevice: DeviceID? {
        if case .device(let id)? = choice, connected.contains(where: { $0.id == id }) { return id }
        return nil
    }

    /// New connected set. Returns the switch to report when the shown remote went away.
    @discardableResult
    public mutating func update(connected remotes: [Remote]) -> Switch? {
        let previous = shownDevice
        connected = remotes
        let mostRecent = remotes.max { $0.lastUsed < $1.lastUsed }
        switch choice {
        case .device(let id)? where remotes.contains(where: { $0.id == id }):
            break
        case .preview?:
            break
        default:
            if let next = mostRecent {
                choice = .device(next.id)
            } else if previous != nil {
                choice = nil               // keep the last outline
            }
        }
        refreshOutline()
        if let previous = previous, shownDevice != previous, let now = shownDevice {
            return Switch(from: previous, to: now)
        }
        return nil
    }

    /// A press on `device`: show it, unless the user locked a choice.
    public mutating func pressed(_ device: DeviceID) {
        guard !isLocked, connected.contains(where: { $0.id == device }) else { return }
        choice = .device(device)
        refreshOutline()
    }

    /// Chosen in the popup: locked until `panelClosed()`.
    public mutating func choose(_ choice: Choice) {
        self.choice = choice
        isLocked = true
        refreshOutline()
    }

    public mutating func panelClosed() {
        isLocked = false
    }

    private mutating func refreshOutline() {
        switch choice {
        case .device(let id)?:
            if let remote = connected.first(where: { $0.id == id }) { outline = RemoteOutline(model: remote.model) }
        case .preview(let preview)?:
            outline = preview
        case nil:
            break
        }
    }
}

/// The action picker's categories and search (design ②).
public enum ActionCatalog {
    public enum Category: String, CaseIterable {
        case common, functionKeys, navigation, modifiers, mouse, fKeys, combos, custom

        /// Badge shown before the category name.
        public var glyph: String {
            switch self {
            case .common: return "★"
            case .functionKeys: return "⏎"
            case .navigation: return "↕"
            case .modifiers: return "⌘"
            case .mouse: return "↖"
            case .fKeys: return "F"
            case .combos: return "⌘F"
            case .custom: return "✦"
            }
        }
    }

    public static func actions(in category: Category) -> [RemoteAction] {
        switch category {
        case .common: return [.enter, .esc, .tab, .shiftTab, .ctrlC, .space, .rightCmd, .fn, .leftClick]
        case .functionKeys: return [.enter, .tab, .space, .backspace, .delete, .esc]
        case .navigation: return [.up, .down, .left, .right, .pageUp, .pageDown]
        case .modifiers: return [.leftCtrl, .rightCtrl, .leftCmd, .rightCmd, .leftOpt, .rightOpt, .leftShift, .rightShift, .fn]
        case .mouse: return [.leftClick, .rightClick, .cursorUp, .cursorDown, .cursorLeft, .cursorRight]
        case .fKeys: return [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
        case .combos: return [.cmdC, .cmdV, .cmdX, .cmdZ, .cmdShiftZ, .cmdA, .cmdS, .cmdW, .cmdF, .ctrlC, .shiftTab,
                              .cmdF1, .cmdF2, .cmdF3, .cmdF4, .cmdF5, .cmdF6, .cmdF7, .cmdF8, .cmdF9, .cmdF10, .cmdF11, .cmdF12]
        case .custom: return [.learnedShortcut, .customText, .openApp, .none]
        }
    }

    /// The category an action belongs to outside "Common" (search results are grouped by it).
    public static func home(of action: RemoteAction) -> Category {
        for category in Category.allCases where category != .common && actions(in: category).contains(action) {
            return category
        }
        return .custom
    }

    /// Key-cap glyph shown in the picker, the inspector's action button and the list.
    public static func cap(_ action: RemoteAction) -> String {
        switch action {
        case .enter: return "⏎"
        case .tab: return "⇥"
        case .space: return "␣"
        case .backspace: return "⌫"
        case .delete: return "⌦"
        case .esc: return "esc"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        case .leftCtrl: return "L⌃"
        case .rightCtrl: return "R⌃"
        case .leftCmd: return "L⌘"
        case .rightCmd: return "R⌘"
        case .leftOpt: return "L⌥"
        case .rightOpt: return "R⌥"
        case .leftShift: return "L⇧"
        case .rightShift: return "R⇧"
        case .fn: return "fn"
        case .leftClick: return "L"
        case .rightClick: return "R"
        case .cursorUp: return "⇡"
        case .cursorDown: return "⇣"
        case .cursorLeft: return "⇠"
        case .cursorRight: return "⇢"
        case .pageUp: return "⇞"
        case .pageDown: return "⇟"
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12: return action.rawValue.uppercased()
        case .cmdC: return "⌘C"
        case .cmdV: return "⌘V"
        case .cmdX: return "⌘X"
        case .cmdZ: return "⌘Z"
        case .cmdShiftZ: return "⇧⌘Z"
        case .cmdA: return "⌘A"
        case .cmdS: return "⌘S"
        case .cmdW: return "⌘W"
        case .cmdF: return "⌘F"
        case .ctrlC: return "⌃C"
        case .shiftTab: return "⇧⇥"
        case .cmdF1, .cmdF2, .cmdF3, .cmdF4, .cmdF5, .cmdF6, .cmdF7, .cmdF8, .cmdF9, .cmdF10, .cmdF11, .cmdF12:
            return "⌘F" + action.rawValue.dropFirst(4)
        case .learnedShortcut: return "kbd"
        case .customText: return "Aa"
        case .openApp: return "↗"
        case .none: return "—"
        }
    }

    /// Searchable text of an action (localized by the caller).
    public struct Text: Equatable {
        public var title: String
        /// What it is for ("Submit input"), shown under the title.
        public var use: String
        /// Extra search words ("voice", "dictation").
        public var aliases: [String]

        public init(title: String, use: String = "", aliases: [String] = []) {
            self.title = title
            self.use = use
            self.aliases = aliases
        }
    }

    public struct Result: Equatable {
        public let category: Category
        public let actions: [RemoteAction]
    }

    /// Actions matching `query` in title, use or aliases (case-insensitive), grouped by their
    /// home category in category order; an empty query matches nothing.
    public static func search(_ query: String, text: (RemoteAction) -> Text) -> [Result] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        var groups: [Category: [RemoteAction]] = [:]
        for category in Category.allCases where category != .common {
            for action in actions(in: category) where home(of: action) == category {
                let t = text(action)
                let haystack = ([t.title, t.use] + t.aliases).map { $0.lowercased() }
                if haystack.contains(where: { $0.contains(needle) }) { groups[category, default: []].append(action) }
            }
        }
        return Category.allCases.compactMap { c in groups[c].map { Result(category: c, actions: $0) } }
    }
}

/// Names of remotes in the sidebar: a second remote of the same model gets "(2)", a third "(3)"
/// (design §5), numbered in the order they were first seen and stable after that.
public enum RemoteNaming {
    /// The number to append (2, 3, …) per remote; remotes without a namesake are absent.
    public static func ordinals(_ remotes: [(id: DeviceID, model: AppleRemoteModel)]) -> [DeviceID: Int] {
        var seen: [AppleRemoteModel: Int] = [:]
        var result: [DeviceID: Int] = [:]
        for remote in remotes {
            let n = seen[remote.model, default: 0] + 1
            seen[remote.model] = n
            if n > 1 { result[remote.id] = n }
        }
        return result
    }
}

/// The sidebar's remote rows (design ①, ⑧): who is connected, who was just used, which one
/// drives the pointer (with ≥ 2 connected) and which one the diagram shows.
public struct PanelRemoteRow: Equatable {
    public let id: DeviceID
    public let model: AppleRemoteModel
    public let isConnected: Bool
    /// Pressed within the last 3 s ("Just used").
    public let justUsed: Bool
    public let drivesCursor: Bool
    public let isShown: Bool

    public static let justUsedSeconds: Double = 3

    /// `entries` in the roster's order; `cursorDevice` is the remote whose digitizer the
    /// trackpad follows (TouchHandler's MultitouchSupport device, mapped by LocationID).
    public static func rows(entries: [RemoteRoster.Entry], lastPress: [DeviceID: Double], now: Double,
                            cursorDevice: DeviceID?, shown: DeviceID?) -> [PanelRemoteRow] {
        let multi = entries.filter(\.isConnected).count >= 2
        return entries.map { entry in
            let pressed = lastPress[entry.id].map { now - $0 < justUsedSeconds } ?? false
            return PanelRemoteRow(id: entry.id, model: entry.model, isConnected: entry.isConnected,
                                  justUsed: pressed && entry.isConnected,
                                  drivesCursor: multi && entry.isConnected && cursorDevice == entry.id,
                                  isShown: shown == entry.id)
        }
    }
}
