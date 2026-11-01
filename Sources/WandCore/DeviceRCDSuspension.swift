import Foundation

// SEC-03：rcd（com.apple.rcd）暂停状态持久化与恢复。
// Wand suspends rcd (launchctl bootout) so the remote's Bluetooth AVRCP play signal cannot
// launch Music.app. The suspension used to live only in memory, so a crash / kill -9 left rcd
// off until the next login — and the next launch then saw "not loaded", skipped the suspend,
// and never restored it either. The decisions live here; launchctl, the state file, its lock
// and process liveness are the App's (`DeviceRCDSystem` / `DeviceRCDStore`).

/// One running Wand process. `startTime` guards against PID reuse after a crash.
public struct DeviceRCDHolder: Codable, Hashable, CustomStringConvertible {
    public var pid: Int32
    public var startTime: Double?

    public init(pid: Int32, startTime: Double?) {
        self.pid = pid
        self.startTime = startTime
    }

    public var description: String { "pid \(pid)" }
}

/// The persisted fact "rcd was loaded and Wand took it down". It exists from just *before*
/// the bootout (so a crash right after it is still recoverable) until rcd is back.
public struct DeviceRCDRecord: Codable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    /// rcd's state before Wand touched it. A record is only written when it was loaded, so
    /// this is always true today; it is stored so the rule "restore only what Wand suspended"
    /// is explicit in the file and never inferred from rcd's current state.
    public var originallyLoaded: Bool
    /// Wand processes running with rcd suspended. rcd is restored when the last one exits.
    public var holders: [DeviceRCDHolder]

    public init(version: Int = DeviceRCDRecord.currentVersion, originallyLoaded: Bool, holders: [DeviceRCDHolder]) {
        self.version = version
        self.originallyLoaded = originallyLoaded
        self.holders = holders
    }

    /// Parse the state file. The file only ever exists while Wand has rcd suspended, so a file
    /// that cannot be read (truncated by a crash, unknown version) still means "Wand suspended
    /// it": it decodes as a suspension with no live holder, which the next launch restores.
    public static func decode(_ data: Data) -> DeviceRCDRecord {
        if let record = try? JSONDecoder().decode(DeviceRCDRecord.self, from: data),
           record.version == currentVersion {
            return record
        }
        return DeviceRCDRecord(originallyLoaded: true, holders: [])
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}

/// launchctl side of rcd (App: `/bin/launchctl print / bootout / bootstrap`).
public protocol DeviceRCDSystem: AnyObject {
    func isLoaded() -> Bool
    /// `launchctl bootout gui/<uid>/com.apple.rcd`; true on success.
    func suspend() -> Bool
    /// `launchctl bootstrap gui/<uid> …/com.apple.rcd.plist`; true on success.
    func restore() -> Bool
}

/// The shared state file. `update` runs `body` under an exclusive cross-process lock, with the
/// current record (nil when there is none), and persists what `body` leaves in it (nil deletes).
public protocol DeviceRCDStore: AnyObject {
    func update<T>(_ body: (inout DeviceRCDRecord?) -> T) -> T
}

/// Launch / exit decisions for rcd. Rules:
///
/// - **Launch, no record**: rcd loaded → write the record (holder = me), then bootout; bootout
///   failed → drop the record. rcd not loaded → the user (or something else) had it off: leave
///   it alone and write nothing — Wand never enables an rcd it did not disable.
/// - **Launch, record with a live holder** (another Wand is running): join it, no launchctl.
/// - **Launch, record with no live holder** (the last holder crashed / was killed): restore
///   first — unless rcd is already back (re-login) — then suspend afresh as above. If the
///   restore fails even after retries, keep the record and take it over (holders = [me]), so
///   this run's exit, or the next launch, retries; rcd's "not loaded" is then Wand's doing and
///   is never mistaken for the user's choice.
/// - **Exit**: leave the record; if other live holders remain, nothing else. If I was the last,
///   restore (with retries) when rcd is not loaded, delete the record on success, keep it
///   (holders = []) on failure so the next launch retries.
/// - Restores retry `retryDelays.count` more times, re-checking `isLoaded` before each (a
///   bootstrap error for an already-loaded service is success).
public final class DeviceRCDController {
    public enum Outcome: Equatable {
        /// Launch: rcd suspended by this process (after restoring a stale suspension if `recovered`).
        case suspended(recovered: Bool)
        /// Launch: another live Wand already holds the suspension.
        case joined
        /// Launch: rcd was not loaded and no record says Wand did it.
        case leftAlone
        /// Launch: bootout failed.
        case suspendFailed(recovered: Bool)
        /// Launch: a stale suspension could not be restored; it was taken over for a later retry.
        case recoveryFailed
        /// Exit: rcd restored (or found already loaded).
        case restored
        /// Exit: other Wand processes still hold the suspension.
        case stillHeld
        /// Exit: this process held nothing.
        case nothingToDo
        /// Exit: restore failed after retries; the record stays for the next launch.
        case restoreFailed
    }

