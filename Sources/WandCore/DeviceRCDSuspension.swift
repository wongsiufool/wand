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

/// The persisted fact "rcd was loaded and Wand took it down". It is on disk before the bootout
/// starts (so a kill during or right after it is still recoverable) until rcd is confirmed back.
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

/// What `launchctl print gui/<uid>/com.apple.rcd` says. Only `.notFound` (exit 113, "Could not
/// find service") is evidence that rcd is off; any other failure says nothing about rcd.
public enum DeviceRCDLoadState: Equatable, CustomStringConvertible {
    case loaded
    case notFound
    case queryFailed(String)

    public var description: String {
        switch self {
        case .loaded: return "loaded"
        case .notFound: return "not loaded"
        case .queryFailed(let why): return "query failed (\(why))"
        }
    }
}

/// launchctl side of rcd (App: `/bin/launchctl print / bootout / bootstrap`).
public protocol DeviceRCDSystem: AnyObject {
    func loadState() -> DeviceRCDLoadState
    /// `launchctl bootout gui/<uid>/com.apple.rcd`; true on success.
    func suspend() -> Bool
    /// `launchctl bootstrap gui/<uid> …/com.apple.rcd.plist`; true when the command succeeded
    /// (which does not yet mean rcd is loaded — the controller checks).
    func restore() -> Bool
}

public enum DeviceRCDStoreError: Error, Equatable, CustomStringConvertible {
    case lock(String)
    case read(String)
    case write(String)

    public var description: String {
        switch self {
        case .lock(let why): return "lock: \(why)"
        case .read(let why): return "read: \(why)"
        case .write(let why): return "write: \(why)"
        }
    }
}

/// The shared state file. Every call of the controller happens inside `withLock`.
public protocol DeviceRCDStore: AnyObject {
    /// Run `body` holding the exclusive cross-process lock; throws `.lock` when it cannot be taken.
    func withLock<T>(_ body: () throws -> T) throws -> T
    /// The record on disk; nil when there is no file. Throws `.read` when a file exists but
    /// cannot be read (a file that reads but does not parse is a stale suspension, see `decode`).
    func read() throws -> DeviceRCDRecord?
    /// Persist `record` (nil deletes the file); throws `.write` unless it is on disk on return.
    func write(_ record: DeviceRCDRecord?) throws
}

/// Launch / exit decisions for rcd. Rules:
///
/// - **No reliable shared state** (lock, read or write fails): never start a new suspension —
///   Wand would otherwise hold rcd down with nothing on disk saying so.
/// - **Launch, no record**: rcd loaded → persist the record (holder = me) and only then bootout;
///   bootout failed → drop the record. rcd not found (re-checked after a short settle, since it
///   can still be coming back from a bootstrap) → the user (or something else) had it off:
///   leave it alone and write nothing — Wand never enables an rcd it did not disable. The query
///   itself failing proves nothing: no suspension this run.
/// - **Launch, record with a live holder** (another Wand is running): join it once the new
///   holder list is on disk, no launchctl.
/// - **Launch, record with no live holder** (the last holder crashed / was killed / its restore
///   was not confirmed): restore first — unless rcd is already back (re-login) — then suspend
///   afresh as above. If the restore cannot be confirmed even after retries, keep the record and
///   take it over (holders = [me]), so this run's exit, or the next launch, retries; rcd's "not
///   loaded" is then Wand's doing and is never mistaken for the user's choice.
/// - **Exit**: if other live holders remain, leave rcd suspended. If I was the last, restore and
///   delete the record only once rcd is confirmed loaded; otherwise keep it (holders = []) so
///   the next launch retries.
/// - A restore is confirmed by `loadState() == .loaded`, polled for `confirmDelays` after each
///   bootstrap; a bootstrap is retried `retryDelays.count` more times.
public final class DeviceRCDController {
    public enum Outcome: Equatable {
        /// Launch: rcd suspended by this process (after restoring a stale suspension if `recovered`).
        case suspended(recovered: Bool)
        /// Launch: another live Wand already holds the suspension.
        case joined
        /// Launch: rcd was not loaded and no record says Wand did it.
        case leftAlone
        /// Launch: launchctl could not say whether rcd is loaded; nothing done.
        case queryFailed
        /// Launch: bootout failed.
        case suspendFailed(recovered: Bool)
        /// Launch: a stale suspension could not be restored; it was taken over for a later retry.
        case recoveryFailed
        /// Launch / exit: the state file could not be locked, read or written; no new suspension.
        case storeFailed(DeviceRCDStoreError)
        /// Exit: rcd restored (or found already loaded).
        case restored
        /// Exit: other Wand processes still hold the suspension.
        case stillHeld
        /// Exit: this process held nothing.
        case nothingToDo
        /// Exit: restore not confirmed after retries; the record stays for the next launch.
        case restoreFailed
    }

    public let me: DeviceRCDHolder
    public let retryDelays: [TimeInterval]
    public let confirmDelays: [TimeInterval]
    public let absentRecheckDelays: [TimeInterval]
    private let system: DeviceRCDSystem
    private let store: DeviceRCDStore
    private let isAlive: (DeviceRCDHolder) -> Bool
    private let sleep: (TimeInterval) -> Void
    public var log: ((String) -> Void)?

