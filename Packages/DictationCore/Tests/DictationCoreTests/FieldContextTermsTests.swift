import DictationCore
import XCTest

final class FieldContextTermsTests: XCTestCase {
    func testExtractsCodeIdentifiersFilenamesAcronymsAndBackticks() {
        let text = """
        Fix `LocalTranscriber` in AppState.swift so greedy_tdt_batch matches ORE.
        Compare FluidVoice Pro and GigaAM-v4 on WER and GGUF latency with @mikwiseman.
        """
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertTrue(terms.contains("LocalTranscriber"), "\(terms)")
        XCTAssertTrue(terms.contains("AppState.swift"), "\(terms)")
        XCTAssertTrue(terms.contains("greedy_tdt_batch"), "\(terms)")
        XCTAssertTrue(terms.contains("FluidVoice"), "\(terms)")
        XCTAssertTrue(terms.contains("GigaAM-v4"), "\(terms)")
        XCTAssertTrue(terms.contains("ORE"), "\(terms)")
        XCTAssertTrue(terms.contains("WER"), "\(terms)")
        XCTAssertTrue(terms.contains("GGUF"), "\(terms)")
        XCTAssertTrue(terms.contains("@mikwiseman"), "\(terms)")
    }

    func testExtractsLatinAndCyrillicProperNounsWhileSkippingStopWords() {
        let text = "Hello there. Please send the update to Mik Wiseman about Hyperstack and Сбер."
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertTrue(terms.contains("Mik Wiseman"), "\(terms)")
        XCTAssertTrue(terms.contains("Hyperstack"), "\(terms)")
        XCTAssertTrue(terms.contains("Сбер"), "\(terms)")
        XCTAssertFalse(terms.contains("Hello"), "\(terms)")
        XCTAssertFalse(terms.contains("Please"), "\(terms)")
    }

    func testSkipsUrlsSecretsAndLongHexHashes() {
        let text = """
        Visit https://example.com/secret?token=abc123
        Use key sk-1234567890abcdef and commit 86f111aa2b3c4d5e6f and API_KEY=secret123
        Keep `OpenRamble` visible.
        """
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertEqual(terms, ["OpenRamble"])
    }

    func testInspectsOnlyTailWindowAndPrefersRecentTermsWhenCapped() {
        let oldPrefix = String(repeating: "OldIdentifier ", count: 350) // > 4,000 chars
        let recent = "Edit RecentSymbol and NewerWidget in WidgetView.swift"
        let terms = FieldContextTerms.extract(from: oldPrefix + recent, maxTerms: 3, maxCharacters: 500)

        XCTAssertFalse(terms.contains("OldIdentifier"))
        XCTAssertEqual(Set(terms), Set(["RecentSymbol", "NewerWidget", "WidgetView.swift"]))
    }

    // MARK: - Coding-agent @path resolver

    func testCodingAgentPathResolverRewritesUniqueFilenamesAndSpokenDotForms() {
        let files = [
            "src/billing/billing.ts",
            "Packages/DictationCore/Sources/DictationCore/FieldContextTerms.swift",
            "apps/web/src/index.ts",
            "apps/api/src/index.ts",
        ]

        // Unique spoken "dot" form -> @path
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Open billing dot ts and check field context terms dot swift.",
                filePaths: files
            ),
            "Open @src/billing/billing.ts and check @Packages/DictationCore/Sources/DictationCore/FieldContextTerms.swift."
        )

        // The dot already written, the name still in words
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Check (field context terms.swift), then the index.ts and my billing.ts.",
                filePaths: files
            ),
            "Check (@Packages/DictationCore/Sources/DictationCore/FieldContextTerms.swift), then the index.ts "
                + "and my @src/billing/billing.ts."
        )

        // Unique written filename -> @path, ambiguous index.ts left untouched
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Compare billing.ts with index.ts and web/src/index.ts.",
                filePaths: files
            ),
            "Compare @src/billing/billing.ts with index.ts and @apps/web/src/index.ts."
        )
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Already tagged @src/billing/billing.ts and https://example.com/billing.ts stay safe.",
                filePaths: files
            ),
            "Already tagged @src/billing/billing.ts and https://example.com/billing.ts stay safe."
        )
    }
}
