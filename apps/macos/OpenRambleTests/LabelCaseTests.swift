import DictationCore
import XCTest

/// Label styling keeps the spelling supplied by the translation.
final class LabelCaseTests: XCTestCase {
    func testKeepsTheLocalizedCase() {
        XCTAssertEqual(LabelCase.text("History"), "History")
        XCTAssertEqual(LabelCase.text("Skip the Try-Out"), "Skip the Try-Out")
        XCTAssertEqual(LabelCase.text("Right ⌘"), "Right ⌘")
        XCTAssertEqual(LabelCase.text("Сохранена"), "Сохранена")
    }

    func testNamesKeepTheirCapitals() {
        XCTAssertEqual(LabelCase.text("Quit OpenRamble"), "Quit OpenRamble")
        XCTAssertEqual(LabelCase.text("Open in Finder"), "Open in Finder")
        XCTAssertEqual(LabelCase.text("This Mac"), "This Mac")
        XCTAssertEqual(LabelCase.text("AI Workflow"), "AI Workflow")
        XCTAssertEqual(LabelCase.text("Send to iPhone"), "Send to iPhone")
    }

    /// A feature's name is a name of two words.
    func testTwoWordNamesKeepTheirCapitals() {
        XCTAssertEqual(LabelCase.text("Clean Verbatim"), "Clean Verbatim")
        XCTAssertEqual(LabelCase.text("Apps and Edit Mode"), "Apps and Edit Mode")
        XCTAssertEqual(LabelCase.text("Open System Settings"), "Open System Settings")
        XCTAssertEqual(LabelCase.text("Summarize with Apple Intelligence"), "Summarize with Apple Intelligence")
        XCTAssertEqual(LabelCase.text("OpenRamble Voice v2 is ready"), "OpenRamble Voice v2 is ready")
    }

    func testAChordKeepsItsLetter() {
        XCTAssertEqual(LabelCase.text("Paste ⌘V"), "Paste ⌘V")
        XCTAssertEqual(LabelCase.text("⇧⌘A"), "⇧⌘A")
    }

    func testStatesHaveNoEllipsis() {
        XCTAssertEqual(LabelCase.text("Getting ready…"), "Getting ready")
        XCTAssertEqual(LabelCase.text("Library..."), "Library")
        XCTAssertEqual(LabelCase.text("Записываю…"), "Записываю")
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
