import Foundation
import XCTest
@testable import DictationCore

final class LipVoiceMatcherTests: XCTestCase {
    private struct MatcherFixtures: Decodable {
        struct MelCase: Decodable {
            let `case`: String
            let pcmInt16: [Int16]
            let expectedMel: [[Double]]
            let expectedEarIn: [[Float]]
            let expectedEarEmbedding: [[Float]]
        }

        struct LipCase: Decodable {
            let `case`: String
            let openings: [Float]
            let widths: [Float]
            let seen: [Bool]
            let mouthPixels: [[UInt8]]
            let expectedLipInSampleRows: [String: [Float]]
            let expectedLipEmbedding: [[Float]]
        }

        struct EndToEndCase: Decodable {
            let `case`: String
            let pcmInt16: [Int16]
            let openings: [Float]
            let widths: [Float]
            let seen: [Bool]
            let mouthPixels: [[UInt8]]
            let stepCount: Int
            let expectedDelay0: [[Float]]
            let expectedDelayPos2: [[Float]]
            let expectedDelayNeg1: [[Float]]
        }

        struct EmbeddingCase: Decodable {
            let `case`: String
            let lipEmbedding: [[Float]]
            let earEmbedding: [[Float]]
            let openings: [Float]
            let seen: [Bool]
            let delayPictures: Int
            let stepCount: Int
            let expectedLocal12Corr: [Double]
            let expectedLocal12LipStd: [Double]
            let expectedLocal25Corr: [Double]
            let expectedLipFeatures: [[Float]]
        }

        let melCases: [MelCase]
        let lipCases: [LipCase]
        let endToEndLipFeatureCase: EndToEndCase
        let lipFeatureEmbeddingCases: [EmbeddingCase]
    }

