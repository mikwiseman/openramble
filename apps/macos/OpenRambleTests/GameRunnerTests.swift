import AVFoundation
import AppKit
import CoreAudio
import DictationAudio
import DictationCore
import Foundation
import LocalASR
import RambleCore
import XCTest
import os

/// Tests for "Reed aloud": bundled noise loops, 800-sample framing, page
/// capture and writing, goose comparison, story progression, and every promise
/// in `BEHAVIOUR.md`. No test opens a real microphone or loudspeaker.
@MainActor
final class GameRunnerTests: XCTestCase {
    private struct WaitTimeout: Error {}

    private var harness: AppHarness!
    private var previousLanguage: AppLanguage = .english

    override func setUp() async throws {
        previousLanguage = L10n.shared.language
        L10n.shared.language = .english
        harness = try AppHarness()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
    }

    override func tearDown() async throws {
        L10n.shared.language = previousLanguage
        harness.tearDown()
    }

    // MARK: - Bundled loops and trim

    func testAllGuestLoopsAreBundledWithExactSeamlessLength() {
        for guest in GameSound.guests {
            let expected = GameSound.expectedFrames(for: guest)
            for language in [AppLanguage.english, .russian] {
                let samples = GameSound.loop(for: guest, language: language)
                XCTAssertEqual(samples.count, expected, "\(guest) (\(language))")
                let sumSq = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
                let rms = (sumSq / Double(max(samples.count, 1))).squareRoot()
                XCTAssertGreaterThan(rms, 0.05, "\(guest) (\(language)) must not be silent")
            }
        }
        let enNeighbours = GameSound.loop(for: .neighbours, language: .english)
        let ruNeighbours = GameSound.loop(for: .neighbours, language: .russian)
        XCTAssertNotEqual(enNeighbours.prefix(4_096), ruNeighbours.prefix(4_096))
        XCTAssertEqual(GameSound.resourceName(for: .neighbours, language: .russian), "game-talk-ru")
        XCTAssertEqual(GameSound.resourceName(for: .neighbours, language: .english), "game-talk-en")
        XCTAssertEqual(GameSound.resourceName(for: .neighbours, language: .german), "game-talk-en")
    }

    func testTrimDropsFirst1024PrimingSamplesWhenExtraAreDecoded() {
        let total = 576_000 + 2_048
        let raw = (0..<total).map { Float($0) }
        let trimmed = GameSound.trim(raw, expected: 576_000)
        XCTAssertEqual(trimmed.count, 576_000)
        XCTAssertEqual(trimmed.first, 1_024)
        XCTAssertEqual(trimmed.last, Float(1_024 + 576_000 - 1))

        let exact = Array(raw.prefix(576_000))
        XCTAssertEqual(GameSound.trim(exact, expected: 576_000), exact)
    }

    func testMeasureFrameComputesDecibelsAndClippedFraction() {
        let silent = [Float](repeating: 0, count: GameRunner.frameSamples)
        let silentMeasure = GameRunner.measureFrame(silent)
        XCTAssertEqual(silentMeasure.level, -120, accuracy: 0.001)
        XCTAssertEqual(silentMeasure.clipped, 0, accuracy: 0.0001)

        var mixed = [Float](repeating: 0.1, count: GameRunner.frameSamples)
        for index in 0..<8 {
            mixed[index] = index % 2 == 0 ? 0.999 : -1.0
        }
        let measure = GameRunner.measureFrame(mixed)
        XCTAssertEqual(measure.clipped, 8.0 / Double(GameRunner.frameSamples), accuracy: 0.0001)
        let expectedPower = (4.0 * 1.0 + 4.0 * 0.999 * 0.999 + 792.0 * 0.01) / 800.0
        XCTAssertEqual(measure.level, 10 * log10(expectedPower), accuracy: 0.01)
    }

    // MARK: - 800-sample framing, writing, and raw vs pipeline text

    func testFramesAdvanceOnlyEvery800SamplesAndWrittenUsesRawTextBeforePipeline() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        let recognizer = ScriptedGameRecognizer()
        // Raw recognizer output has "nineteen"; pipeline would turn it into "19".
        recognizer.rawWithVoice = { _ in "nineteen birds on the roof" }
        recognizer.cleanText = { $0.replacingOccurrences(of: "nineteen", with: "19") }

        let story = FfiStory(id: "s0", title: "Short", pages: ["Nineteen birds on the roof."])
        let runner = GameRunner(
            language: .english,
            stories: [story],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertEqual(mic.startCount, 1)

        // Fewer than 800 samples must not advance the room timer at all.
        mic.emit(Array(repeating: Float(0.001), count: 799))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(runner.consumedFrameCount, 0)
        XCTAssertEqual(runner.view?.scene, .room)

        // Complete the first frame and feed the remaining 41 room frames (8 settle + 34 hear = 42 total).
        mic.emit([0.001])
        try await emitFrames(41, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        XCTAssertEqual(runner.view?.page, 0)

        // Read enough speech in uneven chunks (300 + 500 = 800 samples) to pass 60% of 27 chars (>= 24 frames).
        let targetFrames = runner.consumedFrameCount + Self.speechFramesNeeded(for: story.pages[0])
        for _ in 0..<Self.speechFramesNeeded(for: story.pages[0]) {
            mic.emit(Array(repeating: Float(0.1), count: 300))
            mic.emit(Array(repeating: Float(0.1), count: 500))
        }
        try await wait { runner.consumedFrameCount >= targetFrames }
        runner.say(.next)

        // Wait until the page is written with raw recognizer text.
        try await wait { runner.view?.lines.first?.understood != nil }
        let bits = try XCTUnwrap(runner.view?.lines.first?.understood)
        XCTAssertEqual(bits, [true, true, true, true, true], "raw 'nineteen' must match before pipeline turns it into '19'")
        XCTAssertEqual(recognizer.cleanCalls, 0, "kept page writing must not pass through the pipeline")
    }

    func testHaltDuringScoringSurvivesPublicationAndResumesOnNextPage() async throws {
        let mic = FakeGameMicrophone()
        let recognizer = ScriptedGameRecognizer()
        let pages = ["One two three four.", "Five six seven eight."]
        recognizer.rawWithVoice = { _ in pages[0] }
        let runner = GameRunner(
            language: .english, stories: [FfiStory(id: "pair", title: "Pair", pages: pages)],
            defaults: harness.defaults, makeMicrophone: { _ in mic }, output: FakeGameNoiseOutput(),
            recognizer: recognizer, requestMicrophoneAccess: { Task { true } }, streamStallTimeout: nil
        )
        let scoring = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); runner.leave() }
        let score = runner.scorePage
        runner.scorePage = { game, event in
            let effects = score(game, event)
            scoring.withLock { $0 = true }
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
            return effects
        }

        try await readFirstPage(runner, into: mic)
        try await awaitEvent { scoring.withLock { $0 } }
        runner.interrupt()
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertNil(runner.view?.lines.first?.understood)
        release.signal()
        try await awaitEvent { runner.writing == 0 }
        XCTAssertEqual(runner.view?.lines.first?.understood, [true, true, true, true])
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(runner.view?.page, 1)

