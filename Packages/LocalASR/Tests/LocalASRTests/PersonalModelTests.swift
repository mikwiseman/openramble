import CryptoKit
import LocalASR
import XCTest

/// The version that learned from its owner is used only when it is whole and
/// was made from the model this app ships.
final class PersonalModelTests: XCTestCase {
    private var models: URL!

    override func setUpWithError() throws {
        models = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: models)
    }

    func testAMacWithoutOneHasNone() async throws {
        let found = await folder().look()
        XCTAssertEqual(found, .none)
    }

    func testAWholeVersionOfThisModelIsReady() async throws {
        let directory = try put(Data("voice".utf8))

        let first = await folder().look()
        let second = await folder().look()

        XCTAssertEqual(first.directory?.standardizedFileURL, directory.standardizedFileURL)
        XCTAssertEqual(second, first)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".gguf") }, ["voice.gguf"],
            "the engine wants exactly one model file in the folder"
        )
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "a model has no place in backups")
        let personalRoot = models.appending(path: "Personal", directoryHint: .isDirectory)
        let noteFile = personalRoot.appending(path: "voice.json", directoryHint: .notDirectory)
        let weightsFile = directory.appending(path: "voice.gguf", directoryHint: .notDirectory)
        let markerFile = directory.appending(path: ".checked.json", directoryHint: .notDirectory)
        for dir in [personalRoot, directory] {
            let mode = ((try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
            XCTAssertEqual(mode, 0o700, dir.path)
            XCTAssertEqual(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, dir.path)
        }
        for file in [noteFile, weightsFile, markerFile] {
            let mode = ((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
            XCTAssertEqual(mode, 0o600, file.path)
            XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, file.path)
        }
    }

    func testManualModelFoldersAreExcludedFromBackupWhenPresent() throws {
        for name in ManualModelFolders.names {
            let folder = models.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        XCTAssertTrue(ManualModelFolders.excludeExistingFromBackup(inModels: models))
        for name in ManualModelFolders.names {
            let folder = models.appending(path: name, directoryHint: .isDirectory)
            XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, name)
        }
    }

    func testOnlyAVersionLiesInTheFolderOfVersions() async throws {
        let directory = try put(Data("voice".utf8))
        let found = await folder().look()
        XCTAssertTrue(folder().holds(directory))
        XCTAssertTrue(folder().holds(try XCTUnwrap(found.directory)))
        XCTAssertFalse(folder().holds(models.appending(path: "standard", directoryHint: .isDirectory)))
        XCTAssertFalse(folder().holds(models.appending(path: "Personal", directoryHint: .isDirectory)))
    }

    func testAVersionOfAnotherModelWaits() async throws {
        try put(Data("voice".utf8), base: String(repeating: "b", count: 64))
        let found = await folder().look()
        XCTAssertEqual(found, .outdated)
    }

    func testOtherBytesOfTheSameSizeAreDamage() async throws {
        let directory = try put(Data("voice".utf8))
        try Data("noise".utf8).write(to: directory.appending(path: "voice.gguf"))
        let found = await folder().look()
        XCTAssertEqual(found, .damaged)
    }

    /// Reading it takes a while, and Ramble looks often. A file that was
    /// wrong is read again only once it has changed.
    func testAWrongFileIsReadOnce() async throws {
        let directory = try put(Data("voice".utf8))
        let file = directory.appending(path: "voice.gguf")
        let written = Date(timeIntervalSince1970: 1_800_000_000)
        func write(_ text: String, at date: Date) throws {
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        let looker = folder()
        try write("noise", at: written)
        let first = await looker.look()
        XCTAssertEqual(first, .damaged)

        try write("voice", at: written)
        let unread = await looker.look()
        XCTAssertEqual(unread, .damaged, "same size, same date: not read again")

        try write("voice", at: written.addingTimeInterval(1))
        let mended = await looker.look()
        XCTAssertNotNil(mended.directory)
    }

    /// The file was read in full once. A later change shows in its date, and
    /// then it is read again.
    func testAChangeAfterTheFirstLookIsNoticed() async throws {
        let directory = try put(Data("voice".utf8))
        let before = await folder().look()
        XCTAssertNotNil(before.directory)

        let file = directory.appending(path: "voice.gguf")
        try Data("noise".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: file.path)

        let after = await folder().look()
        XCTAssertEqual(after, .damaged)
    }

    func testAStoredVersionWithoutItsNoteStillAppearsForDeletion() async throws {
        let version = try put(Data("voice".utf8))
        let personal = version.deletingLastPathComponent()
        try FileManager.default.removeItem(at: personal.appending(path: "voice.json"))
        let found = await folder().look()
        XCTAssertEqual(found, .damaged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: version.appending(path: "voice.gguf").path))

        // Training uses this name until a version is installed.
        try FileManager.default.moveItem(at: version, to: personal.appending(path: "unfinished"))
        let candidate = await folder().look()
        XCTAssertEqual(candidate, .none)
    }

    func testAMissingFileAndALinkAreDamage() async throws {
        let directory = try put(Data("voice".utf8))
        let file = directory.appending(path: "voice.gguf")
        let elsewhere = models.appending(path: "elsewhere.gguf")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        let missing = await folder().look()
        XCTAssertEqual(missing, .damaged)

        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        let link = await folder().look()
        XCTAssertEqual(link, .damaged)
    }

    /// The sum names the folder, so it must not be able to name another place.
    func testANoteThatIsNoNoteIsDamage() async throws {
        let personal = models.appending(path: "Personal", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
        let note = personal.appending(path: "voice.json")
        for text in [
            "", "{}",
            #"{"base": "\#(base)", "sha256": "../../elsewhere", "byteCount": 5}"#,
            #"{"base": "\#(base)", "sha256": "\#(String(repeating: "/", count: 64))", "byteCount": 5}"#,
        ] {
            try Data(text.utf8).write(to: note)
            let found = await folder().look()
            XCTAssertEqual(found, .damaged, text)
        }
    }

    // MARK: Helpers

    private let base = String(repeating: "a", count: 64)

    private func folder() -> PersonalModelFolder {
        PersonalModelFolder(models: models, standard: ModelManifest(
            modelID: "standard", repository: "someone/standard", revision: String(repeating: "0", count: 40),
            runtimeVersion: "ore 1.0", quantization: "Q8_0", license: "CC-BY-4.0",
            files: [.init(path: "standard.gguf", byteCount: 5, sha256: base)], mirror: nil
        ))
    }

    @discardableResult
    private func put(_ data: Data, base: String? = nil) throws -> URL {
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let personal = models.appending(path: "Personal", directoryHint: .isDirectory)
        let directory = personal.appending(path: String(sum.prefix(12)), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "voice.gguf"))
        try Data(#"{"base": "\#(base ?? self.base)", "sha256": "\#(sum)", "byteCount": \#(data.count)}"#.utf8)
            .write(to: personal.appending(path: "voice.json"))
        return directory
    }
}
