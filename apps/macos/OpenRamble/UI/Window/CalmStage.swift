import SwiftUI

// One thing at a time, for the first run, for everything that can be tried and for the lesson of
// the voice. What it is about stands in the middle. What can be pressed stands at the foot, at the
// same place on every page, so that nobody looks for the way on.

enum StageSize {
    /// Nothing in the middle is wider.
    static let width: CGFloat = 620
    /// Two sentences that explain, so that no word or two are left alone in the second line.
    static let lead: CGFloat = 440
    /// What is read aloud, in the lesson of the voice.
    static let lesson: CGFloat = 560
    static let main: CGFloat = 48
    /// "Next", "Start" and "Done" are the same button, so they are as wide.
    static let mainWords: CGFloat = 104
    /// Under the buttons.
    static let foot: CGFloat = 20
    /// Over the middle and under it: there what scrolls fades, so nothing at rest stands in it.
    static let fadeOver: CGFloat = 12
    static let fadeUnder: CGFloat = 24
}

struct CalmStage<Head: View, Middle: View, Foot: View>: View {
    var width = StageSize.width
    @ViewBuilder let head: () -> Head
    @ViewBuilder let middle: () -> Middle
    @ViewBuilder let foot: () -> Foot
    @Environment(\.windowShape) private var shape

    var body: some View {
        VStack(spacing: 0) {
            ZStack(content: head)
                .frame(maxWidth: .infinity, minHeight: WindowSize.pill)
                .padding(.top, WindowSize.bar)
                .padding(.bottom, 18)
            GeometryReader { room in
                ScrollView {
                    VStack(spacing: 14, content: middle)
                        .frame(maxWidth: width)
                        .padding(.horizontal, shape.side)
                        .padding(.top, StageSize.fadeOver)
                        .padding(.bottom, StageSize.fadeUnder)
                        .frame(maxWidth: .infinity, minHeight: room.size.height)
                        // Glass is for what floats at the foot. What scrolls and fades lies flat.
                        .environment(\.pillsLieFlat, true)
                }
                .scrollBounceBehavior(.basedOnSize)
                // A row can end right at the edge, and then nothing else tells that there are more.
                .scrollIndicatorsFlash(onAppear: true)
                .fadesAtItsEnds(over: StageSize.fadeOver, under: StageSize.fadeUnder)
            }
            foot()
        }
    }
}

/// Words in the middle of a page whose lines are as even as they go: as narrow as they stand without
/// a line more, so that in no language a word or two are left alone in the last one.
struct EvenLines: Layout {
    /// No line is wider, however much room there is.
    var widest = CGFloat.infinity

    /// `height` is how high the words are at a width.
    static func width(in widest: CGFloat, ofOneLine line: CGFloat, height: (CGFloat) -> CGFloat) -> CGFloat {
        guard line > widest else { return widest }
        let least = height(widest)
        // More than one line fills more than half of the room.
        var tooNarrow = widest / 2, enough = widest
        while enough - tooNarrow > 2 {
            let middle = ((tooNarrow + enough) / 2).rounded()
            if height(middle) > least + 1 { tooNarrow = middle } else { enough = middle }
        }
        return enough
    }

    private func offer(_ words: LayoutSubview, in room: ProposedViewSize) -> ProposedViewSize {
        let width = Self.width(
            in: min(widest, room.width ?? .infinity), ofOneLine: words.sizeThatFits(.unspecified).width
        ) { words.sizeThatFits(ProposedViewSize(width: $0, height: nil)).height }
        return ProposedViewSize(width: width, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let words = subviews.first else { return .zero }
        return words.sizeThatFits(offer(words, in: proposal))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let words = subviews.first else { return }
        words.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: offer(words, in: proposal))
    }
}

extension String {
    /// For words that break into lines: a number, a word of one or two letters and the first word of
    /// a sentence stay with the next word, so that no line ends with one of them.
    var withShortWordsHeld: String {
        /// The last sign of a word, inside of a closing quotation mark.
        func end(_ word: String) -> Character? { word.last { !"”“\"»’".contains($0) } }
        let words = components(separatedBy: " ")
        return words.indices.dropFirst().reduce(words[0]) { held, at in
            let word = words[at - 1]
            let goesOn = end(word).map { $0.isLetter || $0.isNumber } ?? false
            let isFirst = at > 1 && end(words[at - 2]).map { ".!?…".contains($0) } ?? false
            let isShort = word.filter { $0.isLetter || $0.isNumber }.count < 3 || word.allSatisfy(\.isNumber)
            return held + (goesOn && (isFirst || isShort) ? "\u{00A0}" : " ") + words[at]
        }
    }
}

/// The one way on, and under it whatever else can be done here. Without a way on its place
/// stays free: "Not now" is where it was, and nobody presses it for "Next".
struct StageFoot<Main: View, Rest: View>: View {
    @ViewBuilder let main: () -> Main
    @ViewBuilder let rest: () -> Rest
    @Environment(\.windowShape) private var shape

    var body: some View {
        VStack(spacing: 6) {
            ZStack(content: main)
                .frame(maxWidth: .infinity)
                .frame(height: StageSize.main)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4, content: rest)
                VStack(spacing: 2, content: rest)
            }
            .frame(minHeight: WindowSize.pill)
        }
        .padding(.horizontal, shape.side)
        .padding(.top, 12)
        .padding(.bottom, StageSize.foot)
    }
}

/// The one button of a stage. Return presses it, unless `key` says otherwise.
struct StageButton: View {
    let title: String
    let key: KeyboardShortcut?
    let act: () -> Void

    init(_ title: String, key: KeyboardShortcut? = .defaultAction, act: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.act = act
    }

    var body: some View {
        Button(action: act) { Text(title).frame(minWidth: StageSize.mainWords) }
            .buttonStyle(.pill(.ink, height: StageSize.main))
            .keyboardShortcut(key)
    }
}

/// The way out of a page that is there for one thing, in the corner where no words stand.
struct StageClose: View {
    let key: KeyboardShortcut?
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(.pill(.soft, round: true))
        .keyboardShortcut(key)
        .help(L10n.mac("Close"))
        .accessibilityLabel(L10n.mac("Close"))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 24)
    }
}

extension View {
    /// What scrolls goes away before its edge. On glass there is no paper to fade into, so the
    /// words themselves do. What lies in it must be flat: glass under a mask loses what is behind it.
    func fadesAtItsEnds(over: CGFloat, under: CGFloat) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: over)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: under)
            }
        }
    }

    /// A sheet over the window. The system gives it its ground, so its buttons lie flat on it.
    func calmSheet(width: CGFloat) -> some View {
        padding(24)
            .frame(width: width, alignment: .leading)
            .environment(\.pillsLieFlat, true)
            .tint(Bauspiel.Palette.ink)
    }
}
