import Foundation
import XCTest
@testable import DictationCore

/// Pure rules, old-file and old-reader compatibility, individual mark removal,
/// two-microphone profile isolation, and shared conformance fixture checks for
/// whispered (0.15 handicap) and second-language marks.
final class VoiceLockMarksTests: XCTestCase {
    private func testTempDirectory(_ prefix: String) -> URL {
        let base: URL
        if let env = ProcessInfo.processInfo.environment["TMPDIR"], !env.isEmpty {
            base = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            base = FileManager.default.temporaryDirectory
        }
        return base.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func unitAxis(_ axis: Int, cosineWithAxis0 cosA: Float? = nil) -> [Float] {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        if let cosA {
            let clamped = max(-1.0, min(1.0, cosA))
            v[0] = clamped
            v[axis] = sqrt(max(0.0, 1.0 - clamped * clamped))
        } else {
            v[axis] = 1.0
        }
        return v
    }

    private func voicedSpeechSignal(durationSeconds: Double, amplitude: Float = 0.20, f0Hz: Double = 160.0) -> [Float] {
        let count = Int(durationSeconds * 16_000.0)
        var samples = [Float](repeating: 0, count: count)
        let twoPi = 2.0 * Double.pi
        for i in 0..<count {
            let t = Double(i) / 16_000.0
            let s = 0.60 * sin(twoPi * f0Hz * t)
                + 0.25 * sin(twoPi * f0Hz * 2.0 * t)
                + 0.15 * sin(twoPi * f0Hz * 3.0 * t)
            samples[i] = amplitude * Float(s)
        }
        return samples
    }

    private func whisperLikeNoiseSignal(durationSeconds: Double, amplitude: Float = 0.05) -> [Float] {
        let count = Int(durationSeconds * 16_000.0)
        var samples = [Float](repeating: 0, count: count)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var prev: Float = 0
        for i in 0..<count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u = Float((state >> 33) & 0x7FFF_FFFF) / Float(0x7FFF_FFFF)
            let white = (u * 2.0) - 1.0
            let highPassed = white - 0.65 * prev
            prev = white
            samples[i] = amplitude * highPassed
        }
        return samples
    }

    func testWhisperedHandicapConstantAndSlotDefaults() {
        XCTAssertEqual(VoiceLockGate.defaultWhisperedHandicap, 0.15)
        XCTAssertEqual(VoiceLockPrototypeSlot.whispered.defaultKind, .whispered)
        XCTAssertEqual(VoiceLockPrototypeSlot.whispered.defaultHandicap, 0.15)
        XCTAssertFalse(VoiceLockPrototypeSlot.whispered.isLegacySlot)

        XCTAssertEqual(VoiceLockPrototypeSlot.altStyle.defaultKind, .spoken)
        XCTAssertEqual(VoiceLockPrototypeSlot.altStyle.defaultHandicap, 0.0)
        XCTAssertTrue(VoiceLockPrototypeSlot.altStyle.isLegacySlot)
        XCTAssertEqual(VoiceLockExtraMark.whispered.slot, .whispered)
        XCTAssertEqual(VoiceLockExtraMark.otherLanguage.slot, .altStyle)
        XCTAssertEqual(VoiceLockExtraMark.whispered.handicap, 0.15)
        XCTAssertEqual(VoiceLockExtraMark.otherLanguage.handicap, 0.0)
        XCTAssertEqual(VoiceLockExtraMark.whispered.requiredSeconds, 12.0)
        XCTAssertEqual(VoiceLockExtraMark.otherLanguage.requiredSeconds, 10.0)
        XCTAssertEqual(VoiceLockGate.defaultMinWhisperAnchorConsistency, 0.30)
    }

    func testSelectStepMarksSumWinnerAndOneMarkBitIdentity() throws {
        // 1-mark zero-handicap is bit-for-bit identical.
        let sRaw: Float = 0.43125
        let lRaw: Float = -0.1875
        let one = try XCTUnwrap(
            VoiceLockGate.selectStepMarks(shortSimilarities: [sRaw], longSimilarities: [lRaw], handicaps: [0.0])
        )
        XCTAssertEqual(one.bestIndex, 0)
        XCTAssertEqual(one.simShort.bitPattern, sRaw.bitPattern)
        XCTAssertEqual(one.simLong.bitPattern, lRaw.bitPattern)

        // Whispered mark gets 0.15 subtracted from BOTH short and long; winning mark gives BOTH numbers.
        // Mark 0: 0.40 + 0.50 = 0.90; Mark 1 (handicap 0.15): (0.60-0.15) + (0.62-0.15) = 0.45 + 0.47 = 0.92.
        let win1 = try XCTUnwrap(VoiceLockGate.selectStepMarks(
            shortSimilarities: [0.40, 0.60],
            longSimilarities: [0.50, 0.62],
            handicaps: [0.0, VoiceLockGate.defaultWhisperedHandicap]
        ))
        XCTAssertEqual(win1.bestIndex, 1)
        XCTAssertEqual(win1.simShort, 0.45, accuracy: 1e-6)
        XCTAssertEqual(win1.simLong, 0.47, accuracy: 1e-6)

        // Coupling check: mark 0 wins on sum (0.90 vs 0.85) even though mark 1 has higher short (0.60 > 0.40).
        // Both outputs MUST come from mark 0 (not max-per-channel).
        let coupled = try XCTUnwrap(VoiceLockGate.selectStepMarks(
            shortSimilarities: [0.40, 0.60],
            longSimilarities: [0.50, 0.25],
            handicaps: [0.0, 0.0]
        ))
        XCTAssertEqual(coupled.bestIndex, 0)
        XCTAssertEqual(coupled.simShort, 0.40, accuracy: 1e-6)
        XCTAssertEqual(coupled.simLong, 0.50, accuracy: 1e-6)

        // Exact tie breaks to lower index.
        let tie = try XCTUnwrap(VoiceLockGate.selectStepMarks(
            shortSimilarities: [0.35, 0.50],
            longSimilarities: [0.35, 0.50],
            handicaps: [0.0, VoiceLockGate.defaultWhisperedHandicap]
        ))
        XCTAssertEqual(tie.bestIndex, 0)
    }

