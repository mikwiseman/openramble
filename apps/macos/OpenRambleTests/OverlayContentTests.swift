import DictationCore
import XCTest

/// The words a capsule was given, in order; nil is a capsule without words.
@MainActor
private final class ShownWords: OverlayPresenting, LivePreviewPresenting {
    private(set) var shown: [String?] = []

    nonisolated func present(_ state: DictationState, elapsed: TimeInterval) async {}
    nonisolated func dismiss() async {}
    nonisolated func presentNotice(_ notice: DictationNotice) async {}

    func setLivePreview(_ text: String?) { shown.append(text) }
}

/// The dictation panel is the only feedback channel during dictation.
///
/// The application does not have its own window: if the panel is silent, the person does not recognize
/// nothing. What is written on it and what is said about it out loud is checked.
final class OverlayContentTests: XCTestCase {
    func testSwitchesKeepOneWidthWithWordsOrAQuestionInEverySize() throws {
        let question = try XCTUnwrap(SpokenQuestion("When?", from: nil, asker: 1))
        for size in DictationOverlaySize.allCases {
            for paused in [false, true] {
                for rows in [SwitchMark.Facts().marks, SwitchMark.Facts(voice: .unreadable).marks] {
                    let content = OverlayContent.make(
                        state: .listening, notice: nil, elapsed: 62, handsFreeFinishKey: "Right Command",
                        answered: question, livePreview: "Tomorrow", isPaused: paused, size: size,
                        switches: rows, isPointedAt: true
                    )
                    XCTAssertEqual(content.size, .normal)
                    XCTAssertEqual(content.panelWidth, OverlayContent.switchWidth)
                    XCTAssertTrue(content.showsDictatedWords)
                    XCTAssertEqual(content.question, question)
                    XCTAssertEqual(content.switches, rows)
                    XCTAssertEqual(content.isPaused, paused)
                    XCTAssertTrue(content.showsSwitches)
                }
            }
        }
    }

    private func content(
        _ state: DictationState,
        notice: DictationNotice? = nil,
        elapsed: TimeInterval = 0,
        isWaitingForEngine: Bool = false,
        hasLingered: Bool = false,
        handsFreeFinishKey: String? = nil
    ) -> OverlayContent {
        OverlayContent.make(
            state: state,
            notice: notice,
            elapsed: elapsed,
            isWaitingForEngine: isWaitingForEngine,
            hasLingered: hasLingered,
            handsFreeFinishKey: handsFreeFinishKey
        )
    }

    // MARK: - Waiting is not working

    /// A take that has to wait for the model spends that wait in the
    /// transcribing state. Calling it transcription is a lie that grows with
    /// the wait, and the wait can reach the preparation deadline.
    func testWaitingForTheModelIsNotCalledTranscribing() {
        let waiting = content(.transcribing, isWaitingForEngine: true)
        XCTAssertEqual(waiting.title, "Getting ready", "said at once, not after the delay")
        XCTAssertNotEqual(waiting.title, content(.transcribing, hasLingered: true).title)
        // Not writing yet, and not a failure: the words are safe either way.
        XCTAssertEqual(waiting.mark, .loading)
        XCTAssertNil(waiting.mark?.colorRole)
        XCTAssertNil(waiting.tone)
        XCTAssertTrue(
            waiting.accessibilityLabel.contains("Your words are waiting, not lost."),
            "VoiceOver hears that the words are safe"
        )
        XCTAssertNotEqual(
            waiting.accessibilityLabel,
            content(.transcribing).accessibilityLabel,
            "VoiceOver hears the difference too"
        )
    }

    /// The flag belongs to the transcribing panel alone. A stray `true` must
    /// not rewrite a state that has nothing to do with a model load.
    func testTheModelWaitDoesNotLeakIntoOtherStates() {
        for state in [DictationState.idle, .preparing, .listening, .inserting] {
            XCTAssertEqual(
                content(state, isWaitingForEngine: true),
                content(state),
                "\(state) is unchanged by the model wait"
            )
        }
    }

    /// A failure has one explanation, not two. A notice still wins.
    func testANoticeStillOutranksTheModelWait() {
        let notice = DictationNotice(kind: .failure, message: "Something went wrong.")
        XCTAssertEqual(
            content(.transcribing, notice: notice, isWaitingForEngine: true).title,
            "Something went wrong."
        )
    }

    // MARK: - States

