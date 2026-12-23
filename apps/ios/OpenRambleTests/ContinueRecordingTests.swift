import AVFoundation
import DictationCore
import LocalASR
import XCTest
@testable import OpenRamble

final class TakeContinuationRulesTests: XCTestCase {
    func testJoiningAppendsNewParagraphWithoutTouchingOriginal() {
        XCTAssertEqual(
            TakeContinuation.joinText(existing: "First thought.", addition: "Second thought."),
            "First thought.\n\nSecond thought."
        )
        XCTAssertEqual(
            TakeContinuation.joinText(existing: "First thought.\n\n", addition: "  Second thought.  "),
            "First thought.\n\nSecond thought."
        )
        XCTAssertEqual(
            TakeContinuation.joinText(existing: "", addition: "Only new words."),
            "Only new words."
        )
        XCTAssertEqual(
            TakeContinuation.joinText(existing: "Kept words.", addition: "   \n "),
            "Kept words."
        )
    }

    func testMergingWordTimesShiftsNewSegmentByOffset() {
        let base = [
            TimedWord(text: "first", start: 0.1, end: 0.5),
            TimedWord(text: "part", start: 0.6, end: 1.0),
        ]
        let added = [
            TimedWord(text: "second", start: 0.2, end: 0.7),
            TimedWord(text: "part", start: 0.8, end: 1.2),
        ]

        let merged = TakeContinuation.mergeTimes(existing: base, existingText: "First part.", addition: added, offset: 2.5)
        XCTAssertEqual(merged.count, 4)
        XCTAssertEqual(merged[0], base[0])
        XCTAssertEqual(merged[1], base[1])
        XCTAssertEqual(merged[2].start, 2.7, accuracy: 0.0001)
        XCTAssertEqual(merged[2].end, 3.2, accuracy: 0.0001)
        XCTAssertEqual(merged[3].start, 3.3, accuracy: 0.0001)
        XCTAssertEqual(merged[3].end, 3.7, accuracy: 0.0001)
    }

    func testMergingTimesReturnsEmptyWhenEarlierWordsHadNoTimestamps() {
        let added = [TimedWord(text: "new", start: 0.1, end: 0.4)]
        XCTAssertEqual(
            TakeContinuation.mergeTimes(existing: [], existingText: "Earlier words without times.", addition: added, offset: 5.0),
            []
        )
        XCTAssertEqual(
            TakeContinuation.mergeTimes(existing: [], existingText: "", addition: added, offset: 0.5),
            [TimedWord(text: "new", start: 0.6, end: 0.9)]
        )
    }

    func testTailPreviewTrimsOnWordBoundary() {
        let short = "Short take."
        XCTAssertEqual(TakeContinuation.existingTailPreview(short, maxCharacters: 40), short)

        let long = "The quick brown fox jumps over the lazy dog near the quiet river."
        let preview = TakeContinuation.existingTailPreview(long, maxCharacters: 28)
        XCTAssertTrue(preview.hasPrefix("…"))
        XCTAssertTrue(preview.hasSuffix("river."))
        XCTAssertLessThanOrEqual(preview.count, 28)
    }
}

