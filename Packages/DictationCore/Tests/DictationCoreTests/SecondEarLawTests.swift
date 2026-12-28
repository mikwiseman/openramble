import XCTest
@testable import DictationCore

/// Independent law tests for second-ear joining, `SecondEarSource.mayReplace`,
/// and thinking-pause acronym casing.
///
/// The law: every word of the result stands, letter for letter, in one of the
/// two readings — allowing sentence-start case on a word whose other letters
/// are small, and our hyphen between words that the second text has side by
/// side. Number words may never join into a number that neither text has.
final class SecondEarLawTests: XCTestCase {
    private static func opinion(_ text: String) -> Float {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return -Float((hash >> 8) % 1000) / 1000.0
    }

    private func join(
        _ a: String,
        _ b: String,
        language: SecondEar.Language,
        certainties: [Double] = [],
        inPieces: Bool = false,
        withEar: Bool = false
    ) -> String {
        let runs = a.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map { String($0) }
        let words = runs.enumerated().map {
            ASRResult.Word(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3)
        }
        let pieces = runs.enumerated().map {
            SecondEar.Piece(text: "\u{2581}" + $1, certainty: $0 < certainties.count ? certainties[$0] : 0.5)
        }
        let listener = withEar
            ? SecondEar.Listener(length: Int64(words.count) * 400 + 2_000) { text, _, _ in Self.opinion(text) }
            : nil
        return SecondEar.respell(
            a, words: words, pieces: pieces, other: b, language: language,
            keeping: [], inPieces: inPieces, listener: listener
        ).text
    }

    func testApostrophesHyphensCapitalsAndMarksNeverInventAWord() {
        let cases: [(SecondEar.Language, String, String, Bool, String)] = [
            (.english, "I don't think so at all", "I do think so at all", true, "I don't think so at all"),
            (.english, "I'm going to the harbor now", "I am going to the harbor now", false, "I'm going to the harbor now"),
            (.english, "what\u{2019}s coming to the harbor now", "what is coming to the harbor now", false, "what\u{2019}s coming to the harbor now"),
            (.english, "Ifon is on the table now", "iPhone is on the table now", false, "iPhone is on the table now"),
            (.russian, "скажи по-руски, это", "скажи по русски это", false, "скажи по-русски, это"),
            (.english, "a saber-toothed tiger ran to the harber", "a saber tooth tiger ran to the harbor", false, "a saber-tooth tiger ran to the harbor"),
            (.english, "it was an all-right performance today", "it was an alright performance today", true, "it was an all-right performance today"),
            (.russian, "мы всё-таки идем домой утром", "мы все токи идем домой утром", false, "мы всё-таки идем домой утром"),
            (.russian, "скажи по-руски, это", "скажи по, русски это", false, "скажи по-руски, это"),
            (.russian, "вот чёрный дом у реки", "вот че\u{0308}рныи\u{0306} дом у реки", false, "вот чёрный дом у реки"),
            (.english, "we met at the cafe\u{0301} near home", "we met at the café near home", false, "we met at the cafe\u{0301} near home"),
        ]
        for (lang, a, b, inPieces, expected) in cases {
            let got = join(a, b, language: lang, inPieces: inPieces)
            XCTAssertEqual(got, expected, "\(a) | \(b)")
            XCTAssertTrue(SecondEar.keepsOnlyKnownWords(got, from: a, and: b), "law broke: \(got)")
        }
    }

    func testNumberWordsNeverInventANumberAndOtherFixesSurvive() {
        let pipe = TextPipeline()

        let a0 = "мы идем в магозин за пятьсот двадцать пять рублей"
        let b0 = "мы идем в магазин за шестьсот двадцать семь рублей"
        let got0 = join(a0, b0, language: .russian, certainties: [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5])
        XCTAssertEqual(got0, "мы идем в магазин за пятьсот двадцать пять рублей")
        XCTAssertEqual(pipe.run(got0).output.text, "Мы идём в магазин за 525 рублей")

        let a = "мы идем в магозин за двести двадцать пять рублей"
        let b = "мы идем в магазин за сто двадцать семь рублей"
        let got = join(a, b, language: .russian, certainties: [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5], withEar: true)
        XCTAssertEqual(got, "мы идем в магазин за двести двадцать пять рублей")
        XCTAssertEqual(pipe.run(got).output.text, "Мы идём в магазин за 225 рублей")

        let a2 = "мы идем в магозин за двадцать пять рублей"
        let b2 = "мы идем в магазин за тридцать пять рублей"
        let got2 = join(a2, b2, language: .russian)
        XCTAssertEqual(got2, "мы идем в магазин за тридцать пять рублей")
        XCTAssertEqual(pipe.run(got2).output.text, "Мы идём в магазин за 35 рублей")

        let ea = "we need three hundred and ten chairs at the harber"
        let eb = "we need two hundred and twenty chairs at the harbor"
        let egot = join(ea, eb, language: .english, certainties: [0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5, 0.5, 0.5, 0.5])
        XCTAssertEqual(egot, "we need three hundred and ten chairs at the harbor")
        XCTAssertEqual(pipe.run(egot).output.text, "We need 310 chairs at the harbor")

        let sa = "we ordered two hundred and five twenty-one items at the harber"
        let sb = "we ordered three hundred and nine twenty-one items at the harbor"
        let sgot = join(sa, sb, language: .english, certainties: [0.5, 0.5, 0.5, 0.5, 0.5, 0.99, 0.5, 0.5, 0.5, 0.5, 0.5])
        XCTAssertEqual(sgot, "we ordered two hundred and five twenty-one items at the harbor")
    }

