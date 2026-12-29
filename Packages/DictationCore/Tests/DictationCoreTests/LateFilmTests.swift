@testable import DictationCore
import Foundation
import XCTest

/// The film of a whisper begins later than its sound: the camera needs a moment, or the person
/// looks up in the middle. The lips know only the end of the sentence then.
final class LateFilmTests: XCTestCase {
    /// What is written beside others. The lips are sure of the words in the film and find each one
    /// before it very unlikely, as a reader does that has no pictures of it.
    private func written(
        first: String, second: String, following own: String?, lips: String, isAlone: Bool = false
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
            LipReading(sentence: lips, sureness: -0.2, chances: { $0.map(looks) })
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
        XCTAssertFalse(LipListeners.isOnlyTheEnd("tovi peka davo", of: "nalu veko bivo ranu sako"))
        XCTAssertFalse(LipListeners.isOnlyTheEnd("tovi peka davo", of: "tovi beka davo"), "as long")
        XCTAssertFalse(LipListeners.isOnlyTheEnd("tovi peka davo", of: nil))
        XCTAssertFalse(LipListeners.isOnlyTheEnd("tovi peka davo", of: ""))
    }
}
