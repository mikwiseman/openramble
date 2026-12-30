import Foundation
import XCTest
@testable import DictationCore

/// Voice 5.1 gives the person up together with somebody louder. The second one, told
/// whose voice it is, may still write the take, and never what only the other one said.
@MainActor
final class BlankTakeTests: XCTestCase {
    /// 80 ms each: likeness near and wide, loudness, voice.
    private nonisolated static func voice(
        his quarter: Float = 0.18, rest: Float = 0.02, loud: Float = -1, soft: Float = -1.5
    ) -> LeadingEarSource.Voice {
        .init(mark: [1], lock: (0..<40).flatMap { [0.1, $0 < 10 ? quarter : rest, $0 % 2 == 0 ? loud : soft, 1] as [Float] })
    }

    func testHeIsLookedForInTheQuarterThatIsMostLikeHim() {
        XCTAssertTrue(BlankTake.mayHoldThePerson(Self.voice()))
        XCTAssertFalse(BlankTake.mayHoldThePerson(Self.voice(his: 0.07)))
        // Over the whole take he would never be found.
        XCTAssertLessThan(TaughtEnglish.likeness(of: Self.voice()) ?? 1, 0.1)
    }

    func testAnEvenNoiseIsNobodyWhoTalks() {
        // Five decibels between the loud moments and the soft ones: a full room.
        XCTAssertFalse(BlankTake.mayHoldThePerson(Self.voice(loud: -1, soft: -1.25)))
        XCTAssertFalse(BlankTake.mayHoldThePerson(.init(mark: [1], lock: [])))
    }

    func testWhatIsWrittenWithoutTheLockTooIsTheOthers() {
        XCTAssertTrue(BlankTake.isThePersons("Put the milk away, please.", beside: "The train was late again."))
        XCTAssertTrue(BlankTake.isThePersons("Put the milk away, please.", beside: ""))
        XCTAssertFalse(BlankTake.isThePersons("The train was late again.", beside: "The train was late again, and the bus."))
        XCTAssertFalse(BlankTake.isThePersons("the train was", beside: "The train was late again!"))
        XCTAssertFalse(BlankTake.isThePersons("", beside: "The train was late again."))
    }

    func testAWhisperNobodyTaughtIsLessLikeHimThanHisVoice() {
        XCTAssertTrue(BlankTake.mayBeAWhisper(Self.voice(his: 0.3, loud: -1.5, soft: -1.8)))
        // His usual voice, somebody else, and an even noise are none.
        XCTAssertFalse(BlankTake.mayBeAWhisper(Self.voice(his: 0.55, loud: -1.5, soft: -1.8)))
        XCTAssertFalse(BlankTake.mayBeAWhisper(Self.voice(his: 0.19, loud: -1.5, soft: -1.8)))
        XCTAssertFalse(BlankTake.mayBeAWhisper(Self.voice(his: 0.3, loud: -1.5, soft: -1.7)))
    }

