import Foundation

/// One dictation of the library, as the page of numbers reads it.
public struct SpokenTake: Sendable {
    public let id: UUID
    public let date: Date
    public let text: String
    public let seconds: TimeInterval

    public init(id: UUID, date: Date, text: String, seconds: TimeInterval) {
        self.id = id
        self.date = date
        self.text = text
        self.seconds = seconds
    }
}

/// What the library says about how somebody speaks: at which hours, how fast,
/// and with which words.
///
/// It is counted anew from the dictations that are there and never kept, so
/// whoever deletes one takes it out of these numbers too.
public struct SpokenFacts: Sendable {
    /// How fast one dictation was.
    public struct Pace: Sendable, Equatable {
        public let id: UUID
        public let date: Date
        public let wordsPerMinute: Int
    }

    /// A word as it is mostly written, and how often it was said.
    public struct Word: Sendable, Equatable {
        public let text: String
        public let count: Int
        /// How often on each of the last days, today at the end.
        public let days: [Int]
    }

    /// The field has a reed for each of this many days or dictations.
    public static let most = 56
    /// The words said in each hour of the day, from midnight on.
    public let hours: [Int]
    /// The newest dictation of each hour.
    public let newestOfHour: [UUID?]
    /// How fast the last dictations were, the newest at the end. One that is too
    /// short to say anything about it is not there.
    public let paces: [Pace]
    /// The fastest of all of them, and what lies in the middle.
    public let fastest: Pace?
    public let usualPace: Int?
    /// The words somebody says most, without those that every sentence needs.
    public let favourites: [Word]
    private let said: [String: Said]

    /// Nothing was said in any of them.
    public var isEmpty: Bool { said.isEmpty }

    /// The hour with the most words.
    public var busiestHour: Int? {
        guard let most = hours.max(), most > 0 else { return nil }
        return hours.firstIndex(of: most)
    }

    private struct Said {
        var count = 0
        /// By how many days ago.
        var days: [Int: Int] = [:]
        /// As it was written, and how often so.
        var forms: [String: Int] = [:]
    }

    public init(_ takes: [SpokenTake], today now: Date = Date(), timeZone: TimeZone = .current) {
        self.init(counting: takes, today: now, timeZone: timeZone)
    }

    /// Takes them one by one, so a library of years needs no second list, and
    /// whoever hands them over can stop in the middle.
    public init(counting takes: some Sequence<SpokenTake>, today now: Date = Date(), timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = RambleDay(now, timeZone: timeZone).serial
        var hours = [Int](repeating: 0, count: 24)
        var newest = [(id: UUID, date: Date)?](repeating: nil, count: 24)
        var paces: [Pace] = []
        var forms: [String: Said] = [:]

        for take in takes {
            let words = Self.words(in: take.text)
            guard !words.isEmpty else { continue }
            let hour = calendar.component(.hour, from: take.date)
            hours[hour] += words.count
            if newest[hour].map({ $0.date < take.date }) ?? true { newest[hour] = (take.id, take.date) }
            if let pace = Self.pace(words: words.count, seconds: take.seconds) {
                paces.append(Pace(id: take.id, date: take.date, wordsPerMinute: pace))
            }
            let ago = today - RambleDay(take.date, timeZone: timeZone).serial
            for word in words {
                forms[word, default: Said()].count += 1
                if (0..<Self.most).contains(ago) { forms[word, default: Said()].days[ago, default: 0] += 1 }
            }
        }

        self.hours = hours
        newestOfHour = newest.map { $0?.id }
        paces.sort { $0.date < $1.date }
        self.paces = Array(paces.suffix(Self.most))
        fastest = paces.max { $0.wordsPerMinute < $1.wordsPerMinute }
        let sorted = paces.map(\.wordsPerMinute).sorted()
        // The middle pair coincide for odd counts. Round a half word up.
        usualPace = sorted.isEmpty ? nil : (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2] + 1) / 2

        var said: [String: Said] = [:]
        for (form, one) in forms {
            let key = Self.key(form)
            said[key, default: Said()].count += one.count
            said[key, default: Said()].forms[form] = one.count
            said[key, default: Said()].days.merge(one.days, uniquingKeysWith: +)
        }
        self.said = said
        favourites = said
            .filter { $0.value.count >= Self.fewest && Self.isTelling($0.key) }
            .sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
            .prefix(12)
            .map { Self.word($0.value, or: $0.key) }
    }

    /// The first word of what was typed, however it is written. One that was
    /// never said has a count of nothing.
    public func word(_ typed: String) -> Word? {
        guard let word = Self.words(in: typed).first else { return nil }
        return Self.word(said[Self.key(word)] ?? Said(), or: word)
    }

    /// The date of one of the days of a word.
    public static func date(of day: Int, today now: Date = Date(), timeZone: TimeZone = .current) -> Date {
        RambleDay(serial: RambleDay(now, timeZone: timeZone).serial - (most - 1 - day)).noon(timeZone: timeZone)
    }

    // MARK: - Rules

    /// Said less often, a word is nobody's favourite yet.
    private static let fewest = 3

    /// Half a sentence says nothing about how fast somebody speaks, and nobody
    /// says 400 words a minute: then the length or the words are not right.
    static func pace(words: Int, seconds: TimeInterval) -> Int? {
        guard words >= 10, seconds >= 5, seconds.isFinite else { return nil }
        let pace = Int((Double(words) / seconds * 60).rounded())
        return pace <= 400 ? pace : nil
    }

    /// The words as `RambleTakeMetrics.countWords` counts them.
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var word = ""
        /// Apostrophes and hyphens that belong to the word only if it goes on.
        var marks = ""
        func end() {
            if !word.isEmpty { words.append(word) }
            (word, marks) = ("", "")
        }
        for letter in text {
            if letter.isLetter || letter.isNumber {
                word += marks
                marks = ""
                word.append(letter)
            } else if letter == "'" || letter == "’" || letter == "-" {
                if !word.isEmpty { marks.append(letter == "’" ? "'" : letter) }
            } else {
                end()
            }
        }
        end()
        return words
    }

    /// "Really" at the start of a sentence is the same word as "really".
    private static func key(_ word: String) -> String { LocalRambleRecallIndex.fold(word) }

    /// Long enough to be a word of its own, and not one that holds sentences
    /// together in any of the languages.
    private static func isTelling(_ key: String) -> Bool {
        key.count >= 4 && key.contains(where: \.isLetter) && !RecallStopWords.all.contains(key)
            && !RecallStopWords.all.contains(key.filter { $0 != "'" })
    }

    private static func word(_ said: Said, or typed: String) -> Word {
        // As often as each other: the small letters.
        let form = said.forms.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        return Word(text: form ?? typed, count: said.count, days: (0..<most).map { said.days[most - 1 - $0] ?? 0 })
    }
}
