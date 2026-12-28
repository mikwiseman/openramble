import CryptoKit
import DictationCore
import Foundation
@testable import LocalASR
import XCTest

final class OreTeamIntegrationTests: XCTestCase {
    func testAnEarlierReadCannotStandForDifferentWordsAtTheSameOffsets() {
        var original = [Float](repeating: 0, count: 8 * 16_000)
        for i in 16_000..<22_400 { original[i] = 0.8 }
        var final = original
        for i in 44_000..<56_000 {
            original[i] = 0.1
            final[i] = -0.2
        }
        let old = OreAudioFingerprint(samples: original)
        XCTAssertTrue(old.matches(original))
        XCTAssertFalse(old.matches(final))
        XCTAssertNotEqual(old, OreAudioFingerprint(samples: final))
    }

    func testSilenceFollowedByAGatedMicrophoneDoesNotReuseTheQuietFrames() {
        let silence = [Float](repeating: 0, count: 8 * 16_000)
        var talking = silence
        for i in 16_000..<24_000 { talking[i] = 0.5 }
        XCTAssertFalse(OreAudioFingerprint(samples: silence).matches(talking))
    }

    func testAudioFingerprintDetectsGainScalingAndMismatch() {
        var samples = [Float](repeating: 0, count: 16_000)
        for i in 4_000..<12_000 {
            samples[i] = 0.05 * sin(Float(i) * 0.04)
        }
        let fp = OreAudioFingerprint(samples: samples)
        XCTAssertTrue(fp.matches(samples))

        // Gain scaling (as QuietTake / QuietSpeech applies) must mismatch.
        let scaled = samples.map { $0 * 2.5 }
        XCTAssertFalse(fp.matches(scaled))

        // Different length must mismatch.
        XCTAssertFalse(fp.matches(Array(samples.dropLast())))

        // Empty buffer never matches.
        XCTAssertFalse(OreAudioFingerprint(samples: []).matches([]))
    }

    func testTeamBridgeInactiveWithoutOpenSecondEar() {
        OreTeamBridge.shared.clearSharedMel()
        XCTAssertFalse(OreTeamBridge.shared.hasActiveSecond())
    }

