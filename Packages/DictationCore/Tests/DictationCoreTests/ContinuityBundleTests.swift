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

    // MARK: - Cross-platform openramble.ramblepack.v1 JSON envelope

    /// Exact IEEE 802.3 CRC-32 + SHA-256 helper matching `core/ramble-history/src/continuity.rs`.
    private static func crc32IEEE(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(0) &- (crc & 1)
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    private static func makeRustStyleV1BundleJSON(
        format: String = "openramble.ramblepack.v1",
        schemaVersion: Int = 1,
        takeID: String = "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
        takeText: String = "Offline continuity works over AirDrop.",
        tamperAfterSeal: Bool = false
    ) -> (data: Data, expectedSHA: String) {
        // Exact compact JSON serialization that `core/ramble-history`'s `serde_json::to_vec(&payload)` produces.
        let compactPayload =
            #"{"exported_at_unix_secs":1797863405,"source_device_label":"Linux Desktop","takes":[{"id":""# + takeID + #"","date":800000000.0,"text":""# + takeText + #"","audioFileName":"take-1.wav"}],"moment_flags":[{"take_id":""# + takeID + #"","flags":[{"id":"f1","offset_ms":4200,"label":"AirDrop","created_at_ms":1797863400000}]}],"wordbook":[{"id":"wb-1","spoken":"опенрамбл","written":"OpenRamble","inflects":true,"no_acoustic_boost":false,"allows_phonetic_matching":true}],"voice_lock":{"profile_id":"vl-1","enrolled_at_unix_secs":1797800000,"embedding_dim":192,"embedding_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","threshold":0.2,"enabled":true}}"#

        let compactBytes = Data(compactPayload.utf8)
        let crc = crc32IEEE(compactBytes)
        let sha = ContinuityBundle.sha256Hex(of: compactBytes)

        // Pretty-printed JSON as written by `ContinuityBundle::to_bytes()` (`serde_json::to_vec_pretty`).
        let displayedText = tamperAfterSeal ? (takeText + "!") : takeText
        let prettyJSON = """
        {
          "format": "\(format)",
          "schema_version": \(schemaVersion),
          "payload_crc32": \(crc),
          "payload_sha256": "\(sha)",
          "payload": {
            "exported_at_unix_secs": 1797863405,
            "source_device_label": "Linux Desktop",
            "takes": [
              {
                "id": "\(takeID)",
                "date": 800000000.0,
                "text": "\(displayedText)",
                "audioFileName": "take-1.wav"
              }
            ],
            "moment_flags": [
              {
                "take_id": "\(takeID)",
                "flags": [
                  {
                    "id": "f1",
                    "offset_ms": 4200,
                    "label": "AirDrop",
                    "created_at_ms": 1797863400000
                  }
                ]
              }
            ],
            "wordbook": [
              {
                "id": "wb-1",
                "spoken": "опенрамбл",
                "written": "OpenRamble",
                "inflects": true,
                "no_acoustic_boost": false,
                "allows_phonetic_matching": true
              }
            ],
            "voice_lock": {
              "profile_id": "vl-1",
              "enrolled_at_unix_secs": 1797800000,
              "embedding_dim": 192,
              "embedding_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "threshold": 0.2,
              "enabled": true
            }
          }
        }
        """
        return (Data(prettyJSON.utf8), sha)
    }

    func testDecodeCrossPlatformV1JSONBundlePreservesTakesFlagsWordBookAndVoiceLock() throws {
        let takeUUID = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
        let (data, expectedSHA) = Self.makeRustStyleV1BundleJSON(takeID: takeUUID.uuidString)

        let decoded = try ContinuityBundle.decode(data)
        XCTAssertEqual(decoded.formatVersion, 1)
        XCTAssertEqual(decoded.sha256Hex, expectedSHA)
        XCTAssertEqual(decoded.payload.sourcePlatform, "Linux Desktop")
        XCTAssertEqual(decoded.payload.createdAt, Date(timeIntervalSince1970: 1_797_863_405))

        XCTAssertEqual(decoded.payload.takes.count, 1)
        let take = try XCTUnwrap(decoded.payload.takes.first)
        XCTAssertEqual(take.id, takeUUID)
        XCTAssertEqual(take.createdAt, Date(timeIntervalSinceReferenceDate: 800_000_000.0))
        XCTAssertEqual(take.text, "Offline continuity works over AirDrop.")
        XCTAssertEqual(take.audioFileExtension, "wav")
        XCTAssertEqual(take.momentFlags.count, 1)
        XCTAssertEqual(take.momentFlags.first?.offsetSeconds ?? -1, 4.2, accuracy: 0.001)
        XCTAssertEqual(take.momentFlags.first?.label, "AirDrop")
        XCTAssertEqual(take.momentFlags.first?.createdAt, Date(timeIntervalSince1970: 1_797_863_400))

        XCTAssertEqual(decoded.payload.dictionaryEntries.count, 1)
        let word = try XCTUnwrap(decoded.payload.dictionaryEntries.first)
        XCTAssertEqual(word.spoken, "опенрамбл")
        XCTAssertEqual(word.written, "OpenRamble")
        XCTAssertTrue(word.inflects)
        XCTAssertFalse(word.noAcousticBoost)
        XCTAssertTrue(word.allowsPhoneticMatching)

        XCTAssertNotNil(decoded.payload.voiceLock)
        XCTAssertEqual(decoded.payload.voiceLock?.updatedAt, Date(timeIntervalSince1970: 1_797_800_000))

        // Non-UUID take IDs map deterministically across repeated decodes for idempotent merges.
        let (nonUUIDData, _) = Self.makeRustStyleV1BundleJSON(takeID: "take-1")
        let first = try ContinuityBundle.decode(nonUUIDData)
        let second = try ContinuityBundle.decode(nonUUIDData)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.payload.takes.first?.momentFlags.count, 1)
    }

    func testDecodeCrossPlatformV1JSONRejectsTamperingAndInvalidHeaders() {
        let (tampered, _) = Self.makeRustStyleV1BundleJSON(tamperAfterSeal: true)
        XCTAssertThrowsError(try ContinuityBundle.decode(tampered)) { error in
            guard case ContinuityBundle.BundleError.checksumMismatch = error else {
                return XCTFail("Expected checksumMismatch, got \(error)")
            }
        }

        let (wrongFormat, _) = Self.makeRustStyleV1BundleJSON(format: "openramble.unknown.v9")
        XCTAssertThrowsError(try ContinuityBundle.decode(wrongFormat)) { error in
            guard case ContinuityBundle.BundleError.invalidMagic = error else {
                return XCTFail("Expected invalidMagic, got \(error)")
            }
        }

        let (futureVersion, _) = Self.makeRustStyleV1BundleJSON(schemaVersion: 99)
        XCTAssertThrowsError(try ContinuityBundle.decode(futureVersion)) { error in
            guard case ContinuityBundle.BundleError.unsupportedVersion(99) = error else {
                return XCTFail("Expected unsupportedVersion(99), got \(error)")
            }
        }

        // Valid SHA-256 + tampered CRC-32 must still fail checksum verification.
        let (validData, _) = Self.makeRustStyleV1BundleJSON()
        let validString = String(decoding: validData, as: UTF8.self)
        let badCRCString = validString.replacingOccurrences(
            of: #""payload_crc32": [0-9]+"#,
            with: #""payload_crc32": 0"#,
            options: .regularExpression
        )
        XCTAssertThrowsError(try ContinuityBundle.decode(Data(badCRCString.utf8))) { error in
            guard case ContinuityBundle.BundleError.checksumMismatch = error else {
                return XCTFail("Expected checksumMismatch on CRC-32 mismatch, got \(error)")
            }
        }
    }

    func testDecodeCrossPlatformV1JSONHandlesEscapedStringsAndLeadingWhitespace() throws {
        let compactPayload =
            #"{"exported_at_unix_secs":1797863405,"source_device_label":"Android","takes":[{"id":"t-esc","date":800000000.5,"text":"Line 1\n\"quoted\" {braces} [brackets]"}],"moment_flags":[],"wordbook":[]}"#
        let compactBytes = Data(compactPayload.utf8)
        let crc = Self.crc32IEEE(compactBytes)
        let sha = ContinuityBundle.sha256Hex(of: compactBytes)
        let raw = "\n  {\"format\":\"openramble.ramblepack.v1\",\"schema_version\":1,\"payload_crc32\":\(crc),\"payload_sha256\":\"\(sha)\",\"payload\":\(compactPayload)}\n"

        let decoded = try ContinuityBundle.decode(Data(raw.utf8))
        XCTAssertEqual(decoded.sha256Hex, sha)
        XCTAssertEqual(decoded.payload.sourcePlatform, "Android")
        XCTAssertEqual(decoded.payload.takes.first?.text, "Line 1\n\"quoted\" {braces} [brackets]")
    }
}
