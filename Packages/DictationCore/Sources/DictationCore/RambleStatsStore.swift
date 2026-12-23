import Foundation

/// What was dictated on one calendar day. Only counters: never text, file names
/// or application names.
public struct DailyRambleCounts: Codable, Sendable, Equatable {
    /// `YYYY-MM-DD` where the person was.
    public var dayKey: String
    public var takeCount: Int
    public var wordCount: Int

    public init(dayKey: String, takeCount: Int = 0, wordCount: Int = 0) {
        self.dayKey = dayKey
        self.takeCount = max(0, takeCount)
        self.wordCount = max(0, wordCount)
    }

    private enum Written: String, CodingKey { case dayKey, takeCount, wordCount, audioSeconds, noisyRescues }

    /// Versions up to 0.65 refuse a list without the last two and then start
    /// counting from nothing. Whoever goes back to one keeps the numbers.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Written.self)
        try values.encode(dayKey, forKey: .dayKey)
        try values.encode(takeCount, forKey: .takeCount)
        try values.encode(wordCount, forKey: .wordCount)
        try values.encode(0.0, forKey: .audioSeconds)
        try values.encode(0, forKey: .noisyRescues)
    }
}

/// One finished dictation, as numbers.
public struct RambleTakeMetrics: Sendable, Equatable {
    public let wordCount: Int
    public let audioSeconds: Double
    public let recordedAt: Date

    public init(wordCount: Int, audioSeconds: Double, recordedAt: Date = Date()) {
        self.wordCount = max(0, wordCount)
        self.audioSeconds = audioSeconds.isFinite ? max(0, audioSeconds) : 0
        self.recordedAt = recordedAt
    }

    /// Words as a person counts them: a run of letters and digits. An apostrophe
    /// or a hyphen does not end one, and a dash on its own is none.
    public static func countWords(in text: String) -> Int {
        var count = 0
        var inside = false
        for letter in text {
            if letter.isLetter || letter.isNumber {
                if !inside { count += 1 }
                inside = true
            } else if letter != "'", letter != "’", letter != "-" {
                inside = false
            }
        }
        return count
    }
}

/// The counters, as they are kept in a file. Older files hold more of them: what
/// is not here is not shown, so it is not kept either.
public struct RambleStatsSnapshot: Codable, Sendable, Equatable {
    public var totalTakes: Int
    public var totalWords: Int
    public var totalAudioSeconds: Double
    public var dailyCounts: [DailyRambleCounts]

    public init(
        totalTakes: Int = 0, totalWords: Int = 0, totalAudioSeconds: Double = 0, dailyCounts: [DailyRambleCounts] = []
    ) {
        self.totalTakes = max(0, totalTakes)
        self.totalWords = max(0, totalWords)
        self.totalAudioSeconds = max(0, totalAudioSeconds)
        self.dailyCounts = dailyCounts
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            totalTakes: try values.decodeIfPresent(Int.self, forKey: .totalTakes) ?? 0,
            totalWords: try values.decodeIfPresent(Int.self, forKey: .totalWords) ?? 0,
            totalAudioSeconds: try values.decodeIfPresent(Double.self, forKey: .totalAudioSeconds) ?? 0,
            dailyCounts: try values.decodeIfPresent([DailyRambleCounts].self, forKey: .dailyCounts) ?? []
        )
    }

    /// Counts one dictation.
    public mutating func add(_ take: RambleTakeMetrics, timeZone: TimeZone = .current) {
        totalTakes += 1
        totalWords += take.wordCount
        totalAudioSeconds += take.audioSeconds
        let key = RambleDay(take.recordedAt, timeZone: timeZone).key
        if let day = dailyCounts.firstIndex(where: { $0.dayKey == key }) {
            dailyCounts[day].takeCount += 1
            dailyCounts[day].wordCount += take.wordCount
        } else {
            dailyCounts.append(DailyRambleCounts(dayKey: key, takeCount: 1, wordCount: take.wordCount))
            dailyCounts.sort { $0.dayKey < $1.dayKey }
        }
    }
}

/// A calendar day as a number that can be counted with, whatever calendar the
/// person reads.
struct RambleDay {
    /// Days since 1970-01-01.
    let serial: Int

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
    private static let utc = calendar(.gmt)

    init(serial: Int) { self.serial = serial }

    init(_ date: Date, timeZone: TimeZone) {
        let parts = Self.calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        serial = Int((Self.utc.date(from: parts) ?? date).timeIntervalSince1970 / 86_400)
    }

    init?(year: Int, month: Int, day: Int) {
        guard year >= 1970, (1...12).contains(month), (1...31).contains(day),
              let date = Self.utc.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        serial = Int(date.timeIntervalSince1970 / 86_400)
    }

