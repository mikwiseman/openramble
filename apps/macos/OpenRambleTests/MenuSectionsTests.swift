import DictationCore
import XCTest

/// The menu's visibility matrix, pinned as data.
///
/// The menu is the whole interface at rest, and every extra row is a tax on a
/// person mid-thought. These tests document two removals as design decisions:
/// - Background audio transcription remains gone. Failed-transcription and
///   crash recordings expose one Finder destination with a count, so retention
///   is discoverable and deletion stays explicit.
/// - "Copy/Delete Saved Text" are gone, and so are "Insert Last Dictation" and
///   "Recent Dictations". Words that could not land are offered in one row
///   until they do; every other one is in the window. "Copy last dictation"
///   went with them in 0.65 and is back since 0.72: Mik missed it.
/// - Ghost Mode, Whisper Mode, pinning an app, the numbers and "Continue" were
///   five more rows for a day. Mik: "a lot of unnecessary here". With one
///   window Settings went too, being a page of it. At rest the menu is seven
///   rows, and `testAtRestTheMenuIsSevenRows` holds it to that.
final class MenuSectionsTests: XCTestCase {
    private func sections(
        state: DictationState = .idle,
        ready: Bool = true,
        waiting: Bool = false,
        recoveryFaulted: Bool = false,
        recovered: Int = 0,
        takes: Int = 0,
        recording: AppState.MeetingState = .idle,
        unfinished: Int = 0
    ) -> [[MenuRow]] {
        MenuSections.sections(
            state: state,
            isDictationReady: ready,
            wordsAreWaiting: waiting,
            recoveryStorageFaulted: recoveryFaulted,
            recoveredRecordings: recovered,
            // Words that wait are the last take, by definition.
            takes: max(takes, waiting ? 1 : 0),
            recordingState: recording,
            canTellVoicesApart: true,
            pendingRecoveryDrafts: unfinished
        )
    }

    private static let start: [MenuRow] = [.startRecording, .startScreenRecording, .copyLast]
    private static let heard: [MenuRow] = [.microphonePicker, .onlyMyVoice]
    private static let places: [MenuRow] = [.openRamble, .quit]

    func testAtRestTheMenuIsSevenRows() {
        XCTAssertEqual(sections(), [Self.start, Self.heard, Self.places])
        XCTAssertEqual(sections(takes: 9), [Self.start, Self.heard, Self.places], "words that landed are in the window")
    }

    /// Something the person did not finish is on top, and only then.
    func testAnUnfinishedDictationIsOfferedOnTop() {
        XCTAssertEqual(sections(unfinished: 2), [[.recoverDrafts], Self.start, Self.heard, Self.places])
        XCTAssertFalse(sections(state: .listening, unfinished: 2).flatMap(\.self).contains(.recoverDrafts))
    }

    /// A running recording takes the place of the idle dictation hint. Active
    /// dictation still has its own controls — the two are orthogonal.
    func testARecordingAddsItsOwnSectionWhateverDictationIsDoing() {
        XCTAssertEqual(
            sections(recording: .recording),
            [[.recordingLine, .pauseRecording, .markMoment, .stopRecording], Self.places]
        )
        XCTAssertFalse(
            sections(recording: .recording).flatMap(\.self).contains(.startRecording),
            "stop replaces start; both at once would toggle twice"
        )
        XCTAssertEqual(
            sections(state: .listening, recording: .recording),
            [
                [.statusLine],
                [.recordingLine, .pauseRecording, .markMoment, .stopRecording],
                [.stopAndInsert, .cancelDictation],
                Self.places,
            ]
        )
    }

    /// Two actions, not a hidden mode: "Record" always records sound, and
    /// "Record the screen…" is always one click away. A segmented Audio|Screen
    /// choice in a window used to decide silently what the menu's row did.
    func testScreenRecordingIsItsOwnAction() {
        let idle = sections().flatMap(\.self)
        XCTAssertTrue(idle.contains(.startRecording))
        XCTAssertTrue(idle.contains(.startScreenRecording))
        XCTAssertFalse(sections(recording: .recording).flatMap(\.self).contains(.startScreenRecording))
        XCTAssertFalse(sections(state: .listening).flatMap(\.self).contains(.startScreenRecording))
    }

    func testARecordingTakesFocusAndCanBePausedFromTheMenu() {
        let menu = sections(recording: .recording)
        XCTAssertEqual(menu.first?.first, .recordingLine)
        XCTAssertEqual(menu.first?.count, 4, "recording status, pause or resume, mark, and stop")
    }

    func testAPausedRecordingCanResumeOrStopWithoutOpeningAWindow() {
        XCTAssertEqual(sections(recording: .paused), [
            [.recordingLine, .resumeRecording, .markMoment, .stopRecording], Self.places,
        ])
    }

