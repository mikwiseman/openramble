#if os(macOS)
import CryptoKit
import Foundation
import XCTest
@testable import LocalASR

final class EnglishEyesFilesTests: XCTestCase {
    func testMissingPairSkipsCameraIntegrationAndReportsOnlyOnce() {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "a.gguf")
        let ear = CohereSecondEar(file: url, published: []) { _ in XCTFail("must not open"); return nil }
        var notes = 0
        for _ in 0..<3 {
            XCTAssertFalse(ear.hasEyesFiles { notes += 1 })
        }
        XCTAssertEqual(notes, 1)
    }

    func testBothNeighboursMustBeIntactAndBoundToActiveCamera() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = folder.appending(path: "a.gguf")
        let hash = Data(repeating: 42, count: 32)
        let json = try JSONSerialization.data(withJSONObject: ["eyes_sha256": String(repeating: "2a", count: 32)])
        var file = Data("ORGUARD1".utf8) + Data([1, 0, 0, 0, UInt8(json.count)]) + Data(count: 19)
        file.append(json)
        let adapter = Data("ORMOUTH1".utf8)
        func entry(_ path: String, _ data: Data) -> ModelManifest.File {
            .init(path: path, byteCount: Int64(data.count),
                  sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        let initial = EnglishEyesFiles(beside: model, digest: hash)
        XCTAssertFalse(initial.verified())
        try file.write(to: folder.appending(path: "guard.orguard"))
        try adapter.write(to: folder.appending(path: "second-ear-en-eyes.ormouth"))
        let pair = EnglishEyesFiles(beside: model, digest: hash)
        XCTAssertNotEqual(initial, pair)
        let guardFile = entry("guard.orguard", file), mouthFile = entry("second-ear-en-eyes.ormouth", adapter)
        XCTAssertTrue(pair.verified(mouth: mouthFile, guardFile: guardFile))
        XCTAssertFalse(EnglishEyesFiles(beside: model, digest: Data(count: 32))
            .verified(mouth: mouthFile, guardFile: guardFile))
        try Data(repeating: 0, count: file.count).write(to: pair.guardURL)
        XCTAssertFalse(pair.verified(mouth: mouthFile, guardFile: guardFile))
        XCTAssertNotEqual(pair, EnglishEyesFiles(beside: model, digest: hash))
    }
}
#endif
