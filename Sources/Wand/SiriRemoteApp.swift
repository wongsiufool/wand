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
    private var touchHandler: TouchHandler?
    /// The remote's whole input path (HID + media-key tap), injected into both adapters.
    private var inputPipeline: InputPipeline?
    private var frontmostAppObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("🚀 Wand starting...")

        // Bluetooth AVRCP play/pause signals bypass cghidEventTap and reach com.apple.rcd
        // directly, which launches Music.app. Suspend rcd for this session; restored on exit.
        RCDControl.suspend()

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
        menuBarManager = MenuBarManager(statusItem: statusItem)
        if CommandLine.arguments.contains("--show-panel") {
            menuBarManager.showRemotePanel()
        }
        
        // Check accessibility permissions
        checkAccessibilityPermissions()
        
        // Initialize controllers
        let cursorController = CursorController()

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

        remoteInputHandler = RemoteInputHandler(
            cursorController: cursorController,
            menuBarManager: menuBarManager,
            pipeline: pipeline
        )
        // Cursor-nudge actions (方向环默认) run through the same controller as the trackpad.
        menuBarManager.cursorController = cursorController
        
        // Start touch handler for trackpad (before remote detection so we can wire the callback)
        touchHandler = TouchHandler(cursorController: cursorController)
        touchHandler?.scrollScale = menuBarManager.scrollSpeed.scale
        // Multi-finger (≥3) pinch-in opens the remote control panel. Detection accepts 3+
        // because the small trackpad reports a 4th contact unreliably.
        touchHandler?.onPinch = { [weak menuBarManager] in
            menuBarManager?.showRemotePanel()
        }
        // Tap-to-click respects the panel toggle, read live on each tap.
        touchHandler?.isTapEnabled = { [weak menuBarManager] in
            menuBarManager?.tapToClickEnabled ?? true
        }
        touchHandler?.start()
        remoteInputHandler?.onButtonActivity = { [weak self] in
            self?.touchHandler?.tryReconnectTrackpad()
        }
        
        // Start remote detection
        remoteDetector = RemoteDetector { [weak self] device in
            DispatchQueue.main.async {
                self?.remoteInputHandler?.setRemoteDevice(device)
                if let device,
                   let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int {
                    self?.menuBarManager.updateRemoteModel(AppleRemoteModel.identify(productID: productID))
                }
                self?.menuBarManager.updateConnectionStatus(connected: device != nil)
            }
        }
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
    
    private func cleanup() {
        if let observer = frontmostAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            frontmostAppObserver = nil
        }
        touchHandler?.stop()
        remoteDetector?.stopDetection()
        mediaKeyInterceptor?.stop()
        RCDControl.restore()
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
/// only affects this login session; restored on clean exit, and on next login either way.
enum RCDControl {
    private static let plistPath = "/System/Library/LaunchAgents/com.apple.rcd.plist"
    private static var suspended = false

    static func suspend() {
        let domain = "gui/\(getuid())"
        let service = "\(domain)/com.apple.rcd"
        guard isLoaded(service: service) else {
            print("ℹ️ com.apple.rcd not loaded; skipping suspend")
            return
        }
        let (status, err) = run(["bootout", service])
        if status == 0 {
            suspended = true
            print("🔇 com.apple.rcd suspended (Music won't auto-launch from BT remote)")
        } else {
            print("⚠️ Could not suspend com.apple.rcd (launchctl exit=\(status)): \(err)")
        }
    }

    static func restore() {
        guard suspended else { return }
        let domain = "gui/\(getuid())"
        let (status, err) = run(["bootstrap", domain, plistPath])
        if status == 0 {
            print("🔊 com.apple.rcd restored")
        } else {
            print("⚠️ Could not restore com.apple.rcd (launchctl exit=\(status)): \(err) — next login will re-register it")
        }
        suspended = false
    }

    private static func isLoaded(service: String) -> Bool {
        let (status, _) = run(["print", service], captureStderr: false)
        return status == 0
    }

    private static func run(_ args: [String], captureStderr: Bool = true) -> (Int32, String) {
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
