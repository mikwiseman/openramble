import SwiftUI

/// A line out of which the wind takes the words that nobody wanted: first they
/// fly off, then the others move together. This is how Ramble shows Voice Lock
/// and a change of mind. With Reduce Motion the words only fade.
struct WindWords: View {
    let line: WindLine
    let isBlown: Bool
    var role = WindowType.words
    /// A line under the words that stand there only in the end.
    var marksNew = false

    @State private var hasFlown: Bool
    @State private var isClosed: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction

    init(line: WindLine, isBlown: Bool, role: WindowType.Role = WindowType.words, marksNew: Bool = false) {
        self.line = line
        self.isBlown = isBlown
        self.role = role
        self.marksNew = marksNew
        // Whoever comes later finds the line as it is, and not the wind.
        _hasFlown = State(initialValue: isBlown)
        _isClosed = State(initialValue: isBlown)
    }

    private struct Part: Identifiable {
        let id: Int
        let word: WindLine.Word
        /// Among those that fly.
        let turn: Int
    }

    private var parts: [Part] {
        var turn = 0
        return line.words.enumerated().compactMap { at, word in
            defer { if word.fate == .goes { turn += 1 } }
            guard word.fate != (isClosed ? .goes : .comes) else { return nil }
            return Part(id: at, word: word, turn: turn)
        }
    }

    var body: some View {
        FlowRow(spacing: role.size * 0.26, lineSpacing: 0) {
            ForEach(parts) { part in
                Text(verbatim: part.word.text)
                    .written(role, part.word.fate == .goes ? Bauspiel.Palette.caption : Bauspiel.Palette.ink)
                    .underline(marksNew && part.word.fate == .comes)
                    .lineLimit(1)
                    .frame(minHeight: role.lineHeight)
                    .modifier(TakenByTheWind(
                        isAway: hasFlown && part.word.fate == .goes, turn: part.turn,
                        still: still, isMirrored: direction == .rightToLeft
                    ))
                    .transition(.opacity)
            }
        }
        .task(id: isBlown) { await blow() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: isBlown ? line.after : line.before))
        // Who can't see the line under them hears them once more.
        .accessibilityValue(Text(verbatim: marksNew && isBlown ? line.arrivals : ""))
    }

    private func blow() async {
        guard isBlown else {
            guard hasFlown || isClosed else { return }
            withAnimation(still ? nil : Bauspiel.Motion.move) {
                isClosed = false
                hasFlown = false
            }
            return
        }
        guard !isClosed else { return }
        hasFlown = true
        let last = line.words.count { $0.fate == .goes } - 1
        try? await Task.sleep(for: .seconds(TakenByTheWind.duration(of: max(0, last), still: still) + 0.02))
        guard !Task.isCancelled else { return }
        withAnimation(still ? nil : Bauspiel.Motion.move) { isClosed = true }
    }
}

/// One word on its way out: a little lift, and off with the wind, the way the
/// line is read.
private struct TakenByTheWind: ViewModifier {
    let isAway: Bool
    let turn: Int
    let still: Bool
    let isMirrored: Bool

    private static let flight = 0.62

    /// Until the word of this turn is gone. A long line does not take longer.
    static func duration(of turn: Int, still: Bool) -> Double { still ? 0.3 : delay(of: turn) + flight }
    private static func delay(of turn: Int) -> Double { Double(min(turn, 12)) * 0.038 }

    func body(content: Content) -> some View {
        let flies = isAway && !still
        let along: CGFloat = isMirrored ? -1 : 1
        content
            .rotationEffect(.degrees(flies ? Double(along) * Double(18 + turn % 2 * 26) : 0))
            .offset(
                x: flies ? along * CGFloat(220 + min(turn, 12) * 18) : 0,
                y: flies ? -CGFloat(70 + turn % 3 * 26) : 0
            )
            .opacity(isAway ? 0 : 1)
            .animation(
                still ? .easeOut(duration: 0.3)
                    : .timingCurve(0.5, 0, 0.75, 0.4, duration: Self.flight).delay(Self.delay(of: turn)),
                value: isAway
            )
    }
}

/// Everything that the microphone heard, or only the person. Looks like the
/// choice in Settings and is not it: here it changes what is shown.
struct WhoseWords: View {
    let isOnlyMe: Bool
    let choose: (Bool) -> Void

    var body: some View {
        TextTabs(
            name: Setting.whoIsHeard.title,
            options: [HearsChoice.everyone, .onlyMe],
            choice: isOnlyMe ? .onlyMe : .everyone,
            title: { $0.title() },
            choose: { choose($0.isOnlyMe) }
        )
    }
}

/// The person's own voice in the café. First everything stands there that the
/// microphone heard, and after a moment the wind takes what others said.
struct CafeWords: View {
    let visit: CafeVisit
    /// The wind rises.
    var blow: () -> Void = {}

    @State private var isOnlyMe = false
    @Environment(\.windowShape) private var shape

    /// So long the whole mess stands there.
    static let look = 1.8

    var body: some View {
        let line = WindLine(heard: visit.without, written: visit.withVoice)
        VStack(alignment: .leading, spacing: 14) {
            WindWords(
                line: line, isBlown: isOnlyMe || line.isCalm || line.before.isEmpty,
                role: shape.isNarrow ? WindowType.wordsLong : WindowType.words
            )
            if line.before.isEmpty, let other = visit.other {
                Text(other.title).written(WindowType.small, Bauspiel.Palette.caption)
            } else if !line.isCalm {
                WhoseWords(isOnlyMe: isOnlyMe, choose: turn)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 760, alignment: .leading)
        .task {
            guard !line.isCalm, !line.before.isEmpty else { return }
            try? await Task.sleep(for: .seconds(Self.look))
            if !Task.isCancelled { turn(true) }
        }
    }

    private func turn(_ onlyMe: Bool) {
        guard onlyMe != isOnlyMe else { return }
        isOnlyMe = onlyMe
        if onlyMe { blow() }
    }
}
