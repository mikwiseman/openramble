import Foundation

/// A taught Latin name that the recognizer wrote in Russian letters.
///
/// A person teaches "Raycast" and says it inside a Russian sentence. The model
/// has never seen the word, so it writes what it heard: "рейкост". The next
/// name comes out as "микспоннел", "бернстайн", "греддл". `PhoneticMatching`
/// cannot help, because the entry has no Russian spelling to compare with, and
/// nobody is going to write one for every colleague and tool.
///
/// So the two are compared as sound: how a Russian speaker reads the Latin
/// letters, against the letters the model wrote, with a price for every
/// difference. A vowel nobody stresses costs almost nothing, a voiced
/// consonant for a voiceless one a little, a consonant that is not there a
/// lot. A name is written only when the whole word fits closely.
///
/// Two things keep ordinary Russian safe:
///
/// - **Only a word Russian does not have is ever touched.** `RussianWords`
///   knows the common ones, so "сегмент" stays "сегмент" for a person who
///   taught "Segment", and "Алиса" stays "Алиса" for one who taught "Alisa".
/// - **An entry with a Russian spelling of its own is compared with that.** What
///   a person or the built-in list wrote down is better than a guess, so
///   "рейкаст" is Raycast for one who taught "райкаст", but only when it is
///   closer than a guess would have to be.
///
/// A brand is no ordinary word, however often it is said: "яндекс" is Yandex
/// for a person who taught Yandex. `RussianBrands` holds those.
enum HeardNames {
    /// Below five letters too many short words sound alike.
    static let minimumLetters = 5

    /// A brand is known by its spelling, so a shorter name can be told: "озон".
    /// The same with a number after it: "теле два". Shorter still, "ВК" could be
    /// VC as well, so the list of brands has to know the name: "вк vk".
    static let minimumBrandLetters = 4

    /// The most a match may cost, in hundredths, for each letter of the name.
    static let limitPerLetter = 8

    /// The same for a name whose Russian spelling is known.
    static let limitPerSpelledLetter = 5

    /// A name may come out as two words ("код мэджик"); three are speech.
    private static let maximumWindow = 2

    /// `ownNames`: what `OwnNames` found. A taught name comes first.
    static func apply(
        _ replacements: [DictionaryReplacement],
        ownNames: [String] = [],
        to text: String,
        protecting spans: [ProtectedSpan],
        verifier: AcousticVerifier? = nil
    ) -> String {
        guard !text.isEmpty else { return text }
        let names = names(in: replacements)
        // The list of ordinary words is Russian, so another language that uses
        // these letters would look like nothing but unknown words.
        guard !names.isEmpty || !ownNames.isEmpty, !CyrillicLanguage.isNotRussian(text) else { return text }

        let characters = Array(text)
        let protected = spans.map(\.range).filter { $0.lowerBound >= 0 && $0.upperBound <= characters.count }
        let words = NameSpelling.wordRanges(in: characters)
        // The few words worth a look: Russian letters, not protected, unknown.
        func isOpen(_ word: Range<Int>) -> Bool { !protected.contains { $0.overlaps(word) } }
        let odd = words.map { isOpen($0) ? oddWord(characters[$0]) : nil }
        let hasNumbers = names.contains { $0.number != nil }
        let hasHyphens = characters.contains("-")
        guard hasNumbers || hasHyphens || odd.contains(where: { $0 != nil }) else { return text }
        let own = foundNames(ownNames, besides: replacements)

        var result = ""
        var cursor = 0
        var start = 0
        while start < words.count {
            var size = min(maximumWindow, words.count - start)
            var matched = false
            while size >= 1 {
                let first = words[start], last = words[start + size - 1]
                var whole = first.lowerBound..<last.upperBound
                var found = lookup(start, size, words: words, odd: odd, in: characters, names: names)
                    ?? lookup(start, size, words: words, odd: odd, in: characters, names: own)
                if found == nil, hasNumbers, isOpen(first), isOpen(last) {
                    found = lookupNumbered(first, last, in: characters, names: names)
                }
                if found == nil, hasHyphens, size == 1, isOpen(first),
                   let part = lookupPart(of: first, in: characters, names: names, own: own) {
                    (whole, found) = part
                }
                if found == nil, size == 1, let letters = odd[start],
                   let part = lookupAfterPreposition(in: first, letters, names: names, own: own) {
                    (whole, found) = part
                }
                if let written = found {
                    let heard = words[start..<(start + size)].map { String(characters[$0]).lowercased() }
                    if verifier?.accepts(
                        raw: String(characters[whole]),
                        candidate: written,
                        heardWords: heard,
                        approxIndex: start
                    ) ?? true {
                        result.append(contentsOf: characters[cursor..<whole.lowerBound])
                        result.append(written)
                        cursor = whole.upperBound
                        start += size
                        matched = true
                        break
                    }
                }
                size -= 1
            }
            if !matched { start += 1 }
        }
        result.append(contentsOf: characters[cursor...])
        return result
    }

