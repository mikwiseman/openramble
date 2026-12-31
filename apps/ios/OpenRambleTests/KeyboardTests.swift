import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import UIKit
import XCTest
@testable import OpenRamble

/// The rules the dictation keyboard listens by.
final class PressRuleTests: XCTestCase {
    private let begin = ContinuousClock.now

    func testHoldingTheBlockSpeaksUntilItIsLetGo() {
        var rule = PressRule()
        XCTAssertEqual(rule.down(while: .idle, at: begin), .start)
        XCTAssertEqual(rule.up(at: begin + .seconds(3)), .finish, "let go after speaking: the words land")
    }

    func testAPressAndReleaseAtOnceListensUntilTheNextPress() {
        var rule = PressRule()
        XCTAssertEqual(rule.down(while: .idle, at: begin), .start)
        XCTAssertNil(rule.up(at: begin + .milliseconds(150)), "a tap keeps listening")
        XCTAssertEqual(rule.down(while: .listening, at: begin + .seconds(5)), .finish)
        XCTAssertNil(rule.up(at: begin + .seconds(6)), "letting go of the press that stopped it does nothing")
    }

    func testTheLineBetweenATapAndAHoldIsFourTenthsOfASecond() {
        var tap = PressRule()
        _ = tap.down(while: .idle, at: begin)
        XCTAssertNil(tap.up(at: begin + .milliseconds(399)))
        var hold = PressRule()
        _ = hold.down(while: .idle, at: begin)
        XCTAssertEqual(hold.up(at: begin + .milliseconds(400)), .finish)
    }

    func testAPressWhileTheWordsAreOnTheirWayDoesNothing() {
        var rule = PressRule()
        XCTAssertNil(rule.down(while: .writing, at: begin))
        XCTAssertNil(rule.up(at: begin + .seconds(2)))
    }
}

final class InsertionTests: XCTestCase {
    private let field = UUID()
    private var insertion: Insertion { Insertion(text: " Hello there. How are you?", field: field) }

    func testTheUndoKeyTakesBackWordsThatStillStandBeforeTheCursor() {
        XCTAssertTrue(insertion.stands(in: field, before: "Note: Hello there. How are you?"))
        XCTAssertTrue(insertion.stands(in: field, before: "How are you?"), "a field may say only the end of its text")
    }

    func testItLeavesAloneWhateverElseStandsThereNow() {
        XCTAssertFalse(insertion.stands(in: field, before: "Note: Hello there. How are you? Fine"), "more was typed")
        XCTAssertFalse(insertion.stands(in: field, before: "Note: Hello there. How are yo"), "some of it was deleted")
        XCTAssertFalse(insertion.stands(in: field, before: "Note:"), "the cursor moved")
        XCTAssertFalse(insertion.stands(in: field, before: ""), "the field was emptied")
        XCTAssertFalse(insertion.stands(in: field, before: nil))
        XCTAssertFalse(insertion.stands(in: UUID(), before: "Hello there. How are you?"), "another field")
    }
}

/// The keyboard was stopped by a field without a name: the system has none
/// while the keyboard loads or a field goes away.
final class TypingFieldTests: XCTestCase {
    private final class Proxy: NSObject {
        @objc var documentIdentifier: NSUUID?
    }

    func testAFieldWithoutANameDoesNotStopTheKeyboard() {
        let proxy = Proxy()
        XCTAssertNil(TypingField.name(of: proxy))
        let name = UUID()
        proxy.documentIdentifier = name as NSUUID
        XCTAssertEqual(TypingField.name(of: proxy), name)
        XCTAssertNil(TypingField.name(of: NSObject()))
    }
}

/// The words of a take stand in the field as they are heard, with the space
/// a person would have typed before them.
final class SpacingTests: XCTestCase {
    func testWordsAfterAWordAreSpacedFromIt() {
        XCTAssertEqual(Spacing.joined(after: "See you", words: "on Friday."), " on Friday.")
    }

