import AppKit
import DictationCore
import SwiftUI
import XCTest

/// The behavior of the panel: when it is on the screen, when it disappears and what it says out loud.
///
/// The window itself is not involved here - it requires a graphical session, which
/// may not be checked. Everything else is checked completely.
@MainActor
final class OverlayModelTests: XCTestCase {
    private var announcer: FakeAnnouncer!
    private var model: OverlayModel!
    private var visibility: [Bool] = []

    override func setUp() async throws {
        announcer = FakeAnnouncer()
        model = OverlayModel(
            announcer: announcer,
            noticeDuration: .milliseconds(120),
            titleDelay: .milliseconds(60)
        )
        // The one that writes what happens.
        model.size = .normal
        visibility = []
        model.onVisibilityChange = { [weak self] visible in self?.visibility.append(visible) }
    }

    /// Дождаться, что автоскрытие действительно случилось.
    ///
    /// Раньше тесты спали фиксированные 220 мс при сроке показа в 120 мс.
    /// Запаса в 100 мс хватает на своей машине и не хватает загруженному
    /// раннеру: сообщение ещё висело, и проверка падала на ровном месте —
    /// так упал прогон CI на main (31569489197), хотя код был исправен.
    /// Ждём по факту и с большим запасом: быстрая машина проходит за
    /// те же миллисекунды, медленная — просто ждёт дольше.
    private func waitForNoticeToHide(
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if model.notice == nil { return }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("сообщение не убралось само за \(timeout)", file: file, line: line)
    }

    private func waitUntil(
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met within \(timeout)", file: file, line: line)
    }

    // MARK: - Showing and cleaning

    func testScenario001() {
        model.show(.listening, elapsed: 0)
        XCTAssertTrue(model.isVisible)

        model.hide()

        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(visibility, [true, false])
    }

    func testScenario002() {
        model.show(.preparing, elapsed: 0)
        model.show(.listening, elapsed: 0)
        model.show(.transcribing, elapsed: 1)

        XCTAssertEqual(visibility, [true], "the window is raised once per session")
    }

    // MARK: - Counter

    func testScenario003() async throws {
        model.show(.listening, elapsed: 0)
        XCTAssertTrue(model.isTicking)

        // The core communicates once at the beginning of the recording and once at the end.
        // If the panel does not count itself, the entire dictation on it is “0 s”.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertGreaterThan(model.elapsed, 0.4)

        model.show(.transcribing, elapsed: model.elapsed)
        XCTAssertFalse(model.isTicking)
    }

    func testScenario004() {
        model.show(.listening, elapsed: 0)
        XCTAssertTrue(model.isTicking)

        model.hide()

        XCTAssertFalse(model.isTicking)
    }

    // MARK: - Messages

