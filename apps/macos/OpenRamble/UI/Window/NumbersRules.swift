import DictationCore
import Foundation

// What the page of numbers can be asked, and what it answers. Every answer is a
// sentence and one chart that shows the same thing. No view and no state of the
// app, so a test can ask for every case.

/// The questions, in the order of the page.
enum NumbersView: String, CaseIterable, Sendable {
    case days, hours, pace, word, whispers, lips, year

    /// These three stand side by side. The others are behind the three dots.
    var isTab: Bool { self == .days || self == .hours || self == .pace }

    /// Its answer is counted from the dictations themselves.
    var readsTheLibrary: Bool { self == .hours || self == .pace || self == .word }

    var title: String {
        switch self {
        case .days: L10n.mac("Days")
        case .hours: L10n.mac("Hours")
        case .pace: L10n.mac("Speed")
        case .word: L10n.mac("One word")
        case .whispers: L10n.mac("Whispers")
        case .lips: L10n.mac("Lips")
        case .year: L10n.mac("Year")
        }
    }

    /// `isCovered`: the words of the dictations are not to be shown, and a word
    /// is one of them. Whispers and lips are there once there is something to
    /// count.
    static func shown(isCovered: Bool, counted: WhispersAndLips, hasYear: Bool) -> [NumbersView] {
        allCases.filter { view in
            switch view {
            case .word: !isCovered
            case .whispers: counted.whisperedTakes > 0
            case .lips: counted.looks > 0
            case .year: hasYear
            case .days, .hours, .pace: true
            }
        }
    }
}

/// What a click on a bar opens.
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

    /// Nothing was counted. There is no chart, and the lines say how it begins.
    var isEmpty: Bool { field.values.allSatisfy { $0 == 0 } }
}

/// The bars of an answer.
struct NumbersField {
    /// What stands under the first bar, the one in the middle and the last.
    struct Marks: Equatable {
        var first = ""
        var middle = ""
        var last = ""
    }

    var values: [Int]
    /// The part of them that hangs under the line.
    var below: [Int]?
    var marks = Marks()
    /// The one the sentence speaks of.
    var resting: Int?
    /// The one in ink while nobody points at another: that one, or the newest that is more than
    /// nothing. On a morning before the first word there is no bar of today.
    var inInk: Int { resting ?? values.lastIndex { $0 > 0 } ?? values.count - 1 }
    /// What one of them says under the pointer.
    var reading: (Int) -> String = { _ in "" }
    var opens: (Int) -> NumbersPlace? = { _ in nil }
    /// Whether anything was counted for that place. A free one has no bar, and no zero either.
    func counts(_ place: Int) -> Bool { values.indices.contains(place) && !reading(place).isEmpty }

    /// Only a tap on a bar opens it. The keyboard can also open the resting bar.
    func tapped(at place: Int?) -> NumbersPlace? {
        guard let place, counts(place) else { return nil }
        return opens(place)
    }

    /// Four weeks in which nothing was said yet.
    static var bare: NumbersField { NumbersField(values: [Int](repeating: 0, count: least)) }
    /// A few bars alone would stand far apart: the places before them are still
    /// free.
    static let least = 28

    /// Things in a row, the newest at the end, one bar for each.
    static func row<Thing>(
        _ things: [Thing], value: (Thing) -> Int, below: ((Thing) -> Int)? = nil, mark: (Thing) -> String,
        reading: @escaping (Thing) -> String, opens: @escaping (Thing) -> NumbersPlace?
    ) -> NumbersField {
        let free = max(0, least - things.count)
        let empty = [Int](repeating: 0, count: free)
        func thing(_ place: Int) -> Thing? { things.indices.contains(place - free) ? things[place - free] : nil }
        let first = things.count < least ? "" : things.first.map(mark) ?? ""
        let half = (free + things.count) / 2 - free
        let middle = things.indices.contains(half) ? mark(things[half]) : ""
        let last = things.last.map(mark) ?? ""
        return NumbersField(
            values: empty + things.map(value), below: below.map { empty + things.map($0) },
            // Of several on one day only the newest says which.
            marks: Marks(first: first == last ? "" : first, middle: middle == last || middle == first ? "" : middle, last: last),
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
            sentence: L10n.mac("%@ spoken, not typed."), value: words(days.numbers.words),
            lines: [book(words: days.numbers.words) ?? "", facts].filter { !$0.isEmpty },
            field: NumbersField(
                values: days.words, marks: marks(days.words.count, days.date),
                reading: { said(days.words[$0], on: longDay(days.date(of: $0))) },
                opens: { .day(days.date(of: $0)) }
            )
        )
    }

    static func hours(_ spoken: SpokenFacts) -> NumbersAnswer {
        guard let busiest = spoken.busiestHour else { return nothing }
        return NumbersAnswer(
            sentence: L10n.mac("I talk most around %@."), value: hour(busiest),
            lines: [L10n.mac("Only dictations still saved in Ramble count.")],
            field: NumbersField(
                values: spoken.hours,
                marks: NumbersField.Marks(first: hour(0), middle: hour(12), last: hour(23)), resting: busiest,
                reading: { said(spoken.hours[$0], on: hour($0)) },
                opens: { spoken.newestOfHour[$0].map(NumbersPlace.entry) }
            )
        )
    }