    /// Listening appears immediately. Preparation and writing wait half a second.
    func testScenario001() {
        XCTAssertNil(content(.preparing).title)
        XCTAssertEqual(content(.listening).title, "Listening")
        XCTAssertNil(content(.transcribing).title)
        XCTAssertEqual(content(.preparing, hasLingered: true).title, "Getting ready")
        XCTAssertEqual(content(.listening, hasLingered: true).title, "Listening")
        XCTAssertEqual(content(.transcribing, hasLingered: true).title, "Writing")
        XCTAssertTrue(content(.transcribing, hasLingered: true).titleIsLabel, "a state is a label")
        XCTAssertNil(content(.idle).title)
        XCTAssertNil(content(.inserting).title)
    }

    /// Live input is the only accent. A quick release skips the writing pose.
    func testScenario002() {
        XCTAssertEqual(content(.preparing).mark, .starting)
        XCTAssertEqual(content(.listening).mark, .recording)
        XCTAssertEqual(content(.transcribing).mark, .closed)
        XCTAssertEqual(content(.transcribing, hasLingered: true).mark, .working)
        XCTAssertEqual(content(.transcribing, isWaitingForEngine: true).mark, .loading)
        XCTAssertNil(OverlayContent.Mark.loading.colorRole)
        XCTAssertNil(OverlayContent.Mark.closed.colorRole)
        XCTAssertEqual(OverlayContent.Mark.closed.glyph, .silent)
        XCTAssertEqual(content(.listening).title, "Listening")
        XCTAssertEqual(content(.listening, hasLingered: true).title, "Listening")
        XCTAssertNil(OverlayContent.Mark.starting.colorRole)
        XCTAssertEqual(OverlayContent.Mark.recording.colorRole, .recording)
        XCTAssertEqual(OverlayContent.Mark.working.colorRole, .processing)
        for state in [DictationState.preparing, .listening, .transcribing] {
            XCTAssertNil(content(state).panelWidth, "\(state) is the capsule, as wide as what it holds")
            XCTAssertFalse(content(state).usesPanel)
            XCTAssertNil(content(state).tone)
        }
    }

    // MARK: - Size

    /// The smaller sizes leave out what is said beside the reeds, and nothing
    /// else: the reeds, their colour and what VoiceOver hears and can press stay.
    func testASmallerWindowSaysTheSameWithItsReeds() {
        for state in [DictationState.preparing, .listening, .transcribing] {
            for handsFree in [nil, "Right Command"] {
                for isPaused in [false, true] {
                    func made(_ size: DictationOverlaySize, teaches: Bool = false) -> OverlayContent {
                        OverlayContent.make(
                            state: state, notice: nil, elapsed: 75, hasLingered: true,
                            handsFreeFinishKey: handsFree, teachesFinishKey: teaches, isPaused: isPaused, size: size,
                            switches: [SwitchMark(one: .onlyMe, isOn: true)]
                        )
                    }
                    let normal = made(.normal)
                    for size in [DictationOverlaySize.small, .tiny] {
                        let smaller = made(size)
                        XCTAssertNil(smaller.title)
                        XCTAssertNil(smaller.elapsedTimer)
                        XCTAssertNil(smaller.panelWidth)
                        XCTAssertEqual(smaller.reeds, normal.reeds)
                        XCTAssertEqual(smaller.hearsYou, normal.hearsYou)
                        XCTAssertEqual(smaller.accessibilityLabel, normal.accessibilityLabel)
                        XCTAssertEqual(smaller.voice, normal.voice)
                        XCTAssertEqual(smaller.switches, normal.switches)
                        XCTAssertFalse(smaller.showsKeyCap)
                        XCTAssertEqual(smaller.size, size)
                        let first = made(size, teaches: true)
                        XCTAssertEqual(first.showsKeyCap, normal.showsKeyCap, "once the way out is in sight")
                        XCTAssertEqual(first.size, first.showsKeyCap ? .small : size)
                    }
                    XCTAssertEqual(made(.small).resumeKey, normal.resumeKey)
                    XCTAssertNil(made(.tiny).resumeKey)
                }
            }
        }
    }

    /// Whoever chose the tiny window misses nothing that needs them.
    func testWhateverNeedsThePersonLooksTheSameInEverySize() {
        func assertSame(notice: DictationNotice? = nil, waiting: WaitingWords? = nil, outcome: TakeOutcome? = nil) {
            func made(_ size: DictationOverlaySize) -> OverlayContent {
                OverlayContent.make(
                    state: .idle, notice: notice, elapsed: 0, waiting: waiting, outcome: outcome, size: size
                )
            }
            XCTAssertEqual(made(.tiny), made(.normal))
            XCTAssertEqual(made(.small), made(.normal))
        }
        assertSame(notice: DictationNotice(kind: .failure, message: "The microphone was disconnected."))
        assertSame(waiting: WaitingWords(words: "Tuesday at ten.", cause: .targetChanged))
        assertSame(outcome: .unsure)
    }

