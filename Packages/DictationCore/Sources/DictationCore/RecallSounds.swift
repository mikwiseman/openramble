import Foundation

/// How words sound, the same in Latin and in Cyrillic letters, so that a name
/// is found by its own spelling where it was written the way it was heard.
///
/// No model and no list of names. A word is read letter by letter by the rules
/// in `recall-sounds.tsv`, which every platform reads, and two rows of sounds
/// are compared like two spellings, except that a slip has its price: "t" for
/// "d" costs next to nothing, a vowel little, "k" for "m" makes another word.
enum RecallSounds {
    /// Every sound of the file. A sound is its place in here.
    static let letters = Array("aeiouwptkfsSbdgvzJCThmnlr".unicodeScalars)
    /// Two sounds that nobody takes for each other.
    static let far: UInt16 = 100
    /// So many consonants and nothing else are read by the names of the
    /// letters: "GPT", "SQL".
    private static let spelled = 5
    /// The longest word that is read, in letters.
    private static let longestWord = 48

    fileprivate struct Rule: Sendable {
        let letters: [UInt32]
        let atStart: Bool
        let atEnd: Bool
        let sounds: [UInt8]
    }

    struct Table: Sendable {
        /// What it costs to leave a sound out.
        fileprivate(set) var skip = [UInt16](repeating: 0, count: letters.count)
        /// What it costs to take a sound for another.
        fileprivate(set) var swap = (0..<letters.count).map { sound in
            (0..<letters.count).map { $0 == sound ? 0 : far }
        }
        /// By the first letter, the most letters first.
        fileprivate var rules: [UInt32: [Rule]] = [:]
        fileprivate var names: [UInt32: [UInt8]] = [:]
    }

    /// The file has four kinds of lines. `skip`: what it costs to leave these
    /// sounds out. `swap`: what it costs to take one of the two for the other.
    /// `read`: which sounds these letters make, `^` at the start of a word,
    /// `$` at its end. `name`: what a letter is called.
    static let table: Table = {
        var table = Table()
        guard let url = Bundle.module.url(forResource: "recall-sounds", withExtension: "tsv"),
              let data = try? LocalFile.read(url),
              let text = String(data: data, encoding: .utf8)
        else {
            assertionFailure("recall-sounds.tsv is missing from the DictationCore bundle")
            return table
        }
        func sounds(_ text: Substring) -> [UInt8] {
            text.unicodeScalars.compactMap { sound in letters.firstIndex(of: sound).map(UInt8.init) }
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            let (what, value) = (fields[1], fields[2])
            switch fields[0] {
            case "skip":
                for sound in sounds(what) { table.skip[Int(sound)] = UInt16(value) ?? 0 }
            case "swap":
                for pair in what.split(separator: " ").map(sounds) where pair.count == 2 {
                    table.swap[Int(pair[0])][Int(pair[1])] = UInt16(value) ?? far
                    table.swap[Int(pair[1])][Int(pair[0])] = UInt16(value) ?? far
                }
            case "name":
                for letter in what.unicodeScalars { table.names[letter.value] = sounds(value) }
            default:
                let rule = Rule(
                    letters: what.unicodeScalars.filter { $0 != "^" && $0 != "$" }.map(\.value),
                    atStart: what.hasPrefix("^"), atEnd: what.hasSuffix("$"), sounds: sounds(value)
                )
                table.rules[rule.letters[0], default: []].append(rule)
            }
        }
        for (first, rules) in table.rules {
            // As they stand in the file where they are equally long.
            table.rules[first] = rules.enumerated().sorted {
                ($1.element.letters.count, $0.offset) < ($0.element.letters.count, $1.offset)
            }.map(\.element)
        }
        return table
    }()

