//
//  TouchHandler.swift
//  Wand
//
//  Handles Siri Remote trackpad input using Apple's private MultitouchSupport.framework
//

import Foundation
import CoreGraphics
import AppKit
import CMultitouchSupport
import WandCore

/// What one registered frame callback delivers to: the router and the generation of the
/// device start it was registered for (BUG-04). Immutable, so the callback thread reads it
/// without synchronization. Passed to MultitouchSupport retained and released a while after
/// the device is stopped, so a callback still in flight never sees a freed context.
private final class TouchCallbackContext {
    let router: TouchFrameRouter
    let generation: Int

    init(router: TouchFrameRouter, generation: Int) {
        self.router = router
        self.generation = generation
    }
}

/// Runs on MultitouchSupport's private thread: copy the contacts out and enqueue — no touch
/// state is read or written here, and nothing waits for the main thread (BUG-04).
private func touchCallback(device: MTDevice?,
                           touches: UnsafeMutablePointer<MTTouch>?,
                           numTouches: Int,
                           timestamp: Double,
                           frame: Int,
                           refcon: UnsafeMutableRawPointer?) {
    guard let refcon = refcon else { return }
    let context = Unmanaged<TouchCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
    var contacts: [TouchContact] = []
    if let touches = touches, numTouches > 0 {
        contacts.reserveCapacity(numTouches)
        for i in 0..<numTouches {
            let touch = touches[i]
            contacts.append(TouchContact(x: touch.normalizedVector.position.x,
                                         y: touch.normalizedVector.position.y,
                                         state: Int(touch.state.rawValue)))
        }
    }
    context.router.deliver(TouchFrame(contacts: contacts, time: ProcessInfo.processInfo.systemUptime),
                           generation: context.generation)
}

/// Trackpad adapter. Device management (which MT device, start / stop / reconnect) runs on
/// the main thread; gesture state lives on the router's serial queue; cursor, scroll and click
/// output goes back to the main thread asynchronously (BUG-04). The logic itself is WandCore:
/// `TouchDeviceReconciler` (BUG-02 / BUG-05) and `TouchGestureEngine` (BUG-06 / NEW-14 / NEW-21).
class TouchHandler {
    private let cursorController: CursorController
    private var router: TouchFrameRouter!

    // Main thread only.
    private var device: MTDevice?
    private var deviceID: UInt64?
    private var callbackContext: Unmanaged<TouchCallbackContext>?
    private var remoteDigitizerLocations: Set<UInt64> = []
    /// Last BUG-02 probe output, to avoid re-logging an unchanged device inventory.
    private var lastMTProbeSummary: String?
    private var reportedMissingAPI = false
    /// When the periodic check last restarted a device that stopped running: a device that
    /// never reports running is retried at most every `notRunningRetryInterval`, not every 2s.
    private var lastNotRunningRestart: TimeInterval = -.infinity
    private let notRunningRetryInterval: TimeInterval = 10
    private var reconnectTimer: Timer?
    private var fastReconnectTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    /// Scroll pixels per normalized unit (ScrollSpeed.scale).
    var scrollScale: CGFloat = 150.0 {
        didSet {
            let scale = Double(scrollScale)
            router.updateConfiguration { $0.scrollScale = scale }
        }
    }

    /// Fired mid-gesture when a multi-finger pinch-in is detected. Called on main.
    var onPinch: (() -> Void)?
    /// Any valid touch output (move, scroll, tap, pinch), with the MultitouchSupport deviceID
    /// (the remote's digitizer LocationID); the onboarding check. Called on main.
    var onTouchActivity: ((UInt64?) -> Void)?
    /// The MultitouchSupport device driving the pointer changed (its deviceID, nil when none).
    /// Called on main.
    var onActiveDeviceChanged: ((UInt64?) -> Void)?
    /// Returns whether tap-to-click is currently enabled; nil defaults to enabled. Called on main.
    var isTapEnabled: (() -> Bool)?
    private let reconnectInterval: TimeInterval = 2.0

