#if RAMBLE_CLEANUP_TRIAL
import DictationCore
import XCTest

/// Uses AppHarness's private support directory and fake copy writer. No real clipboard or history.
@MainActor
final class CleanupHistoryTests: XCTestCase {
    func testCopyDraftLeavesNormalCopyAndTheStoredEntryAlone() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.intelligence.available = false
        let state = harness.makeState()
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: folder)
        let text = "Move the call to Tuesday, sorry, Friday."
        _ = try store.record(text: text, audio: nil, limit: 0)
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)
        let review = try XCTUnwrap(CleanupReview(entry, covered: state.coverHistoryText, shaped: false))
        XCTAssertTrue(harness.copied.isEmpty)
        XCTAssertEqual(review.original, text)
        XCTAssertEqual(review.draft, "Move the call to Friday.")
        XCTAssertTrue(review.copy(ifCurrent: state.history.first, covered: state.coverHistoryText,
                                  shaped: false, write: state.copyWords))
        XCTAssertEqual(harness.copied, ["Move the call to Friday."])
        XCTAssertEqual(state.activeText(for: entry), text)
        XCTAssertNil(state.shapedRambles[entry.id])
        XCTAssertTrue(state.copyHistoryEntry(entry))
        XCTAssertEqual(harness.copied.last, text)
        state.reloadHistoryForTests()
        XCTAssertEqual(state.history, [entry])
        XCTAssertEqual(store.load().first?.text, text)
    }

    func testAnEditAfterOpeningTheSheetCannotBeOverwrittenByTheOldDraft() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.intelligence.available = false
        let state = harness.makeState()
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: folder)
        let text = "Move the call to Sunday, sorry, Monday."
        _ = try store.record(text: text, audio: nil, limit: 0)
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)
        let review = try XCTUnwrap(CleanupReview(entry, covered: false, shaped: false))
        XCTAssertEqual(review.draft, "Move the call to Monday.")
        try store.replaceText("Keep both dates free.", for: entry)
        state.reloadHistoryForTests()
        XCTAssertFalse(review.copy(ifCurrent: state.history.first, covered: false, shaped: false, write: state.copyWords))
        XCTAssertTrue(harness.copied.isEmpty)
        XCTAssertEqual(state.history.first?.text, "Keep both dates free.")
    }
}
#endif
