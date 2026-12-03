import AppKit
import XCTest

/// One icon family in every app. The windows name system symbols and
/// `ToolIcon` hands them the family's drawing, so a name the catalog does not
/// hold would show nothing at all.
@MainActor
final class IconFamilyTests: XCTestCase {
    func testEveryToolTheWindowsNameIsDrawnAtBothSizes() {
        for name in Set(ToolIcon.family.values).sorted() {
            XCTAssertNotNil(Bundle.app.image(forResource: name), name)
            XCTAssertNotNil(Bundle.app.image(forResource: "\(name)-16"), "\(name)-16")
        }
    }

    /// The same feature carries the same tool as on iPhone, Windows and Linux.
    func testAFeatureHasTheSameToolOnEveryPlatform() {
        XCTAssertEqual(ToolIcon.family["text.badge.checkmark"], "ic-snippets", "Clean Verbatim keeps your wording")
        XCTAssertEqual(ToolIcon.family["character.book.closed"], "ic-words", "the dictionary is the book")
        XCTAssertEqual(ToolIcon.family["doc.on.clipboard"], "ic-paste", "the clipboard is paste, not copy")
        XCTAssertEqual(ToolIcon.family["arrow.up.forward.app"], "ic-forward", "a link leaves; the chevron opens a list")
    }
}
