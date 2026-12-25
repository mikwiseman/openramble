import XCTest
@testable import DictationCore

final class TaughtSnippetTests: XCTestCase {
    func testAnAliasNeedsRussianInItsOwnSentence() {
        let pipeline = TextPipeline(snippets: [VoiceSnippet(trigger: "линк", expansion: "private")])
        for sentence in ["Привет! Send me the link tomorrow.", "Send the link. Спасибо."] {
            XCTAssertEqual(pipeline.process(sentence).text, sentence)
        }
        XCTAssertEqual(pipeline.process("Дай link завтра. Send the link.").text, "Дай private завтра. Send the link.")
    }

    func testOneRussianWordDoesNotTurnEnglishProseIntoAShortcut() {
        let snippet = VoiceSnippet(trigger: "линк", expansion: "private")
        let pipeline = TextPipeline(snippets: [snippet])
        XCTAssertEqual(pipeline.process("Send me the link tomorrow.").text, "Send me the link tomorrow.")
        XCTAssertEqual(pipeline.process("Дай link завтра.").text, "Дай private завтра.")
        XCTAssertEqual(pipeline.process("Link.").text, "private")
        let explicit = VoiceSnippet(trigger: "link", expansion: "public")
        XCTAssertEqual(TextPipeline(snippets: [snippet, explicit]).process("Send the link.").text, "Send the public.")
    }

    func testUsualSpellingOfASnippet() {
        let snippet = VoiceSnippet(trigger: "мой имейл", expansion: "hi@example.com")
        let pipeline = TextPipeline(snippets: [snippet])
        XCTAssertEqual(pipeline.process("Мой email.").text, "hi@example.com")
    }
}

extension TaughtSnippetTests {
    func testTwoSpellingsWithTheSameSavedTextAgree() {
        let pipeline = TextPipeline(snippets: ["мой имейл", "мой емейл"].map {
            VoiceSnippet(trigger: $0, expansion: "me@example.com")
        })
        XCTAssertEqual(pipeline.process("Мой email.").text, "me@example.com")
        XCTAssertEqual(pipeline.process("Напиши на мой email завтра.").text, "Напиши на me@example.com завтра.")
    }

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