    func testScenario005() async throws {
        model.showNotice(DictationNotice(kind: .warning, message: "Text saved."))
        XCTAssertTrue(model.isVisible)

        try await waitForNoticeToHide()

        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isVisible)
    }

    /// Cleaning up after the session comes immediately after the message.
    ///
    /// If she takes the panel with her, the person does not have time to read that the text
    /// was not inserted and where is it now.
    func testScenario006() {
        model.showNotice(DictationNotice(kind: .failure, message: "Failed to insert text."))

        model.hide()

        XCTAssertTrue(model.isVisible)
        XCTAssertNotNil(model.notice)
    }

    /// Two identical messages in a row.
    ///
    /// Delayed hiding of the first one recognized “its” message from the text and carried it away
    /// from the screen the second one was shown three times shorter than expected.
    func testScenario007() async throws {
        // Your own panel with a long display period. For the general one it is 120 ms, and check
        // limited by thirty milliseconds of reserve: sleep on a loaded machine
        // flies, the message expires honestly, and the test crashes, not the product.
        // What’s important here is not “how much”, but “the second show starts counting down”
        // again” - this means the margin should be such that the difference is visible
        // during any flight.
        let announcer = FakeAnnouncer()
        let model = OverlayModel(announcer: announcer, noticeDuration: .seconds(5))
        let notice = DictationNotice(kind: .warning, message: "Dictation is currently in progress. Please wait for it to finish.")

        model.showNotice(notice)
        try await Task.sleep(for: .milliseconds(50))

        model.showNotice(notice)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertNotNil(model.notice, "the second message disappeared prematurely")
        XCTAssertTrue(model.isVisible)
    }

    func testScenario008() {
        model.showNotice(DictationNotice(kind: .warning, message: "Text saved."))

        model.show(.listening, elapsed: 0)

        XCTAssertNil(model.notice)
        XCTAssertEqual(model.content.mark, .recording)
    }

    /// Delayed hiding belongs to its display.
    ///
    /// Otherwise, it would extinguish the panel of the next dictation that has already begun.
    func testScenario009() async throws {
        model.showNotice(DictationNotice(kind: .info, message: "Hour limit reached."))
        model.show(.listening, elapsed: 0)

        try await Task.sleep(for: .milliseconds(220))

        XCTAssertTrue(model.isVisible, "the ongoing dictation panel has extinguished the tail of the previous message")
    }

    // MARK: - Voice

    /// The microphone opening is a tone, never words. Speech played into an
    /// open microphone was measured in 100% of transcripts: a VoiceOver user's
    /// every dictation began with "Recording."
    func testScenario010() {
        model.show(.listening, elapsed: 0)

        XCTAssertEqual(announcer.messages, [], "nothing is spoken into an open microphone")
        XCTAssertEqual(announcer.cues, 1)
    }

    /// Right after a dictation the microphone can come 0.9 s late. Until it hears, neither the red
    /// sign nor the tone may ask anybody to speak.
    func testNothingAsksToSpeakBeforeTheMicrophoneHears() {
        for elapsed in [0, 0.5, 0.9] {
            model.show(.preparing, elapsed: elapsed)
            XCTAssertEqual(model.content.mark, .starting)
            XCTAssertEqual(announcer.cues, 0)
        }
        model.show(.listening, elapsed: 0)
        XCTAssertEqual(model.content.mark, .recording)
        XCTAssertEqual(announcer.cues, 1)
    }

    /// The counter ticks twice per second; the tone belongs to the take.
    func testScenario011() {
        model.show(.listening, elapsed: 0)
        model.show(.listening, elapsed: 1)
        model.show(.listening, elapsed: 2)

        XCTAssertEqual(announcer.cues, 1)
        XCTAssertEqual(announcer.messages, [])
    }

    func testScenario012() {
        model.show(.listening, elapsed: 0)
        model.hide()

        model.show(.listening, elapsed: 0)

        XCTAssertEqual(announcer.cues, 2, "every take opens the microphone again")
    }

    func testScenario013() {
        let notice = DictationNotice(kind: .failure, message: "Failed to record audio.")

        model.showNotice(notice)

        XCTAssertEqual(announcer.messages, ["Failed to record audio."])
        XCTAssertEqual(announcer.announcements.first?.urgent, true)
    }

    /// A take that lands inside half a second of release is one tone, no
    /// words: about nine words per take used to be spoken around it.
    func testScenario014() async throws {
        model.show(.preparing, elapsed: 0)
        model.show(.listening, elapsed: 0)
        model.show(.transcribing, elapsed: 3)
        model.show(.inserting, elapsed: 3)
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(announcer.messages, [])
        XCTAssertEqual(announcer.cues, 1)
    }

    // MARK: - Hands-free

    /// Going hands-free is one more tone for VoiceOver and a lock on screen.
    func testHandsFreeIsASecondToneAndALock() {
        model.show(.listening, elapsed: 0)

        model.setHandsFree(finishKey: "Right Command")

        XCTAssertEqual(model.content.mark, .handsFree)
        XCTAssertNil(model.content.panelWidth, "still the capsule; the key cap joins the clock")
        XCTAssertEqual(announcer.cues, 2)
        XCTAssertEqual(announcer.messages, [])
    }

    /// Who goes on at once is hands-free before the window has heard that the last take is over.
    func testTheEndOfTheLastTakeDoesNotUnlockTheNext() {
        model.show(.transcribing, elapsed: 3)
        model.setHandsFree(finishKey: "Right Command")
        model.hide()

        model.show(.listening, elapsed: 0)

        XCTAssertEqual(model.content.mark, .handsFree)
    }

    func testLeavingHandsFreeUnlocks() {
        model.show(.listening, elapsed: 0)
        model.setHandsFree(finishKey: "Right Command")

        model.setHandsFree(finishKey: nil)

        XCTAssertEqual(model.content.mark, .recording)
        XCTAssertEqual(announcer.cues, 2, "unlocking is not news; the take ending is")
    }

    // MARK: - Size

    private func drawn() -> CGSize {
        NSHostingView(rootView: OverlayView(model: model)).fittingSize
    }

    func testBothTargetsStayPutAsTheWordsChange() async throws {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        model.rest = .zero
        model.size = .tiny
        model.show(.listening, elapsed: 75)
        model.setHandsFree(finishKey: "Right Command")
        model.setLivePreview(String(repeating: "word ", count: 80))
        let question = try XCTUnwrap(SpokenQuestion(String(repeating: "When? ", count: 40), from: nil, asker: 1))
        model.setQuestion(nil, answered: question)
        model.showSwitches(SwitchMark.Facts().marks)
        model.setPointed(true)
        try await waitUntil { self.model.isPointedAt }
        XCTAssertGreaterThanOrEqual(NamedSwitches.row, 40)
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            for above in [true, false] {
                model.growsUp = above
                let size = drawn()
                XCTAssertEqual(size.width, OverlayStage.room.width, accuracy: 1)
                XCTAssertLessThanOrEqual(size.height, OverlayStage.room.height)
                for facts in [SwitchMark.Facts(onlyMe: false), .init(voice: .unreadable), .init(lips: true, next: true)] {
                    model.showSwitches(facts.marks)
                    XCTAssertEqual(drawn(), size, language.rawValue)
                }
            }
        }
        let withWords = drawn()
        // Switching to one voice stops the live words at once.
        model.setLivePreview(nil)
        XCTAssertNil(model.content.livePreview)
        XCTAssertEqual(drawn(), withWords)
        model.setLivePreview("Tomorrow")
        XCTAssertEqual(drawn(), withWords)
        XCTAssertTrue(announcer.messages.isEmpty)
    }

    func testPeekModeStaysSmallUntilPointedTogglesCaptureExclusionAndShowsCoverNote() async throws {
        model.rest = .zero
        model.size = .small
        model.setLiveWordsConfiguration(alwaysShows: false, cover: nil)

        var pointedEvents: [Bool] = []
        var wordsShownChanges = 0
        model.onPointedChange = { pointedEvents.append($0) }
        model.onWordsShownChange = { wordsShownChanges += 1 }

        model.show(.listening, elapsed: 4)
        model.showSwitches(SwitchMark.Facts().marks)
        model.setLivePreview("Meet me at seven")

        // Small by default: never grows on its own, never marks capture-excluded.
        XCTAssertNil(model.content.livePreview)
        XCTAssertFalse(model.content.showsDictatedWords)
        XCTAssertEqual(drawn(), CGSize(width: 84, height: 32))
        XCTAssertEqual(pointedEvents, [])
        XCTAssertEqual(wordsShownChanges, 0)

        // Pointing reveals words and notifies capture exclusion without VoiceOver speech.
        model.setPointed(true)
        try await waitUntil { self.model.isPointedAt }
        XCTAssertEqual(pointedEvents, [true])
        XCTAssertEqual(wordsShownChanges, 1)
        XCTAssertEqual(model.content.livePreview, "Meet me at seven")
        XCTAssertTrue(model.content.showsDictatedWords)
        XCTAssertGreaterThan(drawn().height, Bauspiel.Size.capsuleHeight)
        XCTAssertTrue(announcer.messages.isEmpty)

        // Turning "Only me" on while pointing swaps words for the cover line and clears capture exclusion.
        model.setLivePreview(nil)
        model.setLiveWordsConfiguration(alwaysShows: false, cover: .voiceLock)
        XCTAssertNil(model.content.livePreview)
        XCTAssertEqual(model.content.liveWordsCover, .voiceLock)
        XCTAssertFalse(model.content.showsDictatedWords)
        XCTAssertEqual(wordsShownChanges, 2)

        // Leaving collapses the window back to its chosen small size.
        model.setPointed(false)
        XCTAssertEqual(pointedEvents, [true, false])
        XCTAssertNil(model.content.liveWordsCover)
        XCTAssertEqual(drawn(), CGSize(width: 84, height: 32))

        // Right-to-left words fit inside the take's stage when pointed.
        model.setLiveWordsConfiguration(alwaysShows: false, cover: nil)
        model.setLivePreview("שלום לכולם ניפגש ליד התחנה בשבע")
        model.setPointed(true)
        try await waitUntil { self.model.isPointedAt }
        let rtlSize = drawn()
        XCTAssertLessThanOrEqual(rtlSize.width, OverlayStage.room.width)
        XCTAssertLessThanOrEqual(rtlSize.height, OverlayStage.room.height)
        XCTAssertTrue(model.content.showsDictatedWords)

        // Take ending while pointer is there clears pointing and collapses cleanly.
        model.show(.transcribing, elapsed: 9)
        XCTAssertFalse(model.isPointedAt)
        XCTAssertEqual(pointedEvents, [true, false, true, false])
        XCTAssertNil(model.content.livePreview)
        XCTAssertFalse(model.content.showsDictatedWords)
        XCTAssertEqual(drawn(), CGSize(width: 84, height: 32))
        XCTAssertTrue(announcer.messages.isEmpty)

        // A passing pointer shorter than `rest` never triggers a peek.
        model.rest = .milliseconds(40)
        model.show(.listening, elapsed: 0)
        let beforePass = pointedEvents.count
        model.setPointed(true)
        model.setPointed(false)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(pointedEvents.count, beforePass)
        XCTAssertFalse(model.isPointedAt)
    }

    func testASmallerWindowIsAsLargeAsItsReedsAndGrowsForANotice() {
        for (size, take) in [
            (DictationOverlaySize.small, CGSize(width: 84, height: 32)), (.tiny, CGSize(width: 44, height: 18)),
        ] {
            model.size = size
            XCTAssertEqual(drawn(), take, "the room is held before the first take")
            for state in [DictationState.preparing, .listening, .transcribing] {
                model.show(state, elapsed: 75)
                XCTAssertEqual(drawn(), take, "\(size), \(state)")
            }
            model.showNotice(DictationNotice(kind: .warning, message: "Another voice"), ofThisTake: true)
            XCTAssertGreaterThanOrEqual(drawn().height, Bauspiel.Size.capsuleHeight)
            model.show(.listening, elapsed: 0)
            XCTAssertEqual(drawn(), take)
            model.hide()
        }
    }

    func testASmallerWindowMakesRoomOnceForTheKeyThatFinishes() {
        model.size = .small
        model.show(.listening, elapsed: 0)
        model.setHandsFree(finishKey: "Right Command")
        XCTAssertEqual(drawn(), CGSize(width: 84, height: 32))
        model.setHandsFree(finishKey: nil)
        model.setHandsFree(finishKey: "Right Command", teaches: true)
        XCTAssertGreaterThan(drawn().width, 84)
        XCTAssertEqual(drawn().height, 32)

        model.size = .tiny
        XCTAssertGreaterThan(drawn().width, 84)
        XCTAssertEqual(drawn().height, 32, "the key does not fit into the tiny one")
        model.show(.transcribing, elapsed: 3)
        XCTAssertEqual(drawn(), CGSize(width: 44, height: 18))
    }

    func testASampleShowsTheSizeAndLeavesByItself() async throws {
        model.size = .tiny
        model.showSample(for: .milliseconds(80))

        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(drawn(), CGSize(width: 44, height: 18))
        XCTAssertEqual(announcer.cues, 0, "no microphone was opened")
        XCTAssertEqual(announcer.messages, [])

        try await waitUntil { !self.model.isVisible }
        XCTAssertFalse(model.isSample)
        XCTAssertEqual(visibility, [true, false])
    }

    func testATakeEndsTheSample() async throws {
        model.showSample(for: .milliseconds(80))
        model.show(.listening, elapsed: 0)

        XCTAssertFalse(model.isSample)
        XCTAssertEqual(model.content.mark, .recording)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(model.isVisible, "the end of the sample has nothing to say to the take")
        XCTAssertEqual(visibility, [true])
    }

    func testASampleNeverCoversWhatTheWindowSays() {
        model.show(.listening, elapsed: 0)
        model.showSample()
        XCTAssertFalse(model.isSample)
        model.hide()

        model.showNotice(DictationNotice(kind: .warning, message: "Text saved."))
        model.showSample()
        XCTAssertFalse(model.isSample)
        XCTAssertNotNil(model.notice)
        model.show(.listening, elapsed: 0)
        model.hide()

        model.setWaiting(WaitingWords(words: "Tuesday at ten.", cause: .targetChanged))
        model.showSample()
        XCTAssertFalse(model.isSample)
        XCTAssertNotNil(model.content.waiting)
    }

    // MARK: - One shape per take

    /// Preparing, listening and transcribing share one capsule.
    func testTheTakeKeepsOneShape() {
        model.show(.preparing, elapsed: 0)
        XCTAssertEqual(model.content.mark, .starting)
        XCTAssertNil(model.content.title)
        XCTAssertNil(model.content.panelWidth)

        model.show(.listening, elapsed: 0)
        XCTAssertEqual(model.content.mark, .recording)
        XCTAssertEqual(model.content.title, "Listening")
        XCTAssertNil(model.content.panelWidth)

        model.show(.transcribing, elapsed: 2)
        XCTAssertEqual(model.content.mark, .closed)
        XCTAssertNil(model.content.title)
        XCTAssertNil(model.content.panelWidth)
    }

    /// A state that outlasts the delay earns its title, and only then words.
    func testATitleWaitsOutTheDelay() async throws {
        model.show(.transcribing, elapsed: 2)
        XCTAssertNil(model.content.title)

        try await waitUntil { self.model.hasLingered }

        XCTAssertEqual(model.content.title, "Writing")
        XCTAssertEqual(model.content.mark, .working)
        XCTAssertNil(model.content.panelWidth)
        XCTAssertEqual(announcer.messages, ["Writing it down"])
    }

    func testASlowMicrophoneEarnsATitleButNoWords() async throws {
        model.show(.preparing, elapsed: 0)

        try await waitUntil { self.model.hasLingered }

        XCTAssertEqual(model.content.title, "Getting ready")
        XCTAssertEqual(announcer.messages, [], "the microphone is opening: nothing is said")
    }

    /// Getting ready, listening and writing change in place, and so does the time of a long take.
    /// Only the key that finishes needs more room.
    func testATakeKeepsItsSizeInEveryLanguage() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            model.show(.listening, elapsed: 0)
            let take = drawn()
            XCTAssertEqual(take.height, Bauspiel.Size.capsuleHeight)
            XCTAssertGreaterThanOrEqual(take.width, Bauspiel.Size.capsuleMinWidth)
            model.show(.listening, elapsed: 75)
            XCTAssertEqual(drawn(), take, "\(language), the time")
            model.setHandsFree(finishKey: "Right Command")
            XCTAssertGreaterThan(drawn().width, take.width, "\(language)")
            XCTAssertLessThanOrEqual(drawn().width, Bauspiel.Size.capsuleMaxWidth, "\(language)")
            for state in [DictationState.preparing, .transcribing] {
                model.show(state, elapsed: 0)
                XCTAssertEqual(drawn(), take, "\(language), \(state)")
            }
            model.setWaitingForEngine(true)
            XCTAssertEqual(drawn(), take, "\(language), the longest word")
            model.setHandsFree(finishKey: nil)
            model.hide()
        }
    }

    /// Waiting for the model is news the moment it is true.
    func testWaitingForTheModelSaysSoAtOnce() {
        model.show(.transcribing, elapsed: 2)
        model.setWaitingForEngine(true)

        XCTAssertEqual(model.content.title, "Getting ready")
        XCTAssertEqual(announcer.messages, ["Waiting for the speech model to load"])
    }

    /// The reeds go and three dots stand there at release: that is what says
    /// the microphone closed.
    func testTheReedsMakeRoomForTheDotsAtRelease() {
        model.show(.listening, elapsed: 4)
        model.updateInputLevel(0.5)
        XCTAssertEqual(model.content.reeds, .listening)
        XCTAssertTrue(model.content.hearsYou)

        model.show(.transcribing, elapsed: 4)
        model.updateInputLevel(0.9)

        XCTAssertEqual(model.loudness, 0, "a closed microphone hears nothing")
        XCTAssertEqual(model.content.reeds, .writing)
        XCTAssertFalse(model.content.hearsYou, "red is the recording light")
        XCTAssertFalse(model.isTicking)
        XCTAssertEqual(model.elapsed, 4)
    }

    func testANewTakeGrowsFromBareGround() {
        model.show(.listening, elapsed: 0)
        grow()
        XCTAssertNotNil(model.reeds.field)
        model.show(.transcribing, elapsed: 1)
        model.hide()

        model.show(.preparing, elapsed: 0)

        XCTAssertNil(model.reeds.field)
        XCTAssertEqual(model.content.reeds, .listening, "it grows as the key goes down")
        XCTAssertFalse(model.content.hearsYou, "and turns red when the microphone is open")
    }

    func testTheMicrophoneOpeningDoesNotPlantAgain() {
        model.show(.preparing, elapsed: 0)
        grow()
        model.show(.listening, elapsed: 0)
        XCTAssertNotNil(model.reeds.field)
    }

    func testWakingWhilePausedCuesOnlyOnResume() {
        for resume in [true, false] {
            let voice = FakeAnnouncer(), window = OverlayModel(announcer: voice)
            window.show(.preparing, elapsed: 0)
            window.setHandsFree(finishKey: "Right Command")
            window.setRamblePaused(true)
            window.show(.listening, elapsed: 0)
            XCTAssertFalse(window.isTicking)
            XCTAssertEqual(voice.cues, 0)
            if resume {
                window.resumeRamble()
                XCTAssertTrue(window.isTicking)
                window.setRamblePaused(true)
                window.resumeRamble()
            }
            window.setRamblePaused(false)
            window.setHandsFree(finishKey: nil)
            window.hide()
            XCTAssertEqual(voice.cues, resume ? 1 : 0)
        }
    }

    func testAPausedLongTakeStillShowsItsTime() {
        model.show(.listening, elapsed: 3)
        model.setRamblePaused(true)
        let short = drawn()
        model.show(.listening, elapsed: 75)
        model.setRamblePaused(true)
        XCTAssertEqual(model.content.reeds, .paused)
        XCTAssertNotNil(model.content.elapsedTimer)
        XCTAssertGreaterThan(drawn().width, short.width)
        XCTAssertLessThanOrEqual(drawn().width, Bauspiel.Size.capsuleMaxWidth)
    }

    func testPausedNobodyIsHeard() {
        model.show(.listening, elapsed: 3)
        model.updateInputLevel(0.5)
        model.setRamblePaused(true)
        XCTAssertEqual(model.loudness, 0)
        model.updateInputLevel(0.5)
        XCTAssertEqual(model.loudness, 0)
        XCTAssertEqual(model.content.reeds, .paused)
        XCTAssertFalse(model.content.hearsYou)
        model.setRamblePaused(false)
        XCTAssertEqual(model.content.reeds, .listening)
        XCTAssertTrue(model.content.hearsYou)
    }

    /// Every still picture of the dots looks whole, and without motion they only stand.
    func testNoDotOfWritingIsEverMissing() {
        for time in stride(from: 0.0, to: 2.4, by: 0.05) {
            let dots = DotsDrawing(size: WritingDots.size, dot: 6, time: time)
            for index in 0..<3 {
                XCTAssertGreaterThanOrEqual(dots.ink(of: index), DotsDrawing.palest - 0.001)
                XCTAssertLessThanOrEqual(dots.ink(of: index), 1.001)
            }
        }
        let still = DotsDrawing(size: WritingDots.size, dot: 6, time: nil)
        XCTAssertEqual((0..<3).map { still.ink(of: $0) }, [1, 1, 1])
    }

    private func grow() {
        model.reeds.turn(to: model.content.reeds)
        model.reeds.move(width: 72, height: 28, at: 0)
    }

    /// VoiceOver never speaks while the microphone is open — not the state,
    /// and not a notice that happens to arrive mid-take either.
    func testVoiceOverNeverSpeaksWhileTheMicrophoneIsOpen() async throws {
        model.show(.preparing, elapsed: 0)
        model.showNotice(DictationNotice(kind: .info, message: "Copied."))
        XCTAssertNil(model.notice, "good news covers nobody who is about to speak")
        model.show(.listening, elapsed: 0)
        model.showNotice(DictationNotice(kind: .warning, message: "Check the microphone."), ofThisTake: true)
        XCTAssertNotNil(model.notice)
        try await waitForNoticeToHide()

        XCTAssertEqual(announcer.messages, [])
        XCTAssertEqual(announcer.cues, 1, "a notice expiring mid-take does not re-open the take")
    }

    /// A failure that ends the take while the panel still shows an open
    /// microphone — capture never started, the device went away, access was
    /// revoked — waits out the open microphone and is said once the take ends.
    func testAFailureThatEndsTheTakeIsSpokenOnceTheMicrophoneCloses() {
        model.show(.preparing, elapsed: 0)
        model.showNotice(DictationNotice(kind: .failure, message: "It broke."), ofThisTake: true)
        XCTAssertEqual(announcer.messages, [], "not into the opening microphone")

        model.hide()

        XCTAssertEqual(announcer.messages, ["It broke."])
        XCTAssertEqual(announcer.announcements.first?.urgent, true)
    }

    func testADisconnectMidTakeIsSpokenOnceTheTakeEnds() async throws {
        model.show(.preparing, elapsed: 0)
        model.show(.listening, elapsed: 0)
        model.showNotice(DictationNotice(kind: .failure, message: "The microphone was disconnected."), ofThisTake: true)
        model.hide()
        try await waitForNoticeToHide()

        XCTAssertEqual(announcer.messages, ["The microphone was disconnected."], "once, not again as it expires")
        XCTAssertEqual(announcer.cues, 1)
    }

    /// The natural retry after a take without words starts while its
    /// notice is still on screen. It is a new take all the same: the
    /// microphone opens with a tone, and the same notice ending it is news.
    func testATakeStartedUnderTheLastNoticeIsANewTake() {
        let model = OverlayModel(announcer: announcer, noticeDuration: .seconds(4), titleDelay: .seconds(4))
        let takenBack = DictationNotice(
            kind: .info,
            message: "Not a word.",
            wordsDidNotLand: false
        )
        for _ in 0..<2 {
            model.show(.preparing, elapsed: 0)
            model.show(.listening, elapsed: 0)
            model.show(.transcribing, elapsed: 2)
            model.showNotice(takenBack, ofThisTake: true)
            model.hide()
        }

        XCTAssertEqual(announcer.cues, 2, "the second take opened the microphone too")
        XCTAssertEqual(announcer.messages, [takenBack.message, takenBack.message])
    }

    /// Preparing can be merged into listening on the way to the panel. A take
    /// that arrives as listening after a closed microphone still opens it.
    func testATakeArrivingAsListeningUnderTheLastNoticeStillCues() {
        let model = OverlayModel(announcer: announcer, noticeDuration: .seconds(4))
        model.show(.listening, elapsed: 0)
        model.show(.transcribing, elapsed: 1)
        model.showNotice(DictationNotice(kind: .failure, message: "Recognition failed."), ofThisTake: true)
        model.hide()

        model.show(.listening, elapsed: 0)

        XCTAssertEqual(announcer.cues, 2)
    }

    /// Locking while the microphone was still starting makes the first tone
    /// the hands-free one. A notice expiring later does not play it again.
    func testHandsFreeFromTheStartIsOneTone() async throws {
        model.show(.preparing, elapsed: 0)
        model.setHandsFree(finishKey: "Right Command")
        model.show(.listening, elapsed: 0)
        model.showNotice(DictationNotice(kind: .warning, message: "The disk is almost full."), ofThisTake: true)
        XCTAssertNotNil(model.notice)
        try await waitForNoticeToHide()

        XCTAssertEqual(announcer.cues, 1)
    }

    // MARK: - The voice sign

    func testScenario024() {
        model.show(.listening, elapsed: 0)
        XCTAssertEqual(model.loudness, 0)

        model.updateInputLevel(-1)
        XCTAssertEqual(model.loudness, 0)
        model.updateInputLevel(0.25)
        let voice = model.loudness
        XCTAssertGreaterThan(voice, 0.5, "a voice bends the reeds")
        model.updateInputLevel(2)
        XCTAssertEqual(model.loudness, 1)
        model.updateInputLevel(0.0001)
        XCTAssertEqual(model.loudness, 0, "a quiet room does not")
    }

    func testScenario025() {
        model.show(.listening, elapsed: 0)
        model.updateInputLevel(0.5)

        model.hide()
        model.show(.listening, elapsed: 0)

        XCTAssertEqual(model.loudness, 0, "a new dictation must not begin with the previous voice")
    }

    func testScenario026() {
        model.show(.transcribing, elapsed: 2)
        XCTAssertTrue(model.isVisible)

        model.show(.inserting, elapsed: 2)

        XCTAssertFalse(model.isVisible, "insertion happens in the destination app, not in the HUD")
        XCTAssertFalse(model.isTicking)
    }

    func testScenario027() async throws {
        let notice = DictationNotice(kind: .warning, message: "Check the microphone.")
        model.showNotice(notice)
        // Второе объявление возможно только после того, как первый показ
        // закончился: пока он на экране, повтор считается дублем и молчит.
        // Фиксированная пауза делала исход зависящим от загрузки машины.
        try await waitForNoticeToHide()

        model.showNotice(notice)

        XCTAssertEqual(
            announcer.messages,
            ["Check the microphone.", "Check the microphone."],
            "an identical warning in a later impression must be announced again"
        )
    }

    func testNoticeDuringRecordingReturnsToLiveHUDAfterExpiry() async throws {
        model.show(.listening, elapsed: 3)
        model.showNotice(DictationNotice(kind: .warning, message: "The disk is almost full."), ofThisTake: true)
        XCTAssertNotNil(model.notice)

        try await Task.sleep(for: .milliseconds(650))

        XCTAssertEqual(model.state, .listening)
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.isVisible)
        XCTAssertTrue(model.isTicking)
        XCTAssertEqual(model.content.mark, .recording)
        XCTAssertGreaterThan(model.elapsed, 3.4, "notice time must remain part of recording time")
    }

    /// A dismissed panel that stays in `.transcribing` keeps describing live
    /// animated work even after AppKit orders its window out.
    func testScenario028() {
        model.show(.transcribing, elapsed: 3)

        model.hide()

        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(
            model.state,
            .idle,
            "a dismissed panel must stop describing an active transcription"
        )
    }

    func testScenario029() {
        model.show(.transcribing, elapsed: 3)
        XCTAssertNotNil(model.visibleContent)

        model.hide()

        XCTAssertNil(
            model.visibleContent,
            "an off-screen panel must not drive RenderBox or Liquid Glass"
        )
    }

    /// The take is over at once, also under what is said of it. That stays for its seconds, and
    /// nothing of the take comes back after it.
    func testScenario030() {
        model.show(.listening, elapsed: 3)
        model.showNotice(DictationNotice(kind: .failure, message: "Recognition failed."), ofThisTake: true)

        model.hide()

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.isVisible)
        XCTAssertNotNil(model.notice)
    }

    func testScenario031() {
        model.show(.transcribing, elapsed: 3)
        model.hide()
        XCTAssertNil(model.visibleContent)

        model.show(.preparing, elapsed: 0)

        XCTAssertTrue(model.isVisible)
        XCTAssertNotNil(
            model.visibleContent,
            "a retained hosting view must rebuild the panel for the next dictation"
        )
    }

    /// Cleanup may follow a failure notice immediately. Let the person read
    /// the notice, then honor that dismissal instead of resurrecting the
    /// completed transcription underneath it.
    func testScenario032() async throws {
        model.show(.transcribing, elapsed: 3)
        model.setWaitingForEngine(true)
        model.showNotice(DictationNotice(kind: .failure, message: "Recognition failed."), ofThisTake: true)

        model.hide()

        XCTAssertTrue(model.isVisible)
        XCTAssertNotNil(model.notice)
        try await waitForNoticeToHide()
        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.isWaitingForEngine)
        XCTAssertFalse(model.isVisible)
        XCTAssertNil(model.visibleContent)
    }

    /// Starting another take ends the previous notice and its seconds. A later
    /// notice must return to that new live session.
    func testScenario033() async throws {
        model.show(.transcribing, elapsed: 3)
        model.showNotice(DictationNotice(kind: .failure, message: "Recognition failed."), ofThisTake: true)
        model.hide()

        model.show(.listening, elapsed: 0)
        XCTAssertNil(model.notice)
        model.showNotice(DictationNotice(kind: .warning, message: "The disk is almost full."), ofThisTake: true)

        try await waitForNoticeToHide()
        XCTAssertEqual(model.state, .listening)
        XCTAssertTrue(model.isVisible)
        XCTAssertTrue(model.isTicking)
    }
}