    // MARK: - What to look for

    struct Name {
        let written: String
        let sound: SpokenLatin
        /// The number the name ends in: "2" of "Tele2".
        let number: String?
        /// Without a capital it is a word, so only a brand can be meant: "ivi".
        let hasCapital: Bool
        /// The most a match may cost.
        let limit: Int

        /// `spelled`: the Russian spelling, in small letters, when there is one.
        init(_ written: String, spelled: [UInt16]? = nil) {
            self.written = written
            if let spelled {
                sound = SpokenLatin(spelled: spelled)
                limit = limitPerSpelledLetter * sound.count
            } else {
                sound = SpokenLatin(written.lowercased().utf8.filter { $0 >= 0x61 && $0 <= 0x7A })
                limit = limitPerLetter * sound.count
            }
            let digits = written.reversed().prefix { $0.isASCII && $0.isNumber }
            number = digits.isEmpty ? nil : String(digits.reversed())
            hasCapital = written.contains { $0.isASCII && $0.isUppercase }
        }

        /// Whether one word without a number may be this name.
        func isPlain(orBrand isBrand: Bool) -> Bool {
            number == nil && (isBrand || hasCapital && sound.count >= minimumLetters)
        }

        func isHeard(in word: [UInt16]) -> Bool { sound.cost(heardAs: word, limit: limit) != nil }
    }

    /// The Russian words that may be a name in Russian letters, and in how many
    /// takes each stood. A brand is none of them: it is Latin however it is heard.
    struct Hearing {
        private var odd: [[UInt16]: OwnNames.Count] = [:]

        mutating func note(_ word: String, take: Int) {
            guard let letters = russianLetters(word) else { return }
            if odd[letters] != nil {
                odd[letters]?.note(take)
            } else if letters.count >= minimumLetters, !RussianWords.common.contains(letters),
                      !RussianBrands.known.contains(letters) {
                odd[letters] = OwnNames.Count(take)
            }
        }

        /// In how many takes `name` stood in Russian letters.
        func takes(with name: String) -> Int {
            let name = Name(name)
            return odd.reduce(0) { name.isHeard(in: $1.key) ? $0 + $1.value.takes : $0 }
        }
    }

