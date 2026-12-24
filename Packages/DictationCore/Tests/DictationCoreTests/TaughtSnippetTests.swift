import XCTest
@testable import DictationCore

final class TaughtSnippetTests: XCTestCase {
    func testUsualSpellingOfASnippet() {
        let snippet = VoiceSnippet(trigger: "мой имейл", expansion: "hi@example.com")
        let pipeline = TextPipeline(snippets: [snippet])
        XCTAssertEqual(pipeline.process("Мой email.").text, "hi@example.com")
    }
}

extension TaughtSnippetTests {
    func testProductCapitalsInACompleteRussianShortcut() {
        let snippet = VoiceSnippet(trigger: "мой гитхаб", expansion: "profile")
        let pipeline = TextPipeline(snippets: [snippet])
        XCTAssertEqual(pipeline.process("Мой GitHub.").text, "profile")
        for text in ["мой GitHub в тексте", "`мой GitHub`", "мой GitHub.com", "мой GitHub/path", "мой github/path и github", "мой GitHubActions"] {
            XCTAssertEqual(VoiceSnippets.apply([snippet], to: text, protecting: ProtectedSpanDetector.detect(in: text)), text)
        }
    }

    func testOnlyUnambiguousWholeTriggersExpandOutsideProtectedText() {
        let russian = VoiceSnippet(trigger: "мой имейл", expansion: "address")
        func apply(_ text: String, _ extra: [VoiceSnippet] = []) -> String {
            VoiceSnippets.apply([russian] + extra, to: text, protecting: ProtectedSpanDetector.detect(in: text))
        }
        XCTAssertEqual(apply("Мой email.", [VoiceSnippet(trigger: "мой email", expansion: "other")]), "other")
        XCTAssertEqual(apply("Мой email.", [VoiceSnippet(trigger: "мой емейл", expansion: "other")]), "Мой email.")
        XCTAssertEqual(apply("Дай мой EMAIL завтра."), "Дай address завтра.")
        for text in ["мой emails", "самой email", "`мой email`", "мой mail"] {
            XCTAssertEqual(apply(text), text)
        }
        XCTAssertEqual(apply("Google Meet!", [VoiceSnippet(trigger: "гугл мит", expansion: "room")]), "room")
    }
}
