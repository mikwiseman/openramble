import DictationCore
import Foundation

// What the page of numbers can be asked, and what it answers. Every answer is a
// sentence and one field of reeds that shows the same thing. No view and no
// state of the app, so a test can ask for every case.

/// The questions, in the order of the page.
enum NumbersView: String, CaseIterable, Sendable {
    case days, hours, pace, word, whispers, lips, year

    /// Its answer is counted from the dictations themselves.
    var readsTheLibrary: Bool { self == .hours || self == .pace || self == .word }

    var title: String {
        switch self {
        case .days: L10n.mac("Days")
        case .hours: L10n.mac("Hours")
        case .pace: L10n.mac("Pace")
        case .word: L10n.mac("A word")
        case .whispers: L10n.mac("Whispers")
        case .lips: L10n.mac("Lips")
        case .year: L10n.mac("Year")
        }
    }

    /// `isCovered`: the words of the dictations are not to be shown, and a word
    /// is one of them. The lips are there where Ramble can read them or has.
    static func shown(isCovered: Bool, readsLips: Bool, hasYear: Bool) -> [NumbersView] {
        allCases.filter { view in
            switch view {
            case .word: !isCovered
            case .lips: readsLips
            case .year: hasYear
            case .days, .hours, .pace, .whispers: true
            }
        }
    }
}

/// What a click on a reed opens.
enum NumbersPlace: Equatable {
    case day(Date)
    case entry(UUID)
}

/// One question answered.
struct NumbersAnswer {
    /// A translated sentence with `%@` where its value stands, or without one
    /// while there is nothing to say yet.
    var sentence: String
    var value = ""
    /// What else is true about it, in one or two quiet lines.
    var lines: [String] = []
    var field = NumbersField.bare

    /// Nothing was counted. The ground is bare, and the lines say how it grows.
    var isEmpty: Bool { field.values.allSatisfy { $0 == 0 } }
}

/// The reeds of an answer.
struct NumbersField {
    var values: [Int]
    var winds: [Double] = []
    /// The part of them that lies in the water.
    var below: [Int]?
    /// The one the sentence speaks of.
    var resting: Int?
    /// What one of them says under a hand.
    var reading: (Int) -> String = { _ in "" }
    var opens: (Int) -> NumbersPlace? = { _ in nil }

    /// Four weeks in which nothing grew yet, as on the first Home.
    static var bare: NumbersField { NumbersField(values: [Int](repeating: 0, count: least)) }
    /// A few reeds alone would be as thick as trees: the places before them are
    /// still free.
    static let least = 28

    /// Things in a row, the newest at the end, one reed for each.
    static func row<Thing>(
        _ things: [Thing], value: (Thing) -> Int, below: ((Thing) -> Int)? = nil,
        reading: @escaping (Thing) -> String, opens: @escaping (Thing) -> NumbersPlace?
    ) -> NumbersField {
        let free = max(0, least - things.count)
        let empty = [Int](repeating: 0, count: free)
        func thing(_ place: Int) -> Thing? { things.indices.contains(place - free) ? things[place - free] : nil }
        return NumbersField(
            values: empty + things.map(value), below: below.map { empty + things.map($0) },
            reading: { thing($0).map(reading) ?? "" }, opens: { thing($0).flatMap(opens) }
        )
    }
}

enum NumbersAnswers {
    private static var locale: Locale { L10n.shared.language.locale }

    // MARK: - The questions

    static func days(_ days: HomeDays) -> NumbersAnswer {
        guard days.numbers.words > 0 else { return nothing }
        let facts = HomeWords.facts(minutesSaved: days.numbers.minutesSaved, daysInARow: days.numbers.daysInARow)
        return NumbersAnswer(
            sentence: L10n.mac("%@ spoken, not typed."), value: L10n.tr("%lld words", days.numbers.words),
            lines: [book(words: days.numbers.words) ?? "", facts].filter { !$0.isEmpty },
            field: NumbersField(
                values: days.words, winds: days.winds,
                reading: { said(days.words[$0], on: longDay(days.date(of: $0))) },
                opens: { .day(days.date(of: $0)) }
            )
        )
    }

