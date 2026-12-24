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

    func testConsecutiveHalfSlotTiesAlwaysGoToTheLaterSlot() {
        for start in [0.0, 10.0, 1_000_000.0] {
            let grid = LipPictureGrid(start: start)
            for i in 0..<75 {
                let t = start + 0.5 + Double(i) / 25
                XCTAssertEqual(grid.slot(at: t), 13 + i)
                XCTAssertEqual(grid.slot(at: t - 0.000_001), 12 + i)
                XCTAssertEqual(grid.slot(at: t + 0.000_001), 13 + i)
            }
        }
    }

    func testCameraLateByHalfSecondMarksMissingFramesAndScoresFirstWordsByEarAlone() {
        let duration = 3.0
        let samples = [Float](repeating: 0.2, count: Int(duration * Double(sampleRate)))
        let cuts = makeCuts(from: 10.0, to: 13.0, delay: 0.5)
        let crops = LipCropAligner.align(cuts: cuts, windowStart: 10.0, windowEnd: 13.0)
        XCTAssertNotNil(crops)
        guard let crops else { return }

        XCTAssertEqual(crops.frameCount, 75)
        // First 0.5 s (~12 frames, 0.00..0.44 s) must be unseen with zero pixels (never frozen).
        let firstSeen = crops.faceSeen.firstIndex(of: true)
        XCTAssertNotNil(firstSeen)
        XCTAssertGreaterThanOrEqual(firstSeen ?? 0, 12)
        XCTAssertEqual(firstSeen, 13)
        XCTAssertTrue(crops.faceSeen.dropFirst(13).allSatisfy { $0 })
        for missingIdx in 0..<(firstSeen ?? 0) {
            XCTAssertFalse(crops.faceSeen[missingIdx])
            let off = missingIdx * LipCropSequence.pixelsPerFrame
            let lipSlice = crops.lip[off..<(off + LipCropSequence.pixelsPerFrame)]
            let faceSlice = crops.face[off..<(off + LipCropSequence.pixelsPerFrame)]
            XCTAssertTrue(lipSlice.allSatisfy { $0 == 0 }, "missing frame \(missingIdx) must never hold a frozen lip")
            XCTAssertTrue(faceSlice.allSatisfy { $0 == 0 }, "missing frame \(missingIdx) must never hold a frozen face")
        }

        let words = [
            ASRResult.Word(text: "Hello", start: 0.05, end: 0.42),
            ASRResult.Word(text: "the", start: 0.60, end: 0.85),
            ASRResult.Word(text: "bat", start: 0.90, end: 1.30),
            ASRResult.Word(text: "sat", start: 1.35, end: 1.75),
        ]
        let spans = LipVisibilityPlanner.plan(
            samples: samples,
            words: words,
            todayText: "Hello the bat sat",
            crops: crops
        )

        XCTAssertEqual(spans.count, 2)
        if case let .earOnly(text, earWords) = spans[0] {
            XCTAssertEqual(text, "Hello")
            XCTAssertEqual(earWords.map(\.text), ["Hello"])
        } else {
            XCTFail("Expected leading unseen word to be scored by ear alone")
        }

        if case let .audioVisual(sampleRange, subCrops, avText, avWords) = spans[1] {
            XCTAssertEqual(avText, "the bat sat")
            XCTAssertEqual(avWords.map(\.text), ["the", "bat", "sat"])
            XCTAssertGreaterThanOrEqual(sampleRange.lowerBound, Int(0.45 * Double(sampleRate)))
            XCTAssertEqual(subCrops.faceSeen.first, true, "visual span should start on a seen frame")
            XCTAssertTrue(subCrops.isValid)
        } else {
            XCTFail("Expected trailing seen words to be audio-visual")
        }
    }

    func testCameraLateByOneSecondMarksFirst25FramesUnseenAndScoresOpeningByEarAlone() {
        let duration = 4.0
        let samples = [Float](repeating: 0.2, count: Int(duration * Double(sampleRate)))
        let cuts = makeCuts(from: 20.0, to: 24.0, delay: 1.0)
        let crops = LipCropAligner.align(cuts: cuts, windowStart: 20.0, windowEnd: 24.0)
        XCTAssertNotNil(crops)
        guard let crops else { return }

        XCTAssertEqual(crops.frameCount, 100)
        // First 1.0 s = frames 0..<25 are strictly unseen with zeroed pixels.
        for missingIdx in 0..<25 {
            XCTAssertFalse(crops.faceSeen[missingIdx], "frame \(missingIdx) must be unseen")
            let off = missingIdx * LipCropSequence.pixelsPerFrame
            XCTAssertTrue(crops.lip[off..<(off + LipCropSequence.pixelsPerFrame)].allSatisfy { $0 == 0 })
            XCTAssertTrue(crops.face[off..<(off + LipCropSequence.pixelsPerFrame)].allSatisfy { $0 == 0 })
        }
        XCTAssertTrue(crops.faceSeen[25])

        let words = [
            ASRResult.Word(text: "Good", start: 0.05, end: 0.40),
            ASRResult.Word(text: "morning", start: 0.45, end: 0.92),
            ASRResult.Word(text: "the", start: 1.08, end: 1.28),
            ASRResult.Word(text: "bat", start: 1.32, end: 1.72),
            ASRResult.Word(text: "sat", start: 1.76, end: 2.16),
        ]
        let spans = LipVisibilityPlanner.plan(
            samples: samples,
            words: words,
            todayText: "Good morning the bat sat",
            crops: crops
        )

        XCTAssertEqual(spans.count, 2)
        if case let .earOnly(text, earWords) = spans[0] {
            XCTAssertEqual(text, "Good morning")
            XCTAssertEqual(earWords.map(\.text), ["Good", "morning"])
        } else {
            XCTFail("Expected opening 1.0 s words to be ear-only")
        }

        if case let .audioVisual(sampleRange, subCrops, avText, avWords) = spans[1] {
            XCTAssertEqual(avText, "the bat sat")
            XCTAssertEqual(avWords.map(\.text), ["the", "bat", "sat"])
            XCTAssertGreaterThanOrEqual(sampleRange.lowerBound, 16_000)
            XCTAssertEqual(subCrops.faceSeen.first, true)
            XCTAssertEqual(subCrops.frameCount, 75)
        } else {
            XCTFail("Expected words after 1.0 s to be audio-visual")
        }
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

    /// Every word has pictures, but the camera woke up inside the first one. The
    /// ear keeps the whole take and the reader starts with the first picture.
    func testReaderStartsWithTheFirstPictureAndTheEarKeepsTheWholeTake() throws {
        let samples = [Float](repeating: 0.2, count: 2 * sampleRate)
        let cuts = makeCuts(from: 0.0, to: 2.0, delay: 0.2)
        let crops = try XCTUnwrap(LipCropAligner.align(cuts: cuts, windowStart: 0.0, windowEnd: 2.0))
        XCTAssertEqual(crops.faceSeen.firstIndex(of: true), 5)
        let words = [
            ASRResult.Word(text: "send", start: 0.08, end: 0.60),
            ASRResult.Word(text: "it", start: 0.70, end: 1.00),
        ]
        let spans = LipVisibilityPlanner.plan(samples: samples, words: words, todayText: "send it", crops: crops)

        guard spans.count == 1, case let .audioVisual(sampleRange, seen, text, _) = spans[0] else {
            return XCTFail("one span for the whole take")
        }
        XCTAssertEqual(sampleRange, 0..<samples.count)
        XCTAssertEqual(text, "send it")
        XCTAssertEqual(seen.frameCount, 45)
        XCTAssertEqual(seen.faceSeen.first, true)
        XCTAssertEqual(seen.firstFrameTimestamp, 0.2, accuracy: 1e-9)
    }
}
