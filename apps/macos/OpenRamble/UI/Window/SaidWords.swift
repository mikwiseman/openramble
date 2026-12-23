import AppKit
import CoreText
import DictationCore
import SwiftUI

// Words that were said. A click on one opens what can be done with it: hear it,
// or put it right. While the voice plays, what is still to be heard is paler.

/// What can be done with a word of one text.
struct WordActions {
    /// The text in which a word is counted when it is put right everywhere.
    let whole: () -> String
    /// The sound is there.
    let canHear: Bool
    /// Plays on from the word.
    let hear: (Int) -> Void
    /// Plays the word alone, while it is being put right.
    let replay: (Int) -> Void
    /// The languages it may be in, for telling a word from a mishearing.
    let languages: () -> [String]
    /// Not while the words are still being written: a correction would be
    /// written over. Asked at the click, so the page does not follow the work.
    var canFix: () -> Bool = { true }
    let fix: (WordCorrection) -> Void
}

struct SaidWords: View {
    let text: String
    let role: WindowType.Role
    /// How many words have been heard, while it plays. At rest all of them are
    /// in ink.
    var heard: Int?
    let actions: WordActions
    /// They stand on a page of their own, which can be long: only the lines in
    /// sight are made.
    var isPage = false

    @State private var lines = Kept<String, [SpokenLine]>()
    @State private var breaks = LineBreaks()
    /// How wide the page is, once that is known.
    @State private var width: CGFloat?
    @Environment(\.windowShape) private var shape
    @Environment(\.legibilityWeight) private var weight
    @Environment(\.displayScale) private var scale
    @State private var desk = WordDesk()
    /// The word the arrow keys stand on.
    @State private var cursor: Int?
    @FocusState private var isFocused: Bool

    var body: some View {
        let paragraphs = lines.of(text, SpokenLine.all)
        let count = paragraphs.last { !$0.words.isEmpty }.flatMap { $0.words.last }.map { $0.id + 1 } ?? 0
        let isBroken = isPage && paragraphs.contains { $0.words.count > Self.manyWords }
        let lines = isBroken
            ? breaks.of(paragraphs, in: text, width: (width ?? Self.lastWidth ?? usualWidth) + WordRoom.side(role) * 2, type: type)
            : paragraphs
        let _ = desk.use(actions)
        Group {
            // A dictation of many lines is made only as far as it is read.
            if lines.count > 8 {
                LazyVStack(alignment: .leading, spacing: 0) { rows(lines, areBroken: isBroken) }
            } else {
                VStack(alignment: .leading, spacing: 0) { rows(lines, areBroken: isBroken) }
            }
        }
        // The room at the sides of a word is the space between two words. The
        // first one still stands on the edge of the page.
        .padding(.horizontal, -WordRoom.side(role))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat?.self) { isBroken ? $0.size.width : nil } action: { new in
            guard let new else { return }
            width = new
            Self.lastWidth = new
        }
        .environment(\.layoutDirection, text.runsRightToLeft ? .rightToLeft : .leftToRight)
        .focusable(interactions: .activate)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 8), isShown: isFocused && cursor == nil))
        // One stop for the keyboard, and the arrows go from word to word.
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard count > 0 else { return .ignored }
            let isAhead = (press.key == .rightArrow) != text.runsRightToLeft
            cursor = cursor.map { min(count - 1, max(0, $0 + (isAhead ? 1 : -1))) } ?? 0
            return .handled
        }
        .onKeyPress(.return) {
            guard let cursor, cursor < count else { return .ignored }
            desk.chosen = cursor
            return .handled
        }
        .onChange(of: isFocused) { if !isFocused { cursor = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
    }

    /// A paragraph with more words is made line by line.
    private static let manyWords = 80

    /// The page before this one. The next one is as wide, so its lines are right
    /// at once.
    static var lastWidth: CGFloat?
    /// The page in a large window.
    private var usualWidth: CGFloat { WindowSize.page - shape.side * 2 }

    private var type: LineBreaks.Letters {
        LineBreaks.Letters(
            face: weight == .bold ? Bauspiel.Typography.textFaceBoldText : Bauspiel.Typography.textFace,
            size: role.size, tracking: role.size * role.tracking, scale: scale
        )
    }

    private func rows(_ lines: [SpokenLine], areBroken: Bool) -> some View {
        ForEach(lines) { line in
            let first = line.words.first?.id ?? 0
            SpokenRow(
                line: line,
                role: role,
                // Only the line that is being heard is drawn again.
                heard: heard.map { min(line.words.count, max(0, $0 - first)) },
                cursor: line.words.contains { $0.id == cursor } ? cursor : nil,
                isOneLine: areBroken,
                desk: desk
            )
        }
    }
}

