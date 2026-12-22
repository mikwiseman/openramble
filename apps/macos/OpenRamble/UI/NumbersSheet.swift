import DictationCore
import SwiftUI

/// What a person has dictated, as a field with one reed for every day. The same
/// page as on the iPhone, Android, Windows and Linux: the pointer that moves
/// along the field reads the days out.
struct NumbersSheet: View {
    let stats: RambleStatsSnapshot
    /// The day under the pointer, or the one the arrow keys reached.
    @State var day: Int?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool

    private var locale: Locale { L10n.shared.language.locale }

    var body: some View {
        let numbers = RambleNumbers(stats)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(day.map { Self.longDay(numbers.date(of: $0), locale) } ?? L10n.tr("Your numbers"))
                    .bauspiel(Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { ToolIcon(symbol: "xmark") }
                    .buttonStyle(IconBlockButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L10n.tr("Close"))
            }

            Text(largeCount(
                L10n.tr("%lld words", day.map { numbers.days[$0] } ?? numbers.words),
                face: Bauspiel.Typography.textFace, size: 56
            ))
            .bauspiel(Bauspiel.Typography.heading)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(height: 64)
            .accessibilityHidden(day != nil)

            field(numbers)

            HStack {
                Text(numbers.date(of: 0).formatted(.dateTime.day().month(.abbreviated).locale(locale).startingALine))
                Spacer()
                Text(L10n.tr("Today"))
            }
            .bauspiel(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .padding(.top, 8)
            .accessibilityHidden(true)

            HStack(alignment: .top, spacing: 16) {
                fact(L10n.tr("Time saved"), RambleNumbers.span(minutes: numbers.minutesSaved, locale: locale))
                fact(L10n.tr("Words per minute"), numbers.wordsPerMinute.formatted(whole))
                fact(L10n.tr("Days in a row"), Double(numbers.daysInARow).formatted(whole))
            }
            .padding(.top, 24)

            Text([
                L10n.tr("Time saved is compared with typing %@ words a minute.", RambleNumbers.typingWordsPerMinute.formatted(whole)),
                L10n.tr("Only numbers, kept on this Mac."),
            ].joined(separator: " "))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 20)
        }
        .padding(24)
        .frame(width: 640)
        .background(Bauspiel.Palette.page)
        .followingInterfaceLanguage()
    }

    private func field(_ numbers: RambleNumbers) -> some View {
        let last = numbers.days.count - 1
        return DayField(words: numbers.days, day: $day)
            .frame(height: 168)
            .padding(.top, 16)
            .focusable(interactions: .activate)
            .focused($isFieldFocused)
            .focusEffectDisabled()
            .overlay {
                if isFieldFocused {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.ink, lineWidth: Bauspiel.Line.focusRing)
                        .padding(-Bauspiel.Line.focusGap)
                }
            }
            .onMoveCommand { direction in
                let forward = L10n.shared.language.isRightToLeft ? MoveCommandDirection.left : .right
                guard direction == .left || direction == .right else { return }
                day = min(last, max(0, (day ?? last) + (direction == forward ? 1 : -1)))
            }
            .onChange(of: isFieldFocused) { _, isFocused in if !isFocused { day = nil } }
            .accessibilityElement()
            .accessibilityLabel(L10n.tr("Your numbers"))
            .accessibilityValue([
                Self.longDay(numbers.date(of: day ?? last), locale), L10n.tr("%lld words", numbers.days[day ?? last]),
            ].joined(separator: ", "))
            .accessibilityAdjustableAction { direction in
                day = min(last, max(0, (day ?? last) + (direction == .increment ? 1 : -1)))
            }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .bauspiel(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
            Text(name)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var whole: FloatingPointFormatStyle<Double> { .number.precision(.fractionLength(0)).locale(locale) }

    /// "Thursday, December 3".
    private static func longDay(_ date: Date, _ locale: Locale) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale).startingALine)
    }
}
