import XCTest
@testable import DictationCore

final class VoiceLockPhraseTests: XCTestCase {
    func testSwitchPreservesBothOwnerTurnsAndTheUncertainWord() {
        let words = [0.2, 1.4, 2.8, 4.0].map { ASRResult.Word(text: "", start: $0, end: $0 + 0.1) }
        let keep = VoiceLockDecision.keep(.speakerMatched)
        let drop = VoiceLockDecision.suppressStranger(score: 0.04)
        let unknown = VoiceLockDecision.keep(.similarityUnavailable)
        let parts = [0..<16000, 16000..<32000, 32000..<48000, 48000..<72000]
        func select(_ decisions: [VoiceLockDecision]) -> [Int] {
            VoiceLockPhrases.keptIndices(words: words, ranges: parts, decisions: decisions)
        }
        XCTAssertEqual(select([keep, drop, keep, unknown]), [0, 2, 3])
        XCTAssertEqual(select([drop, keep, drop, unknown]), [1, 3])
        XCTAssertEqual(select([drop, drop, drop, drop]), [])
        XCTAssertEqual(select([]), Array(words.indices))
        XCTAssertEqual(select([drop]), Array(words.indices))
    }

    func testOnlySustainedPausesSeparateSpeech() {
        let audio = [Float](repeating: 0.2, count: 16000)
        let short = [Float](repeating: 0, count: 3200)
        let pause = [Float](repeating: 0, count: 8000)
        let joined = audio + short + audio
        XCTAssertEqual(VoiceLockPhrases.ranges(in: joined), [0..<joined.count])
        XCTAssertEqual(VoiceLockPhrases.ranges(in: joined + pause + audio),
                       [0..<39200, 39200..<59200])
        XCTAssertEqual(VoiceLockPhrases.ranges(in: pause + audio + pause), [0..<32000])
    }

    func testMissingOrAmbiguousTimeStays() {
        let words = [(-0.2, 0.2), (0.9, 1.1), (2.1, 2.3), (0.5, 0.5), (.nan, 1.0)].map {
            ASRResult.Word(text: "", start: $0, end: $1)
        }
        XCTAssertEqual(VoiceLockPhrases.keptIndices(words: words, ranges: [0..<16000, 16000..<32000],
                       decisions: [.suppressStranger(score: 0), .keep(.tooShort)]), Array(words.indices))
    }
}
