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
    private var sleepObserver: NSObjectProtocol?
    private var appQuitObserver: NSObjectProtocol?
    private var signalSources: [DispatchSourceSignal] = []
    private var didCleanup = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("🚀 Wand starting...")

        // FEAT-03: never two instances (a login item racing a manual start). Before anything
        // touches rcd, HID or the event tap.
        if LaunchAtLoginController.handOverToRunningInstance() {
            didCleanup = true
            NSApp.terminate(nil)
            return
        }
        // A macOS 12 → 13 upgrade moves the login item from the helper to SMAppService.
        LaunchAtLoginController().migrateIfNeeded()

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
        // Volume keys on the Siri Remote also travel over BT AVRCP absolute-volume, which
        // coreaudiod honors below cghidEventTap. The revert guard stays armed while any remote
        // holds the key (NEW-10, CX-03) so the CoreAudio listener snaps the level back.
        pipeline.onVolumeKey = { direction, held in
            if held {
                VolumeRevertGuard.shared.remoteButtonPressed(direction)
            } else {
                VolumeRevertGuard.shared.remoteButtonReleased(direction)
            }
        }
        inputPipeline = pipeline
        // NEW-07: a single click parked for double-click resolution is dropped when the mapping
        // configuration or the frontmost app changes, never run against the new state.
        menuBarManager.onConfigurationChanged = { [weak pipeline] reason in
            pipeline?.configurationChanged(reason: reason)
        }
        // FEAT-02: presses resolve their profile themselves; this drops parked clicks (rule in
        // InputProfileTests) and updates the active profile shown in the panel.
        frontmostAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak pipeline, weak menuBarManager] _ in
            pipeline?.configurationChanged(reason: "frontmost app changed")
            menuBarManager?.refreshActiveProfile()
        }
        // A profiled app that quits stops being frontmost: fall back to global at once.
        appQuitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak menuBarManager] _ in
            menuBarManager?.refreshActiveProfile()
        }
        menuBarManager.refreshActiveProfile()

        // FEAT-01 (audit constraint 2): nothing stays held through sleep.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.releaseAllHolds(reason: "sleep")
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
        lifecycle.onDeviceDisconnected = { [weak lifecycle, weak appStatus] device, _ in
            appStatus?.remoteDisconnected(device)
            // A remote's held volume key is released through `onVolumeKey` (only when no other
            // remote still holds it); with no remote left nothing can claim a pending change.
            if lifecycle?.status.isConnected != true {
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
        touchHandler?.scrollScale = CGFloat(menuBarManager.scrollSpeed.scale)
        // FEAT-10: the volume keys either run mappings (guard reverts AVRCP) or adjust the Mac.
        pipeline.volumeKeysAdjustSystem = menuBarManager.volumeKeys == .system
        menuBarManager.onTunablesChanged = { [weak self, weak pipeline] tunables in
            self?.touchHandler?.scrollScale = CGFloat(tunables.scrollSpeed.scale)
            let toSystem = tunables.volumeKeys == .system
            if let pipeline = pipeline, pipeline.volumeKeysAdjustSystem != toSystem {
                // The pipeline first releases a held key's guard, then the guard is reset.
                pipeline.volumeKeysAdjustSystem = toSystem
                VolumeRevertGuard.shared.volumeKeyModeChanged()
            }
        }
        // Multi-finger (≥3) pinch-in opens the remote control panel. Detection accepts 3+
        // because the small trackpad reports a 4th contact unreliably.
        touchHandler?.onPinch = { [weak menuBarManager] in
            menuBarManager?.showRemotePanel()
        }
        touchHandler?.onActiveDeviceChanged = { [weak appStatus, weak lifecycle] location in
            appStatus?.cursorDeviceChanged(location.flatMap { lifecycle?.registry.device(ofDigitizerLocation: $0) })
        }
        touchHandler?.onTouchActivity = { [weak appStatus, weak lifecycle] location in
            appStatus?.touchActivity(device: location.flatMap { lifecycle?.registry.device(ofDigitizerLocation: $0) })
        }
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
        remoteInputHandler?.onButtonAccepted = { [weak appStatus] in appStatus?.buttonAccepted($0, device: $1) }
        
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
        interceptor.onMediaKey = { [weak pipeline] keyType, isDown, isRepeat, time in
            guard let pipeline = pipeline else { return .pass }
            return pipeline.handleMediaKey(button: Self.buttonName(for: keyType),
                                           phase: isDown ? .down : .up, isRepeat: isRepeat, time: time)
        }
        pipeline.onMediaResolved = { [weak interceptor] ticket, resolution in
            interceptor?.resolveHeld(ticket: ticket, reinject: resolution == .reinject)
        }
        interceptor.start()
        mediaKeyInterceptor = interceptor

        // BUG-10: permission / tap / HID status is sampled every 5 s and on wake; a tap or HID
        // manager that could not start is retried, so granting access needs no restart.
        let monitor = PermissionMonitor(
            interceptor: interceptor,
            hidManagerOpen: { [weak self] in self?.remoteDetector?.isOpen }
        ) { [weak self] in
            self?.remoteDetector?.stopDetection()
            return self?.remoteDetector?.startDetection() ?? false
        }
        monitor.onChange = { [weak self, weak appStatus] status in
            // FEAT-01: a permission change may leave a key-up undeliverable later; let go now.
            self?.releaseAllHolds(reason: "permission change")
            // Revoked while running: menu dot + one notification, no onboarding window.
            PermissionNotifier.notifyRevoked(PermissionPrompt.revoked(from: appStatus?.permission, to: status))
            appStatus?.permissionChanged(status)
        }
        monitor.onTapRetry = { [weak appStatus] in appStatus?.tapRetried(attempts: $0) }
        menuBarManager.onRetryEventTap = { [weak monitor] in monitor?.sampleNow(retry: true) }
        monitor.start()
        permissionMonitor = monitor

        // FEAT-04: the checklist opens by itself on the first launch only.
        if !UserDefaults.standard.bool(forKey: OnboardingWindowController.shownKey) {
            menuBarManager.showOnboarding(mode: .welcome)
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
        for observer in [frontmostAppObserver, sleepObserver, appQuitObserver].compactMap({ $0 }) {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        frontmostAppObserver = nil
        sleepObserver = nil
        appQuitObserver = nil
        // Releases a drag in progress (mouseUp) and every held key (FEAT-01), hands held media
        // keys back to the system and closes every HID interface, before returning.
        deviceLifecycle?.shutdown()
        actionExecutor?.releaseAllHolds()
        actionExecutor?.drain()   // the drag's mouseUp is queued; post it before quitting
        VolumeRevertGuard.shared.disarm()
        remoteDetector?.stopDetection()
        touchHandler?.stop()
        permissionMonitor?.stop()
        mediaKeyInterceptor?.stop()
        rcdController?.exit()
    }
    
    /// FEAT-01: sleep / permission change: end every hold (the pipeline's, then anything the
    /// executor still holds or repeats).
    private func releaseAllHolds(reason: String) {
        guard let pipeline = inputPipeline, pipeline.heldCount > 0 else {
            actionExecutor?.releaseAllHolds()
            return
        }
        rmDebug("FEAT-01 releasing \(pipeline.heldCount) hold(s): \(reason)")
        pipeline.releaseAllHolds()
        actionExecutor?.releaseAllHolds()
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
/// only affects this login session. The decisions (record on disk before bootout, confirmed
/// restores, restore a stale suspension at launch, leave a user-disabled rcd alone, several
/// Wand instances, retries, no suspension without a reliable state file) are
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
        ProcessStart.time(of: pid)
    }

    private final class Launchctl: DeviceRCDSystem {
        private let plistPath = "/System/Library/LaunchAgents/com.apple.rcd.plist"
        private var domain: String { "gui/\(getuid())" }

        /// `print` exits 113 for "Could not find service"; anything else non-zero (bad domain,
        /// launchctl not runnable, …) is a failed query, not evidence that rcd is off.
        func loadState() -> DeviceRCDLoadState {
            let (status, err) = run(["print", "\(domain)/com.apple.rcd"])
            switch status {
            case 0: return .loaded
            case 113: return .notFound
            default: return .queryFailed("exit=\(status) \(err)")
            }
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

        func withLock<T>(_ body: () throws -> T) throws -> T {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw DeviceRCDStoreError.lock("create \(directory.path): \(error)")
            }
            let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw DeviceRCDStoreError.lock("open \(lockPath): errno \(errno)") }
            defer { close(fd) }
            var locked = flock(fd, LOCK_EX)
            while locked != 0 && errno == EINTR { locked = flock(fd, LOCK_EX) }
            guard locked == 0 else { throw DeviceRCDStoreError.lock("flock \(lockPath): errno \(errno)") }
            defer { flock(fd, LOCK_UN) }
            return try body()
        }

        func read() throws -> DeviceRCDRecord? {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            do {
                return DeviceRCDRecord.decode(try Data(contentsOf: fileURL))
            } catch {
                throw DeviceRCDStoreError.read("\(fileURL.path): \(error)")
            }
        }

        /// Write a temporary file, fsync it, rename it over the record: on return the record
        /// is complete on disk (a kill can never leave a half-written one).
        func write(_ record: DeviceRCDRecord?) throws {
            guard let record = record else {
                do {
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        try FileManager.default.removeItem(at: fileURL)
                    }
                } catch {
                    throw DeviceRCDStoreError.write("remove \(fileURL.path): \(error)")
                }
                return
            }
            let temp = directory.appendingPathComponent("rcd-suspension.json.tmp")
            let data = record.encoded()
            let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw DeviceRCDStoreError.write("open \(temp.path): errno \(errno)") }
            let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            let synced = fsync(fd) == 0
            close(fd)
            guard written == data.count, synced, !data.isEmpty else {
                unlink(temp.path)
                throw DeviceRCDStoreError.write("\(temp.path): wrote \(written)/\(data.count), fsync \(synced)")
            }
            guard rename(temp.path, fileURL.path) == 0 else {
                let err = errno
                unlink(temp.path)
                throw DeviceRCDStoreError.write("rename to \(fileURL.path): errno \(err)")
            }
        }
    }
}