/// The block while words wait: it stays, it gives way to a new take, and it
/// says how the waiting ended.
@MainActor
final class OverlayModelWaitingTests: XCTestCase {
    private var announcer: FakeAnnouncer!
    private var model: OverlayModel!
    private var visibility: [Bool] = []
    private let waiting = WaitingWords(words: "Ping test", cause: .typingProtected(by: "Terminal"))

    override func setUp() async throws {
        announcer = FakeAnnouncer()
        model = OverlayModel(
            announcer: announcer,
            noticeDuration: .milliseconds(60),
            titleDelay: .milliseconds(60),
            outcomeDuration: .milliseconds(60)
        )
        visibility = []
        model.onVisibilityChange = { [weak self] visible in self?.visibility.append(visible) }
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<12_000 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }

    /// The take that could not land ends like any other: its session hides
    /// the block. The words keep it up.
    func testWaitingWordsOutliveTheTakeThatProducedThem() async throws {
        model.show(.listening, elapsed: 1)
        model.show(.transcribing, elapsed: 1)
        model.setWaiting(waiting)
        model.hide()

        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(model.content.waiting, waiting)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(model.isVisible, "no timer takes the words away")
    }

    /// Two things at once: the failure is said first, and the words that wait stand there after it.
    func testRefusedHistoryOptOutDoesNotLeaveWritingOverAFailedPaste() async throws {
        model.show(.transcribing, elapsed: 4)
        model.showNotice(DictationNotice(kind: .failure, message: "Couldn’t delete your dictations.", reason: .storage))
        XCTAssertNil(model.notice, "it is no news about this take")
        model.hide() // Insertion begins.
        XCTAssertEqual(model.state, .idle)
        XCTAssertNotNil(model.notice)
        model.setWaiting(waiting)
        XCTAssertNil(model.visibleContent?.waiting)

        try await waitUntil { self.model.visibleContent?.waiting == self.waiting }
        XCTAssertNil(model.notice)
        model.setWaiting(nil)
        XCTAssertFalse(model.isVisible)
    }

