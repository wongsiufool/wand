//
//  SiriRemoteApp.swift
//  Wand
//
//  Menu bar application for controlling Mac with Siri Remote
//

import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import IOKit.hid
import WandCore

class AppDelegate: NSObject, NSApplicationDelegate {
    
    private var statusItem: NSStatusItem!
    private var menuBarManager: MenuBarManager!
    private var remoteDetector: RemoteDetector?
    private var remoteInputHandler: RemoteInputHandler?
    private var mediaKeyInterceptor: MediaKeyInterceptor?
    private var permissionMonitor: PermissionMonitor?
    private var touchHandler: TouchHandler?
    private var actionExecutor: ActionExecutor?
    /// What the menu and the onboarding window show (permissions, remotes, checks).
    private var appStatus: AppStatus?
    /// The remote's whole input path (HID + media-key tap), injected into both adapters.
    private var inputPipeline: InputPipeline?
    /// Remotes and their HID interfaces, from matching to the pipeline (WandCore).
    private var deviceLifecycle: DeviceLifecycle?
    private var rcdController: DeviceRCDController?
    private var frontmostAppObserver: NSObjectProtocol?
    private var signalSources: [DispatchSourceSignal] = []
    private var didCleanup = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("🚀 Wand starting...")

        // Bluetooth AVRCP play/pause signals bypass cghidEventTap and reach com.apple.rcd
        // directly, which launches Music.app. Suspend rcd for this session; restored on exit —
        // and, since the suspension is persisted (SEC-03), on the next launch after a crash.
        rcdController = RCDControl.makeController()
        rcdController?.launch()

        // `kill` / Ctrl-C quit through the normal path, so cleanup (mouseUp, HID close, rcd
        // restore) runs instead of the process just vanishing.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        // Run as menu bar app (no dock icon)
        NSApp.setActivationPolicy(.accessory)
        
