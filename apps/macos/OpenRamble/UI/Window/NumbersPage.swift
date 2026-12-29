import Combine
import DictationCore
import SwiftUI

/// One field of reeds that answers seven questions about how somebody speaks:
/// when, how fast, with which words, how quietly, and what the lips had to do
/// with it. A tab asks, a sentence answers, and a hand in the grass hears the
/// rest.
///
/// The days and the year are the totals that stay when a dictation goes. The
/// hours, the pace and the words are counted anew from the dictations that are
/// here, and whispers and lips from the day this page came.
struct NumbersPage: View {
    var state: AppState
    let window: WindowModel

    @State private var days: HomeDays?
    @State private var spoken: SpokenFacts?
    /// What `spoken` was counted from.
    @State private var counted: Counted?
    /// What was typed to be asked about. Empty, it is the favourite word.
    @State private var asked = ""
    /// Goes on at midnight and in another time zone.
    @State private var times = 0
    @Environment(\.windowShape) private var shape

    var body: some View {
        let views = NumbersView.shown(
            isCovered: state.coverHistoryText,
            readsLips: state.lipReadingBuildEnabled && (state.showsReadsMyLipsSetting || state.whispersAndLips.looks > 0),
            hasYear: days?.year != nil || days == nil
        )
        let view = views.contains(window.numbersView) ? window.numbersView : .days
        VStack(alignment: .leading, spacing: 0) {
            tabs(views, chosen: view)
            if view == .year {
                if let year = days?.year {
                    YearSheet(year: year).padding(.top, 28)
                } else {
                    Spacer(minLength: 0)
                }
            } else if let answer = answer(to: view) {
                NumbersAnswerView(
                    answer: answer, name: view.title, second: second(view), open: open
                ) {
                    word(answer.value, in: view)
                } extra: {
                    extra(view)
                }
                // Another question is another field, and it grows in front of the
                // person.
                .id(view)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, shape.side)
        .padding(.top, shape.top)
        .onChange(of: state.allNumbers, initial: true) { _, numbers in days = HomeDays(numbers) }
        .onReceive(HomeDays.newTimes().receive(on: DispatchQueue.main)) { _ in
            days = HomeDays(state.allNumbers)
            times += 1
        }
        .onChange(of: state.history) { old, new in
            // The words of a deleted dictation go with it, and not only once
            // everything is counted again.
            if view == .word, new.count < old.count { (spoken, counted, asked) = (nil, nil, "") }
        }
        .task(id: view.readsTheLibrary ? Counted(history: state.history, times: times) : nil) {
            if view.readsTheLibrary { await count(Counted(history: state.history, times: times)) }
        }
    }

    /// What is counted. A corrected word is another count, so the page never
    /// goes on showing the one that was wrong.
    struct Counted: Equatable {
        let history: [HistoryEntry]
        let times: Int
    }

    /// A year of dictations is a book, and reading it is not for the main thread.
    /// Whoever leaves the page stops it.
    private func count(_ wanted: Counted) async {
        guard wanted != counted else { return }
        let reading = Task.detached(priority: .userInitiated) {
            SpokenFacts(counting: wanted.history.lazy.prefix { _ in !Task.isCancelled }.compactMap { $0.spokenTake })
        }
        let facts = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        guard !Task.isCancelled else { return }
        // A word that was corrected everywhere is no question any more.
        if let before = spoken?.word(asked), before.count > 0, facts.word(asked)?.count == 0 { asked = "" }
        (spoken, counted) = (facts, wanted)
    }

    private func tabs(_ views: [NumbersView], chosen: NumbersView) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            TextTabs(name: L10n.tr("Your numbers"), options: views, choice: chosen, title: { $0.title }) {
                window.numbersView = $0
            }
            Spacer(minLength: 0)
            Button(L10n.tr("Done"), action: window.leave)
                .buttonStyle(.pill(.quiet))
                .keyboardShortcut(window.key(.cancelAction))
        }
    }

    // MARK: - The answers

    /// `nil` while it is still being counted.
    private func answer(to view: NumbersView) -> NumbersAnswer? {
        switch view {
        case .days: days.map(NumbersAnswers.days)
        case .hours: spoken.map(NumbersAnswers.hours)
        case .pace: spoken.map(NumbersAnswers.pace)
        case .word: spoken.map { NumbersAnswers.word(chosenWord(in: $0), canAsk: !$0.isEmpty) }
        case .whispers: NumbersAnswers.whispers(state.whispersAndLips)
        case .lips: NumbersAnswers.lips(state.whispersAndLips, isOn: state.readsMyLips)
        case .year: nil
        }
    }

    private func chosenWord(in spoken: SpokenFacts) -> SpokenFacts.Word? {
        spoken.word(asked) ?? spoken.favourites.first
    }

    /// "214 ×", in the size of the question before it.
    private func second(_ view: NumbersView) -> String? {
        guard view == .word, let word = spoken.flatMap(chosenWord) else { return nil }
        return word.count > 0 ? NumbersAnswers.times(word.count) : L10n.mac("Not yet.")
    }

    /// The value in the sentence. The word can be changed: those said most are
    /// behind it.
    @ViewBuilder
    private func word(_ value: String, in view: NumbersView) -> some View {
        let role = shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence
        if view == .word, spoken?.favourites.isEmpty == false {
            SentenceWord(value: value, name: NumbersView.word.title, role: role) {
                ForEach(spoken?.favourites ?? [], id: \.text) { word in
                    Button(word.text + "  " + NumbersAnswers.times(word.count)) { asked = word.text }
                }
            }
        } else {
            Text(verbatim: value).written(role).fixedSize().accessibilityHidden(true)
        }
    }

    /// What an answer can be asked or helped with.
    @ViewBuilder
    private func extra(_ view: NumbersView) -> some View {
        if view == .word, let spoken, !spoken.isEmpty {
            WellField(title: spoken.favourites.isEmpty ? L10n.mac("One word") : L10n.mac("Another word"), text: $asked)
                .frame(maxWidth: 260)
        } else if view == .lips, !state.readsMyLips, state.showsReadsMyLipsSetting {
            Button(ReadsMyLipsCopy.title) { window.openSettings(.dictation, at: .readsMyLips) }
                .buttonStyle(.pill)
        }
    }

    // MARK: - From a reed to what was said

    /// What was deleted still counts, so a reed can have nothing to open.
    private func open(_ place: NumbersPlace) {
        switch place {
        case let .day(date): window.openFirst(of: date, in: state)
        case let .entry(id):
            guard state.history.contains(where: { $0.id == id }) else { return }
            window.scope = .all
            window.open(id)
        }
    }
}