        runner.say(.resume)
        try await awaitEvent { !runner.isStarting }
        XCTAssertEqual(runner.view?.scene, .page)
        XCTAssertEqual(runner.view?.page, 1)
        XCTAssertEqual(mic.startCount, 2)
    }

    func testKeyAndNewRunDoNotWaitForPageAlignment() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        let recognizer = ScriptedGameRecognizer()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { recognizer }
        state.gameStreamStallTimeout = nil
        let runner = try XCTUnwrap(state.game)
        let page = runner.stories[0].pages[0]
        recognizer.rawWithVoice = { _ in page }
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let score = runner.scorePage
        runner.scorePage = { game, event in
            XCTAssertFalse(Thread.isMainThread)
            let effects = score(game, event)
            entered.withLock { $0 = true }
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return effects
        }
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await emitFrames(Self.speechFramesNeeded(for: page), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { entered.withLock { $0 } }
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        mic.emit(Self.frame(amplitude: 0.1))
        harness.monitor.onPress?()
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertNil(runner.view?.lines.first?.understood, "the worker has not returned this score")
        XCTAssertEqual(output.currentPlayed(), -120)
        try await wait { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        runner.leave()
        runner.scorePage = score
        recognizer.rawWithVoice = { _ in "" }
        runner.begin()
        try await wait { runner.view?.scene == .room }
        release.signal()
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await emitFrames(Self.speechFramesNeeded(for: page), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { runner.view?.lines.first?.understood != nil }
        XCTAssertEqual(runner.writing, 0)
        XCTAssertEqual(runner.view?.lines.count, 1)
        XCTAssertFalse(try XCTUnwrap(runner.view?.lines.first?.understood).contains(true))
        runner.leave()
    }

    func testFailedRecognitionSendsNilWordsAndContinues() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        let recognizer = ScriptedGameRecognizer()
        recognizer.rawWithVoice = { _ in nil }

        let story = FfiStory(id: "s0", title: "One", pages: ["Hello world from the reed."])
        let runner = GameRunner(
            language: .english,
            stories: [story],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: story.pages[0]), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)

        // Drive through Done to Over.
        for _ in 0..<40 {
            if runner.view?.scene == .over { break }
            try await emitFrames(1, amplitude: 0.001, to: mic, runner: runner)
        }
        try await wait { runner.view?.scene == .over && runner.writing == 0 }
        XCTAssertNil(runner.view?.lines.first?.understood)
        XCTAssertEqual(runner.outcome?.unwritten, 1)
    }

    func testSequentialWritingQueueAndAbandonedStoryBelongsToNobody() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        let recognizer = BlockingGameRecognizer()

        let stories = [
            FfiStory(id: "s0", title: "First", pages: ["One two three four.", "Five six seven eight."]),
            FfiStory(id: "s1", title: "Second", pages: ["Alpha beta gamma delta."]),
        ]
        let runner = GameRunner(
            language: .english,
            stories: stories,
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: stories[0].pages[0]), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { runner.writing == 1 && recognizer.inFlight == 1 }

        // Advance past Done (max 30 frames) to page 1 and keep it while page 0 is still blocked.
        for _ in 0..<35 {
            if runner.view?.scene == .page && runner.view?.page == 1 { break }
            try await emitFrames(1, amplitude: 0.001, to: mic, runner: runner)
        }
        try await wait { runner.view?.scene == .page && runner.view?.page == 1 }
        try await emitFrames(Self.speechFramesNeeded(for: stories[0].pages[1]), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { runner.writing == 2 }
        XCTAssertEqual(recognizer.inFlight, 1, "kept pages are written one after another, never concurrently")
        XCTAssertEqual(recognizer.maxConcurrent, 1)

        // While page 0 is still recognizing and page 1 is queued behind it, leave
        // the story and release the old recognition: it must belong to nobody.
        runner.leave()
        XCTAssertNil(runner.view)
        XCTAssertEqual(runner.writing, 0)
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)

        recognizer.releaseAll(with: "one two three four")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(runner.view)
        XCTAssertEqual(runner.writing, 0)
        XCTAssertEqual(recognizer.totalCalls, 1, "queued page from left story is never sent to recognizer")
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
    }

    /// The sound of a page goes as soon as its words are there, not only when
    /// the game is left.
    func testTheSoundOfAPageIsGoneOnceItIsWritten() async throws {
        let mic = FakeGameMicrophone()
        let recognizer = BlockingGameRecognizer()
        let story = FfiStory(id: "s0", title: "One", pages: ["One two three four.", "Five six seven eight."])
        let runner = GameRunner(
            language: .english,
            stories: [story],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: FakeGameNoiseOutput(),
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: story.pages[0]), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { recognizer.inFlight == 1 }
        XCTAssertGreaterThan(runner.retainedAudioSampleCount, 0, "what is being written counts too")

        recognizer.releaseAll(with: "one two three four")
        try await wait { runner.view?.lines.first?.understood != nil }
        try await wait { runner.retainedAudioSampleCount == 0 }
        XCTAssertNotNil(runner.view, "the story goes on")
        runner.leave()
    }

    // MARK: - Full story, overTheGoose, next-story preference, no output device

    func testFullStoryAdvancesPreferenceAndOverTheGoosePicksBestGoosePage() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -17)
        let recognizer = ScriptedGameRecognizer()
        let stories = gameStories(language: "en")
        XCTAssertGreaterThanOrEqual(stories.count, 2)
        let firstPages = stories[0].pages

        // On the two goose pages (indices 10 and 11), page 11 gets all words
        // understood while page 10 gets only one word.
        let keptCounter = OSAllocatedUnfairLock(initialState: 0)
        recognizer.rawWithVoice = { samples in
            let index = keptCounter.withLock { count -> Int in
                defer { count += 1 }
                return count
            }
            if index == 10 {
                return firstPages[10].split(separator: " ").first.map(String.init) ?? ""
            }
            if index < firstPages.count {
                return firstPages[index]
            }
            return "goose fallback \(samples.count)"
        }
        recognizer.rawWithoutVoice = { _ in "honk honk stranger words" }
        recognizer.cleanText = {
            XCTAssertFalse(Thread.isMainThread)
            return "CLEAN:\($0)"
        }

        let runner = GameRunner(
            language: .english,
            stories: stories,
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        XCTAssertEqual(runner.story, 0)
        XCTAssertEqual(harness.defaults.integer(forKey: GameRunner.nextStoryPreferenceKey), 0)

        runner.begin()
        try await playToEnd(runner: runner, mic: mic, output: output, pages: firstPages)
        try await wait { runner.view?.scene == .over && runner.writing == 0 }

        // Next story index persisted once the story was read to its end.
        XCTAssertEqual(harness.defaults.integer(forKey: GameRunner.nextStoryPreferenceKey), 1)
        XCTAssertEqual(runner.outcome?.unwritten, 0)
        try await wait { mic.stopCount == 1 }
        XCTAssertEqual(mic.stopCount, 1, "microphone closes when the story ends")

        // overTheGoose chooses page 11 (more understood words) and runs pipeline on both.
        let goose = await runner.overTheGoose()
        XCTAssertEqual(
            goose,
            GooseTexts(withVoice: "CLEAN:\(firstPages[11])", without: "CLEAN:honk honk stranger words")
        )
        XCTAssertEqual(recognizer.withoutVoiceCalls, 2, "each goose page that went better than the last")
        XCTAssertEqual(runner.retainedAudioSampleCount, 0, "the end needs no sound")

        // Asked again, the answer is the same and nothing is written anew.
        let again = await runner.overTheGoose()
        XCTAssertEqual(again, goose)
        XCTAssertEqual(recognizer.withoutVoiceCalls, 2)

        // Leaving lands on the saved next story.
        runner.leave()
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertEqual(runner.story, 1)
        XCTAssertEqual(output.stopCount, 1)
    }

    /// Finding 9: if the UI calls `overTheGoose()` after the 10-second counting
    /// timeout while page 11 is still being written, `overTheGoose()` must wait
    /// for pending writes rather than permanently picking page 10 or starting a
    /// duplicate concurrent with-voice decode.
    func testOverTheGooseWaitsForPendingWritesBeforeSelectingWinner() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -17)
        let stories = gameStories(language: "en")
        let firstPages = stories[0].pages
        let recognizer = SelectiveBlockingGameRecognizer(holdWithVoiceIndex: 11)
        recognizer.scriptWithVoice = { index in
            if index == 10 {
                return firstPages[10].split(separator: " ").first.map(String.init) ?? ""
            }
            return index < firstPages.count ? firstPages[index] : ""
        }
        recognizer.rawWithoutVoice = { _ in "honk honk" }
        recognizer.cleanText = { "CLEAN:\($0)" }

        let runner = GameRunner(
            language: .english,
            stories: stories,
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await playToEnd(runner: runner, mic: mic, output: output, pages: firstPages)
        try await wait { runner.view?.scene == .over && runner.writing == 1 && recognizer.isHeld }

        // Ask for `overTheGoose()` while page 11 is still writing (as after 10 s timeout).
        let gooseTask = Task { @MainActor in
            await runner.overTheGoose()
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(recognizer.maxConcurrent, 1, "overTheGoose must not start overlapping recognition")
        XCTAssertEqual(recognizer.withoutVoiceCalls, 1, "page 10 was the best so far")

        // Release page 11 with all words understood: page 11 must win over page 10.
        recognizer.releaseHeld(with: firstPages[11])
        let goose = await gooseTask.value
        XCTAssertEqual(
            goose,
            GooseTexts(withVoice: "CLEAN:\(firstPages[11])", without: "CLEAN:honk honk")
        )
        XCTAssertEqual(recognizer.maxConcurrent, 1)
        runner.leave()
    }

    func testLastGoosePassOwnsThePageUntilItFinishes() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -17)
        let pages = gameStories(language: "en")[0].pages
        let recognizer = SelectiveBlockingGameRecognizer(holdWithVoiceIndex: -1)
        recognizer.holdWithoutVoiceIndex = 1
        recognizer.scriptWithVoice = { $0 == 10 ? "" : pages[$0] }
        recognizer.rawWithoutVoice = { _ in "the earlier page" }
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic },
            output: output, recognizer: recognizer, requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        runner.begin()
        try await playToEnd(runner: runner, mic: mic, output: output, pages: pages)
        try await wait { recognizer.isHeld }
        XCTAssertGreaterThan(runner.retainedAudioSampleCount, 0)
        XCTAssertEqual(runner.writing, 1)
        XCTAssertNil(runner.view?.lines.last?.understood)
        recognizer.releaseHeld(with: nil)
        try await wait { runner.view?.lines.last?.understood != nil }
        XCTAssertEqual(runner.writing, 0)
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        let comparison = await runner.overTheGoose()
        XCTAssertNil(comparison, "failure on the winner must not show a different page")
        runner.leave()
    }

    /// Finding 14: short two-page story reaches `.over` cleanly and returns `nil` for `overTheGoose`.
    func testOverTheGooseIsNilWithoutAGoosePage() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -120)
        let recognizer = ScriptedGameRecognizer()
        recognizer.rawWithVoice = { _ in "hello world today" }
        recognizer.rawWithoutVoice = { _ in "hello" }

        // Two short quiet pages never reach the goose.
        let short = FfiStory(id: "short", title: "Short", pages: ["Hello world.", "Hello world."])
        let runner = GameRunner(
            language: .english,
            stories: [short],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await playToEnd(runner: runner, mic: mic, output: output, pages: short.pages)
        try await wait { runner.view?.scene == .over && runner.writing == 0 }

        let goose = await runner.overTheGoose()
        XCTAssertNil(goose)
        XCTAssertEqual(recognizer.withoutVoiceCalls, 0)
    }

    func testNoOutputDeviceReportsMinus120AndReachesMissingScene() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -120)
        let recognizer = ScriptedGameRecognizer()
        let stories = gameStories(language: "en")
        let pages = stories[0].pages
        recognizer.rawWithVoice = { _ in "some words" }

        let runner = GameRunner(
            language: .english,
            stories: stories,
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )

        runner.begin()
        try await wait { runner.view?.scene == .room }

        var pageSpeechFrames = 0
        var lastPage: UInt32?
        for _ in 0..<2_000 {
            guard let view = runner.view else { break }
            if case .missing(.radio) = view.scene { break }
            let reads = shouldSpeak(for: view, pages: pages, pageSpeechFrames: &pageSpeechFrames, lastPage: &lastPage)
            try await emitFrames(1, amplitude: reads ? 0.1 : 0.001, to: mic, runner: runner)
        }

        try await wait {
            if case .missing(.radio) = runner.view?.scene { return true }
            return false
        }
    }

    // MARK: - AppState eligibility and every BEHAVIOUR.md promise

    func testAppStateGameExistsOnlyWhenDoorIsAllowed() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertNil(state.game)

        installReadyVoice(on: state)
        let englishGame = try XCTUnwrap(state.game)
        XCTAssertEqual(englishGame.language, .english)
        XCTAssertEqual(englishGame.stories.count, 6)
        XCTAssertTrue(state.game === englishGame, "same runner while language and eligibility hold")

        L10n.shared.language = .russian
        let russianGame = try XCTUnwrap(state.game)
        XCTAssertEqual(russianGame.language, .russian)
        XCTAssertFalse(russianGame === englishGame)

        L10n.shared.language = .german
        XCTAssertNil(state.game, "unsupported language hides the door")

        L10n.shared.language = .english
        XCTAssertNotNil(state.game)

        state.resetVoiceLockProfile()
        XCTAssertNil(state.game, "forgetting voice hides the door")
    }

    /// Finding 12 & privacy promise: playing even from a cold engine writes nothing
    /// to History, stats, dictionary, clipboard, diagnostics log, or disk.
    func testGameLeavesHistoryStatsDictionaryClipboardLogsAndDiskUntouchedEvenWithColdEngine() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        harness.recognizer = fakeRecognizer
        let state = harness.makeState()
        // Wait for launch readiness monitoring and initial warmup to finish cleanly.
        try await wait {
            state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine
                && fakeRecognizer.hasReadinessObserver
        }
        let preparesBefore = fakeRecognizer.prepareCalls

        // Unload so the engine is genuinely cold before the game runs.
        await fakeRecognizer.unload()
        try await wait { !state.isEngineReady && !state.isPreparingEngine }
        try await Task.sleep(for: .milliseconds(20))

        installReadyVoice(on: state)
        state.gameSpeakerConditioning = { _ in
            SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -120)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }

        let historyBefore = state.history
        let statsBefore = state.rambleStats
        let dictionaryBefore = state.replacements
        let snippetsBefore = state.snippets
        let clipboardBefore = harness.copied
        state.diagnostics.flush()
        let logsBefore = state.diagnostics.snapshot().data
        let filesBefore = allFiles(under: harness.root)

        let runner = try XCTUnwrap(state.game)
        let firstPage = runner.stories[0].pages[0]
        fakeRecognizer.scriptedWithVoiceText = firstPage

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { runner.writing == 0 && runner.view?.lines.first?.understood != nil }

        XCTAssertEqual(fakeRecognizer.prepareCalls, preparesBefore + 1, "cold engine was prepared for game")
        XCTAssertTrue(state.isEngineReady)
        runner.leave()
        XCTAssertEqual(runner.retainedAudioSampleCount, 0, "sound is gone after leave()")

        state.diagnostics.flush()
        let logsAfter = state.diagnostics.snapshot().data
        let filesAfter = allFiles(under: harness.root)

        XCTAssertEqual(state.history, historyBefore)
        XCTAssertEqual(state.rambleStats, statsBefore)
        XCTAssertEqual(state.replacements, dictionaryBefore)
        XCTAssertEqual(state.snippets, snippetsBefore)
        XCTAssertEqual(harness.copied, clipboardBefore)
        XCTAssertEqual(logsAfter, logsBefore, "game writes nothing to diagnostics log even on cold warmup")
        XCTAssertFalse(String(decoding: logsAfter, as: UTF8.self).contains("goose"))
        XCTAssertEqual(filesAfter, filesBefore, "no audio or extra file is written to disk")
    }

    /// Findings 3 & 15: pressing dictation while an audible guest plays halts the
    /// game, silences delivered noise within 0.3 s on the clock, and captures
    /// the first dictation samples cleanly; also checks halting during `.over`'s
    /// 1.2 s end fade.
    func testDictationKeyHaltsAudibleGuestAndOverFadeWithin0_3sAndKeepsFirstWords() async throws {
        let dictationRecognizer = ConditioningRecognizer()
        dictationRecognizer.scriptedWithoutVoiceText = "First spoken words."
        harness.recognizer = dictationRecognizer
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        let output = ClockedFakeGameNoiseOutput(played: -17)
        let recognizer = ScriptedGameRecognizer()
        let stories = gameStories(language: "en")
        let pages = stories[0].pages
        recognizer.rawWithVoice = { _ in "words" }
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { recognizer }

        // Put distinct ordinary-voice opening samples in dictation's capture so we
        // verify the dictation recording ran and delivered its first samples intact.
        let openingSamples = Self.toneFrame(amplitude: 0.2, frameIndex: 0)
            + Self.toneFrame(amplitude: 0.2, frameIndex: 1)

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }

        try await playToTheRadio(runner: runner, mic: mic, output: output, pages: pages)
        XCTAssertGreaterThan(output.currentPlayed(), -120, "radio must be audibly playing before dictation starts")

        // Press the dictation hotkey without artificially holding capture start.
        let pressedAt = ContinuousClock.now
        harness.monitor.onPress?()

        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertLessThanOrEqual(pressedAt.duration(to: .now), .milliseconds(20))
        try await wait { state.dictationState == .listening }
        await harness.capture.setBufferedSamples(openingSamples)
        try await wait { mic.stopCount == 1 }
        let silenceDelay = pressedAt.duration(to: .now)
        XCTAssertLessThanOrEqual(silenceDelay, .milliseconds(350), "delivered noise must be silent within 0.3 s")
        let lastFade = try XCTUnwrap(output.volumeCalls.last)
        XCTAssertEqual(lastFade.volume, 0)
        XCTAssertLessThanOrEqual(lastFade.seconds, 0.3)

        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        XCTAssertEqual(dictationRecognizer.lastSamples, openingSamples, "dictation must receive opening samples intact")
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "First spoken words.")

        // Finding 3: finish the story (which enters `.over` with a 1.2 s fade)
        // and press dictation immediately — fade must shorten to <= 0.3 s while
        // keeping `.over` intact.
        runner.say(.resume)
        try await wait { runner.view?.scene != .paused }
        try await playToEnd(runner: runner, mic: mic, output: output, pages: pages)
        try await wait { runner.view?.scene == .over }
        XCTAssertEqual(output.pauseDelays.last ?? 0, 1.2, accuracy: 0.001)

        harness.monitor.onPress?()
        XCTAssertEqual(runner.view?.scene, .over, "interrupting during .over preserves the finished story")
        let overFade = try XCTUnwrap(output.volumeCalls.last)
        XCTAssertEqual(overFade.volume, 0)
        XCTAssertLessThanOrEqual(overFade.seconds, 0.3)
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertGreaterThan(output.stopCount, 0)
        try await wait { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
    }

    /// The key, the opening microphone and the listening one each halt the
    /// game. The later ones leave the fade alone, or it would never end in time.
    func testLaterHaltsDoNotProlongTheNoise() async throws {
        let mic = FakeGameMicrophone()
        let output = ClockedFakeGameNoiseOutput(played: -17)
        let stories = gameStories(language: "en")
        let runner = GameRunner(
            language: .english,
            stories: stories,
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: ScriptedGameRecognizer(),
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        runner.begin()
        try await playToTheRadio(runner: runner, mic: mic, output: output, pages: stories[0].pages)
        XCTAssertGreaterThan(output.currentPlayed(), -120)

        let fades = output.volumeCalls.count
        runner.say(.halt)
        try await Task.sleep(for: .milliseconds(150))
        runner.say(.halt)
        runner.haltWithProblem("gone")
        XCTAssertEqual(output.pauseDelays, [0.3])
        XCTAssertEqual(output.volumeCalls.count, fades + 1)

        // The radio comes back on the same page.
        runner.say(.resume)
        try await wait {
            if case .comes(.radio, _) = runner.view?.scene { return true }
            return false
        }
        XCTAssertEqual(runner.view?.page, 2)
        runner.say(.halt)
        XCTAssertEqual(output.pauseDelays, [0.3, 0.3])
        runner.leave()
    }

    func testKeyDuringFirstOpenAndSlowStop() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil
        let mic = BlockingLifecycleMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -20) }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }
        let device = try XCTUnwrap(harness.captureInputDevice)

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertTrue(mic.isOpen)

        // Even an input that closes within a quarter second must cost no time.
        mic.holdStop = true
        defer { mic.releaseStop() }
        harness.monitor.onPress?()
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(state.dictationState, .preparing)
        try await wait { mic.isStopWaiting }
        let slow = await Self.askForDevice(device, while: mic).value
        XCTAssertTrue(slow.isOpen)
        XCTAssertLessThan(slow.took, .milliseconds(100))
        try await wait { state.dictationState == .listening }
        mic.releaseStop()
        try await wait { !mic.isOpen }
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }

        // Test both a first Begin and a Continue.
        runner.leave()
        mic.holdStop = false
        mic.holdStart = true
        defer { mic.releaseStart() }
        for first in [true, false] {
            if first { runner.begin() } else { runner.say(.resume) }
            try await wait { mic.isStartWaiting }
            let before = mic.stops
            harness.monitor.onPress?()
            XCTAssertEqual(runner.view?.scene, .paused)
            let hung = await Self.askForDevice(device, while: mic).value
            XCTAssertLessThan(hung.took, .milliseconds(100))
            try await wait { state.dictationState == .listening }
            mic.releaseStart()
            try await wait { mic.stops == before + 1 }
            XCTAssertFalse(mic.isOpen)
            XCTAssertEqual(runner.view?.scene, .paused)
            harness.monitor.onRelease?()
            try await wait { state.dictationState == .idle }
        }

        mic.holdStart = false
        runner.say(.resume)
        try await wait { runner.view?.scene == .room && mic.isOpen }
        mic.holdStop = true
        state.resetVoiceLockProfile()
        XCTAssertNil(state.game)
        try await wait { mic.isStopWaiting }
        let last = await Self.askForDevice(device, while: mic).value
        XCTAssertTrue(last.isOpen)
        XCTAssertLessThan(last.took, .milliseconds(100))
        mic.releaseStop()
        try await wait { !mic.isOpen }
    }

    func testLeaveWhileOpeningRejectsEveryBlock() async throws {
        let mic = BlockingLifecycleMicrophone()
        mic.holdStart = true
        defer { mic.releaseStart() }
        let output = FakeGameNoiseOutput()
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic },
            output: output, recognizer: ScriptedGameRecognizer(), requestMicrophoneAccess: { Task { true } }
        )
        runner.begin()
        try await wait { mic.isStartWaiting }
        mic.emit(Self.frame(amplitude: 0.1))
        runner.leave()
        for _ in 0..<20 { mic.emit(Self.frame(amplitude: 0.1)) }
        XCTAssertEqual(output.reads, 0, "no frame may even ask for the played level")
        mic.releaseStart()
        try await wait { mic.stops == 1 }
        XCTAssertTrue(output.startLanguages.isEmpty)
        XCTAssertEqual(runner.consumedFrameCount, 0)
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertNil(runner.view)
    }

    func testRouteWhileOpeningAndOldRouteAfterContinue() async throws {
        let mic = BlockingLifecycleMicrophone()
        mic.holdStart = true
        defer { mic.releaseStart() }
        let output = FakeGameNoiseOutput()
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic },
            output: output, recognizer: ScriptedGameRecognizer(), requestMicrophoneAccess: { Task { true } }
        )
        runner.begin()
        try await wait { mic.isStartWaiting }
        let previous = try XCTUnwrap(output.routeChange)
        previous()
        XCTAssertEqual(runner.view?.scene, .paused)
        mic.holdStart = false
        mic.releaseStart()
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        previous()
        XCTAssertEqual(runner.view?.scene, .room)
        XCTAssertEqual(output.startLanguages, [.english])
        runner.leave()
    }

    func testSleepAndKeyCutAnExistingFade() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        let output = ClockedFakeGameNoiseOutput(played: -17)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await playToTheRadio(runner: runner, mic: mic, output: output, pages: runner.stories[0].pages)
        runner.say(.halt)
        XCTAssertGreaterThan(output.currentPlayed(), -120)
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertEqual(runner.view?.scene, .paused)
        try await wait { mic.stopCount == 1 }
        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        runner.say(.resume)
        try await wait { runner.view?.scene != .paused }
        try await playToTheRadio(runner: runner, mic: mic, output: output, pages: runner.stories[0].pages)
        runner.say(.halt)
        XCTAssertGreaterThan(output.currentPlayed(), -120)
        harness.monitor.onPress?()
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertEqual(output.pauseDelays, [0.3, 0.3])
        try await wait { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        runner.leave()
    }

    func testPermissionReadDoesNotBlockKey() async throws {
        let reader = SlowPermissions()
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        environment.permissions = reader
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        reader.hold()
        defer { reader.release() }
        runner.begin()
        try await wait { reader.entered }
        harness.monitor.onPress?()
        try await wait { state.dictationState == .listening }
        XCTAssertFalse(reader.finished)
        XCTAssertEqual(runner.view?.scene, .paused)
        reader.release()
        try await wait { reader.finished }
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        XCTAssertEqual(mic.startCount, 0)
    }

    private func startGamePrompt(
        _ prompt: GamePermissionPrompt, keys: GlobalHotkeyMonitor
    ) async throws -> AppState {
        harness.permissions.microphoneGranted = false
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        environment.hotkeyMonitor = keys
        environment.targetApplicationSnapshot = { [inserter = harness.inserter] in inserter.frontmostApplication() }
        environment.requestMicrophoneAccess = { await prompt.ask() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.makeGameMicrophone = { _ in FakeGameMicrophone() }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await awaitEvent { prompt.isWaiting }
        return state
    }

    func testDoubleTapDuringGamePromptKeepsFirstDestination() async throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        let prompt = GamePermissionPrompt()
        defer { keys.stop(); prompt.grant() }
        let state = try await startGamePrompt(prompt, keys: keys)
        state.gameKeyIsDown = { _ in false }
        let key = keys.hotkey
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let first = TargetApplication(bundleIdentifier: "example.first", processIdentifier: 42, localizedName: "First")
        harness.inserter.frontmost = first
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(0.08)))
        XCTAssertTrue(state.gameCaptureActive)
        harness.inserter.frontmost = TargetApplication(
            bundleIdentifier: "example.second", processIdentifier: 43, localizedName: "Second"
        )
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(0.2)))
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertEqual(state.controller?.takeTarget, first)
        state.cancelCurrentDictation()
        try await awaitEvent { state.dictationState == .idle }
    }

    func testUserSwitchForgetsTheKeyWaitingForTheGameGrant() async throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        let prompt = GamePermissionPrompt()
        defer { keys.stop(); prompt.grant() }
        let state = try await startGamePrompt(prompt, keys: keys)
        state.gameKeyIsDown = { _ in true }
        let down = HotkeyEvent(keyCode: keys.hotkey.keyCode, rawFlags: keys.hotkey.sideMask, at: Date())
        source.sendFlags(down)
        XCTAssertTrue(state.gameCaptureActive)
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        XCTAssertFalse(state.gameCaptureActive)
        source.sendFlags(down)
        XCTAssertEqual(state.dictationState, .preparing)
        XCTAssertFalse(state.isHandsFreeActive)
        state.cancelCurrentDictation()
        try await awaitEvent { state.dictationState == .idle }
    }

    func testReleasedKeyCannotTakeGrantInsideDoubleTapWindow() async throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        let prompt = GamePermissionPrompt()
        defer { keys.stop(); prompt.grant() }
        let state = try await startGamePrompt(prompt, keys: keys)
        let key = keys.hotkey
        state.gameKeyIsDown = { code in
            XCTAssertEqual(code, key.keyCode)
            return false
        }
        let start = Date(timeIntervalSinceReferenceDate: 100)
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(0.08)))
        // The monitor owes a release at 350 ms. Deliver the grant in this turn, before that task can run.
        XCTAssertTrue(state.gameCaptureActive)
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.gameCaptureActive)
        XCTAssertEqual(state.game?.view?.scene, .paused)
    }

    func testKeyTakesPendingGrantOnlyWhileHeld() async throws {
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        harness.permissions.microphoneGranted = false
        let prompt = GamePermissionPrompt()
        environment.requestMicrophoneAccess = { await prompt.ask() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        for released in [true, false] {
            harness.permissions.microphoneGranted = false
            state.refreshPermissions()
            runner.begin()
            try await wait { prompt.isWaiting }
            harness.monitor.onPress?()
            if released { harness.monitor.onRelease?() }
            harness.permissions.microphoneGranted = true
            prompt.grant()
            try await wait { state.microphoneGranted && !runner.isStarting }
            XCTAssertEqual(runner.view?.scene, .paused)
            XCTAssertEqual(mic.startCount, 0)
            if released {
                XCTAssertEqual(state.dictationState, .idle)
            } else {
                try await wait { state.dictationState == .listening }
                harness.monitor.onRelease?()
                try await wait { state.dictationState == .idle }
            }
            runner.leave()
        }
    }

    func testAllowBetweenTapsKeepsFirstDestination() async throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        let prompt = GamePermissionPrompt()
        defer { keys.stop(); prompt.grant() }
        let state = try await startGamePrompt(prompt, keys: keys)
        state.gameKeyIsDown = { _ in false }
        let key = keys.hotkey
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let first = TargetApplication(bundleIdentifier: "example.first", processIdentifier: 42, localizedName: "First")
        let second = TargetApplication(bundleIdentifier: "example.second", processIdentifier: 43, localizedName: "Second")
        harness.inserter.frontmost = first
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(0.08)))
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        XCTAssertEqual(state.dictationState, .idle, "the first tap is over, and nobody holds the key")
        harness.inserter.frontmost = second
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(0.2)))
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertEqual(state.controller?.takeTarget, first)
        state.cancelCurrentDictation()
        try await awaitEvent { state.dictationState == .idle }

        // The next double tap has a first tap of its own, even if its take is cancelled between the two.
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(0.3)))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(2)))
        state.cancelCurrentDictation()
        try await awaitEvent { state.dictationState == .idle }
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(2.08)))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(2.2)))
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertEqual(state.controller?.takeTarget, second)
        state.cancelCurrentDictation()
        try await awaitEvent { state.dictationState == .idle }
    }

    func testThirdTapBeforeAllowEndsHandsFree() async throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        let prompt = GamePermissionPrompt()
        defer { keys.stop(); prompt.grant() }
        let state = try await startGamePrompt(prompt, keys: keys)
        state.gameKeyIsDown = { _ in false }
        let key = keys.hotkey
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let twoTaps: [(TimeInterval, UInt)] = [(0, key.sideMask), (0.08, 0), (0.2, key.sideMask), (0.28, 0)]
        for (time, flags) in twoTaps {
            source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: flags, at: start.addingTimeInterval(time)))
        }
        XCTAssertTrue(state.gameCaptureActive, "a double tap waits for Allow")
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(1)))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(1.08)))
        XCTAssertFalse(state.gameCaptureActive)
        XCTAssertFalse(keys.isHandsFreeActive)
        // A quick fourth tap begins anew. With the third it is no double tap.
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: key.sideMask, at: start.addingTimeInterval(1.2)))
        source.sendFlags(HotkeyEvent(keyCode: key.keyCode, rawFlags: 0, at: start.addingTimeInterval(1.28)))
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.isHandsFreeActive)
        XCTAssertEqual(state.game?.view?.scene, .paused)
    }

    func testHardwarePressTakesTheGameGrantUnlessStopped() async throws {
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        let recognizer = ConditioningRecognizer()
        environment.localTranscriber = recognizer
        harness.permissions.microphoneGranted = false
        let prompt = GamePermissionPrompt()
        defer { prompt.grant() }
        environment.requestMicrophoneAccess = { await prompt.ask() }
        environment.targetApplicationSnapshot = { [inserter = harness.inserter] in inserter.frontmostApplication() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        try await wait { state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        let target = TargetApplication(bundleIdentifier: "example.first", processIdentifier: 42, localizedName: "First")
        // Exercise the real gesture policy and app wiring without installing system monitors.
        let keys = HardwareTriggerController(defaults: harness.defaults, isTrusted: { false })
        keys.setMouseSideButtonsEnabled(true)
        keys.setBluetoothClickerEnabled(true)
        keys.onCommand = state.hardwareTriggers.onCommand
        keys.isRecordingProvider = state.hardwareTriggers.isRecordingProvider
        for handsFree in [false, true] {
            let source: HardwareTriggerSource = handsFree
                ? .bluetoothClicker(keyCode: 0x74) : .mouseSideButton(buttonNumber: 3)
            let stop: HardwareTriggerEvent = handsFree
                ? .down(source: source, timestamp: 2) : .up(source: source, timestamp: 2)
            for (asks, stopped) in [(true, true), (true, false), (false, false)] {
                let before = mic.startCount
                let opening = Self.toneFrame(amplitude: handsFree ? 0.2 : 0.3, frameIndex: 0)
                    + Self.toneFrame(amplitude: asks ? 0.2 : 0.3, frameIndex: 1)
                await harness.capture.setBufferedSamples(opening)
                harness.permissions.microphoneGranted = !asks
                state.refreshPermissions()
                runner.begin()
                try await wait { asks ? prompt.isWaiting : runner.view?.scene == .room }
                harness.inserter.frontmost = target
                keys.process(.down(source: source, timestamp: 1), isRecording: keys.isRecordingProvider())
                harness.inserter.frontmost = nil
                XCTAssertEqual(runner.view?.scene, .paused)
                XCTAssertTrue(keys.isRecordingProvider())
                if !asks { XCTAssertEqual(state.dictationState, .preparing) }
                if stopped { XCTAssertEqual(keys.process(stop, isRecording: keys.isRecordingProvider()), .stop) }
                harness.permissions.microphoneGranted = true
                prompt.grant()
                try await wait { state.microphoneGranted }
                if stopped {
                    XCTAssertEqual(state.dictationState, .idle)
                    XCTAssertFalse(state.gameCaptureActive)
                } else {
                    try await wait { state.dictationState == .listening }
                    XCTAssertEqual(state.isHandsFreeActive, handsFree)
                    XCTAssertEqual(state.controller?.takeTarget, target)
                    keys.process(stop, isRecording: keys.isRecordingProvider())
                    try await wait { state.dictationState == .idle }
                    XCTAssertEqual(recognizer.lastSamples, opening)
                }
                XCTAssertEqual(mic.startCount, before + (asks ? 0 : 1))
                runner.leave()
            }
        }
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 4)
    }

    func testHeldKeyOnBeginBeforeThePermissionRead() async throws {
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        harness.permissions.microphoneGranted = false
        let prompt = GamePermissionPrompt()
        defer { prompt.grant() }
        environment.requestMicrophoneAccess = { await prompt.ask() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        harness.monitor.onPress?()
        XCTAssertTrue(state.gameCaptureActive)
        XCTAssertEqual(runner.view?.scene, .paused)
        try await wait { prompt.isWaiting }
        harness.permissions.microphoneGranted = true
        prompt.grant()
        try await wait { state.dictationState == .listening }
        XCTAssertEqual(mic.startCount, 0)
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
    }

    func testNegativePollOvertakenByGameGrantRechecksBeforeStoppingDictation() async throws {
        let reader = DelayedRefusal()
        let prompt = GamePermissionPrompt()
        defer { reader.release(); prompt.grant() }
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        environment.permissions = reader
        environment.requestMicrophoneAccess = { await prompt.ask() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.makeGameMicrophone = { _ in FakeGameMicrophone() }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await awaitEvent { prompt.isWaiting }

        reader.holdNextRefusal()
        state.pollPermissions()
        try await awaitEvent { reader.blocked }
        harness.monitor.onPress?()
        reader.grant()
        prompt.grant()
        try await awaitEvent { state.dictationState == .listening }
        reader.release()
        try await awaitEvent { reader.rechecked || !state.microphoneGranted }
        XCTAssertTrue(reader.rechecked)
        XCTAssertTrue(state.microphoneGranted)
        XCTAssertNil(runner.problem)
        XCTAssertEqual(state.dictationState, .listening)
        harness.monitor.onRelease?()
        try await awaitEvent { state.dictationState == .idle }
    }

    func testPermissionPollCanStartHeldKeyBeforePromptReturns() async throws {
        var environment = makeEnvironment(mediaDriver: NoOpMediaTransportDriver())
        harness.permissions.microphoneGranted = false
        let prompt = GamePermissionPrompt()
        defer { prompt.grant() }
        environment.requestMicrophoneAccess = { await prompt.ask() }
        let state = AppState(environment: environment)
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { prompt.isWaiting }
        harness.monitor.onDoubleTap?()
        XCTAssertTrue(state.gameCaptureActive)
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        try await wait { state.dictationState == .listening }
        harness.monitor.onSingleTapWhileHandsFree?()
        try await wait { state.dictationState == .idle }
        harness.permissions.microphoneGranted = false
        state.refreshPermissions()
        prompt.grant()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(state.microphoneGranted, "an old answer cannot undo revocation")
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(mic.startCount, 0)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    func testSwitchingVoiceLockOffReturnsToThePageBehindTheGame() {
        let window = WindowModel()
        window.openSettings(.dictation)
        window.go(to: .game)
        window.gameVoiceLockChanged(false)
        XCTAssertEqual(window.page, .settings)

        window.go(to: .game)
        window.gameVoiceLockChanged(true)
        XCTAssertEqual(window.page, .game)
    }

    func testSwitchOffLeavesWithProfileIntact() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        XCTAssertFalse(state.writeOnlyMe(true))
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertFalse(state.writeOnlyMe(false))
        XCTAssertTrue(state.knowsVoice)
        XCTAssertNil(runner.view)
        try await wait { mic.stopCount == 1 }
    }

    /// Finding 5: revoking microphone permission halts the live game and refuses
    /// a fresh start; a stalled microphone that stops sending blocks without
    /// calling `onFailure` also halts the game.
    func testPermissionRevocationAndSilentMicStallHaltGame() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = .milliseconds(120)

        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -20)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }

        // Revoke permission without an explicit microphone failure callback.
        harness.permissions.microphoneGranted = false
        state.refreshPermissions()
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(runner.problem, L10n.tr("The microphone is off for Ramble."))
        XCTAssertEqual(output.volumeCalls.last?.volume, 0)
        XCTAssertLessThanOrEqual(output.volumeCalls.last?.seconds ?? 99, 0.3)

        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        harness.permissions.accessibilityGranted = false
        harness.permissions.microphoneGranted = false
        state.refreshPermissions()
        XCTAssertEqual(runner.view?.scene, .paused, "both grants lost in the same poll")
        XCTAssertEqual(runner.problem, L10n.tr("The microphone is off for Ramble."))
        harness.permissions.accessibilityGranted = true

        // Attempting to resume while permission is still denied must not rely on a stale grant.
        harness.microphonePermissionFlow.requestResult = false
        runner.say(.resume)
        try await wait { !runner.isStarting }
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertEqual(mic.startCount, 2)

        // Restore permission, resume, and let the microphone silently stop delivering blocks.
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        XCTAssertEqual(mic.startCount, 3)

        // Emit nothing past `gameStreamStallTimeout` (120 ms): stall watchdog halts the game.
        try await wait { runner.view?.scene == .paused }
        XCTAssertNotNil(runner.problem)
        XCTAssertEqual(output.volumeCalls.last?.volume, 0)
        XCTAssertLessThanOrEqual(output.volumeCalls.last?.seconds ?? 99, 0.3)
    }

    /// Headphones that wake give their first sound late. That is no lost
    /// microphone; one that falls silent afterwards is.
    func testTheFirstSoundMayComeLateButNotTheNext() async throws {
        let mic = FakeGameMicrophone()
        let runner = GameRunner(
            language: .english,
            stories: [FfiStory(id: "s0", title: "One", pages: ["One two three four."])],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: FakeGameNoiseOutput(),
            recognizer: ScriptedGameRecognizer(),
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: .milliseconds(400)
        )
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertEqual(runner.view?.scene, .room, "still waking")
        XCTAssertNil(runner.problem)

        try await emitFrames(1, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .paused }
        XCTAssertNotNil(runner.problem)
        runner.leave()
    }

    /// Finding 6: leaving while a kept page is waiting behind a long dictation
    /// OR mid-decode cancels the recognition task immediately instead of
    /// pinning captured audio until dictation or inference finishes.
    func testLeavingDuringDictationReleasesPendingRecognitionImmediately() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        harness.recognizer = fakeRecognizer
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        state.gameSpeakerConditioning = { _ in
            SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }
        state.gameStreamStallTimeout = nil

        let firstPage = gameStories(language: "en")[0].pages[0]
        let startedFlag = OSAllocatedUnfairLock(initialState: false)
        let exitFlag = OSAllocatedUnfairLock(initialState: false)

        // 1. Hold hands-free dictation open so `recognizeGamePage` suspends waiting for dictation.
        harness.monitor.onDoubleTap?()
        try await wait { state.dictationState == .listening }

        let waitingRecognizer = AppStateTrackingRecognizer(
            state: state,
            onStart: { startedFlag.withLock { $0 = true } },
            onExit: { exitFlag.withLock { $0 = true } }
        )
        let waitingMic = FakeGameMicrophone()
        let waitingRunner = GameRunner(
            language: .english,
            stories: [FfiStory(id: "s0", title: "One", pages: [firstPage])],
            defaults: harness.defaults,
            makeMicrophone: { _ in waitingMic },
            output: FakeGameNoiseOutput(played: -120),
            recognizer: waitingRecognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        waitingRunner.begin()
        try await wait { waitingRunner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: waitingMic, runner: waitingRunner)
        try await wait { waitingRunner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: waitingMic, runner: waitingRunner)
        waitingRunner.say(.next)
        try await wait { startedFlag.withLock { $0 } }
        XCTAssertFalse(exitFlag.withLock { $0 }, "recognition is waiting while dictation is still active")

        // Leave while dictation is STILL running: recognition must exit now, not when dictation ends.
        waitingRunner.leave()
        try await wait { exitFlag.withLock { $0 } }
        XCTAssertEqual(state.dictationState, .listening, "dictation is still running when recognition released its samples")
        XCTAssertEqual(waitingRunner.retainedAudioSampleCount, 0)

        harness.monitor.onSingleTapWhileHandsFree?()
        try await wait { state.dictationState == .idle }

        // 2. Leave while an in-flight `transcribeTimed` decode is running: cancellation
        // must flip `shouldYield` and abort the active decode immediately.
        startedFlag.withLock { $0 = false }
        exitFlag.withLock { $0 = false }
        fakeRecognizer.holdWithVoiceUntilYield = true
        let activeRecognizer = AppStateTrackingRecognizer(
            state: state,
            onStart: { startedFlag.withLock { $0 = true } },
            onExit: { exitFlag.withLock { $0 = true } }
        )
        let activeMic = FakeGameMicrophone()
        let activeRunner = GameRunner(
            language: .english,
            stories: [FfiStory(id: "s0", title: "One", pages: [firstPage])],
            defaults: harness.defaults,
            makeMicrophone: { _ in activeMic },
            output: FakeGameNoiseOutput(played: -120),
            recognizer: activeRecognizer,
            requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        activeRunner.begin()
        try await wait { activeRunner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: activeMic, runner: activeRunner)
        try await wait { activeRunner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: activeMic, runner: activeRunner)
        activeRunner.say(.next)
        try await wait { fakeRecognizer.inFlightWithVoice == 1 }
        XCTAssertFalse(exitFlag.withLock { $0 })

        activeRunner.leave()
        try await wait { exitFlag.withLock { $0 } }
        XCTAssertGreaterThanOrEqual(fakeRecognizer.yieldedCalls, 1)
        XCTAssertEqual(activeRunner.retainedAudioSampleCount, 0)
    }

    func testSharedLoadStillUnloadsAfterThePageLeaves() async throws {
        let engine = ConditioningRecognizer()
        harness.recognizer = engine
        // Arm a zero-delay idle timer only for the game's load, never for launch.
        harness.defaults.set(false, forKey: AppState.onboardingCompletedKey)
        harness.idleUnloadDelayOverride = .zero
        let state = harness.makeState()
        try await awaitEvent { state.isEngineReady && !state.isPreparingEngine && engine.hasReadinessObserver }
        await engine.unload()
        try await awaitEvent { !state.isEngineReady }
        state.finishOnboarding()

        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        engine.beforePrepare = { for await _ in gate.stream {} }
        let before = engine.prepareCalls
        let exited = OSAllocatedUnfairLock(initialState: false)
        let recognizer = AppStateTrackingRecognizer(
            state: state, onStart: {}, onExit: { exited.withLock { $0 = true } }
        )
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        state.makeGameRecognizer = { recognizer }
        state.gameStreamStallTimeout = nil
        let runner = try XCTUnwrap(state.game)
        try await readFirstPage(runner, into: mic)
        try await awaitEvent { engine.prepareCalls > before }
        runner.leave()
        try await awaitEvent { exited.withLock { $0 } }
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertEqual(engine.idleUnloads, 0)

        gate.continuation.finish()
        try await awaitEvent { engine.prepareCancelled || engine.idleUnloads > 0 }
        XCTAssertFalse(engine.prepareCancelled)
        XCTAssertEqual(engine.idleUnloads, 1)
        let loaded = await engine.isPrepared
        XCTAssertFalse(loaded)
        XCTAssertTrue(engine.calls.isEmpty)
    }

    func testCloseWindowDuringColdPreparation() async throws {
        let engine = ConditioningRecognizer()
        harness.recognizer = engine
        let state = harness.makeState()
        try await wait { state.isEngineReady && !state.isPreparingEngine && engine.hasReadinessObserver }
        await engine.unload()
        try await wait { !state.isEngineReady }
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        engine.beforePrepare = {
            for await _ in gate.stream {}
        }
        let prepares = engine.prepareCalls
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        let exited = OSAllocatedUnfairLock(initialState: false)
        let tracking = AppStateTrackingRecognizer(
            state: state, onStart: {}, onExit: { exited.withLock { $0 = true } }
        )
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        state.makeGameRecognizer = { tracking }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await emitFrames(Self.speechFramesNeeded(for: runner.stories[0].pages[0]),
                             amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { engine.prepareCalls > prepares }
        XCTAssertFalse(exited.withLock { $0 })
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        window.identifier = NSUserInterfaceItemIdentifier(RambleWindow.windowID)
        harness.notifications.post(name: NSWindow.willCloseNotification, object: window)
        try await wait { exited.withLock { $0 } }
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertNil(runner.view)
        XCTAssertTrue(engine.calls.isEmpty)
    }

    /// Finding 7: resolving the protected input device and UID happens off the
    /// main thread when opening the microphone, never on the main actor.
    func testInputDeviceAndUIDResolutionRunsOffMainThread() async throws {
        let protectedOffMain = OSAllocatedUnfairLock(initialState: false)
        let uidOffMain = OSAllocatedUnfairLock(initialState: false)
        let protectedCalled = OSAllocatedUnfairLock(initialState: false)
        let uidCalled = OSAllocatedUnfairLock(initialState: false)

        harness.protectedInputDeviceOverride = { _ in
            protectedCalled.withLock { $0 = true }
            protectedOffMain.withLock { $0 = !Thread.isMainThread }
            return AudioDeviceID(42)
        }
        harness.activeInputDeviceUIDOverride = { id in
            if id == AudioDeviceID(42) {
                uidCalled.withLock { $0 = true }
                uidOffMain.withLock { $0 = !Thread.isMainThread }
                return "bt-safe-mic"
            }
            return nil
        }

        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        let receivedDevice = OSAllocatedUnfairLock<AudioDeviceID?>(initialState: nil)
        let receivedRecognizerUID = OSAllocatedUnfairLock<String?>(initialState: nil)
        state.makeGameMicrophone = { deviceID in
            receivedDevice.withLock { $0 = deviceID }
            return mic
        }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -120) }
        let recognizer = ScriptedGameRecognizer()
        recognizer.onRecognize = { _, uid in
            receivedRecognizerUID.withLock { $0 = uid }
        }
        recognizer.rawWithVoice = { _ in "words" }
        state.makeGameRecognizer = { recognizer }

        let runner = try XCTUnwrap(state.game)
        let firstPage = runner.stories[0].pages[0]
        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertTrue(protectedCalled.withLock { $0 })
        XCTAssertTrue(protectedOffMain.withLock { $0 }, "protectedInputDevice must run off the main thread")
        XCTAssertTrue(uidCalled.withLock { $0 })
        XCTAssertTrue(uidOffMain.withLock { $0 }, "activeInputDeviceUID must run off the main thread")
        XCTAssertEqual(receivedDevice.withLock { $0 }, AudioDeviceID(42))

        // Keep a page and verify the captured UID travels with the page without re-querying on MainActor.
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { runner.writing == 0 && recognizer.withVoiceCalls == 1 }
        XCTAssertEqual(receivedRecognizerUID.withLock { $0 }, "bt-safe-mic")
        runner.leave()
    }

    /// Both conditioning and recognition take short, contiguous pieces.
    func testAPageOpenForLongerThan30SecondsStillGivesWayToDictation() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        fakeRecognizer.holdFirstWithVoiceUntilYield = true
        harness.recognizer = fakeRecognizer
        fakeRecognizer.scriptedWithoutVoiceText = "Dictated during game"
        await harness.capture.setBufferedSamples(Self.toneFrame(amplitude: 0.2, frameIndex: 0))
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        let conditioned = OSAllocatedUnfairLock(initialState: [[Float]]())
        state.gameSpeakerConditioning = { samples in
            conditioned.withLock { $0.append(samples) }
            let steps = max(1, (samples.count + 1_279) / 1_280)
            return SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension),
                fddt: [Float](repeating: 0.5, count: steps * OreSpeakerEngine.fddtDimension)
            )
        }
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -120) }

        let runner = try XCTUnwrap(state.game)
        let firstPage = runner.stories[0].pages[0]
        fakeRecognizer.scriptedWithVoiceText = firstPage

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }

        // Feed 34 s (680 frames) of 440 Hz tone with 0.4 s (< 1.1 s verdict gap) quiet pauses.
        let targetFrames = runner.consumedFrameCount + 680
        var original: [Float] = []
        for frameIndex in 0..<680 {
            let inPause = (226..<234).contains(frameIndex) || (446..<454).contains(frameIndex)
            var frame = Self.toneFrame(amplitude: inPause ? 0.002 : 0.2, frameIndex: frameIndex)
            frame[0] = Float(frameIndex) / 10_000
            original.append(contentsOf: frame)
            mic.emit(frame)
        }
        try await wait { runner.consumedFrameCount >= targetFrames }
        XCTAssertEqual(runner.retainedAudioSampleCount, original.count)
        runner.say(.next)

        // Press dictation while the page is being written.
        try await wait { fakeRecognizer.inFlightWithVoice == 1 }
        harness.monitor.onPress?()
        try await wait { fakeRecognizer.yieldedCalls == 1 && state.dictationState == .listening }

        // Finish dictation and verify the dictated text landed first.
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "Dictated during game")

        try await wait { runner.writing == 0 && runner.view?.lines.first?.understood != nil }
        let pieces = conditioned.withLock { $0 }
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertTrue(pieces.allSatisfy { !$0.isEmpty && $0.count <= 12 * GameRunner.sampleRate })
        XCTAssertTrue(pieces.joined().elementsEqual(original))
        XCTAssertTrue(fakeRecognizer.withVoiceSamples.joined().elementsEqual(original))
        let calls = fakeRecognizer.calls.filter { $0.withVoice }
        XCTAssertEqual(calls.map { $0.samplesCount }, pieces.map { $0.count })
        XCTAssertTrue(calls.allSatisfy { $0.fddtCount == ($0.samplesCount + 1_279) / 1_280 * OreSpeakerEngine.fddtDimension })
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        runner.leave()
    }

    /// A page gives way to a dictation at every step, not only while it is
    /// being written, and a dictation that is over at once costs no page.
    func testKeyDuringConditioningGoesFirstAndLeaveDiscardsTheResult() async throws {
        let engine = ConditioningRecognizer()
        harness.recognizer = engine
        let state = harness.makeState()
        try await wait { state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        let arrived = OSAllocatedUnfairLock(initialState: false)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        state.gameSpeakerConditioning = { _ in
            arrived.withLock { $0 = true }
            for await _ in gate.stream {}
            return SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }
        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await emitFrames(Self.speechFramesNeeded(for: runner.stories[0].pages[0]),
                             amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)
        try await wait { arrived.withLock { $0 } }
        harness.monitor.onPress?()
        try await wait { state.dictationState == .listening }
        await harness.capture.setBufferedSamples(Self.toneFrame(amplitude: 0.2, frameIndex: 0))
        harness.monitor.onRelease?()
        try await wait { state.dictationState == .idle }
        XCTAssertEqual(engine.calls.map { $0.withVoice }, [false])
        XCTAssertEqual(runner.writing, 1)
        runner.leave()
        gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(engine.calls.map { $0.withVoice }, [false])
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertNil(runner.view)
    }

    func testAPageWaitsForDictationBeforeEveryStepAndIsWrittenAnew() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        harness.recognizer = fakeRecognizer
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        let looks = OSAllocatedUnfairLock(initialState: 0)
        state.gameSpeakerConditioning = { _ in
            looks.withLock { $0 += 1 }
            return SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }

        harness.monitor.onDoubleTap?()
        try await wait { state.dictationState == .listening }
        fakeRecognizer.givesWayOnce = true
        let page = Task { @MainActor in
            await state.recognizeGamePage(samples: Self.frame(amplitude: 0.1), withVoice: true, deviceUID: nil)
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(looks.withLock { $0 }, 0, "the voice isn't looked at beside a dictation")

        harness.monitor.onSingleTapWhileHandsFree?()
        try await wait { state.dictationState == .idle }
        let text = await page.value
        XCTAssertEqual(text, fakeRecognizer.scriptedWithVoiceText)
        XCTAssertEqual(looks.withLock { $0 }, 1)
        XCTAssertEqual(fakeRecognizer.yieldedCalls, 1)
    }

    /// Finding 10: if the recognizer advertises speaker conditioning but returns
    /// `usedSpeakerConditioning: false`, a with-voice page must be rejected (`nil`).
    func testUnconditionedFallbackIsRejectedWhenWithVoiceWasRequested() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        fakeRecognizer.reportsUsedSpeakerConditioning = false
        harness.recognizer = fakeRecognizer
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        state.gameSpeakerConditioning = { _ in
            SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -120) }

        let runner = try XCTUnwrap(state.game)
        let firstPage = runner.stories[0].pages[0]
        fakeRecognizer.scriptedWithVoiceText = firstPage

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)

        try await wait { fakeRecognizer.calls.count == 1 && runner.writing == 0 }
        XCTAssertNil(
            runner.view?.lines.first?.understood,
            "unconditioned fallback text must not be accepted as Voice Lock output"
        )
        runner.leave()
    }

    private func gameWithRadioPlaying() async throws -> (AppState, GameRunner, FakeGameNoiseOutput) {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }
        state.gameStreamStallTimeout = nil
        let runner = try XCTUnwrap(state.game)
        try await readFirstPage(runner, into: mic)
        try await awaitEvent { runner.writing == 0 }
        // With a score already in, Done lasts 15 frames. After two pages the radio joins.
        mic.emit(Array(repeating: 0.001, count: 15 * GameRunner.frameSamples))
        try await awaitEvent { runner.view?.scene == .page && runner.view?.page == 1 }
        try await readOpenPage(runner, into: mic)
        try await awaitEvent { runner.writing == 0 }
        mic.emit(Array(repeating: 0.001, count: 15 * GameRunner.frameSamples))
        try await awaitEvent { runner.loud(.radio) > 0 }
        XCTAssertGreaterThan(output.currentPlayed(), -120)
        return (state, runner, output)
    }

    func testRecordingCutsGameEvenIfMetadataCannotBeWritten() async throws {
        let (state, runner, output) = try await gameWithRadioPlaying()
        defer { runner.leave() }
        // A regular file cannot hold the recorder's incomplete directory.
        let file = harness.root.appending(path: "blocked")
        try Data().write(to: file)
        state.meetingStore = MeetingStore(root: file)
        state.startRecording(includingSystemAudio: false)
        XCTAssertEqual(state.lastNotice?.reason, .recordingStart)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertEqual(output.stopCount, 1)
        XCTAssertEqual(runner.view?.scene, .paused)
    }

    func testScreenRecordingCutsGameBeforeChoosingADisplay() async throws {
        let (state, runner, output) = try await gameWithRadioPlaying()
        defer { runner.leave() }
        XCTAssertTrue(state.screenDisplays.isEmpty)
        state.startScreenRecording()
        XCTAssertEqual(state.screenSetupIssue, .noDisplay)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(output.currentPlayed(), -120)
        XCTAssertEqual(output.stopCount, 1)
        XCTAssertEqual(runner.view?.scene, .paused)
    }

    /// Findings 11 & 15: lost mic, sleep, meeting recording (waiting for `.recording`
    /// before stopping), unrelated panel close (ignored), and Ramble window close (leaves).
    func testRecordingLostMicrophoneSleepUnrelatedPanelAndRambleWindowClose() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -20)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }

        // 1. Lost microphone halts the game with a problem sentence.
        mic.fail(.configurationChanged)
        try await wait { runner.view?.scene == .paused }
        XCTAssertNotNil(runner.problem)
        XCTAssertLessThanOrEqual(output.volumeCalls.last?.seconds ?? 99, 0.3)

        // 2. Both screen lock and sleep halt the game.
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        try await wait { runner.view?.scene == .paused && mic.stopCount == mic.startCount }
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await wait { runner.view?.scene == .paused }
        XCTAssertEqual(output.volumeCalls.last?.volume, 0)
        XCTAssertLessThanOrEqual(output.volumeCalls.last?.seconds ?? 99, 0.3)

        // 3. Starting a meeting recording halts the game; wait for `.recording` before stopping.
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        state.startRecording(includingSystemAudio: false)
        try await wait { runner.view?.scene == .paused && state.meetingState == .recording }
        state.stopRecording()
        try await wait { state.meetingState == .idle }

        // 4. Finding 11: closing an unrelated panel with nil identifier must NOT erase the game.
        runner.say(.resume)
        try await wait { runner.view?.scene == .room }
        let unrelatedPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        XCTAssertNil(unrelatedPanel.identifier)
        harness.notifications.post(name: NSWindow.willCloseNotification, object: unrelatedPanel)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(runner.view?.scene, .room, "closing an unidentified panel must not leave the game")

        // 5. Closing Ramble's own window leaves the game and forgets all sound.
        let rambleWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        rambleWindow.identifier = NSUserInterfaceItemIdentifier(RambleWindow.windowID)
        harness.notifications.post(name: NSWindow.willCloseNotification, object: rambleWindow)
        try await wait { runner.view == nil }
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertGreaterThanOrEqual(output.stopCount, 1)
    }

    /// Begin doesn't work while somebody else has the microphone, and the page
    /// says who has it.
    func testBeginSaysWhoHasTheMicrophone() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -20) }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }
        let runner = try XCTUnwrap(state.game)

        harness.monitor.onDoubleTap?()
        try await wait { state.dictationState == .listening }
        runner.begin()
        XCTAssertEqual(runner.problem, L10n.tr("Dictation is in progress. Wait for it to finish."))
        XCTAssertFalse(runner.isStarting)
        XCTAssertNil(runner.view)
        harness.monitor.onSingleTapWhileHandsFree?()
        try await wait { state.dictationState == .idle }

        state.startRecording(includingSystemAudio: false)
        try await wait { state.meetingState == .recording }
        runner.begin()
        XCTAssertEqual(runner.problem, L10n.tr("A recording is already running."))
        state.stopRecording()
        try await wait { state.meetingState == .idle }
        XCTAssertEqual(mic.startCount, 0)

        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertNil(runner.problem)
        runner.leave()
    }

    /// The next story can't begin yet: the finished one stays to be read.
    func testAFinishedStoryStaysWhileTheMicrophoneIsBusy() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -120)
        let recognizer = ScriptedGameRecognizer()
        let busy = OSAllocatedUnfairLock<String?>(initialState: nil)
        let short = FfiStory(id: "short", title: "Short", pages: ["Hello world.", "Hello world."])
        let runner = GameRunner(
            language: .english,
            stories: [short],
            defaults: harness.defaults,
            makeMicrophone: { _ in mic },
            output: output,
            recognizer: recognizer,
            requestMicrophoneAccess: { Task { true } },
            microphoneBusyReason: { busy.withLock { $0 } },
            streamStallTimeout: nil
        )
        runner.begin()
        try await playToEnd(runner: runner, mic: mic, output: output, pages: short.pages)
        try await wait { runner.view?.scene == .over && runner.writing == 0 }

        busy.withLock { $0 = "busy" }
        runner.begin()
        XCTAssertEqual(runner.problem, "busy")
        XCTAssertEqual(runner.view?.scene, .over)
        XCTAssertNotNil(runner.outcome)

        busy.withLock { $0 = nil }
        runner.begin()
        try await wait { runner.view?.scene == .room }
        XCTAssertNil(runner.problem)
        runner.leave()
    }

    /// The keys for a recording halt the game at once, also where the app first
    /// asks what to record and no window has drawn the question yet.
    func testTheQuestionBeforeARecordingHaltsTheGame() async throws {
        let state = harness.makeState()
        guard state.systemAudioMode == .enabled else { throw XCTSkip("this Mac cannot record what it plays") }
        await state.refreshModelState()
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput(played: -20) }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }

        state.startRecording()
        XCTAssertTrue(state.isSystemAudioIntroPresented)
        XCTAssertEqual(runner.view?.scene, .paused)
        try await wait { mic.stopCount == 1 }
    }

    func testAutoPauseMediaDoesNotReactToTheGame() async throws {
        final class CountingMediaDriver: MediaTransportDriving, @unchecked Sendable {
            private let lock = NSLock()
            private var pauses = 0
            private var resumes = 0
            var pauseCount: Int { lock.withLock { pauses } }
            var resumeCount: Int { lock.withLock { resumes } }
            func isMediaActivelyPlaying() -> Bool { true }
            func activeOutputRoute() -> MediaOutputRoute { .speakers }
            func sendPause() { lock.withLock { pauses += 1 } }
            func sendResume() { lock.withLock { resumes += 1 } }
        }

        let mediaDriver = CountingMediaDriver()
        let state = AppState(environment: makeEnvironment(mediaDriver: mediaDriver))
        await state.refreshModelState()
        state.autoPauseMedia = true
        installReadyVoice(on: state)
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -20)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }
        state.makeGameRecognizer = { ScriptedGameRecognizer() }

        let runner = try XCTUnwrap(state.game)
        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        runner.say(.halt)
        runner.leave()

        XCTAssertEqual(mediaDriver.pauseCount, 0)
        XCTAssertEqual(mediaDriver.resumeCount, 0)
        XCTAssertFalse(state.mediaPlaybackController.didPauseMediaForCurrentSession)
        XCTAssertFalse(PausableMedia.isPlaying([
            AudioProcess(bundleID: "is.waiwai.dictation", isPlaying: true, isUsingMicrophone: true),
            AudioProcess(bundleID: "is.waiwai.dictation.dev", isPlaying: true, isUsingMicrophone: true),
        ]))
    }

    func testLeavingAfterScoringReleasesOnlyTheGameVoiceModel() async throws {
        let engine = ConditioningRecognizer()
        harness.recognizer = engine
        let state = harness.makeState()
        try await awaitEvent { state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        let voice = RecordingGameVoice()
        state.gameDiarizer = voice
        let mic = FakeGameMicrophone()
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { FakeGameNoiseOutput() }
        state.gameStreamStallTimeout = nil
        let runner = try XCTUnwrap(state.game)
        let page = runner.stories[runner.story].pages[0]
        engine.scriptedWithVoiceText = page

        try await readFirstPage(runner, into: mic)
        try await awaitEvent { runner.writing == 0 }
        XCTAssertTrue(voice.loaded, "the page must use the game's own speaker model")
        XCTAssertEqual(engine.calls.first?.withVoice, true)
        XCTAssertNotNil(runner.view?.lines.first?.understood)

        runner.leave()
        try await awaitEvent { !voice.loaded }
        XCTAssertTrue(state.isEngineReady, "the shared recognizer still belongs to dictation")
    }

    func testAppStateGameUsesSharedRecognizerPathWithVoiceLockConditioning() async throws {
        let fakeRecognizer = ConditioningRecognizer()
        harness.recognizer = fakeRecognizer
        let state = harness.makeState()
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        installReadyVoice(on: state)
        state.gameSpeakerConditioning = { _ in
            SpeakerConditioning(
                ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
            )
        }
        state.gameStreamStallTimeout = nil

        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput(played: -120)
        state.makeGameMicrophone = { _ in mic }
        state.makeGameOutput = { output }

        let runner = try XCTUnwrap(state.game)
        let firstPage = runner.stories[0].pages[0]
        fakeRecognizer.scriptedWithVoiceText = firstPage

        runner.begin()
        try await wait { runner.view?.scene == .room }
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        try await wait { runner.view?.scene == .page }
        try await emitFrames(Self.speechFramesNeeded(for: firstPage), amplitude: 0.1, to: mic, runner: runner)
        runner.say(.next)

        try await wait { fakeRecognizer.calls.count == 1 && runner.writing == 0 }
        XCTAssertEqual(fakeRecognizer.calls.first?.withVoice, true)
        XCTAssertGreaterThan(fakeRecognizer.calls.first?.samplesCount ?? 0, 0)
        runner.leave()
    }

    func testGameSoundFadeSecondsAndPauseDelayStayWithinHaltBudget() {
        let adjusted = GameSoundPlayer.fadeSeconds(volume: 0, seconds: 0.3, inFlight: 3)
        XCTAssertLessThanOrEqual(adjusted + 3 * GameSoundPlayer.blockDuration, 0.3)
        XCTAssertGreaterThan(adjusted, 0)
        XCTAssertEqual(GameSoundPlayer.pauseDelayMilliseconds(for: 0.3), 300)
        // Non-halt fades keep their original duration.
        XCTAssertEqual(GameSoundPlayer.fadeSeconds(volume: 0, seconds: 1.2, inFlight: 3), 1.2)
        XCTAssertEqual(GameSoundPlayer.pauseDelayMilliseconds(for: 1.2), 1_250)
        XCTAssertEqual(GameSoundPlayer.fadeSeconds(volume: 0.5, seconds: 0.15, inFlight: 3), 0.15)
    }

    func testAStalledFirstFillCannotBeginAFadeFromSilence() {
        let playback = GamePlayback()
        playback.finish(after: 0.3)
        playback.submit([0.5], played: -6, levels: [.radio: 1])
        var buffer: [Float] = [1]
        buffer.withUnsafeMutableBufferPointer { playback.render($0) }
        XCTAssertEqual(buffer, [0])
        XCTAssertEqual(playback.played, -120)
    }

    func testHaltDoesNotStartAQueuedGuestBehindSilence() {
        let playback = GamePlayback()
        playback.submit([0], played: -120, levels: [:])
        playback.submit([0.5], played: -6, levels: [.radio: 1])
        playback.finish(after: 0.3)
        XCTAssertTrue(playback.isSilent)
    }

    func testOnlyAGuestThatIsHeardFadesAfterAHalt() {
        for heard in [false, true] {
            let playback = GamePlayback()
            let before = heard ? -6.0 : -120.0
            playback.submit([0.25], played: before, levels: [:])
            var buffer: [Float] = [1]
            buffer.withUnsafeMutableBufferPointer { playback.render($0) }
            XCTAssertEqual(buffer, [0.25])
            // The block before is played whole. This one waits at the head of the ring.
            playback.submit([0.5], played: -6, levels: [.radio: 1])
            playback.finish(after: 5)
            XCTAssertEqual(playback.isSilent, !heard)
            buffer.withUnsafeMutableBufferPointer { playback.render($0) }
            XCTAssertEqual(buffer, [heard ? 0.5 : 0])
        }
    }

    func testQueuedBlocksAndLateProducerAreSilent() async throws {
        for hardCut in [true, false] {
            let playback = GamePlayback()
            let sound = [Float](repeating: 0.5, count: 1_200)
            for _ in 0..<3 { playback.submit(sound, played: -6, levels: [.radio: 1]) }
            var buffer = [Float](repeating: 0, count: 256)
            buffer.withUnsafeMutableBufferPointer { playback.render($0) }
            XCTAssertEqual(buffer, Array(sound.prefix(256)))
            if hardCut {
                playback.stop()
            } else {
                playback.finish(after: 0.3)
                try await Task.sleep(for: .milliseconds(400))
            }
            playback.submit(sound, played: -6, levels: [.radio: 1])
            for _ in 0..<16 {
                buffer.withUnsafeMutableBufferPointer { playback.render($0) }
                XCTAssertTrue(buffer.allSatisfy { $0 == 0 })
            }
        }
    }

    func testBeginBeforeFirstOutputSnapshotCannotAdoptNewSpeakers() async throws {
        let speakers = FakeSpeakers()
        let reading = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let player = GameSoundPlayer(
            readOutput: {
                let first = reading.withLock { started in
                    defer { started = true }
                    return !started
                }
                if first { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
                return 2
            },
            openSpeaker: { speakers.open($0, onChange: $1) }
        )
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in FakeGameMicrophone() },
            output: player, recognizer: ScriptedGameRecognizer(), requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        defer {
            release.signal()
            runner.leave()
            runner.observeOutput(false)
        }
        runner.observeOutput(true)
        try await awaitEvent { reading.withLock { $0 } }
        XCTAssertNil(player.knownOutput)
        runner.begin()
        try await awaitEvent { runner.view?.scene == .room }
        // The first answer may already name a replacement device.
        release.signal()
        try await awaitEvent { runner.view?.scene == .paused || !speakers.opened.isEmpty }
        XCTAssertEqual(player.knownOutput, 2)
        XCTAssertEqual(runner.view?.scene, .paused)
        XCTAssertTrue(speakers.opened.isEmpty)
    }

    func testUnreportedOutputChangeAtBeginOrBeforeFirstSoundRequiresContinue() async throws {
        for duringOpen in [false, true] {
            let speakers = FakeSpeakers()
            let output = OSAllocatedUnfairLock(initialState: AudioDeviceID(1))
            let check = DispatchSemaphore(value: 0)
            let holdCheck = OSAllocatedUnfairLock(initialState: false)
            let prompt = GamePermissionPrompt()
            defer {
                check.signal()
                speakers.release()
                prompt.grant()
            }
            let player = GameSoundPlayer(
                readOutput: {
                    XCTAssertFalse(Thread.isMainThread)
                    if holdCheck.withLock({ $0 }) {
                        XCTAssertEqual(check.wait(timeout: .now() + 5), .success)
                    }
                    return output.withLock { $0 }
                },
                openSpeaker: { speakers.open($0, onChange: $1) }
            )
            let mic = FakeGameMicrophone()
            let runner = GameRunner(
                language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic },
                output: player, recognizer: ScriptedGameRecognizer(),
                requestMicrophoneAccess: {
                    if duringOpen || player.knownOutput == 2 { return Task { true } }
                    return Task { await prompt.ask() }
                },
                streamStallTimeout: nil
            )
            runner.observeOutput(true)
            try await wait { player.knownOutput == 1 }
            if duringOpen { speakers.holdNext() }
            holdCheck.withLock { $0 = !duringOpen }
            runner.begin()
            if duringOpen {
                try await wait { speakers.isOpening }
                player.setGuests([FfiGuestShare(guest: .radio, share: 1)], seconds: 0)
                player.setVolume(0.5, seconds: 0)
            } else {
                try await wait { prompt.isWaiting }
            }
            // No change callback. Neither the route listener nor the engine saw the unplug.
            output.withLock { $0 = 2 }
            holdCheck.withLock { $0 = false }
            check.signal()
            speakers.release()
            try await wait { runner.view?.scene == .paused }
            prompt.grant()
            if !duringOpen { XCTAssertTrue(speakers.opened.isEmpty) }
            XCTAssertEqual(player.currentPlayed(), -120)
            try await wait { speakers.opened.allSatisfy { $0.isClosed } }
            XCTAssertTrue(speakers.opened.allSatisfy { $0.loudest == 0 })
            let before = speakers.opened.count
            runner.say(.resume)
            try await wait { runner.view?.scene == .room && speakers.opened.count == before + 1 }
            player.setGuests([FfiGuestShare(guest: .radio, share: 1)], seconds: 0)
            player.setVolume(0.5, seconds: 0)
            try await wait { speakers.opened[before].loudest > 0 }
            runner.leave()
            runner.observeOutput(false)
            try await wait { player.knownOutput == nil }
        }
    }

    func testRouteAlonePausesUntilContinue() async throws {
        let speakers = FakeSpeakers()
        let player = GameSoundPlayer(readOutput: { 1 }, openSpeaker: { speakers.open($0, onChange: $1) })
        player.observeOutput(true)
        try await wait { player.knownOutput == 1 }
        let mic = FakeGameMicrophone()
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic },
            output: player, recognizer: ScriptedGameRecognizer(), requestMicrophoneAccess: { Task { true } },
            streamStallTimeout: nil
        )
        runner.begin()
        try await wait { speakers.opened.count == 1 }
        player.setGuests([FfiGuestShare(guest: .radio, share: 1)], seconds: 0)
        player.setVolume(0.5, seconds: 0)
        try await wait { speakers.opened[0].loudest > 0 }
        speakers.changeDevice()
        XCTAssertEqual(player.currentPlayed(), -120)
        try await wait { runner.view?.scene == .paused && speakers.opened[0].isClosed }
        player.setVolume(1, seconds: 0)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(speakers.opened.count, 1)
        XCTAssertEqual(player.currentPlayed(), -120)
        runner.say(.resume)
        try await wait { runner.view?.scene == .room && speakers.opened.count == 2 }
        XCTAssertEqual(speakers.opened[1].loudest, 0)
        runner.leave()
    }

    func testANewOutputDeviceStaysSilentAfterAHaltOrLeavingWhileItOpens() async throws {
        for leaves in [false, true] {
            let speakers = FakeSpeakers()
            let player = GameSoundPlayer(readOutput: { 1 }, openSpeaker: { speakers.open($0, onChange: $1) })
            player.observeOutput(true)
            try await wait { player.knownOutput == 1 }
            player.watchRoute {}
            player.start(language: .english)
            player.setGuests([FfiGuestShare(guest: .radio, share: 1)], seconds: 0)
            player.setVolume(0.5, seconds: 0)
            try await wait { player.currentPlayed() > -120 && player.loud(.radio) > 0 }

            speakers.changeDevice()
            try await wait { speakers.opened[0].isClosed }
            speakers.holdNext()
            defer { speakers.release() }
            player.watchRoute {}
            player.start(language: .english)
            player.setGuests([FfiGuestShare(guest: .radio, share: 1)], seconds: 0)
            player.setVolume(0.5, seconds: 0)
            try await wait { speakers.isOpening }
            XCTAssertEqual(player.currentPlayed(), -120, "the old device is gone, so nothing sounds")
            XCTAssertEqual(player.loud(.radio), 0)

            if leaves {
                player.stop()
            } else {
                player.setVolume(0, seconds: 0.3)
                player.pause(after: 0.3)
            }
            speakers.release()
            try await wait { speakers.opened.count == 2 && speakers.opened[1].isClosed }
            XCTAssertGreaterThan(speakers.opened[1].blocks, 0)
            XCTAssertEqual(speakers.opened[1].loudest, 0, leaves ? "after leaving" : "after a halt")
            XCTAssertEqual(player.currentPlayed(), -120)
            player.stop()
        }
    }

    /// A device that changes while the noise ends isn't opened for the rest of
    /// it. Going on opens it.
    func testAnOutputDeviceThatChangesDuringAFadeWaitsForTheNextStart() async throws {
        let speakers = FakeSpeakers()
        let player = GameSoundPlayer(readOutput: { 1 }, openSpeaker: { speakers.open($0, onChange: $1) })
        player.observeOutput(true)
        try await wait { player.knownOutput == 1 }
        player.watchRoute {}
        player.start(language: .english)
        try await wait { speakers.opened.count == 1 }

        player.setVolume(0, seconds: 1.2)
        player.pause(after: 1.2)
        speakers.changeDevice()
        try await wait { speakers.opened[0].isClosed }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(speakers.opened.count, 1)

        player.watchRoute {}
        player.start(language: .english)
        try await wait { speakers.opened.count == 2 }
        player.stop()
        try await wait { speakers.opened[1].isClosed }
    }

    // MARK: - One-line whisper play, synthetic frames only

    func testOneLineScoresOnlyThisPairAndRetryRetainsJustAPromptAndCount() async throws {
        let mic = FakeGameMicrophone()
        let output = FakeGameNoiseOutput()
        let recognizer = ScriptedGameRecognizer()
        let busy = OSAllocatedUnfairLock<String?>(initialState: nil)
        recognizer.rawWithVoice = { samples in
            samples.contains { $0 > 0.1 } ? "Walk past the sleeping badger." : "Walk past a purple badger."
        }
        let runner = GameRunner(
            language: .english, defaults: harness.defaults, makeMicrophone: { _ in mic }, output: output,
            recognizer: recognizer, requestMicrophoneAccess: { Task { true } },
            microphoneBusyReason: { busy.withLock { $0 } }, streamStallTimeout: nil
        )
        let originalStory = runner.story
        XCTAssertNil(runner.oneLine)
        XCTAssertEqual(mic.startCount, 0)
        runner.tryOneLine()
        runner.tryOneLine()
        try await wait { runner.whisperView?.scene == .room }
        let prompt = try XCTUnwrap(runner.oneLine?.page)
        XCTAssertEqual(runner.whisperView?.of, 2)
        XCTAssertEqual(mic.startCount, 1)
        try await sayFirstLine(to: mic, runner: runner)
        try await wait { runner.oneLine?.aloud != nil }
        try await emitFrames(20, amplitude: 0, to: mic, runner: runner)
        XCTAssertEqual(runner.whisperView?.delivery, .whispered)
        // A repeatable hiss, never a participant recording.
        var seed: UInt32 = 992
        let hiss: [Float] = (0..<GameRunner.frameSamples).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed) / Float(UInt32.max) - 0.5) * 0.06
        }
        let target = runner.consumedFrameCount + 40
        for _ in 0..<40 { mic.emit(hiss) }
        try await wait { runner.consumedFrameCount == target }
        runner.say(.next)
        for _ in 0..<20 { mic.emit(Self.frame(amplitude: 0)) }
        try await wait { runner.whisperView?.scene == .over && runner.writing == 0 && mic.stopCount == 1 }
        XCTAssertEqual(runner.oneLine?.aloud, prompt.text)
        XCTAssertEqual(runner.oneLine?.whispered, "Walk past a purple badger.")
        XCTAssertEqual(runner.whisperView?.lines.map(\.verdict), [.spoken, .slept])
        XCTAssertEqual(runner.whisperView?.lines.last?.understood, [true, true, false, false, true])
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertEqual(recognizer.withVoiceCalls, 2)
        XCTAssertEqual(recognizer.withoutVoiceCalls, 0)
        XCTAssertEqual(recognizer.cleanCalls, 0)
        XCTAssertTrue(output.startLanguages.isEmpty)
        XCTAssertEqual(runner.story, originalStory)

        busy.withLock { $0 = "Busy" }
        runner.tryOneLine()
        XCTAssertEqual(runner.problem, "Busy")
        XCTAssertEqual(runner.oneLine?.aloud, prompt.text)
        XCTAssertEqual(mic.startCount, 1)
        busy.withLock { $0 = nil }
        runner.tryOneLine()
        try await wait { runner.whisperView?.scene == .room }
        XCTAssertEqual(runner.oneLine?.page, prompt)
        XCTAssertEqual(runner.oneLine?.previousMatches, 3)
        XCTAssertNil(runner.oneLine?.aloud)
        XCTAssertNil(runner.oneLine?.whispered)
        XCTAssertEqual(mic.startCount, 2)
        runner.leave()
        XCTAssertNil(runner.oneLine)
        XCTAssertNil(runner.whisperView)
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        runner.chooseRound(.whisper)
        runner.begin()
        try await wait { runner.whisperView?.scene == .room }
        XCTAssertEqual(runner.whisperView?.of, 12)
        XCTAssertNil(runner.oneLine)
        runner.leave()
    }

    func testOneLineAbandonedWriteCannotEnterAnotherPlay() async throws {
        let mic = FakeGameMicrophone()
        let recognizer = BlockingGameRecognizer()
        defer { recognizer.releaseAll(with: nil) }
        let runner = GameRunner(
            language: .russian, defaults: harness.defaults, makeMicrophone: { _ in mic }, output: FakeGameNoiseOutput(),
            recognizer: recognizer, requestMicrophoneAccess: { Task { true } }, streamStallTimeout: nil
        )
        runner.chooseRound(.whisper)
        runner.choose(1)
        runner.tryOneLine()
        try await wait { runner.whisperView?.scene == .room }
        XCTAssertEqual(runner.oneLine?.page.text, "Открой холодильник без единого скрипа.")
        try await sayFirstLine(to: mic, runner: runner)
        try await wait { recognizer.inFlight == 1 }
        runner.leave()
        XCTAssertEqual(runner.retainedAudioSampleCount, 0)
        XCTAssertNil(runner.oneLine)
        runner.choose(0)
        runner.tryOneLine()
        try await wait { runner.whisperView?.scene == .room }
        recognizer.releaseAll(with: "stale reply")
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        XCTAssertEqual(runner.oneLine?.page.text, "Пройди мимо спящего барсука.")
        XCTAssertNil(runner.oneLine?.aloud)
        XCTAssertNil(runner.oneLine?.previousMatches)
        XCTAssertEqual(runner.writing, 0)
        XCTAssertTrue(runner.whisperView?.lines.isEmpty == true)
        runner.leave()
    }

    func testOneLineRefusesOtherRoundsAndClearsStateWhenMicrophoneAccessFails() async throws {
        let mic = FakeGameMicrophone()
        let runner = GameRunner(
            language: .english, dictationLanguages: ["en", "ru"], defaults: harness.defaults,
            makeMicrophone: { _ in mic }, output: FakeGameNoiseOutput(), recognizer: ScriptedGameRecognizer(),
            requestMicrophoneAccess: { Task { false } }, streamStallTimeout: nil
        )
        runner.chooseRound(.twoLanguages)
        XCTAssertEqual(runner.round, .twoLanguages)
        runner.tryOneLine()
        XCTAssertNil(runner.oneLine)
        XCTAssertFalse(runner.isStarting)
        runner.chooseRound(.whisper)
        runner.tryOneLine()
        try await wait { !runner.isStarting && runner.problem != nil }
        XCTAssertNil(runner.oneLine)
        XCTAssertNil(runner.whisperView)
        XCTAssertEqual(mic.startCount, 0)
        runner.leave()
    }

    private func sayFirstLine(to mic: FakeGameMicrophone, runner: GameRunner) async throws {
        try await emitFrames(42, amplitude: 0.001, to: mic, runner: runner)
        XCTAssertEqual(runner.whisperView?.delivery, .spoken)
        let target = runner.consumedFrameCount + 40
        for index in 0..<40 { mic.emit(Self.toneFrame(amplitude: 0.16, frameIndex: index)) }
        try await wait { runner.consumedFrameCount == target }
        runner.say(.next)
        XCTAssertEqual(runner.whisperView?.lines.first?.verdict, .spoken)
    }

    // MARK: - Helpers

    private static func frame(amplitude: Float) -> [Float] {
        [Float](repeating: amplitude, count: GameRunner.frameSamples)
    }

    /// 50 ms sine-wave frame at `frequency` Hz so high-pass loudness analysis
    /// (`LoudnessEnvelope`, 100 Hz HPF) sees genuine AC speech energy.
    private static func toneFrame(
        amplitude: Float,
        frequency: Double = 440,
        frameIndex: Int
    ) -> [Float] {
        let base = frameIndex * GameRunner.frameSamples
        let scale = 2.0 * Double.pi * frequency / Double(GameRunner.sampleRate)
        return (0..<GameRunner.frameSamples).map { offset in
            amplitude * Float(sin(scale * Double(base + offset)))
        }
    }

    /// Number of 50 ms speech frames guaranteed to satisfy both `heard >= 0.4 s`
    /// and `part >= 0.6` at the default reading pace (14.5 chars/s), plus safety margin.
    private static func speechFramesNeeded(for text: String) -> Int {
        let secondsForPart = (Double(text.count) * 0.75) / 14.5
        let seconds = max(0.6, secondsForPart)
        return max(12, Int(ceil(seconds / 0.05)) + 2)
    }

    private func emitFrames(
        _ count: Int,
        amplitude: Float,
        to mic: FakeGameMicrophone,
        runner: GameRunner,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let target = runner.consumedFrameCount + count
        for _ in 0..<count {
            mic.emit(Self.frame(amplitude: amplitude))
        }
        // A story waits here thousands of times, so it looks at once and sleeps
        // only when a frame takes unusually long.
        let soon = ContinuousClock.now.advanced(by: .milliseconds(50))
        while runner.consumedFrameCount < target, ContinuousClock.now < soon { await Task.yield() }
        try await wait(file: file, line: line) { runner.consumedFrameCount >= target }
    }

    private func shouldSpeak(
        for view: FfiGameView,
        pages: [String],
        pageSpeechFrames: inout Int,
        lastPage: inout UInt32?
    ) -> Bool {
        guard view.scene == .page else {
            lastPage = nil
            pageSpeechFrames = 0
            return false
        }
        if lastPage != view.page {
            lastPage = view.page
            pageSpeechFrames = 0
        }
        let pageIndex = Int(view.page)
        let text = pageIndex < pages.count ? pages[pageIndex] : ""
        let words = text.split(whereSeparator: \.isWhitespace).count
        let neededFrames = Self.speechFramesNeeded(for: text)
        let reads = pageSpeechFrames < neededFrames || Int(view.inked) + 1 < words
        if reads {
            pageSpeechFrames += 1
        }
        return reads
    }

    private func installReadyVoice(on state: AppState) {
        let embedding = [Float](repeating: 1.0 / 16.0, count: VoiceLockGate.embeddingDimension)
        let profile = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: VoiceLockGate.defaultRequiredEnrolledSeconds + 1,
            sampleCount: 4,
            enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = [VoiceLockProfileStore.defaultDeviceKey: profile]
        state.voiceLockProfile = profile
    }

    private func playToEnd(
        runner: GameRunner,
        mic: FakeGameMicrophone,
        output: any GameNoiseOutput,
        pages: [String]
    ) async throws {
        try await wait {
            if case .comes = runner.view?.scene { return true }
            return runner.view?.scene == .room || runner.view?.scene == .page
        }
        var pageSpeechFrames = 0
        var lastPage: UInt32?
        for _ in 0..<20 * 60 * 5 {
            guard let view = runner.view else { break }
            if view.scene == .over { return }
            let reads = shouldSpeak(for: view, pages: pages, pageSpeechFrames: &pageSpeechFrames, lastPage: &lastPage)
            let levelDB: Double = if reads {
                -20
            } else {
                max(output.currentPlayed() - 20, -60)
            }
            let amplitude = Float(pow(10, levelDB / 20))
            try await emitFrames(1, amplitude: amplitude, to: mic, runner: runner)
        }
        XCTFail("story did not reach .over (stuck in \(String(describing: runner.view?.scene)))")
    }

    /// What the capture does before it opens a microphone: whether the game
    /// still had its own then, and how long the answer took.
    private static func askForDevice(
        _ device: @escaping @Sendable () -> AudioDeviceID?,
        while mic: BlockingLifecycleMicrophone
    ) -> Task<(isOpen: Bool, took: Duration), Never> {
        Task.detached { () -> (isOpen: Bool, took: Duration) in
            let asked = ContinuousClock.now
            _ = device()
            return (isOpen: mic.isOpen, took: asked.duration(to: .now))
        }
    }

    /// Reads on until the radio plays on the third page.
    private func playToTheRadio(
        runner: GameRunner,
        mic: FakeGameMicrophone,
        output: any GameNoiseOutput,
        pages: [String]
    ) async throws {
        try await wait { runner.view != nil }
        var pageSpeechFrames = 0
        var lastPage: UInt32?
        for _ in 0..<600 {
            guard let view = runner.view else { break }
            if view.scene == .page, view.page == 2, view.isNoisy { break }
            let reads = shouldSpeak(for: view, pages: pages, pageSpeechFrames: &pageSpeechFrames, lastPage: &lastPage)
            let levelDB = reads ? -20.0 : max(output.currentPlayed() - 20.0, -60.0)
            try await emitFrames(1, amplitude: Float(pow(10, levelDB / 20)), to: mic, runner: runner)
        }
        try await wait { runner.view?.scene == .page && runner.view?.page == 2 }
    }

    private func allFiles(under root: URL) -> Set<String> {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        var found: Set<String> = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                found.insert(url.path)
            }
        }
        return found
    }

    private func makeEnvironment(mediaDriver: any MediaTransportDriving) -> AppEnvironment {
        AppEnvironment(
            defaults: harness.defaults,
            paths: AppPaths(root: harness.root),
            permissions: harness.permissions,
            accessibilityManager: harness.accessibilityManager,
            hotkeyMonitor: harness.monitor,
            mediaTransportDriver: mediaDriver,
            inserter: harness.inserter,
            overlay: harness.overlay,
            makeSounds: { [sounds = harness.sounds] _ in sounds },
            makeCapture: { [capture = harness.capture] _, _, _, _, _ in capture },
            transcribe: { _ in { _ in ASRResult(text: "", audioDuration: 1, processingDuration: 0) } },
            permissionPollInterval: 0,
            modelDownloader: harness.downloader,
            requestMicrophoneAccess: { true },
            openMicrophoneSettings: {},
            activateApplication: {},
            workspaceNotifications: harness.workspaceNotifications,
            notifications: harness.notifications,
            importRecognizer: harness.importEngine,
            copiedText: harness.copiedText,
            clipboardRestoreReporter: harness.clipboardRestoreReporter,
            announcer: harness.announcer,
            playSystemAudioProbe: {},
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
    }

    private func readFirstPage(_ runner: GameRunner, into mic: FakeGameMicrophone) async throws {
        runner.begin()
        try await awaitEvent { runner.view?.scene == .room }
        mic.emit(Array(repeating: 0.001, count: 42 * GameRunner.frameSamples))
        try await awaitEvent { runner.view?.scene == .page }
        try await readOpenPage(runner, into: mic)
    }

    private func readOpenPage(_ runner: GameRunner, into mic: FakeGameMicrophone) async throws {
        let page = try XCTUnwrap(runner.view?.page)
        let frames = Self.speechFramesNeeded(for: runner.stories[runner.story].pages[Int(page)])
        let target = runner.consumedFrameCount + frames
        mic.emit(Array(repeating: 0.1, count: frames * GameRunner.frameSamples))
        try await awaitEvent { runner.consumedFrameCount == target }
        runner.say(.next)
        XCTAssertEqual(runner.writing, 1)
    }

    /// Advance only on an observed event. The deadline just bounds a missing callback.
    private func awaitEvent(
        file: StaticString = #filePath, line: UInt = #line, _ happened: () -> Bool
    ) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(60))
        while !happened() {
            guard ContinuousClock.now < limit else {
                XCTFail("Expected event never arrived", file: file, line: line)
                throw WaitTimeout()
            }
            await Task.yield()
        }
    }

    private func wait(
        file: StaticString = #filePath,
        line: UInt = #line,
        until done: () async -> Bool
    ) async throws {
        for _ in 0..<12_000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("condition was not met in time", file: file, line: line)
        throw WaitTimeout()
    }
}

