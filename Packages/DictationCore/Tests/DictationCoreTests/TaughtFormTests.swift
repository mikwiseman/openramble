import XCTest
@testable import DictationCore

final class TaughtFormTests: XCTestCase {
    func testRememberedNamesAreForgottenAndRespectExplicitRules() {
        let takes = ["Открой Claude.", "Спроси у Claude."]
        let names = OwnNames.found(in: takes)
        let forms = TaughtForm.forms(for: [], snippets: [], ownNames: names)
        XCTAssertEqual(forms, [TaughtForm("клод", takesEndings: true)])
        let pipeline = TextPipeline(context: DictationContext(ownNames: names))
        XCTAssertEqual(pipeline.process("Клод Моне спросил у клода").text, "Клод Моне спросил у Claude")
        XCTAssertTrue(TaughtForm.forms(for: [], snippets: [], ownNames: OwnNames.found(in: [takes[0]])).isEmpty)
        let literal = DictionaryReplacement(spoken: "Claude", written: "Claude", allowsPhoneticMatching: false)
        XCTAssertEqual(TaughtForm.forms(for: [literal], snippets: [], ownNames: names),
                       [TaughtForm("Claude", takesEndings: true)])
    }

    func testExplicitRussianSpellingKeepsItsOwnEndingRule() {
        let explicit = DictionaryReplacement(spoken: "свифт", written: "Swift", inflects: false)
        XCTAssertEqual(TaughtForm.forms(for: [explicit], snippets: [], ownNames: ["Swift"]), [
            TaughtForm("свифт", takesEndings: false), TaughtForm("Swift", takesEndings: false),
        ])
    }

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
