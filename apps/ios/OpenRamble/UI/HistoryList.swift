import RambleDevices
import SwiftUI

/// One line of History: the heading of a day, or a dictation under it.
enum HistoryEntry: Identifiable, Equatable {
    enum ID: Hashable { case day(Date), take(Take.ID) }

    case day(Date, isNewest: Bool)
    case take(Take)

    var id: ID {
        switch self {
        case let .day(day, _): .day(day)
        case let .take(take): .take(take.id)
        }
    }

    var insets: EdgeInsets {
        switch self {
        case .day: EdgeInsets(top: 28, leading: 16, bottom: 4, trailing: 16)
        case .take: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        }
    }
}

/// What History shows, the newest day and its newest dictation first.
struct History: Equatable {
    var lines: [HistoryEntry] = []
    /// The newest dictation in it, which a wide screen shows beside the list.
    var latest: Take?
    /// Some have a flag, also while the others are shown.
    var hasFlags = false

    var newestDay: Date? {
        if case let .day(day, _)? = lines.first { day } else { nil }
    }

    /// Not the one that is being recorded, and no words Voice Lock left out.
    static func shows(_ take: Take, recording: Take.ID?) -> Bool {
        take.id != recording && take.voiceLockSuppressed != true
    }

    static func of(_ takes: [Take], recording: Take.ID?, flaggedOnly: Bool, calendar: Calendar) -> History {
        let all = takes.filter { shows($0, recording: recording) }
        let shown = flaggedOnly ? TakeList.flagged(all) : all
        var lines: [HistoryEntry] = []
        for (place, group) in TakeList.days(shown, calendar: calendar).reversed().enumerated() {
            lines.append(.day(group.day, isNewest: place == 0))
            for take in group.takes.reversed() { lines.append(.take(take)) }
        }
        return History(lines: lines, latest: shown.last, hasFlags: all.contains(where: \.hasFlags))
    }
}

/// History as it was worked out last. It stays the same until the dictations,
/// the filter or the calendar are others.
@MainActor
final class HistoryShelf {
    private struct Asked: Equatable {
        let recording: Take.ID?
        let flaggedOnly: Bool
        let calendar: Calendar
        let takes: [Take]
    }

    private var asked: Asked?
    private var history = History()

    func history(of takes: [Take], recording: Take.ID?, flaggedOnly: Bool, calendar: Calendar) -> History {
        let now = Asked(recording: recording, flaggedOnly: flaggedOnly, calendar: calendar, takes: takes)
        if asked != now {
            Drawn.count("days")
            asked = now
            history = History.of(takes, recording: recording, flaggedOnly: flaggedOnly, calendar: calendar)
        }
        return history
    }
}

/// The calendar that cuts the days, and which of them is today.
struct Today: Equatable {
    let calendar: Calendar
    let day: Date

    init(calendar: Calendar = .current, now: Date = .now) {
        self.calendar = calendar
        day = calendar.startOfDay(for: now)
    }
}

/// Midnight is told by the system. A person who has travelled is seen when the
/// app comes back.
struct FollowsTheDay: ViewModifier {
    @Binding var today: Today
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                look()
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { look() } }
    }

    private func look() {
        let now = Today()
        if today != now { today = now }
    }
}

/// What the rows of History do, and which of them has a line yet to grow. It is
/// never compared: it is the same for as long as the list stands.
struct HistoryActions {
    let open: (Take.ID) -> Void
    let share: (Take) -> Void
    let delete: (Take) -> Void
    let openNumbers: () -> Void
    let showFlaggedOnly: (Bool) -> Void
    let newestLine: NewestLine
}

/// The days and their dictations. Compared by what it shows, so that a letter
/// in the search field, a sheet, or a step of a dictation leaves it alone.
struct HistoryList: View, Equatable {
    let history: History
    let today: Today
    let covered: Bool
    let flaggedOnly: Bool
    /// Its page is open beside the list.
    let selected: Take.ID?
    /// The one that is set larger.
    let featured: Take.ID?
    /// The newest dictation there is, shown or not. The list goes up to it.
    let newest: Take.ID?
    let newestIsFromWatch: Bool
    let actions: HistoryActions

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.covered == other.covered && one.flaggedOnly == other.flaggedOnly
            && one.selected == other.selected && one.featured == other.featured
            && one.newest == other.newest && one.newestIsFromWatch == other.newestIsFromWatch
            && one.today == other.today && one.history == other.history
    }

    var body: some View {
        let _ = Drawn.count("history")
        let selected = selected.map(HistoryEntry.ID.take)
        let featured = featured.map(HistoryEntry.ID.take)
        ScrollViewReader { proxy in
            List {
                if history.hasFlags {
                    HStack(spacing: 8) {
                        filterChip("All", active: !flaggedOnly) { actions.showFlaggedOnly(false) }
                        filterChip("Flagged", active: flaggedOnly) { actions.showFlaggedOnly(true) }
                        Spacer(minLength: 0)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                if covered {
                    Text("Text is covered. Tap a dictation to read it, or the eye to show all.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                // One view for every line, and nothing that gives it another
                // identity: only so does the list build the lines on the screen
                // and not all of them. What the list itself reads of a line, its
                // insets and its background, has to stand outside of `equatable`.
                ForEach(history.lines) { line in
                    HistoryEntryView(
                        line: line, today: today.day, covered: covered,
                        featured: line.id == featured,
                        // They count every dictation, so not beside a part of them.
                        showsNumbers: !flaggedOnly, actions: actions
                    )
                    .equatable()
                    .listRowInsets(line.insets)
                    .listRowBackground(line.id == selected ? Bauspiel.Palette.well : Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // In another time zone every line says another time.
            .id(today.calendar.timeZone)
            .onChange(of: newest) {
                // Up to the day's heading, not only to the new words. What
                // comes from the watch does not move a page that is read.
                guard newest != nil, !newestIsFromWatch, let day = history.newestDay else { return }
                proxy.scrollTo(HistoryEntry.ID.day(day), anchor: .top)
            }
        }
    }

    private func filterChip(_ title: LocalizedStringKey, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(active ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(active ? Bauspiel.Palette.ink : Bauspiel.Palette.well, in: Capsule())
                .frame(minHeight: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct HistoryEntryView: View, Equatable {
    let line: HistoryEntry
    let today: Date
    let covered: Bool
    let featured: Bool
    let showsNumbers: Bool
    let actions: HistoryActions

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.line == other.line && one.today == other.today && one.covered == other.covered
            && one.featured == other.featured && one.showsNumbers == other.showsNumbers
    }

    var body: some View {
        switch line {
        case let .day(day, isNewest):
            // The day is a line of its own: a pinned heading would lie over the
            // words that scroll under it.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                DayHeading(day: day, today: today)
                Spacer(minLength: 0)
                if showsNumbers, isNewest { NumbersButton(open: actions.openNumbers) }
            }
        case let .take(take):
            HistoryRow(take: take, covered: covered, featured: featured, actions: actions)
        }
    }
}

/// How much was dictated altogether, and the way to the days it was said on.
private struct NumbersButton: View {
    let open: () -> Void
    @Environment(Dictation.self) private var dictation
    @Environment(Devices.self) private var devices

    var body: some View {
        // Only the words: the days of all devices are added up for the page.
        let words = dictation.statsSnapshot.totalWords + devices.others.totalWords
        if words > 0 {
            Button(action: open) {
                Text(verbatim: NumbersPage.count(words))
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .monospacedDigit()
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("Your numbers"))
        }
    }
}
