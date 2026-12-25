import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import UIKit
import XCTest
@testable import OpenRamble

@MainActor
final class DictationTests: XCTestCase {
    func testTakeDetailShowsEachFailureOnceAndKeepsOtherNotices() {
        let reason = "The words could not be written."
        let failed = Take.State.failed(reason)
        XCTAssertNil(NoticeView.visible(.message(reason), on: failed))
        XCTAssertEqual(NoticeView.visible(.message(reason), on: nil), .message(reason))
        XCTAssertEqual(NoticeView.visible(.message("Other"), on: failed), .message("Other"))
        XCTAssertEqual(NoticeView.visible(.microphoneDenied, on: failed), .microphoneDenied)
        XCTAssertEqual(NoticeView.visible(.discardUndo, on: failed), .discardUndo)
        XCTAssertNil(NoticeView.visible(.message(String(localized: "No words were heard in this recording.")), on: .silent))
    }

    func testATakeIsWrittenThroughTheMacsTextPipelineAndCopied() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("um so this is uh the first take")

        await rig.dictation.start()
        XCTAssertTrue(rig.dictation.isRecording)
        await rig.dictation.finish()

        let take = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(take.state, .written)
        // The same cleanup the Mac applies before it types: hesitations go,
        // the sentence gets its capital and its full stop.
        let expected = TextPipeline(mode: .prose).run("um so this is uh the first take").output.text
        XCTAssertEqual(take.text, expected)
        XCTAssertFalse(take.text.lowercased().contains("um "), "hesitations are removed")
        XCTAssertEqual(take.duration, 2)
        XCTAssertNotNil(take.writtenIn)
        XCTAssertNotNil(rig.store.audioURL(for: take), "the recording is kept beside the words")
        XCTAssertEqual(UIPasteboard.general.string, take.text, "copied, ready to paste")
        XCTAssertEqual(rig.dictation.notice, .copied)
    }

    func testTheTakeJustWrittenIsNamedSoItsRowCanSayKept() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        XCTAssertNil(rig.dictation.lastWritten)

        await rig.dictation.start()
        await rig.dictation.finish()

        XCTAssertEqual(rig.dictation.lastWritten, rig.store.takes.last?.id)
    }

    func testCopyingCanBeTurnedOff() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        UIPasteboard.general.items = []
        rig.dictation.copiesEachTake = false

        await rig.dictation.start()
        await rig.dictation.finish()

        XCTAssertEqual(rig.store.takes.last?.state, .written)
        XCTAssertNil(UIPasteboard.general.string)
        XCTAssertEqual(rig.defaults.bool(forKey: Dictation.copiesKey), false, "the choice is remembered")
    }

    func testATakeIsKeptFromTheMomentRecordingStarts() async throws {
        let rig = await Rig()
        defer { rig.clean() }

        await rig.dictation.start()

        // If the app were ended now, the audio would be found on the next launch.
        let reopened = TakeStore(root: rig.root)
        XCTAssertEqual(reopened.unfinished.count, 1)
        XCTAssertNotNil(reopened.audioURL(for: reopened.unfinished[0]))
        XCTAssertEqual(rig.dictation.recordingID, reopened.unfinished[0].id, "the list hides the take being recorded")
    }

    func testUnfinishedTakesAreWrittenWhenTheModelOpens() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        // A take left by an earlier run that ended mid-writing.
        let take = Take(duration: 1, state: .writing, audioFileName: "left.wav")
        try writeTone(to: rig.store.audioFolder.appending(path: "left.wav"), seconds: 1)
        rig.store.insert(take)

        await rig.dictation.modelBecameReady(at: rig.root)

        XCTAssertEqual(rig.store.take(take.id)?.state, .written)
    }

    func testAFailureKeepsTheAudioAndCanBeTriedAgain() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.fail(.inferenceFailed("boom"))

        await rig.dictation.start()
        await rig.dictation.finish()

        let failed = try XCTUnwrap(rig.store.takes.last)
        guard case .failed = failed.state else { return XCTFail("expected a failure, got \(failed.state)") }
        XCTAssertNotNil(rig.store.audioURL(for: failed), "never silently drop a recording")
        guard case .message = rig.dictation.notice else { return XCTFail("Home gave no feedback for a failed recording") }

        await rig.engine.fail(nil)
        await rig.dictation.write(failed.id)

        XCTAssertEqual(rig.store.take(failed.id)?.state, .written)
    }

    func testSilenceIsSaidNotHidden() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("")

        await rig.dictation.start()
        await rig.dictation.finish()

        XCTAssertEqual(rig.store.takes.last?.state, .silent)
        XCTAssertEqual(rig.dictation.notice, .message(String(localized: "No words were heard in this recording.")))
        XCTAssertEqual(rig.dictation.wordsArrived, 0, "Silent recordings must not trigger a success haptic")
    }

    func testATapIsNotATake() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.recorder.seconds = 0.2

        await rig.dictation.start()
        await rig.dictation.finish()

        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(rig.dictation.notice, .message("Recording too short. Try again."), "the person is told")
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 0)
    }

    func testDiscardHoldsBehindUndoThenDeletes() async throws {
        let rig = await Rig()
        defer { rig.clean() }

        await rig.dictation.start()
        XCTAssertNotNil(rig.dictation.dropMomentFlag())
        rig.dictation.discard()

        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(rig.dictation.notice, .discardUndo)
        let files = try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)
        XCTAssertTrue(files.isEmpty)

        // Undo within the hold window restores and writes the recording.
        rig.dictation.undoDiscard()
        for _ in 0..<100 where rig.store.takes.last?.state != .written {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
        XCTAssertEqual(rig.store.takes.last?.momentFlags?.count, 1, "its flags come back too")

        // After the hold expires, the audio is deleted and Undo does nothing.
        // The test waits for the deletion itself: a busy machine is late with it.
        let held = {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("ramble-discard-") }
        }
        let before = try held()
        rig.dictation.discardHoldDuration = .milliseconds(40)
        await rig.dictation.start()
        rig.dictation.discard()
        for _ in 0..<500 where try !Set(held()).isSubset(of: before) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try Set(held()).isSubset(of: before), "the sound is gone")
        rig.dictation.undoDiscard()
        XCTAssertEqual(rig.store.takes.count, 1)
    }

    func testAnInterruptionStopsAndWritesTheTake() async throws {
        let rig = await Rig()
        defer { rig.clean() }

        await rig.dictation.start()
        rig.recorder.onInterruption?()
        for _ in 0..<100 where rig.store.takes.last?.state != .written {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertEqual(rig.store.takes.last?.state, .written, "a phone call does not lose the take")
    }

    func testAMicrophoneTheSystemRefusesIsExplained() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.recorder.failure = RecordingError.microphoneDenied

        await rig.dictation.start()

        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertEqual(rig.dictation.notice, .microphoneDenied)
        XCTAssertTrue(rig.store.takes.isEmpty)
    }

    func testAnOpenedFileBecomesATakeAndIsNotCopiedOverTheClipboard() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        UIPasteboard.general.items = []
        let file = rig.root.appending(path: "memo.wav")
        try writeTone(to: file, seconds: 3)

        let take = await rig.dictation.open(file: file)

        XCTAssertEqual(take?.state, .written)
        XCTAssertEqual(take?.source, .file)
        XCTAssertEqual(take?.duration ?? 0, 3, accuracy: 0.01)
        XCTAssertNil(UIPasteboard.general.string, "a file the person opened does not replace what they copied")
    }

    func testTheModelMustBeOpenToWrite() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }

        await rig.dictation.start()
        await rig.dictation.finish()

        let take = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(take.state, .failed("The speech model is not open yet."))
        XCTAssertNotNil(rig.store.audioURL(for: take))
    }

    // MARK: - The page while speaking

    func testWordsAreOnThePageBeforeTheTakeStops() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.dictation.hasReader = true
        rig.recorder.heard = [speech(seconds: 3), quiet(seconds: 0.5)]
        await rig.engine.say("so this is the first part")

        await rig.dictation.start()
        for _ in 0..<200 where rig.dictation.live?.text.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(rig.dictation.live?.tentative, "So this is the first part")
        XCTAssertTrue(rig.dictation.isRecording, "and the person is still speaking")

        await rig.dictation.finish()
        XCTAssertNil(rig.dictation.live)
        XCTAssertEqual(rig.store.takes.last?.text, "So this is the first part")
        XCTAssertTrue(rig.dictation.drafts.isEmpty, "the draft is gone once the words are final")
    }

    /// The person falls silent, and stops the take: its words were written at
    /// that breath, and nobody waits for the same sound again.
    func testTheWordsAreThereWhenTheTakeStops() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.hasReader = true
        rig.recorder.heard = [speech(seconds: 3), quiet(seconds: 1)]
        await rig.engine.say("so this is the whole take")
        await rig.dictation.start()
        for _ in 0..<200 where rig.dictation.live?.text.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        await rig.engine.say("heard a second time")

        await rig.dictation.finish()

        XCTAssertEqual(rig.store.takes.last?.text, "So this is the whole take")
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 1)
    }

    func testALockedPhoneIsNotShownWords() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.recorder.heard = [speech(seconds: 3), quiet(seconds: 1)]

        await rig.dictation.start()
        try await Task.sleep(for: .milliseconds(100))
        let looks = await rig.engine.runs
        await rig.dictation.finish()

        XCTAssertEqual(looks, 0, "nothing is recognized just to be shown to nobody")
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    func testTheTimeOfEachWordIsKeptWithTheTake() async throws {
        let rig = await Rig(engine: TimedFakeEngine())
        defer { rig.clean() }

        await rig.dictation.start()
        await rig.dictation.finish()

        let take = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(take.text, "Hello there, world")
        XCTAssertEqual(rig.store.times(for: take.id).map(\.text), ["hello", "there,", "world"], "as the engine heard them")
        XCTAssertEqual(rig.store.times(for: take.id).map(\.start), [0, 0.5, 1])
    }

    // MARK: - The person's own words

    func testATaughtWordIsWrittenItsWayAndGivenToTheEngine() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("we deploy with century on monday")

        rig.dictation.learn([
            DictionaryReplacement(spoken: "century", written: "Sentry"),
            DictionaryReplacement(spoken: "kube", written: "Kubernetes", noAcousticBoost: true),
        ])
        await rig.dictation.start()
        await rig.dictation.finish()

        let replacements = [DictionaryReplacement(spoken: "century", written: "Sentry")]
        let text = try XCTUnwrap(rig.store.takes.last?.text)
        XCTAssertEqual(text, TextPipeline(replacements: replacements, mode: .prose)
            .run("we deploy with century on monday").output.text, "the Mac's pipeline, with the person's dictionary")
        XCTAssertTrue(text.contains("Sentry"), text)
        XCTAssertFalse(text.contains("century"), text)
        for _ in 0..<100 {
            if await rig.engine.vocabulary == ["Sentry"] { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let vocabulary = await rig.engine.vocabulary
        XCTAssertEqual(vocabulary, ["Sentry"], "the engine leans toward the taught spelling; text-only entries stay out")
    }

    /// Once a name stood in two dictations, the next one spells it the same
    /// way, also after the person changed their dictionary.
    func testANameKeepsTheSpellingItHadInTheTakes() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        for (said, written) in [
            ("Открой Bitrise сейчас.", "Bitrise"), ("Упал Bitrise ночью.", "Bitrise"), ("Сборка упала в битрайз.", "в Bitrise"),
        ] {
            await rig.engine.say(said)
            await rig.dictation.start()
            await rig.dictation.finish()
            let text = try XCTUnwrap(rig.store.takes.last?.text)
            XCTAssertTrue(text.contains(written), text)
            await rig.dictation.ownNamesFound()
            rig.dictation.learn([DictionaryReplacement(spoken: "century", written: "Sentry")])
        }
    }

    func testTheEngineLearnsWhichLanguagesThePersonWritesIn() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.dictation.expect(["en", "ru"])
        for _ in 0..<100 {
            if await rig.engine.languages == ["en", "ru"] { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let languages = await rig.engine.languages
        XCTAssertEqual(languages, ["en", "ru"])
        XCTAssertTrue(PersonLanguages.onThisPhone().allSatisfy { $0.count == 2 || $0.count == 3 })
    }

    func testWritingATakeAgainUsesWhatWasLearnedSinceAndLeavesTheClipboardAlone() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("we deploy with century")
        await rig.dictation.start()
        await rig.dictation.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        XCTAssertTrue(take.text.contains("century"), take.text)
        Clipboard.copy("something else")

        rig.dictation.learn([DictionaryReplacement(spoken: "century", written: "Sentry")])
        await rig.dictation.writeAgain(take.id)

        let again = try XCTUnwrap(rig.store.take(take.id)?.text)
        XCTAssertTrue(again.contains("Sentry"), again)
        XCTAssertFalse(again.contains("century"), again)
        XCTAssertEqual(UIPasteboard.general.string, "something else", "what the person copied since is theirs")
    }

    func testATakeThatCannotBeWrittenAgainKeepsItsWords() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        await rig.dictation.finish()
        let take = try XCTUnwrap(rig.store.takes.last)

        await rig.engine.fail(.inferenceFailed("boom"))
        await rig.dictation.writeAgain(take.id)

        XCTAssertEqual(rig.store.take(take.id), take, "nothing the person had is lost")
        XCTAssertEqual(rig.dictation.notice, .message("The dictation could not be written again. Its words are as they were."))
    }

    /// The second try can hear nothing: a new voice model, a quiet recording.
    /// That is no reason to take the words of the first.
    func testATakeWrittenAgainToNothingKeepsItsWords() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        await rig.dictation.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        let times = [TimedWord(text: "first", start: 0, end: 0.4), TimedWord(text: "take", start: 0.5, end: 1)]
        rig.store.setTimes(times, for: take.id)
        XCTAssertTrue(take.hasWords)

        await rig.engine.say("")
        await rig.dictation.writeAgain(take.id)

        XCTAssertEqual(rig.store.take(take.id), take)
        XCTAssertEqual(rig.store.times(for: take.id), times)
        XCTAssertEqual(rig.dictation.notice, .message("The dictation could not be written again. Its words are as they were."))
    }

    /// The app can be ended while a take is written again. It is tried once
    /// more at the next start, and has its old words whatever comes of that.
    func testAnInterruptedSecondTryKeepsTheWordsWhateverComesOfIt() async throws {
        for fails in [false, true] {
            let rig = await Rig()
            defer { rig.clean() }
            await rig.dictation.start()
            await rig.dictation.finish()
            let take = try XCTUnwrap(rig.store.takes.last)
            var interrupted = take
            interrupted.state = .writing
            rig.store.update(interrupted)

            if fails { await rig.engine.fail(.inferenceFailed("boom")) } else { await rig.engine.say("") }
            await rig.dictation.write(take.id)

            XCTAssertEqual(rig.store.take(take.id), take, fails ? "the engine failed" : "nothing was heard")
        }
    }

    // MARK: - Files, long imports, and sharing

    func testAnOpenedFileBeforeTheModelIsReadyWaitsAndWritesAutomatically() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        let file = rig.root.appending(path: "cold-launch.wav")
        try writeTone(to: file, seconds: 2)

        let queued = await rig.dictation.open(file: file)
        XCTAssertEqual(queued?.state, .writing, "cold-launch shares wait for the model rather than failing")

        await rig.dictation.modelBecameReady(at: rig.root)

        let id = try XCTUnwrap(queued?.id)
        XCTAssertEqual(rig.store.take(id)?.state, .written)
    }

    func testAnOpenedFileInInboxIsMovedWithoutLeavingACopy() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let inbox = rig.root.appending(path: "Documents/Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let incoming = inbox.appending(path: "voice.wav")
        try writeTone(to: incoming, seconds: 2)

        let take = await rig.dictation.open(file: incoming)

        XCTAssertEqual(take?.state, .written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path), "Inbox copy is moved instead of duplicated")
    }

    func testSharedPendingFilesAreStagedAtomicallyAndImported() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let container = rig.root.appending(path: "AppGroup", directoryHint: .isDirectory)
        // Extensionless WAV: SharedImports must sniff its header and infer `.wav`.
        let wav = rig.root.appending(path: "source.wav")
        try writeTone(to: wav, seconds: 2)
        let bare = rig.root.appending(path: "voice-note")
        try FileManager.default.copyItem(at: wav, to: bare)

        let staged = try SharedImports.stage(from: bare, container: container)
        XCTAssertEqual(staged.pathExtension, "wav")

        // A `.part` copy still in flight must be ignored by `listPending`.
        let pendingDir = try XCTUnwrap(SharedImports.pendingDirectory(container: container))
        let partial = pendingDir.appending(path: "in-flight.part")
        try Data("partial".utf8).write(to: partial)
        XCTAssertEqual(SharedImports.listPending(container: container).map(\.lastPathComponent), [staged.lastPathComponent])

        await rig.dictation.importPendingSharedFiles(container: container)

        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.takes.first?.state, .written)
        XCTAssertEqual(SharedImports.listPending(container: container), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
    }

    func testAFileSharedWhileAnotherIsWrittenIsWrittenToo() async throws {
        let engine = SharingEngine()
        let rig = await Rig(engine: engine)
        defer { rig.clean() }
        let container = rig.root.appending(path: "AppGroup", directoryHint: .isDirectory)
        let wav = rig.root.appending(path: "source.wav")
        try writeTone(to: wav, seconds: 2)
        try SharedImports.stage(from: wav, container: container)
        await engine.meanwhile { _ = try? SharedImports.stage(from: wav, container: container) }

        await rig.dictation.importPendingSharedFiles(container: container)

        XCTAssertEqual(rig.store.takes.map(\.state), [.written, .written])
        XCTAssertEqual(SharedImports.listPending(container: container), [])
    }

    func testOpeningAMultiTrackMovieSucceedsAndPlaysOnIOS() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let silentURL = rig.root.appending(path: "silent.m4a")
        let toneURL = rig.root.appending(path: "tone.m4a")
        let movURL = rig.root.appending(path: "clip.mov")

        func writeAAC(to url: URL, loud: Bool) throws {
            let aacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ]
            let pcmFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
            let frames: AVAudioFrameCount = 32_000
            let file = try AVAudioFile(forWriting: url, settings: aacSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frames))
            buf.frameLength = frames
            if loud {
                for index in 0..<Int(frames) {
                    buf.floatChannelData![0][index] = 0.25 * sin(Float(index) * 0.06)
                }
            }
            try file.write(from: buf)
        }

        try writeAAC(to: silentURL, loud: false)
        try writeAAC(to: toneURL, loud: true)

        let composition = AVMutableComposition()
        let a1 = try LocalAudioAsset.make(url: silentURL)
        let a2 = try LocalAudioAsset.make(url: toneURL)
        let tracks1 = try await a1.loadTracks(withMediaType: .audio)
        let tracks2 = try await a2.loadTracks(withMediaType: .audio)
        let t1 = try XCTUnwrap(tracks1.first)
        let t2 = try XCTUnwrap(tracks2.first)
        let d1 = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let d2 = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 16_000))
        try d1.insertTimeRange(range, of: t1, at: .zero)
        try d2.insertTimeRange(range, of: t2, at: .zero)

        let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await exporter.export(to: movURL, as: .mov)

        let take = await rig.dictation.open(file: movURL)
        XCTAssertEqual(take?.state, .written)
        XCTAssertEqual(take?.duration ?? 0, 2, accuracy: 0.25)

        let storedAudio = try XCTUnwrap(take.flatMap { rig.store.audioURL(for: $0) })
        let player = AudioPlayer()
        player.play(storedAudio, from: 0)
        XCTAssertTrue(player.isPlaying, "AudioPlayer falls back to AVPlayer for .mov containers")
        player.pause()
        XCTAssertFalse(player.isPlaying)
        player.stop()
        XCTAssertNil(player.position)
    }
}

/// While it writes the first file, something else happens.
private actor SharingEngine: ASREngineAdapting {
    private var event: (@Sendable () -> Void)?

    func meanwhile(_ event: @escaping @Sendable () -> Void) { self.event = event }
    func loadModels(from directory: URL) async throws {}
    func unload() async {}

    func transcribe(samples: [Float]) async throws -> ASRResult {
        event?()
        event = nil
        return ASRResult(text: "a note", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }
}
