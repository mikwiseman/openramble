import Foundation

/// Words as a lesson counts them. What is spelled two ways and spoken one way
/// is one word: capitals, marks, ё, "20" and "twenty". So a version that only
/// learned to write like its teacher does not look better than it is.
public enum LessonWords {
    private static let sounds: Set<String> = [
        "um", "uh", "uhm", "umm", "erm", "hmm", "mm", "mmm", "mhm", "ah", "eh", "huh", "uhhuh", "mmhmm", "э", "ээ", "эээ", "эм", "мм", "ммм", "хм", "а", "аа",
    ]
    private static let same: [String: [String]] = [
        "okay": ["ok"], "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"], "kinda": ["kind", "of"], "sorta": ["sort", "of"],
        "cuz": ["because"], "cause": ["because"], "alright": ["all", "right"], "yep": ["yeah"], "щас": ["сейчас"], "че": ["что"], "чо": ["что"],
        "ну": [], "нуу": [],
    ]
    private static let numbers = Set("""
    zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty \
    sixty seventy eighty ninety hundred thousand million first second third fourth fifth sixth seventh eighth ninth tenth
    """.split(separator: " ").map(String.init))
    private static let numbersRussian = [
        "нол", "нул", "перв", "втор", "трет", "четыр", "четверт", "пят", "шест", "сем", "восем", "восьм", "девят", "десят", "сорок", "девяност", "тысяч",
        "миллион", "миллиард", "двадцат", "тридцат", "две", "два", "дву", "три", "тре", "сот",
    ]
    private static let endingsRussian: Set<String> = Set("""
    ь и ью ю я е а у ы ой ый ий ого его ому ему ым им ых их ом ем ая ую ое ей ов ам ами ах х м мя надцать надцати надцатью ста сти сот десят десяти
    """.split(separator: " ").map(String.init)).union([""])

    /// The words of a text, small and without marks.
    public static func plain(_ text: String) -> [String] {
        var out: [String] = [], word = ""
        func close() {
            while word.last == "'" { word.removeLast() }
            if !word.isEmpty { out.append(word) }
            word = ""
        }
        for c in text.lowercased() {
            switch c {
            case "ё": word.append("е")
            case "'", "’", "ʼ": if !word.isEmpty { word.append("'") }
            case _ where c.isLetter || c.isNumber: word.append(c)
            default: close()
            }
        }
        close()
        return out
    }

    /// The words as they are compared. "#" stands for a number, however long.
    static func compared(_ text: String) -> [String] {
        var joined = ""        // "1,000", "9:30" and "20-го" are one number
        let all = Array(text)
        for (i, c) in all.enumerated() {
            let between = i > 0 && i + 1 < all.count && all[i - 1].isNumber && all[i + 1].isNumber
            if between, c == "," || c == "." || c == ":" { continue }
            if c == "-", i > 0, all[i - 1].isNumber, (1...2).contains(all[(i + 1)...].prefix { $0.isLetter }.count) { continue }
            joined.append(c)
        }
        var out: [String] = []
        for word in plain(joined) {
            for w in same[word] ?? [word] where !sounds.contains(w) {
                if !isNumber(w) { out.append(w) } else if out.last != "#" { out.append("#") }
            }
        }
        return out
    }

    private static func isNumber(_ word: String) -> Bool {
        if word.first?.isNumber == true { return true }        // also "2nd" and "20-й"
        if numbers.contains(word) || word == "сто" || word == "ста" { return true }
        return numbersRussian.contains { word.hasPrefix($0) && endingsRussian.contains(String(word.dropFirst($0.count))) }
    }

    /// How many words are wrong, missing or too many, beside a text that is taken for right.
    public static func wrong(_ text: String, beside right: String) -> (wrong: Int, words: Int) {
        let a = compared(text), b = compared(right)
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var last = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let up = row[j + 1]
                row[j + 1] = min(up + 1, row[j] + 1, last + (x == y ? 0 : 1))
                last = up
            }
        }
        return (row[b.count], b.count)
    }

    /// Why a text of the teacher is not believed, or `nil`. Such a piece neither teaches nor tests.
    public static func doubt(_ text: String, seconds: Double) -> String? {
        let words = plain(text)
        if words.isEmpty { return "empty" }
        if Double(words.count) > 6 * seconds { return "too fast" }
        // One to three words said four times in a row.
        for n in 1...3 where words.count >= 4 * n {
            for i in 0...(words.count - 4 * n) where (0..<3 * n).allSatisfy({ words[i + $0] == words[i + $0 + n] }) {
                return "repeats itself"
            }
        }
        return nil
    }

    /// The same, and what shows only beside the text of the model that Ramble ships.
    public static func doubt(_ text: String, beside plain: String, seconds: Double) -> String? {
        if let why = doubt(text, seconds: seconds) { return why }
        // The teacher falls apart where one sentence has two languages (61 of 100 words wrong, the model 8).
        if hasTwoScripts(text) || hasTwoScripts(plain) { return "two languages" }
        // One of the two is far off then, and nobody can say which.
        let (wrong, words) = wrong(plain, beside: text)
        return 2 * wrong > max(words, compared(plain).count) && wrong > 2 ? "too different" : nil
    }

    /// Two or more words in each of two alphabets. One foreign name is not another language.
    static func hasTwoScripts(_ text: String) -> Bool {
        let words = plain(text), latin = words.filter { $0.contains { $0.isASCII && $0.isLetter } }.count
        return latin >= 2 && words.filter { $0.contains { !$0.isASCII && $0.isLetter && $0 > "\u{36F}" } }.count >= 2
    }

    /// The teacher's text as a lesson teaches it. Many who write Russian leave the dots of ё away, the teacher too. Where Ramble wrote them, they
    /// stay, or a lesson would teach it "все" for "всё".
    public static func lesson(_ text: String, beside plain: String) -> String {
        func words(_ text: [Character]) -> [Range<Int>] {
            var out: [Range<Int>] = []
            for (i, c) in text.enumerated() where c.isLetter {
                if let last = out.last, last.upperBound == i { out[out.count - 1] = last.lowerBound..<i + 1 } else { out.append(i..<i + 1) }
            }
            return out
        }
        func small(_ word: ArraySlice<Character>) -> String { String(word).lowercased() }
        func bare(_ word: String) -> String { word.replacing("ё", with: "е") }
        var out = Array(inTheModelsLetters(text)), forms: [String: [String]] = [:], places: [String: [Range<Int>]] = [:]
        let written = Array(plain)
        for word in words(written) { forms[bare(small(written[word])), default: []].append(small(written[word])) }
        for word in words(out) { places[bare(small(out[word])), default: []].append(word) }
        for (word, forms) in forms where forms.contains(where: { $0 != word }) {
            // "Все" and "всё" in one text: only if both have the word as often, it is clear which is which.
            guard let places = places[word], places.count == forms.count || Set(forms).count == 1 else { continue }
            for (n, place) in places.enumerated() {
                for (i, c) in zip(place, places.count == forms.count ? forms[n] : forms[0]) where c == "ё" { out[i] = out[i].isUppercase ? "Ё" : "ё" }
            }
        }
        return String(out)
    }

    /// A text in the letters the model has: no quotes, brackets, long dashes
    /// or semicolons. The words stay as they are. For ё the model has a sign,
    /// from which the engine makes the letter.
    static func inTheModelsLetters(_ text: String) -> String {
        var out = ""
        for c in text {
            switch c {
            case "ς": out.append("σ")
            case "’", "‘", "ʼ": out.append("'")
            case "‐", "‑": out.append("-")
            case "…": out.append(".")
            case ";": out.append(",")
            case "«", "»", "“", "”", "„", "‟", "\"", "‹", "›", "(", ")", "[", "]", "{", "}": break
            case "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}": out.append(" ")
            default: out.append(c)
            }
        }
        let marks: Set<Character> = [".", ",", "?", "!", ":"]
        var words: [String] = []
        for piece in out.split(whereSeparator: \.isWhitespace) where !piece.allSatisfy({ $0 == "-" }) {
            // A mark that stands alone belongs to the word before it, and of several one stays.
            var kept = ""
            for c in piece.replacing("--", with: " ") {
                if marks.contains(c), let last = kept.last ?? words.last?.last, marks.contains(last), c == "." || c == "," { continue }
                kept.append(c)
            }
            if let first = kept.first, marks.contains(first) {
                let lead = kept.prefix { marks.contains($0) }
                if !words.isEmpty { words[words.count - 1] += lead }
                kept.removeFirst(lead.count)
            }
            if !kept.isEmpty { words += kept.split(separator: " ").map(String.init) }
        }
        return words.joined(separator: " ")
    }
}
