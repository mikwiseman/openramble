import Foundation
import XCTest
@testable import DictationCore

final class SecondReadingDoorTests: XCTestCase {
    private static func timed(_ text: String, offset: Double = 0, step: Double = 0.4) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { index, token in
            let start = offset + Double(index) * step
            return ASRResult.Word(text: String(token), start: start, end: start + 0.3, confidence: 0.7)
        }
    }

    func testUntimedAdmissionTable() {
        let refused = RefusedSound([2 * 16_000..<4 * 16_000, 7 * 16_000..<9 * 16_000])
        let door = SecondReadingDoor(refused)

        let cases: [(name: String, door: SecondReadingDoor, heard: Range<Int>, text: String, expected: String?)] = [
            ("open door passes any non-empty range", .open, 0..<160_000, "Please pack the green lantern.", "Please pack the green lantern."),
            ("open door passes empty range untouched", .open, 0..<0, "Оставь синий пакет.", "Оставь синий пакет."),
            ("strictly before first refusal", door, 0..<2 * 16_000, "Please bring the green lantern.", "Please bring the green lantern."),
            ("strictly between two refusals", door, 4 * 16_000..<7 * 16_000, "Мы идём в магазин.", "Мы идём в магазин."),
            ("strictly after last refusal", door, 9 * 16_000..<10 * 16_000, "Send the letter.", "Send the letter."),
            ("overlaps first refusal", door, 0..<3 * 16_000, "Cancel the violet order.", nil),
            ("overlaps second refusal", door, 5 * 16_000..<8 * 16_000, "Отмени заказ.", nil),
            ("full take spanning refusals", door, 0..<10 * 16_000, "Cancel the violet order.", nil),
            ("empty range under refusal proves nothing", door, 0..<0, "Cancel the violet order.", nil),
        ]

        for entry in cases {
            XCTAssertEqual(entry.door.admit(untimed: entry.text, heard: entry.heard), entry.expected, entry.name)
        }
    }

    func testTimedAdmissionTable() {
        let refused = RefusedSound(4 * 16_000..<8 * 16_000)
        let door = SecondReadingDoor(refused)
        let owner = "please bring the green lantern"
        let other = "cancel the violet order"
        let ownerWords = Self.timed(owner, offset: 0.2)
        let otherWords = Self.timed(other, offset: 5.0)
        let afterWords = Self.timed("tomorrow", offset: 8.5)
        let full = 0..<10 * 16_000
        let prefix = 0..<4 * 16_000

        let cases: [(name: String, door: SecondReadingDoor, heard: Range<Int>, text: String, words: [ASRResult.Word], expected: String?)] = [
            ("open door passes untimed text untouched", .open, full, owner, [], owner),
            ("open door passes partially timed text untouched", .open, full, owner + " " + other, ownerWords, owner + " " + other),
            ("allowed prefix passes untimed text whole", door, prefix, owner + " carefully", [], owner + " carefully"),
            ("refused overlap rejects untimed text", door, full, owner + " " + other, [], nil),
            ("refused overlap rejects partially timed text", door, full, owner + " " + other, ownerWords, nil),
            ("refused overlap rejects mismatched text and words", door, full, "please steal the green lantern", ownerWords, nil),
            ("completely timed strips refused words and keeps before+after", door, full, owner + " " + other + " tomorrow", ownerWords + otherWords + afterWords, owner + " tomorrow"),
            ("completely timed keeps exact punctuation/markers when all words allowed", door, full, "please bring\u{2029}the green lantern", ownerWords, "please bring\u{2029}the green lantern"),
            ("completely timed rejects when every word falls in refused stretch", door, full, other, otherWords, nil),
            ("completely timed drops non-finite and reversed timestamps", door, full, "keep drop-nan drop-rev", [
                ASRResult.Word(text: "keep", start: 0.2, end: 0.5),
                ASRResult.Word(text: "drop-nan", start: .nan, end: 0.8),
                ASRResult.Word(text: "drop-rev", start: 1.5, end: 1.0),
            ], "keep"),
            ("empty text with empty words stays empty", door, full, "", [], ""),
            ("empty text with stray words is rejected", door, full, "", otherWords, nil),
            ("Russian completely timed strips refused words", door, full, "оставь синий пакет отмени заказ",
             Self.timed("оставь синий пакет", offset: 0.5) + Self.timed("отмени заказ", offset: 5.0),
             "оставь синий пакет"),
        ]

        for entry in cases {
            let result = ASRResult(
                text: entry.text,
                words: entry.words,
                audioDuration: 10,
                processingDuration: 0,
                usedSpeakerConditioning: true,
                engineRun: 9
            )
            let admitted = entry.door.admit(result, heard: entry.heard)
            XCTAssertEqual(admitted?.text, entry.expected, entry.name)
            if entry.expected != nil {
                XCTAssertEqual(admitted?.engineRun, 9, entry.name)
            }
        }
    }

    func testAllowedAudioPrefixAndLikenessRows() {
        let prefixSamples = [Float](repeating: 0.21, count: 2 * 16_000)
        let refusedSamples = [Float](repeating: 0.42, count: 2 * 16_000)
        let tailSamples = [Float](repeating: 0.12, count: 1 * 16_000)
        let full = prefixSamples + refusedSamples + tailSamples

        // Open door returns exact buffer and ranges without alteration.
        XCTAssertEqual(SecondReadingDoor.open.allowedRanges(in: full.indices), [full.indices])
        XCTAssertEqual(SecondReadingDoor.open.allowedAudio(in: full), full)
        XCTAssertEqual(SecondReadingDoor.open.untimedInput(of: full)?.heard, full.indices)

        // Middle refusal: allowedAudio excludes 0.42; untimedInput returns only prefix (0..<2s).
        let midDoor = SecondReadingDoor(RefusedSound(2 * 16_000..<4 * 16_000))
        XCTAssertEqual(midDoor.allowedRanges(in: full.indices), [0..<2 * 16_000, 4 * 16_000..<5 * 16_000])
        let allowed = midDoor.allowedAudio(in: full)
        XCTAssertEqual(allowed.count, 3 * 16_000)
        XCTAssertFalse(allowed.contains(0.42))
        XCTAssertTrue(allowed.contains(0.21))
        XCTAssertTrue(allowed.contains(0.12))
        let untimed = midDoor.untimedInput(of: full)
        XCTAssertEqual(untimed?.heard, 0..<2 * 16_000)
        XCTAssertEqual(untimed?.samples, prefixSamples)

        // Leading refusal: no untimed prefix, but allowedAudio keeps the suffix.
        let leadDoor = SecondReadingDoor(RefusedSound(0..<4 * 16_000))
        XCTAssertNil(leadDoor.untimedInput(of: full))
        XCTAssertEqual(leadDoor.allowedAudio(in: full), tailSamples)

        // Whole refusal: no allowed audio and no untimed prefix.
        let wholeDoor = SecondReadingDoor(RefusedSound.whole(full.count))
        XCTAssertFalse(wholeDoor.hasAllowedSound(in: full.indices))
        XCTAssertTrue(wholeDoor.allowedAudio(in: full).isEmpty)
        XCTAssertNil(wholeDoor.untimedInput(of: full))

        // 80 ms lock rows and whisper steps: refused rows excluded.
        // step = 1280 -> 2s = 25 rows, 4s = 50 rows, 5s = 62.5 rows.
        let lock = (0..<62).flatMap { i -> [Float] in
            let v: Float = (25..<50).contains(i) ? 0.99 : 0.11
            return [v, v, 0, 1]
        }
        let allowedLock = midDoor.allowedLock(lock)
        XCTAssertEqual(allowedLock.count, (62 - 25) * 4)
        XCTAssertFalse(allowedLock.contains(0.99))

        let steps = (0..<62).map { i -> WhisperMode.Step in
            let other = (25..<50).contains(i)
            return WhisperMode.Step(spokenLong: 0.02, whisperedLong: other ? 0.62 : 0.02, loudness: other ? 1 : 0, isVoiced: true)
        }
        let allowedSteps = midDoor.allowedWhisperSteps(steps)
        XCTAssertEqual(allowedSteps.count, 62 - 25)
        XCTAssertTrue(allowedSteps.allSatisfy { $0.whisperedLong == 0.02 })
    }
}
