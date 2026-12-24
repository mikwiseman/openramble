import Foundation
import XCTest
@testable import DictationCore

final class LipVoiceDelayTests: XCTestCase {
    private struct DelayFixtures: Decodable {
        struct RunsCase: Decodable {
            let `case`: String
            let least: Int
            let seen: [Bool]
            let expectedRuns: [[Int]]
        }

        struct TakeInput: Decodable {
            let lipEmbedding: [[Float]]
            let earEmbedding: [[Float]]
            let seen: [Bool]
        }

        struct ExpectedDelay: Decodable {
            let totalFrames: Int
            let meanFits: [Double]
            let bestDelay: Int
            let bestFit: Double
            let proven: Bool
        }

        struct DelayCase: Decodable {
            let `case`: String
            let minDelay: Int
            let maxDelay: Int
            let takes: [TakeInput]
            let expected: ExpectedDelay
        }

        let runsCases: [RunsCase]
        let delayCases: [DelayCase]
    }

    private func loadFixtures() throws -> DelayFixtures {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/lips-voice-delay.json")
        let data = try LocalFile.read(url)
        return try JSONDecoder().decode(DelayFixtures.self, from: data)
    }

    func testFaceSeenRunsMatchPython() throws {
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.runsCases.count, 7)

        for tc in fixtures.runsCases {
            let runs = LipSyncMetrics.faceSeenRuns(seen: tc.seen, minLength: tc.least)
            let asArrays = runs.map { [$0.lowerBound, $0.upperBound] }
            XCTAssertEqual(asArrays, tc.expectedRuns, tc.case)
        }

        XCTAssertTrue(LipSyncMetrics.faceSeenRuns(seen: [], minLength: 40).isEmpty)
    }

    func testDelaySearchAndCalibrationMatchPython() throws {
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.delayCases.count, 4)

        for tc in fixtures.delayCases {
            var calibration = LipDelayCalibration(delayRange: tc.minDelay...tc.maxDelay)
            for take in tc.takes {
                calibration.add(
                    lips: LipAudioEmbedding(rows: take.lipEmbedding),
                    ear: LipAudioEmbedding(rows: take.earEmbedding),
                    seen: take.seen
                )
            }

            XCTAssertEqual(calibration.totalFrames, tc.expected.totalFrames, tc.case)
            XCTAssertEqual(calibration.bestDelayPictures, tc.expected.bestDelay, tc.case)
            XCTAssertEqual(calibration.bestFit, tc.expected.bestFit, accuracy: 1e-4, tc.case)
            XCTAssertEqual(calibration.isProven(), tc.expected.proven, tc.case)

            let meanFits = try XCTUnwrap(calibration.meanFits, tc.case)
            XCTAssertEqual(meanFits.count, tc.expected.meanFits.count, tc.case)
            for (idx, value) in meanFits.enumerated() {
                XCTAssertEqual(value, tc.expected.meanFits[idx], accuracy: 1e-4, "\(tc.case) meanFits[\(idx)]")
            }
        }
    }

    func testMultiDictationMergeMatchesSequentialAccumulationAndCodableRoundTrip() throws {
        let fixtures = try loadFixtures()
        let multi = try XCTUnwrap(fixtures.delayCases.first { $0.takes.count >= 2 })

        var sequential = LipDelayCalibration(delayRange: multi.minDelay...multi.maxDelay)
        var merged = LipDelayCalibration(delayRange: multi.minDelay...multi.maxDelay)
        for take in multi.takes {
            let lips = LipAudioEmbedding(rows: take.lipEmbedding)
            let ear = LipAudioEmbedding(rows: take.earEmbedding)
            sequential.add(lips: lips, ear: ear, seen: take.seen)

            var single = LipDelayCalibration(delayRange: multi.minDelay...multi.maxDelay)
            single.add(lips: lips, ear: ear, seen: take.seen)
            merged.merge(single)
        }

        XCTAssertEqual(merged.totalFrames, sequential.totalFrames)
        XCTAssertEqual(merged.bestDelayPictures, sequential.bestDelayPictures)
        XCTAssertEqual(merged.bestFit, sequential.bestFit, accuracy: 1e-12)

        let encoded = try JSONEncoder().encode(merged)
        let decoded = try JSONDecoder().decode(LipDelayCalibration.self, from: encoded)
        XCTAssertEqual(decoded, merged)
    }

    func testEmptyCalibrationNeverPassesGuard2() {
        let empty = LipDelayCalibration()
        XCTAssertEqual(empty.delayRange, -10...10)
        XCTAssertEqual(empty.totalFrames, 0)
        XCTAssertEqual(empty.secondsCollected, 0)
        XCTAssertNil(empty.meanFits)
        XCTAssertNil(empty.bestResult)
        XCTAssertEqual(empty.bestDelayPictures, 0)
        XCTAssertFalse(empty.isProven())
    }
}
