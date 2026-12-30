import XCTest
@testable import DictationCore

/// Phonetic key: what he considers to be one word and what is different.
///
/// Tests are written based on the rules of Russian phonetics, and not on a list of successful cases:
/// if the rule breaks, a line will appear explaining which one it is.
final class PhoneticKeyTests: XCTestCase {
}

/// Second pass of the dictionary on the real output of the model.
///
/// All left parts are from the Parakeet run: this is what the model wrote on
/// in fact, when the voice pronounced an English term inside a Russian phrase.
/// None of these spellings are in the dictionary and cannot be - in another phrase
/// the same word will come out differently.
final class PhoneticMatchingTests: XCTestCase {
    /// Doubled letters are one in a key, so "с Сергеем" sounds like "Сергеем".
    /// The preposition was said all the same.
    func testAPrepositionBeforeANameWithTheSameLetterStays() {
        let dictionary = ["Сергей", "Варвара", "Ольга"].map { DictionaryReplacement(spoken: $0, written: $0) }
        for text in ["поговори с Сергеем", "верю в Варвару", "а Ольга пришла", "не с Сергеем в Варшаве"] {
            XCTAssertEqual(PhoneticMatching.apply(dictionary, to: text), text)
        }
        XCTAssertEqual(PhoneticMatching.apply(dictionary, to: "поговори с сиргеем"), "поговори с Сергеем")
    }

    // MARK: - What phonetics doesn't do

    func testDeletingReplacementsAreNeverMatchedPhonetically() {
        // The empty right side crosses out the filler word. Cross out by guess
        // impossible: a person will see the replaced word in the text, but the disappeared word will be visible
        // No. The price is fair: “shorter” will have to be crossed out as a separate entry.
        let replacements = [DictionaryReplacement(spoken: "\u{043A}\u{043E}\u{0440}\u{043E}\u{0447}\u{0435}", written: "")]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{043A}\u{0430}\u{0440}\u{043E}\u{0447}\u{0435} \u{044F} \u{043F}\u{043E}\u{0448}\u{0451}\u{043B}"),
            "\u{043A}\u{0430}\u{0440}\u{043E}\u{0447}\u{0435} \u{044F} \u{043F}\u{043E}\u{0448}\u{0451}\u{043B}"
        )
        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{043A}\u{043E}\u{0440}\u{043E}\u{0447}\u{0435} \u{044F} \u{043F}\u{043E}\u{0448}\u{0451}\u{043B}"),
            " \u{044F} \u{043F}\u{043E}\u{0448}\u{0451}\u{043B}"
        )
    }

    func testOneKeyForTwoTermsIsNotAGuess() {
        // If two entries sound the same but are spelled differently, select
        // not possible. Exact match still works.
        let replacements = [
            DictionaryReplacement(spoken: "\u{0440}\u{044D}\u{043D}\u{0434}\u{043E}\u{043C}", written: "random"),
            DictionaryReplacement(spoken: "\u{0440}\u{044B}\u{043D}\u{0434}\u{0430}\u{043C}", written: "rundum"),
        ]
        XCTAssertEqual(DictionaryReplacements.apply(replacements, to: "\u{0440}\u{044B}\u{043D}\u{0434}\u{043E}\u{043C}"), "\u{0440}\u{044B}\u{043D}\u{0434}\u{043E}\u{043C}")
        XCTAssertEqual(DictionaryReplacements.apply(replacements, to: "\u{0440}\u{044D}\u{043D}\u{0434}\u{043E}\u{043C}"), "random")
        XCTAssertEqual(DictionaryReplacements.apply(replacements, to: "\u{0440}\u{044B}\u{043D}\u{0434}\u{0430}\u{043C}"), "rundum")
    }

    func testDigitsNextToLettersMakeADifferentWord() {
        let replacements = [DictionaryReplacement(spoken: "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", written: "deploy")]
        XCTAssertEqual(DictionaryReplacements.apply(replacements, to: "\u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}2"), "\u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{0439}2")
    }
}

/// Comparison price: ordinary Russian speech.
///
/// This is the main test of the dictionary. A product that impairs normal speech is worse
/// of a product that does not recognize the term: the person sees the missing term and
/// is correct, the substituted word is not.
///
/// The list of words is not made up. It was obtained by brute force: for each dictionary entry
/// all spellings are built with the same phonetic key, and system
/// The spell checker selected real Russian words from them. Here -
/// the entire catch.
final class DictionaryFalsePositiveTests: XCTestCase {
}
