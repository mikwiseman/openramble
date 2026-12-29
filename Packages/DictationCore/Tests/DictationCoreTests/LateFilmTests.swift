@testable import DictationCore
import Foundation
import XCTest

/// The film of a whisper begins later than its sound: the camera needs a moment, or the person
/// looks up in the middle. The lips know only the end of the sentence then.
final class LateFilmTests: XCTestCase {
    /// What is written beside others. The lips are sure of the words in the film and find each one
    /// before it very unlikely, as a reader does that has no pictures of it.
    private func written(
        first: String, second: String, following own: String?, lips: String, isAlone: Bool = false, gap: Double = 0.6
    ) async -> String? {
        let looks: @Sendable (String) -> [Double] = { text in
            let words = text.split(separator: " ").map(String.init), seen = Set(lips.split(separator: " ").map(String.init))
            return words.map { seen.contains($0) ? -0.2 : -8 } + [-0.2]
        }
        let listeners = LipListeners(
            judge: { texts, _ in
                texts.map { .init(chances: Array(repeating: -0.6, count: $0.split(separator: " ").count + 1), written: $0) }
            },
            follow: own.map { own in { @Sendable _, _ in own } }, likeness: { _ in [0.5] }
        )
        let look = LipLook(mouth: KnownMouth(), read: {
            var reading = LipReading(sentence: lips, sureness: -0.2, chances: { $0.map(looks) })
            reading.gap = gap
            return reading
        })
        return await listeners.sentence(
            first: first, second: second, isAlone: isAlone, isProven: true, look: look,
            in: Array(repeating: 0.1, count: 48_000)
        )?.text
    }

    func testTheBeginningThatTheCameraMissedStays() async {
        let all = "meet me at the station"
        for lips in ["me at the station", "at the station", "at the nation"] {
            let text = await written(first: all, second: "meet us at the station", following: all, lips: lips)
            XCTAssertEqual(text?.hasPrefix("meet"), true, "\(lips): \(text ?? "nothing")")
        }
        let long = "please send the new file to anna today"
        let text = await written(first: long, second: "please send a new file to anna today", following: long, lips: "file to anna today")
        XCTAssertEqual(text?.hasPrefix("please send"), true, text ?? "nothing")
    }

    /// The reading that follows the voice brought nothing. The first one stands there then, and
    /// the lips have only its end.
    func testTheBeginningStaysAlsoWhereNothingFollowedTheVoice() async {
        let all = "meet me at the station", other = "meet us at the station", part = "me at the station"
        for own in [nil, ""] {
            let late = await written(first: all, second: other, following: own, lips: part)
            XCTAssertNotEqual(late, part, own ?? "no such reader")
            let whole = await written(first: all, second: other, following: own, lips: part, gap: 0.1)
            XCTAssertEqual(whole, part, "the camera saw all of it: \(own ?? "no such reader")")
        }
    }

    /// Alone in the room the rule without a camera decides then, and it has every word, too.
    func testAloneNothingIsCutEither() async {
        let text = await written(
            first: "meet me at a station", second: "meet us at the station", following: nil, lips: "at the station", isAlone: true
        )
        XCTAssertNotEqual(text, "at the station")
    }

    /// The lips still correct a word, and still lead where the ears heard somebody else.
    func testTheLipsStillHaveTheirSay() async {
        let whole = await written(
            first: "send the blue file", second: "send a few files", following: "send the blue file", lips: "send the new file"
        )
        XCTAssertEqual(whole, "send the new file")
        XCTAssertFalse(LipListeners.isOnlyAPart("tovi peka davo", of: "nalu ziku bixi runu sakuzi"))
        XCTAssertFalse(LipListeners.isOnlyAPart("tovi peka davo", of: "tovi beka davo"), "as long")
        XCTAssertFalse(LipListeners.isOnlyAPart("tovi peka davo", of: nil))
        XCTAssertFalse(LipListeners.isOnlyAPart("tovi peka davo", of: ""))
        XCTAssertTrue(LipListeners.isOnlyAPart("peka tavo", of: "tovi peka davo luma"), "somebody looked away at the end")
    }

    /// The camera saw all of it: what the ears have before that nobody said.
    func testWhereNothingIsMissingTheLipsMayLeaveAWordOut() async {
        let text = await written(
            first: "um at the station", second: "um at the nation", following: "um at the station", lips: "at the station", gap: 0.1
        )
        XCTAssertEqual(text, "at the station")
    }

    func testHowLongTheMouthWasNotSeen() {
        func gap(_ seen: ClosedRange<Double>, away: ClosedRange<Double>? = nil) -> Double {
            let size = LipCropSequence.pixelsPerFrame
            let cuts = (0..<100).map { index -> LipCutFrame in
                let time = Double(index) / 25
                let isSeen = seen.contains(time) && away?.contains(time) != true
                return LipCutFrame(
                    timestampSeconds: time, lip: Array(repeating: 1, count: size), face: Array(repeating: 1, count: size), faceSeen: isSeen
                )
            }
            let film = LipFilm(LipCutTakeSnapshot(cameraUID: "film", audioStartTimestamp: 0, audioEndTimestamp: 4, cuts: cuts))
            guard case let .success(crops) = film.crops(ofSoundFrom: 0, lasting: 4) else { return -1 }
            return LipFilm.gap(in: crops, from: 0, lasting: 4)
        }
        XCTAssertEqual(gap(0...4), 0, accuracy: 0.05)
        XCTAssertEqual(gap(0.6...4), 0.6, accuracy: 0.05)
        XCTAssertEqual(gap(0...4, away: 2...2.8), 0.8, accuracy: 0.09)
        XCTAssertEqual(gap(0...3), 1, accuracy: 0.09)
    }
}
