import Foundation

/// CoreAudio output device identifier (`AudioObjectID`), kept as a plain integer so WandCore
/// stays free of CoreAudio.
public typealias VolumeDeviceID = UInt32

/// Which remote volume key is involved.
public enum VolumeDirection: Equatable, CaseIterable {
    case up, down
}

/// The only side effect the state machine asks for: set `device`'s volume scalar to `volume`.
public struct VolumeCommand: Equatable {
    public let device: VolumeDeviceID
    public let volume: Float

    public init(device: VolumeDeviceID, volume: Float) {
        self.device = device
        self.volume = volume
    }
}

/// Decision logic for undoing the Siri Remote's AVRCP absolute-volume changes.
///
/// The remote's volume keys reach the Mac twice: as HID (which Wand maps to an action) and as
/// Bluetooth AVRCP absolute volume, which coreaudiod applies below any event tap. The only
/// countermeasure is to watch the output volume and write the previous value back.
///
/// Model (all times from the injected `MonotonicClock`; no timers — expiries are evaluated
/// lazily at the next input, which is equivalent because nothing observable happens between):
/// - `baseline`: the last volume believed to be the user's own, per current output device.
/// - `pending`: an observed change that stays provisional for `settleDelay`, because AVRCP can
///   beat the HID press to the main thread. A press in that interval claims it and reverts.
/// - Per-direction guard: armed by a press; while the key is held (capped at `maxHold`) and for
///   `guardTail` after release, changes in that key's direction are reverted immediately.
///
/// Rule for telling AVRCP apart from the user's own keyboard / menu-bar changes during a guard
/// (NEW-10): only changes in the direction of a guarded key are reverted; an opposite-direction
/// change is the user's and is kept. Limitation: a same-direction change by the user while the
/// remote key is held or within `guardTail` after release is indistinguishable and is reverted.
/// A press with unknown direction (`nil`) guards both directions — the pre-NEW-10 behavior.
///
/// Not thread-safe: drive it from one queue (the app uses the main queue).
public final class VolumeRevertStateMachine {
    public struct Configuration: Equatable {
        /// Guard kept after a key is released (or after a press that has no release signal).
        public var guardTail: TimeInterval
        /// How long an unclaimed change stays provisional before it becomes the baseline.
        public var settleDelay: TimeInterval
        /// Safety cap for a held key whose release never arrives (e.g. remote disconnected).
        public var maxHold: TimeInterval
        /// Volume scalars closer than this are the same value (our own write echoing back).
        public var epsilon: Float

        public init(guardTail: TimeInterval = 0.5,
                    settleDelay: TimeInterval = 0.15,
                    maxHold: TimeInterval = 5.0,
                    epsilon: Float = 0.001) {
            self.guardTail = guardTail
            self.settleDelay = settleDelay
            self.maxHold = maxHold
            self.epsilon = epsilon
        }
    }

    private struct Pending {
        let volume: Float
        let observedAt: TimeInterval
    }

    private struct Arm {
        var heldSince: TimeInterval?
        var guardUntil: TimeInterval = -.infinity

        mutating func extendGuard(to time: TimeInterval) {
            guardUntil = max(guardUntil, time)
        }
    }

    public let configuration: Configuration
    private let clock: MonotonicClock

    public private(set) var device: VolumeDeviceID?
    private var settled: Float?
    private var pending: Pending?
    private var muted = false
    private var upArm = Arm()
    private var downArm = Arm()

    public init(clock: MonotonicClock, configuration: Configuration = Configuration()) {
        self.clock = clock
        self.configuration = configuration
    }

    /// The volume the guard restores to (the settled, user-owned value); `nil` when unknown.
    public var baseline: Float? {
        expire()
        return settled
    }

    /// The provisional (not yet settled) volume, if any.
    public var pendingVolume: Float? {
        expire()
        return pending?.volume
    }

    /// Whether a change in `direction` would be reverted right now.
    public func isGuarding(_ direction: VolumeDirection) -> Bool {
        expire()
        return guards(direction)
    }

    /// Reports the current default output device and its volume (`nil` when unreadable).
    /// A different device discards all device-specific state (NEW-08: the old device's baseline
    /// and pending value must never be applied to the new one); for the same device this only
    /// fills in an unknown baseline. Key arms survive a device switch — the key is still held.
    public func observeOutputDevice(_ newDevice: VolumeDeviceID?, volume: Float?) {
        expire()
        if newDevice != device {
            device = newDevice
            settled = newDevice == nil ? nil : volume
            pending = nil
            muted = false
        } else if settled == nil, newDevice != nil {
            settled = volume
        }
    }

