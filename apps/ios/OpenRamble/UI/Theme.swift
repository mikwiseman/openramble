import SwiftUI

/// The iPhone's type and colour, on top of the shared `GlassTokens`.
///
/// The person's words are set in New York, the system serif, at regular
/// weight; the app's own words stay in SF. One colour has one meaning across
/// OpenRamble: red is recording and nothing else.
///
/// Ink has a meaning too. Words in full ink are settled: written, or already
/// played. Words in light ink are not yet: still being heard, not yet reached
/// by the playback, or the text around what a search found.
enum Theme {
    /// A take's words in the list, and on the page while they are spoken.
    static let words = Font.system(.title3, design: .serif)
    /// A take's words on its own page.
    static let page = Font.system(.title2, design: .serif)
    /// Headlines: few, large, regular weight.
    static let display = Font.system(.largeTitle, design: .serif)
    /// Times, durations, days.
    static let caption = Font.footnote.monospacedDigit()

    /// Recording, and only recording.
    static let recording = Color(red: 1, green: 0.231, blue: 0.188)

    /// The page's side margin.
    static let margin: CGFloat = 28
    /// Air between two takes.
    static let takeSpacing: CGFloat = 36
    /// Line spacing for words, so a paragraph reads like a page and not a form.
    static let leading: CGFloat = 5

    /// The record button, and the two smaller pieces of glass beside it.
    static let recordSize: CGFloat = 84
    static let sideSize: CGFloat = 54
}

extension Take {
    /// "9:41 PM · 0:12"
    var caption: String {
        let time = recordedAt.formatted(date: .omitted, time: .shortened)
        return duration > 0 ? "\(time)  ·  \(Self.clock(duration))" : time
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

extension AnyTransition {
    /// Words arriving: out of a blur, or a plain fade when the person has
    /// asked for less motion. Main actor, as the iOS 26 SDK makes the
    /// transitions it is built from.
    @MainActor
    static func arriving(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }
}