    /// Red says that the microphone is open, and in a sample nobody listens.
    func testASampleIsNotRed() {
        for size in DictationOverlaySize.allCases {
            let sample = OverlayContent.sample(in: size)
            XCTAssertFalse(sample.hearsYou)
            XCTAssertEqual(sample.reeds, .listening)
            XCTAssertNil(sample.voice, "VoiceOver reads the setting itself")
            XCTAssertEqual(sample.title, size == .normal ? "Like this" : nil)
        }
    }

    // MARK: - Hands-free

    /// The key is up and the microphone is still live. The voice sign stays
    /// red, and the key cap beside the clock is the way out, drawn: press it
    /// once more. The same way out is in the label VoiceOver reads on demand:
    /// nothing is spoken into the open microphone.
    func testHandsFreeShowsTheKeyAsTheWayOut() {
        let handsFree = content(.listening, elapsed: 3, handsFreeFinishKey: "Right Command")

        XCTAssertEqual(handsFree.mark, .handsFree)
        XCTAssertEqual(OverlayContent.Mark.handsFree.colorRole, .recording)
        XCTAssertTrue(handsFree.showsKeyCap)
        XCTAssertFalse(content(.listening, elapsed: 3).showsKeyCap, "a held key needs no way out")
        XCTAssertEqual(handsFree.title, "Listening")
        XCTAssertEqual(
            handsFree.accessibilityLabel,
            "Listening hands-free, 3 seconds. Press Right Command to finish."
        )
        XCTAssertEqual(handsFree.voice, .cue, "never words while the microphone is open")
    }

    /// "Show words while I talk" once did nothing, silently, with Voice Lock
    /// on or the text covered. The row says which of them is in its way.
    @MainActor
    func testTheSwitchForLiveWordsKnowsWhatKeepsThemAway() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        XCTAssertNil(state.livePreviewCover)

        state.voiceLockEnabled = true
        XCTAssertNil(state.livePreviewCover, "no voice is known yet, so nothing is checked")
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        XCTAssertEqual(state.livePreviewCover, .voiceLock)

