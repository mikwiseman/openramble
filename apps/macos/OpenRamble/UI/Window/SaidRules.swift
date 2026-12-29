import CoreGraphics
import DictationCore
import Foundation

// What the pages of what was said show, and when. No view and no state of the
// app, so a test can ask for every case.

// MARK: - The line at the top

/// When it was said, how long it is, and where or with whom.
enum SaidLine {
    /// "Today, 9:57 AM". The system writes it, so every language joins the day
    /// and the time its own way.
    static func when(_ date: Date, language: AppLanguage = L10n.shared.language) -> String {
        let format = DateFormatter()
        format.locale = language.locale
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format.string(from: date)
    }

    static func dictation(_ entry: HistoryEntry) -> String {
        var parts = [when(entry.date)]
        if let seconds = entry.durationSeconds, seconds >= 1 { parts.append(RecordingTime.brief(seconds.rounded())) }
        if let app = entry.appName, !app.isEmpty { parts.append(app) }
        return parts.joined(separator: " · ")
    }

    /// `people` where the voices are told apart, and otherwise what kind of
    /// recording it is.
    static func recording(_ recording: MeetingRecordingMetadata, people: Int?, isNote: Bool) -> String {
        var parts: [String] = []
        // One without a name is called by its date, which is not said twice.
        if recording.title != nil || isNote { parts.append(when(recording.startedAt)) }
        parts.append(RecordingTime.brief(recording.duration))
        parts.append(people.map { L10n.mac("%lld people", $0) } ?? RecordingsPlaceholder.kind(of: recording))
        return parts.joined(separator: " · ")
    }
}

// MARK: - The same words another way

/// How a dictation is read.
enum SaidTab: Hashable {
    case said
    case shape(ShapeRecipe)

    /// More than this many words can be read another way.
    static let words = 25

    init(_ recipe: ShapeRecipe?) { self = recipe.map { .shape($0) } ?? .said }

    var recipe: ShapeRecipe? {
        if case let .shape(recipe) = self { recipe } else { nil }
    }

    var title: String { recipe.map(Self.name) ?? L10n.mac("Original") }

    static func name(_ recipe: ShapeRecipe) -> String {
        switch recipe {
        case .bullets: L10n.tr("Bullets")
        case .actionItems: L10n.tr("Tasks")
        case .spec: L10n.tr("Spec")
        case .email: L10n.tr("Email")
        case .post: L10n.tr("Post")
        case .shorten: L10n.mac("Shorter")
        case .custom: L10n.tr("Rewrite")
        }
    }

    /// The tabs over a dictation, none over a short one. One that has a shape
    /// keeps them, or there would be no way back to the words. The shapes that
    /// few people ask for wait in the menu beside them, and the one that is
    /// shown has a tab like any other.
    static func offered(for text: String, shaped: ShapeRecipe?, hasLanguageModel: Bool) -> [SaidTab] {
        guard shaped != nil || isLong(text) else { return [] }
        let shapes = ShapeRecipe.offered(withLanguageModel: hasLanguageModel).filter { isOften($0) || $0 == shaped }
        return [.said] + shapes.map { .shape($0) }
    }

    /// The shapes that have no tab.
    static func more(shaped: ShapeRecipe?, hasLanguageModel: Bool) -> [ShapeRecipe] {
        ShapeRecipe.offered(withLanguageModel: hasLanguageModel).filter { !isOften($0) && $0 != shaped }
    }

    private static func isOften(_ recipe: ShapeRecipe) -> Bool {
        switch recipe {
        case .bullets, .email, .shorten: true
        case .actionItems, .spec, .post, .custom: false
        }
    }

    static func isLong(_ text: String) -> Bool {
        text.split(maxSplits: words, whereSeparator: \.isWhitespace).count > words
    }
}

/// The name of a recording while it is written.
struct NameDraft: Equatable {
    /// What it was when the writing began.
    let before: String
    var text: String