// MARK: - Test doubles

@MainActor
private final class GamePermissionPrompt {
    private var reply: CheckedContinuation<Bool, Never>?
    var isWaiting: Bool { reply != nil }

    func ask() async -> Bool {
        await withCheckedContinuation { reply = $0 }
    }

    func grant() {
        reply?.resume(returning: true)
        reply = nil
    }
}

/// Stall the second half of one negative poll on the permission queue.
private final class DelayedRefusal: PermissionReading, Sendable {
    private struct State {
        var hold = false
        var blocked = false
        var granted = false
        var rechecked = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let gate = DispatchSemaphore(value: 0)
    var accessibilityGranted: Bool { true }
    var blocked: Bool { state.withLock { $0.blocked } }
    var rechecked: Bool { state.withLock { $0.rechecked } }
    func holdNextRefusal() { state.withLock { $0.hold = true } }
    func grant() { state.withLock { $0.granted = true } }
    func release() { gate.signal() }

    var microphoneGranted: Bool {
        state.withLock { reading in
            if reading.granted { reading.rechecked = true }
            return reading.granted
        }
    }

    var microphoneRefused: Bool {
        let hold = state.withLock { reading in
            guard reading.hold else { return false }
            reading.hold = false
            reading.blocked = true
            return true
        }
        if hold { XCTAssertEqual(gate.wait(timeout: .now() + 10), .success) }
        return false
    }
}

private final class SlowPermissions: PermissionReading, Sendable {
    private let waiting = OSAllocatedUnfairLock(initialState: false)
    private let started = OSAllocatedUnfairLock(initialState: false)
    private let done = OSAllocatedUnfairLock(initialState: false)
    private let gate = DispatchSemaphore(value: 0)
    var entered: Bool { started.withLock { $0 } }
    var finished: Bool { done.withLock { $0 } }
    var accessibilityGranted: Bool { true }
    var microphoneRefused: Bool { false }
    func hold() { waiting.withLock { $0 = true } }
    func release() { gate.signal() }
    var microphoneGranted: Bool {
        if waiting.withLock({ $0 }) {
            started.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 2)
            done.withLock { $0 = true }
        }
        return true
    }
}