    /// Words the engine may respell before we hear them ("клод" becomes "cloud").
    /// Index by name so a large dictionary needs only one pass.
    private static let readingsByName: [String: String] = {
        guard let url = Bundle.module.url(forResource: "name-spellings", withExtension: "tsv"),
              let data = try? LocalFile.read(url) else { return [:] }
        var result: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "\t")
            if pair.count == 2 { result[pair[0].lowercased()] = String(pair[1]) }
        }
        return result
    }()

    /// Keep a possible reading for the full sentence to decide (e.g. Клод Моне).
    /// Reuse the same eligibility rules for explicit spellings and history as apply.
    static func readings(for replacements: [DictionaryReplacement], ownNames: [String]) -> [String] {
        let entries = replacements.filter { readingsByName[$0.written.lowercased()] != nil }
        let remembered = ownNames.filter { readingsByName[$0.lowercased()] != nil }
        let candidates = names(in: entries, unspelledOnly: true) + foundNames(remembered, besides: replacements)
        return candidates.compactMap { name in
            guard let word = readingsByName[name.written.lowercased()], let letters = oddWord(Array(word)[...]),
                  name.isPlain(orBrand: RussianBrands.known.contains(letters)), name.isHeard(in: letters)
            else { return nil }
            return word
        }
    }

    /// The Latin names of the dictionary, by the Russian spellings it has for
    /// them, or by the way Latin letters are read where it has none.
    static func names(in replacements: [DictionaryReplacement], unspelledOnly: Bool = false) -> [Name] {
        var spellings: [String: [[UInt16]]] = [:]
        for replacement in replacements where replacement.spoken.unicodeScalars.contains(where: isCyrillic) {
            // A supplied spelling already reaches the engine with its own ending policy.
            if unspelledOnly {
                spellings[replacement.written.lowercased()] = []
                continue
            }
            let letters = russianLetters(replacement.spoken.filter { $0 != " " })
            // One that may only be matched as it stands says nothing about sounds.
            let known = replacement.allowsPhoneticMatching ? [letters].compactMap { $0 } : []
            spellings[replacement.written.lowercased(), default: []] += known
        }
        var seen: Set<String> = []
        var found: [Name] = []
        for replacement in replacements {
            let written = replacement.written
            // Letters, and a number only at the end.
            let digits = written.reversed().prefix { $0.isASCII && $0.isNumber }.count
            guard replacement.allowsPhoneticMatching,
                  written.dropLast(digits).allSatisfy({ $0.isASCII && ($0.isLetter || $0 == " " || $0 == "-") }),
                  seen.insert(written).inserted else { continue }
            if let spelled = spellings[written.lowercased()] {
                // The number in such a name is spelled in its own ways.
                guard digits == 0 else { continue }
                found += spelled.filter { $0.count >= minimumLetters }.map { Name(written, spelled: $0) }
                continue
            }
            let name = Name(written)
            guard name.sound.count >= minimumBrandLetters || RussianBrands.known.contains(name.sound.letters)
            else { continue }
            found.append(name)
        }
        return found
    }

    /// The person's own names that the dictionary says nothing about.
    private static func foundNames(_ ownNames: [String], besides replacements: [DictionaryReplacement]) -> [Name] {
        guard !ownNames.isEmpty else { return [] }
        let taught = Set(replacements.flatMap { [$0.spoken.lowercased(), $0.written.lowercased()] })
        // Whoever taught "Битрайз" wants it in Russian letters.
        let russian = replacements.compactMap { russianLetters($0.written) }
        return ownNames.filter { !taught.contains($0.lowercased()) }
            .map { Name($0) }
            .filter { name in !russian.contains { name.isHeard(in: $0) } }
    }

    private static func isCyrillic(_ scalar: Unicode.Scalar) -> Bool {
        (0x0400...0x04FF).contains(scalar.value)
    }

    /// A word in small Russian letters with "ё" as "е", or nil for any other.
    private static func russianLetters(_ word: some Collection<Character>) -> [UInt16]? {
        var letters: [UInt16] = []
        letters.reserveCapacity(word.count)
        for character in word {
            if character == "-" { continue }
            let small = character.lowercased().unicodeScalars
            guard small.count == 1, let scalar = small.first else { return nil }
            if scalar.value == 0x0451 { letters.append(0x0435); continue }
            guard (0x0430...0x044F).contains(scalar.value) else { return nil }
            letters.append(UInt16(scalar.value))
        }
        return letters
    }

    private static func lookup(
        _ start: Int,
        _ size: Int,
        words: [Range<Int>],
        odd: [[UInt16]?],
        in characters: [Character],
        names: [Name]
    ) -> String? {
        var heard: [UInt16] = []
        for position in start..<(start + size) {
            guard let letters = odd[position] else { return nil }
            if position > start {
                let gap = characters[words[position - 1].upperBound..<words[position].lowerBound]
                guard !gap.isEmpty, gap.allSatisfy({ $0 == " " }) else { return nil }
            }
            heard += letters
        }
        let isBrand = size == 1 && RussianBrands.known.contains(heard)
        if isBrand, start + 1 < words.count, isAPerson(heard, before: String(characters[words[start + 1]])) {
            return nil
        }
        guard heard.count >= minimumLetters || isBrand else { return nil }
        return nearest(to: heard, among: names) { $0.isPlain(orBrand: isBrand) }
    }

    /// "Клод Моне" is a painter, and "Жан-Клод" is no machine either, whoever
    /// taught Claude.
    private static func isAPerson(_ heard: [UInt16], before next: String) -> Bool {
        heard.starts(with: "клод".utf16) && [
            "моне", "дебюсси", "шеннон", "шеннона", "шеннону", "шенноном", "шенноне", "шаброль", "лелуш", "лоррен",
            "леви-стросс", "леви",
        ].contains(next.lowercased())
    }

    /// "Клаудия" is a woman, and "клеют" is what people do with wallpaper. Both
    /// sound like Claude in one of its cases.
    private static func isNeverClaude(_ heard: [UInt16], _ name: Name) -> Bool {
        name.sound.letters.elementsEqual("claude".utf16)
            && (heard.starts(with: "клауди".utf16) || heard.elementsEqual("клеют".utf16))
    }

    /// A name with a number: "теле2", "теле 2", "теле два". `first` and `last`
    /// are one word or two beside each other.
    private static func lookupNumbered(
        _ first: Range<Int>, _ last: Range<Int>, in characters: [Character], names: [Name]
    ) -> String? {
        var letters = characters[first]
        var number: String
        if first == last {
            let digits = letters.reversed().prefix { $0.isASCII && $0.isNumber }.count
            number = String(letters.suffix(digits))
            letters = letters.dropLast(digits)
        } else {
            let gap = characters[first.upperBound..<last.lowerBound]
            guard !gap.isEmpty, gap.allSatisfy({ $0 == " " }) else { return nil }
            number = String(characters[last]).lowercased()
        }
        if let value = numbers.firstIndex(of: number) { number = String(value) }
        guard !number.isEmpty, names.contains(where: { $0.number == number }), let heard = oddWord(letters) else { return nil }
        return nearest(to: heard, among: names) {
            $0.number == number && $0.hasCapital && $0.sound.count >= minimumBrandLetters
        }
    }

    /// Each at the place of its value.
    private static let numbers = [
        "ноль", "один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять", "одиннадцать",
        "двенадцать", "тринадцать", "четырнадцать", "пятнадцать", "шестнадцать", "семнадцать", "восемнадцать",
        "девятнадцать", "двадцать",
    ]

    /// The part of a word with a hyphen that is a name: "Телеграм-звонок".
    private static func lookupPart(
        of word: Range<Int>, in characters: [Character], names: [Name], own: [Name]
    ) -> (Range<Int>, String)? {
        for part in characters[word].split(separator: "-", omittingEmptySubsequences: false) {
            guard part.count < word.count else { return nil }
            guard let heard = oddWord(part) else { continue }
            let isBrand = RussianBrands.known.contains(heard)
            guard heard.count >= minimumLetters || isBrand else { continue }
            if heard.starts(with: "клод".utf16), String(characters[word]).lowercased().hasPrefix("жан-") { continue }
            if let written = nearest(to: heard, among: names, where: { $0.isPlain(orBrand: isBrand) })
                ?? nearest(to: heard, among: own, where: { $0.isPlain(orBrand: isBrand) }) {
                return (part.startIndex..<part.endIndex, written)
            }
        }
        return nil
    }

    /// The recognizer sometimes joins a name it doesn't know to the word before
    /// it: "прорейкаст" for "про Raycast".
    /// The others are how many Russian words begin ("приношенье").
    private static let prepositions = ["про", "для"].map { Array($0.utf16) }

    /// The name behind a preposition, with the space that is missing. It has to
    /// fit twice as closely as a word that stands alone.
    private static func lookupAfterPreposition(
        in word: Range<Int>, _ letters: [UInt16], names: [Name], own: [Name]
    ) -> (Range<Int>, String)? {
        guard letters.count == word.count,
              let preposition = prepositions.first(where: { letters.starts(with: $0) }) else { return nil }
        let heard = Array(letters.dropFirst(preposition.count))
        guard heard.count >= minimumLetters, !RussianWords.common.contains(heard),
              let written = nearest(to: heard, among: names, closely: true, where: { $0.isPlain(orBrand: false) })
                ?? nearest(to: heard, among: own, closely: true, where: { $0.isPlain(orBrand: false) })
        else { return nil }
        return ((word.lowerBound + preposition.count)..<word.upperBound, " " + written)
    }

    /// A word in Russian letters that Russian doesn't have, or a brand.
    private static func oddWord(_ word: ArraySlice<Character>) -> [UInt16]? {
        guard let letters = russianLetters(word) else { return nil }
        let isOdd = RussianBrands.known.contains(letters) || letters.count >= 3 && !RussianWords.common.contains(letters)
        return isOdd ? letters : nil
    }

    /// The name that sounds most like `heard`.
    private static func nearest(
        to heard: [UInt16], among names: [Name], closely: Bool = false, where fits: (Name) -> Bool
    ) -> String? {
        var best: (cost: Int, name: Name)?
        var tied = false
        for name in names where fits(name) && !isNeverClaude(heard, name) {
            let limit = closely ? name.limit / 2 : name.limit
            guard let cost = name.sound.cost(heardAs: heard, limit: limit) else { continue }
            // The nearer name wins, judged for each letter; two equally near
            // are a guess, and a guess is not written.
            if let current = best {
                let left = cost * current.name.sound.count
                let right = current.cost * name.sound.count
                if left < right {
                    best = (cost, name)
                    tied = false
                } else if left == right, name.written != current.name.written {
                    tied = true
                }
            } else {
                best = (cost, name)
            }
        }
        return tied ? nil : best?.name.written
    }
}