    init(_ name: String? = nil) {
        before = name ?? ""
        text = before
    }

    /// The name to keep. Nobody wrote one while the text is untouched, and a
    /// name that came from elsewhere meanwhile stays.
    var written: String? { text == before ? nil : text }
}

/// How a recording is read.
enum RecordingTab: Hashable {
    case said, summary, moments, notes

    /// One way to read it needs no tab.
    static func offered(
        hasWords: Bool, hasSummary: Bool, canSummarize: Bool, moments: Int, hasNotes: Bool
    ) -> [RecordingTab] {
        var tabs = [RecordingTab.said]
        if hasSummary || (hasWords && canSummarize) { tabs.append(.summary) }
        if moments > 0 { tabs.append(.moments) }
        if hasNotes { tabs.append(.notes) }
        return tabs.count > 1 ? tabs : []
    }

    func title(moments: Int) -> String {
        switch self {
        case .said: L10n.mac("Original")
        case .summary: L10n.tr("Summary")
        case .moments: L10n.mac("Bookmarks, %lld", moments)
        case .notes: L10n.tr("Notes")
        }
    }
}

// MARK: - The words and when each was said

/// One line of a text, in words that can be clicked.
struct SpokenLine: Identifiable, Equatable {
    struct Word: Identifiable, Equatable {
        /// Its place among all words of the text.
        let id: Int
        let text: String
    }

    let id: Int
    /// None in an empty line, which parts two paragraphs.
    let words: [Word]

    static func all(in text: String) -> [SpokenLine] {
        var next = 0
        return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { at, line in
            let words = line.split(whereSeparator: \.isWhitespace).map { word in
                defer { next += 1 }
                return Word(id: next, text: String(word))
            }
            return SpokenLine(id: at, words: words)
        }
    }

    /// The same words in the lines that the eye sees, when the page is `width`
    /// wide and each word as wide as `widths` says. A paragraph of a thousand
    /// words is then made only as far as it is read.
    static func broken(_ lines: [SpokenLine], to width: CGFloat, widths: [CGFloat]) -> [SpokenLine] {
        var broken: [SpokenLine] = []
        func add(_ words: ArraySlice<Word>) { broken.append(SpokenLine(id: broken.count, words: Array(words))) }
        for line in lines {
            var start = 0
            var x: CGFloat = 0
            for (at, word) in line.words.enumerated() {
                if x > 0, x + widths[word.id] > width {
                    add(line.words[start..<at])
                    start = at
                    x = 0
                }
                x += widths[word.id]
            }
            add(line.words[start...])
        }
        return broken
    }
}

/// When each word of a dictation was said.
///
/// The engine's words are kept with their times, but the text on the page was
/// cleaned and may be corrected, so it has other words in places. Those that
/// are the same in both take their time, and the ones between share the time
/// between by their length.
struct WordClock: Equatable {
    private(set) var spans: [Range<TimeInterval>]

    /// How far ahead the same word is looked for. Further away it is another
    /// place in the sentence.
    private static let reach = 8

    init(text: String, stored: [WordTimestamp], duration: TimeInterval) {
        func bare(_ word: String) -> String { WordFix.stripPunctuation(word).core.lowercased() }
        let words = WordFix.tokens(in: text).map { bare($0.text) }
        let heard = stored.map { bare($0.text) }

        var known = [Range<TimeInterval>?](repeating: nil, count: words.count)
        var next = 0
        var last = 0.0
        for (at, word) in words.enumerated() where !word.isEmpty {
            guard let same = (next..<min(heard.count, next + Self.reach)).first(where: { heard[$0] == word }) else { continue }
            let start = max(last, stored[same].start)
            let end = max(start, stored[same].end)
            known[at] = start..<end
            last = end
            next = same + 1
        }

        spans = []
        var at = 0
        while at < words.count {
            if let span = known[at] {
                spans.append(span)
                at += 1
                continue
            }
            let after = known[at...].firstIndex { $0 != nil } ?? words.count
            let start = spans.last?.upperBound ?? 0
            let end = max(start, after < words.count ? known[after]?.lowerBound ?? start : duration)
            let sizes = words[at..<after].map { Double(max(1, $0.count)) }
            let whole = sizes.reduce(0, +)
            var gone = 0.0
            for size in sizes {
                let from = start + (end - start) * gone / whole
                gone += size
                spans.append(from..<max(from, start + (end - start) * gone / whole))
            }
            at = after
        }
    }

