import Foundation

/// One way of the two switches that a person can also say: "Ramble, only me."
///
/// The whole take has to be that sentence, and it has to begin with Ramble's name. So
/// "Only me." stays something that somebody dictates, and so does "Ramble, everyone loves
/// it." The name is written in many ways, because the recognizer never learned it.
public enum SpokenSwitch: Sendable, Hashable, CaseIterable {
    /// Only the person's own words are written, or everybody's.
    case onlyMe, everyone
    /// The camera reads the lips, or it doesn't.
    case readLips, lipsOff

    public var isOn: Bool { self == .onlyMe || self == .readLips }

    /// The other way of the same switch.
    public var opposite: SpokenSwitch {
        switch self {
        case .onlyMe: .everyone
        case .everyone: .onlyMe
        case .readLips: .lipsOff
        case .lipsOff: .readLips
        }
    }

    /// Longer than any of the sentences, with a greeting and a "please".
    static let longest = 80

    /// What `text`, the words of a whole take, asks Ramble for, or nil where it is dictation.
    /// - Parameter sayings: What the app itself proposes to say, in the person's language.
    public static func asked(in text: String, sayings: [SpokenSwitch: [String]] = [:]) -> SpokenSwitch? {
        // Every take comes by here, and hardly one is this short.
        guard text.utf16.count <= longest, var words = words(of: text)?[...] else { return nil }
        while let first = words.first, openings.contains(first) { words.removeFirst() }
        // "Ram bull" is one name in two words.
        for length in [1, 2] where words.count > length && isName(words.prefix(length).joined()) {
            var request = words.dropFirst(length)
            if let first = request.first, courtesies.contains(first) { request.removeFirst() }
            if let last = request.last, courtesies.contains(last) { request.removeLast() }
            let phrase = request.joined(separator: " ")
            guard !phrase.isEmpty else { continue }
            if let known = known[phrase] { return known }
            for one in allCases where sayings[one]?.contains(where: { Self.words(of: $0)?.joined(separator: " ") == phrase }) == true {
                return one
            }
        }
        return nil
    }

    // MARK: Words

    /// Without case, accents, hyphens and marks. Nil where something is quoted: that is
    /// written about Ramble, not said to it.
    private static func words(of text: String) -> [String]? {
        var plain = ""
        let characters = Array(text.lowercased())
        for (index, character) in characters.enumerated() {
            if character.isLetter || character.isNumber {
                plain.append(character)
            } else if "'’ʼ".contains(character), index > 0, characters[index - 1].isLetter,
                      characters.dropFirst(index + 1).first?.isLetter == true {
                // "Don't" is one word.
            } else if character == "`" || character.unicodeScalars.contains(where: \.properties.isQuotationMark) {
                return nil
            } else {
                plain.append(" ")
            }
        }
        return plain.split(separator: " ").map {
            // "Рэмбл, всё" says that somebody is done, and "все" is everybody.
            $0 == "всё" ? "всё" : $0.folding(options: .diacriticInsensitive, locale: nil)
        }
    }

    /// Before the name: a greeting, or a sound while thinking.
    private static let openings: Set<String> = folded([
        "hey", "hi", "hello", "ok", "okay", "um", "uh", "эй", "привет", "ок", "окей", "ну", "э", "эм",
    ])

    private static let courtesies: Set<String> = folded(["please", "пожалуйста"])

    /// How the recognizer spells "Ramble", each good for one wrong letter as well.
    private static let names = ["ramble", "рэмбл", "рембл", "рамбл"].map(Array.init)
    /// Further away, and still nothing else that could stand before a command.
    private static let otherNames: Set<String> = folded([
        "rambo", "rambel", "rambol", "rambal", "rambull", "rambell", "ramball", "рэмбо", "рэмбел", "рембел", "рамбел",
        "рамбъл", "ремблъ", "ραμπλ", "ραμπελ", "ρεμπλ", "ραμπολ", "רמבל", "ראמבל", "רמבול",
    ])

    private static func isName(_ word: String) -> Bool {
        if otherNames.contains(word) { return true }
        let letters = Array(word)
        return names.contains { abs($0.count - letters.count) <= 1 && LeadingEar.distance($0, letters) <= 1 }
    }

    // MARK: Sentences

    private static let known: [String: SpokenSwitch] = {
        var all: [String: SpokenSwitch] = [:]
        func add(_ phrases: [String], _ meaning: SpokenSwitch) {
            for phrase in phrases {
                if let words = words(of: phrase) { all[words.joined(separator: " ")] = meaning }
            }
        }
        func addSwitch(_ names: [String], on: SpokenSwitch) {
            for name in names {
                add(["\(name) on", "turn on \(name)", "turn \(name) on", "switch on \(name)", "switch \(name) on"], on)
                add(["\(name) off", "turn off \(name)", "turn \(name) off", "switch off \(name)", "switch \(name) off"], on.opposite)
            }
        }
        func addRussianSwitch(_ names: [String], on: SpokenSwitch) {
            for name in names {
                add(["включи \(name)", "\(name) включи"], on)
                add(["выключи \(name)", "\(name) выключи"], on.opposite)
            }
        }
        let me = ["only me", "just me", "only my voice", "just my voice"]
        add(me + me.map { "switch to \($0)" }, .onlyMe)
        add(["listen only to me", "only listen to me", "listen to me only", "listen to only me", "write only me", "онли ми"], .onlyMe)
        addSwitch(me, on: .onlyMe)
        let everyone = ["everyone", "everybody", "everyone here", "everybody here"]
        add(everyone + everyone.map { "listen to \($0)" } + everyone.map { "switch to \($0)" }, .everyone)
        add(["not only me", "not just me", "эвриван", "эврибади"], .everyone)

        let lips = ["read my lips", "read lips"]
        add(lips + ["start reading my lips", "start reading lips", "рид май липс"], .readLips)
        addSwitch(lips + ["lips", "my lips", "lip reading", "the camera", "camera"], on: .readLips)
        add([
            "stop reading my lips", "stop reading lips", "don't read my lips", "don't read lips", "do not read my lips",
            "stop lip reading", "no lips", "липс офф", "липс оф",
        ], .lipsOff)

        let meInRussian = ["только я", "только меня", "только мой голос"]
        add(meInRussian + ["слушай только меня", "пиши только меня", "слушай только мой голос"], .onlyMe)
        addRussianSwitch(meInRussian, on: .onlyMe)
        add([
            "все", "всех", "все рядом", "всех рядом", "слушай всех", "слушай всех рядом", "пиши всех", "не только я",
            "не только меня",
        ], .everyone)
        // The app proposes these two with the other spelling of the same word.
        add(["слухай всіх", "klausies visos"], .everyone)

        let lipsInRussian = ["читай по губам", "читай по моим губам", "читай губы", "читай мои губы"]
        add(lipsInRussian + ["чтение по губам"], .readLips)
        add(lipsInRussian.map { "не \($0)" } + [
            "без губ", "хватит читать по губам", "перестань читать по губам", "не читай с губ",
        ], .lipsOff)
        addRussianSwitch(["губы", "чтение по губам", "камеру"], on: .readLips)
        return all
    }()

    private static func folded(_ words: [String]) -> Set<String> {
        Set(words.compactMap { Self.words(of: $0)?.first })
    }
}