/// The sentence, what else is true, and the field that shows the same.
private struct NumbersAnswerView<Value: View, Extra: View>: View {
    let answer: NumbersAnswer
    /// The question, for a screen reader.
    let name: String
    let second: String?
    let open: (NumbersPlace) -> Void
    @ViewBuilder let value: () -> Value
    @ViewBuilder let extra: () -> Extra
    /// The reed under the pointer, or the one the arrow keys reached.
    @State private var place: Int?
    @FocusState private var isFocused: Bool
    @Environment(\.windowShape) private var shape
    @Environment(\.layoutDirection) private var direction

    private var field: NumbersField { answer.field }
    private var last: Int { field.values.count - 1 }
    /// A field can become shorter than the place that was read out.
    private var shown: Int? { place.flatMap { field.values.indices.contains($0) && !answer.isEmpty ? $0 : nil } }
    private var reading: String? { shown.map(field.reading).flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        GeometryReader { sheet in
            VStack(alignment: .leading, spacing: 0) {
                words
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.top, 28)
                Spacer(minLength: 16)
                reeds
                    .frame(height: Self.height(in: sheet.size.height, isPond: field.below != nil))
                    // The Record button may not lie in the water.
                    .padding(.bottom, field.below == nil ? 0 : 16 + shape.lift)
            }
        }
    }

    /// The field takes what the words leave. At the water it stands on its
    /// middle, so it is taller.
    static func height(in sheet: CGFloat, isPond: Bool) -> CGFloat {
        min(isPond ? 420 : 380, max(120, sheet - (isPond ? 330 : 270)))
    }

    private var words: some View {
        let role = shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence
        let sentence = Sentence(answer.sentence)
        return VStack(alignment: .leading, spacing: 0) {
            SentenceLine(sentence: sentence, role: role, spoken: sentence.spoken([answer.value])) { _ in value() }
            // A number has no direction of its own, so in Hebrew it is given one.
            if let second { Text(verbatim: (direction == .rightToLeft ? "\u{200F}" : "") + second).written(role) }
            // One line of a day takes the place of the first of them, so
            // nothing jumps under the pointer.
            VStack(alignment: .leading, spacing: 2) {
                if let reading {
                    Text(verbatim: reading).written(WindowType.lead)
                    ForEach(answer.lines.dropFirst(), id: \.self) { Text($0).written(WindowType.lead, Bauspiel.Palette.secondary).hidden() }
                } else {
                    ForEach(answer.lines, id: \.self) { Text($0).written(WindowType.lead, Bauspiel.Palette.secondary) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
            extra().padding(.top, 16)
        }
    }

    private var reeds: some View {
        DayField(
            words: field.values, winds: field.winds, day: $place, sides: shape.side - 12, resting: field.resting, below: field.below
        )
        .contentShape(.rect)
        .onTapGesture(perform: openShown)
        .focusable(!answer.isEmpty, interactions: .activate)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
        .onMoveCommand(perform: move)
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            openShown()
            return .handled
        }
        .onChange(of: isFocused) { _, isFocused in if !isFocused { place = nil } }
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(field.reading(shown ?? field.resting ?? last))
        .accessibilityAdjustableAction { step in
            switch step {
            case .increment: go(1)
            case .decrement: go(-1)
            @unknown default: break
            }
        }
        .accessibilityAction { openShown() }
        .accessibilityHidden(answer.isEmpty)
    }

    private func openShown() {
        guard let shown, let place = field.opens(shown) else { return }
        open(place)
    }

    private func move(_ way: MoveCommandDirection) {
        let forward = direction == .rightToLeft ? MoveCommandDirection.left : .right
        guard way == .left || way == .right else { return }
        go(way == forward ? 1 : -1)
    }

    private func go(_ step: Int) { place = min(last, max(0, (shown ?? field.resting ?? last) + step)) }
}