    func testWordsAfterASpaceALineOrNothingStandAsTheyAre() {
        XCTAssertEqual(Spacing.joined(after: "See you ", words: "on Friday."), "on Friday.")
        XCTAssertEqual(Spacing.joined(after: "Dear Anna,\n", words: "thank you."), "thank you.")
        XCTAssertEqual(Spacing.joined(after: "", words: "Hello."), "Hello.")
        XCTAssertEqual(Spacing.joined(after: nil, words: "Hello."), "Hello.", "a field that says nothing before the cursor")
    }

    func testWordsThatBringTheirOwnSpaceGetNoOther() {
        XCTAssertEqual(Spacing.joined(after: "Hi", words: "\nThanks"), "\nThanks")
        XCTAssertEqual(Spacing.joined(after: "Hi", words: " there"), " there")
    }

    func testNoWordsAreNothing() {
        XCTAssertEqual(Spacing.joined(after: "Hi", words: ""), "", "no space is left behind for words that never came")
    }
}

final class KeyboardMemoryTests: XCTestCase {
    func testShorterPiecesKeepTheKeyboardInPlaceWithLimitedRoom() {
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 92 * 1_048_576), 20)
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 59 * 1_048_576), 8)
        XCTAssertNil(KeyboardMemory.maxSeconds(headroom: 59 * 1_048_576 - 1))
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 0), 20)
    }

    func testWarmModelCountsItsOwnMemoryWhenReassessingHeadroom() {
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 59 * 1_048_576, modelOpen: true), 20)
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 59 * 1_048_576 - 1, modelOpen: true), 8)
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 26 * 1_048_576, modelOpen: true), 8)
        XCTAssertNil(KeyboardMemory.maxSeconds(headroom: 26 * 1_048_576 - 1, modelOpen: true))
        XCTAssertEqual(KeyboardMemory.maxSeconds(headroom: 0, modelOpen: true), 20)
    }

    func testNeverSwitchAppsOrSilentlyBypassVoiceLock() {
        XCTAssertEqual(KeyboardStart(fullAccess: false, model: true, locked: false), .needsAccess)
        XCTAssertEqual(KeyboardStart(fullAccess: true, model: false, locked: true), .needsModel)
        XCTAssertEqual(KeyboardStart(fullAccess: true, model: true, locked: true), .confirmWithoutLock)
        XCTAssertEqual(KeyboardStart(fullAccess: true, model: true, locked: false), .inPlace)
        XCTAssertEqual(KeyboardStart(fullAccess: true, model: true, locked: nil), .confirmWithoutLock, "nobody knows")
    }

    func testTheEngineIsOpenedOnlyWithRoomForItsFullestMoment() {
        XCTAssertEqual(KeyboardMemory.needed, 92 * 1_048_576, "76 MB measured at twenty seconds, and 16 MB kept back")
        XCTAssertTrue(KeyboardMemory.fits(headroom: KeyboardMemory.needed))
        XCTAssertFalse(KeyboardMemory.fits(headroom: KeyboardMemory.needed - 1), "use smaller pieces instead")
        XCTAssertTrue(KeyboardMemory.fits(headroom: 0), "the Simulator keeps no count")
    }
}

/// Counts what the engine was handed.
private actor PieceCounter {
    private(set) var lengths: [Int] = []

    func hear(_ samples: [Float]) -> ASRResult {
        lengths.append(samples.count)
        return ASRResult(
            text: " piece \(lengths.count) ",
            words: [ASRResult.Word(text: "piece", start: 1, end: 1.5)],
            audioDuration: Double(samples.count) / 16_000, processingDuration: 0.5
        )
    }
}

final class StretchesTests: XCTestCase {
    func testShorterPiecesKeepEverySampleAndShiftWords() async throws {
        let samples = (0..<24 * 16_000).map { syllables($0) }
        let counter = PieceCounter()
        let result = try await Stretches.hear(samples, maxSeconds: 8, shouldYield: { false }) { part, _ in
            await counter.hear(part)
        }
        let lengths = await counter.lengths
        XCTAssertGreaterThan(lengths.count, 1)
        XCTAssertLessThanOrEqual(lengths.max() ?? .max, 8 * 16_000)
        XCTAssertEqual(lengths.reduce(0, +), samples.count)
        XCTAssertEqual(result.words.map(\.start), lengths.indices.map { 1 + Double(lengths.prefix($0).reduce(0,+)) / 16_000 })
    }

