import Foundation

/// Tells Russian from the other Cyrillic languages the recognizer writes.
///
/// The stages that read Russian (numbers in digits, ё, spoken punctuation)
/// would misread Ukrainian and Bulgarian, which share most letters and many
/// words: Ukrainian "о третій" holds "трет", and Bulgarian "черен", "лед",
/// "идем" are Russian words that take ё. Those stages leave a text alone when
/// this says it is not Russian.
///
/// A text is taken for another language when it has a letter Russian does not
/// use (і, ї, є, ґ of Ukrainian, ў of Belarusian, the letters of Serbian and
/// Macedonian), a ъ before a consonant as Bulgarian writes it ("със",
/// "път", "България"; Russian writes ъ only before е, ё, ю, я and, after a
/// few prefixes, и), or one of Bulgarian's common words that Russian does not
/// have ("това", "ще", "още").
enum CyrillicLanguage {
    static func isNotRussian(_ text: String) -> Bool {
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if isOtherLetter(scalar) { return true }
            if let hard = previous, hard == "ъ" || hard == "Ъ", isRussianLetter(scalar),
               !afterHardSign.contains(scalar) {
                return true
            }
            previous = scalar
        }
        let lower = text.lowercased()
        guard lower.unicodeScalars.contains(where: isRussianLetter) else { return false }
        return lower.unicodeScalars
            .split(whereSeparator: { !isRussianLetter($0) })
            .contains { bulgarianWords.contains(String(String.UnicodeScalarView($0))) }
    }

    static func isRussianLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x0410...0x044F).contains(scalar.value) || scalar.value == 0x0401 || scalar.value == 0x0451
    }

    /// A Cyrillic letter that Russian does not use. U+0482 to U+0489 are a
    /// sign and combining marks, not letters.
    static func isOtherLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x0400...0x052F).contains(scalar.value) && !isRussianLetter(scalar)
            && !(0x0482...0x0489).contains(scalar.value)
    }

    static let afterHardSign: Set<Unicode.Scalar> = ["е", "ё", "ю", "я", "и", "Е", "Ё", "Ю", "Я", "И"]

    /// Common Bulgarian words that are not Russian words. The ones with a ъ
    /// ("със", "във", "съм", "който") are found by the rule above.
    static let bulgarianWords: Set<String> = [
        "това", "тази", "този", "тези", "ще", "още", "сме", "сте", "защото", "какво", "нещо", "нищо",
        "които", "обаче", "днес", "утре", "ние", "вие", "нея",
    ]
}
