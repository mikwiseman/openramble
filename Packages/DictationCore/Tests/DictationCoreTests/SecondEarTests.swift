import XCTest
@testable import DictationCore

/// The second ear: another recognizer may respell a word the first was unsure
/// of, and nothing else.
///
/// The rule was measured outside the app, so the numbers here (certainty,
/// likeness, share) are its numbers and not a matter of taste. Every sentence
/// is invented.
final class SecondEarTests: XCTestCase {
    /// A take in which every word is one piece, half a second long.
    private func hear(
        _ text: String,
        _ other: String,
        sure: Double = 0.5,
        certain: [Int: Double] = [:],
        language: SecondEar.Language = .russian,
        keeping: Set<Int> = [],
        inPieces: Bool = false
    ) -> SecondEar.Outcome {
        let written = text.split(separator: " ").map(String.init)
        return SecondEar.respell(
            text,
            words: written.enumerated().map {
                ASRResult.Word(text: $1, start: Double($0), end: Double($0) + 0.5)
            },
            pieces: written.enumerated().map {
                SecondEar.Piece(text: "\u{2581}" + $1, certainty: certain[$0] ?? sure)
            },
            other: other,
            language: language,
            keeping: keeping,
            inPieces: inPieces
        )
    }

    private func text(_ text: String, _ other: String, sure: Double = 0.5) -> String {
        hear(text, other, sure: sure).text
    }

    // MARK: Who is asked

    func testItIsAskedAsSoonAsARussianLetterIsThere() {
        XCTAssertTrue(SecondEar.asks("Привет, world"))
        XCTAssertTrue(SecondEar.asks("Ё"))
        for other in ["Hello, world.", "12", " ", ""] {
            XCTAssertFalse(SecondEar.asks(other), other)
            XCTAssertFalse(SecondEar.hasRussianLetter(other), other)
        }
    }

    /// The measured rule would ask here, the app does not.
    func testItIsNotAskedAboutAnotherLanguageWithTheSameLetters() {
        for other in ["Ще се видим в сряда.", "Зустрінемося в середу."] {
            XCTAssertTrue(SecondEar.hasRussianLetter(other), other)
            XCTAssertFalse(SecondEar.asks(other), other)
        }
    }

    func testEachLanguageHasItsOwnSecondRecognizer() {
        func language(_ text: String, isEnglish: Bool = true) -> SecondEar.Language? {
            SecondEar.language(of: text) { _ in isEnglish }
        }
        XCTAssertEqual(language("Привет, world"), .russian)
        XCTAssertEqual(language("We meet at the station."), .english)
        XCTAssertEqual(language("The café is near the hotel."), .english)
        for nobody in ["Ще се видим в сряда.", "Close the door.", "Καλημέρα σας πώς είστε σήμερα", "今日はいい天気ですね", ""] {
            XCTAssertNil(language(nobody), nobody)
        }
        XCTAssertNil(language("Wir treffen uns am Bahnhof.", isEnglish: false))
    }

    /// Only a long enough text in Latin letters is worth the system's look.
    func testTheSystemIsAskedOnlyWhereItCanTell() {
        var asked: [String] = []
        for text in ["Привет, мир, как дела", "Close the door", "We meet at the station."] {
            _ = SecondEar.language(of: text) { asked.append($0); return true }
        }
        XCTAssertEqual(asked, ["We meet at the station."])
    }

    // MARK: The rule for English

    func testNearlyTheSameTextNeedNotSoundAlikeInside() {
        let mine = "please send the invoice to our new client before lunch"
        let other = "Please send the invoice to our new office before lunch."
        XCTAssertEqual(hear(mine, other, language: .english).text, "please send the invoice to our new office before lunch")
        XCTAssertEqual(hear(mine, other, language: .russian).text, mine)
        XCTAssertEqual(hear(mine, other, certain: [7: 0.98], language: .english).text, mine)
    }

    /// Somebody else may have begun before the person or gone on after them.
    func testAtTheEndsOfATakeAWordHasToSoundAlike() {
        let mine = "please send the invoice to our new client before lunch"
        for other in ["quickly send the invoice to our new client before lunch", "please send the invoice to our new client before nine"] {
            XCTAssertEqual(hear(mine, other, language: .english).text, mine)
        }
    }

    func testAWordOnlyTheFirstHasStaysInEnglishToo() {
        let outcome = hear("well I think we should go home now", "I think we should go now", language: .english)
        XCTAssertEqual(outcome.text, "well I think we should go home now")
        XCTAssertEqual(outcome.changes, [])
    }

    // MARK: The rule

    func testAWordThatSoundsAlikeIsRespelled() {
        XCTAssertEqual(text("мы идем в магозин утром", "Мы идем в магазин утром."), "мы идем в магазин утром")
    }

    func testAWordThatDoesNotSoundAlikeStays() {
        XCTAssertEqual(text("мы идем в школу утром", "мы идем в магазин утром"), "мы идем в школу утром")
    }

    func testAWordTheFirstWasCertainOfStays() {
        XCTAssertEqual(text("мы идем в магозин утром", "мы идем в магазин утром", sure: 0.98), "мы идем в магозин утром")
        XCTAssertEqual(text("мы идем в магозин утром", "мы идем в магазин утром", sure: 0.979999), "мы идем в магазин утром")
    }

    func testTheLeastCertainPieceDecides() {
        let word = [ASRResult.Word(text: "магозин", start: 0, end: 1), ASRResult.Word(text: "открыт", start: 1, end: 2)]
        func outcome(_ last: Double) -> String {
            SecondEar.respell(
                "магозин открыт",
                words: word,
                pieces: [
                    .init(text: "\u{2581}маг", certainty: 0.999), .init(text: "оз", certainty: last),
                    .init(text: "ин", certainty: 0.999), .init(text: "\u{2581}открыт", certainty: 0.999),
                ],
                other: "магазин открыт",
                keeping: []
            ).text
        }
        XCTAssertEqual(outcome(0.6), "магазин открыт")
        XCTAssertEqual(outcome(0.99), "магозин открыт")
    }