    func testTwentySecondsOrLessGoesToTheEngineWhole() async throws {
        let counter = PieceCounter()
        let samples = speech(seconds: 20)
        let heard = try await Stretches.hear(samples, shouldYield: { false }) { samples, _ in await counter.hear(samples) }
        let lengths = await counter.lengths
        XCTAssertEqual(lengths, [20 * 16_000])
        XCTAssertEqual(heard.text, " piece 1 ", "the engine's own answer, untouched")
    }

    func testLongerAudioReachesTheEngineInPiecesItHasRoomFor() async throws {
        let counter = PieceCounter()
        let samples = (0..<45 * 16_000).map { syllables($0) }
        let heard = try await Stretches.hear(samples, shouldYield: { false }) { samples, _ in await counter.hear(samples) }
        let lengths = await counter.lengths
        XCTAssertEqual(lengths.count, 3, "45 s is ceil(45 / 16) = 3 nearly equal pieces, as a file is cut")
        XCTAssertLessThanOrEqual(lengths.max() ?? .max, 20 * 16_000, "memory grows with what the engine holds at once")
        XCTAssertEqual(lengths.reduce(0, +), samples.count, "speech without a pause loses nothing between pieces")
        XCTAssertEqual(heard.text, "piece 1 piece 2 piece 3")
        XCTAssertEqual(heard.audioDuration, 45)
        XCTAssertEqual(heard.processingDuration, 1.5, accuracy: 0.001)
        // Each word a second into its piece, at its place in the whole take.
        let starts = heard.words.map(\.start)
        XCTAssertEqual(starts.count, 3)
        XCTAssertEqual(starts[0], 1, accuracy: 0.001)
        XCTAssertEqual(starts[1], 1 + Double(lengths[0]) / 16_000, accuracy: 0.001)
        XCTAssertEqual(starts[2], 1 + Double(lengths[0] + lengths[1]) / 16_000, accuracy: 0.001)
    }

    /// Noise whose loudness changes fifty times a second, as speech does. A
    /// steady tone reads as the room's own hum, and is cut differently.
    private func syllables(_ index: Int) -> Float {
        var state = UInt32(truncatingIfNeeded: index / 320) &* 2_654_435_761 &+ 1
        state = state &* 1_664_525 &+ 1_013_904_223
        let loudness = 0.4 + 1.2 * Float(state >> 8) / Float(1 << 24)
        var noise = UInt32(truncatingIfNeeded: index) &* 747_796_405 &+ 2_891_336_453
        noise ^= noise >> 13
        noise = noise &* 1_274_126_177
        return 0.1 * loudness * (Float(noise >> 8) / Float(1 << 23) - 1)
    }
}

