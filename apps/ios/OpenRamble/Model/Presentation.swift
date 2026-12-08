import Foundation

// Pure rules the screens read. Nothing here draws, reads a clock or touches
// the disk: times and amounts go in, words and sizes come out.

extension Take {
    /// "12:51 · 6 s": the time first, then how long the take is.
    var meta: String {
        let time = recordedAt.formatted(date: .omitted, time: .shortened)
        let length = Self.length(duration)
        return length.isEmpty ? time : "\(time) · \(length)"
    }

    var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// "6 s", "1 min 12 s", "1 h 2 min". Empty under half a second.
    static func length(_ seconds: TimeInterval) -> String {
        guard seconds >= 0.5 else { return "" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        if total < 3600 {
            let minutes = total / 60, rest = total % 60
            return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
        }
        let hours = total / 3600, minutes = total / 60 % 60
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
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
        switch text.count {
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
    func left(total: Int64, at now: TimeInterval) -> String? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 3 else { return nil }
        let rate = Double(last.bytes - first.bytes) / (last.time - first.time)
        guard rate > 0 else { return nil }
        let seconds = Double(max(0, total - last.bytes)) / rate
        if seconds < 60 { return "less than a minute left" }
        return "about \(Int((seconds / 60).rounded())) min left"
    }

    /// "213 of 486 MB"
    static func sizes(received: Int64, total: Int64) -> String {
        "\(received / 1_000_000) of \(size(total))"
    }

    /// "486 MB"
    static func size(_ bytes: Int64) -> String {
        "\(Int((Double(bytes) / 1_000_000).rounded())) MB"
    }
}