private final class FakeGameMicrophone: MeetingAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var onBlock: (@Sendable (MeetingAudioBlock) -> Void)?
    private var onFailure: (@Sendable (MeetingSourceFailure) -> Void)?
    private var _startCount = 0
    private var _stopCount = 0
    var startError: MeetingSourceFailure?

    var deviceName: String? { "Fake Game Mic" }
    var startCount: Int { lock.withLock { _startCount } }
    var stopCount: Int { lock.withLock { _stopCount } }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        try lock.withLock {
            if let startError { throw startError }
            _startCount += 1
            self.onBlock = onBlock
            self.onFailure = onFailure
        }
    }

    func stop() {
        lock.withLock {
            _stopCount += 1
            onBlock = nil
            onFailure = nil
        }
    }

    func emit(_ samples: [Float]) {
        let handler = lock.withLock { onBlock }
        handler?(MeetingAudioBlock(hostNanoseconds: nil, samples: samples))
    }

    func fail(_ failure: MeetingSourceFailure) {
        let handler = lock.withLock { onFailure }
        handler?(failure)
    }
}

/// Fake microphone whose `start()` and `stop()` can be held, as headphones
/// that wake hold them.
private final class BlockingLifecycleMicrophone: MeetingAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _holdStart = false
    private var _holdStop = false
    private var _isStartWaiting = false
    private var _isStopWaiting = false
    private var _isOpen = false
    private var _stops = 0
    private var handler: (@Sendable (MeetingAudioBlock) -> Void)?
    var stops: Int { lock.withLock { _stops } }

    func emit(_ samples: [Float]) {
        let callback = lock.withLock { handler }
        callback?(MeetingAudioBlock(hostNanoseconds: nil, samples: samples))
    }
    private var startGate = DispatchSemaphore(value: 0)
    private var stopGate = DispatchSemaphore(value: 0)

    var deviceName: String? { "Blocking Game Mic" }
    var holdStart: Bool {
        get { lock.withLock { _holdStart } }
        set { lock.withLock { _holdStart = newValue } }
    }
    var holdStop: Bool {
        get { lock.withLock { _holdStop } }
        set { lock.withLock { _holdStop = newValue } }
    }
    var isStartWaiting: Bool { lock.withLock { _isStartWaiting } }
    var isStopWaiting: Bool { lock.withLock { _isStopWaiting } }
    var isOpen: Bool { lock.withLock { _isOpen } }

    func releaseStart() {
        startGate.signal()
    }

    func releaseStop() {
        stopGate.signal()
    }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure _: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        let shouldWait = lock.withLock { () -> Bool in
            handler = onBlock
            if _holdStart {
                _isStartWaiting = true
                return true
            }
            return false
        }
        if shouldWait {
            startGate.wait()
            lock.withLock { _isStartWaiting = false }
        }
        lock.withLock { _isOpen = true }
    }

    func stop() {
        let shouldWait = lock.withLock { () -> Bool in
            if _holdStop {
                _isStopWaiting = true
                return true
            }
            return false
        }
        if shouldWait {
            stopGate.wait()
            lock.withLock { _isStopWaiting = false }
        }
        lock.withLock {
            _isOpen = false
            _stops += 1
            handler = nil
        }
    }
}

