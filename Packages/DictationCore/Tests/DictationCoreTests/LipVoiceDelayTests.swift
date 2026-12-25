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
            // Python form2.py fixture checks fit >= 0.12 without the 30 s (750-frame) requirement.
            XCTAssertEqual(
                calibration.isProven(minFrames: 1, requireInteriorPeak: false),
                tc.expected.proven,
                tc.case
            )
            // With the default 750-frame minimum, short takes (< 30 s) are never proven.
            XCTAssertFalse(calibration.isProven(), "\(tc.case) has only \(calibration.totalFrames) frames")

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

    func testProvenRequires750PicturesAndInteriorPeak() {
        // Construct deterministic embeddings with strong correlation at a chosen delay.
        func makeShiftedPair(frameCount: Int, delay: Int) -> (LipAudioEmbedding, LipAudioEmbedding) {
            var earRows: [[Float]] = []
            earRows.reserveCapacity(frameCount)
            for t in 0..<frameCount {
                var row = [Float](repeating: 0, count: 8)
                for c in 0..<8 {
                    let phase = Double(t) * (0.23 + 0.07 * Double(c)) + Double(c) * 0.9
                    row[c] = Float(sin(phase) + 0.5 * cos(phase * 1.7))
                }
                earRows.append(row)
            }
            var lipRows: [[Float]] = []
            lipRows.reserveCapacity(frameCount)
            for t in 0..<frameCount {
                let src = ((t + delay) % frameCount + frameCount) % frameCount
                lipRows.append(earRows[src])
            }
            return (LipAudioEmbedding(rows: lipRows), LipAudioEmbedding(rows: earRows))
        }

        // 125 frames (5 s) with strong fit (> 0.3) at interior delay +2 is NOT proven yet.
        let (lips5s, ear5s) = makeShiftedPair(frameCount: 125, delay: 2)
        var shortCal = LipDelayCalibration()
        shortCal.add(lips: lips5s, ear: ear5s, seen: [Bool](repeating: true, count: 125))
        XCTAssertEqual(shortCal.totalFrames, 125)
        XCTAssertEqual(shortCal.bestDelayPictures, 2)
        XCTAssertGreaterThan(shortCal.bestFit, 0.3)
        XCTAssertFalse(shortCal.isProven(), "5 s of speech must not pass the 30 s (750-picture) gate")

        // Reaching 750 frames (30 s) with interior delay +2 IS proven.
        var fullCal = LipDelayCalibration()
        for _ in 0..<6 {
            fullCal.add(lips: lips5s, ear: ear5s, seen: [Bool](repeating: true, count: 125))
        }
        XCTAssertEqual(fullCal.totalFrames, 750)
        XCTAssertEqual(fullCal.bestDelayPictures, 2)
        XCTAssertTrue(fullCal.isProven())

        // Edge delays (-10 or +10) are NOT peaks, so even 800 frames with fit > 0.3 are NOT proven.
        for edgeDelay in [-10, 10] {
            let (edgeLips, edgeEar) = makeShiftedPair(frameCount: 200, delay: edgeDelay)
            var edgeCal = LipDelayCalibration(delayRange: -10...10)
            for _ in 0..<4 {
                edgeCal.add(lips: edgeLips, ear: edgeEar, seen: [Bool](repeating: true, count: 200))
            }
            XCTAssertEqual(edgeCal.totalFrames, 800)
            XCTAssertEqual(edgeCal.bestDelayPictures, edgeDelay)
            XCTAssertGreaterThan(edgeCal.bestFit, 0.3)
            XCTAssertFalse(edgeCal.isProven(), "edge delay \(edgeDelay) is no peak and must not be proven")
        }
    }

    func testTeachingMaskUsesSeenAndVoiceEvidenceAtLeastZeroTwoPicturesPerStep() {
        // 80 pictures -> 40 steps of 80 ms.
        // Steps 0..<20 (pictures 0..<40): voice >= 0 -> may teach (40-frame run).
        // Steps 20..<40 (pictures 40..<80): voice < 0 -> excluded from teaching.
        let seen = [Bool](repeating: true, count: 80)
        let voice = [Double](repeating: 0.0, count: 20) + [Double](repeating: -0.01, count: 20)
        let mask = LipSyncMetrics.teachingMask(seen: seen, voiceEvidence: voice)
        XCTAssertEqual(mask.count, 80)
        XCTAssertTrue(mask[0..<40].allSatisfy { $0 })
        XCTAssertTrue(mask[40..<80].allSatisfy { !$0 })

        // Verify validFDDT mask also blocks missing steps.
        var validFDDT = [Bool](repeating: true, count: 40)
        validFDDT[0] = false
        let maskedMissing = LipSyncMetrics.teachingMask(seen: seen, voiceEvidence: voice, validFDDT: validFDDT)
        XCTAssertFalse(maskedMissing[0])
        XCTAssertFalse(maskedMissing[1])
        XCTAssertTrue(maskedMissing[2])

        // Adding with negative voice everywhere adds zero frames to calibration.
        var earRows: [[Float]] = []
        for t in 0..<80 {
            earRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.3
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        let emb = LipAudioEmbedding(rows: earRows)
        var cal = LipDelayCalibration()
        cal.add(lips: emb, ear: emb, seen: seen, voiceEvidence: [Double](repeating: -0.5, count: 40))
        XCTAssertEqual(cal.totalFrames, 0)

        // Adding with first 20 steps >= 0 adds the 40-picture run, and the two
        // pictures that bridging a gap lets it reach over its end.
        cal.add(lips: emb, ear: emb, seen: seen, voiceEvidence: voice)
        XCTAssertEqual(cal.totalFrames, 42)
    }

    func testMemoryCapScalesDownTo1500PicturesAndAdaptsToNewDelay() {
        func makePair(frameCount: Int, delay: Int, offset: Double) -> (LipAudioEmbedding, LipAudioEmbedding) {
            var earRows: [[Float]] = []
            for t in 0..<frameCount {
                earRows.append((0..<8).map { (c: Int) -> Float in
                    let speed: Double = 0.21 + 0.09 * Double(c)
                    let turn: Double = Double(t) * speed + offset + Double(c)
                    return Float(sin(turn))
                })
            }
            var lipRows: [[Float]] = []
            for t in 0..<frameCount {
                let src = ((t + delay) % frameCount + frameCount) % frameCount
                lipRows.append(earRows[src])
            }
            return (LipAudioEmbedding(rows: lipRows), LipAudioEmbedding(rows: earRows))
        }

        // Accumulate 2,000 frames at delay +1 -> capped at 1,500 while preserving mean fit.
        let (lips1, ear1) = makePair(frameCount: 250, delay: 1, offset: 0.0)
        let seen250 = [Bool](repeating: true, count: 250)
        var cal = LipDelayCalibration()
        for _ in 0..<8 {
            cal.add(lips: lips1, ear: ear1, seen: seen250)
        }
        XCTAssertEqual(cal.totalFrames, LipDelayCalibration.defaultMemoryFrames)
        XCTAssertEqual(cal.bestDelayPictures, 1)
        XCTAssertTrue(cal.isProven())

        // Shift to a new delay -3 and add 2,500 frames -> forgetting lets the new delay win.
        let (lipsNew, earNew) = makePair(frameCount: 250, delay: -3, offset: 1.7)
        for _ in 0..<10 {
            cal.add(lips: lipsNew, ear: earNew, seen: seen250)
        }
        XCTAssertEqual(cal.totalFrames, LipDelayCalibration.defaultMemoryFrames)
        XCTAssertEqual(cal.bestDelayPictures, -3)
        XCTAssertTrue(cal.isProven())
    }

    func testBrokenLipsFallBelowThresholdAndStopBeingProvenThroughForgetting() {
        var earRows: [[Float]] = []
        for t in 0..<250 {
            earRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.21 + 0.09 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        let ear = LipAudioEmbedding(rows: earRows)
        let seen250 = [Bool](repeating: true, count: 250)

        var cal = LipDelayCalibration()
        for _ in 0..<6 {
            cal.add(lips: ear, ear: ear, seen: seen250)
        }
        XCTAssertEqual(cal.totalFrames, LipDelayCalibration.defaultMemoryFrames)
        XCTAssertTrue(cal.isProven(), "precondition: calibration starts proven at delay 0")

        // Feed uncorrelated/still broken-lips frames so the 1,500-frame rolling
        // memory forgets the old fit until bestFit falls under 0.12.
        let brokenLips = LipAudioEmbedding(rows: [[Float]](repeating: [Float](repeating: 0, count: 8), count: 250))
        for _ in 0..<20 {
            cal.add(lips: brokenLips, ear: ear, seen: seen250)
        }
        XCTAssertEqual(cal.totalFrames, LipDelayCalibration.defaultMemoryFrames)
        XCTAssertLessThan(cal.bestFit, LipDelayCalibration.defaultMinBestFit)
        XCTAssertFalse(cal.isProven(), "broken lips falling below 0.12 must leave by themselves")

        let strangerEvidence = LipVoiceEvidenceScore(
            voice: [Double](repeating: -4.0, count: 10),
            both: [Double](repeating: -6.0, count: 10),
            faceSeen: [Bool](repeating: true, count: 10)
        )
        let words = [ASRResult.Word(text: "leave-alone", start: 0.08, end: 0.40)]
        let choice = LipVoiceWordChoice.choose(
            words: words,
            evidence: strangerEvidence,
            calibration: cal,
            enabled: true
        )
        XCTAssertFalse(choice.applied)
        XCTAssertNil(choice.keptIndicesForHook)
    }
}
