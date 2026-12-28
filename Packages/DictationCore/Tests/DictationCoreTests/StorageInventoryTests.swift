import DictationCore
import Foundation
import XCTest

/// Verifies the `StorageInventory` audit validator itself: any file in the
/// support directory or key in `UserDefaults` that has no declared entry in
/// the inventory table (name, what it is, deleting button, mode, backup) fails
/// the audit, and wrong POSIX modes fail too.
final class StorageInventoryTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = Self.writableTempBase()
        root = base.appending(path: "inventory-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "OpenRamble.StorageInventoryTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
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

    func testAuditPassesWhenAllFilesAndKeysMatchCatalog() throws {
        let profileURL = root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        try LocalFile.writeOutOfBackup(Data("{}".utf8), to: profileURL)
        let usualStore = UsualVoiceStore(fileURL: root.appending(path: UsualVoiceStore.fileName, directoryHint: .notDirectory))
        try usualStore.save(["mic": UsualVoice(of: Date(timeIntervalSince1970: 1_750_000_000))])
        let offerStore = VoiceOfferStateStore(fileURL: root.appending(path: VoiceOfferStateStore.fileName, directoryHint: .notDirectory))
        try offerStore.save(VoiceOfferState(voice: .init(shownCount: 1)))
        defaults.set(true, forKey: "voiceLockEnabled")
        defaults.set(2, forKey: "voiceGameNextStory")

        let violations = try StorageInventory.audit(
            supportDirectory: root,
            defaults: defaults,
            suiteName: suiteName,
            catalog: StorageInventory.macCatalog,
            checkBackupExclusion: false
        )
        XCTAssertEqual(violations, [])
    }

    func testAuditFailsForUnknownFileUnknownDefaultsKeyAndWrongMode() throws {
        let mystery = root.appending(path: "undecided-cache.json", directoryHint: .notDirectory)
        try Data("secret".utf8).write(to: mystery)
        let looseProfile = root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        try Data("{}".utf8).write(to: looseProfile)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: looseProfile.path)
        defaults.set("oops", forKey: "undecidedDefaultsKey")
        defaults.set(Data(), forKey: UsualVoiceStore.olderKey)

        let violations = try StorageInventory.audit(
            supportDirectory: root,
            defaults: defaults,
            suiteName: suiteName,
            catalog: StorageInventory.macCatalog,
            checkBackupExclusion: false
        )

        XCTAssertTrue(violations.contains { $0.contains("undecided-cache.json") }, "\(violations)")
        XCTAssertTrue(violations.contains { $0.contains("undecidedDefaultsKey") }, "\(violations)")
        XCTAssertTrue(violations.contains { $0.contains("usualVoices") }, "legacy UserDefaults key must be flagged if still present: \(violations)")
        XCTAssertTrue(violations.contains { $0.contains("voice-lock-profile.json") && $0.contains("0600") }, "\(violations)")
    }
}
