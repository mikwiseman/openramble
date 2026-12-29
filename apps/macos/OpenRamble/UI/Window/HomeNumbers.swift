import Combine
import DictationCore
import SwiftUI

/// Counts when something was said, on this Mac or on another device, and not
/// when the window is pulled wider: only this empty view reads the numbers.
struct NumbersWatch: View {
    var state: AppState
    @Binding var days: HomeDays?

    var body: some View {
        Color.clear
            .onChange(of: state.allNumbers, initial: true) { _, numbers in count(numbers) }
            // At midnight every day moves one place.
            .onReceive(HomeDays.newTimes().receive(on: DispatchQueue.main)) { _ in count(state.allNumbers) }
            .accessibilityHidden(true)
    }

    private func count(_ numbers: RambleStatsSnapshot) {
        var how = Transaction()
        // The page opens with them.
        how.disablesAnimations = days == nil
        withTransaction(how) { days = HomeDays(numbers) }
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

/// How much was said and what that saved, in one line. A press goes on to the page with all the
/// numbers.
struct HomeNumbers: View {
    let numbers: RambleNumbers
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Text(HomeWords.numbers(words: numbers.words, minutesSaved: numbers.minutesSaved))
                ToolIcon(symbol: "chevron.right", size: 14).foregroundStyle(Bauspiel.Palette.secondary)
            }
        }
        .buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
        .help(L10n.tr("Your numbers"))
        .accessibilityHint(L10n.tr("Your numbers"))
    }
}
