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

    func testCaptureAndEditingActionsHaveDistinctDrawings() {
        let pairs = [
            ("video.fill", "video.slash"), ("waveform", "waveform.slash"),
            ("speaker.wave.2", "waveform"), ("gobackward.15", "goforward.15"),
            ("arrow.uturn.backward", "chevron.left"), ("doc.text", "doc.zipper"),
            ("lock.open", "lock.shield.fill"), ("sparkles", "wand.and.stars"),
        ]
        for (first, second) in pairs {
            XCTAssertTrue(ToolIcon.hasFamilyDrawing(first), first)
            XCTAssertTrue(ToolIcon.hasFamilyDrawing(second), second)
            XCTAssertNotEqual(ToolIcon.family[first], ToolIcon.family[second])
        }
    }

    /// The same feature carries the same tool as on iPhone, Windows and Linux.
    func testAFeatureHasTheSameToolOnEveryPlatform() {
        XCTAssertEqual(ToolIcon.family["text.badge.checkmark"], "il-snippets", "Clean Verbatim keeps your wording")
        XCTAssertEqual(ToolIcon.family["character.book.closed"], "il-words", "the dictionary is the book")
        XCTAssertEqual(ToolIcon.family["doc.on.clipboard"], "il-paste", "the clipboard is paste, not copy")
        XCTAssertEqual(ToolIcon.family["arrow.up.forward.app"], "il-forward", "a link leaves; the chevron opens a list")
        XCTAssertEqual(ToolIcon.family["person.wave.2"], "il-voice-lock", "Voice Lock uses its own sign")
        XCTAssertEqual(ToolIcon.family["person.crop.circle"], "il-user", "the owner profile uses user")
        XCTAssertEqual(ToolIcon.family["person.2"], "il-meeting", "other people use people")
        XCTAssertEqual(ToolIcon.assetName(for: "voice-lock", solid: true), "ic-voice-lock")
        XCTAssertNotNil(Bundle.app.image(forResource: "ic-voice-lock-16"))
        XCTAssertNotNil(Bundle.app.image(forResource: "il-eye"))
        XCTAssertNotNil(Bundle.app.image(forResource: "il-eye-off"))
    }
}