/// Loudspeakers that make no sound. Opening one can be held, as headphones
/// that wake hold it.
private final class FakeSpeakers: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var _opened: [FakeSpeaker] = []
    private var onChange: (@Sendable () -> Void)?
    private var holdsNext = false
    private var _isOpening = false

    var opened: [FakeSpeaker] { lock.withLock { _opened } }
    var isOpening: Bool { lock.withLock { _isOpening } }

    func open(_ playback: GamePlayback, onChange: @escaping @Sendable () -> Void) -> any GameSpeaker {
        let holds = lock.withLock { () -> Bool in
            self.onChange = onChange
            let holds = holdsNext
            holdsNext = false
            _isOpening = holds
            return holds
        }
        if holds {
            gate.wait()
            lock.withLock { _isOpening = false }
        }
        let speaker = FakeSpeaker(playback: playback)
        lock.withLock { _opened.append(speaker) }
        return speaker
    }

    func holdNext() { lock.withLock { holdsNext = true } }
    func release() { gate.signal() }
    func changeDevice() {
        let handler = lock.withLock { onChange }
        handler?()
    }
}

/// Takes blocks faster than the clock and remembers the loudest sample.
private final class FakeSpeaker: GameSpeaker, @unchecked Sendable {
    let rate: UInt32 = 24_000
    private let timer = DispatchSource.makeTimerSource(queue: .global())
    private let lock = NSLock()
    private var _blocks = 0
    private var _loudest: Float = 0
    private var _isClosed = false