    /// A remote volume key went down. `direction == nil` guards both directions.
    /// `holdUntilRelease == true` keeps the guard open until `buttonReleased` (capped at
    /// `maxHold`); `false` opens only `guardTail` from now (for callers without a release signal).
    /// Returns a revert when a provisional change in the key's direction is waiting to be claimed.
    public func buttonPressed(_ direction: VolumeDirection?, holdUntilRelease: Bool) -> VolumeCommand? {
        expire()
        let now = clock.now
        let tailEnd = now + configuration.guardTail
        for d in Self.directions(direction) {
            updateArm(d) { arm in
                if holdUntilRelease { arm.heldSince = now }
                arm.extendGuard(to: tailEnd)
            }
        }

        guard let device = device, let baseline = settled, let p = pending, !muted else { return nil }
        let pendingDirection: VolumeDirection = p.volume > baseline ? .up : .down
        guard direction == nil || direction == pendingDirection else { return nil }
        pending = nil
        return VolumeCommand(device: device, volume: baseline)
    }

    /// A remote volume key went up. `direction == nil` releases both directions. A release with
    /// no matching held press is ignored.
    public func buttonReleased(_ direction: VolumeDirection?) {
        expire()
        let now = clock.now
        let tailEnd = now + configuration.guardTail
        for d in Self.directions(direction) {
            updateArm(d) { arm in
                guard arm.heldSince != nil else { return }
                arm.heldSince = nil
                arm.extendGuard(to: tailEnd)
            }
        }
    }

    /// Disarms every guard and drops the provisional value (e.g. remote disconnected).
    public func disarm() {
        upArm = Arm()
        downArm = Arm()
        pending = nil
    }

    /// FEAT-10: the volume-key mode changed. Drops every guard and the provisional change, and
    /// takes `volume` (the device's level now, `nil` when unreadable) as the user's own — the
    /// remote may have moved it on purpose in "adjust Mac volume", so it must not be reverted
    /// to an older baseline by the next mapped press.
    public func resetBaseline(volume: Float?) {
        disarm()
        if device != nil { settled = volume }
    }

    /// The volume of `changedDevice` is now `volume`. Returns the write to perform, if any.
    public func volumeChanged(device changedDevice: VolumeDeviceID, volume: Float, muted isMuted: Bool) -> VolumeCommand? {
        expire()
        // NEW-08: a late callback from a previously listened device, or any other device.
        guard let device = device, changedDevice == device else { return nil }
        muted = isMuted

        // Never write to a muted device (a volume write may unmute it on some drivers); take the
        // value as the user's. Unknown baseline: nothing to restore, so adopt the value.
        guard !isMuted, let baseline = settled else {
            settled = volume
            pending = nil
            return nil
        }

        // What the user last set: the provisional value if there is one, else the baseline.
        // Matching it is the echo of our own revert, or a duplicate callback.
        let reference = pending?.volume ?? baseline
        if same(volume, reference) { return nil }

        let direction: VolumeDirection = volume > reference ? .up : .down
        if guards(direction) {
            return VolumeCommand(device: device, volume: reference)
        }

        // NEW-09: back at the baseline — the provisional value is void, otherwise it would later
        // settle as a baseline the device no longer has.
        if same(volume, baseline) {
            pending = nil
            return nil
        }
        pending = Pending(volume: volume, observedAt: clock.now)
        return nil
    }

    // MARK: - Private

    private static func directions(_ direction: VolumeDirection?) -> [VolumeDirection] {
        direction.map { [$0] } ?? VolumeDirection.allCases
    }

    private func same(_ a: Float, _ b: Float) -> Bool {
        abs(a - b) < configuration.epsilon
    }

    private func guards(_ direction: VolumeDirection) -> Bool {
        let arm = direction == .up ? upArm : downArm
        return arm.heldSince != nil || clock.now < arm.guardUntil
    }

    private func updateArm(_ direction: VolumeDirection, _ body: (inout Arm) -> Void) {
        switch direction {
        case .up: body(&upArm)
        case .down: body(&downArm)
        }
    }

    /// Applies every expiry that is due: settles the provisional value, ends held keys whose
    /// release never came (their tail starts at the cap).
    private func expire() {
        let now = clock.now
        if let p = pending, now >= p.observedAt + configuration.settleDelay {
            settled = p.volume
            pending = nil
        }
        let maxHold = configuration.maxHold
        let guardTail = configuration.guardTail
        for d in VolumeDirection.allCases {
            updateArm(d) { arm in
                guard let since = arm.heldSince, now >= since + maxHold else { return }
                arm.heldSince = nil
                arm.extendGuard(to: since + maxHold + guardTail)
            }
        }
    }
}
