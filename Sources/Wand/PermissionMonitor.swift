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
/// every second and on wake, reports changes (log, `onChange`, notification) and retries a hook
/// that is down at most every 5 s, so a permission granted while Wand runs takes effect without
/// a restart and the menu / panel / onboarding show it within a second. Main thread only.
final class PermissionMonitor {
    /// Sampling is cheap (two TCC queries and a tap flag), so it runs every second.
    static let interval: TimeInterval = 1
    /// Retries (repairing the tap, restarting HID detection) are spaced further apart.
    static let retryInterval: TimeInterval = 5

    private enum RetryPolicy { case throttled, now, never }
    private var lastRetry: TimeInterval = -.infinity

    /// Called with every status change (the menu / panel / onboarding will show it).
    var onChange: ((PermissionStatus) -> Void)?
    /// Called after each automatic event-tap retry that failed, with the attempts so far.
    var onTapRetry: ((Int) -> Void)?
    private var tapAttempts = 0
    private(set) var status: PermissionStatus?

    private let interceptor: MediaKeyInterceptor
    /// The open result of the detector's own manager (nil = detection not started).
    private let hidManagerOpen: () -> Bool?
    /// Restarts HID detection (stop + start); returns the restarted manager's open result.
    private let restartHID: () -> Bool
    private var logic = PermissionMonitorLogic()
    private var hidTracker = HIDOpenTracker()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    init(interceptor: MediaKeyInterceptor, hidManagerOpen: @escaping () -> Bool?, restartHID: @escaping () -> Bool) {
        self.interceptor = interceptor
        self.hidManagerOpen = hidManagerOpen
        self.restartHID = restartHID
    }

    func start() {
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

    /// Sample now; `retry: true` also retries a hook that is down right away ("Try Again").
    func sampleNow(retry: Bool) {
        sample(retry ? .now : .never)
    }

    private func sample(_ policy: RetryPolicy = .throttled) {
        let uptime = ProcessInfo.processInfo.systemUptime
        let retry = policy == .now || (policy == .throttled && uptime - lastRetry >= Self.retryInterval)
        let inputMonitoring = Self.inputMonitoringAccess()
        // HID delivery stops when Input Monitoring is withdrawn; re-open once it is back.
        let hidOpen = hidTracker.effective(managerOpen: hidManagerOpen(), inputMonitoring: inputMonitoring)
        let current = PermissionStatus(accessibility: AXIsProcessTrusted(), inputMonitoring: inputMonitoring,
                                       eventTapRunning: interceptor.isRunning, hidOpen: hidOpen)
        let actions = logic.sample(current)
        if retry && actions.contains(where: { $0 == .retryEventTap || $0 == .retryHID }) { lastRetry = uptime }
        for action in actions {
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
                guard retry else { continue }
                // The restarted manager's own result, not a separate probe (CX-06).
                if hidTracker.restarted(opened: restartHID()) {
                    rmDebug("🔐 HID detection restarted and open")
                    sampleSoon()
                } else {
                    rmDebug("🔐 HID detection restart: manager still not open")
                }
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
