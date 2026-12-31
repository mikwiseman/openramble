import DictationCore
import XCTest

final class RecordingsPlaceholderTests: XCTestCase {
    func testAnOrdinaryEndingNeedsNoNote() {
        XCTAssertNil(RecordingsPlaceholder.endNote(for: nil))
        XCTAssertNil(RecordingsPlaceholder.endNote(for: .stoppedByUser))
    }

    func testEveryOtherEndingSaysWhatWasKept() throws {
        for reason in [MeetingEndReason.diskFull, .writeFailed, .crashRecovered] {
            let note = try XCTUnwrap(RecordingsPlaceholder.endNote(for: reason))
            XCTAssertTrue(note.contains("kept"), "\(reason): \(note)")
        }
        XCTAssertNotNil(RecordingsPlaceholder.endNote(for: .applicationQuit))
    }

    func testListeningSaysTheTextWaitsForAPause() {
        XCTAssertEqual(RecordingsPlaceholder.listening.title, "Listening")
        XCTAssertTrue(RecordingsPlaceholder.listening.detail.lowercased().contains("transcript"))
        XCTAssertEqual(TranscriptStatusPolicy.backlogVisibleAfter, 3)
    }

    func testPlaceholdersNeverUseRedLanguageOrBlame() {
        for placeholder in [
            RecordingsPlaceholder.notTranscribed, .audioMissing, .importWaiting, .importTranscribing,
            .listening, .stillTranscribing, .noSpeech, .transcriptionDidNotFinish, .waitingForModel,
        ] {
            XCTAssertFalse(placeholder.title.isEmpty)
            XCTAssertFalse(placeholder.detail.isEmpty)
            XCTAssertFalse(placeholder.detail.lowercased().contains("error"))
        }
    }

    func testTheDefaultTitleIsTheDate() {
        let date = Date(timeIntervalSince1970: 1_756_900_000)
        // Ramble's own letters have no narrow space, so the wider one that keeps a line together stands there.
        XCTAssertEqual(RecordingTime.moment(date), date.formatted(date: .abbreviated, time: .shortened).withSpacesInSight)
    }

    func testEveryTranscriptStateHasAPlaceholder() {
        XCTAssertEqual(RecordingsPlaceholder.transcript(for: .live), .stillTranscribing)
        XCTAssertEqual(RecordingsPlaceholder.transcript(for: .complete), .noSpeech)
        XCTAssertEqual(RecordingsPlaceholder.transcript(for: .partial), .transcriptionDidNotFinish)
        XCTAssertEqual(RecordingsPlaceholder.transcript(for: .waitingForModel), .waitingForModel)
        XCTAssertEqual(RecordingsPlaceholder.transcript(for: .none), .notTranscribed)
    }

    func testAOneSidedMeetingCarriesItsNoteAndAVoiceNoteDoesNot() {
        var meeting = MeetingRecordingMetadata(
            startedAt: Date(),
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: false)
        )
        XCTAssertNotNil(RecordingsPlaceholder.degradedNote(for: meeting))
        meeting.systemAudio.everDeliveredAudio = true
        XCTAssertNil(RecordingsPlaceholder.degradedNote(for: meeting))
        let note = MeetingRecordingMetadata(startedAt: Date(), systemAudio: SystemAudioSummary(wasRequested: false))
        XCTAssertNil(RecordingsPlaceholder.degradedNote(for: note))
    }

    func testAMeetingThatMissedTheMicrophoneCarriesTheInverseNote() throws {
        let meeting = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: false,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true)
        )
        let oneLost = try XCTUnwrap(RecordingsPlaceholder.degradedNote(for: meeting))
        XCTAssertTrue(oneLost.contains("Mac") && oneLost.contains("microphone"))
        let both = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: false,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: false)
        )
        let bothLost = try XCTUnwrap(RecordingsPlaceholder.degradedNote(for: both))
        XCTAssertTrue(bothLost.contains("Mac") && bothLost.contains("microphone"))
        XCTAssertNotEqual(bothLost, oneLost)
        let voice = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: false,
            systemAudio: SystemAudioSummary(wasRequested: false)
        )
        XCTAssertEqual(RecordingsPlaceholder.degradedNote(for: voice), "Your microphone wasn’t recorded.")
        let unknown = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: nil,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true)
        )
        XCTAssertNil(RecordingsPlaceholder.degradedNote(for: unknown), "old files must not look degraded")

        let silentScreen = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: false,
            systemAudio: SystemAudioSummary(wasRequested: false),
            captureKind: .screen,
            screenOptions: ScreenRecordingOptions(microphoneEnabled: false, systemAudioEnabled: false)
        )
        XCTAssertNil(
            RecordingsPlaceholder.degradedNote(for: silentScreen),
            "screen recordings made with no voice must not claim the microphone failed"
        )
    }

    func testLosingMacAudioOnScreenDoesNotPromiseAMicrophoneRecording() throws {
        let screen = MeetingRecordingMetadata(
            startedAt: Date(),
            microphoneEverDeliveredAudio: false,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: false),
            captureKind: .screen,
            screenOptions: ScreenRecordingOptions(microphoneEnabled: false, systemAudioEnabled: true)
        )
        let note = try XCTUnwrap(RecordingsPlaceholder.degradedNote(for: screen))
        XCTAssertTrue(note.contains("Mac"))
        XCTAssertFalse(note.contains("microphone"))
    }

    func testNothingIsCoveredOrThrownAwayUntilThePersonAsks() {
        XCTAssertFalse(SettingsDefaults.showsLivePreview)
        XCTAssertFalse(SettingsDefaults.coverHistoryText)
        XCTAssertEqual(SettingsDefaults.historyRetention, .forever)
    }
}
