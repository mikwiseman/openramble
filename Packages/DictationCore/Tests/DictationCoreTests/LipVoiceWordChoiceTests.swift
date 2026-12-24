import Foundation
import XCTest
@testable import DictationCore

final class LipVoiceWordChoiceTests: XCTestCase {
    private struct WordChoiceFixtures: Decodable {
        struct Thresholds: Decodable {
            let bothEvidence: Double
            let voiceGuard: Double
            let calibrationBestFit: Double
        }

        struct Case: Decodable {
            let `case`: String
            let voiceEvidence: [Double]
            let bothEvidence: [Double]
            let faceSeen: [Bool]
            let wordIntervalsMs: [[Int]]
            let expectedKeptForm1: [Int]
            let expectedKeptForm2Proven: [Int]
            let expectedKeptForm2Unproven: [Int]
        }

        let thresholds: Thresholds
        let cases: [Case]
    }

    private func loadFixtures() throws -> WordChoiceFixtures {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/lips-voice-word-choice.json")
        let data = try LocalFile.read(url)
        return try JSONDecoder().decode(WordChoiceFixtures.self, from: data)
    }

    func testForm2WordChoiceAndBothGuardsMatchPythonOnRealAMICases() throws {
        let fixtures = try loadFixtures()
        XCTAssertEqual(fixtures.thresholds.bothEvidence, LipVoiceWordDecisionConfig.default.bothEvidenceThreshold)
        XCTAssertEqual(fixtures.thresholds.voiceGuard, LipVoiceWordDecisionConfig.default.voiceGuardThreshold)
        XCTAssertEqual(fixtures.thresholds.calibrationBestFit, LipVoiceWordDecisionConfig.default.calibrationFitThreshold)
        XCTAssertGreaterThanOrEqual(fixtures.cases.count, 6)

        for tc in fixtures.cases {
            let evidence = LipVoiceEvidenceScore(
                voice: tc.voiceEvidence,
                both: tc.bothEvidence,
                faceSeen: tc.faceSeen
            )
            let words = tc.wordIntervalsMs.map {
                LipVoiceWordTiming(startMilliseconds: $0[0], endMilliseconds: $0[1])
            }

            // Guard 2 proven (at exact threshold 0.12 and comfortably above) -> Form 2 runs.
            let provenExact = LipVoiceWordChoice.choose(
                words: words,
                evidence: evidence,
                calibrationBestFit: 0.12,
                enabled: true
            )
            XCTAssertTrue(provenExact.applied, tc.case)
            XCTAssertEqual(provenExact.keptIndices, tc.expectedKeptForm2Proven, tc.case)

            let provenHigh = LipVoiceWordChoice.choose(
                words: words,
                evidence: evidence,
                calibrationBestFit: 0.30,
                enabled: true
            )
            XCTAssertEqual(provenHigh.keptIndices, tc.expectedKeptForm2Proven, tc.case)

            // Guard 2 unproven (0.1199, -0.03, or nil) -> today's text untouched.
            let unprovenFits: [Double?] = [nil, -0.03, 0.11, 0.1199]
            for unprovenFit in unprovenFits {
                let unproven = LipVoiceWordChoice.choose(
                    words: words,
                    evidence: evidence,
                    calibrationBestFit: unprovenFit,
                    enabled: true
                )
                XCTAssertFalse(unproven.applied, "\(tc.case) fit=\(String(describing: unprovenFit))")
                XCTAssertEqual(unproven.keptIndices, tc.expectedKeptForm2Unproven, tc.case)
                XCTAssertEqual(unproven.filterResult, .passThrough(.speakerMatched), tc.case)
            }

            // Form 1 (disable Guard 1 by raising voiceGuardThreshold to +infinity) matches decide.py:kept.
            let form1Config = LipVoiceWordDecisionConfig(voiceGuardThreshold: .infinity)
            let form1 = LipVoiceWordChoice.choose(
                words: words,
                evidence: evidence,
                calibrationBestFit: 0.25,
                enabled: true,
                config: form1Config
            )
            XCTAssertEqual(form1.keptIndices, tc.expectedKeptForm1, "\(tc.case) form1")

            if tc.expectedKeptForm2Proven.count > tc.expectedKeptForm1.count {
                XCTAssertTrue(
                    provenExact.wordOutcomes.contains(.keptByVoiceGuard),
                    "\(tc.case) should record .keptByVoiceGuard for rescued words"
                )
            }
        }
    }

