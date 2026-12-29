import Foundation

// The first minutes with Ramble are played, not read: every scene asks for one
// thing, and the field answers. What comes next is decided here, out of what
// this Mac can do by now.

/// One moment of the walk around Ramble, in the order they come.
enum AroundScene: CaseIterable, Hashable, Sendable {
    case hello
    /// The microphone, asked for when it has something to do.
    case say
    /// macOS calls it Accessibility.
    case typing
    /// The first sentence, held and spoken.
    case key
    /// A sentence that is taken back halfway.
    case mind
    /// The next table talks into it, and the person chooses whose words stay.
    case onlyYou
    /// Fifteen seconds in which the voice is learned. Only who asks gets it.
    case lesson
    /// The same with the person's own voice, in a loud café.
    case cafe
    case whisper
    case lips
    /// Everything else was played, and the speech model is still on its way.
    case wait
    case done

    /// Has a reed of its own at the top. The first page and the last are the
    /// way in and the way out, and waiting is no step.
    var isStep: Bool { self != .hello && self != .wait && self != .done }
}

/// What this Mac and this person have by now.
struct AroundFacts: Equatable, Sendable {
    var hearsYou = false
    var typesForYou = false
    /// The speech model is here.
    var knowsTheWords = false
    var knowsYourVoice = false
    /// What tells voices apart is here, or can be had.
    var canLearnYourVoice = false
    /// There is a recording of a café in this language.
    var hasCafe = false
    /// The lesson has shown already what became of the voice in it.
    var heardTheCafe = false
    var canWhisper = false
    var readsLips = false
    /// Ramble follows a change of mind in the language of the app.
    var followsYou = false

    /// Nothing stands between the person and a dictation but the key.
    var isReady: Bool { hearsYou && knowsTheWords }

    /// The same once the download is over, for counting what is still to come.
    var withTheWords: AroundFacts {
        var facts = self
        facts.knowsTheWords = true
        return facts
    }
}

/// Where the person is on the walk. Nobody comes past the same scene twice, and
/// what cannot be played yet is not shown: it comes later, once it can.
struct AroundWalk: Equatable, Sendable {
    private(set) var scene = AroundScene.hello
    private(set) var seen: Set<AroundScene> = []
    private var wantsLesson = false
    /// The choice at the next table. It is a toy: what Ramble listens to is
    /// changed by the lesson and in Settings, never here.
    var isOnlyMe = false

    /// Whoever begins further on has seen what comes before.
    init(at scene: AroundScene = .hello) {
        self.scene = scene
        seen = Set(AroundScene.allCases.prefix { $0 != scene })
    }

    /// On to the next scene that can be played now.
    mutating func goOn(_ facts: AroundFacts, toTheLesson: Bool = false, past skipped: Set<AroundScene> = []) {
        seen.insert(scene)
        seen.formUnion(skipped)
        if toTheLesson { wantsLesson = true }
        // The lesson ends in the café by itself, unless somebody is through before it is mixed.
        if scene == .lesson, facts.heardTheCafe { seen.insert(.cafe) }
        scene = AroundScene.allCases.first { !seen.contains($0) && isOpen($0, facts) } ?? .done
    }

    private func isOpen(_ scene: AroundScene, _ facts: AroundFacts) -> Bool {
        switch scene {
        case .hello, .say, .done: true
        case .typing: !facts.typesForYou
        case .key: facts.isReady
        case .mind: facts.isReady && facts.followsYou
        case .onlyYou: facts.canLearnYourVoice || facts.knowsYourVoice
        case .lesson: wantsLesson && !facts.knowsYourVoice
        case .cafe: facts.isReady && facts.knowsYourVoice && facts.hasCafe
        case .whisper: facts.isReady && facts.canWhisper
        case .lips: facts.readsLips
        case .wait: !facts.knowsTheWords
        }
    }