    static func hours(_ spoken: SpokenFacts) -> NumbersAnswer {
        guard let busiest = spoken.busiestHour else { return nothing }
        return NumbersAnswer(
            sentence: L10n.mac("I talk most around %@."), value: hour(busiest),
            lines: [L10n.mac("One reed for each hour, from midnight to midnight, in the dictations Ramble still has.")],
            field: NumbersField(
                values: spoken.hours, resting: busiest,
                reading: { said(spoken.hours[$0], on: hour($0)) },
                opens: { spoken.newestOfHour[$0].map(NumbersPlace.entry) }
            )
        )
    }

    static func pace(_ spoken: SpokenFacts) -> NumbersAnswer {
        guard let fastest = spoken.fastest, let usual = spoken.usualPace else { return nothing }
        var field = NumbersField.row(
            spoken.paces, value: \.wordsPerMinute,
            reading: { longDay($0.date) + " · " + aMinute($0.wordsPerMinute) }, opens: { .entry($0.id) }
        )
        // It may have been long ago: then the newest one stands in ink.
        field.resting = spoken.paces.firstIndex(of: fastest).map { $0 + field.values.count - spoken.paces.count }
        return NumbersAnswer(
            sentence: L10n.mac("My fastest dictation: %@."), value: aMinute(fastest.wordsPerMinute),
            lines: [L10n.mac(
                "Usually %@. People type about %@.",
                usual.formatted(.number.locale(locale)), Int(RambleNumbers.typingWordsPerMinute).formatted(.number.locale(locale))
            )],
            field: field
        )
    }

    /// How often the word was said is a sentence of its own, right after the
    /// question. `nil`: no word was said often enough to begin with. While there
    /// are words at all, the question can still be asked.
    static func word(_ word: SpokenFacts.Word?, canAsk: Bool = false) -> NumbersAnswer {
        let eightWeeks = L10n.mac("The field shows the last eight weeks.")
        guard let word else {
            guard canAsk else { return nothing }
            return NumbersAnswer(sentence: L10n.mac("How often do I say %@?"), value: "…", lines: [eightWeeks])
        }
        let best = word.days.max() ?? 0
        let day = word.days.lastIndex(of: best)
        // Before the field there may have been a better day, but no better one
        // than all of those words together.
        let before = word.count - word.days.reduce(0, +)
        let line = if best > 0, best >= before, let day {
            L10n.mac("Its best day: %@", longDay(SpokenFacts.date(of: day)) + " · " + times(best))
        } else {
            eightWeeks
        }
        return NumbersAnswer(
            sentence: L10n.mac("How often do I say %@?"), value: word.text, lines: [line],
            field: NumbersField(
                values: word.days, resting: best > 0 ? day : nil,
                reading: { longDay(SpokenFacts.date(of: $0)) + " · " + times(word.days[$0]) },
                opens: { .day(SpokenFacts.date(of: $0)) }
            )
        )
    }

    static func whispers(_ counted: WhispersAndLips) -> NumbersAnswer {
        guard counted.whisperedTakes > 0 else {
            return NumbersAnswer(
                sentence: L10n.mac("No whispers yet."),
                lines: [L10n.mac("Hold the key and whisper something. Ramble counts from now on.")]
            )
        }
        let days = counted.whisperedDays()
        return NumbersAnswer(
            sentence: L10n.mac("%@ whispered."), value: L10n.tr("%lld words", counted.whisperedWords),
            lines: [facts(
                L10n.mac("Dictations: %@", counted.whisperedTakes.formatted(.number.locale(locale))),
                since(counted.whispers.first?.dayKey)
            )],
            field: NumbersField(
                values: days,
                reading: { said(days[$0], on: longDay(SpokenFacts.date(of: $0))) },
                opens: { .day(SpokenFacts.date(of: $0)) }
            )
        )
    }

