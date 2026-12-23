import DictationCore
import Foundation

// Pure rules the screens read. Nothing here draws, reads a clock or touches
// the disk: times and amounts go in, words and sizes come out.

extension Take {
    /// "12:51 · 6 sec": the time first, then how long the take is.
    var meta: String {
        let time = recordedAt.formatted(date: .omitted, time: .shortened)
        let length = Self.length(duration)
        return length.isEmpty ? time : [time, length].dotted
    }

    /// "Tuesday 9:41" while the weekday says which day it was, and the date
    /// from a week on: "Dec 1 at 9:41", with the year once it is another one.
    func moment(calendar: Calendar = .current, now: Date = .now, locale: Locale = .autoupdatingCurrent) -> String {
        let day = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: recordedAt), to: calendar.startOfDay(for: now)
        ).day ?? 0
        let format: Date.FormatStyle = if (0..<7).contains(day) {
            .dateTime.weekday(.wide).hour().minute()
        } else if calendar.isDate(recordedAt, equalTo: now, toGranularity: .year) {
            .dateTime.month(.abbreviated).day().hour().minute()
        } else {
            .dateTime.year().month(.abbreviated).day().hour().minute()
        }
        // Beside a weekday the system writes "01:05" where its short time, the
        // list's, says "1:05". One dictation has one time: the list's.
        var moment = recordedAt.formatted(format.locale(locale).startingALine.attributedStyle)
        let time = recordedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale).attributedStyle)
        if let there = moment.runs.first(where: { $0.dateField == .hour })?.range,
           let here = time.runs.first(where: { $0.dateField == .hour })?.range {
            moment.characters.replaceSubrange(there, with: time.characters[here])
        }
        return String(moment.characters)
    }

    var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// "6 sec", "1 min 12 sec", "1 hr 2 min" in English: the system writes
    /// it, so every language gets its own units. Empty under half a second.
    static func length(_ seconds: TimeInterval, locale: Locale = .autoupdatingCurrent) -> String {
        guard seconds >= 0.5 else { return "" }
        let total = Int(seconds.rounded())
        // Seconds count under an hour; past it, whole minutes are enough.
        let units: Set<Duration.UnitsFormatStyle.Unit> = total < 3600 ? [.minutes, .seconds] : [.hours, .minutes]
        let shown = total < 3600 ? total : total / 60 * 60
        return Duration.seconds(shown).formatted(
            .units(allowed: units, width: .condensedAbbreviated, zeroValueUnits: .hide).locale(locale))
    }
}

extension TimeInterval {
    /// "0:07", "59:59", "1:15:03": the figures a running time counts in.
    var counted: String {
        let whole = Duration.seconds(Swift.max(0, Int(rounded(.down))))
        return whole.formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// A dictation with several voices, one paragraph a turn: "Speaker 1: …".
enum SpeakerText {
    /// The words are those on the page, with the person's corrections, and
    /// each goes to the voice that was heard when it was spoken. `nil` when too
    /// few of them are found in what was heard to say so.
    static func labelled(
        _ text: String, heard: [TimedWord], segments: [DiarizationSegment], name: (String) -> String
    ) -> String? {
        let voices = Set(segments.map(\.speakerID)).map { name($0) + ":" }
        // The names of an earlier time go: they are not words that were said.
        let bare = text.components(separatedBy: "\n").map { line in
            voices.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)) } ?? line
        }.joined(separator: "\n")
        guard !segments.isEmpty, let timeline = WordTimeline(shown: Reading.words(bare), heard: heard) else { return nil }
        var turns: [(voice: String, words: String)] = []
        var lastLine = 0
        for line in Reading.lines(bare) {
            for (offset, word) in line.words.enumerated() {
                let index = line.first + offset
                let start = timeline.starts[index]
                let voice = SpeakerClustering.speaker(for: start..<max(start, timeline.ends[index]), in: segments)
                    ?? turns.last?.voice ?? segments[0].speakerID
                if turns.last?.voice == voice {
                    let gap = offset == 0 ? String(repeating: "\n", count: line.id - lastLine) : " "
                    turns[turns.count - 1].words += gap + word
                } else {
                    turns.append((voice, word))
                }
                lastLine = line.id
            }
        }
        return turns.map { "\(name($0.voice)): \($0.words)" }.joined(separator: "\n\n")
    }
}