    func testMayReplaceRejectsWordInventedAfterTextPipeline() {
        let pipe = TextPipeline()
        // In b alone "эм" is removed by cleanup; in the joined text "эм." survives at sentence end.
        let a = "Мы пиши думаем ем. Дом стоит там"
        let b = "Мы пиши эм дом стоит там"
        let j = "Мы пиши думаем эм. Дом стоит там"
        let first = pipe.run(a)
        let second = pipe.run(b)
        let joined = pipe.run(j)
        XCTAssertFalse(SecondEarSource.mayReplace(first, of: a, by: joined, from: second))

        // A valid correction with our hyphen ("по-русски") still passes mayReplace.
        let ha = "скажи по-руски, это"
        let hb = "скажи по русски это"
        let hj = "скажи по-русски, это"
        XCTAssertTrue(SecondEarSource.mayReplace(pipe.run(ha), of: ha, by: pipe.run(hj), from: pipe.run(hb)))
    }

    func testThinkingPausesNeverLowercasesFirstLetterOfAcronym() {
        let words = [
            ASRResult.Word(text: "Мы", start: 0.1, end: 0.4),
            ASRResult.Word(text: "поехали.", start: 0.5, end: 0.8),
            ASRResult.Word(text: "МГУ", start: 3.1, end: 3.4),
            ASRResult.Word(text: "открыт.", start: 3.6, end: 3.9),
        ]
        let applied = ThinkingPauses.applying([2: .init(mark: "", goesOn: true)], to: words)
        XCTAssertEqual(applied.map(\.text).joined(separator: " "), "Мы поехали МГУ открыт.")
    }

    func testLawHoldsOverAThousandGeneratedPairs() {
        let en: [[String]] = [
            ["don't", "do not", "do", "don\u{2019}t", "dont"],
            ["I'm", "I am", "I\u{2019}m", "Im"],
            ["what's", "what is", "what\u{2019}s"],
            ["all-right", "alright", "all right"],
            ["well-known", "well known", "well none", "well\u{2011}known"],
            ["state-of-the-art", "state of the art", "state of the heart"],
            ["iPhone", "Iphone", "IPhone", "Ifon"],
            ["twenty five", "twenty nine", "thirty nine", "twenty-one"],
            ["three hundred and ten", "two hundred and twenty", "310"],
            ["U.S.", "US", "U. S."],
            ["harber", "harbor", "table", "morning", "meeting"],
        ]
        let ru: [[String]] = [
            ["по-русски", "по русски", "по-руски", "по руски"],
            ["всё-таки", "все-таки", "все таки", "все токи"],
            ["кое-что", "кое что", "кое-кто", "кое кто"],
            ["чёрный", "черный", "че\u{0308}рныи\u{0306}"],
            ["двести двадцать пять", "сто двадцать семь", "двести двадцать семь"],
            ["тысяча пятьсот", "полторы тысячи", "1500"],
            ["магозин", "магазин", "утром", "город", "ответ"],
            ["ем", "эм", "во-вот", "вот"],
        ]
        let pipe = TextPipeline()
        var seed: UInt64 = 0x2026_1225
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 33)
        }
        for c in 0..<1_000 {
            let isRu = c % 2 == 0
            let bank = isRu ? ru : en
            let len = 4 + next() % 6
            let chosen = (0..<len).map { _ in bank[next() % bank.count] }
            let a = chosen.map { $0[next() % $0.count] }.joined(separator: " ")
            let b = chosen.map { $0[next() % $0.count] }.joined(separator: " ")
            let lang: SecondEar.Language = isRu ? .russian : .english
            let runs = a.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map { String($0) }
            let cert = runs.map { _ in next() % 3 == 0 ? 0.99 : 0.5 }
            let inPieces = next() % 2 == 0
            let withEar = next() % 2 == 0
            let first = pipe.run(a)
            let second = pipe.run(b)
            let kept = SecondEar.keeping(in: a, afterDictionary: first.provenance.afterDictionary, taught: [])
            let words = runs.enumerated().map {
                ASRResult.Word(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3)
            }
            let pieces = zip(runs, cert).map { SecondEar.Piece(text: "\u{2581}" + $0, certainty: $1) }
            let listener = withEar
                ? SecondEar.Listener(length: Int64(words.count) * 400 + 2_000) { text, _, _ in Self.opinion(text) }
                : nil
            let joined = SecondEar.respell(
                a, words: words, pieces: pieces, other: b, language: lang,
                keeping: kept, inPieces: inPieces, listener: listener
            )
            XCTAssertTrue(
                SecondEar.keepsOnlyKnownWords(joined.text, from: a, and: b),
                "case \(c) join broke: a=\(a) | b=\(b) | j=\(joined.text)"
            )
            let endRaw = pipe.run(joined.text)
            let finalText = SecondEarSource.mayReplace(first, of: a, by: endRaw, from: second)
                ? endRaw.output.text : first.output.text
            XCTAssertTrue(
                SecondEar.keepsOnlyKnownWords(finalText, from: first.output.text, and: second.output.text),
                "case \(c) end broke: a=\(a) | b=\(b) | end=\(finalText)"
            )
        }
    }
}
