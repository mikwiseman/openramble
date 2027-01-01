import AVFoundation
import XCTest
@testable import DictationCore

/// A take in which the model found no words is never thrown away in silence.
///
/// Sound with no words is kept for History, where it can be played and
/// recognized again. Silence is not kept — a row of nothing helps nobody — but
/// it names the microphone it came from, because a muted or wrong input is the
/// usual reason a held key records nothing.
@MainActor
final class EmptyTakeTests: XCTestCase {
    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var overlay: FakeOverlay!
    private var sounds: FakeSounds!
    private var controller: DictationController!
    private var microphones: [String?] = []
    private var microphoneInUse: String?
    private var archived: [(text: String, url: URL)] = []
    /// What the handed-over file held at the moment of the handover, which is
    /// the only moment History gets to copy it.
    private var handedOverFrames: [AVAudioFramePosition?] = []
    /// Whether History takes what it is handed. It can refuse: a full disk,
    /// a folder it may not write to.
    private var historyKeeps = true

    /// Room noise, well under the speech floor.
    private let quiet = [Float](repeating: 0.001, count: 16_000)
    private nonisolated static let nothing = ASRResult(text: "", audioDuration: 2, processingDuration: 0.1)

    override func setUp() async throws {
        capture = FakeCapture()
        inserter = FakeInserter()
        overlay = FakeOverlay()
        sounds = FakeSounds()
        archived = []
        microphones = []
        handedOverFrames = []
        historyKeeps = true
        controller = makeController(capture: capture)
    }

