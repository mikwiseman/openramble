import DictationCore
import SwiftUI

// The one sign of a take, in its three states. The grass moves only while Ramble listens, because
// there it shows the voice. Writing is three dots, and a pause is a pause.

/// "Listening", on a page where the small window isn't: the same picture as in it.
struct ListeningSign: View {
    /// The microphone is open, which is the one thing that is red.
    let isHearing: Bool
    /// How loud it is now, 0 to 1.
    let level: @MainActor () -> Double
    @State private var reeds = ReedMotion(size: .capsule, seed: 3)

    var body: some View {
        // Drawn with an inner edge, the continuous one has a stroke too many at each end.
        let outline = Capsule(style: .circular)
        HStack(spacing: 12) {
            ReedsView(
                motion: reeds, phase: .listening, ink: isHearing ? Bauspiel.Palette.live : Bauspiel.Palette.ink,
                level: level
            )
            .frame(width: ReedsView.small.width, height: ReedsView.small.height)
            LabelText(L10n.tr("Listening"), role: Bauspiel.Typography.labelCompact)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: Bauspiel.Size.capsuleHeight)
        .background(Bauspiel.Palette.raised, in: outline)
        .overlay { outline.strokeBorder(Bauspiel.Palette.divider, lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Listening"))
    }
}

/// Ramble writes. Three dots that all stand there at every moment, and a soft light goes over
/// them. Without motion they only stand.
struct WritingDots: View {
    static let size = CGSize(width: 30, height: 28)

    var dot = 6.0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        FieldSurface(ink: Bauspiel.Palette.ink) { [still] in
            still ? 0 : 30
        } picture: { [still, dot] width, height, time in
            DotsDrawing(size: CGSize(width: width, height: height), dot: dot, time: still ? nil : time)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One moment of the dots as it is painted, off the main thread.
struct DotsDrawing: ReedDrawing {
    /// Seconds from one light over a dot to the next.
    static let turn = 1.2
    /// No dot is ever paler, so that every still picture looks whole.
    static let palest = 0.45

    let size: CGSize
    let dot: Double
    /// Nil where nothing may move.
    let time: TimeInterval?

    /// How dark one of the three is.
    func ink(of index: Int) -> Double {
        guard let time else { return 1 }
        let along = time / Self.turn - Double(index) * 0.18
        return Self.palest + (1 - Self.palest) * (0.5 + 0.5 * cos(along * 2 * .pi))
    }

    func draw(in context: CGContext, paint: ReedField.Paint) {
        let left = Double(size.width) / 2 - dot * 2.5, top = (Double(size.height) - dot) / 2
        for index in 0..<3 {
            let place = CGRect(x: left + Double(index) * dot * 2, y: top, width: dot, height: dot)
            context.setFillColor(paint.ink.faded(to: ink(of: index)))
            context.fillEllipse(in: place)
        }
    }
}

/// Nobody is heard until the key that goes on is pressed.
struct PauseBars: View {
    var height: CGFloat = 14

    var body: some View {
        HStack(spacing: height * 0.3) {
            ForEach(0..<2, id: \.self) { _ in
                Capsule(style: .circular).frame(width: height * 0.28, height: height)
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .accessibilityHidden(true)
    }
}
