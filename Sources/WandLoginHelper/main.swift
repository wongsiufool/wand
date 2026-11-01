//
//  main.swift
//  WandLoginHelper
//
//  Login item helper for macOS 11–12 (FEAT-03): launches Wand at login, then exits
//

import AppKit

// Lives at Wand.app/Contents/Library/LoginItems/WandLoginHelper.app and is enabled with
// SMLoginItemSetEnabled. It starts Wand only when Wand is not already running (no second
// instance), without stealing focus, and quits as soon as the launch is handed off.
let mainBundleID = "com.wand.app"

if !NSRunningApplication.runningApplications(withBundleIdentifier: mainBundleID).isEmpty {
    exit(0)
}

// WandLoginHelper.app → LoginItems → Library → Contents → Wand.app
var wandURL = Bundle.main.bundleURL
for _ in 0..<4 { wandURL.deleteLastPathComponent() }

let configuration = NSWorkspace.OpenConfiguration()
configuration.activates = false
NSWorkspace.shared.openApplication(at: wandURL, configuration: configuration) { _, error in
    if let error = error { NSLog("WandLoginHelper: could not launch Wand: %@", error.localizedDescription) }
    exit(error == nil ? 0 : 1)
}
// Give LaunchServices a moment; never linger.
DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(1) }
dispatchMain()