    private struct Scene {
        var first = ""
        var lock = BlankTakeTests.voice()
        var his: String? = "Put the milk away, please."
        var loudest: String? = "The train was late again."
        var isEnglishNext = true
        var readsWordless = false
        var mixed = true
        var isWhisperTaught = false, hasCleaner = true
        var cleanedIsBlank = false
    }

    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let scene: Scene
        init(_ scene: Scene) { self.scene = scene }
        let isOwnerValid = true, touchedRecognizer = false
        var readsWordlessTakes: Bool { scene.readsWordless }
        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func mix(_ samples: [Float]) async -> [Float]? { scene.mixed ? samples.map { $0 / 2 } : nil }
        func hearsOthers(_: [Float]) async -> Bool { true }
        func mixSoFar(_: Range<Int>) async -> [Float]? { nil }
        func halfCleaned(_: [Float]) async -> HalfCleanedTake? { nil }
        func cancel() {}
    }

    private func dictate(_ scene: Scene) async throws -> (inserted: [String], history: [String], readings: [String]) {
        let capture = FakeCapture(), inserter = FakeInserter(), notes = MeasurementBox<[String]>()
        let audio = Array(repeating: Float(0.5), count: 51_200)
        await capture.setBufferedSamples(audio)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw ASREngineError.modelsNotLoaded },
            transcribeSamples: { _ in
                .init(text: scene.first, words: [], audioDuration: 3.2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            readSamples: { _ in audio }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.expectsEnglish = scene.isEnglishNext
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .seconds(20) }
            if scene.isWhisperTaught { source.whisperVoice = { _ in scene.lock } }
            source.leadingEnglish = LeadingEnglishSource(voice: { samples in
                .init(mark: [samples[0]], lock: scene.lock.lock)
            }, hearAhead: { _, _ in }) { samples, _, person in
                if case let .known(voice) = person { XCTAssertEqual(voice.mark, [samples[0]]) }
                notes.set((notes.get() ?? []) + ["\(person == nil ? "loudest" : "his") \(samples[0])"])
                if scene.cleanedIsBlank, samples[0] == 0.25 { return "" }
                return person == nil ? scene.loudest : scene.his
            }
            return source
        }
        if scene.hasCleaner { controller.voiceCleaner = { VoiceCleanerSource { Cleaner(scene) } } }
        var history: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in history.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(controller.state, .idle)
        return await (inserter.insertedTexts, history, notes.get() ?? [])
    }

    func testHisWordsBesideSomebodyLouderAreWritten() async throws {
        for readsWordless in [false, true] {
            let take = try await dictate(Scene(readsWordless: readsWordless))
            XCTAssertEqual(take.inserted, ["Put the milk away, please."])
            XCTAssertEqual(take.history, take.inserted)
            XCTAssertEqual(take.readings, ["his 0.25", "loudest 0.5"])
        }
        let recorded = try await dictate(Scene(mixed: false))
        XCTAssertEqual(recorded.readings, ["his 0.5", "loudest 0.5"])
    }

    /// Alone he gives the same text with the Lock and without it, so nothing is compared.
    func testALoneWhisperIsReadAsItWasRecorded() async throws {
        let whisper = Self.voice(his: 0.3, loud: -1.5, soft: -1.8)
        let take = try await dictate(Scene(lock: whisper, loudest: "Put the milk away, please."))
        XCTAssertEqual(take.inserted, ["Put the milk away, please."])
        XCTAssertEqual(take.readings, ["his 0.5"])
        let uncleaned = try await dictate(Scene(lock: whisper, hasCleaner: false))
        XCTAssertEqual(uncleaned.inserted, take.inserted)
        // Who has taught Ramble his whisper goes the way of `WhisperMode`.
        let taught = try await dictate(Scene(lock: whisper, isWhisperTaught: true))
        XCTAssertEqual(taught.inserted, [])
        XCTAssertEqual(taught.readings, [])
    }

    func testOneWordAfterTwoBlankReadingsNeedsAnOwnersVoice() async throws {
        let weak = Self.voice(his: 0.31)
        let unconfirmed = try await dictate(Scene(lock: weak, his: "Stop!", loudest: ""))
        XCTAssertEqual(unconfirmed.inserted, [])
        XCTAssertEqual(unconfirmed.history, [""])

        let owner = try await dictate(Scene(lock: Self.voice(his: 0.44), his: "Stop!", loudest: ""))
        XCTAssertEqual(owner.inserted, ["Stop!"])
        let phrase = try await dictate(Scene(lock: weak, his: "Stop here.", loudest: ""))
        XCTAssertEqual(phrase.inserted, ["Stop here."])
        let overlap = try await dictate(Scene(lock: weak, his: "Stop!", loudest: "My train leaves at six."))
        XCTAssertEqual(overlap.inserted, ["Stop!"])
    }

    func testAnUnconfirmedWordCannotReenterAsAnUntaughtWhisper() async throws {
        // In a mixed take the first reader and the isolated track are empty.
        // The unseparated retry alone hears a word, with weak owner evidence.
        let mixed = Self.voice(his: 0.31)
        let weak = try await dictate(Scene(lock: mixed, his: "Stop!", cleanedIsBlank: true))
        XCTAssertEqual(weak.readings, ["his 0.25", "his 0.5"])
        XCTAssertEqual(weak.inserted, [])
        XCTAssertEqual(weak.history, [""])

        let owner = try await dictate(Scene(lock: Self.voice(his: 0.44), his: "Stop!", cleanedIsBlank: true))
        XCTAssertEqual(owner.inserted, ["Stop!"])
        let whisper = Self.voice(his: 0.31, loud: -1.5, soft: -1.8)
        let alone = try await dictate(Scene(lock: whisper, his: "Stop!", cleanedIsBlank: true))
        XCTAssertEqual(alone.inserted, ["Stop!"])
        let more = try await dictate(Scene(lock: mixed, his: "Stop here.", cleanedIsBlank: true))
        XCTAssertEqual(more.inserted, ["Stop here."])
    }

    func testWhereOnlyTheOtherOneSpokeNothingIsWritten() async throws {
        let take = try await dictate(Scene(his: "The train was late again."))
        XCTAssertEqual(take.inserted, [])
        XCTAssertEqual(take.history, [""])
    }

    func testNobodyIsAskedWhereHeIsNotThereOrDictatesInAnotherLanguage() async throws {
        for scene in [Scene(lock: Self.voice(his: 0.06)), Scene(lock: Self.voice(soft: -1.1)), Scene(isEnglishNext: false),
                      Scene(hasCleaner: false)] {
            let take = try await dictate(scene)
            XCTAssertEqual(take.inserted, [])
            XCTAssertEqual(take.readings, [])
        }
    }

    func testAReadingThatFailsWritesNothing() async throws {
        for scene in [Scene(his: nil), Scene(his: ""), Scene(loudest: nil)] {
            let take = try await dictate(scene)
            XCTAssertEqual(take.inserted, [])
        }
    }
}
