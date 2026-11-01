//
//  SystemVolume.swift
//  Wand
//
//  CoreAudio volume read/write + the thin CoreAudio adapter around WandCore's
//  VolumeRevertStateMachine, which reverses AVRCP-origin volume changes caused by
//  the remote's volume keys.
//

import AudioToolbox
import CoreAudio
import Foundation
import WandCore

enum SystemVolume {
    static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static var defaultOutputDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func get() -> Float? {
        defaultOutputDeviceID().flatMap(volume(of:))
    }

    static func set(_ volume: Float) {
        guard let deviceID = defaultOutputDeviceID() else { return }
        setVolume(volume, of: deviceID)
    }

    static func volume(of deviceID: AudioObjectID) -> Float? {
        var volume: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        var addr = volumeAddress
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &volume)
        return status == noErr ? volume : nil
    }

    /// Writes to `deviceID` specifically — never "whatever is the default now".
    static func setVolume(_ volume: Float, of deviceID: AudioObjectID) {
        var v = max(0, min(1, volume))
        let size = UInt32(MemoryLayout<Float>.size)
        var addr = volumeAddress
        AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &v)
    }

    /// `false` when the device has no mute control or it cannot be read.
    static func isMuted(_ deviceID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted)
        return status == noErr && muted != 0
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = defaultOutputDeviceAddress
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return (status == noErr && id != 0) ? id : nil
    }
}

/// Reverts AVRCP-origin volume changes caused by the Siri Remote's volume buttons.
///
/// All decisions live in `VolumeRevertStateMachine` (WandCore, unit-tested); this class only
/// feeds it CoreAudio events and performs the writes it returns. Everything runs on main:
/// CoreAudio listener blocks are scheduled on `DispatchQueue.main`, and the HID callers are on
/// the main run loop.
///
/// NEW-08: the volume listener follows the default output device (a listener on the system
/// object moves it), each callback reports which device fired, and writes target the device
/// the state machine names — so a late callback from the old device cannot touch the new one.
final class VolumeRevertGuard {
    static let shared = VolumeRevertGuard()

    private let machine = VolumeRevertStateMachine(clock: SystemClock())
    private var defaultDeviceListenerInstalled = false
    private var listenedDeviceID: AudioObjectID?
    private var volumeListener: AudioObjectPropertyListenerBlock?

    /// Install the CoreAudio listeners and capture the starting baseline at app launch,
    /// so the first remote volume press has something to revert to.
    func prewarm() {
        syncOutputDevice()
        rmDebug("🔊 VolumeRevertGuard prewarm: device=\(listenedDeviceID.map(String.init) ?? "nil") baseline=\(format(machine.baseline))")
    }

    /// Compatibility entry point (no direction, no release signal): guards both directions for
    /// 500ms after each press — the pre-NEW-10 behavior. Prefer `remoteButtonPressed(_:)` +
    /// `remoteButtonReleased(_:)`.
    func armFromRemoteButton() {
        press(nil, holdUntilRelease: false)
    }

    /// Remote volume key went down. The guard stays open while the key is held and for 500ms
    /// after `remoteButtonReleased(_:)` (capped at 5s if the release never arrives), and only
    /// reverts changes in this key's direction, so the user's opposite-direction keyboard /
    /// menu-bar changes are kept (NEW-10).
    func remoteButtonPressed(_ direction: VolumeDirection) {
        press(direction, holdUntilRelease: true)
    }

    /// Remote volume key went up. Must pair with `remoteButtonPressed(_:)`.
    func remoteButtonReleased(_ direction: VolumeDirection) {
        machine.buttonReleased(direction)
    }

    /// Drops any open guard (e.g. remote disconnected while a key was held).
    func disarm() {
        machine.disarm()
    }

    /// FEAT-10: the volume-key mode changed (after the pipeline released any held key's guard).
    /// Nothing stays armed, and the level now — perhaps set by the remote in "adjust Mac
    /// volume" — becomes the one to keep.
    func volumeKeyModeChanged() {
        syncOutputDevice()
        machine.resetBaseline(volume: listenedDeviceID.flatMap(SystemVolume.volume(of:)) ?? SystemVolume.get())
        rmDebug("🔊 FEAT-10 guard reset: baseline=\(format(machine.baseline))")
    }

    private func press(_ direction: VolumeDirection?, holdUntilRelease: Bool) {
        // Covers a device change whose notification we missed, and fills an unknown baseline.
        syncOutputDevice()
        apply(machine.buttonPressed(direction, holdUntilRelease: holdUntilRelease))
    }

    // MARK: - CoreAudio plumbing

    private func syncOutputDevice() {
        installDefaultDeviceListenerIfNeeded()
        let id = SystemVolume.defaultOutputDeviceID()
        if id != listenedDeviceID {
            moveVolumeListener(to: id)
        }
        machine.observeOutputDevice(id, volume: id.flatMap(SystemVolume.volume(of:)))
    }

    private func installDefaultDeviceListenerIfNeeded() {
        guard !defaultDeviceListenerInstalled else { return }
        var addr = SystemVolume.defaultOutputDeviceAddress
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main
        ) { [weak self] _, _ in
            rmDebug("🔊 default output device changed")
            self?.syncOutputDevice()
        }
        defaultDeviceListenerInstalled = (status == noErr)
    }

    private func moveVolumeListener(to id: AudioObjectID?) {
        if let old = listenedDeviceID, let block = volumeListener {
            var addr = SystemVolume.volumeAddress
            AudioObjectRemovePropertyListenerBlock(old, &addr, DispatchQueue.main, block)
        }
        listenedDeviceID = nil
        volumeListener = nil
        guard let id = id else { return }

        // The block captures its device: callbacks already queued for an old device still say so.
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onVolumeChanged(device: id)
        }
        var addr = SystemVolume.volumeAddress
        if AudioObjectAddPropertyListenerBlock(id, &addr, DispatchQueue.main, block) == noErr {
            listenedDeviceID = id
            volumeListener = block
        }
        // On failure listenedDeviceID stays nil, so the next sync retries.
    }

    private func onVolumeChanged(device: AudioObjectID) {
        guard let current = SystemVolume.volume(of: device) else {
            rmDebug("🔊 listener fired but volume(of: \(device)) returned nil")
            return
        }
        let muted = SystemVolume.isMuted(device)
        let command = machine.volumeChanged(device: device, volume: current, muted: muted)
        rmTrace("🔊 listener: device=\(device) current=\(format(current)) muted=\(muted) baseline=\(format(machine.baseline)) → \(command.map { "revert \(format($0.volume))" } ?? "noop")")
        apply(command)
    }

    private func apply(_ command: VolumeCommand?) {
        guard let command = command else { return }
        rmTrace("🔊 revert device=\(command.device) → \(format(command.volume))")
        SystemVolume.setVolume(command.volume, of: AudioObjectID(command.device))
    }

    private func format(_ value: Float?) -> String {
        value.map { String(format: "%.3f", $0) } ?? "nil"
    }
}
