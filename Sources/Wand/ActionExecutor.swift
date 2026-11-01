//
//  ActionExecutor.swift
//  Wand
//
//  Executes mapped actions: synthetic keys, text, clicks, cursor nudges, opening apps
//

import AppKit
import Carbon.HIToolbox
import WandCore

/// Runs mapped actions (ARCH-05 / ARCH-01 execution part). `ActionPlanner` (WandCore) expands
/// an action into events; this class posts them as CGEvents on one serial queue, so the main
/// thread never sleeps between a key's down and up, each action's events stay together and in
/// order, and consecutive actions arrive in the order they were requested. Opening an app is a
/// step of the same order (`ActionStepQueue`, CX-08): it runs on the main thread once earlier
/// events are posted, and later events wait until the app is open and frontmost (or a timeout).
///
/// Called on the main thread (the keyboard-layout lookup uses TIS, which is main-thread only).
final class ActionExecutor {
    /// Data a data-backed action needs, read from the mapping store by the caller.
    struct Context {
        var shortcut: ActionShortcut?
        var text: (String, ActionTextSuffix)?
        var newline: TextNewlineMode = .return
        var appBundleID: String?
        var dpadStep: CGFloat
    }

    /// Every synthetic event Wand posts is posted on this queue.
    private let queue = DispatchQueue(label: "com.wand.actions", qos: .userInteractive)
    /// The order every action step takes effect in (events on `queue`, app opening on main).
    private let steps: ActionStepQueue
    private let keyboardLayout = KeyboardLayoutResolver()
    /// Clicks and cursor nudges go through the cursor controller (click count, cursor cache).
    weak var cursorController: CursorController?
    /// FEAT-01: what each held press holds down (main thread).
    private let ledger = HoldLedger()
    /// FEAT-01: repeats of held direction / paging actions (main thread).
    private let repeater = HoldRepeater(scheduler: InputMainQueueScheduler())

    init() {
        let queue = self.queue
        steps = ActionStepQueue(
            runWorker: { queue.async(execute: $0) },
            runMain: { DispatchQueue.main.async(execute: $0) },
            scheduleOnMain: { delay, action in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action) })
        steps.onTimeout = { rmDebug("⚠️ action step \($0) did not finish in time; continuing") }
    }

    func execute(_ action: RemoteAction, context: Context) {
        let command = ActionPlanner.command(for: action, resolver: keyboardLayout.resolver,
                                            shortcut: context.shortcut, text: context.text, newline: context.newline)
        switch command {
        case .none:
            break
        case .events(let events):
            post(events)
        case let .text(events, dropped):
            if dropped > 0 {
                rmDebug("✂️ custom text longer than \(ActionTextChunker.maxCharacters) characters: \(dropped) dropped")
            }
            post(events)
        case .click(let button):
            cursorController?.performClick(button)
        case let .moveCursor(dx, dy):
            cursorController?.moveCursor(deltaX: CGFloat(dx) * context.dpadStep, deltaY: CGFloat(dy) * context.dpadStep)
        case .openApp:
            openApp(context.appBundleID)
        }
    }

    // MARK: Hold (FEAT-01)

    /// A hold binding went down: repeating actions fire now, after the system key-repeat delay
    /// and then at its rate; others press their keys through the ledger; actions that cannot be
    /// held tap once.
    func beginHold(_ action: RemoteAction, context: Context, holder: InputHoldID) {
        switch ActionHold.capability(action) {
        case .repeating:
            repeater.begin(holder, initialDelay: NSEvent.keyRepeatDelay, interval: NSEvent.keyRepeatInterval) { [weak self] in
                self?.execute(action, context: context)
            }
        case .hold:
            let command = ActionPlanner.command(for: action, resolver: keyboardLayout.resolver,
                                                shortcut: context.shortcut, text: context.text, newline: context.newline)
            guard let keys = ActionHold.keys(for: command) else {
                execute(action, context: context)
                return
            }
            postHoldEvents(ledger.press(holder, keys: keys))
        case .none:
            execute(action, context: context)
        }
    }

    /// The press ended: stop its repeat and release what it pressed (not the current mapping).
    func endHold(_ holder: InputHoldID) {
        repeater.end(holder)
        postHoldEvents(ledger.release(holder))
    }

    /// Sleep, quit, a permission change: release everything held, stop every repeat.
    func releaseAllHolds() {
        repeater.endAll()
        postHoldEvents(ledger.releaseAll())
    }

    /// A held left button goes through the cursor controller like the select key (click count,
    /// drags while the trackpad moves); keys and the right button are posted as they are.
    private func postHoldEvents(_ events: [ActionEvent]) {
        var keys: [ActionEvent] = []
        for event in events {
            guard case let .mouse(.left, down, _) = event, let cursor = cursorController else {
                keys.append(event)
                continue
            }
            post(keys)
            keys.removeAll()
            cursor.isDragging = down
            if down { cursor.mouseDown() } else { cursor.mouseUp() }
        }
        post(keys)
    }

    /// Post `events` as one unit after everything queued before. Mouse events go to `position`
    /// (Quartz coordinates), or to the current cursor location when nil.
    func post(_ events: [ActionEvent], at position: CGPoint? = nil) {
        guard !events.isEmpty else { return }
        steps.submit(.work { Self.postNow(events, at: position) })
    }

    /// Post events built by the caller (cursor moves, scrolls) on the event queue. They do not
    /// wait for an app that is still opening — the cursor must not freeze during a launch —
    /// and they target nothing, so the order relative to an app switch does not matter.
    func post(prepared events: [CGEvent]) {
        queue.async { events.forEach { $0.post(tap: .cghidEventTap) } }
    }

    /// Main thread: wait until everything submitted so far has taken effect (quit: release a
    /// drag first). Runs the main run loop meanwhile, so a pending app-opening step can finish;
    /// gives up after `timeout`.
    func drain(timeout: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(timeout)
        while !steps.isIdle && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private static func postNow(_ events: [ActionEvent], at position: CGPoint?) {
        let source = CGEventSource(stateID: .hidSystemState)
        for event in events {
            switch event {
            case let .key(code, down, modifiers):
                let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
                e?.flags = CGEventFlags(rawValue: modifiers.rawValue)
                e?.post(tap: .cghidEventTap)
            case let .flagsChanged(code, modifiers):
                guard let e = CGEvent(source: source) else { continue }
                e.type = .flagsChanged
                e.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
                e.flags = CGEventFlags(rawValue: modifiers.rawValue)
                e.post(tap: .cghidEventTap)
            case let .text(utf16, down):
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                utf16.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    e?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                }
                e?.post(tap: .cghidEventTap)
            case let .mouse(button, down, clickCount):
                let location = position ?? CGEvent(source: nil)?.location ?? .zero
                let type: CGEventType
                switch (button, down) {
                case (.left, true): type = .leftMouseDown
                case (.left, false): type = .leftMouseUp
                case (.right, true): type = .rightMouseDown
                case (.right, false): type = .rightMouseUp
                }
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location,
                                mouseButton: button == .left ? .left : .right)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
                e?.post(tap: .cghidEventTap)
            case .pause(let seconds):
                usleep(useconds_t(seconds * 1_000_000))
            }
        }
    }

    /// Launch the app bound to this input, or bring it to the front if it's already running —
    /// as a step of the action order: the next step starts once the app is frontmost (checked,
    /// not assumed), or after the step timeout.
    private func openApp(_ bundleID: String?) {
        guard let bundleID = bundleID else { return }
        steps.submit(.main(label: "open \(bundleID)") { done in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                rmDebug("⚠️ Open App: nothing installed for bundle id \(bundleID)")
                done()
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                DispatchQueue.main.async {
                    if let error = error {
                        rmDebug("⚠️ Open App failed for \(bundleID): \(error.localizedDescription)")
                        done()
                        return
                    }
                    Self.waitUntilFrontmost(bundleID, attempts: 20, then: done)
                }
            }
        })
    }

    /// Poll (main thread, every 50 ms) until `bundleID` is the frontmost app; `then` either way.
    private static func waitUntilFrontmost(_ bundleID: String, attempts: Int, then done: @escaping () -> Void) {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID {
            done()
        } else if attempts <= 0 {
            rmDebug("⚠️ Open App: \(bundleID) opened but is not frontmost; continuing")
            done()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                waitUntilFrontmost(bundleID, attempts: attempts - 1, then: done)
            }
        }
    }
}