/// How far a Russian spelling is from the way a Latin name is read aloud.
struct SpokenLatin {
    private struct Reading {
        let length: Int
        let russian: [[UInt16]]
    }

    /// The letters of the name. As `RussianBrands` lists a short one: "vk".
    let letters: [UInt16]
    /// What may be read at each letter, worked out once for the whole text.
    private let options: [[Reading]]
    /// The price of each letter when it was not heard.
    private let silent: [Int]
    private let endsInA: Bool

    var count: Int { letters.count }

    /// `latin`: a name in small Latin letters.
    init(_ latin: [UInt8]) {
        letters = latin.map(UInt16.init)
        options = latin.indices.map { Self.readings(of: latin, at: $0) }
        silent = latin.indices.map { Self.silent(latin, $0) }
        endsInA = latin.last == UInt8(ascii: "a")
    }

    /// `spelled`: a name in small Russian letters, which are read as they stand.
    init(spelled: [UInt16]) {
        let word = Self.sounding(spelled)
        letters = word
        options = word.map { [Reading(length: 1, russian: [[$0]])] }
        silent = word.indices.map { Self.added(word, $0) }
        endsInA = word.last == 0x0430
    }

    /// The soft and hard signs have no sound of their own.
    private static func sounding(_ word: [UInt16]) -> [UInt16] { word.filter { $0 != 0x044C && $0 != 0x044A } }

