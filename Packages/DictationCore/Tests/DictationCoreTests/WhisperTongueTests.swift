import Foundation
import XCTest
@testable import DictationCore

/// A whisper in Italian, German, French or Spanish, which the second recognizer for
/// English hears by itself. The words below are made up.
final class WhisperTongueTests: XCTestCase {
    /// A stand-in for the system's judge: it knows these words, and is sure where all
    /// the words it knows are of one language out of those it may choose from.
    private static let words: [String: Set<String>] = [
        "it": ["domani", "arrivo", "un", "po", "più", "tardi", "del", "solito", "sì", "grazie", "no"],
        "de": ["ich", "komme", "morgen", "etwas", "später", "nach", "hause", "ja", "gerne"],
        "fr": ["je", "voudrais", "venir", "demain", "matin", "avec", "toi", "oui", "merci"],
        "es": ["mañana", "llego", "un", "poco", "más", "tarde", "de", "lo", "normal", "sí", "gracias", "no"],
        "en": ["i", "will", "come", "a", "little", "later", "tomorrow", "yes", "please", "no", "make", "it", "line"],
        "pl": ["jutro", "przyjdę", "trochę", "później", "niż", "zwykle"],
        "sv": ["i", "morgon", "kommer", "jag", "lite", "senare"],
    ]

    private static let judge: WhisperTongue.Judge = { text, among in
        let said = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let counts = words.filter { among.isEmpty || among.contains($0.key) }.mapValues { $0.intersection(said).count }
        guard let most = counts.values.max(), most > 0 else { return nil }
        let best = counts.filter { $0.value == most }.keys
        return best.count == 1 ? best.first : nil
    }

    private func tongue(_ personal: Set<String>, says heard: String? = nil) -> WhisperTongue {
        WhisperTongue(personal: personal, judge: Self.judge) { _, _, _, _ in heard }
    }

    // MARK: Whether it is asked

    func testItIsAskedWhereThePersonSpeaksOneOfThem() {
        let italian = tongue(["it", "en"])
        for first in [
            "domani arrivo un po più tardi",
            // A few words, letters of a language the person doesn't have, and invented English.
            "sì grazie", "ντομάνι αρίβο ουν πο", "домани ариво ун по", "make it a little line",
            // Nothing at all, and a language that isn't theirs either.
            "", "…", "i morgon kommer jag lite senare",
        ] {
            XCTAssertTrue(italian.mayAsk(about: first, hasRussian: false), first)
        }
    }

    func testItIsNotAskedWhereTheTextIsMostLikelyRight() {
        XCTAssertFalse(tongue(["it", "pl"]).mayAsk(about: "jutro przyjdę trochę później niż zwykle", hasRussian: false))
        XCTAssertFalse(tongue(["de", "el"]).mayAsk(about: "έρχομαι αύριο", hasRussian: false))
        XCTAssertFalse(tongue(["de", "ru"]).mayAsk(about: "приду завтра позже", hasRussian: false))
        XCTAssertFalse(tongue(["de", "uk"]).mayAsk(about: "прийду завтра", hasRussian: false))
        // No Russian keyboard, but the second model for Russian is there.
        XCTAssertFalse(tongue(["de", "en"]).mayAsk(about: "приду завтра позже", hasRussian: true))
    }

    func testWhoeverSpeaksNoneOfThemIsAskedOnlyAboutATextInOne() {
        for personal: Set<String> in [["en"], ["en", "ru"], ["sv", "en"], []] {
            let tongue = tongue(personal)
            XCTAssertTrue(tongue.mayAsk(about: "ich komme morgen etwas später", hasRussian: true))
            for first in ["", "yes please", "i will come a little later", "приду завтра", "ντομάνι αρίβο"] {
                XCTAssertFalse(tongue.mayAsk(about: first, hasRussian: false), first)
            }
        }
    }

    func testFromSilenceItIsNotAskedWhereThePersonHasALanguageItDoesNotKnow() {
        XCTAssertTrue(tongue(["de", "en", "nl"]).mayAsk(about: "", hasRussian: false))
        for other in ["ru", "sv", "he", "uk"] {
            XCTAssertFalse(tongue(["de", "en", other]).mayAsk(about: "", hasRussian: false), other)
        }
        XCTAssertFalse(tongue(["de", "en"]).mayAsk(about: "", hasRussian: true))
    }

    // MARK: What may stand

    func testOnlyALanguageOfThePersonOrOfTheTextMayStand() {
        let french = tongue(["fr", "en"])
        XCTAssertTrue(french.accepts("Je voudrais venir demain matin.", for: "make it a little line", seconds: 3))
        XCTAssertTrue(french.accepts("Oui, merci.", for: "", seconds: 2))
        // English goes the way it always went, and nobody turns into a German.
        XCTAssertFalse(french.accepts("I will come a little later.", for: "je voudrais venir demain", seconds: 3))
        XCTAssertFalse(french.accepts("Ich komme morgen etwas später.", for: "make it a little line", seconds: 3))
        XCTAssertTrue(french.accepts("Ich komme morgen etwas später.", for: "ich komme morgen etwas", seconds: 3))
        // Two languages have this word.
        XCTAssertFalse(tongue(["it", "es"]).accepts("No.", for: "", seconds: 1))
        XCTAssertFalse(tongue([]).accepts("Oui, merci.", for: "oui merci", seconds: 2))
        XCTAssertFalse(french.accepts(" … ", for: "", seconds: 2))
        XCTAssertFalse(french.accepts(
            Array(repeating: "Je voudrais venir demain matin avec toi", count: 6).joined(separator: ", "), for: "", seconds: 2
        ))
    }

