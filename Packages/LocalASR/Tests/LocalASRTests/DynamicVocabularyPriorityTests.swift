import XCTest
@testable import LocalASR

final class DynamicVocabularyPriorityTests: XCTestCase {
    func testDynamicVocabularyPriorityPreservesOrderAndDeduplicatesCaseInsensitively() {
        let merged = DynamicVocabularyPriority.merge(
            userDictionary: ["OpenRamble", "WaiWai", "  "],
            copied: ["waiwai", "Quintero"],
            repoContext: ["openramble", "OreAdapter", "WhisperGainProcessor"],
            fieldContext: ["oreadapter", "Bauspiel"],
            recentTerms: ["bauspiel", "SwiftUI"],
            maxTerms: 6
        )
        XCTAssertEqual(merged, ["OpenRamble", "WaiWai", "Quintero", "OreAdapter", "WhisperGainProcessor", "Bauspiel"])
    }
}