    /// "Changed" is all that can be counted. Which of the two was right only the
    /// person knows, so nothing here says that a mistake was avoided.
    static func lips(_ counted: WhispersAndLips, isOn: Bool) -> NumbersAnswer {
        guard counted.looks > 0 else {
            return NumbersAnswer(
                sentence: L10n.mac("My lips have said nothing yet."),
                lines: [
                    isOn ? L10n.mac("Ramble reads them when it is loud or when I whisper, and counts from now on.")
                        : L10n.mac("Ramble can read them when it is loud or when I whisper."),
                ]
            )
        }
        return NumbersAnswer(
            sentence: L10n.mac("%@ changed by my lips."), value: L10n.tr("%lld words", counted.changedWords),
            lines: [
                L10n.mac("What I said stands above the water. What my lips changed lies below it."),
                facts(
                    L10n.mac("Dictations: %@", counted.looks.formatted(.number.locale(locale))),
                    L10n.mac("Changed: %@", counted.changedLooks.formatted(.number.locale(locale))),
                    since(counted.firstLook)
                ),
            ],
            field: .row(
                counted.lastLooks, value: \.words, below: { $0.changed },
                reading: { look in
                    let said = L10n.tr("%lld words", look.words) + " · " + L10n.mac("Changed: %@", look.changed.formatted(.number.locale(locale)))
                    return [WhispersAndLips.date(of: look.dayKey).map(longDay), said].compactMap(\.self).joined(separator: " · ")
                },
                opens: { $0.id.map(NumbersPlace.entry) }
            )
        )
    }

    private static var nothing: NumbersAnswer {
        NumbersAnswer(
            sentence: L10n.mac("Nothing to count here yet."), lines: [L10n.mac("Say something, and your first reed grows here.")]
        )
    }

    // MARK: - Its words

    /// Counted in the books of Project Gutenberg with the rule that counts the
    /// dictations.
    private static let alice = 26_632.0
    private static let warAndPeace = 565_120.0

    /// "That is 3.3 × Alice in Wonderland." Of less than half of the short one
    /// there is nothing to say.
    static func book(words: Int) -> String? {
        let words = Double(words)
        func said(_ share: Double, _ title: String) -> String {
            L10n.mac("That is %@ × %@.", share.formatted(.number.precision(.fractionLength(0...1)).locale(locale)), title)
        }
        if words >= warAndPeace / 2 { return said(words / warAndPeace, L10n.mac("War and Peace")) }
        return words >= alice / 2 ? said(words / alice, L10n.mac("Alice in Wonderland")) : nil
    }

    /// "214 ×", in every language without a plural.
    static func times(_ count: Int) -> String { count.formatted(.number.locale(locale)) + " ×" }

    /// "11 PM", and "23:00" where nobody says it like that.
    static func hour(_ hour: Int) -> String {
        let calendar = Calendar(identifier: .gregorian)
        // A day without a change of the clocks.
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: hour)) ?? .now
        let style = Date.FormatStyle.dateTime.hour()
        return date.formatted((L10n.shared.language == .english ? style : style.minute()).locale(locale))
    }

    /// "Thursday, December 3".
    static func longDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale).startingALine)
    }

    private static func said(_ words: Int, on day: String) -> String { day + " · " + L10n.tr("%lld words", words) }
    private static func aMinute(_ words: Int) -> String { L10n.mac("%@ words a minute", words.formatted(.number.locale(locale))) }
    private static func facts(_ facts: String?...) -> String { facts.compactMap(\.self).joined(separator: " · ") }

    private static func since(_ dayKey: String?) -> String? {
        guard let dayKey, let date = WhispersAndLips.date(of: dayKey) else { return nil }
        return L10n.mac("Counted since %@", date.formatted(.dateTime.day().month(.wide).locale(locale)))
    }
}
