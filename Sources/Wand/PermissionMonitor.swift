//
//  PermissionMonitor.swift
//  Wand
//
//  Watches Accessibility / Input Monitoring and whether the event tap and HID actually run
//

import AppKit
import IOKit.hid
import WandCore

extension Notification.Name {
    /// Posted on the main thread when the permission / runtime status changes; the new
    /// `PermissionStatus` is in `userInfo["status"]`.
    static let wandPermissionStatusChanged = Notification.Name("WandPermissionStatusChanged")
}

/// BUG-10: samples Accessibility, Input Monitoring, the media-key tap and the HID manager
/// every 5 s and on wake, reports changes (log, `onChange`, notification) and retries a hook
/// that is down, so a permission granted while Wand runs takes effect without a restart.
/// Main thread only.
final class PermissionMonitor {
    static let interval: TimeInterval = 5

    /// Called with every status change (the menu / panel / onboarding will show it).
    var onChange: ((PermissionStatus) -> Void)?
    /// Called after each automatic event-tap retry that failed, with the attempts so far.
    var onTapRetry: ((Int) -> Void)?
    private var tapAttempts = 0
    private(set) var status: PermissionStatus?

    private let interceptor: MediaKeyInterceptor
    /// Restarts HID detection (stop + start), used once HID can be opened again.
    private let restartHID: () -> Void
    private var logic = PermissionMonitorLogic()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    /// Whether HID detection is believed open: nil until first checked.
    private var hidOpen: Bool?

    init(interceptor: MediaKeyInterceptor, restartHID: @escaping () -> Void) {
        self.interceptor = interceptor
        self.restartHID = restartHID
    }

    func start() {
        // RemoteDetector does not expose its open result, so the first check opens a probe
        // manager with the same matching; a failure here means detection failed too.
        hidOpen = HIDOpenProbe.canOpen()
        sample()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.sample()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    /// Sample now. `retry: false` only reports (the onboarding window polls every second
    /// without speeding up the 5 s retries).
    func sampleNow(retry: Bool) {
        sample(retry: retry)
    }

    private func sample(retry: Bool = true) {
        let inputMonitoring = Self.inputMonitoringAccess()
        // HID delivery stops when Input Monitoring is withdrawn; re-open once it is back.
        if inputMonitoring == .denied { hidOpen = false }
        let current = PermissionStatus(accessibility: AXIsProcessTrusted(), inputMonitoring: inputMonitoring,
                                       eventTapRunning: interceptor.isRunning, hidOpen: hidOpen)
        for action in logic.sample(current) {
            switch action {
            case .statusChanged(let status):
                self.status = status
                rmDebug("🔐 permissions: \(status.summary)")
                onChange?(status)
                NotificationCenter.default.post(name: .wandPermissionStatusChanged, object: self,
                                                userInfo: ["status": status])
            case .retryEventTap:
                guard retry else { continue }
                if interceptor.start() {
                    tapAttempts = 0
                    sampleSoon()
                } else {
                    tapAttempts += 1
                    onTapRetry?(tapAttempts)
                }
            case .retryHID:
                guard retry, HIDOpenProbe.canOpen() else { continue }
                rmDebug("🔐 HID can be opened again; restarting detection")
                restartHID()
                hidOpen = true
                sampleSoon()
            }
        }
    }

    /// Report the result of a successful retry right away instead of at the next tick.
    private func sampleSoon() {
        DispatchQueue.main.async { [weak self] in self?.sample() }
    }

    /// Input Monitoring (ListenEvent). `IOHIDCheckAccess` (macOS 10.15+, so always available on
    /// the supported macOS 11+) distinguishes "not asked yet" from "denied".
    private static func inputMonitoringAccess() -> PermissionAccess {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .unknown
        }
    }
}

/// Opens and immediately closes an IOHIDManager matching what RemoteDetector matches (Apple
/// vendor, consumer and digitizer pages), to learn whether HID detection can open.
enum HIDOpenProbe {
    static func canOpen() -> Bool {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Any]] = [
            [kIOHIDVendorIDKey: 0x004C, kIOHIDPrimaryUsagePageKey: 0x0C],
            [kIOHIDVendorIDKey: 0x004C, kIOHIDPrimaryUsagePageKey: 0x0D],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result == kIOReturnSuccess { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        return result == kIOReturnSuccess
    }
}