    /// Every Russian case ending, longest first, as in `PhoneticMatching`.
    private static let endings: [[UInt16]] = [
        "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям", "ах", "ях",
        "а", "е", "и", "ы", "у", "ю", "я",
    ].map { Array($0.utf16) }

    /// The cases of a word in "-а".
    private static let endingsOfA: [[UInt16]] = ["ой", "ей", "ы", "и", "е", "у", "ю"].map { Array($0.utf16) }

    /// "йоту" and "йотой" as "йота", when so many letters are left before the "а".
    static func inFirstCase(_ word: [UInt16], shortest: Int) -> [[UInt16]] {
        endingsOfA.compactMap { ending in
            guard word.count - ending.count >= shortest, word.suffix(ending.count).elementsEqual(ending) else { return nil }
            return word.dropLast(ending.count) + [0x0430]
        }
    }

    /// The price of a case ending: "в призме" is Prisma, but the bare form is better.
    private static let endingCost = 15

    /// The cheapest reading of the name as `heard`, with or without a case
    /// ending, or nil when it costs more than `limit`.
    func cost(heardAs heard: [UInt16], limit: Int) -> Int? {
        var best = distance(to: heard, limit: limit)
        for ending in Self.endings where heard.count - ending.count >= 4 && heard.suffix(ending.count).elementsEqual(ending) {
            let left = limit - Self.endingCost
            guard left >= 0, let bare = distance(to: Array(heard.dropLast(ending.count)), limit: left) else { continue }
            best = min(best ?? .max, bare + Self.endingCost)
        }
        // A name in "-a" changes its last letter: "йота", "йоту", "йотой".
        if endsInA, limit >= Self.endingCost {
            for whole in Self.inFirstCase(heard, shortest: 3) {
                guard let bare = distance(to: whole, limit: limit - Self.endingCost) else { continue }
                best = min(best ?? .max, bare + Self.endingCost)
            }
        }
        return best
    }

