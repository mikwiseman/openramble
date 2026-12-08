import DictationCore
import XCTest

/// The app's own short labels are set in the label face, lowercase. Names keep
/// their capitals, and a label never trails off in an ellipsis.
final class LabelCaseTests: XCTestCase {
    func testLowercasesTheAppsOwnWords() {
        XCTAssertEqual(LabelCase.text("History"), "history")
        XCTAssertEqual(LabelCase.text("Skip the Try-Out"), "skip the try-out")
        XCTAssertEqual(LabelCase.text("Right ⌘"), "right ⌘")
        XCTAssertEqual(LabelCase.text("Сохранена"), "сохранена")
    }

    func testNamesKeepTheirCapitals() {
        XCTAssertEqual(LabelCase.text("Quit OpenRamble"), "quit OpenRamble")
        XCTAssertEqual(LabelCase.text("Open in Finder"), "open in Finder")
        XCTAssertEqual(LabelCase.text("This Mac"), "this Mac")
        XCTAssertEqual(LabelCase.text("AI Workflow"), "AI workflow")
        XCTAssertEqual(LabelCase.text("Send to iPhone"), "send to iPhone")
    }

    /// A feature's name is a name of two words.
    func testTwoWordNamesKeepTheirCapitals() {
        XCTAssertEqual(LabelCase.text("Clean Verbatim"), "Clean Verbatim")
        XCTAssertEqual(LabelCase.text("Apps and Edit Mode"), "apps and Edit Mode")
        XCTAssertEqual(LabelCase.text("Open System Settings"), "open System Settings")
        XCTAssertEqual(LabelCase.text("Summarize with Apple Intelligence"), "summarize with Apple Intelligence")
        XCTAssertEqual(LabelCase.text("OpenRamble Voice v2 is ready"), "OpenRamble Voice v2 is ready")
    }

    func testAChordKeepsItsLetter() {
        XCTAssertEqual(LabelCase.text("Paste ⌘V"), "paste ⌘V")
        XCTAssertEqual(LabelCase.text("⇧⌘A"), "⇧⌘A")
    }

    func testStatesHaveNoEllipsis() {
        XCTAssertEqual(LabelCase.text("Getting ready…"), "getting ready")
        XCTAssertEqual(LabelCase.text("Library..."), "library")
        XCTAssertEqual(LabelCase.text("Записываю…"), "записываю")
    }

    /// The Mac's own words: read from the app's glossary first, then from the
    /// shared table, so a new Mac word is translated without touching the core.
    func testTheMacGlossaryIsTranslated() {
        XCTAssertEqual(L10n.mac("No microphone", language: .english), "No microphone")
        XCTAssertEqual(L10n.mac("No microphone", language: .russian), "Нет микрофона")
        XCTAssertEqual(L10n.mac("History", language: .russian), "История")
        XCTAssertEqual(L10n.mac("History & Recordings", language: .russian), "История и записи")
        XCTAssertEqual(L10n.mac("Search history & recordings", language: .russian), "Поиск по истории и записям")
        XCTAssertEqual(L10n.mac("%@ ago", "5 min", language: .english), "5 min ago")
    }
}
