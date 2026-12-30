import DictationCore
import XCTest

@MainActor
final class WindowNoticesTests: XCTestCase {
    private let well = DictationNotice(kind: .info, topic: .answer, message: "It went well.")
    private let failed = DictationNotice(kind: .failure, topic: .answer, message: "It failed.")
    private let found = DictationNotice(kind: .info, topic: .foundAtStart, message: "Something was found.")

    /// With the window open the answer stands over Record, once. Without it, what went wrong is
    /// still there when the window opens, and nothing else is.
    func testWhatIsSaidStandsWhereThePersonIs() {
        var open = WindowNotices()
        for notice in [well, failed, well] { open.take(notice, on: .home) }
        XCTAssertNil(open.onHome)
        XCTAssertEqual(open.overRecord(on: .home)?.notice, failed, "it has its time before what came after it")
        end(open.overRecord(on: .home), of: &open)
        XCTAssertEqual(open.overRecord(on: .home)?.notice, well)
        end(open.overRecord(on: .home), of: &open)
        XCTAssertNil(open.overRecord(on: .home))

        var closed = WindowNotices()
        for notice in [well, failed, failed, found] { closed.take(notice, on: nil) }
        XCTAssertNil(closed.overRecord(on: .home), "Home has a line for it")
        XCTAssertEqual(closed.overRecord(on: .numbers)?.notice, failed)
        for notice in [failed, found] {
            XCTAssertEqual(closed.onHome?.notice, notice)
            end(closed.onHome, of: &closed)
        }
        XCTAssertNil(closed.onHome)

        // It closes before anybody has read it.
        closed.take(failed, on: .numbers)
        closed.windowClosed()
        XCTAssertEqual(closed.onHome?.notice, failed)

        for (topic, page) in [(NoticeTopic.dictionary, WindowPage.dictionary), (.setting, .settings)] {
            let notice = DictationNotice(kind: .failure, topic: topic, message: "It failed.")
            var notices = WindowNotices()
            notices.take(notice, on: page)
            XCTAssertNil(notices.overRecord(on: .home), "\(topic): the page has said it")
            notices.take(notice, on: nil)
            XCTAssertNil(notices.overRecord(on: page), "\(topic): the page says it")
            XCTAssertEqual(notices.onHome?.notice, notice)
        }
    }

    /// Whatever has no topic of its own is about Ramble and stays out of the small window. Only a
    /// recording that did not start is said there: Record has a key that works in every app, and
    /// whoever pressed it would believe that it runs.
    func testTheSmallWindowSaysOnlyWhatIsNotAboutRamble() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = false
        let state = harness.makeState()
        state.notify(DictationNotice(kind: .failure, message: "It failed."))
        XCTAssertEqual(state.lastNotice?.topic.place, .aloud)
        XCTAssertEqual(state.windowNotices.onHome?.notice, state.lastNotice)

        for (page, topic) in [(nil, .recordingTrouble), (.home, .answer), (.game, .recordingTrouble)] as [(WindowPage?, NoticeTopic)] {
            state.pageInSight = { page }
            state.startRecording(includingSystemAudio: false)
            XCTAssertEqual(state.lastNotice?.topic, topic)
        }
        XCTAssertNotNil(state.windowNotices.overRecord(on: .home))
    }

    private func end(_ item: WindowNotices.Item?, of notices: inout WindowNotices) {
        if let item { notices.end(item) }
    }
}