    public init(me: DeviceRCDHolder, system: DeviceRCDSystem, store: DeviceRCDStore,
                isAlive: @escaping (DeviceRCDHolder) -> Bool,
                retryDelays: [TimeInterval] = [0.2, 0.5],
                confirmDelays: [TimeInterval] = [0.1, 0.2, 0.4, 0.8],
                absentRecheckDelays: [TimeInterval] = [0.3, 0.7],
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.me = me
        self.system = system
        self.store = store
        self.isAlive = isAlive
        self.retryDelays = retryDelays
        self.confirmDelays = confirmDelays
        self.absentRecheckDelays = absentRecheckDelays
        self.sleep = sleep
    }

    @discardableResult
    public func launch() -> Outcome {
        transaction { try launchLocked() }
    }

    @discardableResult
    public func exit() -> Outcome {
        transaction { try exitLocked() }
    }

    private func transaction(_ body: () throws -> Outcome) -> Outcome {
        do {
            return try store.withLock(body)
        } catch let error as DeviceRCDStoreError {
            log?("⚠️ rcd state file unavailable (\(error)); not touching com.apple.rcd")
            return .storeFailed(error)
        } catch {
            log?("⚠️ rcd state file unavailable (\(error)); not touching com.apple.rcd")
            return .storeFailed(.read("\(error)"))
        }
    }

    private func launchLocked() throws -> Outcome {
        var recovered = false
        if var existing = try store.read() {
            let live = existing.holders.filter { $0 != me && isAlive($0) }
            if !live.isEmpty {
                existing.holders = live + [me]
                try store.write(existing)
                log?("ℹ️ rcd already suspended by another Wand (\(live.map(\.description).joined(separator: ", "))); joining")
                return .joined
            }
            log?("⚠️ rcd suspension left by a Wand that did not exit cleanly (\(existing.holders.map(\.description).joined(separator: ", "))); restoring first")
            if existing.originallyLoaded && !restoreConfirmed() {
                existing.holders = [me]
                try store.write(existing)
                log?("⚠️ could not restore com.apple.rcd; will retry on exit / next launch")
                return .recoveryFailed
            }
            try store.write(nil)
            recovered = true
        }
        switch loadStateSettled() {
        case .loaded:
            break
        case .notFound:
            log?("ℹ️ com.apple.rcd not loaded (disabled outside Wand); leaving it alone")
            return .leftAlone
        case .queryFailed(let why):
            log?("⚠️ cannot tell whether com.apple.rcd is loaded (\(why)); not suspending it this run")
            return .queryFailed
        }
        // The record is on disk before bootout: a kill during or right after it stays recoverable.
        try store.write(DeviceRCDRecord(originallyLoaded: true, holders: [me]))
        guard system.suspend() else {
            log?("⚠️ could not suspend com.apple.rcd")
            do { try store.write(nil) } catch {
                // Harmless: the record names me with rcd loaded; my exit (or the next launch) drops it.
                log?("⚠️ could not drop the rcd record (\(error))")
            }
            return .suspendFailed(recovered: recovered)
        }
        log?("🔇 com.apple.rcd suspended (Music won't auto-launch from BT remote)")
        return .suspended(recovered: recovered)
    }

    private func exitLocked() throws -> Outcome {
        guard var existing = try store.read(), existing.holders.contains(me) else { return .nothingToDo }
        let others = existing.holders.filter { $0 != me && isAlive($0) }
        guard others.isEmpty else {
            existing.holders = others
            try store.write(existing)
            log?("ℹ️ other Wand still running (\(others.map(\.description).joined(separator: ", "))); leaving rcd suspended")
            return .stillHeld
        }
        guard existing.originallyLoaded else {
            try store.write(nil)
            return .nothingToDo
        }
        if restoreConfirmed() {
            try store.write(nil)
            log?("🔊 com.apple.rcd restored")
            return .restored
        }
        existing.holders = []
        try store.write(existing)
        log?("⚠️ could not confirm com.apple.rcd restored; the next Wand launch (or next login) will retry")
        return .restoreFailed
    }

    /// rcd's state, re-checked after `absentRecheckDelays` while launchctl says "not found"
    /// (it may still be coming back from another Wand's bootstrap).
    private func loadStateSettled() -> DeviceRCDLoadState {
        var state = system.loadState()
        for delay in absentRecheckDelays where state == .notFound {
            sleep(delay)
            state = system.loadState()
        }
        return state
    }

    /// Restore unless already loaded; after each bootstrap poll `loadState` for `confirmDelays`,
    /// then retry. True only when launchctl reports rcd loaded.
    private func restoreConfirmed() -> Bool {
        for attempt in 0...retryDelays.count {
            if attempt > 0 { sleep(retryDelays[attempt - 1]) }
            if system.loadState() == .loaded { return true }
            let ok = system.restore()
            if !ok {
                log?("⚠️ launchctl bootstrap com.apple.rcd failed (attempt \(attempt + 1)/\(retryDelays.count + 1))")
            }
            var state = system.loadState()
            for delay in confirmDelays where state != .loaded && ok {
                sleep(delay)
                state = system.loadState()
            }
            if state == .loaded { return true }
            if ok {
                log?("⚠️ launchctl bootstrap com.apple.rcd succeeded but rcd is \(state) (attempt \(attempt + 1)/\(retryDelays.count + 1))")
            }
        }
        return false
    }
}