    init(cursorController: CursorController) {
        self.cursorController = cursorController
        var configuration = TouchGestureConfiguration()
        configuration.isNaturalScrolling = { TouchHandler.isNaturalScrollingEnabled() }
        router = TouchFrameRouter(
            configuration: configuration,
            queue: DispatchQueue(label: "com.wand.app.touch", qos: .userInteractive),
            onOutput: { [weak self] output, generation in
                DispatchQueue.main.async { self?.perform(output, generation: generation) }
            },
            onProbe: { rmProbe($0) }
        )
    }

    deinit {
        stop()
    }

    func start() {
        reconcile(.launch)
        startReconnectTimer()
        // MultitouchSupport stops delivering after system sleep until the device is restarted.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconcile(.wake)
        }
    }

    func stop() {
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        fastReconnectTimer?.invalidate()
        fastReconnectTimer = nil
        stopDevice(reason: "touch handler stopped")
    }

    /// The digitizer LocationIDs of the connected remotes (DeviceLifecycle, main thread).
    /// Only a MultitouchSupport device whose deviceID is one of these is ever started (BUG-02);
    /// a change (remote connected / disconnected / reconnected) re-selects.
    func setRemoteDigitizerLocations(_ locations: Set<UInt64>) {
        guard locations != remoteDigitizerLocations else { return }
        remoteDigitizerLocations = locations
        reconcile(.remotesChanged)
    }

    /// Call when HID button activity is detected (e.g. after remote wake). Re-scans MT devices
    /// only when there is no device or it is not running, so it can reattach if it reappeared.
    /// A working device is left alone — restarting on every button press would break the trackpad.
    func tryReconnectTrackpad() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.tryReconnectTrackpad() }
            return
        }
        let running = device.map { MTAPI.isRunning($0) ?? true }
        router.noteButtonActivity(now: ProcessInfo.processInfo.systemUptime, deviceRunning: running)
        guard needsReconnect else { return }
        let doScan = { [weak self] in
            guard let self = self, self.needsReconnect else { return }
            self.reconcile(.buttonActivity)
        }
        doScan()
        // Device may re-enumerate shortly after HID activity; retry once after a short delay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { doScan() }
        // Poll more often for a limited time so we attach as soon as the trackpad reappears.
        fastReconnectTimer?.invalidate()
        let startDate = Date()
        fastReconnectTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            if !self.needsReconnect || Date().timeIntervalSince(startDate) > 20 {
                timer.invalidate()
                self.fastReconnectTimer = nil
                return
            }
            self.reconcile(.buttonActivity)
        }
        if let timer = fastReconnectTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// No device, or the one we have stopped running.
    private var needsReconnect: Bool {
        guard let dev = device else { return true }
        return MTAPI.isRunning(dev) == false
    }

    // MARK: - Device selection (main thread)

    private func reconcile(_ trigger: TouchDeviceReconciler.Trigger) {
        let missing = MTAPI.missingCore
        guard missing.isEmpty else {
            if !reportedMissingAPI {
                reportedMissingAPI = true
                rmProbe("BUG-02 MultitouchSupport lacks \(missing.joined(separator: ", ")); trackpad disabled")
            }
            return
        }
        let list = MTAPI.deviceList()
        let ids = list.map { MTAPI.deviceID(of: $0) }
        let current = device.flatMap { dev in
            deviceID.map { TouchDeviceReconciler.Current(deviceID: $0, isRunning: MTAPI.isRunning(dev) ?? true) }
        }
        let (decision, choice) = TouchDeviceReconciler.decide(current: current, deviceIDs: ids,
                                                              remoteDigitizerLocations: remoteDigitizerLocations,
                                                              trigger: trigger)
        if case .start = decision, trigger == .periodic, let current = current, !current.isRunning {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastNotRunningRestart >= notRunningRetryInterval else { return }
            lastNotRunningRestart = now
        }
        probeMTDevices(list, choice: choice, decision: decision, trigger: trigger)
        switch decision {
        case .keep:
            break
        case let .stop(reason):
            stopDevice(reason: reason)
        case let .start(index, id, reason):
            startDevice(list[index], deviceID: id, reason: reason)
        }
    }

    private func startDevice(_ dev: MTDevice, deviceID id: UInt64, reason: String) {
        guard let start = MTAPI.start, let register = MTAPI.registerCallback else { return }
        stopDevice(reason: nil)
        let generation = router.beginSession(now: ProcessInfo.processInfo.systemUptime)
        let context = Unmanaged.passRetained(TouchCallbackContext(router: router, generation: generation))
        callbackContext = context
        device = dev
        deviceID = id
        register(MTAPI.ref(dev), touchCallback, context.toOpaque())
        let status = start(MTAPI.ref(dev), 0)
        onActiveDeviceChanged?(id)
        rmProbe(String(format: "BUG-05 trackpad started deviceID=0x%llX session=%d status=%d (%@)",
                       id, generation, status, reason))
    }

    /// `reason` nil: part of a restart (the start line says why).
    private func stopDevice(reason: String?) {
        guard let dev = device else { return }
        MTAPI.unregisterCallback?(MTAPI.ref(dev), touchCallback)
        _ = MTAPI.stop?(MTAPI.ref(dev))
        router.endSession()
        if let context = callbackContext {
            // A callback may still be running on the MT thread; keep its context alive a while.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { context.release() }
        }
        callbackContext = nil
        if let reason = reason {
            rmProbe(String(format: "BUG-05 trackpad stopped deviceID=0x%llX (%@)", deviceID ?? 0, reason))
        }
        device = nil
        deviceID = nil
        onActiveDeviceChanged?(nil)
    }

    private func startReconnectTimer() {
        // Validity check only (vanished from the list, not running) — never an idle restart (BUG-05).
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: reconnectInterval, repeats: true) { [weak self] _ in
            self?.reconcile(.periodic)
        }
        // Fire when app is in background (menu bar only); otherwise timer may not run.
        if let timer = reconnectTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    // MARK: - Output (main thread)

    private func perform(_ output: TouchOutput, generation: Int) {
        // CX-09: queued before the device was stopped or restarted → never executed.
        guard router.isCurrent(generation) else { return }
        onTouchActivity?(deviceID)
        switch output {
        case let .moveCursor(dx, dy):
            cursorController.moveCursor(deltaX: CGFloat(dx), deltaY: CGFloat(dy))
        case let .scroll(dx, dy):
            cursorController.scroll(deltaX: dx, deltaY: dy)
        case .tap:
            // Not while the physical click button is down; respects the panel toggle.
            guard !cursorController.isClickActive, isTapEnabled?() != false else { return }
            cursorController.performClick()
        case let .pinch(fingers, peak, spread):
            rmDebug(String(format: "🤏 pinch detected (fingers=%d peak=%.3f now=%.3f) → open panel", fingers, peak, spread))
            onPinch?()
        }
    }

    /// System Settings ▸ Trackpad / Mouse ▸ "Natural scrolling" (BUG-06). Absent means on (the
    /// macOS default). Read when a scroll begins, on the touch queue (CFPreferences is thread-safe).
    private static func isNaturalScrollingEnabled() -> Bool {
        let key = "com.apple.swipescrolldirection" as CFString
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        guard let value = CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) else { return true }
        return (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? true
    }
}