    /// Greek for somebody who has no Greek is wrong for sure, and anything is nearer.
    func testLettersOfNobodysLanguageDoNotStay() {
        let two = tongue(["it", "es", "en"])
        for stray in ["ντομάνι αρίβο ουν πο", "домани ариво ун по"] {
            // Two of the languages have this word, and English is the person's as well.
            XCTAssertTrue(two.accepts("No.", for: stray, seconds: 1), stray)
            XCTAssertTrue(two.accepts("I will come a little later.", for: stray, seconds: 3), stray)
            XCTAssertFalse(two.accepts("Ich komme morgen etwas später.", for: stray, seconds: 3), stray)
            XCTAssertFalse(two.accepts("ντομάνι", for: stray, seconds: 3), stray)
            XCTAssertFalse(two.accepts("…", for: stray, seconds: 3), stray)
            XCTAssertFalse(tongue(["it", "el", "ru"]).accepts("No.", for: stray, seconds: 1), stray)
        }
    }

    // MARK: What it is told

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var languages: [String] = []
        var all: [String] { lock.withLock { languages } }
        func add(_ language: String) { lock.withLock { languages.append(language) } }
    }

    /// The languages it was told, one reading after the other ("?" where nobody told it one), and the text.
    private func told(
        _ personal: Set<String>, first: String, hears: String?, whenTold: String? = nil
    ) async -> (asked: [String], text: String?) {
        let asked = Asked()
        let tongue = WhisperTongue(personal: personal, judge: Self.judge) { _, _, _, language in
            asked.add(language ?? "?")
            return language == nil ? hears : whenTold
        }
        let outcome = await written(source(tongue, english: nil), text: first)
        return (asked.all, outcome.written?.text)
    }

    func testItHearsTheLanguageAndIsThenToldIt() async {
        let full = "Je voudrais venir demain matin."
        let invented = await told(["fr", "en"], first: "make it a little line", hears: "je voudrais venir tomorrow", whenTold: full)
        XCTAssertEqual(invented.asked, ["?", "fr"])
        XCTAssertEqual(invented.text, full)
        // Half in one and half in another: the person has one of the four.
        let mixed = await told(["fr", "en"], first: "ζε βουντρέ βενίρ", hears: "je voudrais come tomorrow", whenTold: full)
        XCTAssertEqual(mixed.asked, ["?", "fr"])
        XCTAssertEqual(mixed.text, full)
        // Two of the four, and one word that both have: nobody can tell it one.
        let short = await told(["it", "es"], first: "νο", hears: "No.")
        XCTAssertEqual(short.asked, ["?"])
        XCTAssertEqual(short.text, "No.")
        // Told, it wrote nothing: what it heard by itself is as good as before.
        let once = await told(["fr", "en"], first: "make it a little line", hears: full)
        XCTAssertEqual(once.text, full)
    }

    func testTruncatedRepeatDoesNotDiscardTheCompleteAutomaticReading() async {
        let full = "Je voudrais venir demain matin."
        let result = await told(["fr", "en"], first: "make it a little line", hears: full, whenTold: "Oui, merci.")
        XCTAssertEqual(result.text, full)
    }

    func testWhereTheFirstOneWroteThePersonsLanguageItIsToldAtOnce() async {
        let full = "Je voudrais venir demain matin."
        let own = await told(["fr", "en"], first: "je voudrais venir demain", hears: "I will come tomorrow please.", whenTold: full)
        XCTAssertEqual(own.asked, ["fr"])
        XCTAssertEqual(own.text, full)
        // Nobody knows that this person speaks French, so it has to hear that as well.
        let guest = await told(["en"], first: "je voudrais venir demain", hears: full, whenTold: full)
        XCTAssertEqual(guest.asked, ["?", "fr"])
        XCTAssertEqual(guest.text, full)
    }

    func testAnEnglishWhisperIsNotToldAnotherLanguage() async {
        let english = await told(
            ["fr", "en"], first: "i will come a little later", hears: "I will come a little later.", whenTold: "Oui, merci."
        )
        XCTAssertEqual(english.asked, ["?"])
        XCTAssertNil(english.text)
    }

    // MARK: In a dictation

    private func source(
        _ tongue: WhisperTongue?, english: String? = "I will come a little later tomorrow.", isWhisper: Bool = true
    ) -> SecondEarSource {
        var source = SecondEarSource(
            taught: [], readers: english.map { english in [.english: { _, _ in english }] } ?? [:],
            isEnglish: { Self.judge($0, []) == "en" }
        )
        source.limit = { _ in .seconds(20) }
        source.tongue = tongue
        let steps = (0..<20).map {
            WhisperMode.Step(
                spokenLong: isWhisper ? 0.1 : 0.6, whisperedLong: 0.4, loudness: Float($0) / 10 - 1, isVoiced: true
            )
        }
        source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
        return source
    }

    private func written(_ source: SecondEarSource, text: String, refused: RefusedSound = .none) async -> SecondHearing.Outcome {
        let samples = [Float](repeating: 0.1, count: 4 * 16_000)
        return await DictationController.hearAgain(SecondHearing(
            text: text, words: [], samples: samples, stretches: [TakeStretch(range: samples.indices, text: text)], early: nil,
            source: source, isLocked: true, pipeline: TextPipeline(), scorer: nil, displaced: false, cleaning: nil,
            refused: refused
        ))
    }

    func testAWhisperInOneOfThemIsWrittenByTheSecondOne() async {
        let heard = "Domani arrivo un po' più tardi."
        for first in ["domani arrivo un po tardi", "ντομάνι αρίβο ουν πο", "домани ариво ун по", "make it a little line"] {
            let outcome = await written(source(tongue(["it", "en"], says: heard)), text: first)
            XCTAssertEqual(outcome.written?.text, heard, first)
            XCTAssertEqual(outcome.run.output.text, heard, first)
            XCTAssertEqual(outcome.report?.whisper, .second)
        }
    }

    /// Without the switch, and for an answer that may not stand, all is as before.
    func testOtherwiseEverythingGoesOnAsWithoutIt() async {
        let english = "I will come tomorrow."
        for (tongue, stray) in [
            (nil, true), (tongue(["it", "en"], says: nil), true), (tongue(["it", "en"], says: english), false),
        ] {
            // 0.72: the English one doesn't write a whisper in another language in English.
            for first in ["domani arrivo un po più tardi"] + (stray ? ["ντομάνι αρίβο ουν πο"] : []) {
                let kept = await written(source(tongue), text: first)
                XCTAssertNil(kept.written, first)
                XCTAssertTrue(kept.run.output.text.lowercased().hasPrefix(first), first)
            }
            let english = await written(source(tongue), text: "i will come a little late")
            XCTAssertEqual(english.written?.text, "I will come a little later tomorrow.")
        }
        // Greek letters of somebody without Greek: English that it heard by itself is nearer.
        let nearer = await written(source(tongue(["it", "en"], says: english)), text: "ντομάνι αρίβο ουν πο")
        XCTAssertEqual(nearer.written?.text, english)
    }

    func testAnOrdinaryVoiceAndSoundNobodyMayHearAgainAreNotItsBusiness() async {
        let tongue = tongue(["it", "en"], says: "Domani arrivo un po' più tardi.")
        let spoken = await written(source(tongue, isWhisper: false), text: "domani arrivo un po tardi")
        XCTAssertNil(spoken.written)
        let refused = await written(
            source(tongue), text: "domani arrivo un po tardi", refused: RefusedSound([0..<16_000])
        )
        XCTAssertNil(refused.written)
    }

    /// A much shorter answer means that it missed most of the whisper.
    func testHalfAnAnswerDoesNotReplaceAWholeOne() async {
        let outcome = await written(
            source(tongue(["it"], says: "Sì, grazie.")), text: "domani arrivo un po più tardi del solito"
        )
        XCTAssertNil(outcome.written)
        XCTAssertEqual(outcome.report?.whisper, .first)
    }

    func testFromSilence() async {
        let samples = [Float](repeating: 0.1, count: 2 * 16_000)
        let german = await DictationController.whisperFromSilence(
            samples: samples, source: source(tongue(["de", "en"], says: "Ja, gerne."), english: "Yes, please.")
        )
        XCTAssertEqual(german?.text, "Ja, gerne.")
        for tongue in [nil, tongue(["de", "en"], says: "Yes, please."), tongue(["de", "ru"], says: "Ja, gerne.")] {
            let english = await DictationController.whisperFromSilence(
                samples: samples, source: source(tongue, english: "Yes, please.")
            )
            XCTAssertEqual(english?.text, "Yes, please.")
        }
    }

    func testShortAnswerBeatsWrongScriptButNeverAnActualBlank() async {
        let french = "Oui, merci."
        for first in ["α β γ δ ε", "а б в г д", "ουι μερσί bien α tout"] {
            let heard = await written(source(tongue(["fr", "en"], says: french)), text: first)
            XCTAssertEqual(heard.run.output.text, french)
            XCTAssertEqual(heard.report?.whisper, .second)
            let blank = await written(source(tongue(["fr", "en"], says: "")), text: first)
            XCTAssertFalse(blank.run.output.text.isEmpty)
            XCTAssertNil(blank.written)
        }
        // One stray letter doesn't make a whole sentence wrong.
        for first in ["bonjour tout le monde α", "bonjour tout le monde я"] {
            let kept = await written(source(tongue(["fr", "en"], says: french)), text: first)
            XCTAssertNil(kept.written, first)
        }
    }
}