    init(playback: GamePlayback) {
        render(playback)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.render(playback) }
        timer.resume()
    }

    var blocks: Int { lock.withLock { _blocks } }
    var loudest: Float { lock.withLock { _loudest } }
    var isClosed: Bool { lock.withLock { _isClosed } }

    private func render(_ playback: GamePlayback) {
        var samples = [Float](repeating: 1, count: 1_200)
        samples.withUnsafeMutableBufferPointer { playback.render($0) }
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        lock.withLock {
            _blocks += 1
            _loudest = max(_loudest, peak)
        }
    }

    func close() {
        timer.cancel()
        lock.withLock { _isClosed = true }
    }
}

private final class FakeGameNoiseOutput: GameNoiseOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var _reads = 0
    var reads: Int { lock.withLock { _reads } }
    private var basePlayed: Double
    private var activeShares: [FfiGuestShare] = []
    private var currentVolume: Double = 0
    private var _startLanguages: [AppLanguage] = []
    private var _volumeCalls: [(volume: Double, seconds: Double)] = []
    private var _pauseDelays: [Double] = []
    private var _stopCount = 0

    init(played: Double = -17) {
        self.basePlayed = played
    }

    var startLanguages: [AppLanguage] { lock.withLock { _startLanguages } }
    var volumeCalls: [(volume: Double, seconds: Double)] { lock.withLock { _volumeCalls } }
    var pauseDelays: [Double] { lock.withLock { _pauseDelays } }
    var stopCount: Int { lock.withLock { _stopCount } }

    private var route: (@MainActor @Sendable () -> Void)?
    var routeChange: (@MainActor @Sendable () -> Void)? { lock.withLock { route } }

    func observeOutput(_ visible: Bool) {}

    func watchRoute(_ change: @escaping @MainActor @Sendable () -> Void) {
        lock.withLock { route = change }
    }

    func start(language: AppLanguage) {
        lock.withLock { _startLanguages.append(language) }
    }

    func setGuests(_ shares: [FfiGuestShare], seconds _: Double) {
        lock.withLock { activeShares = shares }
    }

    func setVolume(_ volume: Double, seconds: Double) {
        lock.withLock {
            currentVolume = volume
            _volumeCalls.append((volume, seconds))
        }
    }

    func pause(after seconds: Double) {
        lock.withLock { _pauseDelays.append(seconds) }
    }

    func currentPlayed() -> Double {
        lock.withLock {
            _reads += 1
            guard basePlayed > -120, !activeShares.isEmpty, currentVolume > 0 else {
                return -120
            }
            return max(-120, basePlayed + 20 * log10(currentVolume))
        }
    }

    func loud(_ guest: FfiGuest) -> Double {
        lock.withLock {
            guard currentVolume > 0, activeShares.contains(where: { $0.guest == guest && $0.share > 0 }) else {
                return 0
            }
            return min(1, currentVolume)
        }
    }

    func stop() {
        lock.withLock {
            _stopCount += 1
            activeShares = []
            currentVolume = 0
        }
    }
}