    /// How many words have been begun at `time`.
    func heard(at time: TimeInterval) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].lowerBound <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// When a word begins.
    func start(of word: Int) -> TimeInterval? {
        spans.indices.contains(word) ? spans[word].lowerBound : nil
    }

    /// The sound of one word, with a little room around it.
    func slice(of word: Int, duration: TimeInterval?) -> Range<TimeInterval>? {
        guard spans.indices.contains(word) else { return nil }
        return WordAudioSlice.range(start: spans[word].lowerBound, end: spans[word].upperBound, duration: duration)
    }
}

// MARK: - A conversation

/// One stretch of speech on the page of a recording.
struct TalkTurn: Identifiable, Equatable {
    let said: MeetingUtterance
    /// Who speaks, where the speaker changes; `nil` where nobody is named.
    let name: String?
    let isFirst: Bool
    let isLast: Bool
    var id: UUID { said.id }
}

/// A recording as it is read: who says what, in the order it was said.
struct Talk: Equatable {
    let turns: [TalkTurn]
    /// How many people, where their voices are told apart: before that nobody
    /// knows who "Others" are.
    let people: Int?
    let letters: Int
    /// Room for the longest name.
    let names: CGFloat

    /// With one voice there is nobody to tell apart, and in a file
    /// (`isImported`) nobody is named until its voices are told apart.
    init(_ utterances: [MeetingUtterance] = [], speakerNames: [String: String] = [:], isImported: Bool = false) {
        let hasTwo = Set(utterances.map { $0.speakerID ?? $0.channel.rawValue }).count > 1
        var turns: [TalkTurn] = []
        var longest = 0
        for section in TranscriptSection.make(utterances) {
            var name: String?
            if let first = section.utterances.first, first.speakerID != nil || (hasTwo && !isImported) {
                name = MeetingTranscriptFormatter.speakerDisplayName(for: first, speakerNames: speakerNames)
            }
            longest = max(longest, name?.count ?? 0)
            for (at, said) in section.utterances.enumerated() {
                turns.append(TalkTurn(
                    said: said, name: at == 0 ? name : nil, isFirst: at == 0, isLast: at == section.utterances.count - 1
                ))
            }
        }
        self.turns = turns
        people = Self.people(in: utterances)
        letters = utterances.reduce(0) { $0 + $1.text.count }
        names = longest == 0 ? 0 : Self.column(for: longest)
    }

    /// The column beside the words: 76 points, and wider for a longer name.
    static func column(for letters: Int) -> CGFloat { min(140, max(76, CGFloat(letters) * 8 + 4)) }

    static func people(in utterances: [MeetingUtterance]) -> Int? {
        let voices = Set(utterances.compactMap(\.speakerID)).count
        guard voices > 0 else { return nil }
        // In a call only the other side is told apart. The microphone is you.
        let isCall = utterances.contains { $0.channel == .system }
        let you = isCall && utterances.contains { $0.channel == .microphone && $0.speakerID == nil } ? 1 : 0
        return voices + you > 1 ? voices + you : nil
    }

    /// What is being said at `time`: where two speak at once, who began last.
    func turn(at time: TimeInterval) -> UUID? {
        var low = 0
        var high = turns.count
        while low < high {
            let middle = (low + high) / 2
            if turns[middle].said.start <= time { low = middle + 1 } else { high = middle }
        }
        return turns[..<low].suffix(8).last { time < $0.said.end }?.id
    }

