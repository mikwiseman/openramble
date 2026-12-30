import DictationCore
import Foundation
import XCTest

/// What is learned about a person lies in private files, moves there once, and is
/// deleted when he says so: all of it, nothing else, and nothing that came later.
final class PrivacyStoresAndDeletionTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // On macOS the enumerator can return /private/var for a TMPDIR
        // under /var. Make the fixture use the same directory spelling.
        let resolved = try XCTUnwrap(realpath(Self.writableTempBase().path, nil))
        defer { free(resolved) }
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        root = base.appending(path: "privacy-holes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "OpenRamble.PrivacyStoresTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let root {
            for file in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) ?? .init() {
                if let file = file as? URL { try? lock(file, isOn: false) }
            }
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

    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    private func basis(_ index: Int, jitter: Float = 0) -> [Float] {
        var vector = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        vector[index] = 1
        if jitter != 0 {
            vector[(index + 1) % vector.count] = jitter
        }
        return SpeakerClustering.l2Normalize(vector) ?? vector
    }

    // MARK: - 1. PrivateJSONStore + one-time UserDefaults migration

    func testUsualVoiceStoreMigratesOnceFromUserDefaultsTo0600FileAndRemovesKey() throws {
        let sampleDate = Date(timeIntervalSince1970: 1_750_000_000)
        var usual = UsualVoice(of: sampleDate)
        let voice = LeadingEarSource.Voice(
            mark: [],
            lock: Array(repeating: [Float(0.6), Float(0.75), Float(-12), Float(1)], count: 20).flatMap { $0 }
        )
        for _ in 0..<3 { usual.hear(voice, of: sampleDate) }
        let legacyMap: [String: UsualVoice] = ["BuiltInMic": usual]
        defaults.set(try JSONEncoder().encode(legacyMap), forKey: UsualVoiceStore.olderKey)

        let url = root.appending(path: UsualVoiceStore.fileName, directoryHint: .notDirectory)
        let store = UsualVoiceStore(fileURL: url, defaults: defaults)

        let migrated = store.load()
        XCTAssertEqual(migrated["BuiltInMic"]?.isProven(for: sampleDate), true)
        XCTAssertNil(defaults.object(forKey: UsualVoiceStore.olderKey), "legacy key must be removed after migration")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try posixMode(of: url), 0o600)

        // Subsequent loads read from disk without recreating the UserDefaults key.
        let reloaded = store.load()
        XCTAssertEqual(reloaded, migrated)
        XCTAssertNil(defaults.object(forKey: UsualVoiceStore.olderKey))
    }

    func testVoiceOfferStateStoreMigratesOnceSaves0600AndClearsCleanly() throws {
        let shownAt = Date(timeIntervalSince1970: 1_750_100_000)
        var legacy = VoiceOfferState()
        legacy.recordShown(.voice, at: shownAt)
        legacy.voice.notNowCount += 1
        defaults.set(try JSONEncoder().encode(legacy), forKey: VoiceOfferStateStore.olderKey)

        let url = root.appending(path: VoiceOfferStateStore.fileName, directoryHint: .notDirectory)
        let store = VoiceOfferStateStore(fileURL: url, defaults: defaults)

        let loaded = store.load()
        XCTAssertEqual(loaded, legacy)
        XCTAssertNil(defaults.object(forKey: VoiceOfferStateStore.olderKey))
        XCTAssertEqual(try posixMode(of: url), 0o600)

        var updated = loaded
        updated.recordShown(.whisper, at: shownAt.addingTimeInterval(90_000))
        try store.save(updated)
        XCTAssertEqual(store.load(), updated)
        XCTAssertEqual(try posixMode(of: url), 0o600)

        try store.save(VoiceOfferState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(store.load(), VoiceOfferState())
    }

    /// The disk refuses at first. What is counted after that must not lose against the old key.
    func testAFailedMoveKeepsTheKeyUntilTheFileIsWritten() throws {
        let url = root.appending(path: "blocked-store.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var older = VoiceOfferState()
        older.recordShown(.voice, at: Date(timeIntervalSince1970: 1_750_200_000))
        defaults.set(try JSONEncoder().encode(older), forKey: VoiceOfferStateStore.olderKey)

        let store = VoiceOfferStateStore(fileURL: url, defaults: defaults)
        XCTAssertEqual(store.load(), older, "what is known is used all the same")
        XCTAssertNotNil(defaults.data(forKey: VoiceOfferStateStore.olderKey))

        try FileManager.default.removeItem(at: url)
        var newer = older
        newer.voice.notNowCount += 1
        try store.save(newer)
        XCTAssertNil(defaults.object(forKey: VoiceOfferStateStore.olderKey))
        XCTAssertEqual(store.load(), newer)
    }

    func testAbsentStoreCreatesNoEmptyFileOnDisk() throws {
        let url = root.appending(path: VoiceOfferStateStore.fileName, directoryHint: .notDirectory)
        let store = VoiceOfferStateStore(fileURL: url, defaults: defaults)
        XCTAssertEqual(store.load(), VoiceOfferState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - 2. LocalFile tree hardening & manual folder backup helper

    func testHardenPrivateTreeEnforces0700And0600RecursivelyWithoutCreatingAbsentDir() throws {
        let absent = root.appending(path: "Personal-absent", directoryHint: .isDirectory)
        XCTAssertTrue(LocalFile.hardenPrivateTree(at: absent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))

        let personal = root.appending(path: "Personal", directoryHint: .isDirectory)
        let version = personal.appending(path: "abcdef123456", directoryHint: .isDirectory)
        let unfinished = personal.appending(path: "unfinished", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)
        let note = personal.appending(path: "voice.json", directoryHint: .notDirectory)
        let weights = version.appending(path: "voice.gguf", directoryHint: .notDirectory)
        let checked = version.appending(path: ".checked.json", directoryHint: .notDirectory)
        let staging = unfinished.appending(path: "voice.gguf", directoryHint: .notDirectory)
        for file in [note, weights, checked, staging] {
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: file.path)
        }
        for dir in [personal, version, unfinished] {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: dir.path)
        }

        _ = LocalFile.hardenPrivateTree(at: personal)

        for dir in [personal, version, unfinished] {
            XCTAssertEqual(try posixMode(of: dir), 0o700, dir.path)
        }
        for file in [note, weights, checked, staging] {
            XCTAssertEqual(try posixMode(of: file), 0o600, file.path)
        }
    }

    func testExcludeDirectoryFromBackupPreservesExistingPermissionsAndNeverCreatesDir() throws {
        let absent = root.appending(path: "SecondEar-absent", directoryHint: .isDirectory)
        XCTAssertTrue(LocalFile.excludeDirectoryFromBackup(at: absent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))

        let manual = root.appending(path: "SecondEar", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: manual, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: manual.path)
        _ = LocalFile.excludeDirectoryFromBackup(at: manual)
        XCTAssertEqual(try posixMode(of: manual), 0o755, "manual folder permissions are not altered")
    }

    // MARK: - 3. Older versions, and other people

    /// Back to an older version and forward again: what that one counted is newer.
    func testAKeyThatAnOlderVersionWroteLaterWinsOverTheFile() throws {
        let store = VoiceOfferStateStore(fileURL: root.appending(path: VoiceOfferStateStore.fileName), defaults: defaults)
        var before = VoiceOfferState()
        before.recordShown(.voice, at: Date(timeIntervalSince1970: 1_750_000_000))
        try store.save(before)
        var later = before
        later.recordShown(.voice, at: Date(timeIntervalSince1970: 1_750_100_000))
        defaults.set(try JSONEncoder().encode(later), forKey: VoiceOfferStateStore.olderKey)

        XCTAssertEqual(store.load(), later)
        XCTAssertEqual(store.load(), later, "and the second start finds the same")
        XCTAssertNil(defaults.object(forKey: VoiceOfferStateStore.olderKey))
    }

    func testAKeyThatCannotBeReadLosesNothingOfTheFile() throws {
        let store = VoiceOfferStateStore(fileURL: root.appending(path: VoiceOfferStateStore.fileName), defaults: defaults)
        var known = VoiceOfferState()
        known.recordShown(.voice, at: Date(timeIntervalSince1970: 1_750_000_000))
        try store.save(known)
        defaults.set("no JSON", forKey: VoiceOfferStateStore.olderKey)
        XCTAssertEqual(store.load(), known)
        XCTAssertNil(defaults.object(forKey: VoiceOfferStateStore.olderKey))
    }

    /// Other people's voices stay where the file can't be read.
    func testADamagedFileOfVoicesIsNotDeletedWithOneVoice() throws {
        let url = root.appending(path: "voiceprints.json")
        try Data("half a file".utf8).write(to: url)
        XCTAssertEqual(try VoiceprintStore(fileURL: url).delete(id: UUID()), [])
        XCTAssertTrue(exists(url))
    }

    // MARK: - 4. Deleting for good

    private var note: PendingDeletionStore {
        PendingDeletionStore(fileURL: root.appending(path: PendingDeletionStore.fileName))
    }

    private func file(_ name: String, _ text: String = "x") throws -> URL {
        let url = root.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try LocalFile.writeOutOfBackup(Data(text.utf8), to: url)
        return url
    }

    private func text(_ url: URL) throws -> String { String(decoding: try LocalFile.read(url), as: UTF8.self) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Locked in the Finder, a file can't be deleted.
    private func lock(_ files: URL..., isOn: Bool = true) throws {
        for file in files { try FileManager.default.setAttributes([.immutable: isOn], ofItemAtPath: file.path) }
    }

    @discardableResult
    private func press(_ scope: DeletionScope = .forgetMyVoice, _ files: [URL] = [], folders: [URL] = []) -> Bool {
        PendingDeletionRunner.execute(scope, files: files, folders: folders, store: note)
    }

    private func outcome(
        stuck: Set<DeletionScope> = [], unclear: Set<DeletionScope> = []
    ) -> PendingDeletionRunner.Outcome {
        var outcome = PendingDeletionRunner.Outcome()
        outcome.stuck = stuck
        outcome.unclear = unclear
        return outcome
    }

    func testAButtonDeletesFilesAndFoldersAndLeavesNoNote() throws {
        let voice = try file("voice.json"), lips = try file("LipSums/deep/cam.eyes.e1")
        let leftover = try file(".voice.json.tmp.\(UUID().uuidString)"), other = try file("other.json")
        XCTAssertTrue(press(.forgetMyVoice, [voice], folders: [root.appending(path: "LipSums")]))
        XCTAssertFalse(exists(voice))
        XCTAssertFalse(exists(leftover), "what a killed writer left holds the same")
        XCTAssertFalse(exists(lips.deletingLastPathComponent().deletingLastPathComponent()))
        XCTAssertTrue(exists(other))
        XCTAssertFalse(exists(note.fileURL))
    }

    func testWhatCouldNotBeDeletedIsNotedAsThisVeryFileAndGoesAtTheNextStart() throws {
        let voice = try file("voice.json"), sample = try file("Samples/sample.json")
        try lock(sample)
        XCTAssertFalse(press(.forgetMyVoice, [voice], folders: [sample.deletingLastPathComponent()]))
        XCTAssertFalse(exists(voice), "one that is stuck stops nothing else")
        XCTAssertEqual(note.load(), [PendingDeletionJob(scope: .forgetMyVoice, files: [try XCTUnwrap(FileMark(sample))])])
        XCTAssertEqual(try posixMode(of: note.fileURL), 0o600)
        XCTAssertEqual(PendingDeletionRunner.finish(store: note), outcome(stuck: [.forgetMyVoice]), "it is still locked")

        try lock(sample, isOn: false)
        let new = try file("Samples/new.json")
        XCTAssertEqual(PendingDeletionRunner.finish(store: note), outcome())
        XCTAssertFalse(exists(sample))
        XCTAssertTrue(exists(new), "a folder is never remembered")
        XCTAssertFalse(exists(note.fileURL))
    }

    /// The same name, but not the same file: nothing at all is deleted.
    func testAFileThatIsAnotherOneByNowStopsTheWholeDeletion() throws {
        let voice = try file("voice.json", "old"), sample = try file("sample.json")
        try lock(voice, sample)
        XCTAssertFalse(press(.forgetMyVoice, [voice, sample]))
        try lock(voice, sample, isOn: false)
        _ = try file("voice.json", "new")

        XCTAssertEqual(PendingDeletionRunner.finish(store: note), outcome(unclear: [.forgetMyVoice]))
        XCTAssertEqual(try text(voice), "new")
        XCTAssertTrue(exists(sample))
        XCTAssertFalse(exists(note.fileURL), "and nobody comes back to it")
        XCTAssertTrue(press(.forgetMyVoice, [voice, sample]))
        XCTAssertFalse(exists(voice), "the button itself means everything there is")
    }

    /// Every way in which a file can become another one.
    func testAMarkKnowsAFileThatWasWrittenToReplacedOrMadeAgain() throws {
        let url = try file("voice.json", "old")
        func isKnownAfter(_ change: () throws -> Void) rethrows -> Bool? {
            let mark = FileMark(url)
            try change()
            return mark.map { $0.state == .same }
        }
        XCTAssertEqual(isKnownAfter {}, true)
        XCTAssertEqual(isKnownAfter { LocalFile.hardenPrivateFile(at: url) }, true, "who may read it changes nothing in it")
        XCTAssertEqual(try isKnownAfter { try Data("new".utf8).write(to: url) }, false)
        XCTAssertEqual(try isKnownAfter { try LocalFile.writeOutOfBackup(Data("old".utf8), to: url) }, false)
        XCTAssertEqual(try isKnownAfter {
            try FileManager.default.removeItem(at: url)
            try Data("old".utf8).write(to: url)
        }, false)
        XCTAssertNil(FileMark(root), "a folder has no mark")
    }

    /// A crash right after the note: nothing is gone yet, and the next start does it.
    func testACrashHalfwayIsMadeGood() throws {
        let gone = try file("gone.json"), voice = try file("voice.json")
        try note.save([PendingDeletionJob(scope: .forgetMyVoice, files: [gone, voice].compactMap(FileMark.init))])
        try FileManager.default.removeItem(at: gone)
        XCTAssertEqual(PendingDeletionRunner.finish(store: note), outcome())
        XCTAssertFalse(exists(voice))
    }

    func testAFullDiskKeepsNothingThatHasToGo() throws {
        let voice = try file("voice.json")
        // Where the note belongs stands a folder, so it can't be written.
        _ = try file(PendingDeletionStore.fileName + "/in-the-way")
        XCTAssertTrue(press(.forgetMyVoice, [voice]))
        XCTAssertFalse(exists(voice))
    }

    func testOnlyTheNamedButtonIsFinished() throws {
        let voice = try file("voice.json"), lips = try file("lips.sum")
        try lock(voice, lips)
        press(.forgetMyVoice, [voice])
        press(.forgetLips, [lips])
        try lock(voice, lips, isOn: false)
        XCTAssertEqual(PendingDeletionRunner.finish([.forgetLips], store: note), outcome())
        XCTAssertFalse(exists(lips))
        XCTAssertTrue(exists(voice))
        XCTAssertEqual(note.load().map(\.scope), [.forgetMyVoice])
    }
}