    /// End-to-end Swift integration test on real models when env vars are set:
    ///   OPENRAMBLE_TEST_TEAM_VOICE_DIR (directory containing Voice GGUF)
    ///   OPENRAMBLE_TEST_TEAM_SCRIBE    (path to Scribe GGUF)
    ///   OPENRAMBLE_TEST_TEAM_EAR       (path to Ear GGUF, optional)
    ///   OPENRAMBLE_TEST_TEAM_CLIP      (path to 16 kHz public English WAV)
    func testLiveTeamPipelineParityAndLifecycle() async throws {
        #if os(macOS)
        let env = ProcessInfo.processInfo.environment
        guard let voiceDir = env["OPENRAMBLE_TEST_TEAM_VOICE_DIR"],
              let scribePath = env["OPENRAMBLE_TEST_TEAM_SCRIBE"],
              let clipPath = env["OPENRAMBLE_TEST_TEAM_CLIP"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_TEAM_VOICE_DIR, _SCRIBE, and _CLIP")
        }

        let samples = try AudioFileReader().samples(from: URL(fileURLWithPath: clipPath))
        XCTAssertGreaterThan(samples.count, 16_000)

        let voiceURL = URL(fileURLWithPath: voiceDir, isDirectory: true)
        let scribeURL = URL(fileURLWithPath: scribePath)
        let scribeData = try Data(contentsOf: scribeURL, options: .mappedIfSafe)
        let scribeEntry = ModelManifest.File(
            path: scribeURL.lastPathComponent,
            byteCount: Int64(scribeData.count),
            sha256: SHA256.hash(data: scribeData).map { String(format: "%02x", $0) }.joined()
        )

        // 1. Voice-alone baseline (no second ear open -> hasActiveSecond == false).
        let transcriber = LocalTranscriber()
        try await transcriber.prepare(modelDirectory: voiceURL)
        await transcriber.setReportsCertainty(false)
        XCTAssertFalse(OreTeamBridge.shared.hasActiveSecond())
        let voiceBaseline = try await transcriber.transcribeTimed(samples: samples)
        let spanBaseline = transcriber.scoreSpanSynchronously(
            voiceBaseline.text, startMs: 0, endMs: Int64(samples.count * 1000 / 16_000)
        )
        XCTAssertFalse(voiceBaseline.text.isEmpty)
        XCTAssertNotNil(spanBaseline)

        // 2. Voice-alone with 50 ms live incremental audio chunks must be letter-for-letter identical.
        transcriber.resetLiveAudioImmediately()
        for off in stride(from: 0, to: samples.count, by: 800) {
            let end = min(off + 800, samples.count)
            transcriber.feedLiveAudioImmediately(Array(samples[off..<end]))
        }
        let voiceFed = try await transcriber.transcribeTimed(samples: samples)
        XCTAssertEqual(voiceFed.text, voiceBaseline.text)
        XCTAssertEqual(voiceFed.words.map(\.text), voiceBaseline.words.map(\.text))

        // 3. Standalone Scribe reference (no shared mel or pre-encode).
        let scribeEar = CohereSecondEar(file: scribeURL, published: [scribeEntry]) {
            OreScribeReader($0, requireMetal: true)
        }
        let prepared = await withCheckedContinuation { cont in
            scribeEar.prepare { cont.resume(returning: $0) }
        }
        XCTAssertTrue(prepared)
        let scribeRef = await scribeEar.read(samples, knowing: voiceBaseline.text)
        XCTAssertNotNil(scribeRef)
        XCTAssertFalse(try XCTUnwrap(scribeRef).isEmpty)

        // 4. Unified team pipeline: live chunks + Voice 5.1 (certainty=true) +
        //    automatic shared-mel overlapped GPU Scribe pre-encode + score_span.
        await transcriber.setReportsCertainty(true)
        transcriber.resetLiveAudioImmediately()
        for off in stride(from: 0, to: samples.count, by: 800) {
            let end = min(off + 800, samples.count)
            transcriber.feedLiveAudioImmediately(Array(samples[off..<end]))
        }
        let teamVoice = try await transcriber.transcribeTimed(samples: samples)
        XCTAssertEqual(teamVoice.text, voiceBaseline.text)
        XCTAssertEqual(teamVoice.words.map(\.text), voiceBaseline.words.map(\.text))
        XCTAssertTrue(teamVoice.words.allSatisfy { $0.confidence != nil })

        // Resetting live mel for a next take must not disturb score_span of this take.
        transcriber.resetLiveAudioImmediately()
        let teamSpan = transcriber.scoreSpanSynchronously(
            teamVoice.text, startMs: 0, endMs: Int64(samples.count * 1000 / 16_000)
        )
        XCTAssertEqual(try XCTUnwrap(teamSpan), try XCTUnwrap(spanBaseline), accuracy: 1e-4)

        let teamScribe = await scribeEar.read(samples, knowing: teamVoice.text)
        XCTAssertEqual(teamScribe, scribeRef)

        // 5. Gain-scaled clip fallback safety (simulating QuietTake on whispered speech):
        //    feed raw chunks, recognize scaled clip -> must still match batch scaled result.
        let scaled = samples.map { $0 * 2.0 }
        let scaledRef = try await transcriber.transcribeTimed(samples: scaled)
        transcriber.resetLiveAudioImmediately()
        for off in stride(from: 0, to: samples.count, by: 800) {
            let end = min(off + 800, samples.count)
            transcriber.feedLiveAudioImmediately(Array(samples[off..<end]))
        }
        let scaledFed = try await transcriber.transcribeTimed(samples: scaled)
        XCTAssertEqual(scaledFed.text, scaledRef.text)

        // 6. Trim & rest give memory back and deactivate the bridge.
        scribeEar.trimMemory()
        await transcriber.trimMemory()
        scribeEar.rest()
        // Wait for rest() to drain on scribeEar's queue by calling read on empty input.
        _ = await scribeEar.read([])
        XCTAssertFalse(OreTeamBridge.shared.hasActiveSecond())

        // 7. Optional OreSecondEar (Ear) overlapped parity on the same public English clip.
        if let earPath = env["OPENRAMBLE_TEST_TEAM_EAR"], !earPath.isEmpty {
            let earURL = URL(fileURLWithPath: earPath)
            let earData = try Data(contentsOf: earURL, options: .mappedIfSafe)
            let earEntry = ModelManifest.File(
                path: earURL.lastPathComponent,
                byteCount: Int64(earData.count),
                sha256: SHA256.hash(data: earData).map { String(format: "%02x", $0) }.joined()
            )
            let russianEar = OreSecondEar(file: earURL, published: [earEntry])
            let earReady = await withCheckedContinuation { cont in
                russianEar.prepare { cont.resume(returning: $0) }
            }
            XCTAssertTrue(earReady)
            let earRef = await russianEar.read(samples)
            XCTAssertNotNil(earRef)

            _ = try await transcriber.transcribeTimed(samples: samples)
            let earTeam = await russianEar.read(samples)
            XCTAssertEqual(earTeam, earRef)

            russianEar.trimMemory()
            russianEar.rest()
            _ = await russianEar.read([])
            XCTAssertFalse(OreTeamBridge.shared.hasActiveSecond())
        }

        await transcriber.unload()
        #endif
    }

