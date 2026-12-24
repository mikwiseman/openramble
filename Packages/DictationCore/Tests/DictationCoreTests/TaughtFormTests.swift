import XCTest
@testable import DictationCore

final class TaughtFormTests: XCTestCase {
    func testFormsAreIndependentOfBoostsAndNeverIncludeExpansions() {
        let entries = [
            DictionaryReplacement(spoken: "клод", written: "Claude", noAcousticBoost: true),
            DictionaryReplacement(spoken: "комет", written: "commit", inflects: false),
            DictionaryReplacement(spoken: "Qwen", written: "Qwen"),
        ]
        let snippets = [
            VoiceSnippet(trigger: "митинг", expansion: "room"),
            VoiceSnippet(trigger: " ", expansion: "nothing"),
            VoiceSnippet(trigger: "off", expansion: ""),
        ]
        XCTAssertEqual(TaughtForm.forms(for: entries, snippets: snippets), [
            TaughtForm("клод", takesEndings: true), TaughtForm("Claude", takesEndings: true),
            TaughtForm("комет", takesEndings: false), TaughtForm("commit", takesEndings: false),
            TaughtForm("Qwen", takesEndings: true), TaughtForm("митинг", takesEndings: false),
        ])
        XCTAssertTrue(TaughtForm.forms(for: [], snippets: []).isEmpty)
    }
}