    func testStartingAndSavingNeverOfferANonfunctionalStartButton() {
        for recording in [AppState.MeetingState.starting, .stopping] {
            XCTAssertEqual(sections(recording: recording), [[.recordingLine], Self.places])
        }
    }

    func testWaitingWordsStillLeadTheMenuWhileRecording() {
        XCTAssertEqual(sections(waiting: true, recording: .paused).first, [.statusLine])
        XCTAssertTrue(sections(waiting: true, recording: .paused).flatMap(\.self).contains(.take(0)))
    }

    /// A Mac that cannot tell voices apart does not offer to.
    func testOnlyMyVoiceNeedsAMacThatCanTellVoicesApart() {
        let rows = MenuSections.sections(
            state: .idle, isDictationReady: true, wordsAreWaiting: false, recoveryStorageFaulted: false, takes: 0
        )
        XCTAssertEqual(rows, [Self.start, [.microphonePicker], Self.places])
    }

    /// Words that could not land: why, the words, and then the menu at rest.
    func testScenario002() {
        XCTAssertEqual(
            sections(waiting: true, takes: 1),
            [
                [.statusLine],
                [.take(0)],
                Self.start,
                Self.heard,
                Self.places,
            ]
        )
    }

    /// While a session runs, the menu is about the session — history and
    /// recovery wait; nothing else can be acted on anyway.
    func testScenario003() {
        for state in [DictationState.preparing, .listening] {
            XCTAssertEqual(
                sections(state: state, waiting: true, takes: 1),
                [
                    [.statusLine],
                    [.stopAndInsert, .cancelDictation],
                    Self.places,
                ],
                "\(state) must show the session menu"
            )
        }
    }

    /// Transcribing lasts seconds and a menu opens slower than that: no
    /// cancel row. Escape still cancels.
    func testScenario004() {
        for state in [DictationState.transcribing, .inserting] {
            XCTAssertEqual(
                sections(state: state, waiting: true, takes: 1),
                [[.statusLine], Self.places],
                "\(state) must show only the status"
            )
        }
    }

    /// Setup rows appear only while something is missing, and Settings with
    /// them: at rest it is one click further, in the window.
    func testScenario005() {
        XCTAssertEqual(
            sections(ready: false),
            [[.statusLine], [.setupHints, .finishSetup, .settings], Self.start, Self.heard, Self.places]
        )
    }

    /// A person mid-setup keeps access to the last take.
    func testScenario006() {
        XCTAssertEqual(
            sections(ready: false, waiting: true, takes: 1),
            [
                [.statusLine],
                [.setupHints, .finishSetup, .settings],
                [.take(0)],
                Self.start,
                Self.heard,
                Self.places,
            ]
        )
    }

    /// One row for the words that wait, however many takes came before.
    func testTheWaitingWordsAreOneRow() {
        XCTAssertEqual(sections(waiting: true, takes: 9)[1], [.take(0)])
    }

    /// The way into the window and out of the app closes every menu, in every
    /// state.
    func testScenario008() {
        let variants: [[[MenuRow]]] = [
            sections(),
            sections(state: .listening),
            sections(state: .transcribing),
            sections(ready: false, waiting: true, takes: 1),
        ]
        for variant in variants {
            XCTAssertEqual(variant.last, Self.places)
        }
    }

    /// The removed rows stay removed: no state resurrects a saved-recording
    /// or delete item.
    func testScenario009() {
        let everything: Set<MenuRow> = Set(
            sections(ready: false, waiting: true, takes: 1)
                .flatMap(\.self)
            + sections(state: .listening, waiting: true).flatMap(\.self)
            + sections(state: .transcribing, waiting: true).flatMap(\.self)
        )
        let allowed: Set<MenuRow> = [
            .statusLine, .stopAndInsert, .cancelDictation, .setupHints, .finishSetup,
            .take(0), .revealRecoveredRecordings,
            .startRecording, .startScreenRecording, .copyLast, .microphonePicker, .onlyMyVoice, .openRamble,
            .settings, .quit,
        ]
        XCTAssertTrue(everything.isSubset(of: allowed))
    }

    /// The notices and the window say that kept audio is in the menu under
    /// Recovered Recordings, so the row is there while there is any. It stays
    /// after a recovery-storage fault too: hiding voice data the app can no
    /// longer clean up would break the privacy promise.
    func testRecoveredAudioIsInTheMenuWhileThereIsAny() {
        XCTAssertEqual(sections(), [Self.start, Self.heard, Self.places], "nothing was kept")
        for menu in [sections(recovered: 1), sections(recoveryFaulted: true), sections(recoveryFaulted: true, recovered: 2)] {
            XCTAssertEqual(menu, [[.revealRecoveredRecordings], Self.start, Self.heard, Self.places])
        }
        for menu in [sections(state: .listening, recovered: 1), sections(state: .listening, recoveryFaulted: true)] {
            XCTAssertFalse(menu.flatMap(\.self).contains(.revealRecoveredRecordings))
        }
    }
}