final class AudioSinkTests: XCTestCase {
    func testSoundFromThePageIsBroughtToTheEnginesRate() async throws {
        let url = URL.temporaryDirectory.appending(path: "sink-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        let sink = try AudioSink(url: url, continuation: continuation)

        // Two seconds at 48 kHz in stretches of 4,096, as the page sends them.
        let first = tone(frames: 96_000, rate: 48_000)
        for start in stride(from: 0, to: first.count, by: 4_096) {
            try sink.receive(Array(first[start..<min(start + 4_096, first.count)]), rate: 48_000)
        }
        XCTAssertGreaterThan(ReedField.loudness(decibels: Double(sink.decibels)), 0.5, "a voice at this loudness bends the reeds")
        // Headphones go on: the page's rate changes in the middle of a take.
        let other = tone(frames: 44_100, rate: 44_100)
        try sink.receive(other, rate: 44_100)

        let frames = sink.close()
        XCTAssertEqual(Double(frames), 48_000, accuracy: 1_600, "three seconds at 16 kHz")
        var heard = 0
        for await samples in stream { heard += samples.count }
        XCTAssertEqual(heard, frames, "the page of words hears exactly what the file holds")
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertEqual(size, 44 + frames * 2)
    }

    /// A steady tone at the page's rate. Every step is typed, because the
    /// compiler on CI gives up on the same sum written as one expression.
    private func tone(frames: Int, rate: Float) -> [Float] {
        let step: Float = 2 * .pi * 440 / rate
        return (0..<frames).map { (index: Int) -> Float in
            let phase: Float = Float(index) * step
            return 0.3 * sin(phase)
        }
    }
}

@MainActor
final class KeyboardTakesTests: XCTestCase {
    private let recordedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func note(_ id: UUID, text: String = "Hello there.") -> KeyboardTakes.Note {
        KeyboardTakes.Note(
            id: id, recordedAt: recordedAt, duration: 2, text: text,
            heard: [TimedWord(text: "hello", start: 0, end: 0.4), TimedWord(text: "there", start: 0.5, end: 0.9)],
            writtenIn: 0.3
        )
    }

