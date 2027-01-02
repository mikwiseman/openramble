import XCTest
@testable import LocalASR

final class DynamicVocabularyPriorityTests: XCTestCase {
    func testPersonalNamesBeyondTheContextBudgetReachTheDecoder() {
        let names = (1...183).map { "Zelvar\($0)" }
        let project = (1...300).map { "Mivern\($0)" }
        XCTAssertEqual(DynamicVocabularyPriority.merge(userDictionary: names, repoContext: project), names)
        XCTAssertEqual(DynamicVocabularyPriority.merge(userDictionary: [], repoContext: project).count, 120)
        XCTAssertEqual(DynamicVocabularyPriority.merge(userDictionary: names, maxTerms: 7), Array(names.prefix(7)))
        XCTAssertEqual(DynamicVocabularyPriority.merge(userDictionary: project).count, 256)
    }

    func testDynamicVocabularyPriorityPreservesOrderAndDeduplicatesCaseInsensitively() {
        let merged = DynamicVocabularyPriority.merge(
            userDictionary: ["OpenRamble", "WaiWai", "  "],
            repoContext: ["openramble", "OreAdapter", "WhisperGainProcessor"],
            fieldContext: ["oreadapter", "Bauspiel"],
            recentTerms: ["bauspiel", "SwiftUI"],
            maxTerms: 5
        )
        XCTAssertEqual(merged, ["OpenRamble", "WaiWai", "OreAdapter", "WhisperGainProcessor", "Bauspiel"])
    }
}