/// Character → key code for preset shortcuts (BUG-03), from the current keyboard layout's
/// 'uchr' data via `UCKeyTranslate`. Cached; rebuilt when the selected input source changes.
/// Main thread only (TIS).
final class KeyboardLayoutResolver {
    private var cached: ActionKeyResolver?
    private var observer: NSObjectProtocol?

    init() {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.cached = nil
        }
    }

    deinit {
        if let observer = observer { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    var resolver: ActionKeyResolver {
        if let cached = cached { return cached }
        let built = Self.build()
        cached = built
        return built
    }

    /// The current keyboard layout, then the ASCII-capable one. When an input method (Pinyin,
    /// Kana, …) is the selected source, the ASCII-capable layout goes first: it is what the
    /// input method's shortcuts follow.
    private static func build() -> ActionKeyResolver {
        let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        let selected = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let inputMethodActive = selected.flatMap { stringProperty($0, kTISPropertyInputSourceType) }
            .map { $0 != (kTISTypeKeyboardLayout as String) } ?? false
        let ordered = inputMethodActive ? [ascii, current] : [current, ascii]

        var layouts: [ActionKeyLayout] = []
        var ids: [String] = []
        for source in ordered.compactMap({ $0 }) {
            let id = stringProperty(source, kTISPropertyInputSourceID) ?? "?"
            guard !ids.contains(id), let layout = layout(of: source) else { continue }
            layouts.append(layout)
            ids.append(id)
        }
        rmDebug("⌨️ shortcut layouts: \(ids.isEmpty ? "none (ANSI fallback)" : ids.joined(separator: " > "))"
                + (inputMethodActive ? " (input method active)" : ""))
        return ActionKeyResolver(layouts: layouts)
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func layout(of source: TISInputSource) -> ActionKeyLayout? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let keyboardType = UInt32(LMGetKbdType())
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { uchr in
            ActionKeyLayout { code, state in
                var deadKeyState: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let modifiers: UInt32 = state == .command ? UInt32(cmdKey >> 8) & 0xFF : 0
                let status = UCKeyTranslate(uchr, code, UInt16(kUCKeyActionDown), modifiers, keyboardType,
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                            chars.count, &length, &chars)
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: chars, count: length)
            }
        }
    }
}
