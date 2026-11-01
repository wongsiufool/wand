import XCTest
import WandCore

/// Simulated CoreAudio side: per-device volume / mute, the default output device, and a log of
/// every write the guard asked for.
private final class FakeAudioSystem {
    var volumes: [VolumeDeviceID: Float] = [:]
    var muted: [VolumeDeviceID: Bool] = [:]
    var defaultDevice: VolumeDeviceID?
    /// When false, reading a device volume fails (CoreAudio returned an error).
    var readable = true
    private(set) var writes: [VolumeCommand] = []

    func read(_ device: VolumeDeviceID?) -> Float? {
        guard readable, let device = device else { return nil }
        return volumes[device]
    }

    func apply(_ command: VolumeCommand) {
        writes.append(command)
        volumes[command.device] = command.volume
    }
}

/// Drives the state machine the way the app adapter does (VolumeRevertGuard): it re-reports
/// the default device on every press and on default-device changes, delivers a listener
/// callback for every volume change (reading the device's volume at callback time), applies the
/// returned write and delivers the echo callback that write produces.
private final class Harness {
    let clock = ManualClock(now: 1000)
    let audio = FakeAudioSystem()
    let machine: VolumeRevertStateMachine

    static let deviceA: VolumeDeviceID = 41
    static let deviceB: VolumeDeviceID = 73
    static let step: Float = 0.0625  // one macOS volume step (1/16)

    init(volume: Float = 0.5, device: VolumeDeviceID = Harness.deviceA) {
        machine = VolumeRevertStateMachine(clock: clock)
        audio.volumes[device] = volume
        audio.defaultDevice = device
        machine.observeOutputDevice(device, volume: audio.read(device))  // prewarm
    }

    var volume: Float { audio.volumes[audio.defaultDevice!]! }
    func volume(of device: VolumeDeviceID) -> Float { audio.volumes[device]! }
    var writes: [VolumeCommand] { audio.writes }

    func wait(ms: Double) { clock.advance(by: ms / 1000) }

    // MARK: Remote HID

    func press(_ direction: VolumeDirection?, hold: Bool = true) {
        machine.observeOutputDevice(audio.defaultDevice, volume: audio.read(audio.defaultDevice))
        if let command = machine.buttonPressed(direction, holdUntilRelease: hold) { write(command) }
    }

    func release(_ direction: VolumeDirection?) {
        machine.buttonReleased(direction)
    }

    // MARK: Volume changes from outside Wand (AVRCP, keyboard keys, menu-bar slider)

    /// Sets the default device's volume to `value` and fires its listener.
    func systemSets(_ value: Float) {
        let device = audio.defaultDevice!
        audio.volumes[device] = value
        callback(from: device)
    }

    /// AVRCP / keyboard step relative to the current volume.
    func systemSteps(_ direction: VolumeDirection, count: Int = 1) {
        let delta = Float(count) * Harness.step * (direction == .up ? 1 : -1)
        systemSets(max(0, min(1, volume + delta)))
    }

    func setMuted(_ isMuted: Bool) {
        audio.muted[audio.defaultDevice!] = isMuted
    }

    // MARK: Devices

    func switchDefaultDevice(to device: VolumeDeviceID, volume: Float) {
        audio.volumes[device] = volume
        audio.defaultDevice = device
        machine.observeOutputDevice(device, volume: audio.read(device))
    }

    /// A listener callback from `device`, e.g. one already queued on main when it stopped being
    /// the default output.
    func callback(from device: VolumeDeviceID) {
        guard let value = audio.read(device) else { return }
        let command = machine.volumeChanged(device: device, volume: value,
                                            muted: audio.muted[device] ?? false)
        if let command = command { write(command) }
    }

    private var echoDepth = 0
    private func write(_ command: VolumeCommand) {
        audio.apply(command)
        // Our own write fires the listener too; it must be a no-op (bounded to catch ping-pong).
        echoDepth += 1
        defer { echoDepth -= 1 }
        precondition(echoDepth < 8, "guard is fighting its own writes")
        callback(from: command.device)
    }
}

