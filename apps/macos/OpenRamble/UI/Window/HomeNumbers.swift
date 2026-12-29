import Combine
import DictationCore
import SwiftUI

/// The foot of Home: how much was said altogether. Before the first dictation there are
/// no zeros, only a sentence.
struct HomeFoot: View {
    var state: AppState
    let window: WindowModel
    @State private var days: HomeDays?
    @Environment(\.windowShape) private var shape

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let numbers = days?.numbers {
                if numbers.words > 0 {
                    NumbersWords(
                        words: L10n.tr("%lld words", numbers.words),
                        line: HomeWords.facts(minutesSaved: numbers.minutesSaved, daysInARow: numbers.daysInARow)
                    ) { window.openNumbers(.days) }
                } else {
                    Text(L10n.mac("Dictate something, and your numbers appear here."))
                        .written(WindowType.lead, Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, shape.side)
        // Clear of the Record button.
        .padding(.bottom, HomeLayout.under(lift: shape.lift))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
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
            // At midnight every day moves one place.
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
