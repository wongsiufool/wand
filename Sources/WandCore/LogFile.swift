import Foundation

/// Which kind of line is being logged; decides whether it is written at all (SEC-02).
public enum LogLevel: Equatable, CaseIterable {
    /// Lifecycle, errors and other low-frequency lines. Always written.
    case standard
    /// Hardware probe lines (`🔬 probe`). On unless `probeLogging` is explicitly false, because
    /// the on-device probe run has not happened yet.
    case probe
    /// Per-event lines (every HID event, every select press). Off unless `debugLogging` is true.
    case trace
}

/// File locations, permissions, size limit and level switches for the diagnostic log
/// (SEC-02 / NEW-24). Pure decisions; `RotatingLogFile` applies them.
public enum LogPolicy {
    public static let fileName = "wand.log"
    /// The single rotated file kept next to the live one.
    public static let rotatedFileName = "wand.log.1"
    public static let maxFileBytes: Int64 = 5 * 1024 * 1024
    public static let directoryMode: mode_t = 0o700
    public static let fileMode: mode_t = 0o600
    /// UserDefaults key enabling `.trace` lines.
    public static let debugLoggingKey = "debugLogging"
    /// UserDefaults key that can turn `.probe` lines off.
    public static let probeLoggingKey = "probeLogging"

    /// `~/Library/Logs/Wand` for the given home directory.
    public static func directory(home: URL) -> URL {
        home.appendingPathComponent("Library/Logs/Wand", isDirectory: true)
    }

    /// Whether a line of `level` is written; `nil` means the switch was never set.
    public static func isEnabled(_ level: LogLevel, debugLogging: Bool?, probeLogging: Bool?) -> Bool {
        switch level {
        case .standard: return true
        case .probe: return probeLogging ?? true
        case .trace: return debugLogging ?? false
        }
    }

    /// Probe lines written once per input event (every media key, every mirrored report, the
    /// field survey). They are trace lines: written only with debug logging on (CX-15). Device
    /// summaries, connects, seize results and session starts stay probe lines.
    public static let perEventProbePrefixes = ["BUG-01 media ", "BUG-01 tap ", "BUG-01 fields ",
                                               "NEW-06 mirror ", "BUG-09 unknown "]

    /// The level a probe line is written at.
    public static func probeLevel(of message: String) -> LogLevel {
        perEventProbePrefixes.contains { message.hasPrefix($0) } ? .trace : .probe
    }

    /// SEC-02: what an hour of default use may add to the log.
    public static let hourlyByteBudget = 1024 * 1024

    /// Whether the live file must be rotated before appending `incoming` bytes. An empty file
    /// never rotates, so a single line larger than the limit is still written once.
    public static func shouldRotate(currentSize: Int64, incoming: Int, limit: Int64 = maxFileBytes) -> Bool {
        currentSize > 0 && currentSize + Int64(incoming) > limit
    }

    public enum Verdict: Equatable {
        case accept
        /// Usable, but its permission bits must be reset to the expected mode first.
        case fixMode
        case reject(String)
    }

    /// Decide whether an already-open log directory or file (from `fstat`) may be used: it must
    /// be the expected type, owned by the current user and, for files, not hard-linked elsewhere.
    public static func check(isExpectedType: Bool, ownerUID: uid_t, currentUID: uid_t,
                             linkCount: Int, isDirectory: Bool, mode: mode_t) -> Verdict {
        guard isExpectedType else { return .reject(isDirectory ? "not a directory" : "not a regular file") }
        guard ownerUID == currentUID else { return .reject("owned by uid \(ownerUID), not \(currentUID)") }
        if !isDirectory && linkCount != 1 { return .reject("has \(linkCount) hard links") }
        let expected = isDirectory ? directoryMode : fileMode
        return mode & 0o7777 == expected ? .accept : .fixMode
    }
}

/// Append-only log file with a size cap and one rotated file. Not thread-safe: the app calls it
/// from a single serial queue.
///
/// Created safely (NEW-24): the directory is opened with `O_NOFOLLOW | O_DIRECTORY` and the file
/// with `openat(..., O_NOFOLLOW | O_CREAT)` relative to it, so a symlink planted at either path is
/// refused instead of followed. Both are checked with `fstat` after opening (type, owner, hard
/// links) and their modes are forced to 0700 / 0600. Any failure disables logging for the rest of
/// the process; write errors (e.g. disk full) drop the line.
public final class RotatingLogFile {
    public let directory: URL
    private let limit: Int64
    private var dirFD: Int32 = -1
    private var fileFD: Int32 = -1
    private var size: Int64 = 0
    /// Why logging was disabled, if it was.
    public private(set) var failure: String?