    func testSelectWholeTakeMarkLoudHalfWithHandicap() throws {
        let protos = [
            VoiceLockPrototype(slot: .anchorClean, embedding: unitAxis(0), voicedSeconds: 12.0, rmsDBFS: -24, immutable: true),
            VoiceLockPrototype(slot: .whispered, embedding: unitAxis(1), voicedSeconds: 10.5, rmsDBFS: -42, immutable: false),
        ]
        // Closer to spoken anchor after handicap: cos(0)=0.75 vs cos(1)=0.66 - 0.15 = 0.51 -> picks 0.
        let near0 = unitAxis(1, cosineWithAxis0: 0.75)
        XCTAssertEqual(VoiceLockGate.selectWholeTakeMark(loudHalfEmbedding: near0, against: protos), 0)

        // Much closer to whispered mark: cos(0)=0.312 vs cos(1)=0.95 - 0.15 = 0.80 -> picks 1.
        let near1 = unitAxis(1, cosineWithAxis0: 0.3122499)
        let best1 = try XCTUnwrap(VoiceLockGate.bestSimilarity(embedding: near1, against: protos))
        XCTAssertEqual(best1.bestIndex, 1)
        XCTAssertEqual(best1.similarity, 0.95 - VoiceLockGate.defaultWhisperedHandicap, accuracy: 1e-4)
        XCTAssertEqual(VoiceLockGate.selectWholeTakeMark(loudHalfEmbedding: near1, against: protos), 1)
    }