    /// The engine writes "ё" and "’" by itself, so the pieces lack them.
    func testLettersTheEngineAddedDoNotLoseTheCertainty() {
        func outcome(_ certainty: Double) -> String {
            SecondEar.respell(
                "её дамик стоит",
                words: [],
                pieces: [
                    .init(text: "\u{2581}е", certainty: 0.999), .init(text: "\u{2581}дамик", certainty: certainty),
                    .init(text: "\u{2581}стоит", certainty: 0.999),
                ],
                other: "ее домик стоит",
                keeping: []
            ).text
        }
        XCTAssertEqual(outcome(0.5), "её домик стоит")
        XCTAssertEqual(outcome(0.99), "её дамик стоит")

        // Two such words in a row share the certainty of the less certain one.
        let both = SecondEar.respell(
            "ёлка её",
            words: [],
            pieces: [.init(text: "\u{2581}лка", certainty: 0.5), .init(text: "\u{2581}е", certainty: 0.99)],
            other: "елка ей",
            keeping: []
        )
        XCTAssertEqual(both.text, "ёлка ей")
    }

    func testAWordWithoutAPieceStays() {
        let outcome = SecondEar.respell("мой дамик", words: [], pieces: [], other: "мой домик", keeping: [])
        XCTAssertEqual(outcome.text, "мой дамик")
    }

    /// The texts are compared without their marks, so a number or a name
    /// from the second one would lose its percent sign, its hyphen, its "&".
    func testEnglishNumbersAndSignsStayTheFirstOnes() {
        func outcome(_ text: String, _ other: String) -> String {
            let pieces = text.split(separator: " ").map { SecondEar.Piece(text: "\u{2581}" + $0, certainty: 0.5) }
            return SecondEar.respell(text, words: [], pieces: pieces, other: other, language: .english, keeping: []).text
        }
        for (text, other) in [
            ("The rate went up to sixty-two percent in the last year.", "The rate went up to 62% in the last year."),
            ("Please send part NW-4-4729 to the office today.", "Please send part NW-44729 to the office today."),
            ("It costs $1,500 a month for all of us here.", "It costs 1500 dollars a month for all of us here."),
            ("It was €35 for each of us in the old town.", "It was 35 euros for each of us in the old town."),
            ("On December 24th we go home to the big house.", "On December 24 we go home to the big house."),
            ("We met in the spring of '99 in the old town.", "We met in the spring of 1999 in the old town."),
            ("Write to version 2.4.1 of the app next week, please.", "Write to version 241 of the app next week, please."),
            ("The people at AT&T said that they will call back.", "The people at ATT said that they will call back."),
            ("Write to anna_lee@gmail.com about the big house.", "Write to annalee@gmail.com about the big house."),
        ] {
            XCTAssertEqual(outcome(text, other), text)
        }
        XCTAssertEqual(
            outcome("We meat at 6:30 p.m. in the big hall there.", "We meet at 630 p.m. in the big hall there."),
            "We meet at 6:30 p.m. in the big hall there."
        )
    }

    /// The same for Russian: "15,50" would become "1550".
    func testRussianNumbersAndSignsStayTheFirstOnes() {
        for (said, other) in [
            ("с вас 15,50 рублей за кофе", "с вас 1550 рублей за кофе"),
            ("скидка 20% на магозин до пятницы", "скидка 20 на магозин до пятницы"),
            ("это стоит двацать рублей у нас", "это стоит 20 рублей у нас"),
        ] {
            XCTAssertEqual(text(said, other), said)
        }
        XCTAssertEqual(text("с вас 15,50 в магозине утром", "с вас 1550 в магазине утром"), "с вас 15,50 в магазине утром")
    }

    func testARespellingCannotAddOrRemoveAHesitantTakeBack() {
        let original = "Запиши адрес. Забудь, эм, лето. Жди осень."
        let command = "Запиши адрес. Забудь, эм, это. Жди осень."
        XCTAssertEqual(text(original, command), original)
        XCTAssertEqual(text(command, original), command)
        XCTAssertEqual(TextPipeline().process(command).text, "Жди осень.")
    }

    func testACommandAcrossAHesitationCannotTradePlacesWithADirectOne() {
        let first = "Запиши адрес. Забудь лето, забудь, эм, это. Жди осень."
        let other = "Запиши адрес. Забудь это, забудь, эм, лето. Жди осень."
        XCTAssertEqual(text(first, other), first)
        XCTAssertEqual(text(other, first), other)
    }

    func testEqualTakeBackCountsDoNotIdentifyTheSentence() {
        let pipeline = TextPipeline()
        for cue in ["Забудь", "Забудь, эм,"] {
            let first = "Запиши адрес. \(cue) это. Запиши время. \(cue) лето. Жди осень."
            let other = "Запиши адрес. \(cue) лето. Запиши время. \(cue) это. Жди осень."
            let result = hear(first, other)
            XCTAssertEqual(result.text, first)
            XCTAssertTrue(result.changes.isEmpty)
            XCTAssertEqual(text(other, first), other)
            XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        }
    }

    func testARespellingCannotMoveAStopBeforeATakeBack() {
        let first = "Купи молако сиводня. Па звани маме."
        let other = "Купи молоко. Сегодня позвони маме."
        for last in [" Забудь это. Жди осень.", " Забудь, эм, это. Жди осень."] {
            let result = hear(first + last, other + last)
            XCTAssertEqual(result.text, first + last)
            XCTAssertTrue(result.changes.isEmpty)
            XCTAssertEqual(text(other + last, first + last), other + last)
        }
        // The same spelling is still taken without a command or after the last one.
        for last in [" Жди осень.", " Не забудь это летом."] {
            XCTAssertEqual(text(first + last, other + last), other + last)
        }
        let earlier = "Запиши адрес. Забудь это. "
        XCTAssertEqual(text(earlier + first, earlier + other), earlier + other)
    }

