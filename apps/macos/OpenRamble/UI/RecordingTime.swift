import DictationCore
import Foundation

/// Durations and positions as the window shows them and as VoiceOver says
/// them.
///
/// The two forms are kept side by side because they must agree: a scrubber
/// whose label reads "48:12" and whose spoken value says "48 em" has taught
/// a blind person to distrust the label.
enum RecordingTime {
    /// `m:ss` under an hour, `h:mm:ss` from then on. Negative reads as zero.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// The same value in words: "48 minutes 12 seconds". The system writes
    /// it, so every language gets its own plural forms and its own joining.
    static func spoken(_ seconds: TimeInterval, language: AppLanguage = L10n.shared.language) -> String {
        words(Int(max(0, seconds).rounded()), in: [.hours, .minutes, .seconds], language: language)
    }

    /// A count of seconds alone, however many: "75 seconds".
    static func spokenSeconds(_ seconds: TimeInterval, language: AppLanguage = L10n.shared.language) -> String {
        words(Int(max(0, seconds).rounded()), in: [.seconds], language: language)
    }

    private static func words(_ seconds: Int, in units: Set<Duration.UnitsFormatStyle.Unit>, language: AppLanguage) -> String {
        Duration.seconds(seconds).formatted(
            .units(allowed: units, width: .wide, zeroValueUnits: .hide).locale(language.locale)
        )
    }

    /// For a header: whole minutes once past one, seconds before that.
    /// Floored like `clock`, so the two never disagree about the same file.
    static func brief(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return L10n.tr("%@ s", String(describing: total)) }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        if hours > 0 { return minutes > 0 ? L10n.tr("%@ h %@ min", String(describing: hours), String(describing: minutes)) : L10n.tr("%@ h", String(describing: hours)) }
        return L10n.tr("%@ min", String(describing: minutes))
    }

    /// What a recording is called: the person's own name for it, or when it was.
    static func title(of recording: MeetingRecordingMetadata) -> String {
        recording.title ?? moment(recording.startedAt)
    }

    /// The name of a recording that was given none.
    static func moment(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale)).withSpacesInSight
    }

    /// The line under the name: when it was, unless the name says so, and how
    /// long it is.
    static func line(for recording: MeetingRecordingMetadata) -> String {
        let length = brief(recording.duration)
        guard recording.title != nil else { return length }
        return recording.startedAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: L10n.shared.language.locale))
            .withSpacesInSight + " · " + length
    }
}

extension String {
    /// The system sets a narrow space before AM and inside a large number. Onest has none, and
    /// the two sides would touch.
    var withSpacesInSight: String { replacingOccurrences(of: "\u{202F}", with: "\u{00A0}") }
}
