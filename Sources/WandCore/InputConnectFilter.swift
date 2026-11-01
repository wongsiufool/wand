import Foundation

/// NEW-04: whether the first press after a connection is swallowed. The old handler always
/// dropped the first key-down after connect, on the unproven assumption that the connection
/// handshake produces one. Until the probe log settles that, the behavior stays on by default,
/// but bounded: only a press within `window` of the first interface attaching is dropped.
public struct InputConnectSwallowPolicy: Equatable {
    public var isEnabled: Bool
    public var window: TimeInterval

    public init(isEnabled: Bool, window: TimeInterval) {
        self.isEnabled = isEnabled
        self.window = window
    }

    public static let `default` = InputConnectSwallowPolicy(isEnabled: true, window: InputTuning.connectSwallowWindow)
    public static let disabled = InputConnectSwallowPolicy(isEnabled: false, window: 0)
}

/// Armed when a connection starts; the first logical press afterwards consumes the arming,
/// swallowed or not, so at most one press per connection is ever dropped.
public final class InputConnectFilter {
    public enum Decision: Equatable {
        /// Not the first press of a connection.
        case notArmed
        case swallow(sinceConnect: TimeInterval)
        case pass(sinceConnect: TimeInterval)
    }

    public var policy: InputConnectSwallowPolicy
    private var connectedAt: TimeInterval?

    public init(policy: InputConnectSwallowPolicy = .default) {
        self.policy = policy
    }

    public func arm(at time: TimeInterval) { connectedAt = time }
    public func disarm() { connectedAt = nil }

    public func firstPress(at time: TimeInterval) -> Decision {
        guard let start = connectedAt else { return .notArmed }
        connectedAt = nil
        let since = time - start
        return policy.isEnabled && since <= policy.window ? .swallow(sinceConnect: since) : .pass(sinceConnect: since)
    }
}