    private func fixturesURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/\(name)")
    }

    private func loadWeights() throws -> LipVoiceWeights {
        if let bundled = LipVoiceWeights.bundled {
            return bundled
        }
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DictationCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DictationCore
            .appending(path: "Sources/DictationCore/Resources/lips-voice-final.bin")
        let data = try LocalFile.read(url)
        return try XCTUnwrap(LipVoiceWeights(data: data))
    }

    private func loadFixtures() throws -> MatcherFixtures {
        let data = try LocalFile.read(fixturesURL("lips-voice-matcher.json"))
        return try JSONDecoder().decode(MatcherFixtures.self, from: data)
    }

    func testWeightsBinaryLoadsAndRejectsMalformedData() throws {
        let weights = try loadWeights()
        XCTAssertEqual(weights.mouthPCA.count, LipVoiceWeights.lipPCAComponents * LipVoiceWeights.mouthPixelCount)
        XCTAssertEqual(weights.lipProjection.count, LipVoiceWeights.lipContextDimension * LipVoiceWeights.embeddingDimension)
        XCTAssertEqual(weights.earProjection.count, LipVoiceWeights.earContextDimension * LipVoiceWeights.embeddingDimension)
        XCTAssertEqual(weights.voiceHead.coefficients.count, LipVoiceWeights.voiceFeatureDimension)
        XCTAssertEqual(weights.bothHead.coefficients.count, LipVoiceWeights.bothFeatureDimension)

        XCTAssertNil(LipVoiceWeights(data: Data()))
        XCTAssertNil(LipVoiceWeights(data: Data("BAD1".utf8)))
        XCTAssertNil(LipVoiceWeights(data: Data(repeating: 0, count: 64)))
    }

    func testMelEarNormalizationAndEarEmbeddingMatchPython() throws {
        let weights = try loadWeights()
        let matcher = LipVoiceMatcher(weights: weights)
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.melCases.count, 3)

        for tc in fixtures.melCases {
            let pcm = tc.pcmInt16.map { Float($0) / 32768.0 }
            let mel = LipVoiceMatcher.melBands(samples: pcm)
            XCTAssertEqual(mel.count, tc.expectedMel.count, tc.case)
            for (t, row) in mel.enumerated() {
                XCTAssertEqual(row.count, LipVoiceWeights.melBandCount, tc.case)
                for (j, value) in row.enumerated() {
                    XCTAssertEqual(value, tc.expectedMel[t][j], accuracy: 1e-4, "\(tc.case) mel[\(t)][\(j)]")
                }
            }

            let earIn = LipVoiceMatcher.normalizeEar(mel)
            XCTAssertEqual(earIn.count, tc.expectedEarIn.count, tc.case)
            for (t, row) in earIn.enumerated() {
                for (j, value) in row.enumerated() {
                    XCTAssertEqual(value, tc.expectedEarIn[t][j], accuracy: 1e-4, "\(tc.case) earIn[\(t)][\(j)]")
                }
            }

            let earEmb = matcher.earEmbedding(samples: pcm)
            XCTAssertEqual(earEmb.frameCount, tc.expectedEarEmbedding.count, tc.case)
            XCTAssertEqual(earEmb.dimension, LipVoiceWeights.embeddingDimension, tc.case)
            for t in 0..<earEmb.frameCount {
                for j in 0..<earEmb.dimension {
                    XCTAssertEqual(
                        earEmb[t, j],
                        tc.expectedEarEmbedding[t][j],
                        accuracy: 1e-4,
                        "\(tc.case) earEmb[\(t)][\(j)]"
                    )
                }
            }
        }

        // Shorter than one 40 ms picture (640 samples) produces empty output.
        XCTAssertTrue(LipVoiceMatcher.melBands(samples: [Float](repeating: 0.1, count: 639)).isEmpty)
        XCTAssertEqual(matcher.earEmbedding(samples: []).frameCount, 0)
    }

    func testLipNormalizationAndLipEmbeddingMatchPython() throws {
        let weights = try loadWeights()
        let matcher = LipVoiceMatcher(weights: weights)
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.lipCases.count, 2)

        for tc in fixtures.lipCases {
            let pictures = (0..<tc.openings.count).map { i in
                LipPicture(
                    seen: tc.seen[i],
                    opening: tc.openings[i],
                    width: tc.widths[i],
                    mouthPixels: tc.mouthPixels[i]
                )
            }
            let normalized = try XCTUnwrap(LipVoiceMatcher.normalizeLips(pictures), tc.case)
            if let firstExpected = tc.expectedLipInSampleRows["0"] {
                for (j, expected) in firstExpected.enumerated() {
                    XCTAssertEqual(normalized.features[0][j], expected, accuracy: 1e-4, "\(tc.case) lipIn[0][\(j)]")
                }
            }
            if let lastExpected = tc.expectedLipInSampleRows["last"], let lastRow = normalized.features.last {
                for (j, expected) in lastExpected.enumerated() {
                    XCTAssertEqual(lastRow[j], expected, accuracy: 1e-4, "\(tc.case) lipIn[last][\(j)]")
                }
            }

            let lipResult = try XCTUnwrap(matcher.lipEmbedding(pictures: pictures), tc.case)
            XCTAssertEqual(lipResult.embedding.frameCount, tc.expectedLipEmbedding.count, tc.case)
            for t in 0..<lipResult.embedding.frameCount {
                for j in 0..<lipResult.embedding.dimension {
                    XCTAssertEqual(
                        lipResult.embedding[t, j],
                        tc.expectedLipEmbedding[t][j],
                        accuracy: 1e-4,
                        "\(tc.case) lipEmb[\(t)][\(j)]"
                    )
                }
            }
        }

        // Fewer than 3 seen frames must yield nil (matching own.py:small).
        let twoSeen = [
            LipPicture(seen: true, opening: 0.1, width: 0.3, mouthPixels: [UInt8](repeating: 120, count: 252)),
            LipPicture(seen: true, opening: 0.1, width: 0.3, mouthPixels: [UInt8](repeating: 120, count: 252)),
            LipPicture(seen: false, opening: 0.1, width: 0.3, mouthPixels: [UInt8](repeating: 120, count: 252)),
        ]
        XCTAssertNil(LipVoiceMatcher.normalizeLips(twoSeen))
    }

    func testInterpolatingUnseenFillsMissingGeometryAndPixels() throws {
        let px0 = [UInt8](repeating: 40, count: LipVoiceWeights.mouthPixelCount)
        let px3 = [UInt8](repeating: 100, count: LipVoiceWeights.mouthPixelCount)
        let px4 = [UInt8](repeating: 140, count: LipVoiceWeights.mouthPixelCount)
        let raw = [
            LipPicture(seen: true, opening: 0.10, width: 0.30, mouthPixels: px0),
            LipPicture.unseen,
            LipPicture.unseen,
            LipPicture(seen: true, opening: 0.40, width: 0.60, mouthPixels: px3),
            LipPicture(seen: true, opening: 0.50, width: 0.70, mouthPixels: px4),
        ]
        let filled = try XCTUnwrap(LipPicture.interpolatingUnseen(raw))
        XCTAssertEqual(filled.count, 5)
        XCTAssertFalse(filled[1].seen)
        XCTAssertEqual(filled[1].opening, 0.20, accuracy: 1e-6)
        XCTAssertEqual(filled[1].width, 0.40, accuracy: 1e-6)
        XCTAssertEqual(filled[1].mouthPixels, px0)
        XCTAssertEqual(filled[2].opening, 0.30, accuracy: 1e-6)
        XCTAssertEqual(filled[2].mouthPixels, px3)
    }

    func testEndToEndLipFeaturesMatchPythonAcrossDelays() throws {
        let weights = try loadWeights()
        let matcher = LipVoiceMatcher(weights: weights)
        let tc = try loadFixtures().endToEndLipFeatureCase

        let pcm = tc.pcmInt16.map { Float($0) / 32768.0 }
        let pictures = (0..<tc.openings.count).map { i in
            LipPicture(
                seen: tc.seen[i],
                opening: tc.openings[i],
                width: tc.widths[i],
                mouthPixels: tc.mouthPixels[i]
            )
        }

        let cases: [(Int, [[Float]])] = [
            (0, tc.expectedDelay0),
            (2, tc.expectedDelayPos2),
            (-1, tc.expectedDelayNeg1),
        ]
        for (delay, expected) in cases {
            let actual = matcher.lipFeatures(
                pictures: pictures,
                samples: pcm,
                stepCount: tc.stepCount,
                delayPictures: delay
            )
            XCTAssertEqual(actual.count, expected.count, "delay=\(delay)")
            for (t, step) in actual.enumerated() {
                let row = step.asFloatArray
                for (j, val) in row.enumerated() {
                    XCTAssertEqual(val, expected[t][j], accuracy: 5e-4, "delay=\(delay) [\(t)][\(j)]")
                }
            }
        }
    }

    func testLocalFitAndLipFeaturesFromEmbeddingsMatchPythonIncludingShortClipTrap() throws {
        let weights = try loadWeights()
        let matcher = LipVoiceMatcher(weights: weights)
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.lipFeatureEmbeddingCases.count, 4)

        for tc in fixtures.lipFeatureEmbeddingCases {
            let lipEmb = LipAudioEmbedding(rows: tc.lipEmbedding)
            let earEmb = LipAudioEmbedding(rows: tc.earEmbedding)

            let f12 = LipVoiceMatcher.localFit(lips: lipEmb, ear: earEmb, halfWindow: 12)
            let f25 = LipVoiceMatcher.localFit(lips: lipEmb, ear: earEmb, halfWindow: 25)
            XCTAssertEqual(f12.correlation.count, tc.expectedLocal12Corr.count, tc.case)
            for i in 0..<f12.correlation.count {
                XCTAssertEqual(f12.correlation[i], tc.expectedLocal12Corr[i], accuracy: 1e-4, "\(tc.case) f12.corr[\(i)]")
                XCTAssertEqual(f12.lipStd[i], tc.expectedLocal12LipStd[i], accuracy: 1e-4, "\(tc.case) f12.std[\(i)]")
                XCTAssertEqual(f25.correlation[i], tc.expectedLocal25Corr[i], accuracy: 1e-4, "\(tc.case) f25.corr[\(i)]")
            }

            let actual = matcher.lipFeatures(
                lipEmbedding: lipEmb,
                openings: tc.openings,
                seen: tc.seen,
                earEmbedding: earEmb,
                stepCount: tc.stepCount,
                delayPictures: tc.delayPictures
            )
            XCTAssertEqual(actual.count, tc.expectedLipFeatures.count, tc.case)
            for (t, step) in actual.enumerated() {
                let row = step.asFloatArray
                for (j, val) in row.enumerated() {
                    XCTAssertEqual(val, tc.expectedLipFeatures[t][j], accuracy: 5e-4, "\(tc.case) lf[\(t)][\(j)]")
                }
            }
        }
    }
}
