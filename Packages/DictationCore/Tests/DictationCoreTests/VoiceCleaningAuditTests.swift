import XCTest
@testable import DictationCore

final class VoiceCleaningAuditTests: XCTestCase {
    func testLongestLostWordRunBoundaries() {
        // Identical text (even with punctuation and case/ё differences) -> 0 lost.
        XCTAssertEqual(
            VoiceCleaningAudit.longestLostWordRun(
                plain: "Мы идём в магазин, а потом домой!",
                cleaned: "мы идем в магазин а потом домой"
            ),
            0
        )
        XCTAssertFalse(
            VoiceCleaningAudit.hasLostWordRun(
                plain: "one two three four five",
                cleaned: "one five"
            ),
            "3 words in a row gone must stay below the 4-word threshold"
        )
        XCTAssertTrue(
            VoiceCleaningAudit.hasLostWordRun(
                plain: "one two three four five six",
                cleaned: "one six"
            ),
            "exactly 4 words in a row gone must trigger"
        )
        // Four words dropped in total, split into 2 + 2 by a kept word -> false.
        XCTAssertFalse(
            VoiceCleaningAudit.hasLostWordRun(
                plain: "a b c d e f g",
                cleaned: "a d g"
            )
        )
        // Five Cyrillic words in a row gone at the end -> true.
        XCTAssertEqual(
            VoiceCleaningAudit.longestLostWordRun(
                plain: "сегодня утром я пошёл в магазин за свежим хлебом",
                cleaned: "сегодня утром я пошел"
            ),
            5
        )
        XCTAssertTrue(
            VoiceCleaningAudit.hasLostWordRun(
                plain: "сегодня утром я пошёл в магазин за свежим хлебом",
                cleaned: "сегодня утром я пошел"
            )
        )
    }

    func testCountsAggregateAndFormatNumbersOnly() {
        let cleanSummary = VoiceCleaning.MarksSummary(voicedSteps: 20, otherVoiceSteps: 4)
        let quietSummary = VoiceCleaning.MarksSummary(voicedSteps: 20, otherVoiceSteps: 2)
        var counts = VoiceCleaningCounts()

        // 1. Quiet take: not cleaned.
        counts.record(
            summary: quietSummary,
            plainText: "secret private words",
            cleanedText: nil,
            plainLikeness: nil,
            cleanedLikeness: nil
        )
        // 2. Empty plain text even with high share: not counted as wouldClean.
        counts.record(
            summary: cleanSummary,
            plainText: "   ",
            cleanedText: "anything",
            plainLikeness: 0.4,
            cleanedLikeness: 0.7
        )
        // 3. Would clean, rejected because likeness dropped.
        counts.record(
            summary: cleanSummary,
            plainText: "one two three four five six",
            cleanedText: "one six",
            plainLikeness: 0.60,
            cleanedLikeness: 0.50
        )
        // 4. Would clean, counted, 2 words gone (< 4).
        counts.record(
            summary: cleanSummary,
            plainText: "hello stray talk world",
            cleanedText: "hello world",
            plainLikeness: 0.40,
            cleanedLikeness: 0.65
        )
        // 5. Would clean, counted, 4 words in a row gone (>= 4).
        counts.record(
            summary: cleanSummary,
            plainText: "start one two three four five six seven end",
            cleanedText: "start five six seven end",
            plainLikeness: 0.40,
            cleanedLikeness: 0.40
        )

        XCTAssertEqual(
            counts,
            VoiceCleaningCounts(
                takes: 5,
                wouldClean: 3,
                cleanedCounted: 2,
                lostFourOrMoreWords: 1,
                skipped: 0
            )
        )

        let formatted = counts.formatted()
        XCTAssertEqual(
            formatted,
            """
            takes: 5
            would_clean: 3
            cleaned_counted: 2
            lost_four_or_more_words: 1
            """
        )
        XCTAssertFalse(formatted.contains("secret"))
        XCTAssertFalse(formatted.contains("start"))

        counts.skipped = 2
        XCTAssertTrue(counts.formatted().hasSuffix("skipped: 2"))
    }
}