    /// A notice whose words wait on a card is not a four-second toast: the card says it, and stays.
    func testTheNoticeThatCarriesWaitingWordsIsNotAToast() {
        model.showNotice(DictationNotice(
            kind: .warning,
            topic: .notPasted,
            message: "They wait.",
            recoverableText: "Ping test",
            wordsDidNotLand: true
        ))
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isVisible, "the application hands the words over itself")
    }

    /// The reason interrupts, like every landing that failed. The words are
    /// never read aloud.
    func testVoiceOverHearsTheReasonAndNotTheWords() {
        model.key = .rightCommand
        model.setWaiting(waiting)
        XCTAssertEqual(
            announcer.announcements.filter(\.urgent).map(\.message),
            ["Your last dictation was not pasted. Didn’t paste: Terminal is blocking paste. Right Command copies."]
        )
        XCTAssertFalse(announcer.messages.joined().contains("Ping"))
    }

    /// The block tells its owner the moment it starts and stops showing what
    /// the person said: that is when it leaves and rejoins screen captures.
    func testTheBlockSaysWhenItShowsDictatedWords() {
        var changes = 0
        model.onWordsShownChange = { changes += 1 }
        model.setWaiting(waiting)
        XCTAssertEqual(changes, 1)
        var copied = waiting
        copied.isCopied = true
        model.setWaiting(copied)
        XCTAssertEqual(changes, 1, "still the same words")
        model.setWaiting(nil)
        XCTAssertEqual(changes, 2)
        XCTAssertFalse(model.isVisible)
    }

    /// A new take is the news. The words are in History; the block is the
    /// take's again.
    func testANewTakeTakesTheBlock() {
        model.setWaiting(waiting)
        model.show(.listening, elapsed: 0)
        XCTAssertNil(model.content.waiting)
        XCTAssertEqual(model.content.mark, .recording)
    }

    /// What a click did is said once, then the block leaves.
    func testAnOutcomeIsSaidOnceAndLeaves() async throws {
        let outcome = TakeOutcome.switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil)
        model.showOutcome(outcome)

        XCTAssertEqual(model.content.outcome, outcome)
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(announcer.messages.filter { $0 == outcome.message }.count, 1)

        try await waitUntil { !self.model.isVisible }
        XCTAssertNil(model.outcome)
    }

    /// Words that need a click are not covered by an answer that needs none.
    func testAnOutcomeLeavesWordsThatWaitAlone() {
        model.setWaiting(waiting)
        model.showOutcome(.switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil))
        model.showNotice(DictationNotice(kind: .info, message: "Copied to this Mac only."))
        XCTAssertNil(model.outcome)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.content.waiting, waiting)
    }

    /// An AI app asks. The question waits like words do, a dictation goes first, and nothing moves under a
    /// key that is down until it's known whether it only taps. While somebody answers, it says what.
    func testAQuestionWaitsAndSaysWhoHearsTheAnswer() throws {
        let question = try XCTUnwrap(SpokenQuestion("Green or blue?", from: "Claude Code", asker: 1))
        model.setQuestion(question, answered: nil)
        XCTAssertTrue(model.isVisible)
        XCTAssertTrue(model.content.isAsked && model.content.hasButtons && model.content.showsDictatedWords)
        XCTAssertTrue(announcer.messages.joined().contains(question.text))

        model.show(.listening, elapsed: 0)
        XCTAssertNil(model.content.question, "this dictation goes somewhere else")
        model.hide()
        XCTAssertTrue(model.content.isAsked)

        model.setKeyDown(true)
        model.show(.listening, elapsed: 0)
        XCTAssertTrue(model.content.isAsked)
        let cues = announcer.cues
        model.setKeyDown(false)
        XCTAssertEqual(announcer.cues, cues + 1, "the microphone is open")
        model.setQuestion(question, answered: question)
        XCTAssertTrue(model.content.isTake && !model.content.hasButtons)
        XCTAssertEqual(model.content.question, question)

        model.setQuestion(nil, answered: question)
        model.hide()
        XCTAssertFalse(model.isVisible)
    }

    /// Whoever sees the words arrive needs no word about it. Who can't see it hears it, but
    /// never into an open microphone.
    func testWhatTheScreenShowsAnywayIsOnlySpoken() {
        let pasted = TakeOutcome.pasted(into: "Notes")
        model.showOutcome(pasted)
        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(announcer.messages, [pasted.message])

        model.show(.listening, elapsed: 0)
        model.showNotice(DictationNotice(kind: .info, topic: .cancelled, message: "Off."))
        XCTAssertNil(model.notice)
        XCTAssertEqual(announcer.messages, [pasted.message])
        model.hide()
        XCTAssertEqual(announcer.messages, [pasted.message, "Off."])
    }

    /// A toast over waiting words steps aside for them again.
    func testANoticeOverWaitingWordsGivesTheBlockBack() async throws {
        model.setWaiting(waiting)
        model.showNotice(DictationNotice(kind: .warning, message: "The disk is full."))
        XCTAssertNotNil(model.content.tone)

        try await waitUntil { self.model.notice == nil }
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(model.content.waiting, waiting)
    }

    func testLongWaitingTakeKeepsItsActionsReachable() {
        let words = String(repeating: "Leave the keys on the table. ", count: 250)
        model.setWaiting(WaitingWords(words: words, cause: .targetChanged))
        let size = NSHostingView(rootView: OverlayView(model: model)).fittingSize
        XCTAssertEqual(model.content.waiting?.words, words)
        XCTAssertEqual(size.width, 384)
        // Waiting words stay covered until Show, keeping the card compact and actions reachable.
        XCTAssertGreaterThanOrEqual(size.height, Bauspiel.Size.capsuleHeight * 2)
        XCTAssertLessThan(size.height, 380)
    }

    /// The drawn block is as wide as its content says, in every kind.
    func testTheDrawnBlockMatchesItsWidth() throws {
        model.setWaiting(waiting)
        let size = NSHostingView(rootView: OverlayView(model: model)).fittingSize
        XCTAssertEqual(size.width, 384)
        XCTAssertGreaterThanOrEqual(size.height, Bauspiel.Size.capsuleHeight * 2, "the buttons stand under the sentence")

        var copied = waiting
        copied.isCopied = true
        model.setWaiting(copied)
        let copiedSize = NSHostingView(rootView: OverlayView(model: model)).fittingSize
        XCTAssertEqual(copiedSize.width, 356)
        XCTAssertGreaterThanOrEqual(copiedSize.height, Bauspiel.Size.capsuleHeight)
        XCTAssertLessThan(copiedSize.height, size.height, "one sentence, and nothing to press but the two signs")

        if let outDir = ProcessInfo.processInfo.environment["OPENRAMBLE_RENDER_COPIED_SHOTS"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_RENDER_COPIED_SHOTS"] {
            let dir = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let originalLanguage = L10n.shared.language
            defer { L10n.shared.language = originalLanguage }
            let samples: [(String, AppLanguage, WaitingWords)] = [
                ("copied-no-field", .english, WaitingWords(
                    words: "The deploy passed. Let's ship the clipboard fix and update the landing page.",
                    cause: .noTextField,
                    isCopied: true
                )),
                ("copied-protected", .english, WaitingWords(
                    words: "Short dictation when Terminal has Secure Keyboard Entry enabled.",
                    cause: .typingProtected(by: "Terminal"),
                    isCopied: true
                )),
                ("copied-ru", .russian, WaitingWords(
                    words: "Если курсор не в поле ввода, текст сразу копируется в буфер обмена.",
                    cause: .noTextField,
                    isCopied: true
                )),
                ("waiting-fallback", .english, WaitingWords(
                    words: "Fallback when clipboard write failed.",
                    cause: .noTextField,
                    isCopied: false
                )),
            ]
            for (name, language, sample) in samples {
                L10n.shared.language = language
                model.setWaiting(sample)
                for (theme, appearanceName, bgColor) in [
                    ("light", NSAppearance.Name.aqua, NSColor(white: 0.94, alpha: 1)),
                    ("dark", NSAppearance.Name.darkAqua, NSColor(white: 0.12, alpha: 1)),
                ] {
                    let wrapped = OverlayView(model: model)
                        .padding(24)
                        .background(Color(nsColor: bgColor))
                    let host = NSHostingView(rootView: wrapped)
                    host.appearance = NSAppearance(named: appearanceName)
                    let fit = host.fittingSize
                    host.frame = NSRect(origin: .zero, size: fit)
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        if let png = rep.representation(using: .png, properties: [:]) {
                            try png.write(to: dir.appending(path: "\(name)-\(theme).png"))
                        }
                    }
                }
            }
        }
    }

    func testWaitingHoverForwardsToOwner() {
        var events: [Bool] = []
        model.onWaitingHoverChange = { events.append($0) }
        model.setWaitingHovered(true)
        model.setWaitingHovered(false)
        XCTAssertEqual(events, [true, false])
    }
}