    init?(key: String) {
        var parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        // Versions up to iPhone 1.10 and Mac 0.65 wrote the year of the
        // person's own calendar: 2569 is Buddhist, 8 is Reiwa. Those days
        // count too.
        if parts[0] > 2400 { parts[0] -= 543 } else if parts[0] < 100 { parts[0] += 2018 }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    private var parts: (year: Int, month: Int, day: Int) {
        let parts = Self.utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(serial) * 86_400))
        return (parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    var key: String { String(format: "%04d-%02d-%02d", parts.year, parts.month, parts.day) }

    /// The day as YYYYMMDD.
    var number: Int { parts.year * 10_000 + parts.month * 100 + parts.day }

    /// The first of a month, `ago` months before the one of this day.
    func firstOfMonth(ago: Int = 0) -> RambleDay {
        let months = parts.year * 12 + parts.month - 1 - ago
        return RambleDay(year: months / 12, month: months % 12 + 1, day: 1) ?? self
    }

    /// Noon of that day, so a clock that jumps for summer time stays inside it.
    func noon(timeZone: TimeZone) -> Date {
        Self.calendar(timeZone).date(
            from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12)
        ) ?? Date(timeIntervalSince1970: Double(serial) * 86_400)
    }
}

/// What the page of numbers says on the day it is opened. The rules are those of
/// `core/ramble-history/src/stats.rs`, and the tests hold the same numbers.
public struct RambleNumbers: Sendable, Equatable {
    /// How fast people type on average, to say what speaking saved.
    public static let typingWordsPerMinute = 53.0
    /// The page shows four weeks at first, then eight, then twelve.
    private static let windows = [28, 56, 84]

    public let words: Int
    public let wordsPerMinute: Double
    /// How much longer typing the same words would have taken.
    public let minutesSaved: Double
    public let daysInARow: Int
    /// The words of each day, up to today.
    public let days: [Int]
    /// The page of a year: every day from the first of a month to today. That
    /// month is the one eleven months ago or, if that came later, the month in
    /// which something was first said. Empty when nothing was said in it.
    public let year: [YearDay]
    private let today: Int

    public init(_ stats: RambleStatsSnapshot, today now: Date = Date(), timeZone: TimeZone = .current) {
        let last = RambleDay(now, timeZone: timeZone).serial
        let minutes = stats.totalAudioSeconds / 60
        words = stats.totalWords
        wordsPerMinute = minutes > 0 ? Double(stats.totalWords) / minutes : 0
        minutesSaved = max(0, Double(stats.totalWords) / Self.typingWordsPerMinute - minutes)
        today = last

        // How many days ago, and how much was said. A clock that was wrong for a
        // while leaves days that have not come yet: they wait.
        var said: [Int: Int] = [:]
        var takes: [Int: Int] = [:]
        for entry in stats.dailyCounts {
            guard let day = RambleDay(key: entry.dayKey), day.serial <= last else { continue }
            said[last - day.serial, default: 0] += entry.wordCount
            takes[last - day.serial, default: 0] += entry.takeCount
        }
        // Today may still come, so a row that ended yesterday is not broken.
        let start = said[0] == nil ? 1 : 0
        var next = start
        while said[next] != nil { next += 1 }
        daysInARow = next - start

        let first = said.keys.max() ?? 0
        let window = Self.windows.first { first < $0 } ?? 84
        days = (0..<window).map { said[window - 1 - $0] ?? 0 }

        if let first = said.filter({ $0.value > 0 }).keys.max() {
            let month = max(RambleDay(serial: last).firstOfMonth(ago: 11).serial, RambleDay(serial: last - first).firstOfMonth().serial)
            let page = (month...last).map {
                YearDay(day: RambleDay(serial: $0).number, words: said[last - $0] ?? 0, takes: takes[last - $0] ?? 0)
            }
            year = page.contains { $0.words > 0 } ? page : []
        } else {
            year = []
        }
    }

    /// The date of one of `days`.
    public func date(of day: Int, timeZone: TimeZone = .current) -> Date {
        RambleDay(serial: today - (days.count - 1 - day)).noon(timeZone: timeZone)
    }

    /// So many minutes, in the unit that says it best: "40 sec", "12 min",
    /// "26.3 hr".
    public static func span(minutes: Double, locale: Locale) -> String {
        let (value, unit, digits): (Double, UnitDuration, Int) =
            minutes < 1 ? (minutes * 60, .seconds, 0) : minutes <= 60 ? (minutes, .minutes, 0) : (minutes / 60, .hours, 1)
        return Measurement(value: value, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...digits)))
                .locale(locale)
        )
    }
}

/// Where the counters are kept, on this device only.
public struct RambleStatsStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> RambleStatsSnapshot {
        guard fileURL.isFileURL, let data = FileManager.default.contents(atPath: fileURL.path) else {
            return RambleStatsSnapshot()
        }
        return (try? JSONDecoder().decode(RambleStatsSnapshot.self, from: data)) ?? RambleStatsSnapshot()
    }

    @discardableResult
    public func record(_ take: RambleTakeMetrics, timeZone: TimeZone = .current) throws -> RambleStatsSnapshot {
        guard fileURL.isFileURL else { throw LocalFile.Failure.notAFileURL(fileURL.scheme ?? "no scheme") }
        var snapshot = load()
        snapshot.add(take, timeZone: timeZone)
        try persist(snapshot)
        return snapshot
    }

    private func persist(_ snapshot: RambleStatsSnapshot) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(snapshot), to: fileURL)
    }
}