final class WaveFileMergerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appending(path: "merge-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAppendingTwoCanonicalWAVsPreservesSamplesAndBridgeSilence() throws {
        let baseURL = folder.appending(path: "base.wav")
        let partURL = folder.appending(path: "part.wav")
        let outURL = folder.appending(path: "merged.wav")

        let baseSamples = speech(seconds: 1.0).map(WaveFileWriter.stored)
        let partSamples = speech(seconds: 0.75).map { WaveFileWriter.stored($0 * 0.5) }

        let w1 = try WaveFileWriter(url: baseURL)
        try w1.append(baseSamples)
        w1.close()

        let w2 = try WaveFileWriter(url: partURL)
        try w2.append(partSamples)
        w2.close()

        let result = try WaveFileMerger.append(baseURL: baseURL, segmentURL: partURL, to: outURL, bridgeSeconds: 0.5)

        XCTAssertEqual(result.baseDuration, 1.0, accuracy: 0.001)
        XCTAssertEqual(result.bridgeDuration, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.totalDuration, 2.25, accuracy: 0.001)
        XCTAssertEqual(result.segmentOffset, 1.5, accuracy: 0.001)

        let read = try AudioFileReader().samples(from: outURL)
        XCTAssertEqual(read.count, 36_000)
        XCTAssertEqual(Array(read[0..<16_000]), baseSamples.map(WaveFileWriter.heard))
        XCTAssertTrue(read[16_000..<24_000].allSatisfy { $0 == 0 }, "half-second silence bridge sits between recordings")
        XCTAssertEqual(Array(read[24_000..<36_000]), partSamples.map(WaveFileWriter.heard))
    }

    /// A dictation continued a day later is packed by then. Its samples go
    /// into the joined sound as they were, not through a decoder's floats.
    func testAppendingOntoAPackedDictationKeepsEverySample() throws {
        let baseURL = folder.appending(path: "base.wav")
        let packedURL = folder.appending(path: "base.flac")
        let partURL = folder.appending(path: "part.wav")
        for (url, seconds) in [(baseURL, 1.0), (partURL, 0.75)] {
            let writer = try WaveFileWriter(url: url)
            try writer.append(speech(seconds: seconds).map(WaveFileWriter.stored))
            writer.close()
        }
        try SoundPacking.pack(baseURL, to: packedURL)

        let plain = folder.appending(path: "plain.wav"), merged = folder.appending(path: "merged.wav")
        let expected = try WaveFileMerger.append(baseURL: baseURL, segmentURL: partURL, to: plain)
        let result = try WaveFileMerger.append(baseURL: packedURL, segmentURL: partURL, to: merged)

        XCTAssertEqual(result.segmentOffset, expected.segmentOffset)
        XCTAssertEqual(try Data(contentsOf: merged), try Data(contentsOf: plain))
    }

    func testAppendingOntoAnImportedM4ADecodesAndMergesCleanly() throws {
        let m4aURL = folder.appending(path: "imported.m4a")
        let partURL = folder.appending(path: "part.wav")
        let outURL = folder.appending(path: "merged.wav")

        do {
            let aacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ]
            let pcmFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
            let frames: AVAudioFrameCount = 16_000
            let aacFile = try AVAudioFile(forWriting: m4aURL, settings: aacSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frames))
            buf.frameLength = frames
            for i in 0..<Int(frames) { buf.floatChannelData![0][i] = 0.25 * sin(Float(i) * 0.05) }
            try aacFile.write(from: buf)
        }

        let w = try WaveFileWriter(url: partURL)
        try w.append(speech(seconds: 1.0).map(WaveFileWriter.stored))
        w.close()

        let result = try WaveFileMerger.append(baseURL: m4aURL, segmentURL: partURL, to: outURL, bridgeSeconds: 0.5)

        XCTAssertEqual(result.baseDuration, 1.0, accuracy: 0.15)
        XCTAssertEqual(result.bridgeDuration, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.totalDuration, result.baseDuration + 1.5, accuracy: 0.05)
        XCTAssertNotNil(try WaveFileMerger.inspectCanonicalPCM16kMono(url: outURL))
    }

    func testAppendingWithNoBaseAudioWritesSegmentWithoutBridge() throws {
        let partURL = folder.appending(path: "part.wav")
        let outURL = folder.appending(path: "merged.wav")

        let w = try WaveFileWriter(url: partURL)
        try w.append(speech(seconds: 1.0).map(WaveFileWriter.stored))
        w.close()

        let result = try WaveFileMerger.append(baseURL: nil, segmentURL: partURL, to: outURL, bridgeSeconds: 0.5)
        XCTAssertEqual(result.baseDuration, 0)
        XCTAssertEqual(result.bridgeDuration, 0)
        XCTAssertEqual(result.totalDuration, 1.0, accuracy: 0.001)
    }
}

