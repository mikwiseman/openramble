import XCTest
@testable import DictationCore

/// The recognizer sometimes writes the English "I" small. In an English take
/// it is always the pronoun; in Polish, Danish, Italian and others "i" is a
/// word of its own and stays.
final class EnglishPronounTests: XCTestCase {
    private func written(_ text: String) -> String {
        TextPipeline(mode: .prose, toneProfile: .prose).run(text).output.text
    }

    func testTheEnglishPronounIsWrittenWithACapital() {
        XCTAssertEqual(written("all the recognitions, i think"), "All the recognitions, I think")
        XCTAssertEqual(written("and then i want to go home"), "And then I want to go home")
        XCTAssertEqual(written("i'm ready and i'll call"), "I'm ready and I'll call")
        XCTAssertEqual(written("maybe i\u{2019}ve seen it"), "Maybe I've seen it")
        XCTAssertEqual(written("you know what (i do)"), "You know what (I do)")
        XCTAssertEqual(written("they agree and so do i."), "They agree and so do I.")
    }

    func testOtherLanguagesKeepTheirWord() {
        for text in [
            "Kupiłem chleb i mleko",
            "Vi bor i København",
            "Jag bor i Stockholm just nu",
            "Ho visto i bambini",
            "Kruh i mlijeko su ovdje",
            "Han er i love og regler",
        ] {
            XCTAssertEqual(written(text), text)
        }
    }

    func testCodeAndShorteningsKeepTheirLetter() {
        for text in [
            "The loop is for i in range, you know",
            "The variable i is what you need",
            "Use the index i there",
            "Swap i, j and k in the loop",
            "One of them, i.e. the first",
            "Run `for i in x` with this",
            "The i-th row of the table",
            "The i/o is what you think",
        ] {
            XCTAssertEqual(written(text), text)
        }
    }
}
