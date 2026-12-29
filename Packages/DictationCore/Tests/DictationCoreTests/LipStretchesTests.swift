import XCTest
@testable import DictationCore

final class LipStretchesTests: XCTestCase {
    private typealias Heard = LipStretches.Heard

    /// A noise of `seconds` that is quiet for a third of a second at each of `pauses`.
    private func whisper(_ seconds: Double, quietAt pauses: [Double]) -> [Float] {
        var random = SystemRandomNumberGenerator()
        return (0..<Int(seconds * 16_000)).map { index in
            let time = Double(index) / 16_000
            let level: Float = pauses.contains { abs($0 - time) < 0.17 } ? 0.002 : 0.05
            return level * Float.random(in: -1...1, using: &random)
        }
    }

    private func film(_ pictures: Int, unseen: Range<Int> = 0..<0, from first: Double = 0) -> LipCropSequence {
        let bytes = [UInt8](repeating: 1, count: pictures * LipCropSequence.pixelsPerFrame)
        return LipCropSequence(
            frameCount: pictures, lip: bytes, face: bytes, faceSeen: (0..<pictures).map { !unseen.contains($0) },
            firstFrameTimestamp: first
        )
    }

    func testALongWhisperIsCutInItsPauses() {
        XCTAssertEqual(LipStretches.cuts(of: whisper(12, quietAt: [6])), [], "that is read at once")
        let cuts = LipStretches.cuts(of: whisper(28, quietAt: [3, 8, 14.5, 21, 27]))
        XCTAssertEqual(cuts.count, 3)
        for (cut, pause) in zip(cuts, [8, 14.5, 21]) { XCTAssertEqual(cut, pause, accuracy: 0.2) }
        for seconds in stride(from: 12.1, through: 30, by: 1.7) {
            let ends = [0] + LipStretches.cuts(of: whisper(seconds, quietAt: [])) + [seconds]
            for (from, to) in zip(ends, ends.dropFirst()) {
                XCTAssertLessThanOrEqual(to - from, LipReadingPolicy.longestTakeSeconds, "\(seconds)")
                XCTAssertGreaterThan(to - from, 2, "\(seconds)")
            }
        }
        XCTAssertFalse(LipStretches.cuts(of: [Float](repeating: 0, count: 16_000 * 20)).isEmpty, "nothing but silence")
    }

    func testTheFilmIsCutWhereTheSoundIs() {
        // The first picture came 0.4 s before the sound began.
        let whole = LipStretches.stretches(of: film(510, from: 99.6), soundFrom: 100, lasting: 20, cutAt: [8])
        XCTAssertEqual(whole, [.init(pictures: 0..<210, end: 8), .init(pictures: 210..<510, end: 20)])
        // Nobody was in the picture for most of the first stretch.
        let half = LipStretches.stretches(of: film(500, unseen: 60..<200, from: 100), soundFrom: 100, lasting: 20, cutAt: [8])
        XCTAssertEqual(half, [.init(pictures: 0..<0, end: 8), .init(pictures: 200..<500, end: 20)])
        // The person came into the picture after 9 seconds.
        let late = LipStretches.stretches(of: film(275, from: 109), soundFrom: 100, lasting: 20, cutAt: [8])
        XCTAssertEqual(late, [.init(pictures: 0..<0, end: 8), .init(pictures: 0..<275, end: 20)])
    }

    func testAllEarsAreCutBetweenTheSameTwoWords() {
        func at(_ text: String, from start: Double = 0.5) -> [Heard] {
            text.split(separator: " ").enumerated().map { Heard(text: String($1), middle: Double($0) + start) }
        }
        let heard = at("send the blue file and call him in march")
        func split(_ text: String, own: [Heard] = []) -> [String] {
            LipStretches.split(LipStretches.timed(text, own: own, beside: heard, lasting: 9), at: [4, 7])
        }
        XCTAssertEqual(split("Send the blue file. And call him in March."), ["Send the blue file.", "And call him", "in March."])
        XCTAssertEqual(split("Send the blue pile and call them in March"), ["Send the blue pile", "and call them", "in March"])
        XCTAssertEqual(split("Send file and call him"), ["Send file", "and call him", ""], "words are missing")
        XCTAssertEqual(split(""), ["", "", ""])
        // Here only their own seconds tell on which side of the cut they are.
        let other = "bring me one green file and call him in march"
        XCTAssertEqual(split(other, own: at(other, from: -0.4))[0], "bring me one green file")
        let louder = "open it and see what file and call him in march"
        XCTAssertEqual(split(louder)[0], "open it and see what file")
        XCTAssertEqual(split("nothing like it was ever said there").joined(separator: " "), "nothing like it was ever said there")
        // Nobody heard anything else.
        let alone = LipStretches.timed("one two three", own: [], beside: [], lasting: 8)
        XCTAssertEqual(alone.map(\.middle), [2, 4, 6])
        XCTAssertEqual(LipStretches.timed("one two", own: at("one two"), beside: [], lasting: 8).map(\.middle), [0.5, 1.5])
    }

