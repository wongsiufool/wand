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