final class VolumeRevertStateMachineTests: XCTestCase {
    private let a = Harness.deviceA
    private let b = Harness.deviceB

    // MARK: - Basic behavior (kept from the old guard)

    func testAVRCPChangeDuringPressIsReverted() {
        let h = Harness()
        h.press(.up)
        h.wait(ms: 30)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5)
        XCTAssertEqual(h.writes, [VolumeCommand(device: a, volume: 0.5)], "echo of the revert must be a no-op")
    }

    func testAVRCPArrivingBeforeHIDIsClaimedByThePress() {
        let h = Harness()
        h.systemSteps(.up)          // AVRCP beats HID to the main thread
        h.wait(ms: 60)
        h.press(.up)
        XCTAssertEqual(h.volume, 0.5)
        XCTAssertNil(h.machine.pendingVolume)
    }

    func testChangeWithoutAPressSettlesAsNewBaseline() {
        let h = Harness()
        h.systemSteps(.up)          // keyboard
        h.wait(ms: 200)
        XCTAssertEqual(h.machine.baseline, 0.5625)
        h.press(.up)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5625)
        XCTAssertTrue(h.writes.allSatisfy { $0.volume == 0.5625 })
    }

    // MARK: - NEW-09: returning to the baseline must void the pending value

    func testNEW09ReturnToBaselineCancelsPendingValue() {
        let h = Harness()
        h.systemSets(0.6)           // e.g. slider nudged up …
        h.wait(ms: 50)
        h.systemSets(0.5)           // … and straight back within settleDelay
        h.wait(ms: 300)
        XCTAssertEqual(h.machine.baseline, 0.5, "baseline drifted to a value the device no longer has")

        h.press(.up)
        h.wait(ms: 20)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5, "revert must restore the real pre-press volume")
    }

    // MARK: - NEW-10: the guard follows a long press …

    func testNEW10GuardStaysArmedWhileKeyIsHeld() {
        let h = Harness()
        h.press(.up)
        for _ in 0..<8 {            // 1.6s of AVRCP auto-repeat while held
            h.wait(ms: 200)
            h.systemSteps(.up)
        }
        h.release(.up)
        h.wait(ms: 300)
        h.systemSteps(.up)          // straggler after release, still inside the tail
        h.wait(ms: 500)
        XCTAssertEqual(h.volume, 0.5)
        XCTAssertEqual(h.machine.baseline, 0.5)
        XCTAssertFalse(h.machine.isGuarding(.up))
    }

    func testGuardEndsGuardTailAfterRelease() {
        let h = Harness()
        h.press(.up)
        h.wait(ms: 1500)
        h.release(.up)
        h.wait(ms: 501)
        h.systemSteps(.up)          // a later keyboard change passes through
        XCTAssertEqual(h.volume, 0.5625)
        XCTAssertTrue(h.writes.isEmpty)
    }

    func testHeldGuardExpiresAtMaxHoldWhenReleaseIsLost() {
        let h = Harness()
        let config = h.machine.configuration
        h.press(.up)                // release never arrives (remote went away)
        h.wait(ms: (config.maxHold + config.guardTail) * 1000 - 10)
        XCTAssertTrue(h.machine.isGuarding(.up))
        h.wait(ms: 20)
        XCTAssertFalse(h.machine.isGuarding(.up))
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5625)
    }

    // MARK: - … and keeps the user's own opposite-direction changes

    func testNEW10OppositeDirectionChangeDuringGuardIsKept() {
        let h = Harness()
        h.press(.up)
        h.wait(ms: 100)
        h.systemSteps(.down)        // user turns it down on the keyboard while holding remote +
        XCTAssertEqual(h.volume, 0.4375)
        h.wait(ms: 100)
        h.systemSteps(.up)          // AVRCP from the held key: back to the user's value, not 0.5
        XCTAssertEqual(h.volume, 0.4375)
        h.release(.up)
        h.wait(ms: 600)
        XCTAssertEqual(h.machine.baseline, 0.4375)
    }

    func testPressDoesNotClaimOppositePendingChange() {
        let h = Harness()
        h.systemSteps(.down)        // keyboard down
        h.wait(ms: 50)
        h.press(.up)                // remote + right after: not the cause of the down change
        XCTAssertEqual(h.volume, 0.4375)
        XCTAssertTrue(h.writes.isEmpty)
    }

    func testSameDirectionUserChangeDuringGuardIsRevertedKnownLimitation() {
        // Documented limitation: indistinguishable from AVRCP, so it is undone.
        let h = Harness()
        h.press(.up)
        h.wait(ms: 100)
        h.systemSteps(.up)          // keyboard +
        XCTAssertEqual(h.volume, 0.5)
    }

    func testPressWithoutDirectionGuardsBothDirectionsForGuardTail() {
        // `armFromRemoteButton()` compatibility path: no direction, no release signal.
        let h = Harness()
        h.press(nil, hold: false)
        h.wait(ms: 100)
        h.systemSteps(.down)
        XCTAssertEqual(h.volume, 0.5)
        h.wait(ms: 450)
        h.systemSteps(.down)
        XCTAssertEqual(h.volume, 0.4375)
    }

    func testReleasingOneKeyKeepsTheOtherHeld() {
        let h = Harness()
        h.press(.up)
        h.press(.down)
        h.release(.up)
        h.wait(ms: 800)
        XCTAssertFalse(h.machine.isGuarding(.up))
        XCTAssertTrue(h.machine.isGuarding(.down))
        h.release(.down)
        h.release(.down)            // duplicate release (mirrored interface) is harmless
        h.wait(ms: 501)
        XCTAssertFalse(h.machine.isGuarding(.down))
    }

    // MARK: - Rapid presses

    func testRapidPressesNeverDriftTheBaseline() {
        let h = Harness()
        for i in 0..<6 {
            if i.isMultiple(of: 2) {
                h.systemSteps(.up)  // AVRCP first
                h.wait(ms: 40)
                h.press(.up)
            } else {
                h.press(.up)        // HID first
                h.wait(ms: 40)
                h.systemSteps(.up)
            }
            h.wait(ms: 60)
            h.release(.up)
            h.wait(ms: 120)
        }
        h.wait(ms: 600)
        XCTAssertEqual(h.volume, 0.5)
        XCTAssertEqual(h.machine.baseline, 0.5)
        XCTAssertTrue(h.writes.allSatisfy { $0 == VolumeCommand(device: a, volume: 0.5) })
    }

    // MARK: - NEW-08: follow the default output device

    func testNEW08GuardFollowsDefaultOutputDevice() {
        let h = Harness()
        h.switchDefaultDevice(to: b, volume: 0.3)
        h.press(.up)
        h.wait(ms: 30)
        h.systemSteps(.up)          // AVRCP now lands on B
        XCTAssertEqual(h.volume(of: b), 0.3, accuracy: 0.0001)
        XCTAssertEqual(h.volume(of: a), 0.5)
    }

    func testNEW08LateCallbackFromOldDeviceIsIgnored() {
        let h = Harness()
        h.press(.up)                // guard open, baseline 0.5 for A
        h.wait(ms: 50)
        h.switchDefaultDevice(to: b, volume: 0.8)
        h.callback(from: a)         // queued before the switch, delivered after
        XCTAssertEqual(h.volume(of: b), 0.8)
        XCTAssertTrue(h.writes.isEmpty, "old device's callback must not write anything")
    }

    func testNEW08PendingValueDoesNotCarryOverToNewDevice() {
        let h = Harness()
        h.systemSteps(.up)          // provisional on A
        h.wait(ms: 30)
        h.switchDefaultDevice(to: b, volume: 0.8)
        h.press(.up)                // must not "restore" A's baseline onto B
        XCTAssertEqual(h.volume(of: b), 0.8)
        XCTAssertTrue(h.writes.isEmpty)
    }

    func testNEW08SwitchBackUsesFreshBaseline() {
        let h = Harness()
        h.switchDefaultDevice(to: b, volume: 0.8)
        h.audio.volumes[a] = 0.25   // A changed while it was not the default
        h.switchDefaultDevice(to: a, volume: 0.25)
        h.press(.down)
        h.systemSteps(.down)
        XCTAssertEqual(h.volume(of: a), 0.25)
    }

    func testNoOutputDeviceMeansNoOp() {
        let h = Harness()
        h.machine.observeOutputDevice(nil, volume: nil)
        XCTAssertNil(h.machine.buttonPressed(.up, holdUntilRelease: true))
        XCTAssertNil(h.machine.volumeChanged(device: a, volume: 0.9, muted: false))
        XCTAssertNil(h.machine.baseline)
    }

    // MARK: - Mute

    func testMutedDeviceIsNeverWritten() {
        let h = Harness()
        h.setMuted(true)
        h.press(.up)
        h.wait(ms: 30)
        h.systemSteps(.up)
        XCTAssertTrue(h.writes.isEmpty)
        XCTAssertEqual(h.machine.baseline, 0.5625, "while muted the value is taken as the user's")

        h.release(.up)
        h.wait(ms: 600)
        h.setMuted(false)
        h.press(.up)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5625)
    }

    func testPressDoesNotClaimPendingWhileMuted() {
        let h = Harness()
        h.systemSteps(.up)          // pending while audible …
        h.setMuted(true)
        h.wait(ms: 10)
        h.callback(from: a)         // … then mute reported for the device
        h.press(.up)
        XCTAssertTrue(h.writes.isEmpty)
    }

    // MARK: - Unknown baseline

    func testUnknownBaselineNeverWritesThenAdoptsFirstObservedValue() {
        let h = Harness()
        let machine = VolumeRevertStateMachine(clock: h.clock)
        machine.observeOutputDevice(a, volume: nil)     // read failed at launch
        XCTAssertNil(machine.buttonPressed(.up, holdUntilRelease: true))
        XCTAssertNil(machine.volumeChanged(device: a, volume: 0.5625, muted: false))
        XCTAssertEqual(machine.baseline, 0.5625)
        // Later AVRCP steps of the same hold are bounded by that first value.
        XCTAssertEqual(machine.volumeChanged(device: a, volume: 0.625, muted: false),
                       VolumeCommand(device: a, volume: 0.5625))
    }

    func testPressFillsUnknownBaselineFromCurrentRead() {
        let h = Harness()
        let machine = VolumeRevertStateMachine(clock: h.clock)
        machine.observeOutputDevice(a, volume: nil)
        machine.observeOutputDevice(a, volume: 0.5)     // adapter re-reads on press
        _ = machine.buttonPressed(.up, holdUntilRelease: true)
        XCTAssertEqual(machine.volumeChanged(device: a, volume: 0.5625, muted: false),
                       VolumeCommand(device: a, volume: 0.5))
    }

    func testDisarmDropsGuardsAndPending() {
        let h = Harness()
        h.systemSteps(.up)
        h.press(.down)
        h.machine.disarm()
        XCTAssertNil(h.machine.pendingVolume)
        XCTAssertFalse(h.machine.isGuarding(.down))
    }

    // MARK: FEAT-10 mode switches

    /// After "adjust Mac volume" moved the level, switching back takes that level as the user's:
    /// the next mapped press reverts to it, not to the old baseline.
    func testResetBaselineAdoptsTheLevelReachedInSystemMode() {
        let h = Harness(volume: 0.5)
        h.systemSteps(.up, count: 2)            // the remote's AVRCP in "adjust Mac volume"
        h.machine.resetBaseline(volume: h.volume)
        h.press(.up)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5 + 2 * Harness.step, accuracy: 0.0001)
    }

    /// Switching to "adjust Mac volume" while the key is held stops reverting at once.
    func testResetBaselineWhileHeldStopsReverting() {
        let h = Harness(volume: 0.5)
        h.press(.up)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5, accuracy: 0.0001, "mapped: reverted")
        h.machine.resetBaseline(volume: h.volume)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5 + Harness.step, accuracy: 0.0001, "kept")
        h.release(.up)
        h.wait(ms: 100)
        h.systemSteps(.up)
        XCTAssertEqual(h.volume, 0.5 + 2 * Harness.step, accuracy: 0.0001, "the release re-arms nothing")
    }
}