    /// End-to-end Swift integration test for Job 2 (taught Russian Ear with Voice
    /// Lock overlapped with Voice 5.1 CPU decode) when env vars are set:
    ///   OPENRAMBLE_TEST_TEAM_VOICE_DIR (directory containing Voice GGUF)
    ///   OPENRAMBLE_TEST_TEAM_EAR       (path to Ear GGUF)
    ///   OPENRAMBLE_TEST_TEAM_LESSON    (path to lesson.orearlk)
    ///   OPENRAMBLE_TEST_TEAM_RU_CLIP   (path to 16 kHz Russian WAV)
    ///   OPENRAMBLE_TEST_TEAM_OWNER_F32 (path to 256-float owner embedding)
    ///   OPENRAMBLE_TEST_TEAM_FDDT_F32  (path to Tx4-float FDDT array)
    func testLiveLeadingEarTeamPipelineParityAndPreRun() async throws {
        #if os(macOS)
        let env = ProcessInfo.processInfo.environment
        guard let voiceDir = env["OPENRAMBLE_TEST_TEAM_VOICE_DIR"],
              let earPath = env["OPENRAMBLE_TEST_TEAM_EAR"],
              let lessonPath = env["OPENRAMBLE_TEST_TEAM_LESSON"],
              let clipPath = env["OPENRAMBLE_TEST_TEAM_RU_CLIP"],
              let ownerPath = env["OPENRAMBLE_TEST_TEAM_OWNER_F32"],
              let fddtPath = env["OPENRAMBLE_TEST_TEAM_FDDT_F32"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_TEAM_VOICE_DIR, _EAR, _LESSON, _RU_CLIP, _OWNER_F32, _FDDT_F32")
        }

        func loadFloats(_ path: String) throws -> [Float] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }

        let samples = try AudioFileReader().samples(from: URL(fileURLWithPath: clipPath))
        let owner = try loadFloats(ownerPath)
        let fddt = try loadFloats(fddtPath)
        XCTAssertEqual(owner.count, 256)
        XCTAssertGreaterThanOrEqual(fddt.count, 4)

