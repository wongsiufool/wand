import Foundation

/// CX-01 option B: a one-off survey of the integer fields of media-key events, to find one that
/// tells the remote's mirror from a keyboard (stateID / pid / flags do not). Rules:
///
/// - Written only at trace level (debug logging on), so it costs nothing in the default log.
/// - The first `limit` events per button and source (remote = consumed, system = passed or
///   re-injected), then it stops by itself.
/// - Only integer field numbers and values; no text of any kind.
public struct MediaKeyFieldSurvey {
    public enum Source: String {
        case remote, system
    }

    /// Field numbers read from each event (`CGEventField` raw values).
    public static let fieldRange = 0...120

    public let limit: Int
    private var counts: [String: Int] = [:]

    public init(limit: Int = 3) {
        self.limit = limit
    }

    public func wants(button: String, source: Source) -> Bool {
        counts[key(button, source), default: 0] < limit
    }

    /// Whether any source of `button` still wants a sample (an undecided event).
    public func wantsAny(button: String) -> Bool {
        wants(button: button, source: .remote) || wants(button: button, source: .system)
    }

    /// The probe line for one event, or nil once this button / source has its samples. Fields
    /// that are zero are left out.
    public mutating func record(button: String, source: Source, fields: [(Int, Int64)]) -> String? {
        let k = key(button, source)
        let n = counts[k, default: 0]
        guard n < limit else { return nil }
        counts[k] = n + 1
        let values = fields.filter { $0.1 != 0 }.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
        return "BUG-01 fields \(button) \(source.rawValue) #\(n + 1): \(values)"
    }

    private func key(_ button: String, _ source: Source) -> String { "\(button)|\(source.rawValue)" }
}