    /// Spelling → how Russian speakers read it. Digraphs come before letters.
    private static let readings: [(latin: [UInt8], russian: [[UInt16]])] = [
        ("tion", "шн шен"), ("sion", "жн шн"), ("ture", "чер"), ("ough", "о"), ("augh", "о"), ("eigh", "ей"),
        ("igh", "ай"), ("sch", "ш ск"), ("tch", "ч"), ("dge", "дж"), ("chr", "хр кр"),
        ("ck", "к"), ("ch", "ч к"), ("sh", "ш"), ("ph", "ф"), ("th", "т с з"), ("wh", "в у"), ("gh", "г"),
        ("qu", "кв к"), ("kn", "н кн"), ("wr", "р"),
        ("ee", "и"), ("ea", "и е"), ("oo", "у"), ("ou", "ау у"), ("ow", "оу ау"), ("oa", "о оу"),
        ("ai", "ай ей"), ("ay", "ей ай"), ("ei", "ей ай"), ("ey", "и ей"), ("oi", "ой"), ("oy", "ой"),
        ("au", "ау о"), ("aw", "о"), ("ew", "ью ю"), ("eu", "еу ю"), ("ie", "и ие"), ("ue", "ю у"),
        ("ia", "ия иа"), ("io", "ио"), ("ya", "я"), ("yo", "йо е"), ("yu", "ю"), ("zz", "ц з"),
        ("a", "а е ей"), ("b", "б"), ("c", "к"), ("d", "д"), ("e", "е и"), ("f", "ф"), ("g", "г"), ("h", "х"),
        ("i", "и ай"), ("j", "дж"), ("k", "к"), ("l", "л"), ("m", "м"), ("n", "н"), ("o", "о"), ("p", "п"),
        ("q", "к"), ("r", "р"), ("s", "с з"), ("t", "т"), ("u", "у ю а"), ("v", "в"), ("w", "в у"),
        ("x", "кс"), ("y", "и ай"), ("z", "з"),
    ].map { (Array($0.0.utf8), $0.1.split(separator: " ").map { Array($0.utf16) }) }

    /// "c" before e, i, y; "g" before them; and a vowel before a consonant and
    /// a silent e: "Bitrise", "Framer", "Codex" differ in exactly this.
    private static let softC = ["с", "ц"].map { Array($0.utf16) }
    private static let softG = ["дж", "г"].map { Array($0.utf16) }
    private static let longVowels: [UInt8: [[UInt16]]] = [
        UInt8(ascii: "i"): ["ай"], UInt8(ascii: "o"): ["оу"], UInt8(ascii: "u"): ["ю", "а"],
    ].mapValues { $0.map { Array($0.utf16) } }

    private static func isLatinVowel(_ letter: UInt8) -> Bool { "aeiou".utf8.contains(letter) }

    private static func readings(of latin: [UInt8], at index: Int) -> [Reading] {
        readings.compactMap { entry in
            guard latin.count - index >= entry.latin.count,
                  latin[index..<(index + entry.latin.count)].elementsEqual(entry.latin) else { return nil }
            var russian = entry.russian
            if entry.latin.count == 1 {
                let letter = latin[index]
                let next = index + 1 < latin.count ? latin[index + 1] : 0
                let soft = "eiy".utf8.contains(next)
                if letter == UInt8(ascii: "c"), soft { russian = softC }
                if letter == UInt8(ascii: "g"), soft { russian = softG }
                if let long = longVowels[letter] {
                    var end = index + 1
                    while end < latin.count, !"aeiouhqwxy".utf8.contains(latin[end]) { end += 1 }
                    if end > index + 1, end < latin.count, latin[end] == UInt8(ascii: "e") { russian += long }
                }
            }
            return Reading(length: entry.latin.count, russian: russian)
        }
    }