        let tempRoot = env["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let dir = tempRoot
            .appending(path: "team-leading-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Copies on the same APFS volume are instant CoW clones and satisfy SecondEarFileStamp.
        let earURL = dir.appending(path: "second-ear-Q8_0.gguf")
        let lessonURL = dir.appending(path: OreLeadingEar.lesson)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: earPath), to: earURL)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: lessonPath), to: lessonURL)

        let earData = try Data(contentsOf: earURL, options: .mappedIfSafe)
        let earEntry = ModelManifest.File(
            path: earURL.lastPathComponent,
            byteCount: Int64(earData.count),
            sha256: SHA256.hash(data: earData).map { String(format: "%02x", $0) }.joined()
        )
        let ear = OreSecondEar(file: earURL, published: [earEntry])
        let leading = OreLeadingEar(ear)
        XCTAssertTrue(leading.isHere)
        let ready = await withCheckedContinuation { cont in
            ear.prepare { cont.resume(returning: $0) }
        }
        XCTAssertTrue(ready)
        leading.prepare()

        let voice = LeadingEarSource.Voice(mark: owner, lock: fddt)
        let cond = SpeakerConditioning(ownerEmbedding: owner, fddt: fddt)

        // 1. Standalone references (untaught & taught 1-piece & taught 2-piece).
        let untaughtRefRaw = await ear.read(samples)
        let untaughtRef = try XCTUnwrap(untaughtRefRaw)
        let standaloneStart = ContinuousClock.now
        let taughtRefRaw = await leading.read(samples, pieces: [0..<samples.count], voice: voice)
        let standaloneElapsed = standaloneStart.duration(to: .now)
        let taughtRef = try XCTUnwrap(taughtRefRaw)
        XCTAssertEqual(taughtRef.count, 1)
        XCTAssertFalse(taughtRef[0].isEmpty)
        let half = samples.count / 2
        let twoPieceRefRaw = await leading.read(samples, pieces: [0..<half, half..<samples.count], voice: voice)
        let twoPieceRef = try XCTUnwrap(twoPieceRefRaw)
        XCTAssertEqual(twoPieceRef.count, 2)

        // 2. Overlapped Voice 5.1 + taught OreLeadingEar in noise (!isQuiet):
        //    OreAdapter triggers taught pre-run right after Voice GPU encode.
        let transcriber = LocalTranscriber()
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: voiceDir, isDirectory: true))
        await transcriber.setReportsCertainty(true)

        XCTAssertFalse(LeadingEar.isQuiet(fddt), "CR clip should test noisy direct-taught path")
        transcriber.resetLiveAudioImmediately()
        for off in stride(from: 0, to: samples.count, by: 800) {
            transcriber.feedLiveAudioImmediately(Array(samples[off..<min(off + 800, samples.count)]))
        }
        let voiceOut = try await transcriber.transcribeTimed(samples: samples, speakerConditioning: cond)
        XCTAssertTrue(voiceOut.usedSpeakerConditioning)
        let preHitStart = ContinuousClock.now
        let ledWordsRaw = await leading.read(samples, pieces: [0..<samples.count], voice: voice)
        let preHitElapsed = preHitStart.duration(to: .now)
        let ledWords = try XCTUnwrap(ledWordsRaw)
        XCTAssertEqual(ledWords, taughtRef)
        // Overlapped taught pre-run finishes during or shortly after Voice 5.1 decode.
        XCTAssertLessThan(preHitElapsed, standaloneElapsed)

        // 3. Subsequent untaught OreSecondEar reading must remain bit-exact untaught (no Lock leak).
        let untaughtAfterRaw = await ear.read(samples)
        let untaughtAfter = try XCTUnwrap(untaughtAfterRaw)
        XCTAssertEqual(untaughtAfter, untaughtRef)

        // 4. Multi-piece (>1.5 s pause split) must NOT reuse 1-piece pre-run cache.
        _ = try await transcriber.transcribeTimed(samples: samples, speakerConditioning: cond)
        let twoPieceTeamRaw = await leading.read(samples, pieces: [0..<half, half..<samples.count], voice: voice)
        let twoPieceTeam = try XCTUnwrap(twoPieceTeamRaw)
        XCTAssertEqual(twoPieceTeam, twoPieceRef)

        // 5. Quiet-room Voice Lock (spread > 28 dB): untaught hits first, taught chains after.
        var quietFddt = fddt
        let rows = quietFddt.count / 4
        for r in 0..<rows {
            quietFddt[4 * r + 2] = (r < rows / 2) ? -3.0 : 0.0  // 60 dB spread -> isQuiet == true
        }
        let quietVoice = LeadingEarSource.Voice(mark: owner, lock: quietFddt)
        let quietCond = SpeakerConditioning(ownerEmbedding: owner, fddt: quietFddt)
        let quietTaughtRefRaw = await leading.read(samples, pieces: [0..<samples.count], voice: quietVoice)
        let quietTaughtRef = try XCTUnwrap(quietTaughtRefRaw)
        _ = try await transcriber.transcribeTimed(samples: samples, speakerConditioning: quietCond)
        let quietUntaughtRaw = await ear.read(samples)
        let quietUntaught = try XCTUnwrap(quietUntaughtRaw)
        XCTAssertEqual(quietUntaught, untaughtRef)
        let quietTaughtRaw = await leading.read(samples, pieces: [0..<samples.count], voice: quietVoice)
        let quietTaught = try XCTUnwrap(quietTaughtRaw)
        XCTAssertEqual(quietTaught, quietTaughtRef)

        // 6. Trim & rest cleanly release memory and deactivate bridge.
        ear.trimMemory()
        await transcriber.trimMemory()
        ear.rest()
        _ = await ear.read([])
        XCTAssertFalse(OreTeamBridge.shared.hasActiveSecond())
        await transcriber.unload()
        #endif
    }

    /// End-to-end Swift integration test for English Scribe Voice Lock pre-encode
    /// overlapped with Voice 5.1 CPU decode + listen_again when env vars are set:
    ///   OPENRAMBLE_TEST_TEAM_VOICE_DIR   (directory containing Voice GGUF)
    ///   OPENRAMBLE_TEST_TEAM_SCRIBE      (path to Scribe GGUF)
    ///   OPENRAMBLE_TEST_TEAM_SCRIBE_LOCK (path to Scribe .orearlk)
    ///   OPENRAMBLE_TEST_TEAM_CLIP        (path to 16 kHz public English WAV)
    func testLiveScribeLockPreEncodeParity() async throws {
        #if os(macOS)
        let env = ProcessInfo.processInfo.environment
        guard let voiceDir = env["OPENRAMBLE_TEST_TEAM_VOICE_DIR"],
              let scribePath = env["OPENRAMBLE_TEST_TEAM_SCRIBE"],
              let lockPath = env["OPENRAMBLE_TEST_TEAM_SCRIBE_LOCK"],
              let clipPath = env["OPENRAMBLE_TEST_TEAM_CLIP"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_TEAM_VOICE_DIR, _SCRIBE, _SCRIBE_LOCK, and _CLIP")
        }

        let samples = try AudioFileReader().samples(from: URL(fileURLWithPath: clipPath))
        let scribeURL = URL(fileURLWithPath: scribePath)
        let scribeData = try Data(contentsOf: scribeURL, options: .mappedIfSafe)
        let scribeEntry = ModelManifest.File(
            path: scribeURL.lastPathComponent,
            byteCount: Int64(scribeData.count),
            sha256: SHA256.hash(data: scribeData).map { String(format: "%02x", $0) }.joined()
        )

        let transcriber = LocalTranscriber()
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: voiceDir, isDirectory: true))
        await transcriber.setReportsCertainty(true)

        let scribeEar = CohereSecondEar(file: scribeURL, published: [scribeEntry]) {
            OreScribeReader($0, requireMetal: true)
        }
        let prepared = await withCheckedContinuation { cont in
            scribeEar.prepare { cont.resume(returning: $0) }
        }
        XCTAssertTrue(prepared)

        let untaughtRef = await scribeEar.read(samples, knowing: "")
        XCTAssertNotNil(untaughtRef)
        XCTAssertFalse(try XCTUnwrap(untaughtRef).isEmpty)

        // Attach .orearlk lock: OFF (nil conditioning) must remain identical to untaught.
        let loaded = await scribeEar.loadLock(from: URL(fileURLWithPath: lockPath))
        XCTAssertTrue(loaded)
        let offWithLock = await scribeEar.read(samples, knowing: "", speakerConditioning: nil)
        XCTAssertEqual(offWithLock, untaughtRef)

        // Deterministic conditioning (voiced=2 tests clamping); compare standalone vs team pre-encode.
        var owner = [Float](repeating: 0, count: 256)
        for i in 0..<256 { owner[i] = sin(Float(i + 1) * 0.11) }
        var fddt = [Float](repeating: 0, count: 60 * 4)
        for t in 0..<60 {
            fddt[t * 4 + 0] = 0.5
            fddt[t * 4 + 1] = 0.4
            fddt[t * 4 + 2] = 0.0
            fddt[t * 4 + 3] = (t % 2 == 0) ? 2.0 : 1.0
        }
        let cond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: owner, fddt: fddt))

        let voiceOut = try await transcriber.transcribeTimed(samples: samples, speakerConditioning: cond)
        let teamTaught = await scribeEar.read(samples, knowing: voiceOut.text, speakerConditioning: cond)
        // Standalone taught read (no pre-encode primed) must match overlapped team pre-encode
        // identically (random invented.q8_0 weights may hit max-length -> nil on both paths).
        let standaloneTaught = await scribeEar.read(samples, knowing: voiceOut.text, speakerConditioning: cond)
        XCTAssertEqual(teamTaught, standaloneTaught)
        XCTAssertNotEqual(teamTaught, untaughtRef)

        // Next untaught read (nil conditioning) must NOT leak taught state!
        let offAfter = await scribeEar.read(samples, knowing: voiceOut.text, speakerConditioning: nil)
        XCTAssertEqual(offAfter, untaughtRef)

        // Detach lock and clean up.
        let detached = await scribeEar.loadLock(from: nil)
        XCTAssertTrue(detached)
        scribeEar.trimMemory()
        await transcriber.trimMemory()
        scribeEar.rest()
        _ = await scribeEar.read([])
        await transcriber.unload()
        #endif
    }
}
