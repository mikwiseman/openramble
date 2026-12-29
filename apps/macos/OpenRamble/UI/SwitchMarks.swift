import SwiftUI

// The two switches as signs no larger than a word: the pictures of Home, seen from far away.
// The menu bar has names, Home has pictures, and here is room for neither.

extension SwitchMark {
    /// "“Only me” is on."
    var sentence: String {
        isOn ? L10n.mac("“%@” is on.", one.title()) : L10n.mac("“%@” is off.", one.title())
    }
}

/// Both beside each other at the end of the listening window. On, a mark is filled; off, it is
/// only drawn. The block tells them where the pointer is, because it takes no other clicks.
struct SwitchMarks: View {
    static let size = CGSize(width: 38, height: 28)

    let switches: [SwitchMark]
    let pointed: MainSwitch?
    /// It says its name and comes a little closer.
    let introduced: MainSwitch?
    let place: @MainActor (MainSwitch, CGRect) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 4) {
            ForEach(switches, id: \.one) { mark in
                SwitchSign(mark: mark, isPointed: pointed == mark.one)
                    .scaleEffect(introduced == mark.one ? 1.12 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place(mark.one, $0) }
            }
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: switches)
        .animation(still ? nil : Bauspiel.Motion.quick, value: pointed)
        .animation(still ? nil : Bauspiel.Motion.move, value: introduced)
        .accessibilityHidden(true)
    }
}

/// One of them, as it stands beside "Listening" and wherever else somebody meets it.
struct SwitchSign: View {
    /// Plain half circles. Apple's softer ends are longer than a mark this short, and a line
    /// along them came apart on both sides.
    private static let outline = Capsule(style: .circular)

    let mark: SwitchMark
    var isPointed = false

    var body: some View {
        SwitchGlyph(mark: mark, ink: mark.isOn ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
            .opacity(mark.isOn || isPointed ? 1 : 0.6)
            .frame(width: SwitchMarks.size.width, height: SwitchMarks.size.height)
            .background(mark.isOn ? Bauspiel.Palette.ink : .clear, in: Self.outline)
            .overlay {
                Self.outline.strokeBorder(
                    isPointed ? Bauspiel.Palette.ink : Bauspiel.Palette.divider, lineWidth: mark.isOn ? 0 : 1
                )
            }
    }
}

/// What a lesson brought, at the end of its page: the sign that stands beside "Listening" from
/// now on, that it is on, and the way back.
struct SwitchIsOn: View {
    let one: MainSwitch

    var body: some View {
        let mark = SwitchMark(one: one, isOn: true)
        HStack(spacing: 14) {
            SwitchSign(mark: mark)
            VStack(alignment: .leading, spacing: 1) {
                Text(mark.sentence).written(WindowType.text)
                Text(one.howToTurnOff()).written(WindowType.small, Bauspiel.Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Listening", or in its place the name of the mark under the pointer or of a new one. The
/// place is as wide as the widest of them all the time, so that no mark moves away from who
/// comes to it.
struct SwitchNames: View {
    let title: String
    let switches: [SwitchMark]
    let named: MainSwitch?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        OnePlace {
            word(title, isShown: !switches.contains { $0.one == named })
            ForEach(switches, id: \.one) { word($0.one.title(), isShown: named == $0.one) }
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: named)
    }

    private func word(_ words: String, isShown: Bool) -> some View {
        LabelText(words, role: Bauspiel.Typography.labelCompact)
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(2)
            .opacity(isShown ? 1 : 0)
    }
}

/// Words that take turns. The first is on one line, and a longer one breaks into two rather
/// than making room for itself.
struct OnePlace: Layout {
    static let most: CGFloat = 104

    private func proposal(_ subviews: Subviews) -> ProposedViewSize {
        ProposedViewSize(width: max(Self.most, subviews.first?.sizeThatFits(.unspecified).width ?? 0), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let room = self.proposal(subviews)
        return subviews.map { $0.sizeThatFits(room) }.reduce(.zero) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = self.proposal(subviews)
        for word in subviews {
            word.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: room)
        }
    }
}

/// One of the two, drawn with the strokes of its picture. It changes as its picture does: the
/// others lie down, or the mouth opens.
struct SwitchGlyph: View {
    static let size = CGSize(width: 26, height: 20)

    let mark: SwitchMark
    var ink = Bauspiel.Palette.ink
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let on = mark.isOn ? 1.0 : 0
        ZStack {
            strokes(.own, on)
            strokes(.others, on).opacity(mark.isOn ? 0.6 : 1)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(still ? nil : Bauspiel.Motion.move, value: mark.isOn)
        .accessibilityHidden(true)
    }

    private func strokes(_ part: SwitchStrokes.Part, _ on: Double) -> some View {
        SwitchStrokes(one: mark.one, part: part, on: on)
            .stroke(ink, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
    }
}

/// `on` goes from 0 to 1 when the switch does.
struct SwitchStrokes: Shape {
    enum Part { case own, others }

    let one: MainSwitch
    let part: Part
    var on: Double

    var animatableData: Double {
        get { on }
        set { on = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch one {
        case .onlyMe: voices(in: rect, &path)
        case .lips: if part == .own { mouth(in: rect, &path) }
        }
        return path
    }

    /// Five voices as high as each other. On, one stands and the others lie down.
    private func voices(in rect: CGRect, _ path: inout Path) {
        let heights = [0.62, 0.8, 1, 0.72, 0.55]
        let step = rect.width / 6
        for (index, height) in heights.enumerated() where (index == 2) == (part == .own) {
            let share = index == 2 ? mix(0.8, 1, on) : mix(height * 0.8, 0.24, on)
            let tall = max(3, rect.height * share - 2)
            let foot = rect.maxY - 1
            let x = rect.minX + step * CGFloat(index + 1), lean = tall * 0.16
            path.move(to: CGPoint(x: x - lean / 2, y: foot))
            path.addQuadCurve(
                to: CGPoint(x: x + lean, y: foot - tall), control: CGPoint(x: x - lean / 2, y: foot - tall * 0.6)
            )
        }
    }

    /// A closed mouth, or one that speaks: the same lips as on Home, with fewer strokes.
    private func mouth(in rect: CGRect, _ path: inout Path) {
        let count = 7
        let half = min(rect.width * 0.46, rect.height * 0.72)
        let wide = half * CGFloat(mix(1, 0.88, on)), middle = rect.minY + rect.height * CGFloat(mix(0.46, 0.4, on))
        for index in 1..<count {
            let along = Double(index) / Double(count) * 2 - 1
            let lips = ReedPicture.lips(at: along, open: 0.62 * on, round: mix(0.1, 0.35, on))
            let x = rect.midX + CGFloat(along) * wide
            func point(_ part: Double) -> CGPoint { CGPoint(x: x, y: middle + CGFloat(part) * half) }
            path.move(to: point(lips.top))
            path.addLine(to: point(lips.upper))
            path.move(to: point(lips.lower))
            path.addLine(to: point(lips.bottom))
        }
    }

    private func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }
}
