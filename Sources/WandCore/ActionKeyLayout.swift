import Foundation

/// Which modifier state a keyboard layout is read in. Under Command some layouts produce other
/// characters than they type (e.g. "Dvorak – QWERTY ⌘" types Dvorak but its shortcuts follow
/// QWERTY), so shortcuts are looked up in the Command state first.
public enum ActionLayoutState: Equatable {
    case plain, command
}

/// Character → key code table of one keyboard layout (BUG-03), built from a translate function
/// (in the App: `UCKeyTranslate` on the layout's 'uchr' data) so it can be tested with a fake
/// layout. Characters are compared lowercased; keypad keys are never used; when several keys
/// produce the same character the lowest key code wins.
public struct ActionKeyLayout {
    private let commandMap: [Character: UInt16]
    private let plainMap: [Character: UInt16]

    public init(translate: (UInt16, ActionLayoutState) -> String?) {
        func table(_ state: ActionLayoutState) -> [Character: UInt16] {
            var map: [Character: UInt16] = [:]
            for code in UInt16(0)...127 where !ActionKeyCode.keypad.contains(code) {
                guard let output = translate(code, state), output.count == 1,
                      let character = output.lowercased().first, map[character] == nil else { continue }
                map[character] = code
            }
            return map
        }
        commandMap = table(.command)
        plainMap = table(.plain)
    }

    /// The key that produces `character` in this layout, for a shortcut with or without
    /// Command (Control shortcuts use the plain state).
    public func keyCode(for character: Character, command: Bool) -> UInt16? {
        let c = Character(character.lowercased())
        return command ? (commandMap[c] ?? plainMap[c]) : plainMap[c]
    }
}

/// Resolves a shortcut character to a key code: the current layout first, then the
/// ASCII-capable layout (input methods such as Pinyin / Kana, or non-Latin layouts), then the
/// ANSI position as a last resort.
public struct ActionKeyResolver {
    public let layouts: [ActionKeyLayout]

    public init(layouts: [ActionKeyLayout]) {
        self.layouts = layouts
    }

    /// The ANSI table only (no layout information available).
    public static let ansi = ActionKeyResolver(layouts: [])

    public func keyCode(for character: Character, modifiers: ActionModifiers) -> UInt16 {
        let command = modifiers.contains(.command)
        for layout in layouts {
            if let code = layout.keyCode(for: character, command: command) { return code }
        }
        return ActionKeyCode.ansiLetters[Character(character.lowercased())] ?? 0
    }
}