    private func makeController(
        capture: any AudioCapturing,
        transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)? = nil,
        readSamples: (@Sendable (URL) async throws -> [Float])? = nil,
        recordingReadableDeadline: Duration = .seconds(10),
        recoveryForegroundGrace: Duration = .seconds(20)
    ) -> DictationController {
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in Self.nothing },
            transcribeSamples: transcribeSamples,
            readSamples: readSamples,
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            pipeline: { _ in TextPipeline() },
            recordingReadableDeadline: recordingReadableDeadline,
            recoveryForegroundGrace: recoveryForegroundGrace
        )
        controller.onTakeFinished = { [weak self] text, url, _, _, microphone in
            guard let self, historyKeeps else { return false }
            archived.append((text, url))
            microphones.append(microphone)
            handedOverFrames.append(try? AVAudioFile(forReading: url).length)
            return true
        }
        return controller
    }

    /// One whole take, waited on by condition rather than by a fixed number
    /// of sleeps: under load a fixed wait ends before the take does.
    private func dictate(_ controller: DictationController? = nil, expectsNotice: Bool = true) async throws {
        let controller = controller ?? self.controller!
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
        guard expectsNotice else { return }
        // The notice reaches the panel through its own queue, after idle.
        try await waitUntil { [overlay] in await !(overlay!.notices.isEmpty) }
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !(await predicate()), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let satisfied = await predicate()
        XCTAssertTrue(satisfied)
    }

    private func waitForOneAttentionPlay() async throws {
        try await waitUntil { [sounds] in await sounds!.attentionPlays >= 1 }
    }

    /// The disposer deletes in the order it is given files, so once a file
    /// handed to it now is gone, anything the take handed it earlier is gone
    /// too. A file still on disk after this was never handed over.
    private func waitForTheDisposer() async throws {
        let marker = FileManager.default.temporaryDirectory
            .appending(path: "disposer-marker-\(UUID().uuidString).wav")
        FileManager.default.createFile(atPath: marker.path, contents: Data([0]))
        RecordingFileDisposer.shared.submit(marker)
        try await waitUntil { !FileManager.default.fileExists(atPath: marker.path) }
    }

    private func rebuiltCopies(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("memory-recovery-") && $0.hasSuffix(".wav") }
    }

    func testAnEmptyTakeWithSoundIsKeptInHistoryWithoutText() async throws {
        await capture.setBufferedSamples(quiet + [0.1] + quiet)

        try await dictate()
        try await waitForOneAttentionPlay()

        let inserted = await inserter.insertedTexts
        let notices = await overlay.notices
        let plays = await sounds.attentionPlays
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(archived.map(\.text), [""], "kept so it can be heard and recognized again")
        XCTAssertEqual(archived.map(\.url.lastPathComponent), ["fake-take.wav"])
        XCTAssertEqual(notices.count, 1, "\(notices)")
        XCTAssertEqual(notices.first?.kind, .info)
        XCTAssertEqual(notices.first?.topic, .nothingRecognized)
        XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        XCTAssertEqual(plays, 1)
    }

    // MARK: Voice Lock left nothing

    private func lockedController() -> DictationController {
        makeController(capture: capture, transcribeSamples: { _ in
            ASRResult(text: "", audioDuration: 2, processingDuration: 0.1, usedSpeakerConditioning: true)
        })
    }

    /// The lock can miss its own person, so the sound is never thrown away.
    /// Nothing is typed: most often it was somebody else. The person is told that it
    /// didn't sound like them only where there was a voice. One click then writes it
    /// without the lock, because now and then it was the person.
    func testATakeTheLockLeftEmptyKeepsItsSoundInHistoryAndSaysWhy() async throws {
        let room = BlankWhisperTests.sound(breath: 0, voice: 0)
        let takes: [(sound: [Float], refused: Bool)] = [
            (quiet + [0.1] + quiet, false), (room, false), (BlankWhisperTests.sound(breath: 0.01, voice: 0.05), true),
        ]
        for take in takes {
            await capture.setBufferedSamples(take.sound)
            controller = lockedController()
            var kept: [FinishedTake] = []
            controller.onFinishedTake = { kept.append($0); return true }
            let before = await overlay.notices.count
            try await dictate(expectsNotice: false)
            try await waitUntil { [overlay] in await overlay!.notices.count > before }
            let inserted = await inserter.insertedTexts
            let notices = await overlay.notices
            XCTAssertTrue(inserted.isEmpty)
            XCTAssertEqual(kept.map(\.text), [""], "the sound, without a word")
            XCTAssertEqual(kept.map(\.leftOutByLock), [true])
            XCTAssertEqual(kept.map(\.voiceWasRefused), [take.refused])
            XCTAssertEqual(notices.count, before + 1)
            XCTAssertEqual(notices.last?.topic, take.refused ? .notYou : .nothingRecognized)
            XCTAssertEqual(notices.last?.kind, .info)
            XCTAssertEqual(notices.last?.wordsDidNotLand, !take.refused, "somebody else's voice makes no sound")
        }
    }

    func testWordsOfAStrangerAloneAreNotTypedAndTheSoundStays() async throws {
        await capture.setBufferedSamples(BlankWhisperTests.sound(breath: 0.01, voice: 0.05))
        controller = makeController(capture: capture, transcribeSamples: { _ in
            ASRResult(text: "Can I get a latte?", words: [.init(text: "latte", start: 1, end: 1.5)],
                      audioDuration: 2, processingDuration: 0.1, usedSpeakerConditioning: true, strangerAlone: true)
        })
        var kept: [FinishedTake] = []
        controller.onFinishedTake = { kept.append($0); return true }
        controller.readWithoutVoiceLock = { _, _ in XCTFail("only an explicit retry can read the room"); return nil }
        try await dictate(expectsNotice: false)
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(kept.map(\.text), [""])
        XCTAssertEqual(kept.map(\.words), [[]])
        XCTAssertEqual(kept.map(\.audio.lastPathComponent), ["fake-take.wav"])
        XCTAssertEqual(kept.map(\.voiceWasRefused), [true])
        XCTAssertEqual(kept.map(\.leftOutByLock), [true])
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertNil(controller.unconfirmedWords)
        guard inserted.isEmpty else { return }
        try await waitUntil { [overlay] in await overlay!.notices.last?.topic == .notYou }
        let plays = await sounds.attentionPlays
        XCTAssertEqual(plays, 0)
    }

    /// The person is told what was the matter, and a microphone that stands low is that only
    /// where nothing was loud. Where Voice Lock turned words down nobody asks for the microphone.
    func testWhyNobodyWasHeard() async throws {
        let talk = BlankWhisperTests.sound(breath: 0.01, voice: 0.05)
        let whisper = BlankWhisperTests.sound(breath: 0.004, voice: 0)
        var clicked = whisper
        clicked.replaceSubrange(8_000 ..< 8_400, with: repeatElement(0.3, count: 400))
        let takes: [(sound: [Float], isLocked: Bool, why: Unheard?)] = [
            (whisper, false, .tooQuiet), (clicked, false, .tooQuiet), (whisper, true, .tooQuiet),
            (talk, false, .other), (talk, true, nil),
        ]
        for (index, take) in takes.enumerated() {
            await capture.setBufferedSamples(take.sound)
            controller = take.isLocked ? lockedController() : makeController(capture: capture)
            var asked: [Unheard] = []
            controller.explainSilence = { _, unheard in
                asked.append(unheard)
                return nil
            }
            let before = await overlay.notices.count
            try await dictate(expectsNotice: false)
            try await waitUntil { [overlay] in await overlay!.notices.count > before }
            XCTAssertEqual(asked, take.why.map { [$0] } ?? [], "\(index)")
        }
    }

    /// Said into a page of the app that keeps nothing: it says by itself how it went, and a
    /// message would send the person to a recording that isn't there.
    func testATakeThatIsOnlyTriedOutSaysNothingOfARecording() async throws {
        let takes: [(sound: [Float], isLocked: Bool, refused: Bool, quiet: Bool)] = [
            (quiet + [0.1] + quiet, false, false, false), (quiet + [0.1] + quiet, true, false, false),
            (BlankWhisperTests.sound(breath: 0, voice: 0), true, false, true),
            (BlankWhisperTests.sound(breath: 0.01, voice: 0.05), true, true, false),
        ]
        for (index, take) in takes.enumerated() {
            await capture.setBufferedSamples(take.sound)
            controller = take.isLocked ? lockedController() : makeController(capture: capture)
            var ended: [FinishedTake] = [], asked: [Unheard] = []
            controller.isOnlyTried = { _ in true }
            controller.onFinishedTake = { ended.append($0); return true }
            controller.explainSilence = { usual, unheard in
                XCTAssertNil(usual, "nothing is said about it")
                asked.append(unheard)
                return nil
            }
            try await dictate(expectsNotice: false)
            try await waitUntil { [controller] in controller!.state == .idle && !ended.isEmpty }
            XCTAssertEqual(ended.map(\.voiceWasRefused), [take.refused], "\(index)")
            XCTAssertEqual(ended.map(\.wasTooQuiet), [take.quiet], "\(index)")
            // One loud moment is a key that clicks, and the microphone may still stand too low.
            XCTAssertEqual(asked, [take.refused ? .refused : .tooQuiet], "\(index)")
        }
        let notices = await overlay.notices
        XCTAssertEqual(notices, [])
    }

    /// Words were recognized and the lock took them all out, so the take was
    /// speech, even when it never got as loud as the silence floor.
    func testQuietSpeechTheLockRejectedIsNotCalledSilence() async throws {
        for wordFilter in [true, false] {
            await capture.setBufferedSamples(quiet + [0.012] + quiet)
            archived = []
            controller = makeController(
                capture: capture,
                transcribeSamples: { _ in
                    ASRResult(text: "Can I get a latte?", audioDuration: 2, processingDuration: 0.1)
                }
            )
            if wordFilter {
                controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }
            } else {
                controller.evaluateVoiceLock = { _ in .suppressStranger(score: 0.08) }
            }
            let before = await overlay.notices.count
            try await dictate(expectsNotice: false)
            try await waitUntil { [overlay] in await overlay!.notices.count > before }
            let inserted = await inserter.insertedTexts
            let notices = await overlay.notices
            XCTAssertTrue(inserted.isEmpty)
            XCTAssertEqual(archived.map(\.text), [""], "the sound, without a word")
            XCTAssertEqual(notices.last?.topic, .notYou, "word filter: \(wordFilter)")
        }
    }

    /// The lock is on and cannot compare voices, because its model is missing
    /// or damaged. Nothing may be written, and the person must hear why: else
    /// they talk into nothing, one take after another.
    func testALockThatCannotCheckAnybodySaysSo() async throws {
        for keeps in [true, false] {
            historyKeeps = keeps
            archived = []
            await capture.setBufferedSamples(quiet + [0.1] + quiet)
            controller = makeController(
                capture: capture,
                transcribeSamples: { _ in
                    ASRResult(text: "Can I get a latte?", audioDuration: 2, processingDuration: 0.1)
                }
            )
            controller.filterVoiceLockWords = { _, _ in .unavailable }
            let before = await overlay.notices.count
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await waitUntil { [controller] in controller!.state == .listening }
            controller.stop()
            try await waitUntil { [overlay] in await overlay!.notices.count > before }
            let notice = await overlay.notices.last
            let inserted = await inserter.insertedTexts
            XCTAssertTrue(inserted.isEmpty)
            XCTAssertEqual(archived.map(\.text), keeps ? [""] : [], "the sound, without a word")
            XCTAssertEqual(notice?.kind, .warning)
            XCTAssertEqual(notice?.topic, .voiceNotChecked)
        }
    }

    func testAMutedMicrophoneIsNamedWithTheLockOnToo() async throws {
        await capture.setBufferedSamples([Float](repeating: 0, count: 32_000))
        controller = lockedController()
        controller.microphoneName = { "Desk microphone" }
        try await dictate()
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.noSound])
        XCTAssertEqual(notices.first?.message.contains("Desk microphone"), true)
        XCTAssertTrue(archived.isEmpty)
    }

    func testALockedTakeHistoryCouldNotKeepIsNotLostInSilence() async throws {
        historyKeeps = false
        await capture.setBufferedSamples(quiet + [0.1] + quiet)
        controller = lockedController()
        try await dictate()
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
    }

    /// Takes under five minutes are recognized from memory, so nothing waits
    /// for the file before the words come back. When the file never reached
    /// disk — the writer slot was busy, or the writer failed — History must
    /// still get a whole, playable recording, rebuilt from the samples, and
    /// that rebuilt copy must not stay behind for recovery to adopt.
    func testAWordlessTakeWhoseFileNeverReachedDiskIsKeptFromItsSamples() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "wordless-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        let samples = quiet + [0.1] + quiet
        let controller = makeController(
            capture: try MemoryOnlyCapture(directory: takes, samples: samples),
            transcribeSamples: { _ in Self.nothing }
        )

        try await dictate(controller)

        XCTAssertEqual(archived.map(\.text), [""])
        XCTAssertEqual(
            handedOverFrames,
            [AVAudioFramePosition(samples.count)],
            "History gets the whole take while it still exists"
        )
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
        try await waitUntil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: takes.path)) ?? []
            return !names.contains { $0.hasPrefix("memory-recovery-") }
        }
    }

    /// A writer that never finishes must not hold the next take hostage.
    /// Someone told "nothing was recognized" says it again a few seconds
    /// later. History waits for the writer on its own, and once the writer's
    /// time is up it gets the take rebuilt from the samples.
    func testAWordlessTakeDoesNotWaitForAWedgedWriter() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "wedged-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        let samples = quiet + [0.1] + quiet
        let controller = makeController(
            capture: try MemoryOnlyCapture(directory: takes, samples: samples, writerWedged: true),
            transcribeSamples: { _ in Self.nothing },
            recordingReadableDeadline: .milliseconds(500),
            recoveryForegroundGrace: .milliseconds(150)
        )

        microphoneInUse = "Desk microphone"
        controller.takeMicrophone = { [weak self] in self?.microphoneInUse }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        let released = ContinuousClock.now
        controller.stop()
        try await waitUntil { controller.state == .idle }
        XCTAssertLessThan(released.duration(to: .now), .seconds(2), "the take waited on the writer")
        XCTAssertTrue(archived.isEmpty, "the file is not here yet")
        microphoneInUse = "Headset"

        try await Task.sleep(until: released.advanced(by: .seconds(1)), clock: .continuous)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.cancel()
        try await waitUntil { controller.state == .idle }

        try await waitUntil { !self.archived.isEmpty }
        XCTAssertEqual(archived.map(\.text), [""])
        XCTAssertEqual(microphones, ["Desk microphone"], "a late file belongs to the take it was recorded for")
        XCTAssertEqual(
            handedOverFrames,
            [AVAudioFramePosition(samples.count)],
            "History gets the whole take while it still exists"
        )
        try await waitUntil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: takes.path)) ?? []
            return !names.contains { $0.hasPrefix("memory-recovery-") }
        }
    }

    /// When neither the file nor a rebuild from the samples can be had, the
    /// take cannot reach History. That is journaled, numbers only, as the
    /// file stage failing, so it never happens in silence, and whatever the
    /// writer left is for automatic recovery to judge.
    func testAWordlessTakeThatCannotBeKeptIsJournaledAsAFileFailure() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "unkept-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        let controller = makeController(
            capture: try MemoryOnlyCapture(directory: takes, samples: quiet + [0.1] + quiet, rebuildFails: true),
            transcribeSamples: { _ in Self.nothing }
        )
        var failures: [(stage: DictationFailureStage, timedOut: Bool)] = []
        controller.onStageFailure = { stage, _, timedOut in failures.append((stage, timedOut)) }

        try await dictate(controller)

        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(failures.map(\.stage), [.readableFile], "the lost take leaves a trace")
        XCTAssertEqual(failures.map(\.timedOut), [false])
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized], "the person hears it too")
        XCTAssertNil(notices.first?.recoveryAudio)
        XCTAssertEqual(notices.first?.kind, .info)
    }

    /// History can refuse the take — a full disk, a folder it may not write
    /// to. A refusal comes back at once, and the take must not be deleted for
    /// being quick: it is left where automatic recovery looks, exactly as a
    /// slow handover leaves it, and the notice says so rather than pointing
    /// at a row that does not exist.
    func testAWordlessTakeHistoryRefusesIsLeftForAutomaticRecovery() async throws {
        let ready = Gate()
        await ready.open()
        let capture = MilestoneCapture(samples: quiet + [0.1] + quiet, readable: ready, durable: ready)
        defer { try? FileManager.default.removeItem(at: capture.fileURL) }
        historyKeeps = false

        try await dictate(makeController(capture: capture))
        try await waitForTheDisposer()

        let notices = await overlay.notices
        XCTAssertTrue(archived.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.fileURL.path), "the take History refused was deleted")
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
        XCTAssertEqual(notices.first?.wordsDidNotLand, true)
    }

    /// A take whose file never reached disk exists only as the copy rebuilt
    /// from its samples. When History refuses it, that copy is the take, and
    /// it stays for automatic recovery too.
    func testAWordlessTakeHistoryRefusesKeepsItsRebuiltCopyForAutomaticRecovery() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "refused-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        historyKeeps = false
        let controller = makeController(
            capture: try MemoryOnlyCapture(directory: takes, samples: quiet + [0.1] + quiet),
            transcribeSamples: { _ in Self.nothing }
        )

        try await dictate(controller)
        try await waitForTheDisposer()

        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(rebuiltCopies(in: takes).count, 1, "the only copy of the take was deleted")
    }

    /// Escape that lands just after History took the take, before the
    /// controller is back to say so. The take is finished at that point, as
    /// a pasted one is, so History keeps it and the person is told where it
    /// went: never a row in History with no word about it.
    func testEscapeJustAfterHistoryTookTheWordlessTakeStillSaysWhereItWent() async throws {
        await capture.setBufferedSamples(quiet + [0.1] + quiet)
        let escape = EscapeKey()
        escape.controller = controller
        controller.onTakeFinished = { [weak self] text, url, _, _, _ in
            self?.archived.append((text, url))
            // The Escape key event, handled on the main queue right after
            // History made its copy.
            DispatchQueue.main.async { MainActor.assumeIsolated { escape.press() } }
            return true
        }

        try await dictate()
        try await waitUntil { escape.pressed }
        try await Task.sleep(for: .milliseconds(100))

        let notices = await overlay.notices
        XCTAssertEqual(archived.map(\.text), [""])
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
    }

    func testAnEmptyTakeOfSilenceNamesTheMicrophoneAndKeepsNothing() async throws {
        await capture.setBufferedSamples(quiet)
        controller.microphoneName = { "Test Mic" }

        try await dictate()
        try await waitForOneAttentionPlay()

        let notices = await overlay.notices
        let plays = await sounds.attentionPlays
        XCTAssertTrue(archived.isEmpty, "silence is not kept")
        XCTAssertEqual(notices.count, 1, "\(notices)")
        XCTAssertEqual(notices.first?.topic, .noSound)
        XCTAssertEqual(notices.first?.message.contains("Test Mic"), true)
        // Orange: a muted, dead or wrong input needs the person to act.
        XCTAssertEqual(notices.first?.kind, .warning)
        XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        XCTAssertNil(notices.first?.recoveryAudio)
        XCTAssertEqual(plays, 1)
    }

    /// Without a name the words change, never the kind: it is the same
    /// silence, and it is counted the same way.
    func testSilenceFromAnUnnamedMicrophoneIsSaidToo() async throws {
        await capture.setBufferedSamples(quiet)
        controller.microphoneName = { nil }

        try await dictate()

        let notices = await overlay.notices
        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(notices.map(\.topic), [.noSound])
        XCTAssertEqual(notices.first?.kind, .warning)
        XCTAssertEqual(notices.first?.wordsDidNotLand, true)
    }

    /// A take longer than the in-memory bound was recognized from its file,
    /// so its file is whole and answers the same question. Hands-free into a
    /// muted microphone for six minutes is exactly when the name matters.
    func testALongTakeOfSilenceIsReadBackFromItsFileAndNamesTheMicrophone() async throws {
        await capture.setBufferedSamples(nil)
        let quiet = quiet
        controller = makeController(capture: capture, readSamples: { _ in quiet })
        controller.microphoneName = { "Test Mic" }

        try await dictate()

        let notices = await overlay.notices
        XCTAssertTrue(archived.isEmpty, "silence is not kept, however long")
        XCTAssertEqual(notices.map(\.topic), [.noSound])
        XCTAssertEqual(notices.first?.kind, .warning)
    }

    /// Without the samples, and without a way to read them back, there is
    /// no telling silence from sound, so the take is kept.
    func testAnEmptyTakeWithoutPCMIsKeptRatherThanCalledSilence() async throws {
        await capture.setBufferedSamples(nil)
        controller.microphoneName = { "Test Mic" }

        try await dictate()

        let notices = await overlay.notices
        XCTAssertEqual(archived.map(\.text), [""])
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
    }

    /// Escape while the wordless take is being handed to History is the
    /// person throwing it away, not a take lost on the way. Counting it as
    /// the file stage failing would inflate the very number that says how
    /// often takes are lost.
    func testEscapeDuringTheWordlessHandoverIsNotJournaledAsALostTake() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "escaped-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        let escape = EscapeKey()
        let controller = makeController(
            capture: try MemoryOnlyCapture(
                directory: takes,
                samples: quiet + [0.1] + quiet,
                duringRebuild: {
                    // Escape lands while History's copy is still being made,
                    // and the copy is never finished.
                    await escape.press()
                    try await Task.sleep(for: .seconds(120))
                }
            ),
            transcribeSamples: { _ in Self.nothing }
        )
        escape.controller = controller
        var failures: [DictationFailureStage] = []
        controller.onStageFailure = { stage, _, _ in failures.append(stage) }

        try await escapeDuringHandover(controller, escape)

        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(failures, [], "a cancelled take is not a lost one")
        let notices = await overlay.notices
        XCTAssertEqual(notices, [])
    }

    /// Escape that lands after History's copy is ready, but before the
    /// controller gets back to the main actor to hand it over. The person
    /// said no; the take must not appear in History anyway.
    func testEscapeAsTheWordlessTakeIsHandedOverKeepsItOutOfHistory() async throws {
        let takes = FileManager.default.temporaryDirectory
            .appending(path: "escaped-late-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: takes) }
        let escape = EscapeKey()
        let controller = makeController(
            capture: try MemoryOnlyCapture(
                directory: takes,
                samples: quiet + [0.1] + quiet,
                duringRebuild: {
                    // Hold the main actor while the copy finishes and comes
                    // back, then press Escape there. The controller's own
                    // resumption is queued behind it, so Escape is the first
                    // thing it sees.
                    let held = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async {
                        held.wait()
                        MainActor.assumeIsolated { escape.press() }
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { held.signal() }
                }
            ),
            transcribeSamples: { _ in Self.nothing }
        )
        escape.controller = controller
        var failures: [DictationFailureStage] = []
        controller.onStageFailure = { stage, _, _ in failures.append(stage) }

        try await escapeDuringHandover(controller, escape)

        XCTAssertTrue(archived.isEmpty, "a take the person cancelled reached History")
        XCTAssertEqual(failures, [])
        let notices = await overlay.notices
        XCTAssertEqual(notices, [])
        try await waitUntil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: takes.path)) ?? []
            return !names.contains { $0.hasPrefix("memory-recovery-") }
        }
    }

    private func escapeDuringHandover(_ controller: DictationController, _ escape: EscapeKey) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { escape.pressed }
        try await waitUntil { controller.state == .idle }
        // Anything the controller still had queued after idle has had its turn.
        try await Task.sleep(for: .milliseconds(200))
    }
}

