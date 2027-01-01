import XCTest
@testable import DictationCore

final class ScreenRecordingHintTests: XCTestCase {
    private func recording(
        _ end: MeetingEndReason? = .stoppedByUser, kind: RecordingCaptureKind = .audio,
        imported: Bool = false, meeting: Bool = false
    ) -> MeetingRecordingMetadata {
        MeetingRecordingMetadata(
            startedAt: .distantPast, systemAudio: .init(wasRequested: meeting),
            endReason: end, captureKind: kind, importLanguage: imported ? .automatic : nil
        )
    }

    func testOnlyACompletedVoiceNoteOrMeetingMakesTheHintDue() {
        let hint = ScreenRecordingHint.waiting
        for item in [recording(nil), recording(.writeFailed), recording(.diskFull), recording(.crashRecovered),
                     recording(imported: true)] {
            XCTAssertEqual(hint.afterSaving(item), .waiting)
        }
        XCTAssertEqual(hint.afterSaving(recording()), .pending)
        XCTAssertEqual(hint.afterSaving(recording(meeting: true)), .pending)
        XCTAssertEqual(hint.afterSaving(recording(kind: .screen)), .done)
    }

    func testWaitsForAQuietWindowEvenAcrossLaunches() {
        let hint = ScreenRecordingHint(saved: ScreenRecordingHint.pending.stored, hasScreenOptions: false, recordings: [recording()])
        XCTAssertEqual(hint, .pending)
        for phase in [ScreenRecordingHint.pending, .showing] {
            XCTAssertTrue(phase.canShow(isIdle: true, inFront: true, hasOtherNote: false))
            XCTAssertFalse(phase.canShow(isIdle: false, inFront: true, hasOtherNote: false))
            XCTAssertFalse(phase.canShow(isIdle: true, inFront: false, hasOtherNote: false))
            XCTAssertFalse(phase.canShow(isIdle: true, inFront: true, hasOtherNote: true))
        }
    }

    func testSeeingTheHintCountsImmediatelyEvenIfTheAppQuitsOrTheRecordingGoes() {
        for phase in [ScreenRecordingHint.showing, .done] {
            let restored = ScreenRecordingHint(saved: phase.stored, hasScreenOptions: false, recordings: [])
            XCTAssertEqual(restored, .done)
            XCTAssertEqual(restored.afterSaving(recording()), .done)
            XCTAssertFalse(restored.canShow(isIdle: true, inFront: true, hasOtherNote: false))
        }
    }

    func testAnUpdateDoesNotMakeTheNextRecordingTheFirst() {
        func start(_ items: [MeetingRecordingMetadata], hasOptions: Bool = false) -> ScreenRecordingHint {
            ScreenRecordingHint(saved: nil, hasScreenOptions: hasOptions, recordings: items)
        }
        XCTAssertEqual(start([]), .waiting)
        XCTAssertEqual(start([recording(imported: true)]), .waiting)
        XCTAssertEqual(start([recording()]), .done)
        XCTAssertEqual(start([recording(kind: .screen)]), .done)
        XCTAssertEqual(start([], hasOptions: true), .done)
    }
}
