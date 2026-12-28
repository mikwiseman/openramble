import CoreText
import SwiftUI

/// Where every paragraph of a page stands, known before one of them is drawn.
///
/// An hour is a hundred paragraphs. All of them were drawn when the page
/// opened, again when the times of the words were found, and again when it was
/// played, and each time the page stood still. A lazy page draws only what is
/// near, but it guesses how high the rest is and then is not where it was sent.
/// So the heights are measured first, as the system will set the text, and what
/// is far from the screen is an empty box of its height.
@MainActor
@Observable
final class PageSetting {
    /// How the text is set. A `CTFont` never changes.
    struct Style: Equatable, @unchecked Sendable {
        let font: CTFont
        let lineSpacing: CGFloat
        let width: CGFloat
        let direction: LayoutDirection
        /// Pixels in a point.
        let scale: CGFloat

        static func == (one: Self, other: Self) -> Bool {
            one.lineSpacing == other.lineSpacing && one.width == other.width && one.direction == other.direction
                && one.scale == other.scale && CFEqual(one.font, other.font)
        }

        /// The height a `Text` takes: up to the next pixel, also for the last
        /// digit of a sum. So it is done once and not to its own result.
        func upToPixel(_ height: CGFloat) -> CGFloat { (height * scale).rounded(.up) / scale }
    }

    /// What is drawn at once: a short paragraph, or a piece of a long one.
    @MainActor
    @Observable
    final class Strip: Identifiable {
        let piece: Piece
        /// With the air under it where the paragraph goes on. `nil`: as high as
        /// its text turns out.
        let height: CGFloat?
        /// Far from the screen it is an empty box.
        fileprivate(set) var isNear: Bool
        nonisolated var id: Int { piece.id }

        init(_ piece: Piece, height: CGFloat?, isNear: Bool = true) {
            (self.piece, self.height, self.isNear) = (piece, height, isNear)
        }
    }

    struct Placed: Identifiable {
        let line: Reading.Line
        /// None in the air between two paragraphs.
        let strips: [Strip]
        var id: Int { line.id }
    }

    /// From the top, as far as they are measured.
    private(set) var paragraphs: [Placed] = []
    /// About how high the others are together. Nobody has seen them yet.
    private(set) var rest: CGFloat = 0
    /// Every paragraph has its place, so the page can be sent to any of them.
    private(set) var isWhole = false

    @ObservationIgnored private var lines: [Reading.Line] = []
    @ObservationIgnored private var style: Style?
    @ObservationIgnored private var air: CGFloat = 0
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// The part of the page that is on the screen.
    @ObservationIgnored private var top: CGFloat = 0
    @ObservationIgnored private var screen: CGFloat = 0

