//
//  WandLog.swift
//  Wand
//
//  Diagnostic log at ~/Library/Logs/Wand/wand.log (SEC-02 / NEW-24)
//

import Foundation
import WandCore

/// Writes diagnostic lines off the main thread. The unified log redacts NSLog under hardened
/// runtime, so lines go to a private file instead (0700 directory, 0600 file, 5 MB + one
/// rotated file, symlinks refused — see `RotatingLogFile`).
enum WandLog {
    /// Serial queue owning `file`; callers never block on file I/O.
    private static let queue = DispatchQueue(label: "com.wand.app.log", qos: .utility)
    private static let file = RotatingLogFile(
        directory: LogPolicy.directory(home: FileManager.default.homeDirectoryForCurrentUser))
    /// Set once logging fails, so the failure is reported a single time (queue only).
    private static var reportedFailure = false

    private static let overrideLock = NSLock()
    private static var debugOverride: Bool?

    /// The menu's "Debug Logging" switch: in memory only, so it is off again at the next launch
    /// (design v2: no high-frequency logging left on for weeks). nil = follow the `debugLogging`
    /// default, which `defaults write` can set to debug the launch itself.
    static var debugLoggingOverride: Bool? {
        get { overrideLock.lock(); defer { overrideLock.unlock() }; return debugOverride }
        set { overrideLock.lock(); debugOverride = newValue; overrideLock.unlock() }
    }

    /// The log file (it may not exist yet).
    static var fileURL: URL {
        LogPolicy.directory(home: FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent(LogPolicy.fileName)
    }

    static func isEnabled(_ level: LogLevel) -> Bool {
        let defaults = UserDefaults.standard
        return LogPolicy.isEnabled(level,
                                   debugLogging: debugLoggingOverride ?? defaults.object(forKey: LogPolicy.debugLoggingKey) as? Bool,
                                   probeLogging: defaults.object(forKey: LogPolicy.probeLoggingKey) as? Bool)
    }

    static func write(_ msg: String) {
        let now = Date()
        queue.async {
            guard let data = "\(now) \(msg)\n".data(using: .utf8) else { return }
            if !file.append(data), let failure = file.failure, !reportedFailure {
                reportedFailure = true
                print("⚠️ diagnostic log disabled: \(failure)")
            }
        }
    }
}

/// Low-frequency diagnostic line (lifecycle, errors). Always written.
func rmDebug(_ msg: String) {
    WandLog.write(msg)
}

/// Per-event diagnostic line (every HID event, every select press). Off unless the
/// `debugLogging` default is true: `defaults write com.wand.app debugLogging -bool true`.
func rmTrace(_ msg: @autoclosure () -> String) {
    guard WandLog.isEnabled(.trace) else { return }
    WandLog.write(msg())
}

/// Hardware probe line (BUG-02 / NEW-01 / NEW-04 / FEAT-07 investigation). Log-only: nothing
/// reads these back. On by default until the on-device probe run is done; `probeLogging` set to
/// false turns it off. Lines written per input event (`LogPolicy.perEventProbePrefixes`) are
/// trace lines instead: only with debug logging on (CX-15).
/// Grep the log with: grep '🔬 probe' ~/Library/Logs/Wand/wand.log
func rmProbe(_ msg: String) {
    guard WandLog.isEnabled(LogPolicy.probeLevel(of: msg)) else { return }
    WandLog.write("🔬 probe \(msg)")
}