    public init(directory: URL, limit: Int64 = LogPolicy.maxFileBytes) {
        self.directory = directory
        self.limit = limit
    }

    deinit { close() }

    /// Append `data` as one unit. Returns false if the line was dropped.
    @discardableResult
    public func append(_ data: Data) -> Bool {
        guard failure == nil else { return false }
        if fileFD < 0 && !open() { return false }
        if LogPolicy.shouldRotate(currentSize: size, incoming: data.count, limit: limit) && !rotate() {
            return false
        }
        let written = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fileFD, base + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += n
            }
            return offset
        }
        size += Int64(written)
        return written == data.count
    }

    public func close() {
        if fileFD >= 0 { Darwin.close(fileFD); fileFD = -1 }
        if dirFD >= 0 { Darwin.close(dirFD); dirFD = -1 }
    }

    private func open() -> Bool {
        if dirFD < 0 {
            guard let fd = openDirectory() else { return false }
            dirFD = fd
        }
        let fd = openat(dirFD, LogPolicy.fileName,
                        O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, LogPolicy.fileMode)
        guard fd >= 0 else { return fail("open \(LogPolicy.fileName): \(String(cString: strerror(errno)))") }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return fail("fstat \(LogPolicy.fileName): \(String(cString: strerror(errno)))")
        }
        switch LogPolicy.check(isExpectedType: st.st_mode & S_IFMT == S_IFREG, ownerUID: st.st_uid,
                               currentUID: getuid(), linkCount: Int(st.st_nlink), isDirectory: false,
                               mode: st.st_mode) {
        case .accept:
            break
        case .fixMode:
            guard fchmod(fd, LogPolicy.fileMode) == 0 else {
                Darwin.close(fd)
                return fail("chmod \(LogPolicy.fileName): \(String(cString: strerror(errno)))")
            }
        case .reject(let reason):
            Darwin.close(fd)
            return fail("\(LogPolicy.fileName) \(reason)")
        }
        fileFD = fd
        size = Int64(st.st_size)
        return true
    }

    /// Create the directory (0700) if needed and open it without following a symlink.
    private func openDirectory() -> Int32? {
        let path = directory.path
        if mkdir(path, LogPolicy.directoryMode) != 0 && errno == ENOENT {
            // Parent missing (no ~/Library/Logs yet): create it, then the leaf with our mode.
            try? FileManager.default.createDirectory(at: directory.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            _ = mkdir(path, LogPolicy.directoryMode)
        }
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            _ = fail("open directory \(path): \(String(cString: strerror(errno)))")
            return nil
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            _ = fail("fstat directory \(path): \(String(cString: strerror(errno)))")
            return nil
        }
        switch LogPolicy.check(isExpectedType: st.st_mode & S_IFMT == S_IFDIR, ownerUID: st.st_uid,
                               currentUID: getuid(), linkCount: Int(st.st_nlink), isDirectory: true,
                               mode: st.st_mode) {
        case .accept:
            return fd
        case .fixMode:
            if fchmod(fd, LogPolicy.directoryMode) == 0 { return fd }
            Darwin.close(fd)
            _ = fail("chmod directory \(path): \(String(cString: strerror(errno)))")
            return nil
        case .reject(let reason):
            Darwin.close(fd)
            _ = fail("directory \(path) \(reason)")
            return nil
        }
    }

    /// Replace the rotated file with the live one and start a new live file. `renameat` acts on
    /// directory entries, so a symlink planted at the rotated name is replaced, not followed.
    private func rotate() -> Bool {
        Darwin.close(fileFD)
        fileFD = -1
        // ENOENT: the live file was deleted from outside; just start a new one.
        guard renameat(dirFD, LogPolicy.fileName, dirFD, LogPolicy.rotatedFileName) == 0 || errno == ENOENT else {
            return fail("rotate: \(String(cString: strerror(errno)))")
        }
        return open()
    }

    private func fail(_ reason: String) -> Bool {
        failure = reason
        close()
        return false
    }
}