/// Fake noise output that simulates wall-clock fade ramps and pause teardown
/// so tests verify actual delivered loudness against a clock.
private final class ClockedFakeGameNoiseOutput: GameNoiseOutput, @unchecked Sendable {
    private let lock = NSLock()
    private let basePlayed: Double
    private var activeShares: [FfiGuestShare] = []
    private var startVolume: Double = 0
    private var targetVolume: Double = 0
    private var rampStartedAt: ContinuousClock.Instant = .now
    private var rampDuration: Double = 0
    private var silencedAt: ContinuousClock.Instant?
    private var _volumeCalls: [(volume: Double, seconds: Double)] = []
    private var _pauseDelays: [Double] = []
    private var _stopCount = 0

    init(played: Double = -17) {
        self.basePlayed = played
    }

    var volumeCalls: [(volume: Double, seconds: Double)] { lock.withLock { _volumeCalls } }
    var pauseDelays: [Double] { lock.withLock { _pauseDelays } }
    var stopCount: Int { lock.withLock { _stopCount } }

    func observeOutput(_ visible: Bool) {}

    func watchRoute(_ change: @escaping @MainActor @Sendable () -> Void) {}

    func start(language _: AppLanguage) {
        lock.withLock { silencedAt = nil }
    }

    func setGuests(_ shares: [FfiGuestShare], seconds _: Double) {
        lock.withLock { activeShares = shares }
    }