/// The panel is as large as what it shows.
@MainActor
final class OverlayPanelSizeTests: XCTestCase {
    /// A panel built the way the app builds its own, kept under the desktop
    /// picture so nothing appears on the screen of whoever runs the suite.
    private func panel(_ model: OverlayModel) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 244, height: Bauspiel.Size.capsuleHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.level = FloatingPanel.level
        panel.contentView = DictationOverlay.makeContentView(model: model)
        panel.orderFrontRegardless()
        return panel
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    func testWideLettersGetShowAllEvenBelowTheOldCharacterLimit() async throws {
        let words = Text(verbatim: String(repeating: "文", count: 120))
            .bauspiel(Bauspiel.Typography.wordsSmall)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        var offered = false
        let excerpt = WaitingExcerpt(words: words) {
            Color.clear.frame(height: 32).onAppear { offered = true }
        }
        let window = panel(OverlayModel(announcer: FakeAnnouncer()))
        defer { window.close() }
        let host = NSHostingView(rootView: excerpt.frame(width: 324))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        for _ in 0 ..< 12_000 {
            host.layoutSubtreeIfNeeded()
            if offered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(offered)
    }

    /// Waiting words are shown in full. The panel was once left at the size
    /// it was created with, and a block 384 points wide was drawn into 244
    /// and cut off on both sides: seen in a screenshot of the real panel.
    func testThePanelGrowsToHoldWaitingWordsAndShrinksBack() async throws {
        let model = OverlayModel(
            announcer: FakeAnnouncer(),
            noticeDuration: .seconds(30),
            outcomeDuration: .seconds(30)
        )
        model.size = .normal
        let panel = panel(model)
        defer { panel.close() }

        model.show(.listening, elapsed: 2)
        try await settle()
        XCTAssertFalse(panel.hasShadow, "the glass brings its own")
        XCTAssertEqual(model.blockPlace.height, Bauspiel.Size.capsuleHeight, accuracy: 1, "a take is one unit tall")
        XCTAssertEqual(model.blockPlace.midX, panel.frame.width / 2, accuracy: 1)
        let take = panel.frame.size
        model.setLivePreview("Two lines of words that are still being spoken, so the block gets wider and taller.")
        try await settle()
        XCTAssertGreaterThan(model.blockPlace.height, Bauspiel.Size.capsuleHeight + 20)
        XCTAssertEqual(panel.frame.size, take, "the block grows, and its window stands still")

        model.hide()
        model.setWaiting(WaitingWords(
            words: "The deploy passed. Let's ship the menu bar fix on Monday.",
            cause: .typingProtected(by: "Terminal")
        ))
        try await settle()
        XCTAssertEqual(model.blockPlace.width, 384, accuracy: 1)
        XCTAssertEqual(panel.frame.width, 384 + 2 * FloatingPanel.margin, accuracy: 1)
        XCTAssertEqual(panel.frame.height, model.blockPlace.height + 2 * FloatingPanel.margin, accuracy: 1)
        XCTAssertGreaterThanOrEqual(
            model.blockPlace.height, 2 * Bauspiel.Size.capsuleHeight, "the sentence and the buttons fit the card"
        )

        let card = model.blockPlace.size
        model.showOutcome(.switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil))
        try await settle()
        XCTAssertEqual(model.blockPlace.size, card, "good news doesn't cover words that wait")

        model.setWaiting(nil)
        model.showOutcome(.switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil))
        try await settle()
        XCTAssertLessThan(model.blockPlace.width, 384, "the capsule again, as wide as its words")
        XCTAssertGreaterThanOrEqual(model.blockPlace.width, Bauspiel.Size.capsuleMinWidth - 1)
        XCTAssertEqual(model.blockPlace.height, Bauspiel.Size.capsuleHeight, accuracy: 1, "one line again")
    }

    /// The window is larger than the card in it, for the shadow. A click there is for the app below.
    func testOnlyTheCardItselfTakesClicks() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        overlay.setWaiting(WaitingWords(words: "See you at seven.", cause: .targetChanged), key: .rightCommand)
        defer { overlay.setWaiting(nil, key: .rightCommand) }
        let panel = try XCTUnwrap(overlay.activePanel)
        try await settle()
        overlay.pointerMoved(to: CGPoint(x: panel.frame.minX + 4, y: panel.frame.midY))
        XCTAssertTrue(panel.ignoresMouseEvents)
        let glass = overlay.shownTake.blockPlace
        for x in [glass.minX + 1, glass.maxX - 1] {
            for y in [glass.minY + 1, glass.maxY - 1] {
                overlay.pointerMoved(to: CGPoint(x: panel.frame.minX + x, y: panel.frame.maxY - y))
                XCTAssertTrue(panel.ignoresMouseEvents)
            }
        }
        overlay.pointerMoved(to: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
        XCTAssertFalse(panel.ignoresMouseEvents)

        // The same card comes back with the pointer already in the shadow.
        let beside = CGPoint(x: panel.frame.minX + 4, y: panel.frame.midY)
        overlay.setWaiting(nil, key: .rightCommand)
        overlay.mouseLocation = { beside }
        overlay.setWaiting(WaitingWords(words: "See you at seven.", cause: .targetChanged), key: .rightCommand)
        let returned = try XCTUnwrap(overlay.activePanel)
        for _ in 0 ..< 12_000 {
            returned.contentView?.layoutSubtreeIfNeeded()
            if returned.frame.contains(beside), returned.ignoresMouseEvents { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(returned.frame.contains(beside))
        XCTAssertTrue(returned.ignoresMouseEvents)
    }

    /// A pointer already parked where the small window opens is not a wish to see words:
    /// a real move is required, and leaving restores screen-capture sharing cleanly.
    func testStationaryPointerAtStartDoesNotPeekAndRealMoveTogglesSharingType() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        let model = overlay.shownTake
        model.rest = .zero
        model.setLiveWordsConfiguration(alwaysShows: false, cover: nil)
        overlay.size = .small
        var pointed: [Bool] = []
        model.onPointedChange = { pointed.append($0) }

        await overlay.present(.listening, elapsed: 2)
        defer { Task { await overlay.dismiss() } }
        let panel = try XCTUnwrap(overlay.activePanel)
        try await settle()

        let center = CGPoint(
            x: panel.frame.minX + model.blockPlace.midX,
            y: panel.frame.maxY - model.blockPlace.midY
        )
        // Restart the take with the pointer already resting at the panel's center.
        await overlay.dismiss()
        overlay.mouseLocation = { center }
        await overlay.present(.listening, elapsed: 0)
        overlay.setLivePreview("Words from a pause")
        try await settle()

        let freshPanel = try XCTUnwrap(overlay.activePanel)
        XCTAssertFalse(model.isPointedAt, "stationary pointer at take start must not open words")
        XCTAssertEqual(pointed, [])
        XCTAssertEqual(freshPanel.sharingType, .readOnly)

        // A real move onto the capsule opens words and excludes the panel from screen capture.
        overlay.pointerMoved(to: center)
        for _ in 0..<1_000 where !model.isPointedAt { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(model.isPointedAt)
        XCTAssertEqual(pointed, [true])
        XCTAssertEqual(model.content.livePreview, "Words from a pause")
        XCTAssertEqual(overlay.activePanel?.sharingType, NSWindow.SharingType.none)

        // Leaving collapses words and restores capturability.
        overlay.pointerMoved(to: CGPoint(x: freshPanel.frame.maxX + 60, y: freshPanel.frame.minY - 60))
        XCTAssertFalse(model.isPointedAt)
        XCTAssertEqual(pointed, [true, false])
        XCTAssertNil(model.content.livePreview)
        XCTAssertEqual(overlay.activePanel?.sharingType, .readOnly)
    }
}