    private func distance(to heard: [UInt16], limit: Int) -> Int? {
        let word = Self.sounding(heard)
        guard abs(count - word.count) <= max(3, count / 2) else { return nil }
        let width = word.count + 1
        let far = Int.max / 2
        var table = [Int](repeating: far, count: (count + 1) * width)
        table[0] = 0

        for row in 0...count {
            for column in 0...word.count {
                let here = table[row * width + column]
                guard here <= limit else { continue }
                if column < word.count {
                    let price = Self.added(word, column)
                    Self.relax(&table, row * width + column + 1, here + price)
                }
                guard row < count else { continue }
                Self.relax(&table, (row + 1) * width + column, here + silent[row])
                for option in options[row] {
                    for reading in option.russian where column + reading.count <= word.count {
                        var price = here
                        if row == 0, column == 0, Self.changesTheVoice(reading[0], word[0]) { price += Self.wrongStart }
                        for offset in 0..<reading.count { price += Self.difference(reading[offset], word[column + offset]) }
                        Self.relax(&table, (row + option.length) * width + column + reading.count, price)
                    }
                }
            }
        }
        let total = table[count * width + word.count]
        return total <= limit ? total : nil
    }

    private static func relax(_ table: inout [Int], _ index: Int, _ price: Int) {
        if price < table[index] { table[index] = price }
    }

    /// The price of a Russian letter nothing in the name accounts for.
    private static func added(_ word: [UInt16], _ index: Int) -> Int {
        if index > 0, word[index] == word[index - 1] { return 0 }
        return isVowel(word[index]) || word[index] == 0x0439 ? 50 : 100
    }

    /// The price of a Latin letter that was not heard.
    private static func silent(_ latin: [UInt8], _ index: Int) -> Int {
        let letter = latin[index]
        if index > 0, latin[index - 1] == letter { return 0 }
        if letter == UInt8(ascii: "e"), index == latin.count - 1 { return 0 }
        return isLatinVowel(letter) || letter == UInt8(ascii: "y") || letter == UInt8(ascii: "h") ? 50 : 100
    }

    private static func isVowel(_ letter: UInt16) -> Bool { vowels.contains(letter) }
    private static let vowels = Set("аоуэыиеюя".utf16)

    /// Letters that sound alike, with the price of writing one for the other,
    /// for every pair from "а" to "я".
    private static let prices: [Int] = {
        let first = 0x0430, count = 32
        var table = [Int](repeating: 120, count: count * count)
        func set(_ pair: [UInt16], _ price: Int) {
            let one = Int(pair[0]) - first, other = Int(pair[1]) - first
            table[one * count + other] = price
            table[other * count + one] = price
        }
        for one in vowels { for other in vowels { set([one, other], 40) } }
        for (pairs, price) in [
            ("гх хк сц зц шж йи ву чш нм", 30), ("бп вф гк дт жш зс аэ ае", 20),
            ("еи еэ еы иэ иы эы ао ую ая", 10),
        ] {
            for pair in pairs.split(separator: " ") { set(Array(pair.utf16), price) }
        }
        for letter in 0..<count { table[letter * count + letter] = 0 }
        return table
    }()

    /// A name that begins with another voice is another word: "кредл" is not
    /// Gradle. Inside a word the voice is often misheard.
    private static let wrongStart = 40
    private static let voices = ["бп", "вф", "гк", "дт", "жш", "зс"].map { Set($0.utf16) }

    private static func changesTheVoice(_ one: UInt16, _ other: UInt16) -> Bool {
        one != other && voices.contains { $0.contains(one) && $0.contains(other) }
    }

    private static func difference(_ one: UInt16, _ other: UInt16) -> Int {
        prices[(Int(one) - 0x0430) * 32 + Int(other) - 0x0430]
    }
}

/// Which Russian words are ordinary, as a set too small to hold them.
///
/// A Bloom filter over the stems of every word that open Russian speech
/// corpora use at least twice. It can call a rare word ordinary (about one in
/// a hundred), which leaves a name as it was heard; it never calls an ordinary
/// word rare. Built by `scripts/build_ru_words.py`.
struct RussianWords: Sendable {
    static let common = RussianWords.load("ru-words")
    /// The same for the most common English words, without their stems. Built
    /// by `scripts/build_en_search_words.py`.
    private static let english = RussianWords.load("en-search-words")