    func setVolume(_ volume: Double, seconds: Double) {
        lock.withLock {
            let now = ContinuousClock.now
            _volumeCalls.append((volume, seconds))
            if volume > 0 {
                // Apply positive levels immediately so fast-forwarded setup
                // reaches noisy pages without waiting real wall-clock seconds.
                startVolume = volume
                targetVolume = volume
                rampStartedAt = now
                rampDuration = 0
                silencedAt = nil
            } else {
                // Enforce real wall-clock ramp timing for silence/halt fades.
                startVolume = volumeLocked(at: now)
                targetVolume = 0
                rampStartedAt = now
                rampDuration = max(0, seconds)
            }
        }
    }

    func pause(after seconds: Double) {
        lock.withLock {
            _pauseDelays.append(seconds)
            let delayMs = GameSoundPlayer.pauseDelayMilliseconds(for: seconds)
            silencedAt = ContinuousClock.now.advanced(by: .milliseconds(delayMs))
        }
    }

    func currentPlayed() -> Double {
        lock.withLock {
            let now = ContinuousClock.now
            if let silencedAt, now >= silencedAt { return -120 }
            let volume = volumeLocked(at: now)
            guard basePlayed > -120, !activeShares.isEmpty, volume > 0.0001 else {
                return -120
            }
            return max(-120, basePlayed + 20 * log10(volume))
        }
    }

    func loud(_ guest: FfiGuest) -> Double {
        lock.withLock {
            let volume = volumeLocked(at: .now)
            guard volume > 0, activeShares.contains(where: { $0.guest == guest && $0.share > 0 }) else {
                return 0
            }
            return min(1, volume)
        }
    }

    func stop() {
        lock.withLock {
            _stopCount += 1
            activeShares = []
            startVolume = 0
            targetVolume = 0
            rampDuration = 0
            silencedAt = .now
        }
    }

    private func volumeLocked(at now: ContinuousClock.Instant) -> Double {
        guard rampDuration > 0 else { return targetVolume }
        let elapsed = rampStartedAt.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let fraction = min(1, max(0, seconds / rampDuration))
        return startVolume + (targetVolume - startVolume) * fraction
    }
}

private final class ScriptedGameRecognizer: GameRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    var rawWithVoice: (@Sendable ([Float]) -> String?) = { _ in "" }
    var rawWithoutVoice: (@Sendable ([Float]) -> String?) = { _ in "" }
    var cleanText: (@Sendable (String) -> String) = { $0 }
    var onRecognize: (@Sendable (Bool, String?) -> Void)?
    private var _withVoiceCalls = 0
    private var _withoutVoiceCalls = 0
    private var _cleanCalls = 0

    var withVoiceCalls: Int { lock.withLock { _withVoiceCalls } }
    var withoutVoiceCalls: Int { lock.withLock { _withoutVoiceCalls } }
    var cleanCalls: Int { lock.withLock { _cleanCalls } }

    func recognize(samples: [Float], withVoice: Bool, deviceUID: String?) async -> String? {
        onRecognize?(withVoice, deviceUID)
        if withVoice {
            lock.withLock { _withVoiceCalls += 1 }
            return rawWithVoice(samples)
        } else {
            lock.withLock { _withoutVoiceCalls += 1 }
            return rawWithoutVoice(samples)
        }
    }

    @MainActor
    func cleaner() -> @Sendable (String) -> String {
        { [self, cleanText] raw in
            lock.withLock { _cleanCalls += 1 }
            return cleanText(raw)
        }
    }
}

private final class BlockingGameRecognizer: GameRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<String?, Never>] = []
    private var _totalCalls = 0
    private var _maxConcurrent = 0

    var inFlight: Int { lock.withLock { waiters.count } }
    var totalCalls: Int { lock.withLock { _totalCalls } }
    var maxConcurrent: Int { lock.withLock { _maxConcurrent } }

    func recognize(samples _: [Float], withVoice _: Bool, deviceUID _: String?) async -> String? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                _totalCalls += 1
                waiters.append(continuation)
                _maxConcurrent = max(_maxConcurrent, waiters.count)
            }
        }
    }

    func releaseAll(with text: String?) {
        let pending = lock.withLock { () -> [CheckedContinuation<String?, Never>] in
            let current = waiters
            waiters = []
            return current
        }
        for waiter in pending {
            waiter.resume(returning: text)
        }
    }

    @MainActor
    func cleaner() -> @Sendable (String) -> String { { $0 } }
}

private final class SelectiveBlockingGameRecognizer: GameRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    var holdWithoutVoiceIndex: Int?
    private let holdWithVoiceIndex: Int
    private var withVoiceIndex = 0
    private var activeCalls = 0
    private var _maxConcurrent = 0
    private var _withoutVoiceCalls = 0
    private var heldContinuation: CheckedContinuation<String?, Never>?

    var scriptWithVoice: (@Sendable (Int) -> String?) = { _ in "" }
    var rawWithoutVoice: (@Sendable ([Float]) -> String?) = { _ in "" }
    var cleanText: (@Sendable (String) -> String) = { $0 }

    init(holdWithVoiceIndex: Int) {
        self.holdWithVoiceIndex = holdWithVoiceIndex
    }

    var isHeld: Bool { lock.withLock { heldContinuation != nil } }
    var maxConcurrent: Int { lock.withLock { _maxConcurrent } }
    var withoutVoiceCalls: Int { lock.withLock { _withoutVoiceCalls } }

    func recognize(samples: [Float], withVoice: Bool, deviceUID _: String?) async -> String? {
        let index: Int? = lock.withLock {
            activeCalls += 1
            _maxConcurrent = max(_maxConcurrent, activeCalls)
            if withVoice {
                let current = withVoiceIndex
                withVoiceIndex += 1
                return current
            }
            _withoutVoiceCalls += 1
            return nil
        }
        defer { lock.withLock { activeCalls -= 1 } }

        if let index {
            if index == holdWithVoiceIndex {
                return await withCheckedContinuation { continuation in
                    lock.withLock { heldContinuation = continuation }
                }
            }
            return scriptWithVoice(index)
        }
        if withoutVoiceCalls - 1 == holdWithoutVoiceIndex {
            return await withCheckedContinuation { continuation in
                lock.withLock { heldContinuation = continuation }
            }
        }
        return rawWithoutVoice(samples)
    }

    func releaseHeld(with text: String?) {
        let waiter = lock.withLock { () -> CheckedContinuation<String?, Never>? in
            let current = heldContinuation
            heldContinuation = nil
            return current
        }
        waiter?.resume(returning: text)
    }

    @MainActor
    func cleaner() -> @Sendable (String) -> String { cleanText }
}

private final class RecordingGameVoice: GameVoiceModel {
    private let resident = OSAllocatedUnfairLock(initialState: false)
    var loaded: Bool { resident.withLock { $0 } }

    func speakerConditioning(
        samples: [Float], profile: VoiceLockProfile, modelDirectory: URL
    ) async -> SpeakerConditioning? {
        resident.withLock { $0 = true }
        return SpeakerConditioning(ownerEmbedding: profile.embedding)
    }

    func unload() async {
        resident.withLock { $0 = false }
    }
}

private final class ConditioningRecognizer: DictationRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _prepared = false
    private var _prepareCalls = 0
    private var _prepareCancelled = false
    private var _idleUnloads = 0
    var prepareCancelled: Bool { lock.withLock { _prepareCancelled } }
    var idleUnloads: Int { lock.withLock { _idleUnloads } }
    private var _calls: [(withVoice: Bool, samplesCount: Int, fddtCount: Int)] = []
    private var _lastSamples: [Float] = []
    private var _withVoiceSamples: [[Float]] = []
    var withVoiceSamples: [[Float]] { lock.withLock { _withVoiceSamples } }
    private var _observer: AsyncStream<Bool>.Continuation?
    private var _scriptedWithVoiceText = "nineteen birds on the roof"
    private var _scriptedWithoutVoiceText = "honk honk"
    private var _reportsUsedSpeakerConditioning = true
    private var _holdFirstWithVoiceUntilYield = false
    private var _holdWithVoiceUntilYield = false
    private var _givesWayOnce = false
    private var _inFlightWithVoice = 0
    private var _yieldedCalls = 0

    var calls: [(withVoice: Bool, samplesCount: Int, fddtCount: Int)] { lock.withLock { _calls } }
    var lastSamples: [Float] { lock.withLock { _lastSamples } }
    var prepareCalls: Int { lock.withLock { _prepareCalls } }
    var hasReadinessObserver: Bool { lock.withLock { _observer != nil } }
    var inFlightWithVoice: Int { lock.withLock { _inFlightWithVoice } }
    var yieldedCalls: Int { lock.withLock { _yieldedCalls } }
    var scriptedWithVoiceText: String {
        get { lock.withLock { _scriptedWithVoiceText } }
        set { lock.withLock { _scriptedWithVoiceText = newValue } }
    }
    var scriptedWithoutVoiceText: String {
        get { lock.withLock { _scriptedWithoutVoiceText } }
        set { lock.withLock { _scriptedWithoutVoiceText = newValue } }
    }
    var reportsUsedSpeakerConditioning: Bool {
        get { lock.withLock { _reportsUsedSpeakerConditioning } }
        set { lock.withLock { _reportsUsedSpeakerConditioning = newValue } }
    }
    var holdFirstWithVoiceUntilYield: Bool {
        get { lock.withLock { _holdFirstWithVoiceUntilYield } }
        set { lock.withLock { _holdFirstWithVoiceUntilYield = newValue } }
    }
    var holdWithVoiceUntilYield: Bool {
        get { lock.withLock { _holdWithVoiceUntilYield } }
        set { lock.withLock { _holdWithVoiceUntilYield = newValue } }
    }

    /// The next writing with a voice gives way, though no dictation runs any more.
    var givesWayOnce: Bool {
        get { lock.withLock { _givesWayOnce } }
        set { lock.withLock { _givesWayOnce = newValue } }
    }

    var isPrepared: Bool { get async { lock.withLock { _prepared } } }
    var isBusy: Bool { get async { lock.withLock { _inFlightWithVoice > 0 } } }
    nonisolated var hasSpeakerConditioning: Bool { true }

    func readinessChanges() async -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let current = lock.withLock { () -> Bool in
                _observer = continuation
                return _prepared
            }
            continuation.yield(current)
        }
    }

    func setReady(_ ready: Bool) async {
        let observer = lock.withLock { () -> AsyncStream<Bool>.Continuation? in
            _prepared = ready
            return _observer
        }
        observer?.yield(ready)
    }

    var beforePrepare: (@Sendable () async -> Void)?

    func prepare(modelDirectory _: URL) async throws {
        lock.withLock { _prepareCalls += 1 }
        if let beforePrepare {
            let independent = Task.detached { await beforePrepare() }
            await independent.value
        }
        lock.withLock {
            _prepared = true
            _prepareCancelled = Task.isCancelled
        }
    }

    func transcribe(fileURL _: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func transcribe(samples _: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func warmUpInference() async throws {}

    func unload() async {
        await setReady(false)
    }

    func unloadIfIdle() async -> Bool {
        await setReady(false)
        lock.withLock { _idleUnloads += 1 }
        return true
    }

    func transcribeTimed(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?,
        marks _: Bool,
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        let withVoice = speakerConditioning != nil
        let fddtCount = speakerConditioning?.fddt.count ?? 0
        let givesWay = lock.withLock { () -> Bool in
            guard withVoice, _givesWayOnce else { return false }
            _givesWayOnce = false
            _yieldedCalls += 1
            return true
        }
        if givesWay { throw ASREngineError.cancelled }
        let shouldHold: Bool = lock.withLock {
            guard withVoice else { return false }
            if _holdFirstWithVoiceUntilYield {
                _holdFirstWithVoiceUntilYield = false
                _inFlightWithVoice += 1
                return true
            }
            if _holdWithVoiceUntilYield {
                _inFlightWithVoice += 1
                return true
            }
            return false
        }
        if shouldHold {
            defer { lock.withLock { _inFlightWithVoice -= 1 } }
            for _ in 0..<2_000 {
                if shouldYield() {
                    lock.withLock { _yieldedCalls += 1 }
                    throw ASREngineError.cancelled
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let (text, used) = lock.withLock { () -> (String, Bool) in
            _lastSamples = samples
            if withVoice { _withVoiceSamples.append(samples) }
            _calls.append((withVoice, samples.count, fddtCount))
            return (
                withVoice ? _scriptedWithVoiceText : _scriptedWithoutVoiceText,
                withVoice && _reportsUsedSpeakerConditioning
            )
        }
        return ASRResult(
            text: text,
            audioDuration: Double(samples.count) / 16_000,
            processingDuration: 0.01,
            usedSpeakerConditioning: used
        )
    }
}

private final class AppStateTrackingRecognizer: GameRecognizing, @unchecked Sendable {
    private weak var state: AppState?
    private let onStart: @Sendable () -> Void
    private let onExit: @Sendable () -> Void

    @MainActor
    init(
        state: AppState,
        onStart: @escaping @Sendable () -> Void,
        onExit: @escaping @Sendable () -> Void
    ) {
        self.state = state
        self.onStart = onStart
        self.onExit = onExit
    }

    func recognize(samples: [Float], withVoice: Bool, deviceUID: String?) async -> String? {
        onStart()
        defer { onExit() }
        guard let state = await MainActor.run(body: { self.state }) else { return nil }
        return await state.recognizeGamePage(samples: samples, withVoice: withVoice, deviceUID: deviceUID)
    }

    @MainActor
    func cleaner() -> @Sendable (String) -> String { { $0 } }
}
