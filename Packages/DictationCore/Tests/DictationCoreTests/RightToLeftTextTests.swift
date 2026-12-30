import XCTest
@testable import DictationCore

/// Text takes its direction from its first letter, so a Hebrew sentence that
/// opens with "OpenRamble" or "macOS" was drawn left to right, its full stop
/// at the wrong end.
final class RightToLeftTextTests: XCTestCase {
    func testANameOrAnEnglishExampleStaysLeftToRight() {
        for text in ["OpenRamble Voice", "Um, let’s meet Tuesday. Scratch that.", "500 MB", "⌘ + 2"] {
            XCTAssertEqual(AppLanguage.hebrew.inItsDirection(text), text)
        }
    }
}
