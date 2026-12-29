import Combine
import DictationCore
import SwiftUI

/// The foot of Home: how much was said altogether, and a field with one reed
/// for each of the last days. Before the first dictation there are no zeros,
/// only a sentence and bare ground.
struct HomeFoot: View {
    var state: AppState
    let window: WindowModel
    /// How tall the field is.
    let field: CGFloat
    @State private var days: HomeDays?

    var body: some View {
        ZStack(alignment: .bottom) {
            if let days {
                if days.numbers.words > 0 {
                    DaysFoot(days: days, field: field) { window.openFirst(of: $0, in: state) } openNumbers: {
                        window.openNumbers($0)
                    }
                } else {
                    FirstDayFoot(field: field)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background { NumbersWatch(state: state, days: $days) }
    }
}

/// Counts when something was said, on this Mac or on another device, and not
/// when the window is pulled wider: only this empty view reads the numbers.
private struct NumbersWatch: View {
    var state: AppState
    @Binding var days: HomeDays?

    var body: some View {
        Color.clear
            .onChange(of: state.allNumbers, initial: true) { _, numbers in days = HomeDays(numbers) }
            // At midnight every reed moves one place.
            .onReceive(HomeDays.newTimes().receive(on: DispatchQueue.main)) { _ in days = HomeDays(state.allNumbers) }
            .accessibilityHidden(true)
    }
}

/// The numbers, and the last eight weeks of them.
struct HomeDays: Equatable {
    static let most = 56

    /// Midnight, and another time zone: every day and every hour can have another
    /// place then. It is posted from any thread.
    static func newTimes(in center: NotificationCenter = .default) -> some Publisher<Notification, Never> {
        center.publisher(for: .NSCalendarDayChanged).merge(with: center.publisher(for: .NSSystemTimeZoneDidChange))
    }

    let numbers: RambleNumbers
    let words: [Int]
    /// How deep each of them bends, as in the picture of the year.
    let winds: [Double]
    let year: SpokenYear?
    /// Where the first of `words` is among the days of `numbers`.
    private let start: Int

    init(_ stats: RambleStatsSnapshot) {
        let numbers = RambleNumbers(stats)
        self.numbers = numbers
        words = Array(numbers.days.suffix(Self.most))
        // The year ends today as well, and before it begins nothing was said.
        let known = YearDay.winds(of: numbers.year).suffix(words.count)
        winds = Array(repeating: 0, count: words.count - known.count) + known
        year = SpokenYear(numbers)
        start = numbers.days.count - words.count
    }

    func date(of day: Int) -> Date { numbers.date(of: start + day) }
}

// MARK: - The days

private struct DaysFoot: View {
    let days: HomeDays
    let field: CGFloat
    let open: (Date) -> Void
    let openNumbers: (NumbersView) -> Void
    /// The day under the pointer, or the one the arrow keys reached.
    @State private var day: Int?
    @FocusState private var isFocused: Bool
    @Environment(\.windowShape) private var shape
    @Environment(\.layoutDirection) private var direction

    private var last: Int { days.words.count - 1 }

    var body: some View {
        ZStack(alignment: .bottom) {
            reeds
            HStack(alignment: .bottom, spacing: 16) {
                NumbersWords(words: L10n.tr("%lld words", shownWords), line: line) { openNumbers(.days) }
                Spacer(minLength: 0)
                if let year = days.year { YearThumbnail(year: year) { openNumbers(.year) } }
            }
            .padding(.bottom, HomeLayout.lift(days: field))
        }
        .padding(.horizontal, shape.side)
    }

    /// Everything, or the one day that is read out.
    private var shownWords: Int { shown.map { days.words[$0] } ?? days.numbers.words }

    private var line: String {
        if let shown { return NumbersAnswers.longDay(days.date(of: shown)) }
        return HomeWords.facts(minutesSaved: days.numbers.minutesSaved, daysInARow: days.numbers.daysInARow)
    }

    /// The field can become shorter than the day that was read out.
    private var shown: Int? { day.flatMap { days.words.indices.contains($0) ? $0 : nil } }

    private var reeds: some View {
        DayField(words: days.words, winds: days.winds, day: $day, sides: shape.side - 12)
            .frame(height: field)
            .contentShape(.rect)
            .onTapGesture(perform: openShown)
            .focusable(interactions: .activate)
            .focused($isFocused)
            .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
            .onMoveCommand(perform: move)
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                openShown()
                return .handled
            }
            .onChange(of: isFocused) { _, isFocused in if !isFocused { day = nil } }
            .accessibilityElement()
            .accessibilityLabel(L10n.tr("Your numbers"))
            .accessibilityValue([
                NumbersAnswers.longDay(days.date(of: shown ?? last)), L10n.tr("%lld words", days.words[shown ?? last]),
            ].joined(separator: ", "))
            .accessibilityAdjustableAction { step in
                switch step {
                case .increment: go(1)
                case .decrement: go(-1)
                @unknown default: break
                }
            }
            .accessibilityAction { open(days.date(of: shown ?? last)) }
    }

    private func openShown() {
        guard let shown else { return }
        open(days.date(of: shown))
    }

    private func move(_ way: MoveCommandDirection) {
        let forward = direction == .rightToLeft ? MoveCommandDirection.left : .right
        guard way == .left || way == .right else { return }
        go(way == forward ? 1 : -1)
    }

    private func go(_ step: Int) { day = min(last, max(0, (shown ?? last) + step)) }
}

/// How much was said. A click goes on to the page with all the numbers.
private struct NumbersWords: View {
    let words: String
    let line: String
    let open: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(words).written(WindowType.number)
                Text(line).written(WindowType.row, isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
            }
            .lineLimit(1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 6), isShown: isFocused))
        .animation(Bauspiel.Motion.quick, value: isHovered)
        .onHover { isHovered = $0 }
        .help(L10n.tr("Your numbers"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(L10n.tr("Your numbers"))
    }
}

// MARK: - Before the first dictation

/// Stubs, and the one of today is dark. The first words raise it: that is
/// another view, so the person sees it grow. Nothing moves here before.
private struct FirstDayFoot: View {
    let field: CGFloat
    @Environment(\.windowShape) private var shape

    /// The four weeks that the first dictation shows.
    private static let days = [Int](repeating: 0, count: 28)

    var body: some View {
        ZStack(alignment: .bottom) {
            DayField(words: Self.days, day: .constant(nil), sides: shape.side - 12)
                .frame(height: field)
                .padding(.horizontal, shape.side)
                .accessibilityHidden(true)
            Text(L10n.mac("Dictate something, and your numbers appear here."))
                .written(WindowType.lead, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, shape.side)
                // Close to the ground it speaks of, and clear of the Record
                // button.
                .padding(.bottom, 36 + shape.lift)
        }
    }
}