    /// The reeds at the top: how many stand, and how many there will be.
    func steps(_ facts: AroundFacts) -> (stand: Int, of: Int) {
        let coming = AroundScene.allCases.filter {
            $0.isStep && ($0 == scene || seen.contains($0) || isOpen($0, facts.withTheWords))
        }
        let stand = coming.count { seen.contains($0) && $0 != scene }
        return (scene == .done ? coming.count : stand, coming.count)
    }
}

/// Whether somebody said hello. The microphone brings a loudness and nothing
/// more is asked of it: what was said is thrown away.
struct AroundHearing: Equatable, Sendable {
    /// Over this it is a voice near the Mac and not the room, on the scale that
    /// also moves the reeds: about -43 dBFS.
    static let voice = 0.2
    /// A short "hello". A key that clicks is over long before.
    static let enough = 0.35

    private var spoken: TimeInterval = 0
    private var last: TimeInterval?
    var isHeard: Bool { spoken >= Self.enough }

    mutating func hear(_ loudness: Double, at time: TimeInterval) {
        if let last, loudness >= Self.voice { spoken += min(0.2, max(0, time - last)) }
        last = time
    }
}

/// A line out of which the wind takes words.
struct WindLine: Hashable, Sendable {
    enum Fate: Hashable, Sendable {
        case stays
        /// Flies off.
        case goes
        /// Stands there only after the others are gone.
        case comes
    }

    struct Word: Hashable, Sendable {
        let text: String
        let fate: Fate
    }

    let words: [Word]

    /// "My words [and theirs] stay.": what stands in brackets goes.
    init(marked line: String) {
        var words: [Word] = []
        let pieces = line.split(omittingEmptySubsequences: false) { $0 == "[" || $0 == "]" }
        for (at, piece) in pieces.enumerated() {
            for word in piece.split(whereSeparator: \.isWhitespace) {
                words.append(Word(text: String(word), fate: at.isMultiple(of: 2) ? .stays : .goes))
            }
        }
        self.words = words
    }

    /// Everything that was heard, and what is left of it in the end. What stays
    /// stands there as it is written in the end, comma and capital included.
    init(heard: String, written: String) {
        let heard = heard.split(whereSeparator: \.isWhitespace).map(String.init)
        let written = written.split(whereSeparator: \.isWhitespace).map(String.init)
        let from = heard.map(Self.letters), to = written.map(Self.letters)
        // The longest run of words that both have, counted from the end.
        var longest = Array(repeating: Array(repeating: 0, count: to.count + 1), count: from.count + 1)
        for row in from.indices.reversed() {
            for column in to.indices.reversed() {
                longest[row][column] = from[row] == to[column] && !from[row].isEmpty
                    ? longest[row + 1][column + 1] + 1
                    : max(longest[row + 1][column], longest[row][column + 1])
            }
        }
        var words: [Word] = []
        var row = 0, column = 0
        while row < from.count || column < to.count {
            if row < from.count, column < to.count, from[row] == to[column], !from[row].isEmpty {
                words.append(Word(text: written[column], fate: .stays))
                row += 1
                column += 1
            } else if row < from.count, column == to.count || longest[row + 1][column] >= longest[row][column + 1] {
                words.append(Word(text: heard[row], fate: .goes))
                row += 1
            } else {
                words.append(Word(text: written[column], fate: .comes))
                column += 1
            }
        }
        self.words = words
    }

    /// The wind has nothing to do here.
    var isCalm: Bool { words.allSatisfy { $0.fate == .stays } }
    /// Something was said that is not there in the end.
    var letsGo: Bool { words.contains { $0.fate == .goes } }
    var before: String { words.filter { $0.fate != .comes }.map(\.text).joined(separator: " ") }
    var after: String { words.filter { $0.fate != .goes }.map(\.text).joined(separator: " ") }

    private static func letters(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// A sentence that changes its mind halfway. Ramble follows that in two
/// languages, so only they have one.
enum ChangedMind {
    /// In brackets what is taken back.
    static func line(in language: String) -> WindLine? {
        switch language {
        case "en": WindLine(marked: "The release is on [Monday, I mean] Tuesday.")
        case "ru": WindLine(marked: "Презентация [в четверг, то есть] в пятницу.")
        default: nil
        }
    }
}