        state.coverHistoryText = true
        XCTAssertEqual(state.livePreviewCover, .coveredText)
    }

    /// Words nobody may see are not looked for either. With the switch off,
    /// the source stays ready for peeking without running looks until pointed.
    @MainActor
    func testWordsAreLookedForOnlyWhenTheyMayBeSeen() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.recognizer = ScriptedImportRecognizer()
        let state = harness.makeState()
        let controller = try XCTUnwrap(state.controller)
        let peekSource = try XCTUnwrap(controller.liveWordsSource?())
        XCTAssertFalse(peekSource.alwaysShows, "setting off starts in peek mode, never growing by itself")

        state.showsLivePreview = true
        let alwaysSource = try XCTUnwrap(controller.liveWordsSource?())
        XCTAssertTrue(alwaysSource.alwaysShows)
        state.coverHistoryText = true
        XCTAssertNil(controller.liveWordsSource?())
    }

    func testPeekWordsStaySmallUntilPointedAndCoverShowsOneShortLine() {
        let switches = SwitchMark.Facts().marks
        for size in DictationOverlaySize.allCases {
            for isPaused in [false, true] {
                for finishKey in [nil, "Right Command"] {
                    let quiet = OverlayContent.make(
                        state: .listening, notice: nil, elapsed: 18,
                        handsFreeFinishKey: finishKey, livePreview: "Meet me at seven",
                        alwaysShowsLivePreview: false, isPaused: isPaused, size: size,
                        switches: switches, isPointedAt: false
                    )
                    XCTAssertEqual(quiet.size, size)
                    XCTAssertNil(quiet.livePreview)
                    XCTAssertNil(quiet.liveWordsCover)
                    XCTAssertNil(quiet.panelWidth)
                    XCTAssertFalse(quiet.showsDictatedWords)

                    let peeked = OverlayContent.make(
                        state: .listening, notice: nil, elapsed: 18,
                        handsFreeFinishKey: finishKey, livePreview: "Meet me at seven",
                        alwaysShowsLivePreview: false, isPaused: isPaused, size: size,
                        switches: switches, isPointedAt: true
                    )
                    XCTAssertEqual(peeked.size, .normal)
                    XCTAssertEqual(peeked.livePreview, "Meet me at seven")
                    XCTAssertNil(peeked.liveWordsCover)
                    XCTAssertEqual(peeked.panelWidth, OverlayContent.switchWidth)
                    XCTAssertTrue(peeked.showsDictatedWords)
                    XCTAssertTrue(peeked.showsSwitches)
                }
            }
            // A take ending while the pointer rests on the window collapses when the setting is off.
            let ended = OverlayContent.make(
                state: .transcribing, notice: nil, elapsed: 18,
                livePreview: "Meet me at seven", alwaysShowsLivePreview: false,
                size: size, switches: switches, isPointedAt: true
            )
            XCTAssertNil(ended.livePreview)
            XCTAssertNil(ended.liveWordsCover)
            XCTAssertFalse(ended.showsDictatedWords)

            // Without switches, pointing still widens the panel for words or the cover line.
            let noSwitchesWords = OverlayContent.make(
                state: .listening, notice: nil, elapsed: 5,
                livePreview: "Hello", alwaysShowsLivePreview: false,
                size: size, switches: [], isPointedAt: true
            )
            XCTAssertEqual(noSwitchesWords.panelWidth, 360)
            XCTAssertTrue(noSwitchesWords.showsDictatedWords)

            for cover in [LivePreviewCover.voiceLock, .coveredText] {
                let hiddenQuiet = OverlayContent.make(
                    state: .listening, notice: nil, elapsed: 5,
                    livePreview: "Secret", alwaysShowsLivePreview: false,
                    liveWordsCover: cover, size: size, switches: [], isPointedAt: false
                )
                XCTAssertNil(hiddenQuiet.livePreview)
                XCTAssertNil(hiddenQuiet.liveWordsCover)
                XCTAssertNil(hiddenQuiet.panelWidth)
                XCTAssertFalse(hiddenQuiet.showsDictatedWords)

                let hiddenPeek = OverlayContent.make(
                    state: .listening, notice: nil, elapsed: 5,
                    livePreview: "Secret", alwaysShowsLivePreview: false,
                    liveWordsCover: cover, size: size, switches: [], isPointedAt: true
                )
                XCTAssertNil(hiddenPeek.livePreview)
                XCTAssertEqual(hiddenPeek.liveWordsCover, cover)
                XCTAssertEqual(hiddenPeek.panelWidth, 360)
                XCTAssertFalse(hiddenPeek.showsDictatedWords)
            }
        }
    }

    func testPeekCopyAndCoverLinesExistInAllTwentySixLanguages() {
        let englishHint = "Point at the dictation window to see them."
        for language in AppLanguage.allCases {
            let voice = LivePreviewCover.voiceLock.explanation(language: language)
            let covered = LivePreviewCover.coveredText.explanation(language: language)
            let hint = L10n.mac(englishHint, language: language)
            XCTAssertTrue(voice.contains(HearsChoice.onlyMe.title(language: language)), "\(language): \(voice)")
            XCTAssertTrue(covered.contains(Setting.cover.title(language: language)), "\(language): \(covered)")
            XCTAssertFalse(hint.isEmpty, "\(language)")
            if language != .english {
                XCTAssertNotEqual(hint, englishHint, "\(language): untranslated peek hint")
            }
        }
    }

    /// Someone else's words are not shown even for a moment: nothing is looked
    /// for while Voice Lock is on, and a word that was on its way when it went
    /// on is not shown either.
    @MainActor
    func testVoiceLockKeepsTheWordsOfARunningTakeAway() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let overlay = ShownWords()
        harness.overlayOverride = overlay
        harness.recognizer = ScriptedImportRecognizer()
        let state = harness.makeState()
        let controller = try XCTUnwrap(state.controller)
        state.showsLivePreview = true
        controller.onLiveWordsChange?("good morning")
        XCTAssertEqual(overlay.shown, ["good morning"])

        state.voiceLockEnabled = true
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        XCTAssertNil(controller.liveWordsSource?())
        controller.onLiveWordsChange?("good morning says the stranger")
        XCTAssertEqual(overlay.shown, ["good morning", nil])
    }

    /// Between the pauses the engine is asked only on a Mac that can spare it.
    func testOnlyAMacThatCanSpareItLooksBetweenThePauses() {
        XCTAssertNotNil(LiveWordsPace.looks(appleSilicon: true, onMains: true, savesEnergy: false))
        XCTAssertNil(LiveWordsPace.looks(appleSilicon: false, onMains: true, savesEnergy: false))
        XCTAssertNil(LiveWordsPace.looks(appleSilicon: true, onMains: false, savesEnergy: false))
        XCTAssertNil(LiveWordsPace.looks(appleSilicon: true, onMains: true, savesEnergy: true))
    }

    /// A paused take shows the key that goes on, not only tells VoiceOver.
    func testAPausedTakeShowsTheKeyThatResumesIt() {
        let paused = OverlayContent.make(
            state: .listening, notice: nil, elapsed: 3, handsFreeFinishKey: "Right Command", isPaused: true
        )
        XCTAssertEqual(paused.title, "Paused")
        XCTAssertEqual(paused.resumeKey, "Space")
        XCTAssertFalse(paused.showsKeyCap, "one key at a time")
        XCTAssertNil(content(.listening, elapsed: 3, handsFreeFinishKey: "Right Command").resumeKey)
    }

    /// Holding the key looks exactly as it always did.
    func testHoldingTheKeyIsUnchanged() {
        XCTAssertEqual(content(.listening, elapsed: 3).mark, .recording)
        XCTAssertEqual(content(.listening, elapsed: 3).accessibilityLabel, "Listening, 3 seconds.")
        XCTAssertEqual(
            content(.preparing, handsFreeFinishKey: "Right Command").mark,
            .starting,
            "not live yet, so not locked yet"
        )
    }

    // MARK: - Seconds

    /// "5 s" VoiceOver reads as "5 es".
    func testScenario005() {
        XCTAssertEqual(OverlayContent.spokenSeconds(1), "1 second")
        XCTAssertEqual(OverlayContent.spokenSeconds(2), "2 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(4), "4 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(5), "5 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(11), "11 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(12), "12 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(21), "21 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(22), "22 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(25), "25 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(111), "111 seconds")
        XCTAssertEqual(OverlayContent.spokenSeconds(0), "0 seconds")
    }

    func testScenario006() {
        XCTAssertEqual(
            content(.listening, elapsed: 3).accessibilityLabel,
            "Listening, 3 seconds."
        )
        XCTAssertEqual(
            content(.listening, elapsed: 1).accessibilityLabel,
            "Listening, 1 second."
        )
        XCTAssertEqual(
            content(.transcribing, hasLingered: true).accessibilityLabel,
            "Listening stopped, writing"
        )
    }

    // MARK: - Announcements

    /// The main announcement throughout the application.
    ///
    /// The panel does not take focus on purpose, there is no icon in the dock, there is no window: without this
    /// phrases: a blind person does not know that the microphone is on.
    /// The microphone opening is a tone: words said now would be dictated.
    func testScenario007() {
        XCTAssertEqual(content(.listening).voice, .cue)
    }

    func testScenario008() {
        XCTAssertNil(content(.transcribing).voice, "a quick take says nothing after its tone")
        XCTAssertEqual(
            content(.transcribing, hasLingered: true).voice,
            .speech("Writing it down", urgent: false)
        )
        XCTAssertNil(content(.inserting).voice)
        XCTAssertNil(content(.preparing).voice, "said while the microphone opens, so never said")
    }

    /// The panel is removed from the screen at rest - there is nothing to declare there.
    func testScenario009() {
        XCTAssertNil(content(.idle).voice)
    }

    // MARK: - Messages

    func testScenario010() {
        let notice = DictationNotice(kind: .warning, message: "Text not inserted: secure input is active.")
        let content = content(.listening, notice: notice, elapsed: 9)

        XCTAssertEqual(content.title, notice.message, "a sentence keeps its case and its full stop")
        XCTAssertFalse(content.titleIsLabel)
        XCTAssertNil(content.mark)
        XCTAssertEqual(content.panelWidth, 320)
        XCTAssertTrue(content.usesPanel)
        XCTAssertEqual(content.glyph, .attention)
        XCTAssertEqual(content.tone, .warning)
        XCTAssertEqual(content.voice, .speech(notice.message, urgent: true))
    }

    /// A few words without a full stop need no panel.
    func testAFewWordsStandInACapsule() {
        let notice = DictationNotice(kind: .failure, message: "Another voice")
        let content = content(.idle, notice: notice)

        XCTAssertEqual(content.title, "Another voice")
        XCTAssertTrue(content.titleIsLabel)
        XCTAssertNil(content.panelWidth)
        XCTAssertFalse(content.usesPanel)
        XCTAssertEqual(content.glyph, .attention)
        XCTAssertEqual(content.accessibilityLabel, "Another voice")
    }

    func testScenario011() {
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .info, message: "and")).tone, .info)
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .warning, message: "p")).tone, .warning)
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .failure, message: "about")).tone, .failure)
    }

    /// A crash interrupts what VoiceOver is currently reading, but a simple notification does not.
    func testScenario012() {
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .info, message: "and")).voice, .speech("and", urgent: false))
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .warning, message: "p")).voice, .speech("p", urgent: true))
        XCTAssertEqual(content(.idle, notice: DictationNotice(kind: .failure, message: "about")).voice, .speech("about", urgent: true))
    }

    // MARK: - Labels

    func testScenario013() {
        let states: [DictationState] = [.idle, .preparing, .listening, .transcribing, .inserting]
        for state in states {
            XCTAssertFalse(
                content(state).accessibilityLabel.isEmpty,
                "state \(state) is not passed on to VoiceOver at all"
            )
        }
    }

    // MARK: - Tone rendering policy

    /// One meaning per colour, pinned: yellow for anything that needs the
    /// person. Failure wears yellow, not red — every failure here keeps the
    /// work recoverable, and red is your voice alone. Information is a
    /// sentence with no sign: blue means writing, and nothing else.
    func testScenario014() {
        XCTAssertNil(OverlayContent.Tone.info.colorRole)
        XCTAssertEqual(OverlayContent.Tone.warning.colorRole, .attention)
        XCTAssertEqual(OverlayContent.Tone.failure.colorRole, .attention)
    }

    /// Failure and warning share the needs-you sign: both mean "look here,
    /// your work is preserved".
    func testScenario015() {
        let notice = { (kind: DictationNotice.Kind) in
            OverlayContent.make(state: .idle, notice: DictationNotice(kind: kind, message: "Look here."), elapsed: 0)
        }
        XCTAssertEqual(notice(.failure).glyph, .attention)
        XCTAssertEqual(notice(.warning).glyph, .attention)
        XCTAssertNil(notice(.info).glyph)
    }

    /// The words are where they belong already, so only the way back is drawn. Who can't see that
    /// hears both.
    func testAGuessIsOnlyItsUndo() {
        let guess = OverlayContent.make(state: .idle, notice: nil, elapsed: 0, outcome: .unsure)
        XCTAssertNil(guess.title)
        XCTAssertNil(guess.glyph)
        XCTAssertNil(guess.panelWidth)
        XCTAssertTrue(guess.hasButtons)
        XCTAssertFalse(guess.accessibilityLabel.isEmpty)
    }

    // MARK: - Long-take elapsed timer

    func testElapsedTimerAppearsOnlyAfterTenSecondsAndSailsPastTenMinutes() {
        XCTAssertNil(content(.listening, elapsed: 0).elapsedTimer)
        XCTAssertNil(content(.listening, elapsed: 9.9).elapsedTimer)
        XCTAssertNil(content(.listening, elapsed: 10.0).elapsedTimer)

        XCTAssertEqual(content(.listening, elapsed: 10.5).elapsedTimer, "0:10")
        XCTAssertEqual(content(.listening, elapsed: 11.0).elapsedTimer, "0:11")
        XCTAssertEqual(content(.listening, elapsed: 65.0).elapsedTimer, "1:05")
        XCTAssertEqual(content(.listening, elapsed: 600.0).elapsedTimer, "10:00")
        XCTAssertEqual(content(.listening, elapsed: 605.0).elapsedTimer, "10:05")
        XCTAssertEqual(content(.listening, elapsed: 3_600.0).elapsedTimer, "1:00:00")
        XCTAssertEqual(content(.listening, elapsed: 3_725.0).elapsedTimer, "1:02:05")

        // Hands-free takes have the clock, too. Once Ramble writes, nobody needs it.
        XCTAssertEqual(
            content(.listening, elapsed: 612, handsFreeFinishKey: "Right Command").elapsedTimer,
            "10:12"
        )
        XCTAssertNil(content(.transcribing, elapsed: 612, hasLingered: true).elapsedTimer)
        XCTAssertNil(content(.transcribing, elapsed: 612, isWaitingForEngine: true).elapsedTimer)
        XCTAssertNil(content(.preparing, elapsed: 20).elapsedTimer)
    }
}
