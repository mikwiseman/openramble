import XCTest
@testable import DictationCore

final class ContinuityBundleTests: XCTestCase {
    func testEncodeDecodeRoundTripPreservesTakesFlagsWordBookAndVoiceLock() throws {
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let takeID = UUID()
        let flag = MomentFlag(offsetSeconds: 22.5, label: "Key quote", createdAt: t0)
        let take = ContinuityBundle.TakeItem(
            id: takeID,
            rambleID: UUID(),
            createdAt: t0,
            duration: 42.0,
            text: "Ship the offline continuity pack.",
            shapedText: "- Ship offline continuity pack",
            shapeRecipeID: "bullets",
            language: "en",
            momentFlags: [flag],
            audioData: Data([0x52, 0x49, 0x46, 0x46]),
            audioFileExtension: "wav"
        )
        let payload = ContinuityBundle.Payload(
            createdAt: t0,
            sourcePlatform: "iOS",
            takes: [take],
            dictionaryEntries: [DictionaryReplacement(spoken: "open ramble", written: "OpenRamble")],
            snippets: [VoiceSnippet(trigger: "my site", expansion: "https://openramble.app")],
            voiceLock: ContinuityBundle.VoiceLockMetadata(
                enrolledSeconds: 24.0,
                sampleCount: 4,
                prototypeCount: 2,
                updatedAt: t0,
                profile: nil
            )
        )

        let encoded = try ContinuityBundle.encode(payload)
        XCTAssertGreaterThan(encoded.count, 40)

        let decoded = try ContinuityBundle.decode(encoded)
        XCTAssertEqual(decoded.formatVersion, ContinuityBundle.formatVersion)
        XCTAssertEqual(decoded.sha256Hex.count, 64)
        XCTAssertEqual(decoded.payload, payload)
    }

    func testTamperedByteTriggersSHA256ChecksumMismatch() throws {
        let payload = ContinuityBundle.Payload(
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            sourcePlatform: "macOS",
            takes: [
                ContinuityBundle.TakeItem(
                    createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                    duration: 5.0,
                    text: "Integrity check matters."
                )
            ]
        )

        var encoded = try ContinuityBundle.encode(payload)
        // Flip one bit inside the payload body
        encoded[encoded.count - 1] ^= 0x01

        XCTAssertThrowsError(try ContinuityBundle.decode(encoded)) { error in
            guard case ContinuityBundle.BundleError.checksumMismatch = error else {
                return XCTFail("Expected checksumMismatch, got \(error)")
            }
        }
    }

    func testWriteAndReadLocalRamblepackFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-pack-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appending(path: "transfer.\(ContinuityBundle.fileExtension)")
        let payload = ContinuityBundle.Payload(
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            sourcePlatform: "macOS",
            dictionaryEntries: [DictionaryReplacement(spoken: "bauspiel", written: "Bauspiel")]
        )

        let writtenHash = try ContinuityBundle.write(payload, to: fileURL)
        let readBack = try ContinuityBundle.read(from: fileURL)
        XCTAssertEqual(readBack.sha256Hex, writtenHash)
        XCTAssertEqual(readBack.payload, payload)
    }
}
