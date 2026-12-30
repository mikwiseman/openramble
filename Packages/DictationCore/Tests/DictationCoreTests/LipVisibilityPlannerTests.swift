import XCTest
@testable import DictationCore

/// Verifies Point 8: when the camera starts late (missing first 0.5 s or 1.0 s),
/// missing pictures are explicitly `faceSeen == false` (never a frozen face),
/// and words without pictures are scored by the ear alone while later words with
/// pictures receive lip reading.
final class LipVisibilityPlannerTests: XCTestCase {
    private let sampleRate = 16_000

    private func makeCuts(
        from start: Double,
        to end: Double,
        delay: Double,
        fps: Double = 25.0
    ) -> [LipCutFrame] {
        var out: [LipCutFrame] = []
        var idx = 0
        while true {
            let t = start + delay + Double(idx) / fps
            if t >= end - 1e-9 { break }
            let marker = UInt8(((idx + 1) % 200) + 1)
            out.append(LipCutFrame(
                timestampSeconds: t,
                lip: [UInt8](repeating: marker, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: marker, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            ))
            idx += 1
        }
        return out
    }

    func testAllWordsBeforeCameraStartsFallsBackCompletelyToEarOnly() {
        let duration = 0.8
        let samples = [Float](repeating: 0.2, count: Int(duration * Double(sampleRate)))
        // Camera is 1.0 s late — arrives after the 0.8 s take ended.
        let cuts = makeCuts(from: 5.0, to: 7.0, delay: 1.0)
        let crops = LipCropAligner.align(cuts: cuts, windowStart: 5.0, windowEnd: 5.8)
        XCTAssertNil(crops)

        let words = [ASRResult.Word(text: "yes", start: 0.1, end: 0.5)]
        let spans = LipVisibilityPlanner.plan(
            samples: samples,
            words: words,
            todayText: "yes",
            crops: crops
        )
        XCTAssertEqual(spans, [.earOnly(text: "yes", words: words)])
    }

    /// The spans are put together from the words, so one without a time would be
    /// missing from the text, and without any there is no telling what the face
    /// was hidden for.
    func testWithoutATimeForEveryWordTheEarKeepsTheWholeText() throws {
        let samples = [Float](repeating: 0.2, count: 4 * sampleRate)
        let hiddenInTheMiddle = makeCuts(from: 0.0, to: 4.0, delay: 0).filter {
            !(1.0..<3.0).contains($0.timestampSeconds)
        }
        let crops = try XCTUnwrap(LipCropAligner.align(cuts: hiddenInTheMiddle, windowStart: 0, windowEnd: 4))
        XCTAssertEqual(crops.faceSeen.first, true)
        XCTAssertEqual(crops.faceSeen.last, true)
        let please = ASRResult.Word(text: "please", start: 0.1, end: 0.5)
        let not = ASRResult.Word(text: "not", start: 1.7, end: 2.0)
        let send = ASRResult.Word(text: "send", start: 3.2, end: 3.6)

        let incomplete: [[ASRResult.Word]] = [
            [],
            [please, send],
            [please, send, not],
            [ASRResult.Word(text: "please not", start: 0.1, end: 0.5), send],
            [please, ASRResult.Word(text: "not", start: 1.7, end: 1.7), send],
            [please, ASRResult.Word(text: "not", start: 0.1, end: 0.5), send],
            [please, not, ASRResult.Word(text: "send", start: 4.1, end: 4.2)],
            [please, ASRResult.Word(text: "not", start: .nan, end: .nan), send],
            [please, ASRResult.Word(text: "not", start: 2.0, end: 1.7), send],
        ]
        for words in incomplete {
            let spans = LipVisibilityPlanner.plan(
                samples: samples, words: words, todayText: "please not send", crops: crops
            )
            guard spans.count == 1, case let .earOnly(text, _) = spans[0] else {
                XCTFail("\(words.count) words: the lips got a part of a text nobody can divide")
                continue
            }
            XCTAssertEqual(text, "please not send")
        }

        let spans = LipVisibilityPlanner.plan(
            samples: samples, words: [please, not, send], todayText: "please  not send", crops: crops
        )
        XCTAssertEqual(spans.map(\.isAudioVisual), [true, false, true], "a time for every word")
    }

    /// The microphone starts a little after the key, at no multiple of 40 ms.
    /// The finished take still has to use the pictures' own clock, because the
    /// running take was read on it.
    func testFinishedTakeKeepsThePicturesOnTheClockOfTheKeyDown() throws {
        let cuts = (0..<60).map { (index: Int) -> LipCutFrame in
            let pixels = [UInt8](repeating: UInt8(index + 1), count: LipCutFrame.pixelsPerCrop)
            let seconds: Double = 10.017 + Double(index) / 30.0
            return LipCutFrame(
                timestampSeconds: seconds, lip: pixels, face: pixels, faceSeen: index < 5 || index > 7
            )
        }
        let snapshot = LipCutTakeSnapshot(
            cameraUID: "cam", audioStartTimestamp: 10.0, audioEndTimestamp: 12.0, cuts: cuts
        )
        let whole = try XCTUnwrap(GridLipCropFinder().alignCrops(from: snapshot, windowStart: 10.0, windowEnd: 12.0))
        let take = try XCTUnwrap(GridLipCropFinder().alignCrops(from: snapshot, windowStart: 10.113, windowEnd: 12.0))

        XCTAssertEqual(take.firstFrameTimestamp, 10.12, accuracy: 1e-9)
        XCTAssertEqual(take.frameCount, 47)
        XCTAssertEqual(take.faceSeen, Array(whole.faceSeen[3...]))
        XCTAssertEqual(take.lip, Array(whole.lip[(3 * LipCropSequence.pixelsPerFrame)...]))
    }
}
