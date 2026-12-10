import DictationCore
import XCTest

/// The dictation panel is the only feedback channel during dictation.
///
/// The application does not have its own window: if the panel is silent, the person does not recognize
/// nothing. What is written on it and what is said about it out loud is checked.
final class OverlayContentTests: XCTestCase {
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
        XCTAssertEqual(waiting.title, "getting ready", "said at once, not after the delay")
        XCTAssertNotEqual(waiting.title, content(.transcribing, hasLingered: true).title)
        // Not writing yet, and not a failure: the words are safe either way.
        // Blue means writing and nothing else, so the wait wears no colour.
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

    /// The take's first half second has no words at all; past it, the two
    /// waits that can run long say what they are.
    func testScenario001() {
        XCTAssertNil(content(.preparing).title)
        XCTAssertNil(content(.listening).title)
        XCTAssertNil(content(.transcribing).title)
        XCTAssertEqual(content(.preparing, hasLingered: true).title, "turning on the microphone")
        XCTAssertNil(content(.listening, hasLingered: true).title, "the voice sign is the title")
        XCTAssertEqual(content(.transcribing, hasLingered: true).title, "writing")
        XCTAssertTrue(content(.transcribing, hasLingered: true).titleIsLabel, "a state is a label: lowercase, no ellipsis")
        XCTAssertNil(content(.idle).title)
        XCTAssertNil(content(.inserting).title)
    }

    /// Grey, then red, then grey again — the sign is the only thing that
    /// moves. After release there is no colour for half a second: blue comes
    /// only when the writing outlasts the delay. Nine takes in ten are done
    /// by then, and a colour that flashed for them said nothing anyone could
    /// read.
    func testScenario002() {
        XCTAssertEqual(content(.preparing).mark, .starting)
        XCTAssertEqual(content(.listening).mark, .recording)
        XCTAssertEqual(content(.transcribing).mark, .closed)
        XCTAssertEqual(content(.transcribing, hasLingered: true).mark, .working)
        XCTAssertEqual(content(.transcribing, isWaitingForEngine: true).mark, .loading)
        XCTAssertNil(OverlayContent.Mark.loading.colorRole)
        XCTAssertNil(OverlayContent.Mark.closed.colorRole)
        XCTAssertEqual(OverlayContent.Mark.closed.glyph, .silent)
        // No words while the microphone is open: the red disc, the moving
        // meter and the running clock already say it works.
        XCTAssertNil(content(.listening).title)
        XCTAssertNil(content(.listening, hasLingered: true).title)
        XCTAssertNil(OverlayContent.Mark.starting.colorRole)
        XCTAssertEqual(OverlayContent.Mark.recording.colorRole, .recording)
        XCTAssertEqual(OverlayContent.Mark.working.colorRole, .processing)
        for state in [DictationState.preparing, .listening, .transcribing] {
            XCTAssertNil(content(state).panelWidth, "\(state) is the capsule, as wide as what it holds")
            XCTAssertFalse(content(state).usesPanel)
            XCTAssertNil(content(state).tone)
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
        XCTAssertNil(handsFree.title)
        XCTAssertEqual(
            handsFree.accessibilityLabel,
            "Recording hands-free, 3 seconds. Press Right Command to finish."
        )
        XCTAssertEqual(handsFree.voice, .cue, "never words while the microphone is open")
    }

    /// Holding the key looks exactly as it always did.
    func testHoldingTheKeyIsUnchanged() {
        XCTAssertEqual(content(.listening, elapsed: 3).mark, .recording)
        XCTAssertEqual(content(.listening, elapsed: 3).accessibilityLabel, "Recording, 3 seconds.")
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
            "Recording, 3 seconds."
        )
        XCTAssertEqual(
            content(.listening, elapsed: 1).accessibilityLabel,
            "Recording, 1 second."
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

    /// Needs you: the yellow sign and two words. The fix lives in the menu bar.
    func testNoMicrophoneIsTwoWords() {
        let notice = DictationNotice(kind: .failure, message: "No microphone")
        let content = content(.idle, notice: notice)

        XCTAssertEqual(content.title, "no microphone")
        XCTAssertTrue(content.titleIsLabel)
        XCTAssertNil(content.panelWidth)
        XCTAssertFalse(content.usesPanel)
        XCTAssertEqual(content.glyph, .attention)
        XCTAssertEqual(content.accessibilityLabel, "No microphone")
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

    /// Kept, said once, as a label beside the green sign. The way back is in
    /// what VoiceOver hears.
    func testAKeptTakeSaysKept() {
        let kept = OverlayContent.make(state: .idle, notice: nil, elapsed: 0, outcome: .kept(chord: "⌃⌘V"))
        XCTAssertEqual(kept.title, "kept")
        XCTAssertTrue(kept.titleIsLabel)
        XCTAssertEqual(kept.glyph, .kept)
        XCTAssertNil(kept.panelWidth)
        XCTAssertEqual(kept.accessibilityLabel, "Kept in History. ⌃⌘V pastes it.")
    }

    // MARK: - Long-take elapsed timer

    func testElapsedTimerAppearsOnlyAfterTenSecondsAndSailsPastTenMinutes() {
        XCTAssertNil(content(.listening, elapsed: 0).elapsedTimer)
        XCTAssertNil(content(.listening, elapsed: 9.9).elapsedTimer)
        XCTAssertNil(content(.listening, elapsed: 10.0).elapsedTimer)

        XCTAssertEqual(content(.listening, elapsed: 10.5).elapsedTimer, "00:10")
        XCTAssertEqual(content(.listening, elapsed: 11.0).elapsedTimer, "00:11")
        XCTAssertEqual(content(.listening, elapsed: 65.0).elapsedTimer, "01:05")
        XCTAssertEqual(content(.listening, elapsed: 600.0).elapsedTimer, "10:00")
        XCTAssertEqual(content(.listening, elapsed: 605.0).elapsedTimer, "10:05")
        XCTAssertEqual(content(.listening, elapsed: 3_600.0).elapsedTimer, "1:00:00")
        XCTAssertEqual(content(.listening, elapsed: 3_725.0).elapsedTimer, "1:02:05")

        // Hands-free and transcribing long takes keep the timer visible
        XCTAssertEqual(
            content(.listening, elapsed: 612, handsFreeFinishKey: "Right Command").elapsedTimer,
            "10:12"
        )
        XCTAssertEqual(content(.transcribing, elapsed: 612, hasLingered: true).elapsedTimer, "10:12")
        XCTAssertNil(content(.transcribing, elapsed: 612, isWaitingForEngine: true).elapsedTimer)
        XCTAssertNil(content(.preparing, elapsed: 20).elapsedTimer)
    }
}
