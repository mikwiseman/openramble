import Foundation
import XCTest
@testable import DictationCore

final class VoiceLockTests: XCTestCase {
    private func unitVector(dominant index: Int, dim: Int = VoiceLockGate.embeddingDimension, jitter: Float = 0) -> [Float] {
        var vector = [Float](repeating: jitter, count: dim)
        vector[index] = 1.0
        return SpeakerClustering.l2Normalize(vector)!
    }

    private func voicedSpeechSignal(
        durationSeconds: Double,
        sampleRate: Int = 16_000,
        amplitude: Float = 0.20,
        fundamentalHz: Double = 160.0
    ) -> [Float] {
        let count = Int(durationSeconds * Double(sampleRate))
        var samples = [Float](repeating: 0, count: count)
        let twoPi = 2.0 * Double.pi
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            // Strong voiced fundamental + 2nd harmonic in 80-450 Hz, minimal high-frequency energy.
            let s = 0.75 * sin(twoPi * fundamentalHz * t)
                + 0.25 * sin(twoPi * (fundamentalHz * 2.0) * t)
            samples[i] = amplitude * Float(s)
        }
        return samples
    }

    private func whisperLikeNoiseSignal(
        durationSeconds: Double,
        sampleRate: Int = 16_000,
        amplitude: Float = 0.08
    ) -> [Float] {
        // Deterministic high-passed pseudo-random noise (flat spectrum > 1.5 kHz, almost no 80-450 Hz voicing).
        let count = Int(durationSeconds * Double(sampleRate))
        var samples = [Float](repeating: 0, count: count)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var prev: Float = 0
        for i in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let raw = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: state >> 32))) / Float(Int32.max)
            // First-order differentiator strongly attenuates 80-450 Hz while preserving flat 1.5-6 kHz energy.
            let highPassed = raw - 0.95 * prev
            prev = raw
            samples[i] = amplitude * highPassed
        }
        return samples
    }

    // MARK: - Signal Analysis

    func testAnalyzeAudioDistinguishesVoicedSpeechFromWhisperAndSilence() {
        let voiced = voicedSpeechSignal(durationSeconds: 2.0, amplitude: 0.20)
        let voicedStats = VoiceLockGate.analyzeAudio(samples: voiced, sampleRate: 16_000)
        XCTAssertGreaterThan(voicedStats.voicedSeconds, 1.5)
        XCTAssertGreaterThan(voicedStats.rmsDBFS, -30.0)
        XCTAssertGreaterThan(voicedStats.voicingRatio, 10.0)
        XCTAssertLessThan(voicedStats.spectralFlatness, 0.20)

        let whisper = whisperLikeNoiseSignal(durationSeconds: 2.0, amplitude: 0.08)
        let whisperStats = VoiceLockGate.analyzeAudio(samples: whisper, sampleRate: 16_000)
        XCTAssertGreaterThan(whisperStats.voicedSeconds, 1.5)
        XCTAssertLessThan(whisperStats.voicingRatio, VoiceLockGate.defaultWhisperVoicingCeiling)
        XCTAssertGreaterThan(whisperStats.spectralFlatness, VoiceLockGate.defaultWhisperFlatnessFloor)

        let silence = [Float](repeating: 0, count: 16_000 * 2)
        let silenceStats = VoiceLockGate.analyzeAudio(samples: silence, sampleRate: 16_000)
        XCTAssertEqual(silenceStats.voicedSeconds, 0.0, accuracy: 0.001)
        XCTAssertLessThan(silenceStats.rmsDBFS, VoiceLockGate.defaultQuietFloorDBFS)
    }

    // MARK: - Silent Auto-Enrollment

    func testAutoEnrollmentAccumulatesTwelveSecondsAndRejectsUncleanTakes() {
        let gate = VoiceLockGate()
        let deviceUID = "BuiltInMicrophoneDevice"
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let shortStats = VoiceLockAudioStats(rmsDBFS: -22.0, voicingRatio: 12.0, spectralFlatness: 0.05, voicedSeconds: 1.2)
        let quietStats = VoiceLockAudioStats(rmsDBFS: -52.0, voicingRatio: 12.0, spectralFlatness: 0.05, voicedSeconds: 3.0)
        let whisperStats = VoiceLockAudioStats(rmsDBFS: -25.0, voicingRatio: 0.4, spectralFlatness: 0.45, voicedSeconds: 3.0)
        let noisyFlatStats = VoiceLockAudioStats(rmsDBFS: -24.0, voicingRatio: 3.2, spectralFlatness: 0.30, voicedSeconds: 3.0)
        let brightVoiceStats = VoiceLockAudioStats(rmsDBFS: -24.0, voicingRatio: 2.5, spectralFlatness: 0.14, voicedSeconds: 3.0)
        let cleanStats = VoiceLockAudioStats(rmsDBFS: -22.0, voicingRatio: 11.5, spectralFlatness: 0.06, voicedSeconds: 4.0)

        XCTAssertFalse(gate.isCleanEnrollmentCandidate(stats: shortStats))
        XCTAssertFalse(gate.isCleanEnrollmentCandidate(stats: quietStats))
        XCTAssertFalse(gate.isCleanEnrollmentCandidate(stats: whisperStats))
        XCTAssertFalse(gate.isCleanEnrollmentCandidate(stats: noisyFlatStats))
        XCTAssertTrue(gate.isCleanEnrollmentCandidate(stats: brightVoiceStats))
        XCTAssertTrue(gate.isCleanEnrollmentCandidate(stats: cleanStats))

        // Unclean takes never start or mutate a profile.
        XCTAssertNil(gate.enroll(profile: nil, embedding: unitVector(dominant: 0), stats: shortStats, activeDeviceUID: deviceUID, now: baseDate))
        XCTAssertNil(gate.enroll(profile: nil, embedding: unitVector(dominant: 0), stats: whisperStats, activeDeviceUID: deviceUID, now: baseDate))

        // Malformed embedding dimensions are ignored.
        XCTAssertNil(gate.enroll(profile: nil, embedding: [1, 0, 0], stats: cleanStats, activeDeviceUID: deviceUID, now: baseDate))

        // Three 4.0s clean takes reach 12.0s and produce a unit-norm 256-dim vector.
        var profile: VoiceLockProfile?
        for i in 0..<3 {
            let emb = unitVector(dominant: 0, jitter: Float(i) * 0.01)
            profile = gate.enroll(
                profile: profile,
                embedding: emb,
                stats: cleanStats,
                activeDeviceUID: deviceUID,
                now: baseDate.addingTimeInterval(Double(i) * 10)
            )
            XCTAssertNotNil(profile)
            if i == 0, let partial = profile {
                // Inconsistent bystander utterance (< 0.40 cosine) must be rejected without poisoning.
                XCTAssertNil(gate.enroll(
                    profile: partial,
                    embedding: unitVector(dominant: 1),
                    stats: cleanStats,
                    activeDeviceUID: deviceUID,
                    now: baseDate.addingTimeInterval(5)
                ))
            }
            if i < 2 {
                XCTAssertFalse(profile!.isReady, "Must remain not ready below 12.0s")
            }
        }

        guard let enrolled = profile else {
            XCTFail("Expected completed enrollment profile")
            return
        }
        XCTAssertTrue(enrolled.isReady)
        XCTAssertEqual(enrolled.enrolledSeconds, 12.0, accuracy: 0.001)
        XCTAssertEqual(enrolled.sampleCount, 3)
        XCTAssertEqual(enrolled.enrolledDeviceUID, deviceUID)
        XCTAssertEqual(enrolled.embedding.count, VoiceLockGate.embeddingDimension)

        let norm = sqrt(enrolled.embedding.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)

        // Once ready on the same microphone, further takes do not drift the profile.
        let afterReady = gate.enroll(
            profile: enrolled,
            embedding: unitVector(dominant: 5),
            stats: cleanStats,
            activeDeviceUID: deviceUID,
            now: baseDate.addingTimeInterval(100)
        )
        XCTAssertEqual(afterReady, enrolled)
    }

    // MARK: - Theta = 0.20 Stranger Rejection vs User Acceptance

    func testGateRejectsStrangerAndKeepsUserAndOverlapAtThetaZeroPointTwoZero() {
        let gate = VoiceLockGate()
        XCTAssertEqual(gate.theta, 0.20, accuracy: 1e-6)

        let deviceUID = "BuiltInMicrophoneDevice"
        let readyProfile = VoiceLockProfile(
            embedding: unitVector(dominant: 0),
            enrolledSeconds: 12.5,
            sampleCount: 4,
            enrolledDeviceUID: deviceUID,
            updatedAt: Date()
        )
        let normalStats = VoiceLockAudioStats(rmsDBFS: -26.0, voicingRatio: 9.0, spectralFlatness: 0.08, voicedSeconds: 2.5)

        // Stranger speaking while user is paused (sim = 0.09 < 0.20) -> suppress!
        let strangerDecision = gate.evaluate(
            stats: normalStats,
            wholeSimilarity: 0.09,
            maxSubWindowSimilarity: 0.09,
            activeDeviceUID: deviceUID,
            profile: readyProfile
        )
        XCTAssertEqual(strangerDecision, .suppressStranger(score: 0.09))
        XCTAssertFalse(strangerDecision.shouldKeep)

        // User speaking normally (sim = 0.78 >= 0.20) -> keep!
        let userDecision = gate.evaluate(
            stats: normalStats,
            wholeSimilarity: 0.78,
            maxSubWindowSimilarity: 0.78,
            activeDeviceUID: deviceUID,
            profile: readyProfile
        )
        XCTAssertEqual(userDecision, .keep(.speakerMatched))
        XCTAssertTrue(userDecision.shouldKeep)

        // Overlap take (whole clip dragged down by stranger to 0.12, but one 2s sub-window matches user at 0.36) -> keep!
        let overlapDecision = gate.evaluate(
            stats: normalStats,
            wholeSimilarity: 0.12,
            maxSubWindowSimilarity: 0.36,
            activeDeviceUID: deviceUID,
            profile: readyProfile
        )
        XCTAssertEqual(overlapDecision, .keep(.speakerMatched))
        XCTAssertTrue(overlapDecision.shouldKeep)

        // Exact boundary theta = 0.20 -> keep!
        let boundaryDecision = gate.evaluate(
            stats: normalStats,
            wholeSimilarity: 0.20,
            maxSubWindowSimilarity: 0.15,
            activeDeviceUID: deviceUID,
            profile: readyProfile
        )
        XCTAssertEqual(boundaryDecision, .keep(.speakerMatched))
    }

    // MARK: - Fail-Open Safety Gates

    func testAllFailOpenSafetyGatesKeepSpeechEvenWithLowSimilarity() {
        let gate = VoiceLockGate()
        let macMic = "BuiltInMicrophoneDevice"
        let airPods = "AA-BB-CC-DD-EE-FF:input"
        let readyProfile = VoiceLockProfile(
            embedding: unitVector(dominant: 0),
            enrolledSeconds: 14.0,
            sampleCount: 5,
            enrolledDeviceUID: macMic,
            updatedAt: Date()
        )
        let normalStats = VoiceLockAudioStats(rmsDBFS: -25.0, voicingRatio: 10.0, spectralFlatness: 0.07, voicedSeconds: 2.0)

        // 1. Incomplete enrollment (< 12s) -> fail-open
        let partialProfile = VoiceLockProfile(
            embedding: unitVector(dominant: 0),
            enrolledSeconds: 11.9,
            sampleCount: 3,
            enrolledDeviceUID: macMic,
            updatedAt: Date()
        )
        XCTAssertEqual(
            gate.evaluate(stats: normalStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: macMic, profile: partialProfile),
            .keep(.profileNotReady)
        )
        XCTAssertEqual(
            gate.evaluate(stats: normalStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: macMic, profile: nil),
            .keep(.profileNotReady)
        )

        // 2. Very short utterance (< 0.45s voiced) -> fail-open
        let shortStats = VoiceLockAudioStats(rmsDBFS: -25.0, voicingRatio: 10.0, spectralFlatness: 0.07, voicedSeconds: 0.44)
        XCTAssertEqual(
            gate.evaluate(stats: shortStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: macMic, profile: readyProfile),
            .keep(.tooShort)
        )

        // 3. Near-digital-zero audio (< -78.0 dBFS) -> fail-open
        let ultraQuietStats = VoiceLockAudioStats(rmsDBFS: -78.5, voicingRatio: 10.0, spectralFlatness: 0.07, voicedSeconds: 2.0)
        XCTAssertEqual(
            gate.evaluate(stats: ultraQuietStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: macMic, profile: readyProfile),
            .keep(.tooQuiet)
        )

        // 4. Whisper spectral profile (voicingRatio < 0.85 && flatness > 0.22) -> fail-open
        let whisperStats = VoiceLockAudioStats(rmsDBFS: -38.0, voicingRatio: 0.60, spectralFlatness: 0.31, voicedSeconds: 2.2)
        XCTAssertEqual(
            gate.evaluate(stats: whisperStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: macMic, profile: readyProfile),
            .keep(.whisperProfile)
        )

        // 5. Microphone UID change (MacBook -> AirPods) -> fail-open + allows clean re-adaptation
        XCTAssertEqual(
            gate.evaluate(stats: normalStats, wholeSimilarity: 0.01, maxSubWindowSimilarity: 0.01, activeDeviceUID: airPods, profile: readyProfile),
            .keep(.microphoneChanged)
        )
        let readapting = gate.enroll(
            profile: readyProfile,
            embedding: unitVector(dominant: 2),
            stats: VoiceLockAudioStats(rmsDBFS: -22.0, voicingRatio: 8.0, spectralFlatness: 0.06, voicedSeconds: 3.5),
            activeDeviceUID: airPods
        )
        XCTAssertEqual(readapting?.enrolledDeviceUID, airPods)
        XCTAssertEqual(readapting?.enrolledSeconds ?? 0, 3.5, accuracy: 0.001)
        XCTAssertEqual(readapting?.sampleCount, 1)
        XCTAssertFalse(readapting?.isReady ?? true)

        // 6. Missing similarity (e.g. speaker model not downloaded) -> fail-open
        XCTAssertEqual(
            gate.evaluate(stats: normalStats, wholeSimilarity: nil, maxSubWindowSimilarity: nil, activeDeviceUID: macMic, profile: readyProfile),
            .keep(.similarityUnavailable)
        )
    }

    // MARK: - Profile Store Persistence & Clear

    func testProfileStorePersistsAndClearsWithOneClick() throws {
        let dir = URL.temporaryDirectory.appending(path: "voicelock-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        let store = VoiceLockProfileStore(fileURL: fileURL)

        XCTAssertNil(store.load())

        let savedDate = Date(timeIntervalSince1970: 1_700_001_234)
        let profile = VoiceLockProfile(
            embedding: unitVector(dominant: 7),
            enrolledSeconds: 13.5,
            sampleCount: 4,
            enrolledDeviceUID: "BuiltInMicrophoneDevice",
            updatedAt: savedDate
        )
        try store.save(profile)

        let loaded = store.load()
        XCTAssertEqual(loaded, profile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let resourceValues = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true)
        let folder = URL(filePath: fileURL.deletingLastPathComponent().path)
        XCTAssertNotEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true,
                          "History lies in the same folder on the Mac")

        // 1-click clear removes the stored voiceprint and is idempotent.
        try store.clear()
        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertNoThrow(try store.clear())
    }

    /// What is learned by the way is never written over a voice that cannot be
    /// read. Teaching replaces it.
    func testAVoiceThatCannotBeReadIsNotNoVoice() throws {
        let dir = URL.temporaryDirectory.appending(path: "voicelock-damaged-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        let store = VoiceLockProfileStore(fileURL: fileURL)
        XCTAssertFalse(store.isUnreadable, "there is none")
        let heard = VoiceLockProfile(
            embedding: unitVector(dominant: 1), enrolledSeconds: 4, sampleCount: 1,
            enrolledDeviceUID: "BuiltInMic", updatedAt: Date(timeIntervalSince1970: 1_700_001_000)
        )
        for damaged in ["", "{\"version\": 2, \"profiles\": {\"mic\": {\"embed"] {
            try Data(damaged.utf8).write(to: fileURL)
            XCTAssertTrue(store.isUnreadable)
            XCTAssertThrowsError(try store.save(heard))
            XCTAssertEqual(try Data(contentsOf: fileURL), Data(damaged.utf8))
        }
        try store.replaceAll(with: heard)
        XCTAssertFalse(store.isUnreadable)
        XCTAssertEqual(store.load(), heard)
    }

    func testProfileStoreKeepsOneProfilePerMicrophone() throws {
        let dir = URL.temporaryDirectory.appending(path: "voicelock-per-mic-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        let store = VoiceLockProfileStore(fileURL: fileURL)

        let dateA = Date(timeIntervalSince1970: 1_700_001_000)
        let dateB = Date(timeIntervalSince1970: 1_700_002_000)
        let profileA = VoiceLockProfile(
            embedding: unitVector(dominant: 1),
            enrolledSeconds: 13.0,
            sampleCount: 3,
            enrolledDeviceUID: "BuiltInMic",
            updatedAt: dateA
        )
        let profileB = VoiceLockProfile(
            embedding: unitVector(dominant: 2),
            enrolledSeconds: 4.5,
            sampleCount: 1,
            enrolledDeviceUID: "AirPodsPro",
            updatedAt: dateB
        )

        try store.save(profileA)
        try store.save(profileB)

        XCTAssertEqual(store.load(forDeviceUID: "BuiltInMic"), profileA)
        XCTAssertEqual(store.load(forDeviceUID: "AirPodsPro"), profileB)
        XCTAssertEqual(store.loadAll().count, 2)
        XCTAssertEqual(store.load(), profileB)

        try store.clear(deviceUID: "AirPodsPro")
        XCTAssertEqual(store.load(forDeviceUID: "BuiltInMic"), profileA)
        XCTAssertNil(store.load(forDeviceUID: "AirPodsPro"))
    }

    // MARK: - DictationController Hook Integration

    @MainActor
    func testControllerKeepsOnlyTheSoundOfOtherSpeakers() async {
        let capture = FakeCapture()
        let rawAudio = voicedSpeechSignal(durationSeconds: 2.0, amplitude: 0.25)
        await capture.setBufferedSamples(rawAudio)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()
        let receivedByASR = MeasurementBox<[Float]>()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Can I get a latte?", audioDuration: 2.0, processingDuration: 0.05) },
            transcribeSamples: { samples in
                receivedByASR.set(samples)
                return ASRResult(text: "Can I get a latte?", audioDuration: 2.0, processingDuration: 0.05)
            },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )

        var archivedTexts: [String] = []
        var leftOut: [Bool] = []
        var notices: [DictationNotice] = []
        controller.onTakeFinished = { text, _, _, left, _ in
            archivedTexts.append(text)
            leftOut.append(left)
            return true
        }
        controller.onNotice = { notices.append($0) }
        controller.evaluateVoiceLock = { sampleProvider in
            let audio = await sampleProvider()
            XCTAssertEqual(audio, rawAudio)
            return .suppressStranger(score: 0.08)
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening {
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }

        // Raw PCM went untouched to the recognizer first.
        XCTAssertEqual(receivedByASR.get(), rawAudio)
        // Stranger words were NOT inserted into the user's app.
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        // History keeps the sound and none of the words.
        XCTAssertEqual(archivedTexts, [""])
        XCTAssertEqual(leftOut, [true])
        // Said without a sound: often it was somebody else beside the Mac.
        XCTAssertEqual(notices.map(\.topic), [.notYou])
        let soundCount = await sounds.attentionPlays
        XCTAssertEqual(soundCount, 0)
    }

    @MainActor
    func testControllerKeepsMatchedTakeAndInsertsNormally() async {
        let capture = FakeCapture()
        let rawAudio = voicedSpeechSignal(durationSeconds: 2.0, amplitude: 0.25)
        await capture.setBufferedSamples(rawAudio)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship the release.", audioDuration: 2.0, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship the release.", audioDuration: 2.0, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.evaluateVoiceLock = { _ in .keep(.speakerMatched) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening {
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship the release."])
    }

    @MainActor
    func testASpeakerCutCannotTurnAQuestionOrNegationIntoReturn() async {
        // The filtered text still belongs in the field. No rejected words
        // should go to the pipeline, back to the person, History or a second reader.
        let cases: [(text: String, keep: [Int]?, conditioned: Bool, presses: Int)] = [
            ("Elsewhere. Yes? Send it.", [1, 2, 3], false, 0),
            ("Yes? Send it now?", [0, 1, 2], false, 0),
            ("Всё готово? Отправить сейчас?", [0, 1, 2], false, 0),
            ("Order ready. Don't send it.", [0, 1, 3, 4], false, 0),
            ("Заказ готов. Не отправь.", [0, 1, 3], false, 0),
            ("Заказ готов. Не нужно нажимать Enter.", [0, 1, 5], false, 0),
            ("Elsewhere. Draft. New line.", [1, 2, 3], false, 0),
            ("Yes? Send it?", nil, false, 0),
            ("Всё готово? Отправить?", nil, false, 0),
            ("Yes? Send it.", nil, false, 1),
            ("Всё готово? Отправить.", nil, false, 1),
            ("Yes? Send it.", nil, true, 1),
        ]
        let pipeline = TextPipeline(allowPressReturnCommand: true)
        for (text, keep, conditioned, presses) in cases {
            let words = text.split(separator: " ").enumerated().map { index, token in
                let start = 0.16 + 0.48 * Double(index)
                return ASRResult.Word(text: String(token), start: start, end: start + 0.32)
            }
            let result = ASRResult(
                text: text, words: words, audioDuration: 4.5, processingDuration: 0.05,
                usedSpeakerConditioning: conditioned
            )
            let capture = FakeCapture()
            await capture.setBufferedSamples(voicedSpeechSignal(durationSeconds: 4.5, amplitude: 0.25))
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in result }, transcribeSamples: { _ in result },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
                recoveryForegroundGrace: .seconds(20),
                scoreSpan: { _, _, _ in nil }
            )
            controller.filterVoiceLockWords = { received, _ in
                XCTAssertFalse(conditioned)
                XCTAssertEqual(received, words)
                if let keep { return .keepSubset(keptIndices: keep) }
                return .passThrough(.speakerMatched)
            }
            var archived: [String] = []
            controller.onTakeFinished = { text, _, _, _, _ in
                archived.append(text)
                return true
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening {
                try? await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(controller.state, .listening, text)
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle {
                try? await Task.sleep(for: .milliseconds(5))
            }

            let inserted = await inserter.insertedTexts
            let returns = await inserter.returnPresses
            let filtered = keep?.map { words[$0].text }.joined(separator: " ") ?? text
            let expected = presses == 0 ? pipeline.withoutReturn.run(filtered) : pipeline.run(filtered)
            XCTAssertEqual(returns, presses, text)
            XCTAssertEqual(inserted, [expected.output.text], text)
            XCTAssertEqual(archived, [expected.output.text], text)
        }
    }

    @MainActor
    func testControllerWordFilterKeepsOwnerWordsAndDropsBystanderWords() async {
        let capture = FakeCapture()
        let rawAudio = voicedSpeechSignal(durationSeconds: 4.5, amplitude: 0.25)
        await capture.setBufferedSamples(rawAudio)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()

        let words: [ASRResult.Word] = [
            ASRResult.Word(text: "Ship", start: 0.16, end: 0.64),
            ASRResult.Word(text: "it", start: 0.64, end: 1.12),
            ASRResult.Word(text: "oat", start: 1.68, end: 2.16),
            ASRResult.Word(text: "latte", start: 2.16, end: 2.64),
            ASRResult.Word(text: "today.", start: 3.20, end: 3.84),
        ]
        let mixedResult = ASRResult(
            text: "Ship it oat latte today.",
            words: words,
            audioDuration: 4.5,
            processingDuration: 0.05
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in mixedResult },
            transcribeSamples: { _ in mixedResult },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { receivedWords, _ in
            XCTAssertEqual(receivedWords.count, 5)
            return .keepSubset(keptIndices: [0, 1, 4])
        }
        var finished: [(text: String, leftOut: Bool)] = []
        controller.onTakeFinished = { text, _, _, leftOut, _ in
            finished.append((text, leftOut))
            return true
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening {
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship it today."])
        // The recording still holds the bystander, and History is told so.
        XCTAssertEqual(finished.map(\.text), ["Ship it today."])
        XCTAssertEqual(finished.map(\.leftOut), [true])
    }

    @MainActor
    func testInEncoderSpeakerConditioningBypassesPostHocVoiceLockDeletion() async {
        let capture = FakeCapture()
        let rawAudio = voicedSpeechSignal(durationSeconds: 2.0, amplitude: 0.25)
        await capture.setBufferedSamples(rawAudio)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()
        let words: [ASRResult.Word] = [
            ASRResult.Word(text: "Ship", start: 0.16, end: 0.64),
            ASRResult.Word(text: "it", start: 0.64, end: 1.12),
            ASRResult.Word(text: "today.", start: 1.20, end: 1.84),
        ]
        let conditionedResult = ASRResult(
            text: "Ship it today.",
            words: words,
            audioDuration: 2.0,
            processingDuration: 0.05,
            usedSpeakerConditioning: true
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in conditionedResult },
            transcribeSamples: { _ in conditionedResult },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )
        let postHocCalled = MeasurementBox<Bool>()
        controller.filterVoiceLockWords = { _, _ in
            postHocCalled.set(true)
            return .suppressAll(score: 0.0)
        }

        var leftOut: [Bool] = []
        controller.onTakeFinished = { _, _, _, left, _ in
            leftOut.append(left)
            return true
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening {
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNil(postHocCalled.get(), "post-hoc Voice Lock must be skipped when in-encoder conditioning ran")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship it today."])
        XCTAssertEqual(leftOut, [true], "heard through one voice, the take may miss words nobody counted")
    }

    // MARK: - A stranger alone

    /// Steps of 80 ms with this likeness, every fourth one a pause this much softer.
    private func features(_ likeness: [Float], pauseDB: Float) -> [Float] {
        likeness.enumerated().flatMap { step, near in
            [near, near, step % 4 == 3 ? -pauseDB / 20 : 0, 1]
        }
    }

    private func tones(_ hertz: [Double]) -> [Float] {
        (0..<32_000).map { n in
            Float(hertz.reduce(0) { $0 + 0.1 * sin(2 * Double.pi * $1 * Double(n) / 16_000) })
        }
    }

    func testStrangerCheckLeavesWhispersToTheWhisperRuleEvenWithAWhisperedMark() {
        let gate = VoiceLockGate()
        let profile = VoiceLockProfile(
            embedding: unitVector(dominant: 0), enrolledSeconds: 12, sampleCount: 4, enrolledDeviceUID: "mic",
            prototypes: [.init(slot: .whispered, embedding: unitVector(dominant: 1),
                               voicedSeconds: 12, rmsDBFS: -40, immutable: true)]
        )
        let rows = features(Array(repeating: 0.2, count: 40), pauseDB: 30)
        let speech = tones([150, 500, 1200, 6000])
        let whisper = whisperLikeNoiseSignal(durationSeconds: 2)
        XCTAssertTrue(VoiceLockGate.isStrangerAlone(fddt: rows, samples: whisper))
        XCTAssertFalse(gate.shouldHoldStranger(fddt: rows, samples: whisper, profile: profile))
        // Nor a whisper over the hum of the room, which sounds voiced at first.
        let hummed = zip(BlankWhisperTests.sound(breath: 0.025, voice: 0), tones([120])).map { $0 + 0.09 * $1 }
        XCTAssertTrue(VoiceLockGate.isStrangerAlone(fddt: rows, samples: hummed))
        XCTAssertFalse(gate.isWhisperAudio(stats: VoiceLockGate.analyzeAudio(samples: hummed)))
        XCTAssertFalse(gate.shouldHoldStranger(fddt: rows, samples: hummed, profile: profile))
        XCTAssertTrue(gate.shouldHoldStranger(fddt: rows, samples: speech, profile: profile))
        XCTAssertFalse(gate.shouldHoldStranger(fddt: rows, samples: Array(speech.prefix(1600)), profile: profile))
    }

    func testAStrangerAloneIsClearSoundInWhichNothingResemblesTheOwner() {
        let wide = tones([500, 1200, 6000])
        let stranger = [Float](repeating: 0.2, count: 40)
        XCTAssertTrue(VoiceLockGate.isStrangerAlone(fddt: features(stranger, pauseDB: 30), samples: wide))

        // One short reply of the owner is enough to keep the take.
        var answered = stranger
        answered.replaceSubrange(20..<23, with: [0.6, 0.6, 0.6])
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: features(answered, pauseDB: 30), samples: wide))
        // Also when only the short window sees it.
        var oneWord = features(stranger, pauseDB: 30)
        for step in 20..<23 { oneWord[4 * step] = 0.6 }
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: oneWord, samples: wide))
        // Just over the limit it stays.
        let limit = [Float](repeating: VoiceLockGate.strangerAloneLikeness + 0.01, count: 40)
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: features(limit, pauseDB: 30), samples: wide))
    }

    func testATakeInACrowdOrOnACallIsNeverTakenForAStranger() {
        let low = [Float](repeating: 0.2, count: 40)
        let wide = tones([500, 1200, 6000])
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: features(low, pauseDB: 15), samples: wide), "a crowd")
        let call = tones([500, 1200])
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: features(low, pauseDB: 30), samples: call), "a call")
    }

    func testFeaturesThatCannotBeReadHoldNothingBack() {
        let wide = tones([500, 6000])
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: [], samples: wide))
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: [0.1, 0.1, -1], samples: wide))
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: [0.1, .nan, -1, 1], samples: wide))
        let low = features([Float](repeating: 0.2, count: 40), pauseDB: 30)
        XCTAssertFalse(VoiceLockGate.isStrangerAlone(fddt: low, samples: []))
    }

    // MARK: - Viterbi Conformance Fixtures

    private struct ConformanceStats: Decodable {
        let rmsDBFS: Double
        let voicingRatio: Double
        let spectralFlatness: Double
        let voicedSeconds: Double
    }

    private struct ConformanceCase: Decodable {
        let name: String
        let enabled: Bool
        let profileReady: Bool
        let enrolledSeconds: Double
        let enrolledDeviceUID: String?
        let activeDeviceUID: String?
        let stats: ConformanceStats
        let words: [[Double]]
        let wholeSimilarity: Float?
        let stepSimilarities: [Float]?
        let expectedKind: String
        let expectedReason: String?
        let expectedKept: [Int]?
    }

    func testViterbiWordFilterMatchesSharedConformanceFixtures() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DictationCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DictationCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appending(path: "core/conformance/fixtures/voice-lock.jsonl")
        let raw = try String(contentsOf: fixtureURL, encoding: .utf8)
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertGreaterThanOrEqual(lines.count, 19)

        let gate = VoiceLockGate()
        let config = VoiceLockWordFilterConfig()
        let decoder = JSONDecoder()

        for line in lines {
            let tc = try decoder.decode(ConformanceCase.self, from: Data(line.utf8))
            let stats = VoiceLockAudioStats(
                rmsDBFS: tc.stats.rmsDBFS,
                voicingRatio: tc.stats.voicingRatio,
                spectralFlatness: tc.stats.spectralFlatness,
                voicedSeconds: tc.stats.voicedSeconds
            )
            let profile: VoiceLockProfile? = tc.profileReady
                ? VoiceLockProfile(
                    embedding: unitVector(dominant: 0),
                    enrolledSeconds: tc.enrolledSeconds,
                    sampleCount: 3,
                    enrolledDeviceUID: tc.enrolledDeviceUID,
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
                : nil
            let words = tc.words.map { VoiceLockTimedWord(startSeconds: $0[0], endSeconds: $0[1]) }

            let got = gate.viterbiFilterWords(
                enabled: tc.enabled,
                stats: stats,
                activeDeviceUID: tc.activeDeviceUID,
                profile: profile,
                words: words,
                wholeSimilarity: tc.wholeSimilarity,
                stepSimilarities: tc.stepSimilarities,
                config: config
            )

            switch tc.expectedKind {
            case "passThrough":
                let want = try XCTUnwrap(tc.expectedReason.flatMap(VoiceLockKeepReason.init(rawValue:)))
                XCTAssertEqual(got, .passThrough(want), "case \(tc.name) failed")
            case "suppressAll":
                if case .suppressAll = got { } else {
                    XCTFail("case \(tc.name) expected suppressAll, got \(got)")
                }
            case "keepSubset":
                let want = try XCTUnwrap(tc.expectedKept)
                XCTAssertEqual(got, .keepSubset(keptIndices: want), "case \(tc.name) failed")
            default:
                XCTFail("unknown expectedKind \(tc.expectedKind) in \(tc.name)")
            }
        }
    }

    func testEnrollCheckedDiagnosesQuietNoisyShortAndAnotherVoice() {
        let gate = VoiceLockGate()
        let owner = unitVector(dominant: 0)
        let stranger = unitVector(dominant: 1)
        let clean = VoiceLockAudioStats(rmsDBFS: -22, voicingRatio: 12, spectralFlatness: 0.06, voicedSeconds: 4.0)
        let short = VoiceLockAudioStats(rmsDBFS: -22, voicingRatio: 12, spectralFlatness: 0.06, voicedSeconds: 1.0)
        let quiet = VoiceLockAudioStats(rmsDBFS: -52, voicingRatio: 12, spectralFlatness: 0.06, voicedSeconds: 4.0)
        let noisy = VoiceLockAudioStats(rmsDBFS: -22, voicingRatio: 12, spectralFlatness: 0.35, voicedSeconds: 4.0)

        XCTAssertEqual(gate.diagnoseEnrollmentCandidate(stats: short), .tooShort)
        XCTAssertEqual(gate.diagnoseEnrollmentCandidate(stats: quiet), .tooQuiet)
        XCTAssertEqual(gate.diagnoseEnrollmentCandidate(stats: noisy), .tooNoisy)
        XCTAssertNil(gate.diagnoseEnrollmentCandidate(stats: clean))

        let first = try? gate.enrollChecked(profile: nil, embedding: owner, stats: clean, activeDeviceUID: "MicA").get()
        XCTAssertNotNil(first)
        XCTAssertEqual(
            gate.enrollChecked(profile: first, embedding: stranger, stats: clean, activeDeviceUID: "MicA"),
            .failure(.anotherVoice)
        )
    }

    private struct PolicyConformanceCase: Decodable {
        let name: String
        let hasSpeakerCond: Bool
        let voiceLockEnabled: Bool
        let useNativeCond: Bool
        let usePostFilter: Bool
    }

    func testVoiceLockPolicyMatchesSharedConformanceFixtures() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DictationCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DictationCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appending(path: "core/conformance/fixtures/voice-lock-policy.jsonl")
        let raw = try String(contentsOf: fixtureURL, encoding: .utf8)
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(lines.count, 4)

        let decoder = JSONDecoder()
        for line in lines {
            let tc = try decoder.decode(PolicyConformanceCase.self, from: Data(line.utf8))
            let got = VoiceLockFilterMode(
                hasSpeakerConditioning: tc.hasSpeakerCond,
                voiceLockEnabled: tc.voiceLockEnabled
            )
            XCTAssertEqual(got.useNativeConditioning, tc.useNativeCond, "policy case \(tc.name)")
            XCTAssertEqual(got.usePostFilter, tc.usePostFilter, "policy case \(tc.name)")
        }
    }

    // MARK: - K=4 Multi-Prototype v2 Schema & 5-Rule Split-Half Anti-Poisoning Gate

    private struct ExistingSlotFixture: Decodable {
        let slot: VoiceLockPrototypeSlot
        let cosAnchor: Float
        let axis: Int
    }

    private struct PrototypeConformanceCase: Decodable {
        let name: String
        let profileReady: Bool
        let enrolledSeconds: Double
        let enrolledDeviceUID: String?
        let activeDeviceUID: String?
        let legacyV1: Bool
        let existingSlots: [ExistingSlotFixture]
        let trigger: VoiceLockAdaptationTrigger
        let stats: ConformanceStats
        let snrDB: Double?
        let candCosAnchor: Float
        let candAxis: Int
        let splitHalfCos: Float
        let stepSelfSimilarities: [Float]
        let expectedOutcome: String
        let expectedSlot: VoiceLockPrototypeSlot?
        let expectedReplaced: Bool?
        let expectedProtoCount: Int?
        let expectedRejection: VoiceLockAdaptationRejection?
    }

    private func vecAtCosine(_ cosToE0: Float, axis: Int) -> [Float] {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        let c = min(1.0, max(-1.0, cosToE0))
        v[0] = c
        v[axis] = sqrt(max(0.0, 1.0 - c * c))
        return v
    }

    func testVoiceLockPrototypesMatchSharedConformanceFixtures() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DictationCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DictationCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appending(path: "core/conformance/fixtures/voice-lock-prototypes.jsonl")
        let raw = try String(contentsOf: fixtureURL, encoding: .utf8)
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertGreaterThanOrEqual(lines.count, 16)

        let gate = VoiceLockGate()
        let anchor = vecAtCosine(1.0, axis: 1)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let decoder = JSONDecoder()

        for line in lines {
            let tc = try decoder.decode(PrototypeConformanceCase.self, from: Data(line.utf8))
            var protos: [VoiceLockPrototype] = []
            if !tc.legacyV1 {
                protos.append(VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: anchor,
                    voicedSeconds: tc.enrolledSeconds,
                    rmsDBFS: -22.0,
                    snrDB: nil,
                    immutable: true,
                    updatedAt: baseDate
                ))
                for slot in tc.existingSlots {
                    protos.append(VoiceLockPrototype(
                        slot: slot.slot,
                        embedding: vecAtCosine(slot.cosAnchor, axis: slot.axis),
                        voicedSeconds: 2.5,
                        rmsDBFS: -34.0,
                        snrDB: 15.0,
                        immutable: false,
                        updatedAt: baseDate.addingTimeInterval(60)
                    ))
                }
            }

            let profile: VoiceLockProfile? = tc.profileReady
                ? VoiceLockProfile(
                    embedding: anchor,
                    enrolledSeconds: tc.enrolledSeconds,
                    sampleCount: 3,
                    enrolledDeviceUID: tc.enrolledDeviceUID,
                    updatedAt: baseDate,
                    prototypes: protos
                )
                : nil

            let candidate = VoiceLockAdaptationCandidate(
                embedding: vecAtCosine(tc.candCosAnchor, axis: tc.candAxis),
                firstHalfEmbedding: vecAtCosine(1.0, axis: 4),
                secondHalfEmbedding: vecAtCosine(tc.splitHalfCos, axis: 4),
                stepSelfSimilarities: tc.stepSelfSimilarities,
                stats: VoiceLockAudioStats(
                    rmsDBFS: tc.stats.rmsDBFS,
                    voicingRatio: tc.stats.voicingRatio,
                    spectralFlatness: tc.stats.spectralFlatness,
                    voicedSeconds: tc.stats.voicedSeconds
                ),
                snrDB: tc.snrDB,
                trigger: tc.trigger
            )

            let got = gate.admitPrototype(
                profile: profile,
                candidate: candidate,
                activeDeviceUID: tc.activeDeviceUID,
                now: baseDate.addingTimeInterval(120)
            )

            switch tc.expectedOutcome {
            case "admit":
                guard case .success(let outcome) = got else {
                    XCTFail("case \(tc.name) expected admit, got \(got)")
                    continue
                }
                XCTAssertEqual(outcome.slot, tc.expectedSlot, "case \(tc.name) slot mismatch")
                XCTAssertEqual(outcome.replacedExisting, tc.expectedReplaced, "case \(tc.name) replaced mismatch")
                XCTAssertEqual(outcome.profile.prototypes.count, tc.expectedProtoCount, "case \(tc.name) proto count")
                XCTAssertEqual(outcome.profile.prototypes[0].slot, .anchorClean, "case \(tc.name) Slot 0 anchor")
                XCTAssertTrue(outcome.profile.prototypes[0].immutable, "case \(tc.name) Slot 0 immutable")
                XCTAssertEqual(outcome.profile.prototypes[0].embedding, anchor, "case \(tc.name) Slot 0 drifted")
            case "reject":
                guard case .failure(let rejection) = got else {
                    XCTFail("case \(tc.name) expected reject, got \(got)")
                    continue
                }
                XCTAssertEqual(rejection, tc.expectedRejection, "case \(tc.name) rejection mismatch")
            default:
                XCTFail("unknown expectedOutcome \(tc.expectedOutcome) in \(tc.name)")
            }
        }
    }

    func testVersion1ProfileJSONUpgradesCleanlyAndAccumulatesK4Prototypes() throws {
        let anchor = vecAtCosine(1.0, axis: 1)
        let v1Object: [String: Any] = [
            "embedding": anchor,
            "enrolledSeconds": 14.0,
            "sampleCount": 3,
            "enrolledDeviceUID": "BuiltInMic",
            "updatedAt": "2026-12-10T00:00:00Z",
        ]
        let v1Data = try JSONSerialization.data(withJSONObject: v1Object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VoiceLockProfile.self, from: v1Data)
        XCTAssertTrue(decoded.prototypes.isEmpty)
        XCTAssertEqual(decoded.effectivePrototypes.count, 1)
        XCTAssertEqual(decoded.effectivePrototypes[0].slot, .anchorClean)
        XCTAssertTrue(decoded.effectivePrototypes[0].immutable)
        XCTAssertEqual(decoded.prototypeEmbeddings, [anchor])

        // Admit quietClose, noisyRoom, and altStyle -> K=4, Slot 0 untouched, centroid unit-norm.
        let gate = VoiceLockGate()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var current = decoded
        let steps: [(rms: Double, snr: Double?, axis: Int, slot: VoiceLockPrototypeSlot)] = [
            (-35.0, 15.0, 1, .quietClose),
            (-24.0, 7.0, 2, .noisyRoom),
            (-20.0, 20.0, 3, .altStyle),
        ]
        for (idx, step) in steps.enumerated() {
            let cand = VoiceLockAdaptationCandidate(
                embedding: vecAtCosine(0.68, axis: step.axis),
                firstHalfEmbedding: vecAtCosine(1.0, axis: 4),
                secondHalfEmbedding: vecAtCosine(0.86, axis: 4),
                stepSelfSimilarities: [Float](repeating: 0.78, count: 10),
                stats: VoiceLockAudioStats(rmsDBFS: step.rms, voicingRatio: 8.5, spectralFlatness: 0.09, voicedSeconds: 2.6),
                snrDB: step.snr,
                trigger: .automatic
            )
            let outcome = try gate.admitPrototype(
                profile: current,
                candidate: cand,
                activeDeviceUID: "BuiltInMic",
                now: baseDate.addingTimeInterval(Double(idx + 1) * 60)
            ).get()
            XCTAssertEqual(outcome.slot, step.slot)
            XCTAssertFalse(outcome.replacedExisting)
            current = outcome.profile
        }

        XCTAssertEqual(current.prototypes.count, VoiceLockGate.maxPrototypes)
        XCTAssertEqual(current.prototypes[0].slot, .anchorClean)
        XCTAssertTrue(current.prototypes[0].immutable)
        XCTAssertEqual(current.prototypes[0].embedding, anchor)
        let norm = sqrt(current.embedding.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)

        // Round-trip through VoiceLockProfileStore (version 2 archive).
        let dir = FileManager.default.temporaryDirectory.appending(path: "vl-v2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VoiceLockProfileStore(fileURL: dir.appending(path: "voice-lock-profile.json"))
        try store.save(current)
        let loaded = try XCTUnwrap(store.load(forDeviceUID: "BuiltInMic"))
        XCTAssertEqual(loaded.prototypes.count, 4)
        XCTAssertEqual(loaded.prototypes.map(\.slot), [.anchorClean, .quietClose, .noisyRoom, .altStyle])
    }

    // MARK: The pieces of a lesson

    /// Two halves of a line with a breath between them: the first is not enough,
    /// and it counts together with the second.
    func testABreathBetweenTwoLinesThrowsNoVoiceAway() {
        let sound = voicedSpeechSignal(durationSeconds: 1)
            + [Float](repeating: 0, count: Int(2.2 * 16_000))
            + voicedSpeechSignal(durationSeconds: 4)
        func judge(_ piece: VoiceLockLessonPiece) -> VoiceLockEnrollmentRejection? {
            let heard = Array(sound.prefix(Int(piece.seconds * 16_000)))
            return VoiceLockGate().diagnoseEnrollmentCandidate(stats: VoiceLockGate.analyzeAudio(samples: heard))
        }

        var piece = VoiceLockLessonPiece()
        XCTAssertEqual(judge(piece), .tooShort)
        XCTAssertTrue(piece.isKeptWithTooLittleVoice())
        XCTAssertEqual(piece.seconds, 4.5)
        XCTAssertNil(judge(piece))
        piece.beginAnew()
        XCTAssertEqual(piece.seconds, VoiceLockLessonPiece.line)
    }

    /// Whoever breathes between the lines reads each of them once.
    func testFourLinesAreAWholeVoice() throws {
        let sound = voicedSpeechSignal(durationSeconds: 2.3) + [Float](repeating: 0, count: Int(1.2 * 16_000))
        let heard = VoiceLockGate.analyzeAudio(samples: sound)
        XCTAssertLessThan(heard.voicedSeconds, 2.6)
        var voice: VoiceLockProfile?
        for line in 1...4 {
            voice = try VoiceLockGate().enrollChecked(
                profile: voice, embedding: [Float](repeating: 1, count: VoiceLockGate.embeddingDimension),
                stats: heard.readAloud(seconds: VoiceLockLessonPiece.line), activeDeviceUID: nil
            ).get()
            XCTAssertEqual(voice?.isReady, line == 4)
        }
    }

    /// Whoever pauses for long inside every piece reads on, until half the
    /// lesson is voice.
    func testLongPausesAreNotAWholeVoice() throws {
        let sound = voicedSpeechSignal(durationSeconds: 1.5) + [Float](repeating: 0, count: 9 * 16_000)
        let heard = VoiceLockGate.analyzeAudio(samples: sound)
        XCTAssertGreaterThanOrEqual(heard.voicedSeconds, 1.5)
        XCTAssertLessThan(heard.voicedSeconds, 2)
        var voice: VoiceLockProfile?
        for piece in 1...4 {
            voice = try VoiceLockGate().enrollChecked(
                profile: voice, embedding: [Float](repeating: 1, count: VoiceLockGate.embeddingDimension),
                stats: heard.readAloud(seconds: 10.5), activeDeviceUID: nil
            ).get()
            XCTAssertEqual(voice?.isReady, piece == 4)
        }
    }

    /// A click now and then never becomes a voice, and is not kept for ever.
    func testWhoeverStoppedReadingBeginsAnew() {
        var piece = VoiceLockLessonPiece()
        var kept = 0
        while piece.isKeptWithTooLittleVoice() { kept += 1 }
        XCTAssertEqual(kept, 7)
        XCTAssertEqual(piece, VoiceLockLessonPiece())
    }
}
