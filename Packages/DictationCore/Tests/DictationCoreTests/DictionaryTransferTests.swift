import XCTest
@testable import DictationCore

/// The dictionary travels between Macs as a file: exact round-trips, honest
/// refusals for foreign files, and merges that never destroy.
final class DictionaryTransferTests: XCTestCase {
    private func replacement(
        _ spoken: String,
        _ written: String,
        inflects: Bool = true,
        noAcousticBoost: Bool = false,
        allowsPhoneticMatching: Bool = true
    ) -> DictionaryReplacement {
        DictionaryReplacement(
            spoken: spoken,
            written: written,
            inflects: inflects,
            noAcousticBoost: noAcousticBoost,
            allowsPhoneticMatching: allowsPhoneticMatching
        )
    }

    private func contents(
        _ replacements: [DictionaryReplacement]
    ) -> [[String]] {
        replacements.map {
            [$0.spoken, $0.written, "\($0.inflects)", "\($0.noAcousticBoost)", "\($0.allowsPhoneticMatching)"]
        }
    }

    // MARK: - Round-trip

    func testExportedFileImportsBackExactly() throws {
        let original = [
            replacement("poust girls", "Postgres"),
            replacement("центр", "Sentry", noAcousticBoost: true),
            replacement("комет", "commit", inflects: false, allowsPhoneticMatching: false),
        ]

        let imported = try DictionaryTransfer.read(DictionaryTransfer.export(original))

        XCTAssertEqual(contents(imported), contents(original))
    }

    // MARK: - Refusals

    func testForeignJSONIsRefusedByName() {
        let foreign = Data("{\"someOtherApp\": true}".utf8)
        XCTAssertThrowsError(try DictionaryTransfer.read(foreign)) { error in
            XCTAssertEqual(error as? DictionaryTransfer.TransferError, .notADictionaryFile)
        }
    }

    func testGarbageIsReportedAsDamage() {
        XCTAssertThrowsError(try DictionaryTransfer.read(Data("not json".utf8))) { error in
            guard case .damaged = error as? DictionaryTransfer.TransferError else {
                return XCTFail("expected .damaged, got \(error)")
            }
        }
    }

    func testNewerFormatIsRefusedPolitely() {
        let future = Data("{\"openRambleDictionary\": 2, \"replacements\": []}".utf8)
        XCTAssertThrowsError(try DictionaryTransfer.read(future)) { error in
            XCTAssertEqual(error as? DictionaryTransfer.TransferError, .newerFormat(2))
        }
    }

    /// Whitespace-only entries carry no phrase — dropped, not imported.
    func testEmptyEntriesAreDropped() throws {
        let file = """
        {"openRambleDictionary": 1, "replacements": [
            {"spoken": "  ", "written": "x"},
            {"spoken": "ok", "written": " trimmed  "}
        ]}
        """
        let imported = try DictionaryTransfer.read(Data(file.utf8))

        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported[0].written, "trimmed")
    }

    // MARK: - Merge

    /// Importing a file that changes nothing reports exactly that.
    func testMergeCountsOnlyRealChanges() {
        let existing = [replacement("sentry", "Sentry")]
        let merged = DictionaryTransfer.merge(existing: existing, imported: existing)

        XCTAssertEqual(merged.added, 0)
        XCTAssertEqual(merged.updated, 0)
        XCTAssertEqual(merged.replacements, existing)
    }
}