    /// The sounds of a folded word, the same one never twice in a row. A word
    /// with a letter that no rule reads has none.
    static func read(_ word: String) -> [UInt8] {
        let letters = word.unicodeScalars.map(\.value)
        guard letters.count <= longestWord else { return [] }
        let table = table
        // An "s" alone is the end of a word: "Reddy's".
        if letters.count <= spelled, word != "s", letters.allSatisfy({ table.names[$0] != nil }) {
            return letters.flatMap { table.names[$0] ?? [] }
        }
        var sounds: [UInt8] = []
        sounds.reserveCapacity(letters.count + 2)
        var at = 0
        while at < letters.count {
            let rule = table.rules[letters[at]]?.first { rule in
                (!rule.atStart || at == 0)
                    && (rule.atEnd ? at + rule.letters.count == letters.count : at + rule.letters.count <= letters.count)
                    && rule.letters.indices.allSatisfy { rule.letters[$0] == letters[at + $0] }
            }
            guard let rule else { return [] }
            for sound in rule.sounds where sounds.last != sound { sounds.append(sound) }
            at += rule.letters.count
        }
        return sounds
    }
}

/// One thing to listen for: a word of the query, or two neighbours as one.
struct RecallName: Sendable {
    /// The most sounds of a name.
    private static let most = 32
    /// Names that weigh less mean nothing by their sound alone.
    private static let lightest: UInt16 = 24

    /// The price of what was heard so far against every beginning of a name.
    typealias Row = [UInt16]

    /// Which words of the query.
    let terms: [Int]
    /// What it costs to leave each of its sounds out.
    private let skips: [UInt16]
    /// What it costs to hear a sound in the place of each of its own, one
    /// sound after the other.
    private let swaps: [UInt16]
    /// What it costs to hear nothing of it.
    let weight: UInt16
    /// The most that may be different.
    let limit: UInt16
    /// The same where all that was heard are ordinary words. They mostly are
    /// what was said.
    let strict: UInt16
    /// Nothing heard yet.
    let silence: Row

    /// `isThere`: the library has the words as they were typed, or nearly, so
    /// that only what sounds the same is worth showing beside them.
    init?(terms: [Int], words: [String], isThere: Bool) {
        let table = RecallSounds.table
        var sounds: [UInt8] = []
        var lightest = UInt16.max
        for word in words {
            let read = RecallSounds.read(word)
            guard !read.isEmpty else { return nil }
            sounds += read
            lightest = min(lightest, read.reduce(0) { $0 + table.skip[Int($1)] })
        }
        skips = sounds.map { table.skip[Int($0)] }
        weight = skips.reduce(0, +)
        guard sounds.count <= Self.most, weight >= Self.lightest else { return nil }
        swaps = table.swap.flatMap { prices in sounds.map { prices[Int($0)] } }
        let isDoubtful = isThere || words.allSatisfy(RussianWords.isOrdinary)
        var limit = (weight - 22) / (isDoubtful ? 5 : 2)
        // One of two words must not be missing altogether.
        if words.count > 1 { limit = min(limit, lightest / 2) }
        self.terms = terms
        self.limit = max(limit, 2)
        strict = max(limit * 3 / 5, 2)
        silence = skips.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) }
    }

    /// Hears one word more. Stops where it already costs more than `most`,
    /// because every further sound only adds to that.
    @discardableResult
    func hear(_ row: inout Row, _ word: [UInt8], most: UInt16 = .max) -> Bool {
        let count = skips.count
        // Every word of the library goes through here for every search.
        return row.withUnsafeMutableBufferPointer { row in
            swaps.withUnsafeBufferPointer { swaps in
                skips.withUnsafeBufferPointer { skips in
                    RecallSounds.table.skip.withUnsafeBufferPointer { table in
                        for sound in word {
                            let leftOut = table[Int(sound)]
                            let prices = Int(sound) * count
                            var before = row[0]
                            var last = before + leftOut
                            var least = last
                            row[0] = last
                            for at in 0..<count {
                                let price = row[at + 1]
                                last = min(before + swaps[prices + at], price + leftOut, last + skips[at])
                                row[at + 1] = last
                                before = price
                                least = min(least, last)
                            }
                            if least > most { return false }
                        }
                        return true
                    }
                }
            }
        }
    }

    /// Which of these words may be how it begins. Of a word that sentences
    /// are built with only the very same sounds are.
    fileprivate func beginnings(in words: [RecallHearing.Word], isSmall: [Bool], _ found: (Int) -> Void) {
        var row = silence
        for (at, word) in words.enumerated() where word.texts > 0 && !word.sounds.isEmpty {
            for place in row.indices { row[place] = silence[place] }
            let most = isSmall[at] ? 0 : limit
            if hear(&row, word.sounds, most: most), least(row) <= most { found(at) }
        }
    }

    /// What it costs that all of this was heard and nothing else.
    func price(_ row: Row) -> UInt16 { row[skips.count] }

    /// The least that some beginning of it costs: more words only add to it.
    func least(_ row: Row) -> UInt16 { row.dropFirst().min() ?? RecallSounds.far }
}

