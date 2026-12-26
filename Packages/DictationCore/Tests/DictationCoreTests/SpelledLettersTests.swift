import XCTest
@testable import DictationCore

/// Letters said one by one are an abbreviation. The broken cases are what
/// Voice 5.1 wrote for computer voices and for real company calls.
final class SpelledLettersTests: XCTestCase {
    func testJoinsAnAbbreviationSaidLetterByLetter() {
        for (heard, written) in [
            ("Export the invoice as a p. d. f.", "Export the invoice as a PDF."),
            ("Update the S. d.K to the new version.", "Update the SDK to the new version."),
            ("Update the S. d.K. to the new version.", "Update the SDK to the new version."),
            ("The D. N. s. change takes an hour.", "The DNS change takes an hour."),
            ("The old service still returns x m. l.", "The old service still returns XML."),
            ("Which l l. m. do you use for this?", "Which LLM do you use for this?"),
            ("The c. f. o. and the c. e. o. spoke.", "The CFO and the CEO spoke."),
            ("Our c. e. o. Anna Lee spoke, and the c. t. o., too.", "Our CEO Anna Lee spoke, and the CTO, too."),
            ("It was the p. d. f. Then we left.", "It was the PDF. Then we left."),
            ("Our a P I returns the wrong date.", "Our API returns the wrong date."),
            ("Fix the u. i. of the app.", "Fix the UI of the app."),
            ("The window has a new u.i.", "The window has a new UI."),
            ("The fund has l. p. s, which grow.", "The fund has LPs, which grow."),
            ("We host the d. n. s here.", "We host the DNS here."),
            ("They drove at ten m. p. h. all day.", "They drove at ten mph all day."),
            ("Send me the f. a. q.!", "Send me the FAQ!"),
            ("Open the u. r. l. scratch that.", "Open the URL. scratch that."),
            ("The c. e. o. no longer calls.", "The CEO no longer calls."),
            ("Look in the s. r. c. folder.", "Look in the src folder."),
            ("Отправь p. d. f. клиенту.", "Отправь PDF клиенту."),
        ] {
            XCTAssertEqual(SpelledLetters.join(heard), written)
            XCTAssertEqual(SpelledLetters.join(written), written, "twice is the same as once")
        }
    }

    func testKeepsLettersThatAreMeant() {
        for text in [
            "J. R. R. Tolkien wrote the book in the U.S.A. in the end.",
            "The call is at 5 p. m. a day later.",
            "The meeting is at 9 a. m. I think.",
            "Bring fruit, e. g. a pear, i. e. a. b. and that.",
            "The answers are a. b. c. and d.",
            "The x y z of it.",
            "The author is J. K. Rowling and A. I. Smith.",
            "Das Buch, der Stift u. s. w. liegen dort.",
            "Firma Novák s. r. o. je z Prahy.",
            "Vitamin d. I think that is it.",
            "It was plan b. a good one.",
            "и т. д. и т. п.",
            "",
        ] {
            XCTAssertEqual(SpelledLetters.join(text), text)
        }
    }

    /// The dictionary reads the joined letters: "cube c. t. l." is kubectl.
    func testTheDictionaryReadsWhatWasJoined() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer, mode: .prose, toneProfile: .prose)
        for (heard, written) in [
            ("Then cube c. t. l. logs the pod.", "Then kubectl logs the pod."),
            ("We host everything on a WS in Frankfurt.", "We host everything on AWS in Frankfurt."),
            ("Write a reg X that matches phone numbers.", "Write a regex that matches phone numbers."),
            ("My sequel to the book is out, read me a page.", "My sequel to the book is out, read me a page."),
        ] {
            XCTAssertEqual(pipeline.run(heard).output.text, written)
        }
    }
}

extension SpelledLettersTests {
    func testAIWithJustTheLastStop() {
        XCTAssertEqual(SpelledLetters.join("We build a i. based tools with them."), "We build AI based tools with them.")
        XCTAssertEqual(SpelledLetters.join("This is about chips and a i. Then we eat."), "This is about chips and AI. Then we eat.")
    }
}
