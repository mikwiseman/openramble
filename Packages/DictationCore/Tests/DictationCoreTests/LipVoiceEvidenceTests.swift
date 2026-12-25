import Foundation
import XCTest
@testable import DictationCore

final class LipVoiceEvidenceTests: XCTestCase {
    private struct EvidenceFixtures: Decodable {
        struct Case: Decodable {
            let `case`: String
            let fddt: [[Float]]
            let lipFeatures: [[Float]]
            let expectedVoiceEvidence: [Double]
            let expectedBothEvidence: [Double]
            let expectedVoiceFeatureRows: [String: [Double]]?
            let expectedBothFeatureRows: [String: [Double]]?
        }

        let cases: [Case]
    }

    private func loadWeights() throws -> LipVoiceWeights {
        if let bundled = LipVoiceWeights.bundled {
            return bundled
        }
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/DictationCore/Resources/lips-voice-final.bin")
        let data = try LocalFile.read(url)
        return try XCTUnwrap(LipVoiceWeights(data: data))
    }

    private func loadFixtures() throws -> EvidenceFixtures {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/lips-voice-evidence.json")
        let data = try LocalFile.read(url)
        return try JSONDecoder().decode(EvidenceFixtures.self, from: data)
    }

    func testEvidencePer80msMatchesPythonOnRealAMICases() throws {
        let weights = try loadWeights()
        let scorer = LipVoiceEvidence(weights: weights)
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.cases.count, 5)

        for tc in fixtures.cases {
            let fddt = tc.fddt.map {
                VoiceConditioningStep(shortSimilarity: $0[0], longSimilarity: $0[1], loudness: $0[2], voiced: $0[3])
            }
            let lips = tc.lipFeatures.map {
                LipFeatureStep(
                    faceSeen: $0[0] > 0,
                    fit2s: $0[1],
                    fit1s: $0[2],
                    lipMotion1s: $0[3],
                    openingNow: $0[4],
                    openingMotion: $0[5]
                )
            }

            if let spotVoice = tc.expectedVoiceFeatureRows {
                let feats = LipVoiceEvidence.voiceFeatures(fddt: fddt)
                for (key, expectedRow) in spotVoice {
                    let rowIndex = try XCTUnwrap(Int(key))
                    XCTAssertEqual(feats[rowIndex].count, expectedRow.count, "\(tc.case) voiceFeat[\(rowIndex)]")
                    for (j, expected) in expectedRow.enumerated() {
                        XCTAssertEqual(feats[rowIndex][j], expected, accuracy: 1e-4, "\(tc.case) voiceFeat[\(rowIndex)][\(j)]")
                    }
                }
            }

            if let spotBoth = tc.expectedBothFeatureRows {
                let feats = LipVoiceEvidence.bothFeatures(fddt: fddt, lipFeatures: lips)
                for (key, expectedRow) in spotBoth {
                    let rowIndex = try XCTUnwrap(Int(key))
                    XCTAssertEqual(feats[rowIndex].count, expectedRow.count, "\(tc.case) bothFeat[\(rowIndex)]")
                    for (j, expected) in expectedRow.enumerated() {
                        XCTAssertEqual(feats[rowIndex][j], expected, accuracy: 1e-4, "\(tc.case) bothFeat[\(rowIndex)][\(j)]")
                    }
                }
            }

            let score = scorer.score(fddt: fddt, lipFeatures: lips)
            XCTAssertEqual(score.voice.count, tc.expectedVoiceEvidence.count, tc.case)
            XCTAssertEqual(score.both.count, tc.expectedBothEvidence.count, tc.case)
            XCTAssertEqual(score.faceSeen, lips.map(\.faceSeen), tc.case)

            for t in 0..<score.voice.count {
                XCTAssertEqual(score.voice[t], tc.expectedVoiceEvidence[t], accuracy: 1e-4, "\(tc.case) voice[\(t)]")
                XCTAssertEqual(score.both[t], tc.expectedBothEvidence[t], accuracy: 1e-4, "\(tc.case) both[\(t)]")
            }
        }
    }

    func testFlatFDDTParsingAndEmptyInputs() throws {
        let steps = VoiceConditioningStep.fromFlatFDDT([0.5, 0.6, -0.2, 1.0, 0.1, 0.2, -0.8, 0.0])
        XCTAssertEqual(steps.count, 2)
        XCTAssertTrue(steps[0].isVoiced)
        XCTAssertFalse(steps[1].isVoiced)
        XCTAssertEqual(steps[1].shortSimilarity, 0.1)
        XCTAssertEqual(steps[1].longSimilarity, 0.2)

        // Trailing partial row (< 4 floats) is ignored cleanly rather than crashing.
        XCTAssertEqual(VoiceConditioningStep.fromFlatFDDT([0.1, 0.2, 0.3]).count, 0)

        let weights = try loadWeights()
        let empty = LipVoiceEvidence(weights: weights).score(fddt: [], lipFeatures: [])
        XCTAssertTrue(empty.voice.isEmpty)
        XCTAssertTrue(empty.both.isEmpty)
        XCTAssertTrue(empty.faceSeen.isEmpty)
    }
}
