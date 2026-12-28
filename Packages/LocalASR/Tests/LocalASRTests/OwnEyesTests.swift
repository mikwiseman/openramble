import CryptoKit
import DictationCore
import Foundation
import LocalASR
import XCTest

/// Whose mouth reader opens. No reader is opened here, the files hold a few letters.
final class OwnEyesTests: XCTestCase {
    private var root: URL!
    private var sums: URL!
    private var shared: LipReadingPolicy.LocalModelPath!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "own-eyes-\(UUID().uuidString)")
        sums = root.appending(path: "LipSums", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sums, withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: root.appending(path: "mouth.eyes"))
        shared = try XCTUnwrap(.init(root.appending(path: "mouth.eyes").path))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func putOwn(madeFrom text: String) throws -> URL {
        let base = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = sums.appending(path: "own-\(base.prefix(12)).eyes")
        try Data("own".utf8).write(to: file)
        return file
    }

    func testItOpensBesideTheReaderItWasMadeFromAndThroughTheMacsOwnCamera() throws {
        let own = try putOwn(madeFrom: "shared")
        XCTAssertEqual(OwnEyes.file(in: sums, madeFrom: shared) { true }?.path, own.path)
        XCTAssertNil(OwnEyes.file(in: sums, madeFrom: shared) { false }, "it never saw through another camera")
        try Data("the next shared one".utf8).write(to: URL(filePath: shared.path))
        XCTAssertNil(OwnEyes.file(in: sums, madeFrom: shared) { true }, "it was made from the reader before")
    }

    func testWithoutOneNobodyIsAskedForTheCamera() throws {
        try Data("sums".utf8).write(to: sums.appending(path: "cam-1-normal.eyes"))
        for folder in [sums!, root.appending(path: "nowhere")] {
            XCTAssertNil(OwnEyes.file(in: folder, madeFrom: shared) { XCTFail("there is nothing to open"); return true })
        }
    }
}