    /// Sets the text of a page. What a new page shows is measured at once and
    /// the rest beside the main thread. A page that is read already is measured
    /// whole at once, so that it stays where it is: after a corrected word that
    /// is one paragraph.
    func set(_ lines: [Reading.Line], _ style: Style, air: CGFloat, screen: CGFloat) {
        let kept = style == self.style ? kept(for: lines) : Array(repeating: nil, count: lines.count)
        let wasWhole = isWhole
        measuring?.cancel()
        (self.style, self.air, self.screen) = (style, air, screen)
        guard !lines.isEmpty else { return put([], for: lines) }
        if wasWhole {
            let missing = lines.indices.filter { kept[$0] == nil }
            var found = kept
            for (place, pieces) in zip(missing, Self.measured(missing.map { lines[$0] }, style)) { found[place] = pieces }
            return put(found.map { $0 ?? [] }, for: lines)
        }
        put(Self.first(1.6 * max(screen, 400), of: lines, style, air: air), for: lines)
        guard !isWhole else { return }
        measuring = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.measured(lines, style) }.value
            guard !Task.isCancelled else { return }
            self?.put(found, for: lines)
        }
    }

    /// The page moved. Half a screen on either side is drawn before it is seen,
    /// and what is far behind is let go. What nobody sees yet comes a little at
    /// a time: a page that went far has the paragraphs on the screen to draw
    /// and no time for the others.
    func look(from top: CGFloat, screen: CGFloat) {
        (self.top, self.screen) = (top, screen)
        var place: CGFloat = 0
        var isBusy = false
        var unseen: [Strip] = []
        for paragraph in paragraphs {
            guard !paragraph.strips.isEmpty else { place += air; continue }
            for strip in paragraph.strips {
                let bottom = place + (strip.height ?? 0)
                let isNear = isNear(place, bottom, now: strip.isNear)
                if isNear, !strip.isNear, !isSeen(place, bottom) {
                    unseen.append(strip)
                } else if isNear != strip.isNear {
                    strip.isNear = isNear
                    isBusy = isBusy || isNear
                }
                place = bottom
            }
        }
        if !isBusy {
            unseen.prefix(Self.unseenAtOnce).forEach { $0.isNear = true }
            unseen.removeFirst(min(Self.unseenAtOnce, unseen.count))
        }
        if unseen.isEmpty { looking?.cancel() } else { lookAgain() }
    }

    /// More than two screens away. On the way there nobody could read a word,
    /// and every paragraph that is passed would have to be drawn.
    func isFar(_ id: Placed.ID) -> Bool {
        var place: CGFloat = 0
        for paragraph in paragraphs {
            let end = place + (paragraph.strips.isEmpty ? air : paragraph.strips.reduce(0) { $0 + ($1.height ?? 0) })
            if paragraph.id == id { return end < top - 2 * screen || place > top + 3 * screen }
            place = end
        }
        return false
    }

    /// As many texts as one picture has time for.
    private static let unseenAtOnce = 2

    /// With the next picture.
    private func lookAgain() {
        looking?.cancel()
        looking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(12))
            guard !Task.isCancelled, let self else { return }
            look(from: top, screen: screen)
        }
    }

    private func isSeen(_ top: CGFloat, _ bottom: CGFloat) -> Bool {
        bottom >= self.top && top <= self.top + max(screen, 400)
    }

    private func isNear(_ top: CGFloat, _ bottom: CGFloat, now: Bool) -> Bool {
        let around = max(screen, 400) * (now ? 1.5 : 0.5)
        return bottom >= self.top - around && top <= self.top + screen + around
    }

    /// A text came out otherwise than it was measured, and it has the say.
    func correct(_ id: Placed.ID, to height: CGFloat) {
        guard let style, let place = paragraphs.firstIndex(where: { $0.id == id }) else { return }
        let line = paragraphs[place].line
        var all = paragraphs.map { $0.strips.map(\.piece) }
        all[place] = all[place].count > 1
            ? [Self.inOne(line, style)] : [Piece(words: line, height: height, doubt: .infinity)]
        put(all, for: lines)
    }

    private func put(_ pieces: [[Piece]], for lines: [Reading.Line]) {
        guard let style else { return }
        self.lines = lines
        let old = Dictionary(paragraphs.map { ($0.id, $0.strips) }, uniquingKeysWith: { one, _ in one })
        var place: CGFloat = 0
        var words = 0
        paragraphs = zip(lines, pieces).map { line, pieces in
            if pieces.isEmpty { place += air }
            let before = old[line.id] ?? []
            return Placed(line: line, strips: pieces.enumerated().map { number, piece in
                let height = piece.isLast ? piece.height : (piece.height + style.lineSpacing).rounded()
                let kept = number < before.count && before[number].piece == piece && before[number].height == height
                    ? before[number] : nil
                let isNear = kept?.isNear == true ? isNear(place, place + height, now: true) : isSeen(place, place + height)
                place += height
                words += piece.words.words.count
                guard let kept else { return Strip(piece, height: height, isNear: isNear) }
                if kept.isNear != isNear { kept.isNear = isNear }
                return kept
            })
        }
        isWhole = !lines.isEmpty && pieces.count == lines.count && pieces.last?.last?.isLast != false
        let left = lines.reduce(0) { $0 + $1.words.count } - words
        rest = isWhole || words == 0 ? 0 : place / CGFloat(words) * CGFloat(max(left, 1))
        lookAgain()
    }

    /// The pieces of the paragraphs whose words did not change.
    private func kept(for lines: [Reading.Line]) -> [[Piece]?] {
        var kept = [[Piece]?](repeating: nil, count: lines.count)
        let most = min(paragraphs.count, lines.count)
        func keep(_ old: Placed, as place: Int) -> Bool {
            guard old.line.words == lines[place].words else { return false }
            kept[place] = old.strips.map { $0.piece.moved(from: old.line, to: lines[place]) }
            return true
        }
        var start = 0
        while start < most, keep(paragraphs[start], as: start) { start += 1 }
        var end = 0
        while end < most - start, keep(paragraphs[paragraphs.count - 1 - end], as: lines.count - 1 - end) { end += 1 }
        return kept
    }

    // MARK: Measuring

    /// The paragraphs that fill so much of the page, and none after them.
    private nonisolated static func first(
        _ height: CGFloat, of lines: [Reading.Line], _ style: Style, air: CGFloat
    ) -> [[Piece]] {
        var found: [[Piece]] = []
        var left = height
        for line in lines where left > 0 {
            let pieces = pieces(of: line, style, upTo: left)
            found.append(pieces)
            left -= pieces.isEmpty ? air : pieces.reduce(0) { $0 + $1.height + style.lineSpacing }
            if pieces.last?.isLast == false { break }
        }
        return found
    }

    /// Every paragraph, on as many cores as there are.
    nonisolated static func measured(_ lines: [Reading.Line], _ style: Style) -> [[Piece]] {
        Array(unsafeUninitializedCapacity: lines.count) { room, count in
            nonisolated(unsafe) let room = room
            DispatchQueue.concurrentPerform(iterations: lines.count) { place in
                room.initializeElement(at: place, to: pieces(of: lines[place], style))
            }
            count = lines.count
        }
    }

    nonisolated static func pieces(of line: Reading.Line, _ style: Style, upTo height: CGFloat = .infinity) -> [Piece] {
        guard !line.words.isEmpty else { return [] }
        if line.words.count >= Paragraph.leastWords {
            var pieces = Piece.cut(
                line, font: style.font, lineSpacing: style.lineSpacing, width: style.width, direction: style.direction,
                upTo: height
            )
            if pieces.count > 1 || pieces.last?.isLast == false {
                if let last = pieces.last, last.isLast { pieces[pieces.count - 1].height = style.upToPixel(last.height) }
                return pieces
            }
        }
        return [inOne(line, style)]
    }

    /// The height of a paragraph that is one `Text`. SwiftUI asks the same of
    /// the same system, also for letters that Onest does not have.
    private nonisolated static func inOne(_ line: Reading.Line, _ style: Style) -> Piece {
        let setting = NSMutableParagraphStyle()
        setting.lineSpacing = style.lineSpacing
        setting.lineBreakStrategy = .standard
        let text = NSAttributedString(
            string: line.words.joined(separator: " "),
            attributes: [.font: style.font as UIFont, .paragraphStyle: setting]
        )
        let room = CGSize(width: max(style.width, 1), height: .greatestFiniteMagnitude)
        let height = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        return Piece(words: line, height: style.upToPixel(height), doubt: 1)
    }
}