    /// Something short that one person said reads like a dictation: its words
    /// large, and no name over them. Two minutes are the limit from the start,
    /// so a page does not change its look while the words come.
    static func isNote(_ recording: MeetingRecordingMetadata, people: Int?, letters: Int, moments: Int) -> Bool {
        recording.title == nil && !recording.isMeeting && !recording.isImported && recording.captureKind == .audio
            && recording.summary == nil && people == nil && moments == 0 && recording.duration <= 120 && letters <= 1_200
    }
}

/// A moment that was marked, and what was said there.
struct SaidMoment: Identifiable, Equatable {
    let id: UUID
    let time: TimeInterval
    let label: String?
    let speaker: String?
    /// `nil` where nobody spoke.
    let words: String?

    /// As it is copied.
    var line: String {
        [RecordingTime.clock(time), label, words].compactMap { $0 }.joined(separator: " ")
    }

    static func all(_ flags: [MomentFlag], in talk: Talk, speakerNames: [String: String]) -> [SaidMoment] {
        let said = talk.turns.map(\.said)
        let timeline = MomentFlagTimeline(flags: flags)
        return timeline.flags.map { flag in
            let near = timeline.matchingUtterance(for: flag, in: said).flatMap { $0.isFailed ? nil : $0 }
            return SaidMoment(
                id: flag.id, time: flag.offsetSeconds, label: flag.label,
                speaker: talk.names == 0 ? nil : near.map {
                    MeetingTranscriptFormatter.speakerDisplayName(for: $0, speakerNames: speakerNames)
                },
                words: near?.text
            )
        }
    }
}

// MARK: - The line of a voice

/// How the reeds of a voice stand across the foot of a page.
///
/// A `ReedLine` is drawn small in the list. Here the same line is drawn many
/// times larger, so its reeds are as strong as they are tall.
struct LineMeasure: Equatable {
    static let height: CGFloat = 92
    /// Room after the last reed, which bends that way.
    static let tail: CGFloat = 24
    /// Between two reeds before the line is made larger: at this distance they
    /// are as thick for their gap as in the design.
    private static let gap: CGFloat = 3.9
    /// Reeds closer than this are no longer told apart.
    private static let closest: CGFloat = 5
    /// Reeds in the line of a recording, which goes across the page however
    /// long the recording is.
    static let across = 170

    let count: Int
    let scale: CGFloat
    let width: CGFloat

    /// A few seconds are a short line and not a wide one of thick reeds, so
    /// there is a widest gap as well.
    init(parts: Int, room: CGFloat, fills: Bool) {
        let room = max(1, room)
        count = max(1, min(parts, max(ReedLine.short, Int(room / Self.closest))))
        let gap = min(fills ? 14 : 9, room / CGFloat(count))
        scale = gap / Self.gap
        width = gap * CGFloat(count)
    }

    func line(of wind: [UInt8]) -> ReedLine {
        ReedLine(
            wind: wind, room: (Double(count) + 0.5) * Double(Self.gap),
            height: Double(Self.height / scale), gap: Double(Self.gap)
        )
    }
}

/// Where the voice is while it plays.
enum VoicePlace {
    /// The part that has been heard, 0 to 1. `nil` at rest: before the start
    /// and after the end the line is whole.
    static func heard(_ position: TimeInterval, of length: TimeInterval, isPlaying: Bool) -> Double? {
        guard length > 0, isPlaying || (position > 0 && position < length - 0.05) else { return nil }
        return min(1, max(0, position / length))
    }

    /// What the clock shows: how long it is, and from the start of it where
    /// it is.
    static func clock(_ position: TimeInterval, of length: TimeInterval, isPlaying: Bool) -> TimeInterval {
        heard(position, of: length, isPlaying: isPlaying) == nil ? length : min(position, length)
    }

    /// The part of the line under a hand. Where reading begins at the right, so
    /// does the line.
    static func share(at x: CGFloat, of width: CGFloat, isMirrored: Bool) -> Double {
        guard width > 0 else { return 0 }
        let along = isMirrored ? width - x : x
        return Double(min(1, max(0, along / width)))
    }