/// The person pressing Escape, from wherever the test needs it.
@MainActor
private final class EscapeKey {
    weak var controller: DictationController?
    private(set) var pressed = false

    func press() {
        pressed = true
        controller?.cancel()
    }
}

/// A take that lives only in memory, like the production capture's when the
/// writer slot is busy: its file never appears, and the only way to a WAV is
/// to rebuild one from the samples, beside where the file would have been.
/// A wedged writer is the slower version of the same thing: the file is never
/// refused, it just never arrives.
///
/// The rebuilt copy is written before the take and only revealed when the
/// controller asks for it. These tests measure the controller, and a shared
/// disk that stalls past the rebuild deadline once in a while is not it.
/// `duringRebuild` runs first when the controller asks, so a test can press
/// Escape at exactly that moment.
private actor MemoryOnlyCapture: AudioCapturing {
    private let url: URL
    private let samples: [Float]
    private let writerWedged: Bool
    private let rebuildFails: Bool
    private let duringRebuild: (@Sendable () async throws -> Void)?
    private let prepared: URL
    private let rebuilt: URL

    init(
        directory: URL,
        samples: [Float],
        writerWedged: Bool = false,
        rebuildFails: Bool = false,
        duringRebuild: (@Sendable () async throws -> Void)? = nil
    ) throws {
        url = directory.appending(path: "take.wav")
        self.samples = samples
        self.writerWedged = writerWedged
        self.rebuildFails = rebuildFails
        self.duringRebuild = duringRebuild
        prepared = directory.appending(path: "prepared.wav.partial")
        rebuilt = directory.appending(path: "memory-recovery-\(UUID().uuidString).wav")
        try Self.write(samples, to: prepared)
    }

    func startRecording() async throws -> URL { url }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("the recording file is unavailable")
    }

    func freezeRecording() async throws -> CapturedRecording {
        let unavailable = Task<URL, Error> { [writerWedged] in
            if writerWedged { try await Task.sleep(for: .seconds(120)) }
            throw AudioCaptureError.writeFailed("the recording file is unavailable")
        }
        let prepared = prepared
        let rebuilt = rebuilt
        let rebuildFails = rebuildFails
        let duringRebuild = duringRebuild
        let disposition = RecordingDisposition()
        disposition.register([rebuilt])
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            disposition: disposition,
            readableTask: unavailable,
            durableTask: unavailable,
            materializeRecovery: {
                try await duringRebuild?()
                if rebuildFails { throw AudioCaptureError.writeFailed("the disk is full") }
                try FileManager.default.moveItem(at: prepared, to: rebuilt)
                return rebuilt
            }
        )
    }

    func abortRecording() async {}

    private static func write(_ samples: [Float], to url: URL) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else {
            throw AudioCaptureError.writeFailed("no buffer")
        }
        buffer.frameLength = count
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        try file.write(from: buffer)
    }
}
