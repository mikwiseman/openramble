import CoreGraphics
import DictationCore
import Foundation
import LocalASR

// What Home says, what it asks for and where its parts stand. No view and no
// state of the app, so a test can ask for every case.

// MARK: - The sentence

/// A translated sentence taken apart into words, with a place for each of its
/// controls. Every language puts the controls where it needs them.
struct Sentence: Equatable {
    enum Part: Equatable {
        case text(String)
        /// The control with this number, from 0.
        case slot(Int)
    }

    /// What stands between two spaces: "[only you]." is one word, so a full
    /// stop never begins a line.
    typealias Word = [Part]

    let words: [Word]

    /// `format` is a translation with `%@`, or with `%1$@` and `%2$@` where a
    /// language turns the order round.
    init(_ format: String) {
        var words: [Word] = []
        var word: Word = []
        var text = ""
        var next = 0

        func endText() {
            if !text.isEmpty { word.append(.text(text)) }
            text = ""
        }
        func endWord() {
            endText()
            if !word.isEmpty { words.append(word) }
            word = []
        }

        // A mark that only says which way the line runs. The layout knows it.
        let letters = Array(format.filter { !Self.directionMarks.contains($0) })
        var index = 0
        while index < letters.count {
            if let (slot, length) = Self.slot(in: letters[index...]) {
                endText()
                word.append(.slot(slot ?? next))
                next += 1
                index += length
                continue
            }
            if letters[index].isWhitespace, !Self.holdsTogether.contains(letters[index]) {
                endWord()
            } else {
                text.append(letters[index])
            }
            index += 1
        }
        endWord()
        self.words = words
    }

    /// The control stands first, so its name begins with a capital letter.
    func isFirst(_ slot: Int) -> Bool { words.first?.first == .slot(slot) }

    /// The whole of it, for a screen reader.
    func spoken(_ values: [String]) -> String {
        words.map { word in
            word.map { part in
                switch part {
                case let .text(text): text
                case let .slot(slot): values.indices.contains(slot) ? values[slot] : ""
                }
            }.joined()
        }.joined(separator: " ")
    }

    private static let directionMarks: Set<Character> = ["\u{200E}", "\u{200F}"]
    /// The spaces that no line may break at, as before a French "!".
    private static let holdsTogether: Set<Character> = ["\u{00A0}", "\u{202F}"]

    /// `%@` or `%2$@` at the start of `letters`: its number, if it has one, and
    /// how many letters it takes.
    private static func slot(in letters: ArraySlice<Character>) -> (slot: Int?, length: Int)? {
        guard letters.first == "%" else { return nil }
        let rest = letters.dropFirst()
        if rest.first == "@" { return (nil, 2) }
        let digits = rest.prefix { ("0"..."9").contains($0) }
        guard let number = Int(String(digits)), number > 0,
              rest.dropFirst(digits.count).prefix(2).elementsEqual(["$", "@"])
        else { return nil }
        return (number - 1, digits.count + 3)
    }
}

/// How words of these widths fall into lines.
enum SentenceLines {
    /// How large the words are that would be as long as `line` in `size`. Up to 15% smaller they keep
    /// to one line. What is longer than that breaks and stays as large as it was.
    static func size(_ size: CGFloat, ofOneLine line: CGFloat?, in room: CGFloat?) -> CGFloat {
        guard let line, let room, line > room else { return size }
        let smaller = (size * room / line * 2).rounded(.down) / 2
        return smaller >= size * 0.85 ? smaller : size
    }

    /// The numbers of the words in each line. A word wider than the line has
    /// one of its own.
    static func rows(of widths: [CGFloat], gap: CGFloat, in width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        var used: CGFloat = 0
        for (index, word) in widths.enumerated() {
            if !rows.isEmpty, used + gap + word <= width + 0.5 {
                rows[rows.count - 1].append(index)
                used += gap + word
            } else {
                rows.append([index])
                used = word
            }
        }
        return rows
    }
}

/// What stands on the controls of the sentence.
enum HomeWords {
    /// "right ⌘". A key that begins the sentence keeps its capital, and so does
    /// a name that is printed on the key: "Fn".
    static func key(_ name: String, isFirst: Bool, language: AppLanguage = L10n.shared.language) -> String {
        guard !isFirst else { return name }
        guard language == .english else { return WaitingWords.midSentence(name) }
        guard let first = name.first, !name.hasPrefix("Fn") else { return name }
        return first.lowercased() + name.dropFirst()
    }

    /// Under the sentence during a dictation: how it ends, and once the
    /// microphone is closed, that its words are on their way.
    ///
    /// Escape ends it and nothing is written. Words that were there already are
    /// offered once more, so it does not say that they are gone.
    static func whileTaking(_ state: DictationState, isHandsFree: Bool, key: String) -> String? {
        switch state {
        case .idle: nil
        case .preparing, .listening:
            isHandsFree
                ? L10n.mac("Press %@ when you are done. Escape cancels it.", key)
                : L10n.mac("Let go when you are done. Escape cancels it.")
        case .transcribing, .inserting: L10n.tr("Writing it down")
        }
    }

