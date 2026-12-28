import XCTest
@testable import DictationCore

/// An entry that writes nothing takes its word away, and with it the one mark
/// that belonged only to the word.
final class DictionaryDeletionTests: XCTestCase {
    private let rules = ["короче", "ох", "actually", "как бы"].map { DictionaryReplacement(spoken: $0, written: "") }

    private func process(_ text: String) -> String { TextPipeline(replacements: rules).process(text).text }

    func testAPauseBeforeAHesitationKeepsOnePauseAndProtectsIdentifiers() {
        for (heard, written) in [
            ("Ну вот ...короче ...я жду.", "Ну вот ...я жду."),
            ("We could ...actually ...keep it.", "We could ...keep it."),
            ("We could ...actually keep it.", "We could ... keep it."),
            ("wai.actually", "wai.actually"),
            ("cd ../actually", "cd ../actually"),
            ("See a..actually/file", "See a..actually/file"),
            ("See file..actually now.", "See file..actually now."),
            ("Set /...actually to zero.", "Set /...actually to zero."),
            ("We could ..actually keep it.", "We could .. keep it."),
            ("www.actually.com", "www.actually.com"),
            ("v1.2.actually", "v1.2.actually"),
            ("a...actually.7", "a...actually.7"),
        ] {
            let exact = DictionaryReplacements.apply(rules, to: heard)
            XCTAssertEqual(exact.split(whereSeparator: \.isWhitespace).joined(separator: " "), written, heard)
        }
        // Clean mode also removes a leading "ну" and closes the space before a stop.
        // The dictionary stage above should leave those choices to the cleaner.
        XCTAssertEqual(process("Ну вот ...короче ...я жду."), process("Ну вот ...я жду."))
    }

    func testTheMarkOfADeletedWordGoesWithIt() {
        for (heard, written) in [
            ("Короче, напиши завтра.", "Напиши завтра."),
            ("Напиши завтра. Короче, я жду ответа.", "Напиши завтра. Я жду ответа."),
            ("Это важно, короче.", "Это важно."),
            ("Это важно, короче", "Это важно"),
            ("Ты придёшь, короче?", "Ты придёшь?"),
            ("Мы решили, короче, что встреча завтра.", "Мы решили, что встреча завтра."),
            ("Ох, как хорошо.", "Как хорошо."),
            ("Как бы, короче, напиши завтра.", "Напиши завтра."),
            ("Короче, короче, напиши завтра.", "Напиши завтра."),
            ("Actually, send it tomorrow.", "Send it tomorrow."),
            ("Send it tomorrow, actually.", "Send it tomorrow."),
            ("Короче — напиши завтра.", "Напиши завтра."),
            ("Ответ простой, короче — напиши завтра.", "Ответ простой — напиши завтра."),
        ] {
            XCTAssertEqual(process(heard), written)
        }
    }

    /// A mark that ends a sentence stays, unless the sentence was only the word.
    func testASentenceKeepsItsEnd() {
        for (heard, written) in [
            ("Это важно короче.", "Это важно."),
            ("Это важно! Короче, напиши завтра.", "Это важно! Напиши завтра."),
            ("Это важно. Короче. Напиши завтра.", "Это важно. Напиши завтра."),
            ("Это важно. Короче... Напиши завтра.", "Это важно. Напиши завтра."),
            ("Это важно. Короче", "Это важно."),
            ("Это важно — короче.", "Это важно."),
        ] {
            XCTAssertEqual(process(heard), written)
        }
    }

    /// Between two words nothing but the word goes: their comma is their own.
    func testAMarkOfTheWordsAroundStays() {
        for (heard, written) in [
            ("Он сказал, короче напиши завтра.", "Он сказал, напиши завтра."),
            ("Он сказал короче, что напишет.", "Он сказал, что напишет."),
            ("Это короче важно.", "Это важно."),
        ] {
            XCTAssertEqual(process(heard), written)
        }
    }

    /// The capital that opened the sentence goes to the next word, but a name
    /// in its own letters keeps them.
    func testTheNextWordOpensTheSentence() {
        for (heard, written) in [
            ("Это важно. Короче напиши завтра.", "Это важно. Напиши завтра."),
            ("Это важно. Короче, wai.computer работает.", "Это важно. wai.computer работает."),
            ("Это важно. Короче, iPhone работает.", "Это важно. iPhone работает."),
        ] {
            XCTAssertEqual(process(heard), written)
        }
    }

    /// Only an entry that writes nothing does any of this, and not to a part of
    /// a longer word.
    func testNothingElseChanges() {
        XCTAssertEqual(process("Короче-то некуда."), "Короче-то некуда.")
        let writes = [DictionaryReplacement(spoken: "короче", written: "итак")]
        XCTAssertEqual(DictionaryReplacements.apply(writes, to: "Это, короче, важно."), "Это, итак, важно.")
    }
}