    func testATakeBackCannotReachPastANewHesitation() {
        let first = "Купи молоко. Ем. Забудь это. Жди осень."
        let other = "Купи молоко. Эм. Забудь это. Жди осень."
        XCTAssertEqual(text(first, other), first)
        XCTAssertEqual(text(other, first), other)
    }

    /// The command stands at the same words, but a sentence would be gone, or
    /// two would be one.
    func testAReadingWithAMovedCommandCostsNoSentence() {
        let pipeline = TextPipeline()
        for (first, other) in [
            ("Стой! Во время позвони и не забудь это.", "Вовремя позвони и не забудь это."),
            (
                "Приходи во время, забудь это. Стой! Даждись меня на вокзале.",
                "Приходи вовремя, забудь это. Дождись меня на вокзале."
            ),
            ("Стой! Во время пазвани и не забудь это.", "Вовремя. Позвони и не забудь это."),
            ("Мы придом. Во время он позвал и не забудь это.", "Мы придём вовремя он позвал и не забудь это."),
        ] {
            XCTAssertEqual(text(first, other), first)
            XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        }
    }

    /// "Во время" is two words and "вовремя" one, so the command is another word
    /// of its sentence. It stands at the same words all the same.
    func testAJoinedOrSplitWordInTheSentenceOfACommandIsRespelled() {
        let pipeline = TextPipeline()
        for (first, other) in [
            ("Приходи во время и не забудь это.", "Приходи вовремя и не забудь это."),
            ("Приходи во время, забудь, эм, это. Жди осень.", "Приходи вовремя, забудь, эм, это. Жди осень."),
            (
                "Вот нисомной не забудь это. Запиши адрес. Приходи во время, забудь это. Жди осень.",
                "Вот не со мной не забудь это. Запиши адрес. Приходи вовремя, забудь это. Жди осень."
            ),
        ] {
            XCTAssertEqual(text(first, other), other)
            XCTAssertEqual(text(other, first), first)
            XCTAssertTrue(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        }
    }

    /// The same words, but they would take back another sentence, or none.
    func testAJoinedWordCannotChangeWhatACommandTakesBack() {
        let pipeline = TextPipeline()
        for (first, other) in [
            ("Запиши адрес. Не т, забудь это. Жди осень.", "Запиши адрес. Нет, забудь это. Жди осень."),
            ("Запиши адрес. Не т забудь это. Жди осень.", "Запиши адрес. Нет забудь это. Жди осень."),
            (
                "Приходи во время, забудь лето, забудь, эм, это. Жди осень.",
                "Приходи вовремя, забудь это, забудь, эм, лето. Жди осень."
            ),
        ] {
            XCTAssertEqual(text(first, other), first)
            XCTAssertEqual(text(other, first), other)
            XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        }
    }

    func testAnEarlierWordCanSplitWithoutMovingATakeBack() {
        let first = "Вот нисомной тут. Запиши адрес. Забудь это. Жди осень."
        let other = "Вот не со мной тут. Запиши адрес. Забудь это. Жди осень."
        XCTAssertEqual(text(first, other), other)
    }

    // MARK: A word that says no

    /// Without its "не" a sentence says the opposite, and leaving a short word
    /// out costs little in the sound.
    func testAWordThatSaysNoStays() {
        let everything: [(SecondEar.Language, String, String, String)] = [
            // Nearly as many letters, so no word seemed to be missing.
            (.russian, "прошу не оплачивать этот счет", "прошу оплачивайте этот счет", "прошу не оплачивать этот счет"),
            (.english, "please do not open this door today", "please do opening this door today", "please do not open this door today"),
            // As many words, but none of them says no.
            (.russian, "это не лучшие процедуры для нас", "это наилучшие из процедур для нас", "это не лучшие процедуры для нас"),
            (.russian, "мы не едем", "мы на едем", "мы не едем"),
            (.english, "we do not know them at all here", "we do now know them at all here", "we do not know them at all here"),
            (.english, "we don't know them at all here", "we do know them at all here", "we don't know them at all here"),
            // With fewer letters, `withoutLosses` keeps the "not" and respells its neighbour.
            (.english, "please do not pay this bill today", "please do paid this bill today", "please do not paid this bill today"),
            // It says no as well, in other words.
            (.russian, "это не которые из нас", "это некоторые из нас", "это некоторые из нас"),
            (.russian, "он не прав совсем", "он неправ совсем", "он неправ совсем"),
            (.english, "we can not come to the harbor today", "we cannot come to the harbor today", "we cannot come to the harbor today"),
            // What only the second one denies comes in as before.
            (.russian, "вот нисомной тут", "вот не со мной тут", "вот не со мной тут"),
            // The word beside it is still put right.
            (.russian, "мы не идем в магозин утром", "мы не идем в магазин утром", "мы не идем в магазин утром"),
        ]
        for (language, said, other, expected) in everything {
            let words = said.split(separator: " ").enumerated().map {
                ASRResult.Word(text: String($1), start: Double($0), end: Double($0) + 0.5)
            }
            let outcome = SecondEar.respell(
                said, words: words, pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: 0.5) },
                other: other, language: language, keeping: [], listener: .init(length: 9_000) { _, _, _ in -1 }
            )
            XCTAssertEqual(outcome.text, expected)
        }
    }

    func testMatchingDifferentCopiesCannotWriteAThirdOne() {
        let said = "scratch that write the adress. we went! we went"
        let heard = "scratch that write the address. we vent! we went"
        XCTAssertEqual(hear(said, heard, language: .english).text, said)
        let twice = "Позвони во время, идём в магозин. идём в магозин, ни слова потом домой"
        let revised = "Позвони вовремя, идём в магазин. идём в магозин, слова потом домой"
        XCTAssertEqual(hear(twice, revised).text, twice)
    }

    func testAnIncompleteReadingDoesNotWriteAJoinOverHalfAWord() {
        let text = "Приходи во время. Забудь это. Позвони во время ни слова потом домой"
        let other = "Приходи вовремя. Забудь это. Позвони вовремя слова потом домой"
        XCTAssertEqual(
            hear(text, other, inPieces: true).text,
            "Приходи вовремя. Забудь это. Позвони во время ни слова потом домой"
        )
        let split = "Потом и мага зин закрыт до утра"
        XCTAssertEqual(hear(split, "Потом магазин закрыт до утра", inPieces: true).text, split)
    }

    /// Where the place falls apart into words, the "не" stays and the word
    /// beside it is put right.
    func testInPiecesAWordThatSaysNoStays() {
        XCTAssertEqual(
            hear("мы не магозин ищем", "мы магазин ищем", inPieces: true).text, "мы не магазин ищем"
        )
        XCTAssertEqual(
            hear("прошу не оплачивать этот счет", "прошу оплачивайте этот счет", inPieces: true).text,
            "прошу не оплачивать этот счет"
        )
    }

    /// By ear it counts how likely the words are in the sound, and nothing else.
    /// The spans and the spellings it asks for are among the shared cases.
    func testByEarTheSoundDecides() {
        let words = ["we", "met", "the", "plumber", "at", "noon"].enumerated().map {
            ASRResult.Word(text: $1, start: Double($0), end: Double($0) + 0.5)
        }
        func respell(_ other: String, _ score: @escaping AcousticSpanScorer) -> SecondEar.Outcome {
            SecondEar.respell(
                "we met the plumber at noon", words: words,
                pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: 0.5) },
                other: other, language: .english, keeping: [], listener: .init(length: 6_500, score: score)
            )
        }
        // 38 frames from "the" to "noon": a quarter of a point for each is 9.5.
        let near = respell("we met the doctor at noon") { text, _, _ in text == "the plumber at" ? -1 : -1.25 }
        XCTAssertEqual(near.text, "we met the doctor at noon")
        let far = respell("we met the doctor at noon") { text, _, _ in text == "the plumber at" ? -1 : -1.5 }
        XCTAssertEqual(far.text, "we met the plumber at noon")
        XCTAssertTrue(far.heardOther)
        let unknown = respell("we met the doctor at noon") { _, _, _ in nil }
        XCTAssertEqual(unknown.text, "we met the plumber at noon")
        // Words only one of the two has are still nobody's business.
        let more = respell("well we met the plumber at noon today") { _, _, _ in 0 }
        XCTAssertEqual(more.text, "we met the plumber at noon")
    }

    /// A take in which every word is unsure. By ear the first one finds what the
    /// second one wrote so many points less likely than its own words.
    private func hearByEar(
        _ said: String, _ other: String, _ language: SecondEar.Language, behind: Double?
    ) -> String {
        let words = said.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0), end: Double($0) + 0.5)
        }
        let own = said.replacing("\u{2019}", with: "'")
        let listener = behind.map { behind in
            SecondEar.Listener(length: 20_000) { text, from, to in
                Float(-1 - (own.contains(text) ? 0 : behind) / Double((to - from) / 80))
            }
        }
        return SecondEar.respell(
            said, words: words, pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: 0.5) },
            other: other, language: language, keeping: [], listener: listener
        ).text
    }

    func testByEarNoWordGetsLostInEitherLanguage() {
        XCTAssertEqual(
            hearByEar("we walked down to the harber at noon", "we walked harbor at noon", .english, behind: 1),
            "we walked down to the harbor at noon"
        )
        XCTAssertEqual(
            hearByEar("мы идем и в магозин утром", "мы идем магазин утром", .russian, behind: 1),
            "мы идем и в магазин утром"
        )
    }

    func testByEarOneLimitServesBothLanguages() {
        for (language, said, other) in [
            (SecondEar.Language.english, "we met the plumber at noon", "we met the doctor at noon"),
            (.russian, "мы ждем маляра до утра", "мы ждем слесаря до утра"),
        ] {
            XCTAssertEqual(hearByEar(said, other, language, behind: 11.9), other)
            XCTAssertEqual(hearByEar(said, other, language, behind: 12.1), said)
        }
    }

    /// "Don't" and "who's" are two words to the rule and one to the person.
    func testAWordWithAnApostropheIsNotTorn() {
        for (said, other, whole, byEar) in [
            // Without a word lost it would be "do't".
            ("I don't think so at all", "I do think so at all", "I don't think so at all", "I don't think so at all"),
            // Its second half alone would be "who'is".
            (
                "who's coming to the harbor", "who is coming to the harbor",
                "who's coming to the harbor", "who's coming to the harbor"
            ),
            (
                "the captain\u{2019}s ship is here", "the captain Scarlet ship is here",
                "the captain\u{2019}s ship is here", "the captain\u{2019}s ship is here"
            ),
            // The comma can't go where the apostrophe is: "uh'is".
            (
                "well it's a ship from the harbor", "well uh, is a ship from the harbor",
                "well it's a ship from the harbor", "well it's a ship from the harbor"
            ),
            // One written word for another.
            (
                "well it's a ship from the harbor", "well its a ship from the harbor",
                "well its a ship from the harbor", "well its a ship from the harbor"
            ),
            // The half that both have joined stays joined.
            (
                "we can't come to the harbor", "we don't come to the harbor",
                "we don't come to the harbor", "we don't come to the harbor"
            ),
            (
                "you're coat is in the harbor", "your coat is in the harbor",
                "your coat is in the harbor", "you're coat is in the harbor"
            ),
        ] {
            XCTAssertEqual(hearByEar(said, other, .english, behind: nil), whole, "without an ear: \(said)")
            XCTAssertEqual(hearByEar(said, other, .english, behind: 1), byEar, "by ear: \(said)")
        }
    }

    /// A hyphenated word is not torn by a lost half, several words, a stop, or
    /// an apostrophe, while one respelled half beside the same other half keeps
    /// its hyphen.
    func testAWordWithAHyphenIsNotTorn() {
        for (said, other, whole, byEar) in [
            // Without a word lost, `withoutLosses` would make "selling-driving" or "self-diving".
            (
                "we saw self-driving cars at noon", "we saw selling cars at noon",
                "we saw selling cars at noon", "we saw self-driving cars at noon"
            ),
            (
                "we saw self-driving cars at noon", "we saw diving cars at noon",
                "we saw diving cars at noon", "we saw self-driving cars at noon"
            ),
            // Several words cannot glue onto one side of a hyphen: "well-I know", "we do-known".
            (
                "this is a well-known fact at noon", "this is a well I know fact at noon",
                "this is a well-known fact at noon", "this is a well-known fact at noon"
            ),
            (
                "this is a well-known fact at noon", "this is a we do known fact at noon",
                "this is a well-known fact at noon", "this is a well-known fact at noon"
            ),
            // A comma cannot go where a hyphen is: "well-now", "uh-yes".
            (
                "this is a well-known fact at noon", "this is a well, now fact at noon",
                "this is a well-known fact at noon", "this is a well-known fact at noon"
            ),
            (
                "this is a well-known fact at noon", "this is a uh, yes fact at noon",
                "this is a well-known fact at noon", "this is a well-known fact at noon"
            ),
            // An apostrophe in the second text does not leave a hyphen: "we-re".
            (
                "we-are coming to the harbor at noon", "we're coming to the harbor at noon",
                "we-are coming to the harbor at noon", "we-are coming to the harbor at noon"
            ),
            // Valid hyphen changes stay untouched: both hyphenated, one respelled half, joined.
            (
                "this is a well-known fact at noon", "this is a well-to-do fact at noon",
                "this is a well-to-do fact at noon", "this is a well-to-do fact at noon"
            ),
            (
                "this is a well-knon fact at noon", "this is a well known fact at noon",
                "this is a well-known fact at noon", "this is a well-known fact at noon"
            ),
            (
                "they filed counter-claims at noon today", "they filed counterclaims at noon today",
                "they filed counterclaims at noon today", "they filed counterclaims at noon today"
            ),
        ] {
            XCTAssertEqual(hearByEar(said, other, .english, behind: nil), whole, "without an ear: \(said)")
            XCTAssertEqual(hearByEar(said, other, .english, behind: 1), byEar, "by ear: \(said)")
        }
    }

    func testAnotherTakeIsNotHeardAtAll() {
        let outcome = hear("мы идем в магозин утром", "вы видели магазин")
        XCTAssertEqual(outcome.text, "мы идем в магозин утром")
        XCTAssertFalse(outcome.heardOther)
        XCTAssertEqual(outcome.changes, [])
    }

    func testHalfOfTheWordsIsEnoughToBeHeard() {
        XCTAssertEqual(text("дамик стоит", "домик стоит"), "домик стоит")
        XCTAssertEqual(text("дамик стаял там", "домик стоял там"), "дамик стаял там")
    }

    /// Read in pieces the second one leaves words out, read whole it hardly does.
    func testATakeReadInPiecesLosesNoWord() {
        func both(_ text: String, _ other: String) -> [String] {
            [false, true].map { hear(text, other, inPieces: $0).text }
        }
        XCTAssertEqual(
            both("мы идем и в магозин утром", "Мы идем магазин утром."),
            ["мы идем магазин утром", "мы идем и в магазин утром"]
        )
        // Each word stands for the one it sounds most like, in their order.
        XCTAssertEqual(
            both("ну вот, и потом дамик стаял там весь год", "ну вот домик стоял там весь год"),
            ["ну вот, домик стоял там весь год", "ну вот, и потом домик стоял там весь год"]
        )
        // One word written in two parts, and a place that grows, stay whole.
        XCTAssertEqual(
            both("иду в мага зин утром", "иду в магазин утром"), Array(repeating: "иду в магазин утром", count: 2)
        )
        XCTAssertEqual(
            both("идем вмагазин утром", "идем в магазин утром"), Array(repeating: "идем в магазин утром", count: 2)
        )
    }

    func testInPiecesAWordThatStaysKeepsItsTimeAndAKeptWordItsPlace() {
        let outcome = hear("мы идем и в магозин утром", "мы идем магазин утром", inPieces: true)
        XCTAssertEqual(outcome.changes, [.init(was: 4..<5, now: 4..<5)])
        XCTAssertEqual(outcome.words.map(\.start), [0, 1, 2, 3, 4, 5])
        let kept = hear("мы идем и в магозин утром", "мы идем магазин утром", keeping: [3], inPieces: true)
        XCTAssertEqual(kept.text, "мы идем и в магозин утром")
    }

    func testWordsOnlyTheOtherHasAreDropped() {
        let outcome = hear("мы идем домой", "алло мы идем скорее домой пока")
        XCTAssertEqual(outcome.text, "мы идем домой")
        XCTAssertTrue(outcome.heardOther)
        XCTAssertEqual(outcome.changes, [])
    }

    func testWordsOnlyTheFirstHasStay() {
        XCTAssertEqual(text("мы сегодня идем домой", "мы идем домой"), "мы сегодня идем домой")
    }

    func testAWordInLatinLettersStays() {
        XCTAssertEqual(text("это deploy завтра", "это деплой завтра"), "это deploy завтра")
        XCTAssertEqual(text("это depлой завтра", "это деплой завтра"), "это depлой завтра")
    }

    func testLikenessOfExactlyHalfIsEnough() {
        // "аб" and "бг" have one letter of two in common, "аб" and "бгд" less.
        XCTAssertEqual(text("вот аб тут", "вот бг тут"), "вот бг тут")
        XCTAssertEqual(text("вот аб тут", "вот бгд тут"), "вот аб тут")
    }

    func testAPlaceTakesAtMostTwoWordsMore() {
        XCTAssertEqual(text("вот нисомной тут", "вот не со мной тут"), "вот не со мной тут")
        XCTAssertEqual(text("вот нисомнойтам тут", "вот не со мной там тут"), "вот нисомнойтам тут")
    }

    func testAnEmptyTakeStaysEmpty() {
        XCTAssertEqual(hear("", "кто-то говорит"), SecondEar.Outcome(text: "", words: [], changes: [], heardOther: false))
        XCTAssertEqual(text("мы идем", ""), "мы идем")
    }

    /// The places are found the way the measured rule found them: the longest
    /// run both have, the earliest of two, then the same on either side of it.
    func testTheStepsAreTheOnesTheRuleWasMeasuredWith() {
        func steps(_ old: String, _ new: String) -> [String] {
            func words(_ text: String) -> [[Unicode.Scalar]] { text.split(separator: " ").map { Array($0.unicodeScalars) } }
            return SecondEar.steps(from: words(old), to: words(new)).map { step in
                let kind = step.same ? "=" : step.old.isEmpty ? "+" : step.new.isEmpty ? "-" : "~"
                return "\(kind)\(step.old.lowerBound),\(step.old.upperBound),\(step.new.lowerBound),\(step.new.upperBound)"
            }
        }
        XCTAssertEqual(steps("a b c a b", "a b a b c"), ["+0,0,0,2", "=0,3,2,5", "-3,5,5,5"])
        XCTAssertEqual(steps("a x b x c", "x a x c x"), ["+0,0,0,1", "=0,2,1,3", "~2,3,3,4", "=3,4,4,5", "-4,5,5,5"])
        XCTAssertEqual(steps("a a a", "a a"), ["=0,2,0,2", "-2,3,2,2"])
        XCTAssertEqual(steps("a b", "b a"), ["+0,0,0,1", "=0,1,1,2", "-1,2,2,2"])
        XCTAssertEqual(steps("q a b x c d", "a b y c d f"), ["-0,1,0,0", "=1,3,0,2", "~3,4,2,3", "=4,6,3,5", "+6,6,5,6"])
        XCTAssertEqual(steps("", "a"), ["+0,0,0,1"])
        XCTAssertEqual(steps("", ""), [])
    }

    // MARK: Marks and capitals

    func testTheMarksAroundAChangedWordStay() {
        XCTAssertEqual(
            text("Мы идем в «магозин», утром!", "мы идем в магазин. Утром?"),
            "Мы идем в «магазин», утром!"
        )
    }

    func testTheMarksBetweenAsManyWordsStay() {
        XCTAssertEqual(text("вот дамик, стаял там давно", "вот домик стоял там давно"), "вот домик, стоял там давно")
        XCTAssertEqual(text("вот дамик стаял там давно", "вот домик, стоял там давно"), "вот домик стоял там давно")
    }

    func testAnotherNumberOfWordsBringsItsOwnMarks() {
        XCTAssertEqual(text("вот нетда тут давно", "вот нет, да тут давно"), "вот нет, да тут давно")
    }

    func testAHyphenIsSpelling() {
        XCTAssertEqual(text("вот какойто дом", "вот какой-то дом"), "вот какой-то дом")
        XCTAssertEqual(text("вот какои токи дом", "вот какой-таки дом"), "вот какой-таки дом")
        XCTAssertEqual(text("вот какои-токи дом", "вот какой таки дом"), "вот какой таки дом")
        XCTAssertEqual(text("скажи по-руски, это", "скажи по русски это"), "скажи по-русски, это")
    }

    func testACapitalInsideASentenceComesFromTheOther() {
        XCTAssertEqual(text("вчера наста пришла домой", "Вчера Настя пришла домой."), "вчера Настя пришла домой")
        XCTAssertEqual(text("вчера Расса выпала утром", "вчера роса выпала утром"), "вчера роса выпала утром")
    }

    func testTheCapitalOfASentenceBelongsToThePlace() {
        // The first starts a sentence here, the other does not.
        XCTAssertEqual(text("Да. Дамик стоит там", "да, домик стоит там"), "Да. Домик стоит там")
        // The other starts one, the first does not.
        XCTAssertEqual(text("да, дамик стоит там", "Да. Домик стоит там"), "да, домик стоит там")
        XCTAssertEqual(text("Дамик стоит там", "домик стоит там"), "Домик стоит там")
        XCTAssertEqual(text("Нисомной он там стоит", "не со мной он там стоит"), "Не со мной он там стоит")
    }

    func testANameInCapitalsIsNeverMadeSmall() {
        XCTAssertEqual(text("да, мгк стоит там", "Да. МГУ стоит там"), "да, МГУ стоит там")
    }

    func testTheOthersOwnSpellingIsKept() {
        XCTAssertEqual(text("вот чюрный дом", "вот чёрный дом"), "вот чёрный дом")
        // ё and е are one letter, so this is no change at all.
        XCTAssertEqual(text("вот черный дом", "вот чёрный дом"), "вот черный дом")
    }

    func testEverythingElseIsByteForByteTheSame() {
        let said = "  Мы\u{00A0}идем — в  магозин…\nутром "
        let outcome = SecondEar.respell(
            said, words: [], pieces: said.split(whereSeparator: \.isWhitespace).map { .init(text: "\u{2581}\($0)", certainty: 0.5) },
            other: "Мы идем в магазин утром", keeping: []
        )
        XCTAssertEqual(outcome.text, "  Мы\u{00A0}идем — в  магазин…\nутром ")
    }

    // MARK: Words and times

    func testAChangedWordKeepsItsTimes() {
        let outcome = hear("мы идем в магозин, утром", "мы идем в магазин утром")
        XCTAssertEqual(outcome.words.map(\.text), ["мы", "идем", "в", "магазин,", "утром"])
        XCTAssertEqual(outcome.words.map(\.start), [0, 1, 2, 3, 4])
        XCTAssertEqual(outcome.words[3].end, 3.5)
        XCTAssertEqual(outcome.changes, [.init(was: 3..<4, now: 3..<4)])
    }

    func testAsManyWordsAsBeforeKeepThePauseBetweenThem() {
        let outcome = hear("вот дамик стаял там давно", "вот домик стоял там давно")
        XCTAssertEqual(outcome.changes, [.init(was: 1..<3, now: 1..<3)])
        XCTAssertEqual(outcome.words[1].end, 1.5)
        XCTAssertEqual(outcome.words[2].start, 2)
    }

    func testMoreWordsShareTheTimeEqually() {
        let outcome = hear("вот нисомной тут", "вот не со мной тут")
        XCTAssertEqual(outcome.words.map(\.text), ["вот", "не", "со", "мной", "тут"])
        XCTAssertEqual(outcome.changes, [.init(was: 1..<2, now: 1..<4)])
        XCTAssertEqual(outcome.words[1].start, 1)
        XCTAssertEqual(outcome.words[2].start, 1 + 0.5 / 3, accuracy: 1e-9)
        XCTAssertEqual(outcome.words[3].end, 1.5)
        XCTAssertEqual(outcome.words[4].start, 2)
    }

    func testFewerWordsTakeTheWholeTime() {
        let outcome = hear("вот не ту да там", "вот не туда там")
        XCTAssertEqual(outcome.words.map(\.text), ["вот", "не", "туда", "там"])
        XCTAssertEqual(outcome.words[2].start, 2)
        XCTAssertEqual(outcome.words[2].end, 3.5)
        XCTAssertEqual(outcome.changes, [.init(was: 2..<4, now: 2..<3)])
    }

    func testTwoPlacesInOneWordAreOneChange() {
        let outcome = hear("вот северо-и-запатный ветер и дождь", "вот севера-и-западный ветер и дождь")
        XCTAssertEqual(outcome.text, "вот севера-и-западный ветер и дождь")
        XCTAssertEqual(outcome.changes, [.init(was: 1..<2, now: 1..<2)])
    }

    func testTheWordsAlwaysSpellTheText() {
        for (said, other) in [
            ("вот нисомной тут", "вот не со мной тут"), ("скажи по-руски, это", "скажи по русски это"),
            ("Да — дамик стоит там", "да домик стоит там"), ("вот не ту да там", "вот не туда там"),
        ] {
            let outcome = hear(said, other)
            XCTAssertNotEqual(outcome.text, said)
            XCTAssertEqual(outcome.words.map(\.text).joined(separator: " "), outcome.text)
        }
    }

    func testWordsThatAreNotTheTextChangeNothing() {
        let outcome = SecondEar.respell(
            "мой дамик",
            words: [ASRResult.Word(text: "мой", start: 0, end: 1)],
            pieces: [.init(text: "\u{2581}мой", certainty: 0.5), .init(text: "\u{2581}дамик", certainty: 0.5)],
            other: "мой домик",
            keeping: []
        )
        XCTAssertEqual(outcome.text, "мой дамик")
        XCTAssertFalse(outcome.heardOther)
    }

    // MARK: Words that never change

    private func kept(_ text: String, _ dictionary: [DictionaryReplacement]) -> Set<Int> {
        let after = TextPipeline(replacements: dictionary).run(text).provenance.afterDictionary
        return SecondEar.keeping(in: text, afterDictionary: after, taught: dictionary)
    }

    func testAKeptWordHoldsItsWholePlace() {
        XCTAssertEqual(hear("вот дамик стаял там давно", "вот домик стоял там давно", keeping: [2]).text, "вот дамик стаял там давно")
        XCTAssertEqual(hear("вот дамик стаял там давно", "вот домик стоял там давно", keeping: [3]).text, "вот домик стоял там давно")
    }

    func testATaughtWordIsKeptAsSpokenAndAsWritten() {
        let dictionary = [DictionaryReplacement(spoken: "вайваи", written: "Вайвай")]
        XCTAssertEqual(kept("это вайваи сегодня", dictionary), [1])
        XCTAssertEqual(kept("это Вайвай, сегодня", dictionary), [1])
        XCTAssertEqual(kept("это другое слово", dictionary), [])
    }

    func testATaughtWordIsKeptInItsCases() {
        let dictionary = [DictionaryReplacement(spoken: "Гришин", written: "Гришин")]
        XCTAssertEqual(kept("отдай Гришину письмо", dictionary), [1])
        XCTAssertEqual(kept("деплоем займись", [DictionaryReplacement(spoken: "деплой", written: "деплой")]), [0])
        XCTAssertEqual(kept("отдай Гришину письмо", [DictionaryReplacement(spoken: "Гришин", written: "Гришин", inflects: false, allowsPhoneticMatching: false)]), [])
    }

    func testATaughtEntryIsKeptAsAWholeOnly() {
        let dictionary = [DictionaryReplacement(spoken: "пул в мастер", written: "пул в мастер")]
        XCTAssertEqual(kept("сделай пул в мастер сегодня", dictionary), [1, 2, 3])
        XCTAssertEqual(kept("мы живем в городе", dictionary), [])
    }

    func testANameTheNameStepPutsInIsKept() {
        let dictionary = [DictionaryReplacement(spoken: "Raycast", written: "Raycast")]
        XCTAssertEqual(kept("поставь рейкост вместо поиска", dictionary), [1])
        XCTAssertEqual(hear("поставь рейкост вместо поиска", "поставь рейка вместо поиска", keeping: [1]).text, "поставь рейкост вместо поиска")
    }

    func testAnEmptyDictionaryKeepsNothing() {
        XCTAssertEqual(kept("Мы идём в магазин.", []), [])
        XCTAssertEqual(kept("", []), [])
    }

    /// Two hours of the same sentence and the same command. Every copy of a word
    /// could be compared with every other one, for each word that changes.
    func testATakeThatRepeatsItsCommandsCostsNoMoreThanALongOne() {
        let cases: [(SecondEar.Language, String, String, Int)] = [
            (.russian, "Запиши адрис. Забудь это.", "Запиши адрес. Забудь это.", 1),
            (.english, "Use this adress. Scratch that.", "Use this address. Scratch that.", 1),
            // Most of the words, in another order.
            (.english, "Call Anna now. Scratch that.", "Call me Anna. Scratch that.", 0),
        ]
        for (language, said, heard, expected) in cases {
            // The first length shows it in seconds, the second takes hours.
            for (copies, limit) in [(200, Duration.seconds(2)), (4_000, .seconds(15))] {
                let first = Array(repeating: said, count: copies).joined(separator: " ")
                let other = Array(repeating: heard, count: copies).joined(separator: " ")
                let pieces = first.split(separator: " ").map { SecondEar.Piece(text: "\u{2581}" + $0, certainty: 0.5) }
                var changes = 0
                let took = ContinuousClock().measure {
                    changes = SecondEar.respell(
                        first, words: [], pieces: pieces, other: other, language: language, keeping: []
                    ).changes.count
                }
                XCTAssertEqual(changes, copies * expected, said)
                // Several times what it takes without optimization.
                guard took < limit else { return XCTFail("\(copies) copies of \(said): \(took)") }
            }
        }
    }

    /// The count of the table, without the table.
    func testTheChangesAreCountedAsWordByWord() {
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        for round in 0..<100 {
            func text(_ length: Int) -> [[Unicode.Scalar]] {
                (0..<length).map { _ in
                    seed ^= seed << 13
                    seed ^= seed >> 7
                    seed ^= seed << 17
                    return [Unicode.Scalar(97 + UInt8((seed >> 20) % UInt64(1 + round % 5)))]
                }
            }
            let old = text(round * 7 % 200), new = text(round * 11 % 200)
            var row = Array(0...new.count)
            for (index, word) in old.enumerated() {
                var diagonal = row[0]
                row[0] = index + 1
                for (place, other) in new.enumerated() {
                    let above = row[place + 1]
                    row[place + 1] = word == other ? diagonal : min(diagonal, above, row[place]) + 1
                    diagonal = above
                }
            }
            XCTAssertEqual(SecondEar.changes(from: old, to: new), row[new.count], "\(round)")
        }
    }

    /// Every take was measured with the search that lays each copy of a word
    /// beside every other one.
    func testTheRunsAreTheOnesTheRuleWasMeasuredWith() {
        func measured(_ old: [Int], _ new: [Int]) -> [SharedRuns.Run] {
            var runs: [SharedRuns.Run] = []
            var open = [(old: old.indices, new: new.indices)]
            while let (left, right) = open.popLast() {
                var best = (old: left.lowerBound, new: right.lowerBound, count: 0)
                var ending: [Int: Int] = [:]
                for index in left {
                    var longer: [Int: Int] = [:]
                    for position in right where new[position] == old[index] {
                        let count = (ending[position - 1] ?? 0) + 1
                        longer[position] = count
                        if count > best.count { best = (index - count + 1, position - count + 1, count) }
                    }
                    ending = longer
                }
                guard best.count > 0 else { continue }
                runs.append(.init(old: best.old, new: best.new, count: best.count))
                open.append((left.lowerBound..<best.old, right.lowerBound..<best.new))
                open.append((best.old + best.count..<left.upperBound, best.new + best.count..<right.upperBound))
            }
            return runs.sorted { $0.old < $1.old }
        }
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        func below(_ limit: Int) -> Int {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return Int((seed >> 20) % UInt64(limit))
        }
        for round in 0..<1_500 {
            let different = 1 + below(7), period = 1 + below(9)
            let pattern = (0..<period).map { _ in below(different) }
            func text(_ length: Int) -> [Int] {
                (0..<length).map { at in
                    round % 3 == 0 || round % 3 == 1 && below(6) == 0 ? below(different) : pattern[at % period]
                }
            }
            let old = text(round % 47), new = text(round * 7 % 43)
            let runs = SharedRuns.find(from: old, to: new).sorted { $0.old < $1.old }
            XCTAssertEqual(runs, measured(old, new), "\(old) | \(new)")
        }
    }

    func testACommandAtTheEndIsKept() {
        XCTAssertEqual(kept("Мы идем домой. Новая строка", []), [3, 4])
    }

    /// The early look at the first two letters rules out no entry that is there.
    func testEveryEntryOfADictionaryIsFound() {
        let own = [("семёнов", "Семёнов"), (".net", ".NET"), ("x", "икс")]
            .map { DictionaryReplacement(spoken: $0.0, written: $0.1) }
        for entry in StarterDictionary.developer + own {
            for form in [entry.spoken, entry.written] {
                let count = SecondEar.plainWords(in: form).count
                for text in ["вот \(form) там", "вот (\(form.uppercased())), там"] {
                    let kept = SecondEar.keeping(in: text, afterDictionary: text, taught: [entry])
                    XCTAssertTrue(kept.isSuperset(of: 1...count))
                }
            }
        }
    }

    // MARK: Time

    /// The rule stands between a person and their words, so on thirty seconds
    /// of speech and two thousand taught words it may take a millisecond.
    func testALongTakeCostsAMillisecondAtMost() {
        let said = "мы вчера долго говорили про новый дамик у озера и решили что крыша "
            + "течёт а значит надо звать мастера который всё починит до зимы"
        let heard = said.replacingOccurrences(of: "дамик", with: "домик")
            .replacingOccurrences(of: "долго", with: "долга")
        let text = [said, said, said].joined(separator: " ")
        let other = [heard, heard, heard].joined(separator: " ")
        let words = text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3)
        }
        let pieces = words.map { SecondEar.Piece(text: "\u{2581}" + $0.text, certainty: 0.5) }
        let parts = ["ба", "во", "гу", "де", "жи", "за", "ку", "ло", "ми", "ну", "по", "ра", "се"]
        let taught = (0..<2_000).map { number in
            let word = [number % 13, number / 13 % 13, number / 169 % 13].map { parts[$0] }.joined()
            return DictionaryReplacement(spoken: word, written: word)
        }

        // This thread's own work: what else a busy Mac does isn't counted.
        func worked() -> Duration {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
        }
        var best = Duration.seconds(1)
        for _ in 0..<20 {
            let before = worked()
            let kept = SecondEar.keeping(in: text, afterDictionary: text, taught: taught)
            let outcome = SecondEar.respell(text, words: words, pieces: pieces, other: other, keeping: kept)
            best = min(best, worked() - before)
            XCTAssertEqual(outcome.changes.count, 6)
        }
        print("SecondEar, a long take: \(best)")
        #if DEBUG
        // Unoptimized code takes twenty on a fast Mac. This one only catches
        // what is slower by a whole order, such as an expression for each entry.
        XCTAssertLessThan(best, .milliseconds(200))
        #else
        XCTAssertLessThan(best, .milliseconds(1))
        #endif
    }
}
