import DictationCore
import SwiftUI

// The one sign of a take, in its three states. The grass moves only while Ramble listens, because
// there it shows the voice. Writing is three dots, and a pause is a pause.

/// The grass of a take, every blade whole. Loud voices bend it far beyond the field, and it stands
/// on the lower edge of its drawing, so it gets room at its sides and is lifted to the middle.
struct GrassSign: View {
    let motion: ReedMotion
    var field = DictationOverlaySize.normal.reeds
    let ink: Color
    let level: @MainActor () -> Double

    var body: some View {
        ReedsView(motion: motion, phase: .listening, ink: ink, sides: field.sides, zoom: field.zoom, level: level)
            .frame(width: field.width, height: field.size.height)
            .offset(y: -field.lift)
    }
}

/// What happens in a take, as one line that keeps its width: getting ready, listening and writing
/// change in place. Only a pause and a take with the key let go need more, for the key that goes
/// on and the one that finishes.
struct TakeLine: View {
    let content: OverlayContent
    /// The dictation key.
    let key: String
    let isKeyDown: Bool
    let motion: ReedMotion
    let level: @MainActor () -> Double

    /// Between a sign and its word.
    private static let gap: CGFloat = 12
    /// The room beside the grass is free most of the time. Before it none is needed, and after it
    /// most of it counts as the gap.
    private static let bend: CGFloat = 6
    private static let fade = Animation.easeOut(duration: Bauspiel.Motion.Seconds.crossFade)

    var body: some View {
        ZStack {
            room.hidden()
            switch content.reeds {
            case .listening: listens.transition(.opacity)
            case .writing: writes.transition(.opacity)
            case .paused: pauses.transition(.opacity)
            case .resting: EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .frame(minWidth: DictationOverlaySize.normal.leastWidth, minHeight: Bauspiel.Size.capsuleHeight)
        .animation(Self.fade, value: content.reeds)
        .animation(Self.fade, value: content.title)
        .accessibilityHidden(true)
    }

    /// As wide as the longest of the three in this language.
    private var room: some View {
        ZStack {
            HStack(spacing: Self.gap) {
                Color.clear.frame(width: DictationOverlaySize.normal.reeds.size.width + Self.bend, height: 1)
                word(L10n.tr("Listening"))
            }
            HStack(spacing: Self.gap) {
                Color.clear.frame(width: WritingDots.size.width, height: 1)
                ZStack {
                    word(L10n.mac("Writing"))
                    word(L10n.tr("Getting ready"))
                }
            }
        }
    }

    /// The way out stands beside the grass in place of the word: who let go of the key knows that
    /// Ramble listens, and not how it ends.
    private var listens: some View {
        let sides = DictationOverlaySize.normal.reeds.sides
        return HStack(spacing: Self.gap) {
            GrassSign(
                motion: motion, ink: content.hearsYou ? Bauspiel.Palette.live : Bauspiel.Palette.ink, level: level
            )
            .padding(.leading, -sides)
            .padding(.trailing, Self.bend - sides)
            if content.showsKeyCap {
                if let time = content.elapsedTimer { clock(time) }
                KeyHint(sentence: L10n.mac("%@ to finish"), key: key, isPressed: isKeyDown)
            } else {
                // A long take shows its time where the word was.
                ZStack(alignment: .leading) {
                    word(content.title ?? L10n.tr("Listening"))
                        .opacity(content.title == nil || content.elapsedTimer != nil ? 0 : 1)
                    if let time = content.elapsedTimer { clock(time) }
                }
            }
        }
    }

    /// The word comes later than the dots, and its room is there from the start.
    private var writes: some View {
        HStack(spacing: Self.gap) {
            WritingDots()
                .frame(width: WritingDots.size.width, height: WritingDots.size.height)
            word(content.title ?? L10n.mac("Writing"))
                .opacity(content.title == nil ? 0 : 1)
        }
    }

    private var pauses: some View {
        HStack(spacing: Self.gap) {
            PauseBars()
            word(content.title ?? L10n.tr("Paused"))
            if let resumeKey = content.resumeKey {
                KeyHint(sentence: L10n.mac("%@ to go on"), key: resumeKey)
            }
        }
    }

    private func word(_ text: String) -> some View {
        LabelText(text, role: Bauspiel.Typography.labelCompact)
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(1)
            .fixedSize()
    }

    private func clock(_ time: String) -> some View {
        Text(verbatim: time)
            .bauspiel(Bauspiel.Typography.timer)
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(1)
            .fixedSize()
    }
}

/// "Listening", on a page where the small window isn't: the same picture as in it. It says something
/// and isn't pressed, so it lies on the page and is no glass.
struct ListeningSign: View {
    /// The microphone is open, which is the one thing that is red.
    let isHearing: Bool
    /// How loud it is now, 0 to 1.
    let level: @MainActor () -> Double
    @State private var reeds = ReedMotion(size: .capsule, seed: 3)
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let outline = GlassShape.capsule.outline
        let content = OverlayContent(
            title: L10n.tr("Listening"), mark: isHearing ? .recording : .starting, accessibilityLabel: L10n.tr("Listening")
        )
        TakeLine(content: content, key: "", isKeyDown: false, motion: reeds, level: level)
            .fixedSize()
            .background(Bauspiel.Palette.well, in: outline)
            .overlay {
                if contrast == .increased {
                    outline.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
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
