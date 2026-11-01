import XCTest
import WandCore

final class LogPolicyTests: XCTestCase {
    func testDirectoryIsUnderLibraryLogs() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        XCTAssertEqual(LogPolicy.directory(home: home).path, "/Users/someone/Library/Logs/Wand")
    }

    func testLevelSwitchDefaults() {
        XCTAssertTrue(LogPolicy.isEnabled(.standard, debugLogging: nil, probeLogging: nil))
        XCTAssertTrue(LogPolicy.isEnabled(.probe, debugLogging: nil, probeLogging: nil))
        XCTAssertFalse(LogPolicy.isEnabled(.trace, debugLogging: nil, probeLogging: nil))
    }

    func testLevelSwitchesOverrideDefaults() {
        XCTAssertTrue(LogPolicy.isEnabled(.trace, debugLogging: true, probeLogging: nil))
        XCTAssertFalse(LogPolicy.isEnabled(.probe, debugLogging: nil, probeLogging: false))
        XCTAssertTrue(LogPolicy.isEnabled(.standard, debugLogging: false, probeLogging: false))
    }

    func testRotationThreshold() {
        XCTAssertFalse(LogPolicy.shouldRotate(currentSize: 0, incoming: 100, limit: 10))
        XCTAssertFalse(LogPolicy.shouldRotate(currentSize: 5, incoming: 5, limit: 10))
        XCTAssertTrue(LogPolicy.shouldRotate(currentSize: 5, incoming: 6, limit: 10))
        XCTAssertTrue(LogPolicy.shouldRotate(currentSize: LogPolicy.maxFileBytes, incoming: 1))
    }

    func testCheckVerdicts() {
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 501, currentUID: 501,
                                       linkCount: 1, isDirectory: false, mode: S_IFREG | 0o600), .accept)
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 501, currentUID: 501,
                                       linkCount: 1, isDirectory: false, mode: S_IFREG | 0o644), .fixMode)
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 501, currentUID: 501,
                                       linkCount: 3, isDirectory: true, mode: S_IFDIR | 0o700), .accept)
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 501, currentUID: 501,
                                       linkCount: 3, isDirectory: true, mode: S_IFDIR | 0o755), .fixMode)
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 501, currentUID: 501,
                                       linkCount: 2, isDirectory: false, mode: S_IFREG | 0o600),
                       .reject("has 2 hard links"))
        XCTAssertEqual(LogPolicy.check(isExpectedType: true, ownerUID: 0, currentUID: 501,
                                       linkCount: 1, isDirectory: false, mode: S_IFREG | 0o600),
                       .reject("owned by uid 0, not 501"))
        XCTAssertEqual(LogPolicy.check(isExpectedType: false, ownerUID: 501, currentUID: 501,
                                       linkCount: 1, isDirectory: false, mode: S_IFIFO | 0o600),
                       .reject("not a regular file"))
    }
}

final class RotatingLogFileTests: XCTestCase {
    private var root: URL!
    private var logDir: URL { root.appendingPathComponent("Logs/Wand", isDirectory: true) }
    private var logFile: URL { logDir.appendingPathComponent(LogPolicy.fileName) }
    private var rotatedFile: URL { logDir.appendingPathComponent(LogPolicy.rotatedFileName) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WandLogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func contents(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    func testCreatesDirectoryAndFileWithPrivateModes() throws {
        let log = RotatingLogFile(directory: logDir)
        XCTAssertTrue(log.append(Data("hello\n".utf8)))
        XCTAssertTrue(log.append(Data("world\n".utf8)))
        XCTAssertNil(log.failure)
        XCTAssertEqual(try mode(logDir), 0o700)
        XCTAssertEqual(try mode(logFile), 0o600)
        XCTAssertEqual(try contents(logFile), "hello\nworld\n")
    }

    func testTightensExistingPermissions() throws {
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: logFile.path, contents: Data("old\n".utf8),
                                       attributes: [.posixPermissions: 0o644])
        let log = RotatingLogFile(directory: logDir)
        XCTAssertTrue(log.append(Data("new\n".utf8)))
        XCTAssertEqual(try mode(logDir), 0o700)
        XCTAssertEqual(try mode(logFile), 0o600)
        XCTAssertEqual(try contents(logFile), "old\nnew\n")
    }

    func testRefusesSymlinkedLogFile() throws {
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("victim.txt")
        FileManager.default.createFile(atPath: target.path, contents: Data("keep\n".utf8))
        try FileManager.default.createSymbolicLink(at: logFile, withDestinationURL: target)

        let log = RotatingLogFile(directory: logDir)
        XCTAssertFalse(log.append(Data("injected\n".utf8)))
        XCTAssertNotNil(log.failure)
        XCTAssertEqual(try contents(target), "keep\n")
        // Disabled for good: later lines are dropped without touching the target either.
        XCTAssertFalse(log.append(Data("again\n".utf8)))
        XCTAssertEqual(try contents(target), "keep\n")
    }

    func testRefusesSymlinkedDirectory() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logDir.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: logDir, withDestinationURL: elsewhere)

