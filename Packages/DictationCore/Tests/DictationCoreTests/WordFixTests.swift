import XCTest
@testable import DictationCore

final class WordFixTests: XCTestCase {
    func testPaddedAudioSliceIsAboutPointSixSecondsAndClamped() {
        // Short word in the middle: padded 0.3s before and 0.3s after.
        let mid = WordAudioSlice.range(start: 2.0, end: 2.15, duration: 10.0)
        XCTAssertEqual(mid.lowerBound, 1.7, accuracy: 0.001)
        XCTAssertEqual(mid.upperBound, 2.45, accuracy: 0.001)

        // Word at the very start clamps lowerBound to 0 and keeps the 0.6s minimum slice.
        let start = WordAudioSlice.range(start: 0.1, end: 0.2, duration: 5.0)
        XCTAssertEqual(start.lowerBound, 0.0, accuracy: 0.001)
        XCTAssertEqual(start.upperBound, 0.6, accuracy: 0.001)

        // Word with no duration (end == start) centers a 0.6s slice around start.
        let zeroSpan = WordAudioSlice.range(start: 3.0, end: 3.0, duration: 10.0)
        XCTAssertEqual(zeroSpan.lowerBound, 2.7, accuracy: 0.001)
        XCTAssertEqual(zeroSpan.upperBound, 3.3, accuracy: 0.001)

        // Word near the end clamps upperBound to duration.
        let tail = WordAudioSlice.range(start: 4.85, end: 4.95, duration: 5.0)
        XCTAssertEqual(tail.lowerBound, 4.55, accuracy: 0.001)
        XCTAssertEqual(tail.upperBound, 5.0, accuracy: 0.001)

        // Unknown total duration still yields a valid positive slice.
        let unknown = WordAudioSlice.range(start: 1.0, end: 1.2, duration: nil)
        XCTAssertEqual(unknown.lowerBound, 0.7, accuracy: 0.001)
        XCTAssertEqual(unknown.upperBound, 1.5, accuracy: 0.001)
    }

    func testStrippedWordSeparatesSurroundingPunctuation() {
        let split = WordFix.stripPunctuation("“Rambel,”")
        XCTAssertEqual(split.leading, "“")
        XCTAssertEqual(split.core, "Rambel")
        XCTAssertEqual(split.trailing, ",”")

        let plain = WordFix.stripPunctuation("WaiWai")
        XCTAssertEqual(plain.leading, "")
        XCTAssertEqual(plain.core, "WaiWai")
        XCTAssertEqual(plain.trailing, "")
    }

    func testRewriteSingleOccurrencePreservesPunctuationAndNewlines() {
        let text = "Hello rambel,\n\nI love Rambel!"
        let rewritten = WordFix.rewrite(in: text, wordIndex: 1, to: "OpenRamble")
        XCTAssertEqual(rewritten, "Hello OpenRamble,\n\nI love Rambel!")
    }

    func testFixingAStandaloneMarkReplacesTheEntireSelection() {
        let text = "One — two"
        XCTAssertEqual(WordFix.rewrite(in: text, wordIndex: 1, to: "—"), text)
        XCTAssertEqual(WordFix.rewrite(in: text, wordIndex: 1, to: "or"), "One or two")
        XCTAssertFalse(WordFix.stands("—", at: 1, in: "One + two"))
    }

    func testRewriteAllOccurrencesIsCaseInsensitiveWholeWord() {
        let text = "Hello rambel, I love RAMBEL! Not rambler."
        XCTAssertEqual(WordFix.occurrenceCount(of: "rambel", in: text), 2)
        let rewritten = WordFix.rewriteAll(in: text, spoken: "rambel", to: "OpenRamble")
        XCTAssertEqual(rewritten, "Hello OpenRamble, I love OpenRamble! Not rambler.")
    }

    func testEstimateWordRangeInterpolatesInsideUtterance() {
        let range = WordAudioSlice.estimateWordRange(
            wordIndex: 1,
            in: "one two three four",
            start: 10.0,
            end: 14.0
        )
        XCTAssertGreaterThanOrEqual(range.lowerBound, 10.0)
        XCTAssertLessThan(range.lowerBound, 12.0)
        XCTAssertGreaterThan(range.upperBound, range.lowerBound)
        XCTAssertLessThanOrEqual(range.upperBound, 14.0)
    }

    /// A fix starts out as a rule for later dictations only when the word that
    /// was heard is no word at all. "their" to "there" is a fix of one sentence.
    func testOnlyATermStartsAsARule() {
        XCTAssertTrue(WordFix.teachesByDefault(heard: "постгерз", written: "Postgres", heardIsOrdinary: false))
        XCTAssertTrue(WordFix.teachesByDefault(heard: "githab", written: "GitHub", heardIsOrdinary: false))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "their", written: "there", heardIsOrdinary: true))
        XCTAssertTrue(WordFix.teachesByDefault(heard: "Rambel", written: "Ramble", heardIsOrdinary: false))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "swift", written: "SwiftUI", heardIsOrdinary: true))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "githab", written: "githab", heardIsOrdinary: false))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "githab", written: " ", heardIsOrdinary: false))
    }

    /// A window for a correction can stay open while the take is recognized
    /// again. The word it was opened on may be gone from its place.
    func testAWordIsPutRightOnlyWhereItStillStands() {
        XCTAssertTrue(WordFix.stands("their", at: 2, in: "Leave it their. It is their house."))
        XCTAssertTrue(WordFix.stands("—", at: 1, in: "Leave — now"))
        XCTAssertFalse(WordFix.stands("their", at: 2, in: "Leave it there. It is their house."))
        XCTAssertFalse(WordFix.stands("their", at: 9, in: "Leave it their."))
    }
}
