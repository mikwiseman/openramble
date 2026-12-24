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
    }
}