        // Create menu bar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let statusItem = statusItem else {
            NSApp.terminate(nil)
            return
        }
        statusItem.isVisible = true
        
        // Initialize menu bar manager
        let appStatus = AppStatus()
        self.appStatus = appStatus
        menuBarManager = MenuBarManager(statusItem: statusItem, appStatus: appStatus)
        if CommandLine.arguments.contains("--show-panel") {
            menuBarManager.showRemotePanel()
        }
        
        // Check accessibility permissions
        checkAccessibilityPermissions()
        
        // Initialize controllers
        let executor = ActionExecutor()
        actionExecutor = executor
        let cursorController = CursorController(executor: executor)
        executor.cursorController = cursorController

        let pipeline = InputPipeline(clock: SystemClock(), scheduler: InputMainQueueScheduler())
        pipeline.onProbe = { rmProbe($0) }
        pipeline.onDebug = { rmDebug($0) }
        inputPipeline = pipeline
        // NEW-07: a single click parked for double-click resolution is dropped when the mapping
        // configuration or the frontmost app changes, never run against the new state.
        menuBarManager.onConfigurationChanged = { [weak pipeline] reason in
            pipeline?.configurationChanged(reason: reason)
        }
        frontmostAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak pipeline] _ in
            pipeline?.configurationChanged(reason: "frontmost app changed")
        }

        let lifecycle = DeviceLifecycle(scheduler: InputMainQueueScheduler(), pipeline: pipeline)
        lifecycle.onDebug = { $0.hasPrefix("NEW-01") ? rmProbe($0) : rmDebug($0) }
        lifecycle.perform = { [weak self] action in self?.remoteInputHandler?.perform(action) }
        lifecycle.onStatusChanged = { [weak self, weak lifecycle] status in
            rmDebug("🛰 remotes connected: \(status.connectedCount), primary \(status.primary?.description ?? "none")")
            if let registry = lifecycle?.registry { self?.appStatus?.remotesChanged(registry) }
            // Any remote connected → connected; the model shown is the most recently connected
            // or pressed remote's (the panel's multi-device UI is a later step).
            if let model = status.primaryModel { self?.menuBarManager.updateRemoteModel(model) }
            self?.menuBarManager.updateConnectionStatus(connected: status.isConnected)
        }
        lifecycle.onDeviceDisconnected = { [weak lifecycle] _, ups in
            // The synthesized ups don't reach the volume guard; release its held keys too.
            let volumeReleased = ups.contains { $0.button == "volumeUp" || $0.button == "volumeDown" }
            if volumeReleased || lifecycle?.status.isConnected != true {
                VolumeRevertGuard.shared.disarm()
            }
        }
        deviceLifecycle = lifecycle

        remoteInputHandler = RemoteInputHandler(
            cursorController: cursorController,
            menuBarManager: menuBarManager,
            pipeline: pipeline,
            lifecycle: lifecycle,
            resolveInterface: { [weak self] in self?.remoteDetector?.hidDevice(for: $0) }
        )
        // Mapped actions; cursor nudges (方向环默认) and clicks go through the same controller as
        // the trackpad.
        menuBarManager.actionExecutor = executor
        
        // Start touch handler for trackpad (before remote detection so we can wire the callback)
        touchHandler = TouchHandler(cursorController: cursorController)
        touchHandler?.scrollScale = menuBarManager.scrollSpeed.scale
        // Multi-finger (≥3) pinch-in opens the remote control panel. Detection accepts 3+
        // because the small trackpad reports a 4th contact unreliably.
        touchHandler?.onPinch = { [weak menuBarManager] in
            menuBarManager?.showRemotePanel()
        }
        touchHandler?.onTouchActivity = { [weak appStatus] in appStatus?.touchActivity() }
        // Tap-to-click respects the panel toggle, read live on each tap.
        touchHandler?.isTapEnabled = { [weak menuBarManager] in
            menuBarManager?.tapToClickEnabled ?? true
        }
        // BUG-02: the trackpad follows only the MT device of a connected remote's digitizer.
        lifecycle.onRemoteDigitizersChanged = { [weak self] locations in
            self?.touchHandler?.setRemoteDigitizerLocations(locations)
        }
        touchHandler?.start()
        remoteInputHandler?.onButtonActivity = { [weak self] in
            self?.touchHandler?.tryReconnectTrackpad()
        }
        remoteInputHandler?.onButtonAccepted = { [weak appStatus] in appStatus?.buttonAccepted($0) }
        
        // Start remote detection
        remoteDetector = RemoteDetector(lifecycle: lifecycle)
        remoteDetector?.startDetection()
        
        // Request Input Monitoring so media key tap works in both CLI and .app
        if #available(macOS 10.15, *) {
            if !CGPreflightListenEventAccess() {
                CGRequestListenEventAccess()
            }
        }
        
        // Start media key interceptor
        let interceptor = MediaKeyInterceptor()
        interceptor.onMediaKey = { [weak pipeline] keyType, isDown, isRepeat in
            guard let pipeline = pipeline else { return .pass }
            return pipeline.handleMediaKey(button: Self.buttonName(for: keyType),
                                           phase: isDown ? .down : .up, isRepeat: isRepeat)
        }
        pipeline.onMediaResolved = { [weak interceptor] ticket, resolution in
            interceptor?.resolveHeld(ticket: ticket, reinject: resolution == .reinject)
        }
        interceptor.start()
        mediaKeyInterceptor = interceptor

        // BUG-10: permission / tap / HID status is sampled every 5 s and on wake; a tap or HID
        // manager that could not start is retried, so granting access needs no restart.
        let monitor = PermissionMonitor(interceptor: interceptor) { [weak self] in
            self?.remoteDetector?.stopDetection()
            self?.remoteDetector?.startDetection()
        }
        monitor.onChange = { [weak appStatus] status in
            // Revoked while running: menu dot + one notification, no onboarding window.
            PermissionNotifier.notifyRevoked(PermissionPrompt.revoked(from: appStatus?.permission, to: status))
            appStatus?.permissionChanged(status)
        }
        monitor.onTapRetry = { [weak appStatus] in appStatus?.tapRetried(attempts: $0) }
        menuBarManager.onSamplePermissions = { [weak monitor] in monitor?.sampleNow(retry: false) }
        menuBarManager.onRetryEventTap = { [weak monitor] in monitor?.sampleNow(retry: true) }
        monitor.start()
        permissionMonitor = monitor

        // FEAT-04: the checklist opens by itself on the first launch only.
        if !UserDefaults.standard.bool(forKey: OnboardingWindowController.shownKey) {
            menuBarManager.showOnboarding()
        }

        // Install the CoreAudio volume listener + baseline now, so the first remote volume
        // press already has something to revert AVRCP's system-volume change to.
        VolumeRevertGuard.shared.prewarm()
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        cleanup()
        return .terminateNow
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        cleanup()
    }
    
    /// Runs once (both terminate hooks call it) and synchronously (NEW-13): a terminating
    /// process never gets to run queued async work, so nothing here may depend on it.
    private func cleanup() {
        guard !didCleanup else { return }
        didCleanup = true
        if let observer = frontmostAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            frontmostAppObserver = nil
        }
        // Releases a drag in progress (mouseUp), hands held media keys back to the system and
        // closes every HID interface, before returning.
        deviceLifecycle?.shutdown()
        actionExecutor?.drain()   // the drag's mouseUp is queued; post it before quitting
        VolumeRevertGuard.shared.disarm()
        remoteDetector?.stopDetection()
        touchHandler?.stop()
        permissionMonitor?.stop()
        mediaKeyInterceptor?.stop()
        rcdController?.exit()
    }
    
    // MARK: - Media Key Handling

    /// Media-key type → the remote button name its mapping is stored under. Whether a media key
    /// is the remote's (consume) or a keyboard's (pass / re-inject) is InputMediaKeyArbiter's
    /// call (BUG-01); mappings themselves only ever run from the HID path (NEW-05).
    private static func buttonName(for keyType: MediaKeyInterceptor.MediaKeyType) -> String {
        switch keyType {
        case .playPause:  return "playPause"
        case .next:       return "nextTrack"
        case .previous:   return "prevTrack"
        case .volumeUp:   return "volumeUp"
        case .volumeDown: return "volumeDown"
        case .mute:       return "mute"
        }
    }
    
    // MARK: - Permissions
    
    private func checkAccessibilityPermissions() {
        // macOS will show its own prompt when needed
        // No need for redundant custom alert
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

/// Suspends `com.apple.rcd` (Remote Control Daemon) for the user's GUI launchd domain while
/// Wand is running. rcd is what reacts to Bluetooth AVRCP play signals by launching
/// Music.app — a channel that bypasses HID seize and the cghidEventTap entirely. `bootout`
/// only affects this login session. The decisions (record before bootout, restore a stale
/// suspension at launch, leave a user-disabled rcd alone, several Wand instances, retries) are
/// `DeviceRCDController` (WandCore); this is its launchctl / state-file / process adapter.
enum RCDControl {
    static func makeController() -> DeviceRCDController {
        let me = DeviceRCDHolder(pid: getpid(), startTime: processStartTime(getpid()))
        let controller = DeviceRCDController(me: me, system: Launchctl(), store: StateFile(),
                                             isAlive: isAlive)
        controller.log = { msg in
            print(msg)
            rmDebug("SEC-03 \(msg)")
        }
        return controller
    }

    /// Alive and — when the start time is known — the same process (not a reused PID).
    private static func isAlive(_ holder: DeviceRCDHolder) -> Bool {
        guard kill(holder.pid, 0) == 0 || errno == EPERM else { return false }
        guard let recorded = holder.startTime, let current = processStartTime(holder.pid) else { return true }
        return abs(recorded - current) < 0.001
    }

    private static func processStartTime(_ pid: pid_t) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    private final class Launchctl: DeviceRCDSystem {
        private let plistPath = "/System/Library/LaunchAgents/com.apple.rcd.plist"
        private var domain: String { "gui/\(getuid())" }

        func isLoaded() -> Bool {
            run(["print", "\(domain)/com.apple.rcd"], captureStderr: false).0 == 0
        }

        func suspend() -> Bool {
            let (status, err) = run(["bootout", "\(domain)/com.apple.rcd"])
            if status != 0 { print("⚠️ launchctl bootout com.apple.rcd exit=\(status): \(err)") }
            return status == 0
        }

        func restore() -> Bool {
            let (status, err) = run(["bootstrap", domain, plistPath])
            if status != 0 { print("⚠️ launchctl bootstrap com.apple.rcd exit=\(status): \(err)") }
            return status == 0
        }

        private func run(_ args: [String], captureStderr: Bool = true) -> (Int32, String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            proc.arguments = args
            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = captureStderr ? errPipe : Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                let errData = captureStderr ? errPipe.fileHandleForReading.readDataToEndOfFile() : Data()
                let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return (proc.terminationStatus, errStr)
            } catch {
                return (-1, "\(error)")
            }
        }
    }

    /// `~/Library/Application Support/Wand/rcd-suspension.json`, guarded by an flock on a
    /// sibling lock file so several Wand processes (app + CLI build) update it one at a time.
    private final class StateFile: DeviceRCDStore {
        private let directory: URL
        private var fileURL: URL { directory.appendingPathComponent("rcd-suspension.json") }
        private var lockPath: String { directory.appendingPathComponent("rcd-suspension.lock").path }

        init() {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            directory = base.appendingPathComponent("Wand", isDirectory: true)
        }

        func update<T>(_ body: (inout DeviceRCDRecord?) -> T) -> T {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if fd >= 0 {
                flock(fd, LOCK_EX)
            } else {
                rmDebug("SEC-03 ⚠️ could not open \(lockPath) (errno \(errno)); updating rcd state unlocked")
            }
            defer {
                if fd >= 0 {
                    flock(fd, LOCK_UN)
                    close(fd)
                }
            }
            let before = (try? Data(contentsOf: fileURL)).map(DeviceRCDRecord.decode)
            var record = before
            let result = body(&record)
            if record != before {
                if let record = record {
                    do {
                        try record.encoded().write(to: fileURL, options: .atomic)
                    } catch {
                        rmDebug("SEC-03 ⚠️ could not write \(fileURL.path): \(error)")
                    }
                } else {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
            return result
        }
    }
}
