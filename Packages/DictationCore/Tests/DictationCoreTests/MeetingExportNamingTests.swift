import XCTest
@testable import DictationCore

/// A title becomes a file name without becoming a path.
final class MeetingExportNamingTests: XCTestCase {
    func testATitleWithNothingLeftFallsBackToTheDate() {
        for title in ["", "   ", "///", ".", "\n"] {
            XCTAssertEqual(MeetingExportNaming.fileName(title, fallback: "3 September"), "3 September", "\(title)")
        }
    }

    func testALongTitleIsCutOnACharacterBoundary() {
        let name = MeetingExportNaming.fileName(String(repeating: "🙂", count: 200), fallback: "x")
        XCTAssertLessThanOrEqual(name.utf8.count, 200)
        XCTAssertEqual(name.count, 50, "cut between characters, never inside one")
    }
}