/// How the words of a library sound, for the names that are listened for.
struct RecallHearing {
    /// How many words of a text a name can be spread over.
    private static let longest = 3

    /// A word of a library, as it is heard.
    struct Word: Sendable {
        let text: String
        let sounds: [UInt8]
        /// How many texts hold it now. What nobody says any more need not be
        /// listened to.
        var texts: Int

        init(_ text: String, texts: Int) {
            self.text = text
            self.texts = texts
            sounds = RecallSounds.read(text)
        }
    }

    private let names: [RecallName]
    private let words: [Word]
    /// Sentences are built with these. Beside such words nearly everything
    /// sounds like something, so there only the very same sounds count.
    private let isSmall: [Bool]
    /// Which names a stretch that begins with this word may be, a bit each.
    private let begins: [UInt64]

    /// `small`: which of the words sentences are built with.
    init(names: [RecallName], words: [Word], small: some Sequence<Int>) {
        var isSmall = words.map { $0.text.utf8.count <= 4 && $0.text.unicodeScalars.count == 1 }
        for word in small { isSmall[word] = true }
        var begins = [UInt64](repeating: 0, count: words.count)
        for (at, name) in names.enumerated() {
            name.beginnings(in: words, isSmall: isSmall) { begins[$0] |= 1 << UInt64(at) }
        }
        self.names = names
        self.words = words
        self.isSmall = isSmall
        self.begins = begins
    }

    /// For every name that a word of `text`, or two or three together, sound
    /// like: which it is, how close, from 1 down, and where the words are.
    /// `text` holds the numbers of its words.
    func heard(in text: [Int32], _ found: (RecallName, Double, Range<Int>) -> Void) {
        for from in text.indices where begins[Int(text[from])] != 0 { heard(in: text, from: from, found) }
    }

    private func heard(in text: [Int32], from: Int, _ found: (RecallName, Double, Range<Int>) -> Void) {
        for (at, name) in names.enumerated() where begins[Int(text[from])] >> UInt64(at) & 1 == 1 {
            var row = name.silence
            var limit = name.limit
            var best: (price: UInt16, end: Int)?
            for end in from + 1...min(from + Self.longest, text.count) {
                let word = words[Int(text[end - 1])]
                guard !word.sounds.isEmpty else { break }
                name.hear(&row, word.sounds)
                // "Reddy's" is one word, whatever is in it.
                let isEnding = end > from + 1 && word.text == "s"
                if isSmall[Int(text[end - 1])], !isEnding { limit = 0 }
                let price = name.price(row)
                if price <= limit, price < best?.price ?? .max,
                   price <= name.strict || !text[from..<end].allSatisfy({ RussianWords.isOrdinary(words[Int($0)].text) }) {
                    best = (price, end)
                }
                if name.least(row) > limit { break }
            }
            if let best { found(name, 1 - Double(best.price) / Double(name.weight), from..<best.end) }
        }
    }
}