    public let me: DeviceRCDHolder
    public let retryDelays: [TimeInterval]
    private let system: DeviceRCDSystem
    private let store: DeviceRCDStore
    private let isAlive: (DeviceRCDHolder) -> Bool
    private let sleep: (TimeInterval) -> Void
    public var log: ((String) -> Void)?

    public init(me: DeviceRCDHolder, system: DeviceRCDSystem, store: DeviceRCDStore,
                isAlive: @escaping (DeviceRCDHolder) -> Bool,
                retryDelays: [TimeInterval] = [0.2, 0.5],
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.me = me
        self.system = system
        self.store = store
        self.isAlive = isAlive
        self.retryDelays = retryDelays
        self.sleep = sleep
    }

    @discardableResult
    public func launch() -> Outcome {
        store.update { record -> Outcome in
            var recovered = false
            if var existing = record {
                let live = existing.holders.filter { $0 != me && isAlive($0) }
                if !live.isEmpty {
                    existing.holders = live + [me]
                    record = existing
                    log?("ℹ️ rcd already suspended by another Wand (\(live.map(\.description).joined(separator: ", "))); joining")
                    return .joined
                }
                log?("⚠️ rcd suspension left by a Wand that did not exit cleanly (\(existing.holders.map(\.description).joined(separator: ", "))); restoring first")
                if existing.originallyLoaded && !restoreWithRetries() {
                    existing.holders = [me]
                    record = existing
                    log?("⚠️ could not restore com.apple.rcd; will retry on exit / next launch")
                    return .recoveryFailed
                }
                record = nil
                recovered = true
            }
            guard system.isLoaded() else {
                log?("ℹ️ com.apple.rcd not loaded (disabled outside Wand); leaving it alone")
                return .leftAlone
            }
            // Record first: a crash between bootout and the write must still be recoverable.
            record = DeviceRCDRecord(originallyLoaded: true, holders: [me])
            guard system.suspend() else {
                record = nil
                log?("⚠️ could not suspend com.apple.rcd")
                return .suspendFailed(recovered: recovered)
            }
            log?("🔇 com.apple.rcd suspended (Music won't auto-launch from BT remote)")
            return .suspended(recovered: recovered)
        }
    }

    @discardableResult
    public func exit() -> Outcome {
        store.update { record -> Outcome in
            guard var existing = record, existing.holders.contains(me) else { return .nothingToDo }
            let others = existing.holders.filter { $0 != me && isAlive($0) }
            guard others.isEmpty else {
                existing.holders = others
                record = existing
                log?("ℹ️ other Wand still running (\(others.map(\.description).joined(separator: ", "))); leaving rcd suspended")
                return .stillHeld
            }
            guard existing.originallyLoaded else {
                record = nil
                return .nothingToDo
            }
            if restoreWithRetries() {
                record = nil
                log?("🔊 com.apple.rcd restored")
                return .restored
            }
            existing.holders = []
            record = existing
            log?("⚠️ could not restore com.apple.rcd; the next Wand launch (or next login) will")
            return .restoreFailed
        }
    }

    /// Restore unless already loaded; retry after each delay. True when rcd is loaded at the end.
    private func restoreWithRetries() -> Bool {
        for attempt in 0...retryDelays.count {
            if attempt > 0 { sleep(retryDelays[attempt - 1]) }
            if system.isLoaded() { return true }
            if system.restore() { return true }
            log?("⚠️ launchctl bootstrap com.apple.rcd failed (attempt \(attempt + 1)/\(retryDelays.count + 1))")
        }
        return system.isLoaded()
    }
}