extension MomentFlag {
    /// The button that flags this moment, with how many there are.
    static func title(count: Int) -> String {
        ([String(localized: "Flag")] + (count > 0 ? [count.formatted()] : [])).dotted
    }
}

extension [String] {
    /// Small facts on one line, "13 sec · 22 words", in the interface's
    /// direction.
    var dotted: String {
        dotted(rightToLeft: AppLanguage.preferred(by: Bundle.main.preferredLocalizations).isRightToLeft)
    }

    /// Each fact is isolated, so "462 kB" stays whole. A line of isolated
    /// facts has no direction of its own, so in Hebrew a right-to-left mark
    /// starts it at the right.
    func dotted(rightToLeft: Bool) -> String {
        guard !isEmpty else { return "" }
        let line = map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
        return rightToLeft ? "\u{200F}" + line : line
    }
}

/// How large a take's words are set on its own page: a short take is read at
/// a glance, a long one like a page.
enum WordsSize: Equatable {
    /// Up to 140 characters.
    case large
    /// Up to 600 characters.
    case medium
    /// Long takes and transcripts.
    case small

    static func `for`(_ text: String) -> WordsSize {
        // Counted only as far as it matters: an hour has 60,000 characters.
        switch text.prefix(601).count {
        case ...140: .large
        case ...600: .medium
        default: .small
        }
    }

    var role: Bauspiel.Typography.Role {
        switch self {
        case .large: Bauspiel.Typography.wordsLarge
        case .medium: Bauspiel.Typography.words
        case .small: Bauspiel.Typography.wordsSmall
        }
    }
}

/// What the model download says while it runs: how much has arrived, how
/// long is left at the pace so far, and whether the network has gone quiet.
struct DownloadPace: Equatable {
    /// No new bytes for this long: waiting for the network.
    static let stallAfter = Bauspiel.Motion.Seconds.stalled
    /// The pace is read over this much of the recent past.
    static let span: TimeInterval = 20

    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private var changedAt: TimeInterval?

    static func == (lhs: DownloadPace, rhs: DownloadPace) -> Bool {
        lhs.changedAt == rhs.changedAt && lhs.samples.map(\.bytes) == rhs.samples.map(\.bytes)
    }

    mutating func note(received: Int64, at now: TimeInterval) {
        if samples.last?.bytes != received {
            changedAt = now
            samples.append((now, received))
        }
        // The newest sample always stays, however old: it is where the pace ends.
        let newest = samples.last?.time
        samples.removeAll { now - $0.time > Self.span && $0.time != newest }
    }

    func isStalled(at now: TimeInterval) -> Bool {
        guard let changedAt else { return false }
        return now - changedAt >= Self.stallAfter
    }

    /// "about 5 min left", or nil until there is a pace to go by.
    func left(total: Int64, at now: TimeInterval, locale: Locale = .autoupdatingCurrent) -> String? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 3 else { return nil }
        let rate = Double(last.bytes - first.bytes) / (last.time - first.time)
        guard rate > 0 else { return nil }
        let seconds = Double(max(0, total - last.bytes)) / rate
        if seconds < 60 { return String(localized: "less than a minute left") }
        let minutes = Duration.seconds(Int((seconds / 60).rounded()) * 60).formatted(
            .units(allowed: [.minutes], width: .condensedAbbreviated).locale(locale))
        return String(localized: "about \(minutes) left")
    }

    /// "213 of 486 MB", in whole megabytes.
    static func sizes(received: Int64, total: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        let arrived = (received / 1_000_000).formatted(.number.locale(locale))
        let whole = Int64((Double(total) / 1_000_000).rounded()).formatted(.number.locale(locale))
        return String(localized: "\(arrived) of \(whole) MB")
    }

    /// "486 MB", in whole megabytes, in the system's own units.
    static func size(_ bytes: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        let whole = Int64((Double(bytes) / 1_000_000).rounded()) * 1_000_000
        return whole.formatted(.byteCount(style: .file).locale(locale))
    }
}
