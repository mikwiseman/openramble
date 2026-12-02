import SwiftUI

/// The iPhone's typographic, spatial, and brand vocabulary on top of `GlassTokens`.
///
/// The person's words are set in New York, the system serif, at regular weight;
/// the instrument's controls speak in optically calibrated SF Pro and tabular SF Mono.
/// One colour has one meaning across OpenRamble: red is recording and nothing else.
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
    /// Success / confirmation.
    static let success = Color(red: 0.204, green: 0.780, blue: 0.349)

    /// The page's side margin.
    static let margin: CGFloat = 24
    /// Air between two takes.
    static let takeSpacing: CGFloat = 28
    /// Line spacing for words, so a paragraph reads like a page and not a form.
    static let leading: CGFloat = 5.5

    /// The record button, and the two smaller pieces of glass beside it.
    static let recordSize: CGFloat = 84
    static let sideSize: CGFloat = 54

    /// Elevated card background matching macOS's architectural calm.
    static func card(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.135, green: 0.135, blue: 0.146)
            : Color(.secondarySystemGroupedBackground)
    }

    static func recessed(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.06)
            : Color.black.opacity(0.04)
    }

    static func hairline(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast {
            return scheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(0.32)
        }
        return scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.075)
    }
}

/// OpenRamble's crisp geometric triangle-and-waveform emblem.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let apex = CGPoint(x: w * 0.5, y: h * 0.10)
            let bottomLeft = CGPoint(x: w * 0.05, y: h * 0.88)
            let bottomRight = CGPoint(x: w * 0.95, y: h * 0.88)

            var triangle = Path()
            triangle.move(to: apex)
            triangle.addLine(to: bottomRight)
            triangle.addLine(to: bottomLeft)
            triangle.closeSubpath()

            context.drawLayer { layer in
                layer.fill(triangle, with: .foreground)

                layer.blendMode = .destinationOut
                let heights: [CGFloat] = size <= 30
                    ? [0.16, 0.28, 0.35, 0.23, 0.39, 0.45, 0.18]
                    : [0.14, 0.26, 0.34, 0.27, 0.20, 0.36, 0.44, 0.37, 0.16]
                let barCount = CGFloat(heights.count)
                let span = w * 0.68
                let startX = (w - span) / 2
                let step = span / barCount
                let barWidth = step * 0.58
                let baseY = h * 0.835

                for (index, ratio) in heights.enumerated() {
                    let barHeight = max(barWidth, h * ratio)
                    let x = startX + CGFloat(index) * step + (step - barWidth) / 2
                    let rect = CGRect(x: x, y: baseY - barHeight, width: barWidth, height: barHeight)
                    layer.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(.white))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Take {
    /// "9:41 PM · 0:12"
    var caption: String {
        let time = recordedAt.formatted(date: .omitted, time: .shortened)
        return duration > 0 ? "\(time)  ·  \(Self.clock(duration))" : time
    }

    var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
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
