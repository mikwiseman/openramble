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