    /// 3.5 s of a room: a steady hum at 120 Hz that swells a little, breath in
    /// bursts and a voice in the same bursts. The same sound is made in
    /// `voice_lock_conformance.rs` and in the generator of the fixtures.
    private func roomSignal(hum: Double, breath: Double, voice: Double) -> [Float] {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var last = 0.0
        return (0..<56_000).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2 - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000
            let burst = pow(max(0, sin(turn * 1.3)), 2)
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float(
                hum * (1 + 0.2 * sin(turn * 0.7)) * sin(turn * 120)
                    + (0.0004 + breath * burst) * hiss + voice * burst * folds
            )
        }
    }

    /// The limits were first set on made noise and refused every real whisper.
    /// These are the numbers of real ones: the middle and the edges of 180
    /// pieces of 20 people, and those at a MacBook with its hum.
    func testRealWhispersCountAndOrdinarySpeechDoesNot() {
        let gate = VoiceLockGate()
        func person(loudness: Double, ratio: Double?) -> VoiceLockProfile {
            VoiceLockProfile(
                embedding: unitAxis(0), enrolledSeconds: 14, sampleCount: 4, enrolledDeviceUID: "BuiltInMic",
                prototypes: [VoiceLockPrototype(
                    slot: .anchorClean, embedding: unitAxis(0), voicedSeconds: 14, rmsDBFS: loudness, immutable: true
                )],
                spokenVoicingRatio: ratio
            )
        }
        func verdict(
            _ band: Double, _ ratio: Double, _ breath: Double, of person: VoiceLockProfile
        ) -> VoiceLockEnrollmentRejection? {
            gate.diagnoseExtraMarkCandidate(
                mode: .whispered,
                stats: .init(rmsDBFS: -49, voicingRatio: 150, spectralFlatness: 0.1, voicedSeconds: 3.4),
                signs: .init(voiceBandDBFS: band, voicingRatio: ratio, breathRiseDB: breath), anchorProfile: person
            )
        }
        let reader = person(loudness: -36, ratio: 90)
        XCTAssertNil(verdict(-69, 1.4, 43, of: reader))
        XCTAssertNil(verdict(-60, 7.7, 35, of: reader))
        // At a MacBook the hum lies 30 dB under the voice, and the plain ratio
        // of the whole sound says "voice".
        let atMacBook = person(loudness: -22, ratio: 246)
        XCTAssertNil(verdict(-52, 45, 4.6, of: atMacBook))
        XCTAssertNil(verdict(-52, 45, 4.6, of: person(loudness: -22, ratio: nil)))

        // The same people speaking, and speaking softly.
        XCTAssertEqual(verdict(-39, 90, 51, of: reader), .notAWhisper)
        XCTAssertEqual(verdict(-53, 75, 20, of: reader), .notAWhisper)
        XCTAssertEqual(verdict(-59, 40, 9, of: reader), .notAWhisper)
        XCTAssertEqual(verdict(-25, 164, 14, of: atMacBook), .notAWhisper)
        // Moving lips without a sound: the hum alone is no whisper.
        XCTAssertEqual(verdict(-52, 36, 2.9, of: atMacBook), .tooQuiet)
        // Without its signs nothing counts as a whisper.
        XCTAssertEqual(
            gate.diagnoseExtraMarkCandidate(
                mode: .whispered, stats: .init(rmsDBFS: -44, voicingRatio: 0.3, spectralFlatness: 0.34, voicedSeconds: 3.4),
                signs: nil, anchorProfile: reader
            ),
            .notAWhisper
        )
    }

    /// A person who had taught the voice softly whispered and stayed at 0%: the hum of the
    /// room lay nearer to that voice than the limit allows, and nothing ever ended it.
    func testFromTheSecondTryOnAVoiceWithoutAPitchIsEnough() {
        let gate = VoiceLockGate()
        func verdict(
            _ band: Double, _ ratio: Double, _ breath: Double, pitch: Double? = 0.25, rms: Double = -50,
            own: Double? = 246, again: Bool = true
        ) -> VoiceLockEnrollmentRejection? {
            gate.diagnoseExtraMarkCandidate(
                mode: .whispered,
                stats: .init(rmsDBFS: rms, voicingRatio: 150, spectralFlatness: 0.1, voicedSeconds: 3.4),
                signs: .init(voiceBandDBFS: band, voicingRatio: ratio, breathRiseDB: breath, pitch: pitch),
                anchorProfile: VoiceLockProfile(
                    embedding: unitAxis(0), enrolledSeconds: 14, sampleCount: 4, enrolledDeviceUID: "BuiltInMic",
                    prototypes: [VoiceLockPrototype(
                        slot: .anchorClean, embedding: unitAxis(0), voicedSeconds: 14, rmsDBFS: -37.7, immutable: true
                    )],
                    spokenVoicingRatio: own
                ),
                again: again
            )
        }
        // Breathy, and only 7 dB under a softly taught voice.
        XCTAssertEqual(verdict(-45, 22, 6, again: false), .notAWhisper)
        XCTAssertNil(verdict(-45, 22, 6))
        // With music in it. It counts without the person's own ratio, too.
        XCTAssertEqual(verdict(-47, 160, 9, again: false), .notAWhisper)
        XCTAssertNil(verdict(-47, 160, 9))
        XCTAssertNil(verdict(-47, 160, 9, own: nil))
        // Barely over the room, with the microphone turned down.
        XCTAssertEqual(verdict(-60, 22, 3.2, rms: -62.4, again: false), .tooQuiet)
        XCTAssertNil(verdict(-60, 22, 3.2, rms: -62.4))

        // A voice as usual never counts. Neither does it with the microphone turned down, or
        // where the lesson found far more voice in the person than there is on other days.
        XCTAssertEqual(verdict(-38, 200, 20, pitch: 0.83), .notAWhisper)
        XCTAssertEqual(verdict(-50, 160, 20, pitch: 0.5), .notAWhisper)
        XCTAssertEqual(verdict(-40, 670, 20, pitch: 0.5, own: 2_334), .notAWhisper)
        // Louder than the voice was, whatever it is, and a pitch that nobody measured.
        XCTAssertEqual(verdict(-37, 160, 20), .notAWhisper)
        XCTAssertEqual(verdict(-47, 160, 9, pitch: nil), .notAWhisper)
        // An empty room and silence.
        XCTAssertEqual(verdict(-52, 36, 2.9), .tooQuiet)
        XCTAssertEqual(verdict(-75, 22, 6, rms: -74), .tooQuiet)
    }

    func testALessonMeasuresThePitchOfAPiece() throws {
        let breath = try XCTUnwrap(VoiceLockGate.lessonSigns(samples: roomSignal(hum: 0, breath: 0.01, voice: 0)).pitch)
        let voice = try XCTUnwrap(VoiceLockGate.lessonSigns(samples: roomSignal(hum: 0, breath: 0.01, voice: 0.05)).pitch)
        XCTAssertLessThan(breath, VoiceLockGate.defaultMostPitchOfAWhisper)
        XCTAssertGreaterThan(voice, VoiceLockGate.defaultMostPitchOfAWhisper)
        XCTAssertNil(VoiceLockGate.lessonSigns(samples: [Float](repeating: 0, count: 56_000)).pitch)
    }

    func testHumOfTheRoomIsNotTakenForAVoice() {
        let inQuiet = VoiceLockGate.whisperSigns(samples: roomSignal(hum: 0, breath: 0.01, voice: 0))
        let inHum = VoiceLockGate.whisperSigns(samples: roomSignal(hum: 0.01, breath: 0.01, voice: 0))
        let spoken = VoiceLockGate.whisperSigns(samples: roomSignal(hum: 0.01, breath: 0.01, voice: 0.15))
        let nothing = VoiceLockGate.whisperSigns(samples: roomSignal(hum: 0.01, breath: 0, voice: 0))
        XCTAssertLessThan(inQuiet.voicingRatio, 1)
        // The plain ratio of the same sound is far over any whisper's.
        XCTAssertGreaterThan(VoiceLockGate.analyzeAudio(samples: roomSignal(hum: 0.01, breath: 0.01, voice: 0)).voicingRatio, 20)
        XCTAssertLessThan(inHum.voicingRatio, 1)
        XCTAssertGreaterThan(inHum.breathRiseDB, 20)
        XCTAssertGreaterThan(spoken.voicingRatio, 100)
        XCTAssertGreaterThan(spoken.voiceBandDBFS - inHum.voiceBandDBFS, 15)
        XCTAssertLessThan(nothing.breathRiseDB, VoiceLockGate.defaultMinWhisperBreathRiseDB)
    }

    func testTheLessonKeepsHowMuchVoiceThePersonHasAndMarksDoNotLoseIt() throws {
        let gate = VoiceLockGate()
        var taught: VoiceLockProfile?
        for ratio in [40.0, 90.0, 160.0, 90.0] {
            taught = try gate.enrollChecked(
                profile: taught, embedding: unitAxis(0),
                stats: .init(rmsDBFS: -30, voicingRatio: ratio, spectralFlatness: 0.05, voicedSeconds: 3.5),
                activeDeviceUID: "BuiltInMic"
            ).get()
        }
        var profile = try XCTUnwrap(taught)
        XCTAssertEqual(try XCTUnwrap(profile.spokenVoicingRatio), pow(40.0 * 90 * 160 * 90, 0.25), accuracy: 1e-6)
        profile.enrollmentSelfLikeness = 0.61

        // Adding, replacing and removing a mark rebuilds the profile.
        let mark = VoiceLockPrototype(
            slot: .whispered, embedding: unitAxis(1, cosineWithAxis0: 0.4), voicedSeconds: 12, rmsDBFS: -48, immutable: false
        )
        let with = profile.withMark(mark), without = with.removingMark(in: .whispered)
        for kept in [with, without] {
            XCTAssertEqual(kept.spokenVoicingRatio, profile.spokenVoicingRatio)
            XCTAssertEqual(kept.enrollmentSelfLikeness, 0.61)
        }
        let read = try JSONDecoder().decode(VoiceLockProfile.self, from: JSONEncoder().encode(with))
        XCTAssertEqual(read.spokenVoicingRatio, profile.spokenVoicingRatio)

        // A voice taught before this was kept has none, and gets none halfway.
        var old = profile
        old.spokenVoicingRatio = nil
        old.enrolledSeconds = 3.5
        let more = try gate.enrollChecked(
            profile: old, embedding: unitAxis(0),
            stats: .init(rmsDBFS: -30, voicingRatio: 90, spectralFlatness: 0.05, voicedSeconds: 3.5),
            activeDeviceUID: "BuiltInMic"
        ).get()
        XCTAssertNil(more.spokenVoicingRatio)
    }

    func testWhisperEnrollmentChecksWhisperAcousticsLengthFloorAndBystander() throws {
        let gate = VoiceLockGate()
        let anchor = unitAxis(0)
        let baseProfile = VoiceLockProfile(
            embedding: anchor,
            enrolledSeconds: 12.0,
            sampleCount: 4,
            enrolledDeviceUID: "BuiltInMic"
        )

        // Made noise passes the plain numbers of a whisper; voiced speech does not.
        let whisperSignal = whisperLikeNoiseSignal(durationSeconds: 3.5, amplitude: 0.05)
        let whisperAnalyzed = VoiceLockGate.analyzeAudio(samples: whisperSignal)
        XCTAssertTrue(gate.isWhisperAudio(stats: whisperAnalyzed))
        XCTAssertNil(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: whisperAnalyzed,
            signs: .init(voiceBandDBFS: -52, voicingRatio: 1.4, breathRiseDB: 43), anchorProfile: baseProfile
        ))
        // A steady hiss sounds like one and is the room: nothing rises in it.
        XCTAssertEqual(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: whisperAnalyzed,
            signs: VoiceLockGate.whisperSigns(samples: whisperSignal), anchorProfile: baseProfile
        ), .tooQuiet)

        let spokenAnalyzed = VoiceLockGate.analyzeAudio(samples: voicedSpeechSignal(durationSeconds: 3.5, amplitude: 0.15))
        XCTAssertFalse(gate.isWhisperAudio(stats: spokenAnalyzed))
        XCTAssertEqual(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: spokenAnalyzed, signs: .init(spokenAnalyzed), anchorProfile: baseProfile
        ), .notAWhisper)

        // Too short and too quiet (< -62 dBFS) rejected; quiet whisper (-55 dBFS) accepted.
        let shortWhisper = VoiceLockAudioStats(rmsDBFS: -44, voicingRatio: 0.35, spectralFlatness: 0.34, voicedSeconds: 1.2)
        XCTAssertEqual(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: shortWhisper, signs: .init(shortWhisper), anchorProfile: baseProfile
        ), .tooShort)
        let tooQuietWhisper = VoiceLockAudioStats(rmsDBFS: -65, voicingRatio: 0.35, spectralFlatness: 0.34, voicedSeconds: 3.5)
        XCTAssertEqual(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: tooQuietWhisper, signs: .init(tooQuietWhisper), anchorProfile: baseProfile
        ), .tooQuiet)
        let quietWhisper = VoiceLockAudioStats(rmsDBFS: -55, voicingRatio: 0.35, spectralFlatness: 0.34, voicedSeconds: 3.5)
        XCTAssertNil(gate.diagnoseExtraMarkCandidate(
            mode: .whispered, stats: quietWhisper, signs: .init(quietWhisper), anchorProfile: baseProfile
        ))

        // Same-person mix-up floor (0.30): cos 0.25 (< 0.30) rejected as anotherVoice; cos 0.35 (>= 0.30) accepted.
        let stranger = gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: nil,
            embedding: unitAxis(1, cosineWithAxis0: 0.25),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        )
        guard case .failure(.anotherVoice) = stranger else {
            return XCTFail("Expected .failure(.anotherVoice), got \(stranger)")
        }

        // Accumulate 4 chunks (~14 s >= 12 s), testing mid-clip bystander rejection without corrupting pending.
        var pending: VoiceLockPendingMark?
        let c1 = try gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: pending,
            embedding: unitAxis(1, cosineWithAxis0: 0.35),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        ).get()
        XCTAssertNil(c1.completedProfile)
        pending = c1.pending

        // Bystander chunk has cos 0.34 with spoken anchor but orthogonal axis (axis 2) vs pending (axis 1).
        let bystander = gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: pending,
            embedding: unitAxis(2, cosineWithAxis0: 0.34),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        )
        guard case .failure(.anotherVoice) = bystander else {
            return XCTFail("Expected .failure(.anotherVoice) for bystander, got \(bystander)")
        }

        let c2 = try gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: pending,
            embedding: unitAxis(1, cosineWithAxis0: 0.34),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        ).get()
        XCTAssertNil(c2.completedProfile)
        pending = c2.pending

        let c3 = try gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: pending,
            embedding: unitAxis(1, cosineWithAxis0: 0.36),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        ).get()
        // At 10.5 s (< 12 s), whisper setup must still be accumulating.
        XCTAssertNil(c3.completedProfile)
        pending = c3.pending

        let c4 = try gate.enrollExtraMarkChecked(
            mode: .whispered,
            anchorProfile: baseProfile,
            pending: pending,
            embedding: unitAxis(1, cosineWithAxis0: 0.33),
            stats: quietWhisper,
            signs: .init(quietWhisper)
        ).get()
        let updated = try XCTUnwrap(c4.completedProfile)
        XCTAssertTrue(updated.hasWhisperedMark)
        XCTAssertEqual(updated.prototypes.count, 2)
        XCTAssertEqual(updated.prototypes[0].slot, .anchorClean)
        XCTAssertEqual(updated.prototypes[0].embedding, anchor)
        let wMark = try XCTUnwrap(updated.mark(in: .whispered))
        XCTAssertEqual(wMark.kind, .whispered)
        XCTAssertEqual(wMark.handicap, VoiceLockGate.defaultWhisperedHandicap)
        XCTAssertEqual(updated.prototypeHandicaps, [0.0, 0.15])
    }

    func testOtherLanguageEnrollmentUsesSameCodeWithoutHandicap() throws {
        let gate = VoiceLockGate()
        let anchor = unitAxis(0)
        let baseProfile = VoiceLockProfile(
            embedding: anchor,
            enrolledSeconds: 12.0,
            sampleCount: 4,
            enrolledDeviceUID: "BuiltInMic"
        )
        let spokenStats = VoiceLockAudioStats(rmsDBFS: -24, voicingRatio: 8.5, spectralFlatness: 0.08, voicedSeconds: 3.5)
        let quietStats = VoiceLockAudioStats(rmsDBFS: -55, voicingRatio: 8.5, spectralFlatness: 0.08, voicedSeconds: 3.5)

        // Quiet -55 dBFS is too quiet for spoken other-language (floor -48 dBFS).
        XCTAssertEqual(gate.diagnoseExtraMarkCandidate(
            mode: .otherLanguage, stats: quietStats, signs: .init(quietStats), anchorProfile: baseProfile
        ), .tooQuiet)

        // Below spoken anchor floor (0.35) rejected as anotherVoice.
        let lowAnchor = gate.enrollExtraMarkChecked(
            mode: .otherLanguage,
            anchorProfile: baseProfile,
            pending: nil,
            embedding: unitAxis(3, cosineWithAxis0: 0.25),
            stats: spokenStats,
            signs: .init(spokenStats)
        )
        guard case .failure(.anotherVoice) = lowAnchor else {
            return XCTFail("Expected .failure(.anotherVoice) for low anchor similarity, got \(lowAnchor)")
        }

        var pending: VoiceLockPendingMark?
        var completed: VoiceLockProfile?
        for c: Float in [0.55, 0.56, 0.54] {
            let res = try gate.enrollExtraMarkChecked(
                mode: .otherLanguage,
                anchorProfile: baseProfile,
                pending: pending,
                embedding: unitAxis(3, cosineWithAxis0: c),
                stats: spokenStats,
                signs: .init(spokenStats)
            ).get()
            pending = res.pending
            completed = res.completedProfile
        }
        let updated = try XCTUnwrap(completed)
        XCTAssertTrue(updated.hasOtherLanguageMark)
        XCTAssertFalse(updated.hasWhisperedMark)
        let langMark = try XCTUnwrap(updated.mark(in: .altStyle))
        XCTAssertEqual(langMark.kind, .spoken)
        XCTAssertEqual(langMark.handicap, 0.0)
        XCTAssertEqual(updated.prototypeHandicaps, [0.0, 0.0])
    }

    func testPrecheckFailOpenSkipsWhisperFailOpenOnlyWhenWhisperedMarkExists() {
        let gate = VoiceLockGate()
        let anchor = unitAxis(0)
        let whisperStats = VoiceLockAudioStats(rmsDBFS: -42, voicingRatio: 0.35, spectralFlatness: 0.34, voicedSeconds: 2.5)
        let spokenOnly = VoiceLockProfile(embedding: anchor, enrolledSeconds: 12.0, sampleCount: 4, enrolledDeviceUID: "MicA")
        let withWhisper = spokenOnly.withMark(
            VoiceLockPrototype(
                slot: .whispered,
                embedding: unitAxis(1, cosineWithAxis0: 0.25),
                voicedSeconds: 10.5,
                rmsDBFS: -43,
                immutable: false
            )
        )

        // One-mark profile behavior unchanged: whispers fail open.
        XCTAssertEqual(
            gate.precheckFailOpen(stats: whisperStats, activeDeviceUID: "MicA", profile: spokenOnly),
            .whisperProfile
        )
        // With a whispered mark: does NOT fail open, so speaker comparison gates whispering strangers.
        XCTAssertNil(
            gate.precheckFailOpen(stats: whisperStats, activeDeviceUID: "MicA", profile: withWhisper)
        )
    }

    func testOldV1AndV2ProfilesLoadAndNewFilesStayReadableByOldReader() throws {
        let anchor = unitAxis(0)
        let otherLang = unitAxis(2, cosineWithAxis0: 0.55)
        let whisper = unitAxis(1, cosineWithAxis0: 0.25)

        // Strict simulation of the previous app binary's v2 reader (only knows 4 legacy slots, no kind/handicap/extraPrototypes).
        struct OldV2Archive: Decodable {
            enum OldSlot: String, Decodable { case anchorClean, quietClose, noisyRoom, altStyle }
            struct OldProto: Decodable {
                let slot: OldSlot
                let embedding: [Float]
                let voicedSeconds: Double
                let rmsDBFS: Double
                let snrDB: Double?
                let immutable: Bool
                let updatedAt: Date
            }
            struct OldProfile: Decodable {
                let embedding: [Float]
                let enrolledSeconds: Double
                let sampleCount: Int
                let enrolledDeviceUID: String?
                let updatedAt: Date
                let prototypes: [OldProto]?
            }
            let version: Int
            let profiles: [String: OldProfile]
            let lastUpdatedKey: String?
        }

        // Build new profile with spoken anchor + otherLanguage (.altStyle) + whispered (.whispered, 0.15).
        let profile = VoiceLockProfile(
            embedding: anchor,
            enrolledSeconds: 14.0,
            sampleCount: 4,
            enrolledDeviceUID: "BuiltInMic"
        )
        .withMark(VoiceLockPrototype(slot: .altStyle, embedding: otherLang, voicedSeconds: 10.5, rmsDBFS: -22, immutable: false))
        .withMark(VoiceLockPrototype(slot: .whispered, embedding: whisper, voicedSeconds: 10.5, rmsDBFS: -43, immutable: false))

        let dir = testTempDirectory("vl-compat")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "voice-lock-profile.json")
        let store = VoiceLockProfileStore(fileURL: fileURL)
        try store.save(profile)

        // 1. Old v2 reader decodes the newly saved archive without throwing and without unhandicapped whisper.
        let rawData = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let oldDecoded = try decoder.decode(OldV2Archive.self, from: rawData)
        XCTAssertEqual(oldDecoded.version, 2)
        let oldProfile = try XCTUnwrap(oldDecoded.profiles["BuiltInMic"])
        XCTAssertEqual(oldProfile.prototypes?.map(\.slot), [.anchorClean, .altStyle])
        XCTAssertEqual(oldProfile.prototypes?[0].embedding, anchor)

        // 2. New reader round-trips ALL 3 marks including whispered with exact handicap 0.15.
        let reloaded = try XCTUnwrap(store.load(forDeviceUID: "BuiltInMic"))
        XCTAssertEqual(reloaded.prototypes.map(\.slot), [.anchorClean, .altStyle, .whispered])
        XCTAssertEqual(reloaded.mark(in: .whispered)?.kind, .whispered)
        XCTAssertEqual(reloaded.mark(in: .whispered)?.handicap, 0.15)
        XCTAssertEqual(reloaded.mark(in: .altStyle)?.kind, .spoken)
        XCTAssertEqual(reloaded.mark(in: .altStyle)?.handicap, 0.0)

        // 3. Old v1 JSON (single embedding, no prototypes) loads cleanly.
        let v1OldJSON: [String: Any] = [
            "embedding": anchor,
            "enrolledSeconds": 12.0,
            "sampleCount": 4,
            "enrolledDeviceUID": "LegacyV1Mic",
            "updatedAt": "2025-06-01T00:00:00Z",
        ]
        let v1OldData = try JSONSerialization.data(withJSONObject: v1OldJSON)
        let decodedV1 = try decoder.decode(VoiceLockProfile.self, from: v1OldData)
        XCTAssertEqual(decodedV1.effectivePrototypes.count, 1)
        XCTAssertEqual(decodedV1.effectivePrototypes[0].slot, .anchorClean)
        XCTAssertEqual(decodedV1.prototypeHandicaps, [0.0])

        // 4. Old v2 JSON (no kind, no handicap, no extraPrototypes) loads cleanly with defaults.
        let v2OldJSON: [String: Any] = [
            "embedding": anchor,
            "enrolledSeconds": 12.0,
            "sampleCount": 4,
            "enrolledDeviceUID": "LegacyV2Mic",
            "updatedAt": "2026-01-01T00:00:00Z",
            "prototypes": [[
                "slot": "anchorClean",
                "embedding": anchor,
                "voicedSeconds": 12.0,
                "rmsDBFS": -22.0,
                "immutable": true,
                "updatedAt": "2026-01-01T00:00:00Z",
            ]],
        ]
        let v2OldData = try JSONSerialization.data(withJSONObject: v2OldJSON)
        let decodedV2 = try decoder.decode(VoiceLockProfile.self, from: v2OldData)
        XCTAssertEqual(decodedV2.prototypes.count, 1)
        XCTAssertEqual(decodedV2.prototypes[0].kind, .spoken)
        XCTAssertEqual(decodedV2.prototypes[0].handicap, 0.0)
    }

    func testRemovingMarksIndividuallyAndDeletingWholeVoice() throws {
        let anchor = unitAxis(0)
        let whisper1 = unitAxis(1, cosineWithAxis0: 0.25)
        let whisper2 = unitAxis(4, cosineWithAxis0: 0.28)
        let lang = unitAxis(3, cosineWithAxis0: 0.55)

        let dir = testTempDirectory("vl-remove")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "voice-lock-profile.json")
        let store = VoiceLockProfileStore(fileURL: fileURL)

        let full = VoiceLockProfile(embedding: anchor, enrolledSeconds: 14.0, sampleCount: 4, enrolledDeviceUID: "BuiltInMic")
            .withMark(VoiceLockPrototype(slot: .whispered, embedding: whisper1, voicedSeconds: 10.5, rmsDBFS: -43, immutable: false))
            .withMark(VoiceLockPrototype(slot: .altStyle, embedding: lang, voicedSeconds: 10.5, rmsDBFS: -23, immutable: false))
        XCTAssertEqual(full.prototypes.count, 3)

        // Redoing whisper replaces the existing whispered mark without duplicating.
        let redone = full.withMark(VoiceLockPrototype(slot: .whispered, embedding: whisper2, voicedSeconds: 10.5, rmsDBFS: -41, immutable: false))
        XCTAssertEqual(redone.prototypes.count, 3)
        XCTAssertEqual(redone.mark(in: .whispered)?.embedding, whisper2)

        // Removing whisper leaves spoken anchor and other language intact, and omits extraPrototypes in JSON.
        let noWhisper = redone.removingMark(in: .whispered)
        XCTAssertFalse(noWhisper.hasWhisperedMark)
        XCTAssertTrue(noWhisper.hasOtherLanguageMark)
        XCTAssertEqual(noWhisper.prototypes.map(\.slot), [.anchorClean, .altStyle])
        try store.save(noWhisper)
        let savedText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(savedText.contains("extraPrototypes"))

        // Removing other language leaves spoken anchor intact.
        let anchorOnly = noWhisper.removingMark(in: .altStyle)
        XCTAssertEqual(anchorOnly.prototypes.map(\.slot), [.anchorClean])
        XCTAssertEqual(anchorOnly.embedding, anchor)

        // Immutable anchor cannot be removed individually.
        let stillAnchor = anchorOnly.removingMark(in: .anchorClean)
        XCTAssertEqual(stillAnchor.prototypes.map(\.slot), [.anchorClean])

        // "Delete my voice" (store.clear) removes everything.
        try store.clear()
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertNil(store.load())
    }

    func testTwoMicrophonesKeepSeparateMarksAndProfiles() throws {
        let dir = testTempDirectory("vl-twomics")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VoiceLockProfileStore(fileURL: dir.appending(path: "voice-lock-profile.json"))

        let micAAnchor = unitAxis(0)
        let micAWhisper = unitAxis(1, cosineWithAxis0: 0.25)
        let micBAnchor = unitAxis(5)
        let micBLang = unitAxis(6, cosineWithAxis0: 0.60)

        let micA = VoiceLockProfile(embedding: micAAnchor, enrolledSeconds: 14.0, sampleCount: 4, enrolledDeviceUID: "BuiltInMic")
            .withMark(VoiceLockPrototype(slot: .whispered, embedding: micAWhisper, voicedSeconds: 10.5, rmsDBFS: -43, immutable: false))
        let micB = VoiceLockProfile(embedding: micBAnchor, enrolledSeconds: 14.0, sampleCount: 4, enrolledDeviceUID: "AirPodsPro")
            .withMark(VoiceLockPrototype(slot: .altStyle, embedding: micBLang, voicedSeconds: 10.5, rmsDBFS: -22, immutable: false))

        try store.save(micA)
        try store.save(micB)

        let both = store.loadAll()
        XCTAssertEqual(both.count, 2)
        let chosenA = try XCTUnwrap(VoiceLockReference.choose(from: both, key: "BuiltInMic", requiredSeconds: 12.0))
        let chosenB = try XCTUnwrap(VoiceLockReference.choose(from: both, key: "AirPodsPro", requiredSeconds: 12.0))
        XCTAssertTrue(chosenA.hasWhisperedMark)
        XCTAssertFalse(chosenA.hasOtherLanguageMark)
        XCTAssertFalse(chosenB.hasWhisperedMark)
        XCTAssertTrue(chosenB.hasOtherLanguageMark)

        // Removing whisper on Mic A leaves Mic B untouched.
        try store.save(chosenA.removingMark(in: .whispered))
        let afterRemoveA = store.loadAll()
        XCTAssertFalse(try XCTUnwrap(afterRemoveA["BuiltInMic"]).hasWhisperedMark)
        XCTAssertTrue(try XCTUnwrap(afterRemoveA["AirPodsPro"]).hasOtherLanguageMark)
        XCTAssertEqual(afterRemoveA["AirPodsPro"]?.embedding, micBAnchor)

        // Clearing one mic leaves the other intact; full clear removes both.
        try store.clear(deviceUID: "BuiltInMic")
        XCTAssertNil(store.load(forDeviceUID: "BuiltInMic"))
        XCTAssertNotNil(store.load(forDeviceUID: "AirPodsPro"))

        try store.clear()
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    func testVoiceLockMarksMatchSharedConformanceFixtures() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let fixtureURL = root.appending(path: "core/conformance/fixtures/voice-lock-marks.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("voice-lock-marks.json not present at \(fixtureURL.path)")
        }

        struct FixtureFile: Decodable {
            struct StepCase: Decodable {
                let name: String
                let shortSimilarities: [Float]
                let longSimilarities: [Float]
                let handicaps: [Float]
                let expectedIndex: Int
                let expectedShort: Float
                let expectedLong: Float
            }
            struct Stats: Decodable {
                let rmsDBFS: Double
                let voicingRatio: Double
                let spectralFlatness: Double
                let voicedSeconds: Double
            }
            struct Chunk: Decodable {
                let cosAnchor: Float
                let axis: Int
                let stats: Stats
                let signs: Signs?
                let again: Bool?
            }
            struct Signs: Decodable {
                let voiceBandDBFS: Double
                let voicingRatio: Double
                let breathRiseDB: Double
                let pitch: Double?
                var signs: VoiceLockWhisperSigns {
                    .init(
                        voiceBandDBFS: voiceBandDBFS, voicingRatio: voicingRatio, breathRiseDB: breathRiseDB, pitch: pitch
                    )
                }
            }
            struct SoundCase: Decodable {
                let name: String
                let hum: Double
                let breath: Double
                let voice: Double
                let expected: Signs
            }
            struct WhisperAudioCase: Decodable {
                let name: String
                let hum: Double
                let brown: Double
                let breath: Double
                let voice: Double
                let f0: Double
                let jitter: Double
                let fan: Double
                let expectedIsWhisperAudio: Bool
                let expectedLegacyIsWhisperAudio: Bool
                let expectedEnrollmentRejection: String?
                let expectedPrecheckReason: String?
            }
            struct EnrollCase: Decodable {
                let name: String
                let spokenVoicingRatio: Double?
                let mode: String
                let chunks: [Chunk]
                let expectedOutcome: String
                let expectedRejection: String?
                let expectedProtoCount: Int?
                let expectedSlot: String?
                let expectedKind: String?
                let expectedHandicap: Float?
            }
            struct ViterbiCase: Decodable {
                let name: String
                let hasWhisperedMark: Bool
                let stats: Stats
                let wholeSimilarity: Float
                let stepSimilarities: [Float]
                let words: [[Double]]
                let expectedKind: String
                let expectedReason: String?
                let expectedKeptIndices: [Int]?
            }
            let soundCases: [SoundCase]
            let whisperAudioCases: [WhisperAudioCase]
            let stepCases: [StepCase]
            let enrollmentCases: [EnrollCase]
            let viterbiWhisperCases: [ViterbiCase]
        }

        let data = try Data(contentsOf: fixtureURL)
        let fixtures = try JSONDecoder().decode(FixtureFile.self, from: data)
        XCTAssertEqual(fixtures.stepCases.count, 7)
        XCTAssertEqual(fixtures.enrollmentCases.count, 27)
        XCTAssertEqual(fixtures.soundCases.count, 4)
        XCTAssertEqual(fixtures.whisperAudioCases.count, 8)
        XCTAssertEqual(fixtures.viterbiWhisperCases.count, 3)

        for sound in fixtures.soundCases {
            let signs = VoiceLockGate.whisperSigns(samples: roomSignal(hum: sound.hum, breath: sound.breath, voice: sound.voice))
            XCTAssertEqual(signs.voiceBandDBFS, sound.expected.voiceBandDBFS, accuracy: 1e-6, sound.name)
            XCTAssertEqual(signs.voicingRatio, sound.expected.voicingRatio, accuracy: 1e-6 * max(1, sound.expected.voicingRatio), sound.name)
            XCTAssertEqual(signs.breathRiseDB, sound.expected.breathRiseDB, accuracy: 1e-6, sound.name)
        }

        let fixtureGate = VoiceLockGate()
        let fixtureProfile = VoiceLockProfile(
            embedding: unitAxis(0), enrolledSeconds: 14.0, sampleCount: 4, enrolledDeviceUID: "mic-a"
        )
        for wc in fixtures.whisperAudioCases {
            let samples = macBookRoomSound(
                hum: wc.hum, brown: wc.brown, breath: wc.breath, voice: wc.voice,
                f0: wc.f0, jitter: wc.jitter, fan: wc.fan
            )
            let stats = VoiceLockGate.analyzeAudio(samples: samples)
            XCTAssertEqual(VoiceLockGate.isWhisperAudio(samples: samples), wc.expectedIsWhisperAudio, wc.name)
            XCTAssertEqual(fixtureGate.isWhisperAudio(stats: stats), wc.expectedLegacyIsWhisperAudio, wc.name)
            XCTAssertEqual(
                fixtureGate.diagnoseEnrollmentCandidate(stats: stats, samples: samples)?.rawValue,
                wc.expectedEnrollmentRejection,
                wc.name
            )
            XCTAssertEqual(
                fixtureGate.precheckFailOpen(
                    stats: stats, activeDeviceUID: "mic-a", profile: fixtureProfile
                )?.rawValue,
                wc.expectedPrecheckReason,
                wc.name
            )
        }

        for sc in fixtures.stepCases {
            let step = try XCTUnwrap(VoiceLockGate.selectStepMarks(
                shortSimilarities: sc.shortSimilarities,
                longSimilarities: sc.longSimilarities,
                handicaps: sc.handicaps
            ), sc.name)
            XCTAssertEqual(step.bestIndex, sc.expectedIndex, sc.name)
            XCTAssertEqual(step.simShort, sc.expectedShort, accuracy: 1e-6, sc.name)
            XCTAssertEqual(step.simLong, sc.expectedLong, accuracy: 1e-6, sc.name)
        }

        let gate = VoiceLockGate()
        let anchor = unitAxis(0)
        for ec in fixtures.enrollmentCases {
            let mode: VoiceLockExtraMark = ec.mode == "whispered" ? .whispered : .otherLanguage
            let base = VoiceLockProfile(embedding: anchor, enrolledSeconds: 12.0, sampleCount: 4, enrolledDeviceUID: "MicA", spokenVoicingRatio: ec.spokenVoicingRatio)
            var pending: VoiceLockPendingMark?
            var completed: VoiceLockProfile?
            var rejected: VoiceLockEnrollmentRejection?
            for ch in ec.chunks {
                let st = VoiceLockAudioStats(
                    rmsDBFS: ch.stats.rmsDBFS,
                    voicingRatio: ch.stats.voicingRatio,
                    spectralFlatness: ch.stats.spectralFlatness,
                    voicedSeconds: ch.stats.voicedSeconds
                )
                switch gate.enrollExtraMarkChecked(
                    mode: mode,
                    anchorProfile: base,
                    pending: pending,
                    embedding: unitAxis(ch.axis, cosineWithAxis0: ch.cosAnchor),
                    stats: st,
                    signs: ch.signs?.signs ?? .init(st),
                    again: ch.again ?? false
                ) {
                case let .success(res):
                    pending = res.pending
                    completed = res.completedProfile
                case let .failure(reason):
                    rejected = reason
                }
            }
            switch ec.expectedOutcome {
            case "reject":
                XCTAssertEqual(rejected?.rawValue, ec.expectedRejection, ec.name)
            case "accumulating":
                XCTAssertNil(rejected, ec.name)
                XCTAssertNil(completed, ec.name)
                XCTAssertNotNil(pending, ec.name)
            case "completed":
                XCTAssertNil(rejected, ec.name)
                let done = try XCTUnwrap(completed, ec.name)
                XCTAssertEqual(done.prototypes.count, ec.expectedProtoCount, ec.name)
                let mark = try XCTUnwrap(done.mark(in: mode.slot), ec.name)
                XCTAssertEqual(mark.slot.rawValue, ec.expectedSlot, ec.name)
                XCTAssertEqual(mark.kind.rawValue, ec.expectedKind, ec.name)
                XCTAssertEqual(mark.handicap, ec.expectedHandicap ?? -1, accuracy: 1e-6, ec.name)
            default:
                XCTFail("Unexpected outcome \(ec.expectedOutcome) in \(ec.name)")
            }
        }

        for vc in fixtures.viterbiWhisperCases {
            var profile = VoiceLockProfile(embedding: anchor, enrolledSeconds: 12.0, sampleCount: 4, enrolledDeviceUID: "MicA")
            if vc.hasWhisperedMark {
                profile = profile.withMark(
                    VoiceLockPrototype(
                        slot: .whispered,
                        embedding: unitAxis(1, cosineWithAxis0: 0.25),
                        voicedSeconds: 10.5,
                        rmsDBFS: -42,
                        immutable: false
                    )
                )
            }
            let st = VoiceLockAudioStats(
                rmsDBFS: vc.stats.rmsDBFS,
                voicingRatio: vc.stats.voicingRatio,
                spectralFlatness: vc.stats.spectralFlatness,
                voicedSeconds: vc.stats.voicedSeconds
            )
            let words = vc.words.map { VoiceLockTimedWord(startSeconds: $0[0], endSeconds: $0[1]) }
            let filtered = gate.viterbiFilterWords(
                enabled: true,
                stats: st,
                activeDeviceUID: "MicA",
                profile: profile,
                words: words,
                wholeSimilarity: vc.wholeSimilarity,
                stepSimilarities: vc.stepSimilarities
            )
            switch (vc.expectedKind, filtered) {
            case let ("passThrough", .passThrough(reason)):
                if let expectedReason = vc.expectedReason {
                    XCTAssertEqual(reason.rawValue, expectedReason, vc.name)
                }
            case ("suppressAll", .suppressAll): break
            case let ("keepSubset", .keepSubset(indices)):
                XCTAssertEqual(indices, vc.expectedKeptIndices, vc.name)
            default:
                XCTFail("Mismatch for \(vc.name): expected \(vc.expectedKind), got \(filtered)")
            }
        }
    }

    private func macBookRoomSound(
        hum: Double, brown: Double, breath: Double, voice: Double, f0: Double, jitter: Double, fan: Double
    ) -> [Float] {
        let count = 56_000
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var prevW = 0.0, b1 = 0.0, b2 = 0.0, bHP = 0.0, lp1 = 0.0
        var y1 = 0.0, y2 = 0.0, f1_1 = 0.0, f1_2 = 0.0, ph = 0.0
        let a1_2 = -2.0 * 0.90 * cos(2.0 * Double.pi * 1_800.0 / 16_000.0), a2_2 = 0.90 * 0.90
        let a1_1 = -2.0 * 0.88 * cos(2.0 * Double.pi * 650.0 / 16_000.0), a2_1 = 0.88 * 0.88
        let harmonics: [(Double, Double)] = [
            (1.0, 1.0), (2.0, 0.72), (3.0, 0.48), (4.0, 0.34), (5.0, 0.24), (6.0, 0.16), (7.0, 0.10),
        ]
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let w = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0
            let hp = w - 0.85 * prevW
            prevW = w
            lp1 = 0.55 * lp1 + 0.45 * hp
            let y = 0.25 * lp1 - a1_2 * y1 - a2_2 * y2
            (y2, y1) = (y1, y)
            let z = 0.16 * lp1 - a1_1 * f1_1 - a2_1 * f1_2
            (f1_2, f1_1) = (f1_1, z)
            b1 = 0.96 * b1 + 0.04 * w
            b2 = 0.96 * b2 + 0.04 * b1
            bHP = 0.992 * bHP + 0.008 * b2
            let bn = (b2 - bHP) * 14.0
            let turn = 2.0 * Double.pi * Double(i) / 16_000.0
            let burst = pow(max(0.0, sin(turn * 1.5)), 2.0)
            let hm = 0.55 * sin(turn * 60.0) + 0.83 * sin(turn * 120.0 + 0.7)
            ph += 2.0 * Double.pi * f0 * (1.0 + 0.06 * sin(turn * 0.7) + jitter * w) / 16_000.0
            let folds = voice == 0.0 ? 0.0 : 0.5 * harmonics.reduce(0.0) { $0 + $1.1 * sin($1.0 * ph) }
            out[i] = Float(
                hum * hm + brown * bn + (0.0002 + breath * burst) * (y + z)
                    + voice * burst * folds + fan * (0.8 * w + 0.35 * sin(turn * 180.0))
            )
        }
        return out
    }

    func testSampleBasedWhisperCheckHearsMacBookRoomHumWithoutRegressingPrecheck() {
        let gate = VoiceLockGate()
        let whisperInHum = macBookRoomSound(
            hum: 0.009, brown: 0.009, breath: 0.025, voice: 0.0, f0: 120.0, jitter: 0.0, fan: 0.0
        )
        let stats = VoiceLockGate.analyzeAudio(samples: whisperInHum)
        XCTAssertGreaterThan(stats.voicingRatio, 100.0)
        XCTAssertLessThan(stats.spectralFlatness, 0.12)
        XCTAssertFalse(gate.isWhisperAudio(stats: stats))
        XCTAssertTrue(VoiceLockGate.isWhisperAudio(samples: whisperInHum))
        XCTAssertEqual(gate.diagnoseEnrollmentCandidate(stats: stats, samples: whisperInHum), .tooNoisy)
        XCTAssertFalse(gate.isCleanEnrollmentCandidate(stats: stats, samples: whisperInHum))

        // precheckFailOpen intentionally keeps legacy stats behavior so app callers
        // still run speaker comparison on owners' room-hum whispers.
        let spokenOnlyProfile = VoiceLockProfile(
            embedding: unitAxis(0), enrolledSeconds: 14.0, sampleCount: 4, enrolledDeviceUID: "BuiltInMic"
        )
        XCTAssertNil(gate.precheckFailOpen(
            stats: stats, activeDeviceUID: "BuiltInMic", profile: spokenOnlyProfile
        ))

        // Edge cases: silence, DC bias, short clip, and non-finite samples return false.
        XCTAssertFalse(VoiceLockGate.isWhisperAudio(samples: []))
        XCTAssertFalse(VoiceLockGate.isWhisperAudio(samples: [Float](repeating: 0, count: 16_000)))
        XCTAssertFalse(VoiceLockGate.isWhisperAudio(samples: [Float](repeating: 0.05, count: 16_000)))
        XCTAssertFalse(VoiceLockGate.isWhisperAudio(samples: Array(whisperInHum.prefix(400))))
        var withNaN = whisperInHum
        withNaN[1000] = .nan
        XCTAssertFalse(VoiceLockGate.isWhisperAudio(samples: withNaN))
        // DC-biased whisper still recognized cleanly.
        let dcWhisper = whisperInHum.map { $0 + 0.05 }
        XCTAssertTrue(VoiceLockGate.isWhisperAudio(samples: dcWhisper))
    }
}