    static func pace(_ spoken: SpokenFacts) -> NumbersAnswer {
        guard let fastest = spoken.fastest, let usual = spoken.usualPace else { return nothing }
        var field = NumbersField.row(
            spoken.paces, value: \.wordsPerMinute, mark: { day($0.date) },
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
        let eightWeeks = L10n.mac("The picture shows the last eight weeks.")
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
            L10n.mac("The day I said it most: %@", longDay(SpokenFacts.date(of: day)) + " · " + times(best))
        } else {
            eightWeeks
        }
        return NumbersAnswer(
            sentence: L10n.mac("How often do I say %@?"), value: word.text, lines: [line],
            field: NumbersField(
                values: word.days, marks: marks(word.days.count) { SpokenFacts.date(of: $0) },
                resting: best > 0 ? day : nil,
                reading: { longDay(SpokenFacts.date(of: $0)) + " · " + times(word.days[$0]) },
                opens: { .day(SpokenFacts.date(of: $0)) }
            )
        )
    }

    static func whispers(_ counted: WhispersAndLips) -> NumbersAnswer {
        guard counted.whisperedTakes > 0 else { return nothing }
        let days = counted.whisperedDays()
        return NumbersAnswer(
            sentence: L10n.mac("%@ whispered."), value: words(counted.whisperedWords),
            lines: [facts(
                L10n.mac("Dictations: %@", counted.whisperedTakes.formatted(.number.locale(locale))),
                since(counted.whispers.first?.dayKey)
            )],
            field: NumbersField(
                values: days, marks: marks(days.count) { SpokenFacts.date(of: $0) },
                reading: { said(days[$0], on: longDay(SpokenFacts.date(of: $0))) },
                opens: { .day(SpokenFacts.date(of: $0)) }
            )
        )
    }

    /// "Changed" is all that can be counted. Which of the two was right only the
    /// person knows, so nothing here says that a mistake was avoided.
    static func lips(_ counted: WhispersAndLips) -> NumbersAnswer {
        guard counted.looks > 0 else { return nothing }
        return NumbersAnswer(
            sentence: L10n.mac("%@ changed by lip reading."), value: words(counted.changedWords),
            lines: [
                L10n.mac("Above the line: the words I said. Below it: the words lip reading changed."),
                facts(
                    L10n.mac("Dictations: %@", counted.looks.formatted(.number.locale(locale))),
                    L10n.mac("Changed: %@", counted.changedLooks.formatted(.number.locale(locale))),
                    since(counted.firstLook)
                ),
            ],
            field: .row(
                counted.lastLooks, value: \.words, below: { $0.changed },
                mark: { WhispersAndLips.date(of: $0.dayKey).map(day) ?? "" },
                reading: { look in
                    let said = words(look.words) + " · " + L10n.mac("Changed: %@", look.changed.formatted(.number.locale(locale)))
                    return [WhispersAndLips.date(of: look.dayKey).map(longDay), said].compactMap(\.self).joined(separator: " · ")
                },
                opens: { $0.id.map(NumbersPlace.entry) }
            )
        )
    }

    private static var nothing: NumbersAnswer {
        NumbersAnswer(
            sentence: L10n.mac("Nothing to count here yet."), lines: [L10n.mac("Dictate something, and your numbers appear here.")]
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

    static func words(_ count: Int) -> String { L10n.tr("%lld words", count).withSpacesInSight }
    static func number(_ count: Int) -> String { count.formatted(.number.locale(locale)).withSpacesInSight }
    /// "214 ×", in every language without a plural.
    static func times(_ count: Int) -> String { number(count) + " ×" }

    /// "11 PM", and "23:00" where nobody says it like that.
    static func hour(_ hour: Int) -> String {
        let calendar = Calendar(identifier: .gregorian)
        // A day without a change of the clocks.
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: hour)) ?? .now
        let style = Date.FormatStyle.dateTime.hour()
        return date.formatted((L10n.shared.language == .english ? style : style.minute()).locale(locale)).withSpacesInSight
    }

    /// "Dec 3", or "Today".
    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return L10n.tr("Today") }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    }

    /// Under as many days as these, one bar for each.
    private static func marks(_ count: Int, _ date: (Int) -> Date) -> NumbersField.Marks {
        guard count > 0 else { return NumbersField.Marks() }
        return NumbersField.Marks(first: day(date(0)), middle: day(date(count / 2)), last: day(date(count - 1)))
    }

    /// "Thursday, December 3".
    static func longDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale).startingALine)
    }

    private static func said(_ count: Int, on day: String) -> String { day + " · " + words(count) }
    private static func aMinute(_ words: Int) -> String { L10n.mac("%@ words a minute", words.formatted(.number.locale(locale))) }
    private static func facts(_ facts: String?...) -> String { facts.compactMap(\.self).joined(separator: " · ") }

    private static func since(_ dayKey: String?) -> String? {
        guard let dayKey, let date = WhispersAndLips.date(of: dayKey) else { return nil }
        return L10n.mac("Counted since %@", date.formatted(.dateTime.day().month(.wide).locale(locale)))
    }
}