    /// Whether a word is an ordinary one of English or Russian, so that it
    /// most likely is what was said and not a name written the way it was
    /// heard. `word`: in small letters, without accents.
    static func isOrdinary(_ word: String) -> Bool {
        let letters = Array(word.utf16)
        if letters.count < 3 { return true }
        if letters.allSatisfy({ $0 < 0x80 }) { return english.has(letters[...]) }
        return letters.allSatisfy { (0x0430...0x044F).contains($0) } && common.contains(letters)
    }

    private let bits: [UInt8]
    private let size: UInt64
    private let probes: UInt64

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 9, bytes.prefix(4).elementsEqual("RUW1".utf8) else { return nil }
        probes = UInt64(bytes[4])
        size = (0..<4).reduce(0) { $0 | UInt64(bytes[5 + $1]) << (8 * UInt64($1)) }
        bits = Array(bytes.dropFirst(9))
        guard size > 0, UInt64(bits.count) * 8 >= size else { return nil }
    }

    /// Without its list the pass must do nothing, so every word is ordinary.
    private init() { bits = [0xFF]; size = 8; probes = 1 }

    private static func load(_ name: String) -> RussianWords {
        guard let url = Bundle.module.url(forResource: name, withExtension: "bloom"),
              let data = FileManager.default.contents(atPath: url.path), let words = RussianWords(data) else { return RussianWords() }
        return words
    }

    static let endings: [[UInt16]] = [
        "й", "ь", "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям", "ах", "ях",
        "а", "е", "и", "ы", "у", "ю", "я",
    ].map { Array($0.utf16) }

    /// `letters`: a word in small Russian letters, "ё" already "е".
    func contains(_ letters: [UInt16]) -> Bool {
        if has(letters[...]) { return true }
        return Self.endings.contains { ending in
            letters.count - ending.count >= 4 && letters.suffix(ending.count).elementsEqual(ending)
                && has(letters.dropLast(ending.count))
        }
    }

    private func has(_ stem: ArraySlice<UInt16>) -> Bool {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for letter in stem {
            // The letter's bytes in UTF-8: one for a Latin letter, two for a Russian one.
            if letter >= 0x80 { hash = (hash ^ UInt64(0xC0 | letter >> 6)) &* 0x100_0000_01B3 }
            hash = (hash ^ UInt64(letter < 0x80 ? letter : 0x80 | letter & 0x3F)) &* 0x100_0000_01B3
        }
        let first = hash & 0xFFFF_FFFF
        let step = hash >> 32 | 1
        return (0..<probes).allSatisfy { probe in
            let place = (first + probe * step) % size
            return bits[Int(place >> 3)] & (1 << UInt8(place & 7)) != 0
        }
    }
}

/// Brands that Russians write in their own letters, "яндекс" and "самсунг".
///
/// Speech holds them as often as ordinary words, so `RussianWords` knows them
/// and would keep a taught name out. The list is `Resources/ru-brands.txt`.
struct RussianBrands: Sendable {
    static let known = RussianBrands.load()

    /// A shorter stem would make "убери" a case of "убер".
    private static let shortestStem = 5

    private let forms: Set<[UInt16]>

    init(_ text: String) {
        forms = Set(text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.flatMap { line in
            line.split(separator: " ").map { Array($0.utf16) }
        })
    }

    /// Without its list no word is a brand, and the pass does what it did.
    private static func load() -> RussianBrands {
        guard let url = Bundle.module.url(forResource: "ru-brands", withExtension: "txt"),
              let data = FileManager.default.contents(atPath: url.path) else { return RussianBrands("") }
        return RussianBrands(String(decoding: data, as: UTF8.self))
    }

    /// `letters`: a word in small Russian letters, "ё" already "е".
    func contains(_ letters: [UInt16]) -> Bool {
        if forms.contains(letters) { return true }
        // "теслу" is "тесла". "убери" is not "убера", which is a case itself.
        if SpokenLatin.inFirstCase(letters, shortest: Self.shortestStem - 1)
            .contains(where: { forms.contains($0) && !forms.contains($0.dropLast()) }) { return true }
        return RussianWords.endings.contains { ending in
            letters.count - ending.count >= Self.shortestStem && letters.suffix(ending.count).elementsEqual(ending)
                && forms.contains(Array(letters.dropLast(ending.count)))
        }
    }
}
