import DictationCore
import Foundation
import XCTest

final class PrivateFilePermissionsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = Self.writableTempBase()
        root = base.appending(path: "private-perms-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private static func writableTempBase() -> URL {
        if let env = ProcessInfo.processInfo.environment["TMPDIR"],
           !env.isEmpty,
           FileManager.default.isWritableFile(atPath: env) {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var copy = url
        copy.removeAllCachedResourceValues()
        return try copy.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    /// As an earlier version left it. `isExcludedFromBackup = false` doesn't do here: macOS
    /// carries it out a moment later, and takes the mark off again that Ramble has just set.
    private func letIntoBackup(_ url: URL) {
        #if canImport(Darwin)
        XCTAssertEqual(removexattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", 0), 0)
        #endif
    }

    func testVoiceLockProfileStoreWrites0600ExcludedAndTightensExistingFile() throws {
        let url = root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        let store = VoiceLockProfileStore(fileURL: url)
        let embedding = (0..<256).map { i in i == 0 ? Float(1) : Float(0) }
        let profile = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: 12.0,
            sampleCount: 1,
            enrolledDeviceUID: "mic-1"
        )

        try store.replaceAll(with: profile)
        XCTAssertEqual(try posixMode(of: url), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(url))

        // Simulate a legacy file written with 0644 and not excluded from backup.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: url.path)
        letIntoBackup(url)
        XCTAssertEqual(try posixMode(of: url), 0o644)

        // Loading an existing file tightens rights and backup exclusion immediately.
        XCTAssertNotNil(store.load())
        XCTAssertEqual(try posixMode(of: url), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(url))
    }

    func testVoiceCleanerOwnerStoreWrites0600ExcludedAndTightensExistingFile() throws {
        let url = root.appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        let store = VoiceCleanerOwnerStore(fileURL: url)
        let profile = VoiceLockProfile(
            embedding: (0..<256).map { i in i == 0 ? Float(1) : Float(0) },
            enrolledSeconds: 12.0,
            sampleCount: 1,
            enrolledDeviceUID: "mic-1"
        )
        let owner = try XCTUnwrap(VoiceCleanerOwner(
            embedding: Array(repeating: 0.1, count: VoiceCleanerOwner.dimension),
            of: profile
        ))

        try store.save(owner)
        XCTAssertEqual(try posixMode(of: url), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(url))

        // Simulate legacy permissions and backup flag.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: url.path)
        letIntoBackup(url)

        XCTAssertNotNil(store.load())
        XCTAssertEqual(try posixMode(of: url), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(url))
    }

    func testHardenPrivateDirectoryEnforces0700And0600WithoutCreatingAbsentDir() throws {
        let absent = root.appending(path: "LipSums-absent", directoryHint: .isDirectory)
        LocalFile.hardenPrivateDirectoryContents(at: absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))

        let dir = root.appending(path: "LipSums", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: dir.path)
        let file = dir.appending(path: "camera_offsets.orso", directoryHint: .notDirectory)
        try Data("ORSO".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: file.path)

        LocalFile.hardenPrivateDirectoryContents(at: dir)
        XCTAssertEqual(try posixMode(of: dir), 0o700)
        XCTAssertTrue(try isExcludedFromBackup(dir))
        XCTAssertEqual(try posixMode(of: file), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(file))
    }
}
