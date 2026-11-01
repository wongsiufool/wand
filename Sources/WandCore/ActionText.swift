import Foundation

/// A piece of custom text as posted: a run of characters in one text key event, or a newline
/// (posted as a Return key tap, which every text field understands).
public enum ActionTextSegment: Equatable {
    case chunk([UInt16])
    case newline
}

/// Splits custom text into key-event-sized pieces (BUG-08). One key event carrying a long
/// string is cut short by many apps, so text goes out in chunks of at most `maxUnits` UTF-16
/// units. Chunks break only between grapheme clusters (Swift `Character`s), so a surrogate pair,
/// a base letter with its combining marks, or a ZWJ emoji sequence is never split; a single
/// cluster longer than `maxUnits` goes out alone, whole.
public enum ActionTextChunker {
    public static let maxUnits = 20
    /// Longest text posted, in characters (grapheme clusters); the rest is dropped.
    public static let maxCharacters = 4000

    public struct Result: Equatable {
        public let segments: [ActionTextSegment]
        /// Characters dropped beyond `maxCharacters` (0 when nothing was cut).
        public let droppedCharacters: Int
    }

    public static func split(_ text: String, maxUnits: Int = maxUnits,
                             maxCharacters: Int = maxCharacters) -> Result {
        let total = text.count
        let kept = total > maxCharacters ? String(text.prefix(maxCharacters)) : text
        var segments: [ActionTextSegment] = []
        var current: [UInt16] = []
        func flush() {
            if !current.isEmpty { segments.append(.chunk(current)) }
            current = []
        }
        for character in kept {
            // "\r\n" is a single Character, so all three newline spellings become one Return.
            if character == "\n" || character == "\r" || character == "\r\n" {
                flush()
                segments.append(.newline)
                continue
            }
            let units = Array(String(character).utf16)
            if !current.isEmpty && current.count + units.count > maxUnits { flush() }
            current += units
        }
        flush()
        return Result(segments: segments, droppedCharacters: max(0, total - maxCharacters))
    }
}
