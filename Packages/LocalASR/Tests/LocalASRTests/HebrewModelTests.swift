import LocalASR
import XCTest

/// Hebrew is a second model, offered where it can be used and used when the
/// keyboard is Hebrew.
final class HebrewModelTests: XCTestCase {
    /// The keyboard is what turns the model on, so the card has to know
    /// whether this Mac has one: without it a downloaded model is never used.
    func testItKnowsWhetherThisMacHasAHebrewKeyboard() {
        XCTAssertFalse(rule(enabled: ["en", "ru"]).hasKeyboard)
        XCTAssertFalse(rule(enabled: ["en", "ru"], model: ready).hasKeyboard, "a download does not add a keyboard")
        XCTAssertTrue(rule(enabled: ["en", "he"]).hasKeyboard)
        XCTAssertTrue(rule(current: "en", enabled: ["he-IL"]).hasKeyboard, "enabled is enough; it need not be the one in use")
    }

    private let ready = ModelState.ready(directory: URL(fileURLWithPath: "/models/hebrew", isDirectory: true))

    private func rule(current: String? = "en", enabled: [String], model: ModelState = .notInstalled) -> HebrewModelRule {
        HebrewModelRule(keyboardLanguage: current, enabledKeyboardLanguages: enabled, model: model)
    }
}
