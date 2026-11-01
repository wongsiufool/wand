import Foundation

/// A shortcut recorded with "learn": replayed by physical key code, never re-resolved through
/// the layout (the user pressed that physical key).
public struct ActionShortcut: Equatable {
    public let keyCode: UInt16
    public let modifiers: ActionModifiers

    public init(keyCode: UInt16, modifiers: ActionModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public enum ActionTextSuffix: Equatable {
    case none, space, enter
}

/// What executing a mapped action takes.
public enum ActionCommand: Equatable {
    case none
    /// Post these events in order as one unit.
    case events([ActionEvent])
    /// Custom text; `droppedCharacters` > 0 when it was cut at `ActionTextChunker.maxCharacters`.
    case text([ActionEvent], droppedCharacters: Int)
    /// A click: the App adds the click count and cursor position (BUG-07).
    case click(ActionMouseButton)
    /// Nudge the cursor by this many d-pad steps.
    case moveCursor(dx: Int, dy: Int)
    case openApp
}

/// Expands a `RemoteAction` into what the executor does. Preset shortcuts name a character and
/// are resolved through the current keyboard layout (BUG-03); learned shortcuts keep their key
/// code; data-backed actions take their data as arguments.
public enum ActionPlanner {
    public static func command(for action: RemoteAction, resolver: ActionKeyResolver,
                               shortcut: ActionShortcut? = nil,
                               text: (String, ActionTextSuffix)? = nil,
                               newline: TextNewlineMode = .return) -> ActionCommand {
        func key(_ code: UInt16, _ modifiers: ActionModifiers = []) -> ActionCommand {
            .events(ActionSequence.keyTap(code, modifiers: modifiers))
        }
        func character(_ c: Character, _ modifiers: ActionModifiers) -> ActionCommand {
            key(resolver.keyCode(for: c, modifiers: modifiers), modifiers)
        }
        func modifier(_ code: UInt16, _ flag: ActionModifiers) -> ActionCommand {
            .events(ActionSequence.modifierTap(code, modifier: flag))
        }
        func functionKey(_ n: Int, _ modifiers: ActionModifiers = []) -> ActionCommand {
            key(ActionKeyCode.functionKeys[n - 1], modifiers)
        }

        switch action {
        case .none: return .none
        // 第 1 类 · 功能键
        case .enter: return key(ActionKeyCode.returnKey)
        case .tab: return key(ActionKeyCode.tab)
        case .space: return key(ActionKeyCode.space)
        case .backspace: return key(ActionKeyCode.delete)          // 退格删除
        case .delete: return key(ActionKeyCode.forwardDelete)      // 向前删除
        case .esc: return key(ActionKeyCode.escape)
        case .up: return key(ActionKeyCode.upArrow)
        case .down: return key(ActionKeyCode.downArrow)
        case .left: return key(ActionKeyCode.leftArrow)
        case .right: return key(ActionKeyCode.rightArrow)
        case .leftCtrl: return modifier(ActionKeyCode.control, .control)
        case .rightCtrl: return modifier(ActionKeyCode.rightControl, .control)
        case .leftCmd: return modifier(ActionKeyCode.command, .command)
        case .rightCmd: return modifier(ActionKeyCode.rightCommand, .command)
        case .leftOpt: return modifier(ActionKeyCode.option, .option)
        case .rightOpt: return modifier(ActionKeyCode.rightOption, .option)
        case .leftShift: return modifier(ActionKeyCode.shift, .shift)
        case .rightShift: return modifier(ActionKeyCode.rightShift, .shift)
        case .fn: return .events(ActionSequence.functionTap())
        case .leftClick: return .click(.left)
        case .rightClick: return .click(.right)
        case .cursorUp: return .moveCursor(dx: 0, dy: -1)
        case .cursorDown: return .moveCursor(dx: 0, dy: 1)
        case .cursorLeft: return .moveCursor(dx: -1, dy: 0)
        case .cursorRight: return .moveCursor(dx: 1, dy: 0)
        case .pageUp: return key(ActionKeyCode.pageUp)
        case .pageDown: return key(ActionKeyCode.pageDown)
        // 第 2 类 · F 键
        case .f1: return functionKey(1); case .f2: return functionKey(2); case .f3: return functionKey(3)
        case .f4: return functionKey(4); case .f5: return functionKey(5); case .f6: return functionKey(6)
        case .f7: return functionKey(7); case .f8: return functionKey(8); case .f9: return functionKey(9)
        case .f10: return functionKey(10); case .f11: return functionKey(11); case .f12: return functionKey(12)
        // 第 3 类 · 组合键（按字符语义，BUG-03）
        case .cmdC: return character("c", .command)
        case .cmdV: return character("v", .command)
        case .cmdX: return character("x", .command)
        case .cmdZ: return character("z", .command)
        case .cmdShiftZ: return character("z", [.command, .shift])
        case .cmdA: return character("a", .command)
        case .cmdS: return character("s", .command)
        case .cmdW: return character("w", .command)
        case .cmdF: return character("f", .command)
        case .ctrlC: return character("c", .control)
        case .shiftTab: return key(ActionKeyCode.tab, .shift)
        case .cmdF1: return functionKey(1, .command); case .cmdF2: return functionKey(2, .command)
        case .cmdF3: return functionKey(3, .command); case .cmdF4: return functionKey(4, .command)
        case .cmdF5: return functionKey(5, .command); case .cmdF6: return functionKey(6, .command)
        case .cmdF7: return functionKey(7, .command); case .cmdF8: return functionKey(8, .command)
        case .cmdF9: return functionKey(9, .command); case .cmdF10: return functionKey(10, .command)
        case .cmdF11: return functionKey(11, .command); case .cmdF12: return functionKey(12, .command)
        case .learnedShortcut:
            guard let shortcut = shortcut else { return .none }
            // Fn is a modifier, not a regular key — keyDown/keyUp for kVK_Function is silently
            // ignored by most apps, so a learned "Fn alone" must go through flagsChanged.
            if shortcut.keyCode == ActionKeyCode.function && shortcut.modifiers.subtracting(.function).isEmpty {
                return .events(ActionSequence.functionTap())
            }
            // A learned lone Command / Shift / Option / Control (left or right) is a modifier
            // press: its release carries no flags, or the modifier stays down for the next
            // event (CX-07) — the same sequence as the preset modifier actions.
            if let flag = ActionKeyCode.modifierFlag(of: shortcut.keyCode) {
                return .events(ActionSequence.modifierTap(shortcut.keyCode, modifier: shortcut.modifiers.union(flag)))
            }
            return key(shortcut.keyCode, shortcut.modifiers)
        // 特殊功能
        case .customText:
            guard let (string, suffix) = text else { return .none }
            let split = ActionTextChunker.split(suffix == .space ? string + " " : string)
            let events = ActionSequence.text(split.segments, suffix: suffix == .enter ? ActionKeyCode.returnKey : nil,
                                             newline: newline)
            return .text(events, droppedCharacters: split.droppedCharacters)
        case .openApp: return .openApp
        }
    }

}