// MARK: - Hardware probe (log only; BUG-02 device identity)

extension TouchHandler {
    /// Log the MT device inventory, the remote digitizer LocationIDs and the choice. The
    /// periodic check runs every 2s, so the inventory is only logged when it changes; a
    /// start / stop is always logged (by startDevice / stopDevice).
    fileprivate func probeMTDevices(_ list: [MTDevice], choice: TouchDeviceSelector.Choice,
                                    decision: TouchDeviceReconciler.Decision, trigger: TouchDeviceReconciler.Trigger) {
        let remotes = remoteDigitizerLocations.sorted().map { String(format: "0x%llX", $0) }.joined(separator: ",")
        let picked: String
        switch choice {
        case let .selected(index, id, match): picked = String(format: "[%d] 0x%llX (%@)", index, id, match.rawValue)
        case let .none(reason): picked = "none (\(reason.rawValue))"
        }
        var lines = ["MT devices count=\(list.count) remoteDigitizers=[\(remotes)] selected=\(picked)"]
        for (i, dev) in list.enumerated() {
            lines.append("  [\(i)] \(MTAPI.describe(dev))")
        }
        let summary = lines.joined(separator: "\n")
        guard summary != lastMTProbeSummary || !decision.isKeep else { return }
        lastMTProbeSummary = summary
        rmProbe(summary + "\n  trigger=\(trigger.rawValue)")
    }
}