    /// "12,480 words · 3 h 44 min saved", in one line on Home.
    static func numbers(words: Int, minutesSaved: Double) -> String {
        let said = L10n.tr("%lld words", words).withSpacesInSight
        guard minutesSaved >= 1 else { return said }
        return said + " · " + L10n.mac("%@ saved", RecordingTime.brief(minutesSaved * 60))
    }

    /// "3 h 44 min saved, compared with typing · 12 days in a row". What is still nothing
    /// is not said.
    static func facts(minutesSaved: Double, daysInARow: Int, locale: Locale = L10n.shared.language.locale) -> String {
        var facts: [String] = []
        if minutesSaved >= 1 {
            facts.append(L10n.mac("%@ saved, compared with typing", RecordingTime.brief(minutesSaved * 60)))
        }
        if daysInARow > 1 {
            // The system writes the days, so every language has its own plural.
            let days = Duration.seconds(daysInARow * 86_400)
                .formatted(Duration.UnitsFormatStyle(allowedUnits: [.days], width: .wide).locale(locale))
            facts.append(L10n.mac("%@ in a row", days))
        }
        return facts.joined(separator: " · ")
    }
}

// MARK: - The key

/// What the mouse does with the key in the sentence. Held, it is the real key.
/// A short click opens the keys to choose from.
struct CapPress: Equatable {
    enum Act: Equatable {
        case start
        case stop
        case choose
    }

    private enum Stage {
        case up
        /// Down, and not yet long enough to be a hold.
        case waiting
        case talking
        /// Down, and there is nothing more for it to do.
        case spent
    }

    /// From here on a press is a hold.
    static let hold = Duration.milliseconds(220)

    private var stage = Stage.up

    var isDown: Bool { stage != .up }

    /// `isTaking`: a dictation runs already. One that runs by itself ends with
    /// a press, as it does with the real key.
    mutating func down(isTaking: Bool, isHandsFree: Bool) -> Act? {
        stage = isTaking ? .spent : .waiting
        return isTaking && isHandsFree ? .stop : nil
    }

    mutating func heldLongEnough() -> Act? {
        guard stage == .waiting else { return nil }
        stage = .talking
        return .start
    }

    mutating func up() -> Act? {
        defer { stage = .up }
        switch stage {
        case .waiting: return .choose
        case .talking: return .stop
        case .up, .spent: return nil
        }
    }

    /// The key left the screen under the finger: the microphone does not stay
    /// open behind it.
    mutating func gone() -> Act? {
        defer { stage = .up }
        return stage == .talking ? .stop : nil
    }
}

// MARK: - The words as they come

/// The end of what is being said: the newest words in ink, those before them
/// quiet.
struct LiveTail: Equatable {
    private(set) var quiet = ""
    private(set) var fresh = ""

    var isEmpty: Bool { fresh.isEmpty }

    init() {}

    init(_ text: String) {
        let cut = RunningWords.cut(String(Self.recent(text)), last: RunningWords.freshWords)
        quiet = cut.quiet
        fresh = cut.fresh
    }

    /// Only the last lines have room. A long take loses its start a page at a
    /// time, so the lines in sight do not break anew with every word.
    static func recent(_ text: String, page: Int = 600) -> Substring {
        let over = text.count - 2 * page
        guard over > 0 else { return text[...] }
        let start = text.index(text.startIndex, offsetBy: (over + page - 1) / page * page)
        guard let space = text[start...].firstIndex(where: \.isWhitespace) else { return text[start...] }
        return text[text.index(after: space)...]
    }
}

// MARK: - Where the parts stand

/// Home is one group, as wide as the column of every other page.
enum HomeLayout {
    static let width: CGFloat = 748
    /// Between the sentence, the cards and what waits for the person.
    static let betweenParts: CGFloat = 32
    static let overNumbers: CGFloat = 28

    /// Free at the foot of the page. Without the list Record lies there, and `lift` is what it takes.
    static func under(lift: CGFloat) -> CGFloat { 24 + lift }

    /// What the page can hold over that. A little less than there is: a scroll bar that takes room
    /// makes the words taller, and rounding alone may not bring one.
    static func room(in page: CGFloat, top: CGFloat, lift: CGFloat) -> CGFloat {
        max(0, page - top - under(lift: lift) - 2)
    }

    /// Where a group as tall as this begins. Its middle stands a little above the middle of the
    /// page, where the eye looks for it. One that has no room for that begins at the top.
    ///
    /// `passing` is the part of it that comes and goes, such as a line about the microphone. It
    /// pushes what is under it down, and the sentence over it stays where it is.
    static func start(
        of group: CGFloat, passing: CGFloat = 0, in page: CGFloat, top: CGFloat, under: CGFloat
    ) -> CGFloat {
        max(top, min(page * 0.46 - (group - passing) / 2, page - under - group))
    }
}

