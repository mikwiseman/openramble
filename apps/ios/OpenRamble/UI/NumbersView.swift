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

    var body: some View {
        let numbers = RambleNumbers(stats)
        NavigationStack {
            ScrollView {
                NumbersPage(numbers: numbers, day: $day)
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Bauspiel.Palette.page)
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

    /// Hands the page to the share sheet as a picture, or, when there is no
    /// room to keep one, in words.
    private func share(_ numbers: RambleNumbers) {
        let file = Self.picture(of: numbers, in: environment)
        ShareSheetPresenter.present(items: [file as Any? ?? "\(NumbersPage.count(numbers.words)), ramble.is"])
    }

    static func picture(of numbers: RambleNumbers, in environment: EnvironmentValues) -> URL? {
        let page = VStack(alignment: .leading, spacing: 20) {
            NumbersPage(numbers: numbers, day: .constant(nil), isPicture: true)
            HStack(spacing: 8) {
                Circle().fill(Bauspiel.Brand.dot).frame(width: 10, height: 10)
                Text(verbatim: "ramble.is")
                    .typeset(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
        }
        .padding(24)
        .frame(width: 390)
        .background(Bauspiel.Palette.page)
        .environment(\.colorScheme, environment.colorScheme)
        .environment(\.layoutDirection, environment.layoutDirection)
        .environment(\.locale, environment.locale)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 3
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "ramble.png")
        return (try? data.write(to: file, options: .atomic)) == nil ? nil : file
    }
}

/// The numbers themselves, on the screen and in the picture that is shared.
struct NumbersPage: View {
    let numbers: RambleNumbers
    @Binding var day: Int?
    var isPicture = false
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

            field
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

            if !isPicture {
                Text("Only numbers are kept here, never your words. Time saved is an estimate, with typing at 53 words a minute.")
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
            }
        }
    }

    @ViewBuilder private var field: some View {
        if isPicture { DayFieldPicture(words: numbers.days) } else { DayField(words: numbers.days, day: $day) }
    }

    private func fact(_ name: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Bauspiel.Palette.divider).frame(height: 1)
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

    /// "87,290 words".
    static func count(_ words: Int) -> String { String(localized: "\(words) words") }

    /// "Thursday, December 3".
    static func longDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).startingALine)
    }
}