/// Where the lines of a long text end. Found out before its words are views, so
/// that the lines out of sight need not become any.
@MainActor
private final class LineBreaks {
    /// All that the width of a word depends on.
    struct Letters: Equatable {
        let face: String
        let size: CGFloat
        let tracking: CGFloat
        let scale: CGFloat
    }

    private struct Measured: Equatable {
        let text: String
        let letters: Letters
    }

    private struct Broken: Equatable {
        let measured: Measured
        let width: CGFloat
    }

    private let widths = Kept<Measured, [CGFloat]>()
    private let lines = Kept<Broken, [SpokenLine]>()

    func of(_ paragraphs: [SpokenLine], in text: String, width: CGFloat, type: Letters) -> [SpokenLine] {
        let measured = Measured(text: text, letters: type)
        return lines.of(Broken(measured: measured, width: width)) { _ in
            SpokenLine.broken(paragraphs, to: width, widths: widths.of(measured) { _ in Self.widths(paragraphs, type) })
        }
    }

    /// As wide as SwiftUI makes each word, which is up to the next pixel.
    private static func widths(_ paragraphs: [SpokenLine], _ type: Letters) -> [CGFloat] {
        let letters: [NSAttributedString.Key: Any] = [
            .font: OnestCascade.ctFont(type.face, size: type.size), .tracking: type.tracking,
        ]
        let scale = max(1, type.scale)
        var known: [String: CGFloat] = [:]
        return paragraphs.flatMap(\.words).map { word in
            if let width = known[word.text] { return width }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word.text, attributes: letters))
            let own = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let width = (own * scale).rounded(.up) / scale + type.size * WordRoom.share * 2
            known[word.text] = width
            return width
        }
    }
}

private enum WordRoom {
    /// Half a space, at each side of a word.
    static func side(_ role: WindowType.Role) -> CGFloat { role.size * share }
    static let share: CGFloat = 0.125
}

/// What the words of one text share: which of them is open, and what can be
/// done with it.
@MainActor
@Observable
private final class WordDesk {
    /// What the popover has to know. Asked at the click and not for every word:
    /// each answer reads the whole text.
    struct Fixing {
        let word: Int
        let spoken: String
        let count: Int
        let isOrdinary: Bool
    }

    /// The word whose menu or popover is open.
    var chosen: Int?
    private(set) var fixing: Fixing?
    @ObservationIgnored private(set) var actions: WordActions?

    func use(_ actions: WordActions) { self.actions = actions }

    func close() {
        chosen = nil
        fixing = nil
    }

    func hear(_ word: SpokenLine.Word) {
        close()
        actions?.hear(word.id)
    }

    func beginFixing(_ word: SpokenLine.Word) {
        guard let actions else { return close() }
        let core = WordFix.stripPunctuation(word.text).core
        let spoken = core.isEmpty ? word.text : core
        let whole = actions.whole()
        fixing = Fixing(
            word: word.id,
            spoken: spoken,
            count: WordFix.occurrenceCount(of: spoken, in: whole),
            isOrdinary: OrdinaryWord.isOne(spoken, in: OrdinaryWord.languages(of: whole, or: actions.languages()))
        )
    }

    func fix(_ fixing: Fixing, written: String, everywhere: Bool, always: Bool) {
        close()
        actions?.fix(WordCorrection(
            wordIndex: fixing.word, spoken: fixing.spoken, written: written, replaceAll: everywhere, always: always
        ))
    }
}

