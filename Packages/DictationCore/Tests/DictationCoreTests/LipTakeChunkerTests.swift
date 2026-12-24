import XCTest
@testable import DictationCore

/// Verifies Point 7: short takes stay whole, and long takes (including 90 s)
/// are cut at pauses into contiguous pieces of at most 12 s each.
final class LipTakeChunkerTests: XCTestCase {
    private let sampleRate = 16_000

    /// Builds a synthetic take of alternating 7 s speech clauses and 1 s pauses.
    private func makeTakeWithPauses(totalSeconds: Double) -> (samples: [Float], words: [ASRResult.Word], text: String) {
        let count = Int(totalSeconds * Double(sampleRate))
        var samples = [Float](repeating: 0, count: count)
        var words: [ASRResult.Word] = []
        let cycle = 8.0 // 7.0 s speech + 1.0 s pause
        var wordNum = 0

        var clauseStart = 0.0
        while clauseStart < totalSeconds {
            let speechEnd = min(totalSeconds, clauseStart + 7.0)
            // Fill speech samples (300 Hz tone).
            let s0 = Int(clauseStart * Double(sampleRate))
            let s1 = Int(speechEnd * Double(sampleRate))
            for i in s0..<s1 {
                samples[i] = 0.4 * Float(sin(2.0 * Double.pi * 300.0 * Double(i) / Double(sampleRate)))
            }
            // Place words every 0.5 s inside speech.
            var wt = clauseStart + 0.05
            while wt + 0.35 <= speechEnd {
                wordNum += 1
                words.append(ASRResult.Word(text: "w\(wordNum)", start: wt, end: wt + 0.35))
                wt += 0.50
            }
            clauseStart += cycle
        }
        let text = words.map(\.text).joined(separator: " ")
        return (samples, words, text)
    }

    func testShortTakeOf03SecondsAnd12SecondsStaySinglePiece() {
        let short03 = [Float](repeating: 0.2, count: Int(0.3 * Double(sampleRate)))
        let pieces03 = LipTakeChunker.chunk(
            samples: short03,
            words: [ASRResult.Word(text: "hi", start: 0.05, end: 0.25)],
            todayText: "hi"
        )
        XCTAssertEqual(pieces03.count, 1)
        XCTAssertEqual(pieces03[0].sampleRange, 0..<short03.count)
        XCTAssertEqual(pieces03[0].todayText, "hi")

        let exact12 = [Float](repeating: 0.2, count: 12 * sampleRate)
        let pieces12 = LipTakeChunker.chunk(
            samples: exact12,
            words: [ASRResult.Word(text: "twelve", start: 1.0, end: 11.0)],
            todayText: "twelve"
        )
        XCTAssertEqual(pieces12.count, 1)
        XCTAssertEqual(pieces12[0].durationSeconds, 12.0, accuracy: 1e-6)
    }

    func testNinetySecondTakeIsCutAtPausesIntoPiecesAtMost12SecondsEach() {
        let take = makeTakeWithPauses(totalSeconds: 90.0)
        let pieces = LipTakeChunker.chunk(
            samples: take.samples,
            words: take.words,
            todayText: take.text
        )

        XCTAssertGreaterThanOrEqual(pieces.count, 8, "90 s / 12 s requires at least 8 pieces")
        XCTAssertEqual(pieces.first?.sampleRange.lowerBound, 0)
        XCTAssertEqual(pieces.last?.sampleRange.upperBound, take.samples.count)

        // Every piece is strictly <= 12.0 s and contiguous.
        for i in pieces.indices {
            XCTAssertLessThanOrEqual(
                pieces[i].durationSeconds,
                LipTakeChunker.maxPieceSeconds + 1e-9,
                "piece \(i) exceeded 12 s: \(pieces[i].durationSeconds)"
            )
            XCTAssertGreaterThan(pieces[i].sampleRange.count, 0)
            if i > 0 {
                XCTAssertEqual(pieces[i - 1].sampleRange.upperBound, pieces[i].sampleRange.lowerBound)
            }
            // Local word timestamps lie inside [0, durationSeconds].
            for w in pieces[i].words {
                XCTAssertGreaterThanOrEqual(w.start, 0.0)
                XCTAssertLessThanOrEqual(w.end, pieces[i].durationSeconds + 1e-6)
            }
        }

        // Cuts land inside quiet pauses (not in the loud 0.4-amplitude speech).
        for i in 0..<(pieces.count - 1) {
            let cutSample = pieces[i].sampleRange.upperBound
            let winStart = max(0, cutSample - 800)
            let winEnd = min(take.samples.count, cutSample + 800)
            let peak = take.samples[winStart..<winEnd].map(abs).max() ?? 0
            XCTAssertLessThan(peak, 0.05, "cut \(i) at \(Double(cutSample) / Double(sampleRate))s should land in a pause")
        }

        // Every single word from the 90 s take is preserved in exact order with no loss or duplication.
        let rejoined = pieces.map(\.todayText).filter { !$0.isEmpty }.joined(separator: " ")
        XCTAssertEqual(rejoined, take.text)
    }

    func testContinuousNoPauseLongTakeStillRespects12SecondCap() {
        // 30 s continuous audio with no pauses and no word timestamps.
        let count = 30 * sampleRate
        let samples = (0..<count).map { i in
            0.3 * Float(sin(2.0 * Double.pi * 250.0 * Double(i) / Double(sampleRate)))
        }
        let wordsText = (1...60).map { "word\($0)" }.joined(separator: " ")
        let pieces = LipTakeChunker.chunk(
            samples: samples,
            words: [],
            todayText: wordsText
        )

        XCTAssertGreaterThanOrEqual(pieces.count, 3)
        XCTAssertEqual(pieces.first?.sampleRange.lowerBound, 0)
        XCTAssertEqual(pieces.last?.sampleRange.upperBound, count)
        for piece in pieces {
            XCTAssertLessThanOrEqual(piece.durationSeconds, 12.0 + 1e-9)
        }
        XCTAssertEqual(pieces.map(\.todayText).filter { !$0.isEmpty }.joined(separator: " "), wordsText)
    }
}