        let log = RotatingLogFile(directory: logDir)
        XCTAssertFalse(log.append(Data("line\n".utf8)))
        XCTAssertNotNil(log.failure)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    func testRefusesHardLinkedLogFile() throws {
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("victim.txt")
        FileManager.default.createFile(atPath: target.path, contents: Data("keep\n".utf8))
        try FileManager.default.linkItem(at: target, to: logFile)

        let log = RotatingLogFile(directory: logDir)
        XCTAssertFalse(log.append(Data("injected\n".utf8)))
        XCTAssertEqual(try contents(target), "keep\n")
    }

    func testRotatesAtLimitKeepingOneOldFile() throws {
        let log = RotatingLogFile(directory: logDir, limit: 10)
        XCTAssertTrue(log.append(Data("aaaaaa\n".utf8)))   // 7 bytes
        XCTAssertTrue(log.append(Data("bbbbbb\n".utf8)))   // would be 14 → rotate first
        XCTAssertEqual(try contents(rotatedFile), "aaaaaa\n")
        XCTAssertEqual(try contents(logFile), "bbbbbb\n")

        XCTAssertTrue(log.append(Data("cccccc\n".utf8)))   // rotate again: old rotated file is replaced
        XCTAssertEqual(try contents(rotatedFile), "bbbbbb\n")
        XCTAssertEqual(try contents(logFile), "cccccc\n")
        XCTAssertEqual(try mode(logFile), 0o600)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: logDir.path)),
                       [LogPolicy.fileName, LogPolicy.rotatedFileName])
    }

    func testExistingSizeCountsTowardTheLimit() throws {
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logFile.path, contents: Data("123456789\n".utf8))
        let log = RotatingLogFile(directory: logDir, limit: 12)
        XCTAssertTrue(log.append(Data("xyz\n".utf8)))
        XCTAssertEqual(try contents(rotatedFile), "123456789\n")
        XCTAssertEqual(try contents(logFile), "xyz\n")
    }

    func testRotationReplacesSymlinkAtRotatedNameWithoutFollowingIt() throws {
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("victim.txt")
        FileManager.default.createFile(atPath: target.path, contents: Data("keep\n".utf8))
        try FileManager.default.createSymbolicLink(at: rotatedFile, withDestinationURL: target)

        let log = RotatingLogFile(directory: logDir, limit: 10)
        XCTAssertTrue(log.append(Data("aaaaaa\n".utf8)))
        XCTAssertTrue(log.append(Data("bbbbbb\n".utf8)))
        XCTAssertEqual(try contents(target), "keep\n")
        XCTAssertEqual(try contents(rotatedFile), "aaaaaa\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: rotatedFile.path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular)
    }

    func testLiveFileDeletedFromOutsideIsRecreatedOnRotation() throws {
        let log = RotatingLogFile(directory: logDir, limit: 10)
        XCTAssertTrue(log.append(Data("aaaaaa\n".utf8)))
        try FileManager.default.removeItem(at: logFile)
        XCTAssertTrue(log.append(Data("bbbbbb\n".utf8)))
        XCTAssertNil(log.failure)
        XCTAssertEqual(try contents(logFile), "bbbbbb\n")
    }
}