    func testSwitchOffLeavesEveryTakeIdenticalToToday() throws {
        let fixtures = try loadFixtures()
        // Pick the stranger-only take where Form 2 drops every single word when enabled.
        let allDropCase = try XCTUnwrap(fixtures.cases.first { $0.expectedKeptForm2Proven.isEmpty })
        let evidence = LipVoiceEvidenceScore(
            voice: allDropCase.voiceEvidence,
            both: allDropCase.bothEvidence,
            faceSeen: allDropCase.faceSeen
        )
        let words = allDropCase.wordIntervalsMs.map {
            LipVoiceWordTiming(startMilliseconds: $0[0], endMilliseconds: $0[1])
        }

        let enabledResult = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibrationBestFit: 0.50,
            enabled: true
        )
        XCTAssertTrue(enabledResult.applied)
        XCTAssertTrue(enabledResult.keptIndices.isEmpty)
        XCTAssertEqual(enabledResult.filterResult, .suppressAll(score: 0))

        let disabledResult = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibrationBestFit: 0.50,
            enabled: false
        )
        XCTAssertFalse(disabledResult.applied)
        XCTAssertEqual(disabledResult.keptIndices, Array(words.indices))
        XCTAssertEqual(disabledResult.droppedCount, 0)
        XCTAssertEqual(disabledResult.filterResult, .passThrough(.profileNotReady))
    }

    func testASRResultWordTimingRoundsExactMillisecondsWithoutStepDrift() {
        // 0.24 / 0.08 in binary floating point is 2.9999999999999996;
        // rounding to integer milliseconds first preserves 240 / 80 == 3.
        let word = ASRResult.Word(text: "test", start: 0.24, end: 0.48)
        let timing = LipVoiceWordTiming(word: word)
        XCTAssertEqual(timing.startMilliseconds, 240)
        XCTAssertEqual(timing.endMilliseconds, 480)

        // Empty evidence or empty words fail open without crashing.
        let emptyEv = LipVoiceEvidenceScore(voice: [], both: [], faceSeen: [])
        let res = LipVoiceWordChoice.choose(
            words: [timing],
            evidence: emptyEv,
            calibrationBestFit: 0.5,
            enabled: true
        )
        XCTAssertFalse(res.applied)
        XCTAssertEqual(res.keptIndices, [0])
        XCTAssertEqual(res.filterResult, .passThrough(.speakerMatched))

        // Overload accepting ASRResult.Word + unproven LipDelayCalibration fails open cleanly.
        let unprovenCalibration = LipDelayCalibration()
        let asrRes = LipVoiceWordChoice.choose(
            words: [word],
            evidence: LipVoiceEvidenceScore(voice: [-5.0, -5.0, -5.0, -5.0, -5.0, -5.0, -5.0], both: [-5.0, -5.0, -5.0, -5.0, -5.0, -5.0, -5.0], faceSeen: [Bool](repeating: true, count: 7)),
            calibration: unprovenCalibration,
            enabled: true
        )
        XCTAssertFalse(asrRes.applied)
        XCTAssertEqual(asrRes.keptIndices, [0])
        XCTAssertEqual(asrRes.filterResult, .passThrough(.speakerMatched))
        XCTAssertNil(asrRes.keptIndicesForHook)
    }

    func testFitOf0Point3After5SecondsLeavesTextAlone() {
        // Build a calibration with 125 frames (5 s at 25 fps) and bestFit >= 0.3 at interior delay 0.
        var rows: [[Float]] = []
        for t in 0..<125 {
            rows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.25 + 0.05 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        var earRows: [[Float]] = []
        for t in 0..<125 {
            earRows.append((0..<8).map { (c: Int) -> Float in
                // Mix signal with orthogonal component to sit well above 0.3 without hitting 1.0.
                let speed: Double = 0.71 + 0.11 * Double(c)
                let other: Double = 0.8 * cos(Double(t) * speed)
                return Float(0.5 * Double(rows[t][c]) + other)
            })
        }
        var cal5s = LipDelayCalibration()
        cal5s.add(
            lips: LipAudioEmbedding(rows: rows),
            ear: LipAudioEmbedding(rows: earRows),
            seen: [Bool](repeating: true, count: 125)
        )
        XCTAssertEqual(cal5s.totalFrames, 125)
        XCTAssertGreaterThanOrEqual(cal5s.bestFit, 0.3)
        XCTAssertFalse(cal5s.isProven(), "5 s must not prove Guard 2 even at fit >= 0.3")

        // Stranger-like negative evidence where Form 2 would drop the word if proven.
        let evidence = LipVoiceEvidenceScore(
            voice: [Double](repeating: -4.0, count: 10),
            both: [Double](repeating: -6.0, count: 10),
            faceSeen: [Bool](repeating: true, count: 10)
        )
        let words = [
            ASRResult.Word(text: "stranger", start: 0.08, end: 0.40),
            ASRResult.Word(text: "words", start: 0.40, end: 0.72),
        ]

        let result = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibration: cal5s,
            enabled: true
        )
        XCTAssertFalse(result.applied)
        XCTAssertEqual(result.keptIndices, [0, 1])
        XCTAssertNil(result.keptIndicesForHook)

        // Once 30 s (750 pictures) accumulate with the same interior peak, word choice applies.
        var cal30s = cal5s
        for _ in 0..<5 {
            cal30s.add(
                lips: LipAudioEmbedding(rows: rows),
                ear: LipAudioEmbedding(rows: earRows),
                seen: [Bool](repeating: true, count: 125)
            )
        }
        XCTAssertEqual(cal30s.totalFrames, 750)
        XCTAssertTrue(cal30s.isProven())

        let provenResult = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibration: cal30s,
            enabled: true
        )
        XCTAssertTrue(provenResult.applied)
        XCTAssertEqual(provenResult.keptIndices, [])
        XCTAssertEqual(provenResult.keptIndicesForHook, [])
    }

    func testEdgePeakCalibrationLeavesTextAloneEvenAfter30Seconds() {
        var earRows: [[Float]] = []
        for t in 0..<200 {
            earRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.23 + 0.07 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        var lipRows: [[Float]] = []
        for t in 0..<200 {
            lipRows.append(earRows[(t + 10) % 200])
        }
        var edgeCal = LipDelayCalibration(delayRange: -10...10)
        for _ in 0..<4 {
            edgeCal.add(
                lips: LipAudioEmbedding(rows: lipRows),
                ear: LipAudioEmbedding(rows: earRows),
                seen: [Bool](repeating: true, count: 200)
            )
        }
        XCTAssertEqual(edgeCal.bestDelayPictures, 10)
        XCTAssertFalse(edgeCal.isProven())

        let evidence = LipVoiceEvidenceScore(
            voice: [Double](repeating: -4.0, count: 10),
            both: [Double](repeating: -6.0, count: 10),
            faceSeen: [Bool](repeating: true, count: 10)
        )
        let words = [ASRResult.Word(text: "edge", start: 0.08, end: 0.40)]
        let result = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibration: edgeCal,
            enabled: true
        )
        XCTAssertFalse(result.applied)
        XCTAssertNil(result.keptIndicesForHook)
    }

    func testWordStartingPastEvidenceBoundsAndNonFiniteEvidenceFailOpenAsKeptNoFace() {
        // 5 steps (0..400 ms) of strongly negative stranger evidence where in-range words drop.
        let evidence = LipVoiceEvidenceScore(
            voice: [Double](repeating: -6.0, count: 5),
            both: [Double](repeating: -6.0, count: 5),
            faceSeen: [Bool](repeating: true, count: 5)
        )
        let words = [
            LipVoiceWordTiming(startMilliseconds: 80, endMilliseconds: 320),   // in range -> dropped
            LipVoiceWordTiming(startMilliseconds: 400, endMilliseconds: 640),  // rawStart == stepCount -> keptNoFace
            LipVoiceWordTiming(startMilliseconds: 800, endMilliseconds: 1040), // far past end -> keptNoFace
        ]
        let outOfRange = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibrationBestFit: 0.40,
            enabled: true
        )
        XCTAssertTrue(outOfRange.applied)
        XCTAssertEqual(outOfRange.keptIndices, [1, 2], "words starting past evidence must never clamp onto the last step")
        XCTAssertEqual(outOfRange.wordOutcomes, [.dropped, .keptNoFace, .keptNoFace])

        // Non-finite evidence (`NaN` in `both` or `voice`) must fail open as `.keptNoFace`, never drop.
        let nanBothEvidence = LipVoiceEvidenceScore(
            voice: [-6.0, -6.0, -6.0, -6.0, -6.0],
            both: [-6.0, .nan, -6.0, -6.0, -6.0],
            faceSeen: [Bool](repeating: true, count: 5)
        )
        let nanBothChoice = LipVoiceWordChoice.choose(
            words: [LipVoiceWordTiming(startMilliseconds: 80, endMilliseconds: 240)],
            evidence: nanBothEvidence,
            calibrationBestFit: 0.40,
            enabled: true
        )
        XCTAssertEqual(nanBothChoice.keptIndices, [0])
        XCTAssertEqual(nanBothChoice.wordOutcomes, [.keptNoFace])

        let nanVoiceEvidence = LipVoiceEvidenceScore(
            voice: [-6.0, .nan, -6.0, -6.0, -6.0],
            both: [-6.0, -6.0, -6.0, -6.0, -6.0],
            faceSeen: [Bool](repeating: true, count: 5)
        )
        let nanVoiceChoice = LipVoiceWordChoice.choose(
            words: [LipVoiceWordTiming(startMilliseconds: 80, endMilliseconds: 240)],
            evidence: nanVoiceEvidence,
            calibrationBestFit: 0.40,
            enabled: true
        )
        XCTAssertEqual(nanVoiceChoice.keptIndices, [0])
        XCTAssertEqual(nanVoiceChoice.wordOutcomes, [.keptNoFace])
    }
}
