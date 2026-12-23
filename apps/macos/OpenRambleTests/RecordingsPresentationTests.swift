import DictationCore
import XCTest

final class RecordingsPresentationTests: XCTestCase {
    func testChannelHeadingsGroupWithoutMergingOrLosingParagraphs() {
        let first = MeetingUtterance(channel: .system, start: 0, end: 2, text: "First")
        let second = MeetingUtterance(channel: .system, start: 2, end: 4, text: "Second")
        let you = MeetingUtterance(channel: .microphone, start: 4, end: 5, text: "Yes")
        let failed = MeetingUtterance(channel: .system, start: 5, end: 6, text: "", isFailed: true)
        let sections = TranscriptSection.make([failed, second, you, first])
        XCTAssertEqual(sections.count, 3)
        XCTAssertEqual(sections.first?.utterances, [first, second])
        XCTAssertEqual(sections.flatMap(\.utterances), [first, second, you, failed])
        var revised = second
        revised.text = "Second, continued"
        XCTAssertEqual(TranscriptSection.make([first, revised]).first?.id, sections.first?.id)
        XCTAssertTrue(TranscriptSection.make([]).isEmpty)
    }

    func testFollowingYieldsToReadingAndResumesOnlyAtTheBottom() {
        var state = TranscriptFollowState()
        XCTAssertTrue(state.followsLatest)
        state.userScrolled(distanceFromBottom: 120)
        XCTAssertFalse(state.followsLatest)
        state.userScrolled(distanceFromBottom: 25)
        XCTAssertFalse(state.followsLatest)
        state.userScrolled(distanceFromBottom: 20)
        XCTAssertTrue(state.followsLatest)
        state.userScrolled(distanceFromBottom: 200)
        state.returnToLatest()
        XCTAssertTrue(state.followsLatest)
    }
}