    /// The English model's seconds jump about.
    func testNoWordIsCutOutOfItsSentence() {
        XCTAssertEqual(LipStretches.rising([1, 2, 3, 5]), [1, 2, 3, 5])
        XCTAssertEqual(LipStretches.rising([1, 9, 2, 3, 4]), [1, 2, 2, 3, 4])
        XCTAssertEqual(LipStretches.rising([]), [])
        let text = "send the blue file and call him in march"
        let middles = [0.4, 0.9, 6.5, 1.8, 2.4, 5.2, 2.9, 5.8, 6.3]
        let heard = zip(text.split(separator: " "), middles).map { Heard(text: String($0), middle: $1) }
        let parts = LipStretches.split(LipStretches.timed(text, own: heard, beside: [], lasting: 8), at: [4])
        XCTAssertEqual(parts.joined(separator: " "), text)
        XCTAssertTrue(["send the blue file and", "send the blue file and call him"].contains(parts[0]), parts[0])
    }

    /// Where an ear wrote somebody else's words first, nobody knows when the person's were said. The lips do.
    func testTheLipsKnowWhereASentenceBelongs() {
        let lips = ["send the blue pile and call him", "in march or may", "bring me one green file"]
        func split(_ text: String, _ middles: (Int) -> Double, like lips: [String] = lips) -> [String] {
            let words = text.split(separator: " ").enumerated().map { Heard(text: String($1), middle: middles($0)) }
            return LipStretches.split(words, at: [4, 8], like: lips)
        }
        let text = "Send the blue file and call him in March or May, bring me one green file"
        let right = ["Send the blue file and call him", "in March or May,", "bring me one green file"]
        XCTAssertEqual(split(text) { Double($0) * 0.75 }, right, "at their own time")
        XCTAssertEqual(split(text) { 6 + Double($0) * 0.4 }, right, "all of them seconds too late")
        XCTAssertEqual(split(text) { _ in 1 }, right)
        // Lips that saw nothing useful leave it to the time.
        let blind = ["", "", ""]
        XCTAssertEqual(split("one two three four five six", { Double($0) * 2 + 0.5 }, like: blind), ["one two", "three four", "five six"])
        XCTAssertEqual(split("one two three. four five six", { Double($0) * 2 + 0.5 }, like: blind).joined(separator: " "), "one two three. four five six")
        XCTAssertEqual(split("", { _ in 0 }), ["", "", ""])
        // Without a letter in it a word goes with its neighbours.
        XCTAssertEqual(split("Send the blue file – and call him", { Double($0) * 0.4 }), ["Send the blue file – and call him", "", ""])
        // One stretch has all of it.
        let one = [Heard(text: "in", middle: 1), Heard(text: "march", middle: 2)]
        XCTAssertEqual(LipStretches.split(one, at: [], like: ["send"]), ["in march"])
    }

    func testTheChancesGoWithTheirWords() {
        XCTAssertEqual(LipStretches.split([-1, -2, -3, -9], as: ["one two", "", "three"]), [[-1, -2], [], [-3, -9]])
        XCTAssertEqual(LipStretches.split([-1, -9], as: ["one", ""]), [[-1, -9], []], "the end goes with the last word")
        XCTAssertEqual(LipStretches.split([Double](), as: ["one", "two"]), [[], []], "nobody could tell")
        XCTAssertEqual(LipStretches.split([-9], as: ["", ""]), [[], []], "an ear that heard nothing has only its end")
        XCTAssertNil(LipStretches.split([-1, -2, -9], as: ["one two", "three"]))
        XCTAssertEqual(LipStretches.split("One, two. Three!", as: ["one two", "three"]), ["One, two.", "Three!"])
        XCTAssertNil(LipStretches.split("One two", as: ["one two", "three"]) as [String]?)
    }
}