/// What of Home has room. The pictures give way first, then the numbers, and the words never.
struct HomeFit: Equatable {
    /// How tall the pictures are, or `nil` where they would show nothing.
    let picture: CGFloat?
    let showsNumbers: Bool

    /// `above` is how tall the page is over the cards, and `cards` how tall those are without their
    /// pictures, once both are known.
    init(room: CGFloat, above: CGFloat?, cards: CGFloat?, hasNumbers: Bool) {
        guard let above, let cards else {
            picture = HomeFaces.tallest
            showsNumbers = hasNumbers
            return
        }
        let left = room - above - cards
        let numbers = HomeLayout.overNumbers + WindowSize.pill
        showsNumbers = hasNumbers && left >= numbers
        let forPicture = (left - (showsNumbers ? numbers : 0) - HomeFaces.underPicture).rounded(.down)
        picture = forPicture < HomeFaces.lowest ? nil : min(HomeFaces.tallest, forPicture)
    }
}

/// The way from a day in the numbers to what was said on it.
enum HomeDay {
    struct Said {
        let id: UUID
        let date: Date
    }

    /// The first of that day in the list, where the newest stands on top.
    static func first(on day: Date, of said: [Said], calendar: Calendar = .current) -> UUID? {
        guard let hours = calendar.dateInterval(of: .day, for: day) else { return nil }
        return said
            .filter { $0.date >= hours.start && $0.date < hours.end }
            .max { $0.date < $1.date }?
            .id
    }
}

// MARK: - What needs the person

/// The one thing on Home that waits for the person. There is only ever one: the
/// first of these that is true.
enum HomeNeed: Equatable {
    /// `isRefused`: the person said no once, and only System Settings can
    /// change it.
    case microphone(isRefused: Bool)
    case typing
    case speechModel
    /// The model is here and gets ready for this Mac.
    case preparing
    /// Only the person's own words are written, and what tells voices apart is
    /// gone: every dictation is held back.
    case voiceModel
    case waitingWords
    case interrupted(UUID)
    case keptAudio(Int)
    /// Interrupted dictations are not kept any more, because that failed.
    case keepingIsOff
    case betterModel(BetterModel)

    enum BetterModel: Equatable {
        case offered
        case onItsWay
        case failed

        init?(_ state: ModelState?, isOffered: Bool) {
            switch state {
            case .notInstalled where isOffered: self = .offered
            case .downloading, .verifying: self = .onItsWay
            case .failed, .repairRequired: self = .failed
            case .notInstalled, .ready, .deleting, nil: return nil
            }
        }
    }

    /// Everything the choice depends on. As it stands here, nothing is needed.
    struct Facts: Equatable {
        var hearsMicrophone = true
        var isMicrophoneRefused = false
        var mayType = true
        var hasSpeechModel = true
        var isPreparing = false
        var holdsDictationsBack = false
        var hasWaitingWords = false
        var interrupted: UUID?
        var keptAudio = 0
        /// The date of the newest of them.
        var keptAudioNewest: Date?
        /// The date of the newest one that the person put away with "Not now".
        var keptAudioPutAway: Date?
        var isKeepingOff = false
        var betterModel: BetterModel?
    }

    static func first(_ facts: Facts) -> HomeNeed? {
        if !facts.hearsMicrophone { return .microphone(isRefused: facts.isMicrophoneRefused) }
        if !facts.mayType { return .typing }
        if !facts.hasSpeechModel { return .speechModel }
        if facts.holdsDictationsBack { return .voiceModel }
        // Something was said and is not where it belongs.
        if facts.hasWaitingWords { return .waitingWords }
        if let id = facts.interrupted { return .interrupted(id) }
        if facts.isKeepingOff { return .keepingIsOff }
        if facts.keptAudio > 0, isNews(facts.keptAudioNewest, after: facts.keptAudioPutAway) {
            return .keptAudio(facts.keptAudio)
        }
        // This passes by itself.
        if facts.isPreparing { return .preparing }
        return facts.betterModel.map(HomeNeed.betterModel)
    }

    /// "Not now" is about what was there then. A later one is news, also when
    /// there are fewer now: each of them is deleted within seven days.
    private static func isNews(_ newest: Date?, after putAway: Date?) -> Bool {
        guard let putAway else { return true }
        guard let newest else { return false }
        return newest > putAway
    }

    /// How long it must last before it is said. When Ramble opens it does not
    /// know yet what it has, and a card that comes and goes says nothing.
    var patience: Patience {
        switch self {
        case .microphone, .typing, .speechModel, .voiceModel: .untilRambleKnows
        case .preparing: .aMoment
        case .waitingWords, .interrupted, .keptAudio, .keepingIsOff, .betterModel: .atOnce
        }
    }

    enum Patience: Equatable {
        case atOnce
        case untilRambleKnows
        case aMoment
    }
}
