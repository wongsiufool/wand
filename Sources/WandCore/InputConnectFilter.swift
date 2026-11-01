import Foundation

/// NEW-04: whether the first press after a connection is swallowed. The old handler always
/// dropped the first key-down after connect, on the unproven assumption that the connection
/// handshake produces one; no device log has shown such a report, so it is off by default
/// (CX-02). `.enabled` stays for diagnosis, bounded to presses within `window` of the first
/// interface attaching. If a real handshake report turns up, filter that report, not the
/// first press.
public struct InputConnectSwallowPolicy: Equatable {
    public var isEnabled: Bool
    public var window: TimeInterval

    public init(isEnabled: Bool, window: TimeInterval) {
        self.isEnabled = isEnabled
        self.window = window
    }

    public static let enabled = InputConnectSwallowPolicy(isEnabled: true, window: InputTuning.connectSwallowWindow)
    public static let `default` = InputConnectSwallowPolicy.disabled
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
