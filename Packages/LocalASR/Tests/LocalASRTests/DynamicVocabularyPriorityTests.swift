import XCTest
@testable import LocalASR

final class DynamicVocabularyPriorityTests: XCTestCase {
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
