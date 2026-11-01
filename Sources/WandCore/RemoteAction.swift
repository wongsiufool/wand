import Foundation

/// Everything an input can trigger, grouped into three families the panel shows as submenus:
/// function keys, F-keys, and combos — plus the data-backed special actions. The case name is
/// the persisted rawValue (terse, stable); pre-reorg saved strings migrate via `parse`.
/// `learnedShortcut` / `customText` / `openApp` are placeholders whose data lives in a side
/// table keyed by `MappingTarget.storageKey`, so they only appear once configured.
public enum RemoteAction: String, CaseIterable {
    // 第 1 类 · 单一功能键
    case enter, tab, space, backspace, delete
    case esc, up, down, left, right
    case leftCtrl, rightCtrl, leftCmd, rightCmd, leftOpt, rightOpt, leftShift, rightShift, fn
    case leftClick, rightClick
    case cursorUp, cursorDown, cursorLeft, cursorRight   // nudge the mouse cursor（方向环默认动作）
    case pageUp, pageDown
    // 第 2 类 · F 键
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    // 第 3 类 · 组合键（learnedShortcut = 自定义组合，兜底）
    case cmdC, cmdV, cmdX, cmdZ, cmdShiftZ, cmdA, cmdS, cmdW, cmdF, ctrlC, shiftTab
    case cmdF1, cmdF2, cmdF3, cmdF4, cmdF5, cmdF6, cmdF7, cmdF8, cmdF9, cmdF10, cmdF11, cmdF12
    case learnedShortcut
    // 特殊功能
    case customText, openApp, none

    public enum Category { case functionKey, fKey, combo, special }

    public var category: Category {
        switch self {
        case .enter, .tab, .space, .backspace, .delete, .esc, .up, .down, .left, .right,
             .leftCtrl, .rightCtrl, .leftCmd, .rightCmd, .leftOpt, .rightOpt, .leftShift, .rightShift, .fn,
             .leftClick, .rightClick, .cursorUp, .cursorDown, .cursorLeft, .cursorRight,
             .pageUp, .pageDown:
            return .functionKey
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            return .fKey
        case .cmdC, .cmdV, .cmdX, .cmdZ, .cmdShiftZ, .cmdA, .cmdS, .cmdW, .cmdF, .ctrlC, .shiftTab, .learnedShortcut,
             .cmdF1, .cmdF2, .cmdF3, .cmdF4, .cmdF5, .cmdF6, .cmdF7, .cmdF8, .cmdF9, .cmdF10, .cmdF11, .cmdF12:
            return .combo
        case .customText, .openApp, .none:
            return .special
        }
    }


    /// Parse a persisted rawValue, migrating the pre-reorg strings (buttons, swipes, double-clicks).
    /// Removed actions (slash commands, Open Remote Panel) map to nil so they simply drop out.
    public static func parse(_ raw: String) -> RemoteAction? {
        RemoteAction(rawValue: raw) ?? legacyMap[raw]
    }

    private static let legacyMap: [String: RemoteAction] = [
        "Enter: Submit prompt": .enter,
        "Tab: Autocomplete / Accept suggestion": .tab,
        "Up: Navigate Up": .up,
        "Down: Navigate Down": .down,
        "Left: Navigate Left": .left,
        "Right: Navigate Right": .right,
        "Esc: Navigate Back": .esc,
        "Control + C: Cancel Prompt": .ctrlC,
        "Mode Switching (Shift + Tab)": .shiftTab,
        "Space: Claude Voice Dictation": .space,
        "Fn: WeChat / 3rd-party Voice Input": .fn,
        "Left Control": .leftCtrl,
        "Right Control": .rightCtrl,
        "Left Command": .leftCmd,
        "Right Command: 3rd-party Voice Dictation": .rightCmd,
        "Left Shift": .leftShift,
        "Right Shift": .rightShift,
        "Right Option: 3rd-party Voice Dictation": .rightOpt,
        "Learned Keyboard Shortcut": .learnedShortcut,
        "Custom Text or Command": .customText,
        "Mouse Click": .leftClick,
        "None": .none,
    ]
}

/// An input a mapping can be bound to. `storageKey` indexes the side tables that hold the
/// data for `learnedShortcut` / `customText` / `openApp`; the string form is what the HID
/// path already passes around, so both binding kinds share one namespace.
public enum MappingTarget: Hashable {
    case button(String)
    case doubleClick(String)

    public var storageKey: String {
        switch self {
        case .button(let key):      return key
        case .doubleClick(let key): return "double:\(key)"
        }
    }
}
