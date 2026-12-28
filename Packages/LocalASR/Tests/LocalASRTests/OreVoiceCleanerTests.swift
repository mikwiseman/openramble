import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class OreVoiceCleanerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "ore-cleaner-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testFileDiscoveryFindsNonEmptyEightBitFileOnly() throws {
        XCTAssertNil(OreVoiceCleaner.file(inModels: directory))

        let empty = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try Data().write(to: empty)
        XCTAssertNil(OreVoiceCleaner.file(inModels: directory), "empty file must not be accepted")

        try Data("placeholder".utf8).write(to: empty)
        XCTAssertEqual(OreVoiceCleaner.file(inModels: directory), empty)

        // Also supports VoiceCleaner/ subdirectory when root file is absent.
        try FileManager.default.removeItem(at: empty)
        let sub = directory.appending(path: "VoiceCleaner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let nested = sub.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try Data("placeholder".utf8).write(to: nested)
        XCTAssertEqual(OreVoiceCleaner.file(inModels: directory), nested)
    }

    func testTakeCancelIsIdempotentAndFinishReturnsNil() async throws {
        let missing = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        let cleaner = OreVoiceCleaner(file: missing)
        let fakeOwner = [Float](repeating: 0.1, count: OreVoiceCleaner.ownerDimension)
        let take = try XCTUnwrap(cleaner.beginTake(owner: fakeOwner))
        take.cancel()
        take.cancel()
        let out = await take.finish(tail: [Float](repeating: 0.1, count: 1600))
        XCTAssertNil(out)
    }

    func testMultiPrototypeVoiceScanValidationAndFailOpen() async throws {
        let engine = OreSpeakerEngine()
        let diarizer = CoreMLSpeakerDiarizer()
        let voiceprint = [Float](repeating: 1.0 / sqrt(256.0), count: OreSpeakerEngine.embeddingDimension)
        let samples = [Float](repeating: 0.1, count: 16_000 * 2)

        // Missing directory fails open cleanly for single and multi-prototype scan.
        let missingDir = directory.appending(path: "missing", directoryHint: .isDirectory)
        let scanMissing1 = await engine.voiceScan(samples: samples, againstPrototypes: [voiceprint], modelDirectory: missingDir)
        XCTAssertNil(scanMissing1)
        let scanMissing2 = await diarizer.cleanerLikeness(samples: samples, againstPrototypes: [voiceprint, voiceprint], modelDirectory: missingDir)
        XCTAssertNil(scanMissing2)

        // Empty prototypes and > maxPrototypes fail open cleanly.
        let scanEmpty = await engine.voiceScan(samples: samples, againstPrototypes: [], modelDirectory: directory)
        XCTAssertNil(scanEmpty)
        let tooMany = Array(repeating: voiceprint, count: OreSpeakerEngine.maxPrototypes + 1)
        let scanOverLimit = await engine.voiceScan(samples: samples, againstPrototypes: tooMany, modelDirectory: directory)
        XCTAssertNil(scanOverLimit)

        // Corrupt 7,243,904-byte weight.bin fails SHA-256 verification cleanly.
        let weightsURL = directory.appending(path: "weight.bin", directoryHint: .notDirectory)
        try Data(count: OreSpeakerEngine.expectedWeightBytes).write(to: weightsURL)
        let scanCorrupt = await engine.voiceScan(
            samples: samples,
            againstPrototypes: [voiceprint, voiceprint],
            modelDirectory: directory
        )
        XCTAssertNil(scanCorrupt)

        // Audio shorter than minimumSamples or longer than 120 s (ORE_SPEAKER_MAX_SAMPLES) fails open.
        let tooShort = [Float](repeating: 0.1, count: 1_000)
        let scanShort = await engine.voiceScan(
            samples: tooShort,
            againstPrototypes: [voiceprint, voiceprint],
            modelDirectory: directory
        )
        XCTAssertNil(scanShort)
    }

    func testBatchLoadOwnerSamplesSwallowsUnreadablePathWithoutThrowing() throws {
        // Missing owner path returns nil instead of throwing a path-bearing error.
        let missing = directory.appending(path: "private-owner-missing.wav", directoryHint: .notDirectory)
        XCTAssertNil(VoiceCleanerBatch.loadOwnerSamples(from: missing))

        // Corrupt file with private filename also returns nil without throwing.
        let corrupt = directory.appending(path: "private-owner-corrupt.wav", directoryHint: .notDirectory)
        try Data("not a wav".utf8).write(to: corrupt)
        XCTAssertNil(VoiceCleanerBatch.loadOwnerSamples(from: corrupt))
    }

    func testCheckCleanerOnlyReadsTheGivenLessonInsideTheCheckFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let check = root.appendingPathComponent("check")
        for dir in ["check/voices", "check/History", "elsewhere"] {
            let folder = root.appendingPathComponent(dir)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("sample.wav"))
        }
        try fm.createSymbolicLink(at: check.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("elsewhere"))
        try fm.createSymbolicLink(at: check.appendingPathComponent("alias"), withDestinationURL: check.appendingPathComponent("History"))
        XCTAssertNotNil(VoiceCleanerBatch.checkFile("voices/sample.wav", in: check))
        for path in ["../elsewhere/sample.wav", "/sample.wav", "link/sample.wav", "History/sample.wav",
                     "alias/sample.wav", "voices", "voices/missing.wav", ""] {
            XCTAssertNil(VoiceCleanerBatch.checkFile(path, in: check), path)
        }
    }

    func testBatchCollectAudioFilesExcludesOwnerFiltersExtensionsAndSorts() throws {
        let owner = directory.appending(path: "owner.wav", directoryHint: .notDirectory)
        let b = directory.appending(path: "b.wav", directoryHint: .notDirectory)
        let a = directory.appending(path: "a.m4a", directoryHint: .notDirectory)
        let note = directory.appending(path: "notes.txt", directoryHint: .notDirectory)
        for url in [owner, b, a, note] {
            try Data("x".utf8).write(to: url)
        }
        let collected = VoiceCleanerBatch.collectAudioFiles(from: [directory], excluding: owner)
        XCTAssertEqual(collected.map(\.lastPathComponent), ["a.m4a", "b.wav"])
    }

    func testBatchCountMatchesAppGateAndFormatsNumbersOnly() async {
        let files = [
            "unreadable.wav",
            "short.wav",
            "quiet.wav",
            "cleaned-ok.wav",
            "cleaned-drop4.wav",
            "cleaned-worse.wav",
        ].map { directory.appending(path: $0, directoryHint: .notDirectory) }

        let quietMarks: [Float] = (0..<15).flatMap { _ in [Float(0.70), 0.70, 0.0, 1.0] }
        let noisyMarks: [Float] = (0..<15).flatMap { i in
            let sim: Float = i < 4 ? 0.10 : 0.70
            return [sim, sim, 0.0, 1.0]
        }
        let cleanCalls = LockBox(0)

        let counts = await VoiceCleanerBatch.count(
            files: files,
            readSamples: { url in
                switch url.lastPathComponent {
                case "unreadable.wav": return nil
                case "short.wav": return [Float](repeating: 0.1, count: 200)
                case "quiet.wav": return [Float](repeating: 0.1, count: 16_000)
                case "cleaned-ok.wav": return [Float](repeating: 0.2, count: 16_000)
                case "cleaned-drop4.wav": return [Float](repeating: 0.3, count: 16_000)
                case "cleaned-worse.wav": return [Float](repeating: 0.4, count: 16_000)
                default: return nil
                }
            },
            buildMarks: { samples in
                abs((samples.first ?? 0) - 0.1) < 0.01 ? quietMarks : noisyMarks
            },
            scanLikeness: { samples in
                let v = samples.first ?? 0
                if abs(v - 0.99) < 0.01 { return 0.75 } // good cleaned
                if abs(v - 0.88) < 0.01 { return 0.70 } // drop4 cleaned
                if abs(v - 0.77) < 0.01 { return 0.20 } // worse cleaned
                return 0.50
            },
            clean: { samples in
                cleanCalls.withLock { $0 += 1 }
                let v = samples.first ?? 0
                if abs(v - 0.2) < 0.01 { return [Float](repeating: 0.99, count: 16_000) }
                if abs(v - 0.3) < 0.01 { return [Float](repeating: 0.88, count: 16_000) }
                return [Float](repeating: 0.77, count: 16_000)
            },
            transcribe: { samples, _ in
                let v = samples.first ?? 0
                if abs(v - 0.1) < 0.01 { return "secret quiet transcript" }
                if abs(v - 0.2) < 0.01 { return "hello stranger world" }
                if abs(v - 0.99) < 0.01 { return "hello world" }
                if abs(v - 0.3) < 0.01 { return "start one two three four five six seven end" }
                if abs(v - 0.88) < 0.01 { return "start five six seven end" }
                if abs(v - 0.4) < 0.01 { return "keep plain words" }
                return "worse words"
            }
        )

        XCTAssertEqual(cleanCalls.withLock { $0 }, 3, "quiet take must not invoke cleaner")
        XCTAssertEqual(
            counts,
            VoiceCleaningCounts(
                takes: 4,
                wouldClean: 3,
                cleanedCounted: 2,
                lostFourOrMoreWords: 1,
                skipped: 2
            )
        )
        let formatted = counts.formatted()
        XCTAssertFalse(formatted.contains("secret"))
        XCTAssertFalse(formatted.contains(".wav"))
    }

    func testMissingOrBrokenFileFailsGracefullyWithoutCrashing() async throws {
        let missing = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        let cleanerMissing = OreVoiceCleaner(file: missing)
        let voice = [Float](repeating: 0.1, count: OreVoiceCleaner.minimumOwnerSamples)
        let ownerMissing = await cleanerMissing.owner(from: voice)
        XCTAssertNil(ownerMissing)

        let fakeOwner = [Float](repeating: 0.1, count: OreVoiceCleaner.ownerDimension)
        let takeMissing = try XCTUnwrap(cleanerMissing.beginTake(owner: fakeOwner))
        takeMissing.hear([Float](repeating: 0.1, count: 1600))
        let outMissing = await takeMissing.finish()
        XCTAssertNil(outMissing)

        // Broken file on disk.
        try Data("not a cleaner model".utf8).write(to: missing)
        let cleanerBroken = OreVoiceCleaner(file: missing)
        let ownerBroken = await cleanerBroken.owner(from: voice)
        XCTAssertNil(ownerBroken)
        let takeBroken = try XCTUnwrap(cleanerBroken.beginTake(owner: fakeOwner))
        let outBroken = await takeBroken.finish(tail: [Float](repeating: 0.1, count: 1600))
        XCTAssertNil(outBroken)

        // Short owner sample and invalid owner dimensions refused immediately.
        let ownerShort = await cleanerBroken.owner(from: [Float](repeating: 0.1, count: 100))
        XCTAssertNil(ownerShort)
        XCTAssertNil(cleanerBroken.beginTake(owner: [Float](repeating: 0.1, count: 10)))
    }

    /// Escape, or the end of the 1.3 s, in the middle of a take that is cleaned
    /// only after the key: the Mac must not go on cleaning what nobody waits for.
    func testCancelStopsCleaningALongTail() async throws {
        let file = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try writeSilentWeights(to: file)
        let cleaner = OreVoiceCleaner(file: file)
        let owner = [Float](repeating: 0.1, count: OreVoiceCleaner.ownerDimension)
        let tail = (0..<16_000 * 12).map { 0.1 * sinf(Float($0) / 20) }
        // The first take also opens the file, so the second one is the measure.
        var whole = Duration.zero
        for sound in [Array(tail.prefix(16_000)), tail] {
            let take = try XCTUnwrap(cleaner.beginTake(owner: owner))
            let began = ContinuousClock.now
            let cleaned = await take.finish(tail: sound)
            whole = began.duration(to: .now)
            XCTAssertEqual(cleaned?.count, sound.count, "the made-up file must really clean")
        }

        let take = try XCTUnwrap(cleaner.beginTake(owner: owner))
        let work = Task { await take.finish(tail: tail) }
        try await Task.sleep(for: whole / 10)
        let cancelled = ContinuousClock.now
        work.cancel()
        let late = await work.value
        XCTAssertNil(late)
        XCTAssertLessThan(cancelled.duration(to: .now), whole / 2)
    }

    func testWhatIsCleanedWhileTheTakeGoesOnIsWhatTheEndGives() async throws {
        let file = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try writeSilentWeights(to: file)
        let cleaner = OreVoiceCleaner(file: file)
        let owner = [Float](repeating: 0.1, count: OreVoiceCleaner.ownerDimension)
        let sound = (0..<16_000 * 5).map { 0.1 * sinf(Float($0) / 20) }
        let take = try XCTUnwrap(cleaner.beginTake(owner: owner))
        let nothing = await take.cleanedSoFar()
        XCTAssertEqual(nothing, [])
        take.hear(Array(sound.prefix(16_000 * 4)))
        let early = await take.cleanedSoFar()
        XCTAssertGreaterThan(early.count, 16_000)
        let whole = await take.finish(tail: Array(sound.dropFirst(16_000 * 4)))
        XCTAssertEqual(whole.map { Array($0.prefix(early.count)) }, early)
        let after = await take.cleanedSoFar()
        XCTAssertEqual(after, [], "the take is over")
    }

    /// Cancelling inside a single whole-clip `ore_cleaner_finish` call stops
    /// between BSRNN layers via `ore_cleaner_set_abort`.
    func testCancelAbortsInsideWholeTakeFinish() async throws {
        let file = directory.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try writeSilentWeights(to: file)
        let cleaner = OreVoiceCleaner(file: file)
        let owner = [Float](repeating: 0.1, count: OreVoiceCleaner.ownerDimension)
        let sound = (0..<16_000 * 12).map { 0.1 * sinf(Float($0) / 20) }

        let warm = try XCTUnwrap(cleaner.beginTake(owner: owner, pieceSeconds: 0, afterSeconds: 0))
        _ = await warm.finish(tail: Array(sound.prefix(16_000)))

        let refTake = try XCTUnwrap(cleaner.beginTake(owner: owner, pieceSeconds: 0, afterSeconds: 0))
        let t0 = ContinuousClock.now
        let full = await refTake.finish(tail: sound)
        let fullDuration = t0.duration(to: .now)
        XCTAssertEqual(full?.count, sound.count)

        let abortTake = try XCTUnwrap(cleaner.beginTake(owner: owner, pieceSeconds: 0, afterSeconds: 0))
        let work = Task { await abortTake.finish(tail: sound) }
        try await Task.sleep(for: fullDuration / 8)
        let cancelledAt = ContinuousClock.now
        work.cancel()
        let result = await work.value
        XCTAssertNil(result)
        XCTAssertLessThan(cancelledAt.duration(to: .now), fullDuration / 2)
    }

    /// A file of the real cleaner's shape with every weight zero: nothing of a voice.
    private func writeSilentWeights(to file: URL) throws {
        let bands = [Int](repeating: 4, count: 20) + [Int](repeating: 14, count: 11) + [23]
        let (width, state, mask, owner) = (128, 256, 512, OreVoiceCleaner.ownerDimension)
        var floats = owner * width + width
        floats += 12 * (2 * width + 8 * state * (width + state + 1) + 2 * state * width + width)
        for bins in bands {
            floats += 4 * bins + 2 * bins * width + width
            floats += 2 * width + mask * (width + mask + 2) + 4 * bins * (mask + 1)
        }
        var header = Data("CLEANER1".utf8)
        for number in [floats] + bands { withUnsafeBytes(of: Int32(number).littleEndian) { header.append(contentsOf: $0) } }
        try header.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(header.count + 4 * floats))
    }

    func testLevelledRaisesQuietSpeechAndIsIdempotent() {
        let quiet = (0..<16_000).map { i -> Float in
            let env: Float = (i / 1_600) % 2 == 0 ? 1.0 : 0.0
            return env * 1e-4 * sinf(2 * .pi * 200 * Float(i) / 16_000)
        }
        let raised = LocalTranscriber.levelled(quiet)
        let quietPeak = quiet.map(abs).max() ?? 0
        let raisedPeak = raised.map(abs).max() ?? 0
        XCTAssertGreaterThan(raisedPeak, quietPeak * 5)
        XCTAssertEqual(LocalTranscriber.levelled(raised), raised)

        let normal = (0..<16_000).map { i in 0.15 * sinf(2 * .pi * 200 * Float(i) / 16_000) }
        XCTAssertEqual(LocalTranscriber.levelled(normal), normal)
    }
}

private final class LockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&value) }
    }
}