private struct SpokenRow: View {
    let line: SpokenLine
    let role: WindowType.Role
    let heard: Int?
    let cursor: Int?
    /// The line was measured and fits. Otherwise it is a paragraph that wraps.
    let isOneLine: Bool
    let desk: WordDesk

    var body: some View {
        if line.words.isEmpty {
            Color.clear.frame(height: role.lineHeight / 2)
        } else {
            let first = line.words[0].id
            let chosen = desk.chosen
            WordFlowLayout(horizontalSpacing: 0, verticalSpacing: 0, isOneLine: isOneLine) {
                ForEach(line.words) { word in
                    SpokenWord(
                        word: word,
                        role: role,
                        isHeard: heard.map { word.id - first < $0 } ?? true,
                        isOpen: chosen == word.id,
                        hasCursor: cursor == word.id,
                        desk: desk
                    )
                }
            }
        }
    }
}

private struct SpokenWord: View {
    let word: SpokenLine.Word
    let role: WindowType.Role
    let isHeard: Bool
    let isOpen: Bool
    let hasCursor: Bool
    let desk: WordDesk
    @State private var isHovered = false

    var body: some View {
        Text(word.text)
            .written(role, isHeard ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
            .padding(.horizontal, WordRoom.side(role))
            .background(isHovered || isOpen || hasCursor ? Bauspiel.Palette.wellHi : .clear, in: .rect(cornerRadius: 6))
            .background { if isOpen { WordAnchor(word: word, desk: desk) } }
            .frame(minHeight: role.lineHeight)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .onTapGesture { desk.chosen = word.id }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(word.text)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { desk.chosen = word.id }
    }
}

/// Lies under the open word: its menu, and then the popover that puts it right.
private struct WordAnchor: View {
    let word: SpokenLine.Word
    let desk: WordDesk

    var body: some View {
        WordMenu(word: word, desk: desk)
            .popover(
                isPresented: Binding(get: { desk.fixing != nil }, set: { if !$0 { desk.close() } }),
                arrowEdge: .bottom
            ) {
                if let fixing = desk.fixing {
                    WordFixForm(
                        spoken: fixing.spoken,
                        occurrenceCount: fixing.count,
                        heardIsOrdinary: fixing.isOrdinary,
                        onReplay: desk.actions?.canHear == true ? { desk.actions?.replay(fixing.word) } : nil,
                        onCancel: { desk.close() },
                        onSave: { written, everywhere, always in
                            desk.fix(fixing, written: written, everywhere: everywhere, always: always)
                        }
                    )
                }
            }
    }
}

/// The menu of a word. SwiftUI's own would have to be in the page once for
/// every word, and this one is made at the click.
private struct WordMenu: NSViewRepresentable {
    let word: SpokenLine.Word
    let desk: WordDesk

    func makeNSView(context: Context) -> WordMenuView { WordMenuView(word: word, desk: desk) }
    func updateNSView(_ view: WordMenuView, context: Context) {}
}

private final class WordMenuView: NSView {
    private let word: SpokenLine.Word
    private let desk: WordDesk
    private var isOpened = false

    init(word: SpokenLine.Word, desk: WordDesk) {
        self.word = word
        self.desk = desk
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WordMenuView is made in code") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !isOpened else { return }
        isOpened = true
        // An open menu holds this turn of the run loop. In the next one the
        // word is drawn as chosen and the view has its place.
        perform(#selector(openMenu), with: nil, afterDelay: 0)
    }

    @objc private func openMenu() {
        guard window != nil else { return }
        let menu = NSMenu()
        if desk.actions?.canHear == true {
            menu.addItem(item(L10n.mac("Hear it"), #selector(hear)))
        }
        if desk.actions?.canFix() == true {
            menu.addItem(item(L10n.mac("Fix it, and remember…"), #selector(fix)))
        }
        if menu.items.isEmpty || !menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self) {
            desk.close()
        }
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func hear() { desk.hear(word) }
    @objc private func fix() { desk.beginFixing(word) }
}
