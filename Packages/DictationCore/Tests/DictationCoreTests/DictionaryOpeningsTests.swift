@testable import DictationCore
import XCTest

/// Entries that are nowhere in the text are ruled out before an expression is
/// made for them. Whatever is ruled out would not have matched.
final class DictionaryOpeningsTests: XCTestCase {
    /// Every entry made into an expression, as it was done before.
    private func simple(_ dictionary: [DictionaryReplacement], _ text: String) -> String {
        dictionary.sorted { $0.spoken.count > $1.spoken.count }.reduce(text) { text, entry in
            let spoken = entry.spoken.trimmingCharacters(in: .whitespaces)
            guard !spoken.isEmpty else { return text }
            return DictionaryReplacements.replaceWholeWords(
                of: spoken, with: entry.written, inflected: entry.inflects, in: text
            )
        }
    }

    /// Two texts that look the same can be written differently.
    private func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

    func testALongDictionaryRulesOutOnlyWhatIsNotThere() {
        let odd = [
            ("\u{0432} \u{043F}\u{0440}\u{043E}\u{0434}\u{0435}", "in prod"),
            ("\u{0441}\u{0435}\u{043C}\u{0451}\u{043D}\u{043E}\u{0432}", "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}\u{043E}\u{0432}"),
            ("\u{0435}\u{0308}\u{043B}\u{043A}\u{0430}", "\u{0401}\u{043B}\u{043A}\u{0430}"),
            ("\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0438}\u{0306}", "deploy"),
            (".net", ".NET"), ("x", "eks"), ("\u{0130}zmir", "Izmir"), ("stra\u{00DF}e", "Street"), ("gro\u{1E9E}", "big"), ("Gro\u{00DF}", "Big"), ("  a  b ", "ab"),
            ("\u{03BF}\u{03B4}\u{03CC}\u{03C2}", "Odos"), ("\nnew", "New"), ("\u{0439}", "short i"), (" ", "nothing"),
        ].map { DictionaryReplacement(spoken: $0.0, written: $0.1) }
        let dictionary = StarterDictionary.developer + odd
        for entry in dictionary {
            let spoken = entry.spoken
            for text in [
                spoken,
                "(\(spoken.uppercased())) x \(spoken)\u{0430}",
                "a\u{2029}\(spoken.replacingOccurrences(of: " ", with: " \u{A0}\n")), .NET",
                "un\(spoken) 4\(spoken)".replacingOccurrences(of: "\u{0435}", with: "\u{0451}"),
                "\(spoken.dropLast())\u{043E}\u{043C}, \(spoken.capitalized)\u{0430}\u{043C}\u{0438}",
            ] {
                XCTAssertEqual(scalars(DictionaryReplacements.applyExact([entry], to: text)), scalars(simple([entry], text)))
            }
        }
        // A later entry may match what an earlier one wrote.
        let layers = [("one two three", "four"), ("four five", "six"), ("six", "seven")].map {
            DictionaryReplacement(spoken: $0.0, written: $0.1)
        }
        for text in ["One two three five", dictionary.map(\.spoken).joined(separator: ", ")] {
            let all = dictionary + layers
            XCTAssertEqual(scalars(DictionaryReplacements.applyExact(all, to: text)), scalars(simple(all, text)))
        }
        XCTAssertEqual(DictionaryReplacements.applyExact(layers, to: "One two three five"), "seven")
    }

    func testAnEntryThatIsNotThereIsRuledOut() {
        let openings = DictionaryReplacements.Openings(of: "We sent it to Semyon, \u{0432} \u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{044F}\u{0445}")
        for there in ["sent", "SENT it", "semyon", "\u{0432} \u{043F}\u{0440}\u{043E}\u{0434}\u{0435}", "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}"] {
            XCTAssertTrue(openings.mayBegin(there), there)
        }
        for missing in ["", "ent", "sentry", "seven", "emyon", "\u{0434}\u{0435}\u{043F}\u{043E}"] {
            XCTAssertFalse(openings.mayBegin(missing), missing)
        }
    }
}