    private func age(_ url: URL, by seconds: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-seconds)], ofItemAtPath: url.path
        )
    }

    func testKeyboardReceivesSelectedAppearanceEvenWithRecentTakesHidden() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.dictation.showRecentDictationsOnKeyboard = false
        for choice in RambleAppearance.allCases {
            rig.defaults.set(choice.rawValue, forKey: RambleAppearance.key)
            rig.dictation.syncKeyboardSnapshot()
            let snapshot = KeyboardBridge.loadSnapshot(container: rig.group)
            XCTAssertEqual(snapshot.appearance, choice.rawValue)
            XCTAssertTrue(snapshot.recentTakes.isEmpty)
        }
    }

    func testATakeIsReadyOnceItHasItsWordsOrHasLainStill() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let written = UUID(), speaking = UUID(), cutOff = UUID()
        for id in [written, speaking, cutOff] {
            try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 1)
        }
        try KeyboardTakes.save(note(written), in: folder)
        try age(KeyboardTakes.audioURL(for: cutOff, in: folder), by: 60)

        let waiting = KeyboardTakes.waiting(in: folder)
        XCTAssertEqual(Set(waiting.map(\.id)), [written, cutOff], "a recording still growing is left to finish")
        XCTAssertEqual(waiting.first { $0.id == written }?.note, note(written))
        XCTAssertNil(waiting.first { $0.id == cutOff }?.note)

        KeyboardTakes.remove(written, in: folder)
        XCTAssertEqual(KeyboardTakes.waiting(in: folder).map(\.id), [cutOff])
    }

    func testAKeyboardTakeThatFinishesJustAfterOpeningHistoryArrivesWithoutReopening() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        await rig.dictation.importKeyboardTakes()
        XCTAssertNil(rig.store.take(id), "a growing file must stay with the keyboard")
        try KeyboardTakes.save(note(id), in: folder)
        for _ in 0..<30 where rig.store.take(id) == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(rig.store.take(id)?.text, "Hello there.")
    }

    func testATakeWrittenInTheKeyboardIsFiledWithItsWordsTimesAndRecording() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try KeyboardTakes.save(note(id), in: folder)

        await rig.dictation.importKeyboardTakes()

        let take = try XCTUnwrap(rig.store.take(id))
        XCTAssertEqual(take.text, "Hello there.")
        XCTAssertEqual(take.state, .written)
        XCTAssertEqual(take.recordedAt, recordedAt)
        XCTAssertEqual(take.duration, 2)
        XCTAssertEqual(take.writtenIn, 0.3)
        XCTAssertEqual(rig.store.times(for: id).map(\.text), ["hello", "there"], "playback lights the words")
        XCTAssertNotNil(rig.store.audioURL(for: take), "the recording is kept beside the words")
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [], "nothing is left behind")
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 0, "it was written once, in the keyboard")

        await rig.dictation.importKeyboardTakes()
        XCTAssertEqual(rig.store.takes.count, 1)
    }

    func testUnderNeverAKeyboardDictationIsNotKept() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.keepDictations = .never
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try KeyboardTakes.save(note(id), in: folder)
        KeyboardTakes.markLanded(id, in: folder)
        await rig.dictation.importKeyboardTakes()
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [])
        XCTAssertNil(rig.dictation.stageResult, "its words stand where the person was typing")
    }

    /// The keyboard closed, or the field changed, before the words were put
    /// in: they stand nowhere, so Ramble shows them, one after another.
    func testUnderNeverWordsThatNeverLandedAreShown() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .never
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        func leave(_ text: String) throws {
            let id = UUID()
            try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
            try KeyboardTakes.save(note(id, text: text), in: folder)
        }
        // One comes in as the person starts to speak, one while they do.
        try leave("The first.")
        await app.importKeyboardTakes()
        XCTAssertEqual(app.stageResult?.text, "The first.")
        await rig.engine.say("something else")
        await app.start()
        try leave("The second.")
        await app.importKeyboardTakes()
        await app.finish()
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [])

        XCTAssertEqual(app.stageResult?.text, "Something else")
        app.clearStageResult()
        XCTAssertEqual(app.stageResult?.text, "The first.")
        app.clearStageResult()
        XCTAssertEqual(app.stageResult?.text, "The second.")
        app.clearStageResult()
        XCTAssertNil(app.stageResult)
    }

    func testOnlyANoteThatIsStillThereIsMarkedAsLanded() throws {
        let container = URL.temporaryDirectory.appending(path: "landed-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: container) }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: container))
        let id = UUID()
        KeyboardTakes.markLanded(id, in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "the app has it already")

        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try KeyboardTakes.save(note(id), in: folder)
        XCTAssertNil(KeyboardTakes.waiting(in: folder).first?.note?.landed)
        KeyboardTakes.markLanded(id, in: folder)
        var landed = note(id)
        landed.landed = true
        XCTAssertEqual(KeyboardTakes.waiting(in: folder).first?.note, landed)
    }

    /// On a full disk the list cannot be saved. The dictation waits where it
    /// was, and arrives once there is room.
    func testAKeyboardDictationThatCannotBeSavedWaits() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try KeyboardTakes.save(note(id), in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.root.path)
        await rig.dictation.importKeyboardTakes()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.root.path)
        XCTAssertNil(rig.store.take(id))
        XCTAssertEqual(KeyboardTakes.waiting(in: folder).map(\.note), [note(id)])

        await rig.dictation.importKeyboardTakes()
        XCTAssertEqual(rig.store.take(id)?.text, "Hello there.")
        XCTAssertNotNil(rig.store.take(id).flatMap(rig.store.audioURL))
    }

    func testATakeWithNoWordsIsFiledAsSilence() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try KeyboardTakes.save(note(id, text: ""), in: folder)

        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(rig.store.take(id)?.state, .silent)
    }

    func testARecordingTheKeyboardCouldNotFinishIsWrittenByTheApp() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("um so this is uh the first take")
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let cutOff = UUID(), speaking = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: cutOff, in: folder), seconds: 2)
        try age(KeyboardTakes.audioURL(for: cutOff, in: folder), by: 60)
        try writeTone(to: KeyboardTakes.audioURL(for: speaking, in: folder), seconds: 2)

        await rig.dictation.importKeyboardTakes()

        let take = try XCTUnwrap(rig.store.take(cutOff))
        XCTAssertEqual(take.state, .written)
        XCTAssertEqual(take.text, TextPipeline(mode: .prose).run("um so this is uh the first take").output.text)
        XCTAssertNil(rig.store.take(speaking), "a take still being spoken stays with the keyboard")
        XCTAssertTrue(FileManager.default.fileExists(atPath: KeyboardTakes.audioURL(for: speaking, in: folder).path))
    }

    func testANoteThatComesAfterTheAppTookItsRecordingIsNotKept() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("um so this is uh the first take")
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try age(KeyboardTakes.audioURL(for: id, in: folder), by: 60)
        await rig.dictation.importKeyboardTakes()
        // The keyboard was put to sleep in the middle of writing, and woke
        // after the app had written the take itself.
        try KeyboardTakes.save(note(id), in: folder)

        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "no words are left lying")
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.take(id)?.text, TextPipeline(mode: .prose).run("um so this is uh the first take").output.text)
    }

    /// Delete all clears the keyboard inbox, drops stopped recordings even across
    /// delayed scans or a restart, and keeps a recording that kept growing after deletion.
    func testDeleteAllDropsStoppedKeyboardRecordingsAcrossDelayedScansAndRestartAndKeepsOpenOnes() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))

        // 1. A completed keyboard take in the inbox is offered and deleted immediately.
        let completedID = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: completedID, in: folder), seconds: 1)
        try KeyboardTakes.save(note(completedID, text: "Already done."), in: folder)
        XCTAssertTrue(app.hasSomethingToDelete)
        app.deleteAllTakes()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertFalse(app.hasSomethingToDelete)

        // 2. An unsettled stopped WAV without a note is dropped when the delayed scan runs.
        await app.start()
        await app.finish()
        let stoppedID = UUID()
        let stoppedAudio = KeyboardTakes.audioURL(for: stoppedID, in: folder)
        try writeTone(to: stoppedAudio, seconds: 1)
        await app.importKeyboardTakes()
        app.deleteAllTakes()
        try age(stoppedAudio, by: 60)
        for _ in 0 ..< 40 where FileManager.default.fileExists(atPath: stoppedAudio.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stoppedAudio.path), "delayed scan removes old stopped WAV")
        XCTAssertTrue(rig.store.takes.isEmpty)

        // 3. A recording that stopped before Delete all stays deleted even if its note arrives later.
        let lateNoteID = UUID()
        let lateNoteAudio = KeyboardTakes.audioURL(for: lateNoteID, in: folder)
        try writeTone(to: lateNoteAudio, seconds: 1)
        app.deleteAllTakes()
        try KeyboardTakes.save(note(lateNoteID, text: "Finished note after deletion."), in: folder)
        await app.importKeyboardTakes()
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        // 4. The deletion boundary survives a restart before the file settles.
        let restartID = UUID()
        let restartAudio = KeyboardTakes.audioURL(for: restartID, in: folder)
        try writeTone(to: restartAudio, seconds: 1)
        app.deleteAllTakes()
        try age(restartAudio, by: 60)
        let relaunched = Dictation(
            store: TakeStore(root: rig.root),
            writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)),
            recorder: FakeRecorder(),
            liveActivity: nil,
            defaults: rig.defaults,
            keyboardContainer: rig.group,
            shareExports: rig.shareExports,
            markdownExports: rig.markdownExports,
            autoCopy: { _ in }
        )
        await relaunched.importKeyboardTakes()
        XCTAssertTrue(relaunched.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        // 5. A genuinely open keyboard recording whose WAV keeps growing after Delete all is kept.
        let openID = UUID()
        let openAudio = KeyboardTakes.audioURL(for: openID, in: folder)
        try writeTone(to: openAudio, seconds: 1)
        app.deleteAllTakes()
        try writeTone(to: openAudio, seconds: 2)
        try KeyboardTakes.save(note(openID, text: "Still speaking."), in: folder)
        await app.importKeyboardTakes()
        XCTAssertEqual(rig.store.take(openID)?.text, "Still speaking.")
    }

    func testTheWordsThatGoBackToTheKeyboardAreTheOnesSpokenForIt() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        // An earlier take the keyboard could not finish is still waiting.
        let earlier = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: earlier, in: folder), seconds: 2)
        try age(KeyboardTakes.audioURL(for: earlier, in: folder), by: 60)

        // The red block opened the app, and the app finds the earlier take
        // while the new one is being spoken.
        await rig.engine.say("the earlier words")
        await rig.dictation.startForKeyboard()
        await rig.dictation.importKeyboardTakes()
        XCTAssertEqual(rig.store.take(earlier)?.state, .written)
        XCTAssertNil(
            KeyboardBridge.consumePendingInsertion(container: rig.group),
            "an earlier take is not what the person just said"
        )

        await rig.engine.say("the words for the keyboard")
        await rig.dictation.finish()
        XCTAssertEqual(
            KeyboardBridge.consumePendingInsertion(container: rig.group),
            TextPipeline(mode: .prose).run("the words for the keyboard").output.text
        )
    }

    func testATakeBeingAddedToIsNotSpokenForTheKeyboard() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.engine.say("the first part")
        await rig.dictation.start()
        await rig.dictation.finish()
        let take = try XCTUnwrap(rig.store.takes.last)

        // The person is adding to that take when the red block opens the app.
        await rig.engine.say("the second part")
        await rig.dictation.continueRecording(take.id)
        await rig.dictation.startForKeyboard()
        await rig.dictation.finish()
        XCTAssertNil(KeyboardBridge.consumePendingInsertion(container: rig.group))

        // Written again later, its words still go nowhere.
        await rig.dictation.writeAgain(take.id)
        XCTAssertNil(
            KeyboardBridge.consumePendingInsertion(container: rig.group),
            "a take that was added to was not spoken for the keyboard"
        )
    }

    func testAKeyboardTakeWrittenLaterLeavesTheClipboardAlone() async throws {
        // The app was closed: its model opens after the takes are brought in.
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        UIPasteboard.general.string = "something else"
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        try writeTone(to: KeyboardTakes.audioURL(for: id, in: folder), seconds: 2)
        try age(KeyboardTakes.audioURL(for: id, in: folder), by: 60)

        await rig.dictation.importKeyboardTakes()
        XCTAssertEqual(rig.store.take(id)?.state, .writing, "it waits for the model")
        await rig.dictation.modelBecameReady(at: rig.root)

        XCTAssertEqual(rig.store.take(id)?.state, .written)
        XCTAssertEqual(UIPasteboard.general.string, "something else", "what the person copied is theirs")
        XCTAssertNotEqual(rig.dictation.notice, .copied)
    }

    func testARecordingCutOffInTheMiddleOfASentenceIsWrittenToItsLastSound() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let id = UUID()
        let audio = KeyboardTakes.audioURL(for: id, in: folder)
        // The keyboard was ended while it listened: the file was never
        // finished, and its header still says one second.
        let writer = try WaveFileWriter(url: audio)
        for _ in 0..<6 { try writer.append([Int16](repeating: 4_000, count: 4_000)) }
        try age(audio, by: 60)

        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(rig.store.take(id)?.state, .written)
        XCTAssertEqual(rig.store.take(id)?.duration, 1.5, "all of what was said, not all but the last second")
        withExtendedLifetime(writer) {}
    }

    func testAKeyboardRequestCannotClaimAnExistingAppRecording() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.copiesEachTake = false
        await rig.engine.say("private app take")
        await rig.dictation.start()
        let id = try XCTUnwrap(rig.dictation.recordingID)
        await rig.dictation.startForKeyboard()
        await rig.dictation.finish()
        XCTAssertTrue(rig.store.take(id)?.hasWords == true)
        XCTAssertNil(KeyboardBridge.consumePendingInsertion(container: rig.group))
    }

    func testKeyboardRoundTripCarriesTheOriginalDocumentOnce() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.copiesEachTake = false
        let id = UUID()
        let request = KeyboardBridge.requestURL(for: id, container: rig.group)
        XCTAssertFalse(request.absoluteString.contains(id.uuidString))
        let field = try XCTUnwrap(KeyboardBridge.requestedField(for: request, container: rig.group))
        XCTAssertEqual(field, id)
        XCTAssertNil(KeyboardBridge.requestedField(for: request, container: rig.group))
        await rig.engine.say("one returned take")
        await rig.dictation.startForKeyboard(field: field)
        await rig.dictation.finish()
        let pending = try XCTUnwrap(KeyboardBridge.claimPendingInsertion(container: rig.group))
        XCTAssertEqual(pending.field, id)
        XCTAssertEqual(pending.text, rig.store.takes.last?.text)
        XCTAssertNil(KeyboardBridge.claimPendingInsertion(container: rig.group))
    }

    func testAStaleKeyboardRequestCannotBorrowAnotherDocument() {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let old = KeyboardBridge.requestURL(for: UUID(), now: now, container: root)
        let id = UUID()
        let latest = KeyboardBridge.requestURL(for: id, now: now, container: root)
        XCTAssertNil(KeyboardBridge.requestedField(for: old, container: root))
        XCTAssertEqual(KeyboardBridge.requestedField(for: latest, container: root), id)
        let stale = KeyboardBridge.requestURL(for: id, now: now.addingTimeInterval(-301), container: root)
        XCTAssertNil(KeyboardBridge.requestedField(for: stale, container: root))
        KeyboardBridge.writePendingInsertion("words", now: now.addingTimeInterval(60), container: root)
        XCTAssertNil(KeyboardBridge.claimPendingInsertion(now: now, container: root))
    }

    func testOnlyOneReaderClaimsAPendingTake() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 1...12 {
            let text = "Take \(i)"
            KeyboardBridge.writePendingInsertion(text, container: root)
            let deliveries = await withTaskGroup(of: String?.self) { group in
                for _ in 0..<8 {
                    group.addTask { KeyboardBridge.consumePendingInsertion(container: root) }
                }
                var results: [String] = []
                for await result in group {
                    if let result { results.append(result) }
                }
                return results
            }
            XCTAssertEqual(deliveries, [text])
        }
    }

    func testTheKeyboardReadsTheWordsTheAppSaved() throws {
        let container = URL.temporaryDirectory.appending(path: "words-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: container) }
        XCTAssertNil(KeyboardBridge.loadWords(container: container))
        let taught = [
            DictionaryReplacement(spoken: "century", written: "Sentry"),
            DictionaryReplacement(spoken: "kube", written: "Kubernetes", noAcousticBoost: true),
        ]
        KeyboardBridge.saveWords(try DictionaryTransfer.export(taught), container: container)

        let book = try DictionaryTransfer.readBundle(XCTUnwrap(KeyboardBridge.loadWords(container: container)))
        let polish = Polish(replacements: book.replacements, snippets: book.snippets)
        XCTAssertTrue(polish("we deploy with century on monday").contains("Sentry"))
        XCTAssertEqual(polish.vocabulary, ["Sentry"], "the engine leans toward taught spellings; text-only ones stay out")
    }
}

@MainActor
final class SharedModelTests: XCTestCase {
    func testAModelInstalledBeforeTheKeyboardCouldListenMovesToTheSharedFolder() throws {
        let manifest = try ModelManifest.bundled()
        let base = URL.temporaryDirectory.appending(path: "model-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let own = base.appending(path: "own", directoryHint: .isDirectory)
        let shared = try XCTUnwrap(SharedModel.root(container: base))
        let old = try ModelInstallLayout(manifest: manifest, root: own).modelDirectory
        let new = try ModelInstallLayout(manifest: manifest, root: shared).modelDirectory
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: old.appending(path: "model.gguf"))
        // What a move that did not finish left behind.
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: new.appending(path: "model.gguf"))

        XCTAssertEqual(ModelSetup.root(for: manifest, own: own, shared: shared), shared)

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "moved, not copied: the model is on the iPhone once")
        XCTAssertEqual(FileManager.default.contents(atPath: new.appending(path: "model.gguf").path), Data("weights".utf8))
        XCTAssertEqual(ModelSetup.root(for: manifest, own: own, shared: shared), shared, "a new install goes to the shared folder")
        XCTAssertEqual(ModelSetup.root(for: manifest, own: own, shared: nil), own, "without a shared container, as before")
    }
}
