import Combine
import XCTest

/// Keys pressed in another app, a file from Finder and a find in Spotlight
/// reach a window that is closed.
@MainActor
final class WindowCallsTests: XCTestCase {
    func testTheAppCallsTheWindowItNeeds() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        var called: [String] = []
        let watching = state.windowCalls().sink { called.append($0) }
        defer { watching.cancel() }
        XCTAssertEqual(called, [], "at rest nothing opens a window")

        state.prepareScreenRecording()
        state.prepareScreenRecording()
        XCTAssertEqual(
            called, [ScreenRecordingSetup.windowID, ScreenRecordingSetup.windowID], "the second press is answered too"
        )
        state.dismissScreenRecordingSetup()
        XCTAssertEqual(called.count, 2, "what is put away asks for nothing")

        let item = UUID()
        state.pendingSpotlightItemID = item
        state.pendingSpotlightItemID = item
        XCTAssertEqual(called.suffix(1), [RecordingsWindow.windowID])
        XCTAssertEqual(called.count, 3)
    }

    /// A file that opened the app is there before anybody listens.
    func testWhatWaitsAlreadyIsAnswered() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        state.pendingSpotlightItemID = UUID()
        var called: [String] = []
        let watching = state.windowCalls().sink { called.append($0) }
        defer { watching.cancel() }
        XCTAssertEqual(called, [RecordingsWindow.windowID])
    }
}