    /// Pictures a second while it plays: enough that a gust never jumps from
    /// one reed to the next, and few where an hour goes by.
    static func pictures(reeds: Int, length: TimeInterval) -> Int {
        guard length > 0 else { return 0 }
        return Int(min(30, max(4, Double(reeds) / length * 12)))
    }
}

/// Why a voice cannot be heard.
enum VoiceTrouble: Equatable {
    /// There is nothing to play any more.
    case gone
    /// The sound is there and this Mac could not play it just now.
    case silent

    static func of(hasFailed: Bool, length: TimeInterval, hasFilm: Bool) -> VoiceTrouble? {
        guard hasFailed, !hasFilm else { return nil }
        return length > 0 ? .silent : .gone
    }

    var title: String {
        switch self {
        case .gone: L10n.mac("Audio unavailable")
        case .silent: L10n.mac("The sound could not be played.")
        }
    }
}

/// How loud each part of a recording was, from the peaks that were written
/// while it was made: its sound does not have to be read for that.
enum PeakWind {
    /// `peaks` holds 0 to 1 for every tenth of a second, for each side of the
    /// conversation. The result is what `ReedLine` takes: half decibels below
    /// the loudest a file can hold.
    static func wind(of peaks: [[Float]], parts: Int) -> [UInt8] {
        let count = peaks.map(\.count).min() ?? 0
        let parts = min(parts, count)
        guard parts > 0 else { return [] }
        return (0..<parts).map { part in
            let from = part * count / parts
            let to = (part + 1) * count / parts
            var power = 0.0
            for at in from..<to {
                let loudest = peaks.reduce(Float(0)) { max($0, $1[at]) }
                power += Double(loudest * loudest)
            }
            power /= Double(to - from)
            guard power > 0 else { return 255 }
            return UInt8(min(255, max(0, (-20 * log10(power) + 0.5).rounded(.down))))
        }
    }
}

// MARK: - Deleting

enum SaidDelete {
    /// What the button says: a dictation is gone, a recording can come back
    /// from the Trash.
    static func title(dictations: Int, of all: Int) -> String {
        if dictations == all {
            return all == 1 ? L10n.tr("Delete this dictation") : L10n.tr("Delete selected dictations")
        }
        if dictations == 0 {
            return all == 1 ? L10n.tr("Move recording to Trash") : L10n.tr("Move selected recordings to Trash")
        }
        return L10n.tr("Delete selected items")
    }
}

// MARK: - While its words are written

/// What a recording says while its words are still coming.
struct WordsOnTheWay: Equatable {
    let title: String
    /// 0 to 1, where it is known.
    var share: Double?
    /// Writing stopped by itself. The person starts it again.
    var canGoOn = false

    /// `delay` is for the recording that was just made, `activity` for files.
    static func of(
        _ id: UUID, transcribing: UUID?, delay: LiveDelay?, activity: RecordingImporter.Activity, isDictating: Bool
    ) -> WordsOnTheWay? {
        if transcribing == id {
            guard let delay else { return WordsOnTheWay(title: RecordingsPlaceholder.stillTranscribing.title) }
            return WordsOnTheWay(title: delay.title, canGoOn: delay == .stopped)
        }
        return RecordingsPlaceholder.importLine(for: id, activity: activity, isDictating: isDictating).map {
            WordsOnTheWay(title: $0, share: activity.transcribing == id ? activity.fraction : nil)
        }
    }
}

/// Keeps what was made of something until that something changes: a page is
/// drawn far more often than its words change.
@MainActor
final class Kept<Source: Equatable, Made> {
    private var last: (source: Source, made: Made)?

    func of(_ source: Source, _ make: (Source) -> Made) -> Made {
        if let last, last.source == source { return last.made }
        let made = make(source)
        last = (source, made)
        return made
    }
}