@MainActor
final class ContinueRecordingTests: XCTestCase {
    func testContinuationOwnsTheRecorderDuringStartupAndRecoversAfterDenial() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let original = Take(duration: 2, text: "Earlier", state: .written)
        rig.store.insert(original)
        let app = rig.dictation
        rig.recorder.duringStart = {
            XCTAssertTrue(app.isRecordingContinuation(of: original.id))
            XCTAssertFalse(app.canContinue(original))
        }
        rig.recorder.failure = RecordingError.microphoneDenied
        await app.continueRecording(original.id)
        XCTAssertEqual(app.phase, .idle)
        XCTAssertNil(app.continuingID)
        XCTAssertEqual(rig.store.take(original.id), original)
        rig.recorder.failure = nil
        await app.continueRecording(original.id)
        XCTAssertTrue(app.isRecording)
        app.discard()
        XCTAssertEqual(rig.store.take(original.id), original)
    }

    func testDeletedBaseNeverLeavesAnOrphanRecordingDuringStartup() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let take = Take(duration: 2, text: "Original", state: .written)
        rig.store.insert(take)
        rig.recorder.duringStart = { rig.store.delete(take.id) }
        await rig.dictation.continueRecording(take.id)
        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertNil(rig.dictation.continuingID)
        XCTAssertTrue(rig.recorder.discarded)
        XCTAssertTrue(rig.store.takes.isEmpty)
        rig.dictation.discard()
    }

    func testFailedIndexSaveKeepsBothRecordingsAndRetryAddsOnlyOnce() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        rig.recorder.seconds = 2
        await app.start()
        await app.finish()
        let base = try XCTUnwrap(rig.store.takes.last)
        let audio = try XCTUnwrap(rig.store.audioURL(for: base))
        let before = try Data(contentsOf: audio)
        await app.continueRecording(base.id)
        let index = rig.root.appending(path: "takes.json")
        let manager = FileManager.default
        try manager.moveItem(at: index, to: rig.root.appending(path: "backup.json"))
        try manager.createDirectory(at: index, withIntermediateDirectories: false)
        await app.finish()
        let pending = try XCTUnwrap(rig.store.take(base.id))
        XCTAssertEqual(pending.text, base.text)
        XCTAssertTrue(try Data(contentsOf: audio) == before)
        XCTAssertNotNil(rig.store.pendingAudioURL(for: pending))
        try manager.removeItem(at: index)
        await app.retryContinuation(base.id)
        let merged = try XCTUnwrap(TakeStore(root: rig.root).take(base.id))
        XCTAssertNil(merged.pendingContinuation)
        XCTAssertEqual(merged.duration, 4.5, accuracy: 0.05)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: rig.store.audioFolder.path), [merged.audioFileName!])
    }

    func testContinuingATakeAppendsTextMergesAudioAndShiftsWordTimes() async throws {
        var copies: [String] = []
        let rig = await Rig(engine: TimedFakeEngine(), autoCopy: { copies.append($0) })
        defer { rig.clean() }
        rig.dictation.copiesEachTake = true
        rig.recorder.seconds = 2

        await rig.dictation.start()
        await rig.dictation.finish()

        let initial = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(initial.text, "Hello there, world")
        XCTAssertEqual(rig.store.times(for: initial.id).map(\.start), [0, 0.5, 1])

        // Hand-edit the existing text; continuation must preserve user edits.
        var edited = initial
        edited.text = "Hello there, custom world."
        rig.store.update(edited)

        rig.recorder.seconds = 1.5
        await rig.dictation.continueRecording(initial.id)
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertEqual(rig.dictation.continuingID, initial.id)
        XCTAssertTrue(rig.dictation.isRecordingContinuation(of: initial.id))

        await rig.dictation.finish()

        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertNil(rig.dictation.continuingID)

        let updated = try XCTUnwrap(rig.store.take(initial.id))
        XCTAssertEqual(rig.store.takes.count, 1, "continuation extends the same take, never creates a second")
        XCTAssertEqual(updated.state, .written)
        XCTAssertNil(updated.pendingContinuation)
        XCTAssertEqual(updated.text, "Hello there, custom world.\n\nHello there, world")
        XCTAssertEqual(copies, [initial.text, updated.text])
        XCTAssertEqual(updated.duration, 4.0, accuracy: 0.05, "2.0 s base + 0.5 s bridge + 1.5 s continuation")

        let times = rig.store.times(for: initial.id)
        XCTAssertEqual(times.count, 6)
        XCTAssertEqual(times[0].start, 0, accuracy: 0.01)
        XCTAssertEqual(times[3].start, 2.5, accuracy: 0.05, "new words start right after base + bridge")
        XCTAssertEqual(times[4].start, 3.0, accuracy: 0.05)
        XCTAssertEqual(times[5].start, 3.5, accuracy: 0.05)

        let mergedURL = try XCTUnwrap(rig.store.audioURL(for: updated))
        let samples = try AudioFileReader().samples(from: mergedURL)
        XCTAssertEqual(Double(samples.count) / 16_000, 4.0, accuracy: 0.05)
        XCTAssertEqual(rig.dictation.lastWritten, initial.id)
    }

    func testDiscardingAContinuationLeavesTheOriginalTakeIntact() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("first part")
        await rig.dictation.start()
        await rig.dictation.finish()
        let before = try XCTUnwrap(rig.store.takes.last)

        await rig.dictation.continueRecording(before.id)
        XCTAssertTrue(rig.dictation.isRecordingContinuation(of: before.id))
        rig.dictation.discard()

        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertNil(rig.dictation.continuingID)
        XCTAssertEqual(rig.store.take(before.id), before)
        XCTAssertNotNil(rig.store.audioURL(for: before), "original audio is untouched")
        let files = try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)
        XCTAssertEqual(files, [before.audioFileName!], "only the original audio file remains")
        XCTAssertEqual(rig.dictation.notice, .discardUndo, "what was just said can be taken back")
    }

    func testADiscardedAdditionComesBackWithUndo() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("first part")
        await rig.dictation.start()
        await rig.dictation.finish()
        var base = try XCTUnwrap(rig.store.takes.last)

        await rig.engine.say("second part")
        await rig.dictation.continueRecording(base.id)
        XCTAssertNotNil(rig.dictation.dropMomentFlag())
        rig.dictation.discard()
        // The dictation may be edited before the person takes it back.
        base.text = "First part, corrected."
        rig.store.update(base)
        rig.dictation.undoDiscard()
        for _ in 0..<100 where rig.store.take(base.id)?.text == base.text {
            try await Task.sleep(for: .milliseconds(20))
        }

        let whole = try XCTUnwrap(rig.store.take(base.id))
        XCTAssertEqual(whole.text, "First part, corrected.\n\nSecond part")
        XCTAssertNil(whole.pendingContinuation)
        XCTAssertGreaterThan(whole.duration, base.duration)
        XCTAssertEqual(whole.momentFlags?.count, 1, "a flag set in the addition comes back with it")
        XCTAssertEqual(rig.store.takes.count, 1)

        // The dictation is deleted before Undo: nothing is left to add to.
        await rig.dictation.continueRecording(base.id)
        rig.dictation.discard()
        rig.dictation.delete(base.id)
        rig.dictation.undoDiscard()
        XCTAssertTrue(rig.store.takes.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)
        XCTAssertTrue(files.isEmpty)
    }

    func testShortTapDuringContinuationLeavesOriginalTakeIntact() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("original take")
        await rig.dictation.start()
        await rig.dictation.finish()
        let before = try XCTUnwrap(rig.store.takes.last)

        rig.recorder.seconds = 0.2
        await rig.dictation.continueRecording(before.id)
        await rig.dictation.finish()

        XCTAssertEqual(rig.store.take(before.id), before)
        XCTAssertEqual(rig.dictation.notice, .message("Recording too short. Try again."))
    }

    func testSilentContinuationLeavesOriginalTakeIntact() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("original words")
        await rig.dictation.start()
        await rig.dictation.finish()
        let before = try XCTUnwrap(rig.store.takes.last)

        await rig.engine.say("")
        await rig.dictation.continueRecording(before.id)
        await rig.dictation.finish()

        XCTAssertEqual(rig.store.take(before.id), before)
        XCTAssertEqual(rig.dictation.notice, .message("Nothing new heard."))

        // The recognizer can be wrong: the sound stays, as that of any
        // recording without words does.
        let part = try XCTUnwrap(rig.store.takes.first { $0.id != before.id })
        XCTAssertEqual(part.state, .silent)
        XCTAssertNil(part.voiceLockDeviceKey)
        XCTAssertNotNil(rig.store.audioURL(for: part))
        XCTAssertEqual(rig.store.takes.count, 2)
    }

    func testUnderNeverASilentContinuationLeavesNoSound() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("original words")
        await rig.dictation.start()
        await rig.dictation.finish()
        let before = try XCTUnwrap(rig.store.takes.last)
        await rig.engine.say("")
        await rig.dictation.continueRecording(before.id)
        rig.dictation.keepDictations = .never
        await rig.dictation.finish()

        XCTAssertFalse(rig.store.takes.contains { $0.state == .silent })
        let sounds = try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)
        XCTAssertLessThanOrEqual(sounds.count, 1, "at most the first recording's own")
    }

    func testContinuingASilentTakeUpgradesItToWritten() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("")
        await rig.dictation.start()
        await rig.dictation.finish()
        let silent = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(silent.state, .silent)

        await rig.engine.say("now there are words")
        await rig.dictation.continueRecording(silent.id)
        await rig.dictation.finish()

        let updated = try XCTUnwrap(rig.store.take(silent.id))
        XCTAssertEqual(updated.state, .written)
        XCTAssertEqual(updated.text, "Now there are words")
    }

    func testFailedContinuationKeepsOriginalAndCanBeRetried() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("kept words")
        await rig.dictation.start()
        await rig.dictation.finish()
        let before = try XCTUnwrap(rig.store.takes.last)

        await rig.engine.fail(.inferenceFailed("engine busy"))
        await rig.dictation.continueRecording(before.id)
        await rig.dictation.finish()

        let afterFail = try XCTUnwrap(rig.store.take(before.id))
        XCTAssertEqual(afterFail.state, .written)
        XCTAssertEqual(afterFail.text, before.text, "original words stay untouched")
        XCTAssertNotNil(afterFail.pendingContinuation, "new audio stays on disk for retry")

        await rig.engine.fail(nil)
        await rig.engine.say("recovered words")
        await rig.dictation.retryContinuation(before.id)

        let recovered = try XCTUnwrap(rig.store.take(before.id))
        XCTAssertNil(recovered.pendingContinuation)
        XCTAssertEqual(recovered.text, "Kept words\n\nRecovered words")
    }

    func testUnfinishedContinuationSurvivesRelaunchAndMergesWhenModelOpens() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }

        let baseName = "base.wav"
        let partName = "part.wav"
        try writeTone(to: rig.store.audioFolder.appending(path: baseName), seconds: 2)
        try writeTone(to: rig.store.audioFolder.appending(path: partName), seconds: 1)

        let take = Take(
            duration: 2,
            text: "Before crash.",
            state: .written,
            audioFileName: baseName,
            pendingContinuation: Take.PendingContinuation(audioFileName: partName, baseText: "Before crash.", baseDuration: 2)
        )
        rig.store.insert(take)
        XCTAssertEqual(rig.store.unfinished.map(\.id), [take.id])

        await rig.engine.say("after relaunch")
        await rig.dictation.modelBecameReady(at: rig.root)

        let merged = try XCTUnwrap(rig.store.take(take.id))
        XCTAssertNil(merged.pendingContinuation)
        XCTAssertEqual(merged.text, "Before crash.\n\nAfter relaunch")
        XCTAssertEqual(merged.duration, 3.5, accuracy: 0.05)
    }
}
