import DictationCore
import XCTest

/// The menu's visibility matrix, pinned as data.
///
/// The menu is the whole interface at rest, and every extra row is a tax on a
/// person mid-thought. These tests document two removals as design decisions:
/// - Background audio transcription remains gone. Failed-transcription and
///   crash recordings expose one Finder destination with a count, so retention
///   is discoverable and deletion stays explicit.
/// - "Copy/Delete Saved Text" are gone, and so are "Insert Last Dictation",
///   "Copy Last Dictation" and "Recent Dictations". Words that could not land
///   are offered in one row until they do; every other one is in History.
/// - Ghost Mode, Whisper Mode, pinning an app, the numbers and "Continue" were
///   five more rows for a day. Mik: "a lot of unnecessary here". At rest the
///   menu is seven rows, and `testAtRestTheMenuIsSevenRows` holds it to that.
final class MenuSectionsTests: XCTestCase {
    private func sections(
        state: DictationState = .idle,
        ready: Bool = true,
        waiting: Bool = false,
        recoveryFaulted: Bool = false,
        takes: Int = 0,
        recording: AppState.MeetingState = .idle,
        unfinished: Int = 0
    ) -> [[MenuRow]] {
        MenuSections.sections(
            state: state,
            isDictationReady: ready,
            wordsAreWaiting: waiting,
            recoveryStorageFaulted: recoveryFaulted,
            // Words that wait are the last take, by definition.
            takes: max(takes, waiting ? 1 : 0),
            recordingState: recording,
            canTellVoicesApart: true,
            pendingRecoveryDrafts: unfinished
        )
    }

    private static let start: [MenuRow] = [.startRecording, .startScreenRecording, .microphonePicker, .onlyMyVoice]
    private static let places: [MenuRow] = [.openRecordings, .settings, .quit]

    func testAtRestTheMenuIsSevenRows() {
        XCTAssertEqual(sections(), [Self.start, Self.places])
        XCTAssertEqual(sections(takes: 9), [Self.start, Self.places], "words that landed are in History")
    }

    /// Something the person did not finish is on top, and only then.
    func testAnUnfinishedDictationIsOfferedOnTop() {
        XCTAssertEqual(sections(unfinished: 2), [[.recoverDrafts], Self.start, Self.places])
        XCTAssertFalse(sections(state: .listening, unfinished: 2).flatMap(\.self).contains(.recoverDrafts))
    }

    /// A running recording takes the place of the idle dictation hint. Active
    /// dictation still has its own controls — the two are orthogonal.
    func testARecordingAddsItsOwnSectionWhateverDictationIsDoing() {
        XCTAssertEqual(
            sections(recording: .recording),
            [[.recordingLine, .pauseRecording, .stopRecording], [.openRecordings, .settings, .quit]]
        )
        XCTAssertFalse(
            sections(recording: .recording).flatMap(\.self).contains(.startRecording),
            "stop replaces start; both at once would toggle twice"
        )
        XCTAssertEqual(
            sections(state: .listening, recording: .recording),
            [
                [.statusLine],
                [.recordingLine, .pauseRecording, .stopRecording],
                [.stopAndInsert, .cancelDictation],
                [.openRecordings, .settings, .quit],
            ]
        )
    }

    /// Two actions, not a hidden mode: "Start Recording" always records
    /// audio, and "Record Screen…" is always one click away. A segmented
    /// Audio|Screen choice in the Recordings window used to decide silently
    /// what the menu's Start Recording did.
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
        XCTAssertEqual(menu.first?.count, 3, "recording status, pause or resume, and stop")
    }

    func testAPausedRecordingCanResumeOrStopWithoutOpeningAWindow() {
        XCTAssertEqual(sections(recording: .paused), [
            [.recordingLine, .resumeRecording, .stopRecording], [.openRecordings, .settings, .quit],
        ])
    }

    func testStartingAndSavingNeverOfferANonfunctionalStartButton() {
        for recording in [AppState.MeetingState.starting, .stopping] {
            XCTAssertEqual(sections(recording: recording), [[.recordingLine], [.openRecordings, .settings, .quit]])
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
        XCTAssertEqual(rows[0], [.startRecording, .startScreenRecording, .microphonePicker])
    }

    /// Words that could not land: why, the words, and then the menu at rest.
    func testScenario002() {
        XCTAssertEqual(
            sections(waiting: true, takes: 1),
            [
                [.statusLine],
                [.take(0)],
                Self.start,
                [.openRecordings, .settings, .quit],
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
                    [.openRecordings, .settings, .quit],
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
                [[.statusLine], [.openRecordings, .settings, .quit]],
                "\(state) must show only the status"
            )
        }
    }

    /// Setup rows appear only while something is missing.
    func testScenario005() {
        XCTAssertEqual(
            sections(ready: false),
            [[.statusLine], [.setupHints, .finishSetup], Self.start, Self.places]
        )
    }

    /// A person mid-setup keeps access to the last take.
    func testScenario006() {
        XCTAssertEqual(
            sections(ready: false, waiting: true, takes: 1),
            [
                [.statusLine],
                [.setupHints, .finishSetup],
                [.take(0)],
                Self.start,
                [.openRecordings, .settings, .quit],
            ]
        )
    }

    /// One row for the words that wait, however many takes came before.
    func testTheWaitingWordsAreOneRow() {
        XCTAssertEqual(sections(waiting: true, takes: 9)[1], [.take(0)])
    }

    /// Settings and Quit close every menu, in every state.
    func testScenario008() {
        let variants: [[[MenuRow]]] = [
            sections(),
            sections(state: .listening),
            sections(state: .transcribing),
            sections(ready: false, waiting: true, takes: 1),
        ]
        for variant in variants {
            XCTAssertEqual(variant.last, [.openRecordings, .settings, .quit])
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
            .startRecording, .startScreenRecording, .microphonePicker, .onlyMyVoice, .openRecordings, .settings, .quit,
        ]
        XCTAssertTrue(everything.isSubset(of: allowed))
    }

    /// Retained audio no longer occupies the daily menu: the failure notice
    /// announces it when it happens and Settings keeps it findable. The one
    /// state that must stay in the menu is a recovery-storage fault — hiding
    /// voice data the app can no longer clean up would break the privacy
    /// promise.
    func testRecoveredAudioStaysOutOfTheMenuUnlessRecoveryFaulted() {
        XCTAssertEqual(
            sections(),
            [Self.start, Self.places],
            "ordinary retained recordings are a Settings affair, not menu debris"
        )
        XCTAssertEqual(
            sections(recoveryFaulted: true),
            [[.revealRecoveredRecordings], Self.start, Self.places]
        )
        XCTAssertFalse(
            sections(state: .listening, recoveryFaulted: true)
                .flatMap(\.self)
                .contains(.revealRecoveredRecordings)
        )
    }
}
