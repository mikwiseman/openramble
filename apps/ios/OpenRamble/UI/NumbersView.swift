import DictationCore
import SwiftUI

/// What a person has dictated, as a field with one reed for every day. The same
/// page as on the Mac, Android, Windows and Linux: a finger that moves along
/// the field reads the days out.
struct NumbersView: View {
    let stats: RambleStatsSnapshot
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment
    @State private var day: Int?
    @State private var isSharing = false

    var body: some View {
        let numbers = RambleNumbers(stats)
        NavigationStack {
            ScrollView {
                NumbersPage(numbers: numbers, day: $day) { share(numbers) }
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Bauspiel.Palette.sheet)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(verbatim: day.map { NumbersPage.longDay(numbers.date(of: $0)) } ?? String(localized: "Your numbers"))
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { share(numbers) } label: { Label("Share", image: "il-share") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", image: "il-check") }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: day) { _, day in day != nil }
    }

    /// Hands the picture of the year to the share sheet.
    private func share(_ numbers: RambleNumbers) {
        guard !isSharing else { return }
        isSharing = true
        Task {
            ShareSheetPresenter.present(items: [await Self.shared(numbers, in: environment)])
            isSharing = false
        }
    }

    /// The picture as a file, or, when there is none or no room to keep one, how
    /// much was said in words.
    static func shared(_ numbers: RambleNumbers, in environment: EnvironmentValues) async -> Any {
        let year = numbers.year
        if !year.isEmpty,
           let picture = YearPicture.image(year, words: NumbersPage.said(in: year), in: environment),
           let file = await file(picture, named: YearPicture.fileName(year)) { return file }
        return "\(NumbersPage.count(numbers.words)), ramble.is"
    }

    /// Packing takes longer than drawing, so the page goes on meanwhile.
    private nonisolated static func file(_ picture: CGImage, named name: String) async -> URL? {
        let file = FileManager.default.temporaryDirectory.appending(path: name)
        guard let data = YearPicture.png(picture), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }
}

/// The numbers themselves, and the picture they end in.
struct NumbersPage: View {
    let numbers: RambleNumbers
    @Binding var day: Int?
    let share: () -> Void
    /// The year is written when it comes into sight.
    @State private var isYearSeen = false
    @ScaledMetric(relativeTo: .largeTitle) private var large: CGFloat = 56

    var body: some View {
        let last = numbers.days.count - 1
        VStack(alignment: .leading, spacing: 0) {
            Text(largeCount(
                Self.count(day.map { numbers.days[$0] } ?? numbers.words),
                face: Bauspiel.Typography.textFace, size: min(large, 84)
            ))
            .typeset(Bauspiel.Typography.heading)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)

            DayField(words: numbers.days, day: $day)
                .frame(height: 220)
                .padding(.top, 16)
                .accessibilityElement()
                .accessibilityLabel(Text("Your numbers"))
                .accessibilityValue(Text(verbatim: [
                    Self.longDay(numbers.date(of: day ?? last)), Self.count(numbers.days[day ?? last]),
                ].joined(separator: ", ")))
                .accessibilityAdjustableAction { direction in
                    day = min(last, max(0, (day ?? last) + (direction == .increment ? 1 : -1)))
                }

            HStack {
                Text(numbers.date(of: 0), format: .dateTime.day().month(.abbreviated).startingALine)
                Spacer()
                Text("Today")
            }
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .padding(.top, 8)
            .accessibilityHidden(true)

            VStack(spacing: 0) {
                fact("Time saved", RambleNumbers.span(minutes: numbers.minutesSaved, locale: .current))
                fact("Words per minute", numbers.wordsPerMinute.formatted(.number.precision(.fractionLength(0))))
                fact("Days in a row", numbers.daysInARow.formatted())
            }
            .padding(.top, 24)

            Text("Only numbers are kept here, never your words. Time saved is an estimate, with typing at 53 words a minute.")
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            if !numbers.year.isEmpty { year }
        }
    }

    /// The page ends in up to twelve months as a page of writing. A tap gives
    /// it away.
    private var year: some View {
        let card = RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
        return Button(action: share) {
            YearPicture(days: numbers.year, words: Self.said(in: numbers.year), growing: isYearSeen ? .grows : .waits)
                .clipShape(card)
                .overlay { card.strokeBorder(Bauspiel.Palette.hairline, lineWidth: 1) }
                .contentShape(card)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Your year as a picture"))
        .onScrollVisibilityChange(threshold: 0.4) { if $0 { isYearSeen = true } }
        .padding(.top, 32)
    }

    private func fact(_ name: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Bauspiel.Palette.hairline).frame(height: 1)
            HStack(spacing: 16) {
                Text(name)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                Spacer(minLength: 0)
                Text(verbatim: value)
                    .typeset(Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .padding(.vertical, 14)
        }
        .accessibilityElement(children: .combine)
    }

    /// How much was said on the days of the picture.
    static func said(in year: [YearDay]) -> String { count(year.reduce(0) { $0 + $1.words }) }

    /// "87,290 words".
    static func count(_ words: Int) -> String { String(localized: "\(words) words") }

    /// "Thursday, December 3".
    static func longDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).startingALine)
    }
}
