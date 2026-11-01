import Foundation

/// Monotonic time source shared by every WandCore state machine, so time-dependent logic
/// (double-click windows, dedup windows, volume guards) runs on a virtual clock in tests.
/// Times are seconds on an arbitrary monotonic origin; only differences are meaningful.
public protocol MonotonicClock {
    var now: TimeInterval { get }
}

/// Production clock: system uptime (monotonic, unaffected by wall-clock changes).
public struct SystemClock: MonotonicClock {
    public init() {}
    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Test clock advanced by hand.
public final class ManualClock: MonotonicClock {
    public var now: TimeInterval

    public init(now: TimeInterval = 0) { self.now = now }

    public func advance(by seconds: TimeInterval) { now += seconds }
}

/// The single mach-time conversion (ARCH-07; the two old copies disagreed about a stamp of 0).
/// Contract: a stamp of 0 means "no timestamp" and yields nil, as does a stamp from the future
/// or older than `maxAge`; callers then use the time of the callback.
///
/// Event timestamps (CX-10): IOHIDValue and CGEvent stamps are in mach absolute-time ticks.
/// They are mapped onto the pipeline's `MonotonicClock` by their *age* — how long before
/// "now" the event happened — so double-click and dedup windows measure when the user pressed,
/// not when a busy main thread got round to the callback. A stamp that is missing, in the
/// future, or older than `maxAge` (a different time base, garbage) is not used.
public struct EventTimestampConverter {
    /// Nanoseconds per tick (`mach_timebase_info` numer / denom).
    public let nanosecondsPerTick: Double
    public let maxAge: TimeInterval

    public init(numer: UInt32, denom: UInt32, maxAge: TimeInterval = 5) {
        nanosecondsPerTick = denom == 0 ? 1 : Double(numer) / Double(denom)
        self.maxAge = maxAge
    }

    /// This machine's timebase.
    public static let system: EventTimestampConverter = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return EventTimestampConverter(numer: info.numer, denom: info.denom)
    }()

    /// A stamp in ticks on `SystemClock`, measured against now (nil per the contract above).
    public static func systemTime(ofTicks ticks: UInt64) -> TimeInterval? {
        system.time(ofTicks: ticks, nowTicks: mach_absolute_time(), clockNow: SystemClock().now)
    }

    /// The event's time on the clock, given the clock's `now` and the tick count at that moment;
    /// nil when the stamp cannot be trusted (the caller then uses `now`).
    public func time(ofTicks ticks: UInt64, nowTicks: UInt64, clockNow: TimeInterval) -> TimeInterval? {
        guard ticks != 0, ticks <= nowTicks else { return nil }
        let age = Double(nowTicks - ticks) * nanosecondsPerTick / 1_000_000_000
        guard age <= maxAge else { return nil }
        return clockNow - age
    }
}
