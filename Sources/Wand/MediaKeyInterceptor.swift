//
//  MediaKeyInterceptor.swift
//  Wand
//
//  Intercepts system media key events at HID level to reliably prevent default handling.
//  Re-enables tap when disabled by timeout/sleep and on wake.
//  Which events are the remote's is decided in WandCore (InputMediaKeyArbiter, BUG-01): this
//  file only parses events, holds the ones it is told to hold, and re-injects them on request.
//

import Cocoa
import CoreGraphics
import WandCore

class MediaKeyInterceptor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var wakeObserver: NSObjectProtocol?
    
    /// Decide what to do with one media-key edge (key, isDown, isRepeat, when it happened —
    /// nil if its timestamp is unusable). `.hold` keeps a copy of the event until
    /// `resolveHeld(ticket:reinject:)` is called.
    var onMediaKey: ((MediaKeyType, Bool, Bool, TimeInterval?) -> InputMediaKeyArbiter.Verdict)?

    /// Copies of events withheld from the system while their source is undecided, by ticket.
    private var heldEvents: [Int: CGEvent] = [:]
    /// CX-01 option B: field samples (trace level only, first 3 per button and source).
    private var fieldSurvey = MediaKeyFieldSurvey()
    /// Fields of held events still waiting for their source, by ticket.
    private var heldFields: [Int: (button: String, fields: [(Int, Int64)])] = [:]

    /// Marks events Wand re-injects (in eventSourceUserData) so this tap lets them through.
    static let reinjectedEventTag: Int64 = 0x57414E44   // "WAND"

    enum MediaKeyType {
        case playPause, next, previous, volumeUp, volumeDown, mute
    }
    
    /// Whether the tap exists and is enabled (BUG-10: reported, not assumed).
    var isRunning: Bool {
        guard let tap = eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Make sure the tap runs; returns whether it does. Idempotent: a running tap is left
    /// alone, a disabled one is re-enabled, and one that stays disabled (a dead port after a
    /// permission was revoked and granted again) is destroyed and created anew (CX-05). The
    /// permission monitor calls this every few seconds while the tap is down, and "Try Again".
    @discardableResult
    func start() -> Bool {
        installWakeObserverIfNeeded()
        let repair = EventTapRepair.run(TapPort(self))
        if repair != .alreadyRunning { rmDebug("🎹 media-key event tap: \(repair)") }
        return repair.isRunning
    }

    /// `EventTapRepair`'s view of this interceptor's tap.
    private final class TapPort: EventTapPort {
        private unowned let owner: MediaKeyInterceptor
        init(_ owner: MediaKeyInterceptor) { self.owner = owner }
        var exists: Bool { owner.eventTap != nil }
        var isEnabled: Bool { owner.isRunning }
        func enable() { owner.reenableTap() }
        func destroy() { owner.destroyTap() }
        func create() -> Bool { owner.createTap() }
    }

    private func createTap() -> Bool {
        let eventMask: CGEventMask = 1 << 14 // NX_SYSDEFINED

        // HID-level tap intercepts media keys before the system handles them (more reliable than session tap).
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                // Pass-through returns the caller's event without an extra retain (NEW-16).
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let interceptor = Unmanaged<MediaKeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return interceptor.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            rmDebug("⚠️ media-key event tap could not be created (AX=\(AXIsProcessTrusted()), listen=\(CGPreflightListenEventAccess()))")
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        rmDebug("🎹 media-key event tap created (enabled=\(CGEvent.tapIsEnabled(tap: tap)))")
        return true
    }

    /// Unregister the run-loop source and invalidate the port, so a new tap can replace it.
    private func destroyTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func installWakeObserverIfNeeded() {
        guard wakeObserver == nil else { return }
        // Re-enable tap after sleep/wake (system often disables taps during sleep).
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reenableTap()
        }
    }

    func stop() {
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        destroyTap()
        // Nothing may stay withheld once the tap is gone (quit path): hand everything back.
        let tickets = heldEvents.keys.sorted()
        tickets.forEach { resolveHeld(ticket: $0, reinject: true) }
    }

    /// Settle a held event: drop it (it was the remote's) or post it back to the system,
    /// tagged so this tap does not intercept it a second time.
    func resolveHeld(ticket: Int, reinject: Bool) {
        if let sample = heldFields.removeValue(forKey: ticket) {
            surveyFields(sample.fields, button: sample.button, source: reinject ? .system : .remote)
        }
        guard let event = heldEvents.removeValue(forKey: ticket) else { return }
        guard reinject else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.reinjectedEventTag)
        event.post(tap: .cghidEventTap)
    }
    
    /// Re-enable the event tap after it was disabled by timeout or sleep.
    func reenableTap() {
        guard let tap = eventTap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    
    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable tap when system disables it (timeout or user input); then consume the event.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenableTap()
            return nil
        }
        
        // NX_SYSDEFINED = 14
        guard type.rawValue == 14 else {
            return Unmanaged.passUnretained(event)
        }

        // Our own re-injected events: already decided, let them through.
        if event.getIntegerValueField(.eventSourceUserData) == Self.reinjectedEventTag {
            return Unmanaged.passUnretained(event)
        }

        // Get NSEvent to parse the media key
        guard let nsEvent = NSEvent(cgEvent: event) else {
            return Unmanaged.passUnretained(event)
        }

        // Check subtype 8 = media key event
        guard nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        // Parse the key code from data1
        let keyCode = Int32((nsEvent.data1 & 0xFFFF0000) >> 16)
        let keyFlags = nsEvent.data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isRepeat = (keyFlags & 0x1) != 0
        // 0x0A = key down (also carried by auto-repeats), 0x0B = key up.
        guard keyState == 0x0A || keyState == 0x0B else {
            return Unmanaged.passUnretained(event)
        }
        let isKeyDown = keyState == 0x0A

        // Identify the media key
        var mediaKey: MediaKeyType?
        switch keyCode {
        case NX_KEYTYPE_PLAY:
            mediaKey = .playPause
        case NX_KEYTYPE_NEXT, NX_KEYTYPE_FAST:
            mediaKey = .next
        case NX_KEYTYPE_PREVIOUS, NX_KEYTYPE_REWIND:
            mediaKey = .previous
        case NX_KEYTYPE_SOUND_UP:
            mediaKey = .volumeUp
        case NX_KEYTYPE_SOUND_DOWN:
            mediaKey = .volumeDown
        case NX_KEYTYPE_MUTE:
            mediaKey = .mute
        default:
            break
        }
        guard let key = mediaKey, let handler = onMediaKey else {
            return Unmanaged.passUnretained(event)
        }

        // Copy first: once we return nil the original belongs to the system again.
        let copy = event.copy()
        let verdict = handler(key, isKeyDown, isRepeat, EventClock.time(ofTicks: event.timestamp))
        // BUG-01 probe: event-source fields of keyboard vs remote media keys, in case one of them
        // identifies the device better than timing does.
        rmProbe(String(format: "BUG-01 tap %@ %@%@ stateID=%lld pid=%lld flags=0x%llX → %@",
                       "\(key)", isKeyDown ? "down" : "up", isRepeat ? " repeat" : "",
                       event.getIntegerValueField(.eventSourceStateID),
                       event.getIntegerValueField(.eventSourceUnixProcessID),
                       event.flags.rawValue, "\(verdict)"))
        if WandLog.isEnabled(.trace) {
            let button = "\(key)"
            switch verdict {
            case .pass where fieldSurvey.wants(button: button, source: .system):
                surveyFields(Self.integerFields(of: event), button: button, source: .system)
            case .consume where fieldSurvey.wants(button: button, source: .remote):
                surveyFields(Self.integerFields(of: event), button: button, source: .remote)
            case .hold(let ticket) where fieldSurvey.wantsAny(button: button):
                heldFields[ticket] = (button, Self.integerFields(of: event))
            default:
                break
            }
        }
        switch verdict {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .hold(let ticket):
            // Without a copy there is nothing to re-inject later: let the original through now
            // (the later resolution finds no ticket and does nothing).
            guard let copy = copy else { return Unmanaged.passUnretained(event) }
            heldEvents[ticket] = copy
            return nil
        }
    }

    private func surveyFields(_ fields: [(Int, Int64)], button: String, source: MediaKeyFieldSurvey.Source) {
        if let line = fieldSurvey.record(button: button, source: source, fields: fields) {
            rmTrace("🔬 probe \(line)")
        }
    }

    private static func integerFields(of event: CGEvent) -> [(Int, Int64)] {
        MediaKeyFieldSurvey.fieldRange.compactMap { raw in
            CGEventField(rawValue: UInt32(raw)).map { (raw, event.getIntegerValueField($0)) }
        }
    }

    deinit {
        stop()
    }
}
