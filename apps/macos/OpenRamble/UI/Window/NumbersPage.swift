import Combine
import DictationCore
import SwiftUI

/// Seven questions about how somebody speaks: when, how fast, with which words,
/// how quietly, and what the lips had to do with it. Three of them are tabs and
/// the rest is behind the dots beside those. A sentence answers, and the bars
/// under it show the same. The one under the pointer says the rest.
///
/// The days and the year are the totals that stay when a dictation goes. The
/// hours, the pace and the words are counted anew from the dictations that are
/// here, and whispers and lips from the day this page came.
struct NumbersPage: View {
    /// The words, the bars and the tabs end at one edge.
    static let width = HomeLayout.width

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
            counted: state.whispersAndLips,
            hasYear: days?.year != nil || days == nil
        )
        let view = views.contains(window.numbersView) ? window.numbersView : .days
        VStack(alignment: .leading, spacing: 0) {
            head(views, chosen: view)
                .frame(maxWidth: Self.width, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, shape.side)
            if view == .year {
                if let year = days?.year {
                    YearSheet(year: year)
                        .frame(maxWidth: Self.width)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                        .padding(.horizontal, shape.side)
                } else {
                    Spacer(minLength: 0)
                }
            } else if let answer = answer(to: view) {
                NumbersAnswerView(
                    answer: answer, name: view.title, second: second(view), leadsTo: whatWasSaid, open: open
                ) {
                    word(answer.value, in: view)
                } extra: {
                    extra(view)
                }
                // Another question is another chart.
                .id(view)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The way back, the name of the page and the questions, in one line where they fit.
    private func head(_ views: [NumbersView], chosen: NumbersView) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                name
                Spacer(minLength: 0)
                // The name takes no more than it needs, or the tabs would break into two lines here.
                questions(views, chosen: chosen).fixedSize()
            }
            VStack(alignment: .leading, spacing: 16) {
                name
                questions(views, chosen: chosen)
            }
        }
    }

    private var name: some View {
        // Only Home opens this page.
        OpenedTitle(L10n.mac("Numbers"), from: L10n.mac("Home"), shortcut: window.key(.cancelAction), back: window.leave)
    }

    private func questions(_ views: [NumbersView], chosen: NumbersView) -> some View {
        let more = views.filter { !$0.isTab }
        return QuestionRow(isTab: chosen.isTab, hasMore: !more.isEmpty) {
            TextTabs(
                name: L10n.tr("Your numbers"), options: views.filter(\.isTab), choice: chosen, title: { $0.title }
            ) { window.numbersView = $0 }
        } dots: {
            MoreMenu { rest(more, chosen: chosen) }
        } open: {
            OpenQuestion(title: chosen.title) { rest(more, chosen: chosen) }
        }
    }

    private func rest(_ more: [NumbersView], chosen: NumbersView) -> some View {
        ForEach(more, id: \.self) { view in
            Toggle(view.title, isOn: Binding(
                get: { view == chosen }, set: { if $0 { window.numbersView = view } }
            ))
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
        case .lips: NumbersAnswers.lips(state.whispersAndLips)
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

    // MARK: - From a bar to what was said

    /// What was deleted still counts, so a bar can have nothing to open.
    private func whatWasSaid(at place: NumbersPlace) -> UUID? {
        switch place {
        case let .day(date): window.first(of: date, in: state)
        case let .entry(id): state.history.contains { $0.id == id } ? id : nil
        }
    }

    private func open(_ id: UUID) {
        window.scope = .all
        window.open(id)
    }
}

/// The tabs, and beside them the dots, or the question that was chosen behind them. The glass of the
/// dots becomes that of the question.
private struct QuestionRow<Tabs: View, Dots: View, Open: View>: View {
    private static var gap: CGFloat { 8 }

    let isTab: Bool
    let hasMore: Bool
    @ViewBuilder let tabs: () -> Tabs
    @ViewBuilder let dots: () -> Dots
    @ViewBuilder let open: () -> Open
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        FloatingGroup(spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                tabs().piece("tabs", of: glass)
                if hasMore {
                    if isTab { dots().piece("more", of: glass) } else { open().piece("more", of: glass) }
                }
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: isTab)
    }
}

/// Where the dots were while one of the questions behind them is open: its name, marked as a chosen
/// tab is, and the Mac's own sign for a menu.
private struct OpenQuestion<Items: View>: View {
    let title: String
    @ViewBuilder let items: () -> Items
    @FocusState private var isFocused: Bool

    /// Between the mark and the edge of the glass, as in the tabs beside it.
    private var inset: CGFloat { 4 }

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                Text(title).bauspiel(WindowType.button, weight: .medium).lineLimit(1)
                ToolIcon(symbol: "chevron.up.chevron.down", size: 12)
            }
            .accessibilityElement(children: .combine)
            .foregroundStyle(Bauspiel.Palette.ink)
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: WindowSize.pill - 2 * inset)
            .background(Bauspiel.Palette.wellHi, in: Capsule(style: .circular))
            .padding(inset)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isFocused)
        .modifier(FocusRing(shape: .capsule, isShown: isFocused))
        .floats(answersPress: true)
        .help(L10n.tr("More"))
        .accessibilityLabel(L10n.tr("More"))
        .accessibilityValue(title)
    }
}

/// The sentence, what else is true, and the bars that show the same.
private struct NumbersAnswerView<Value: View, Extra: View>: View {
    let answer: NumbersAnswer
    /// The question, for a screen reader.
    let name: String
    let second: String?
    let leadsTo: (NumbersPlace) -> UUID?
    let open: (UUID) -> Void
    @ViewBuilder let value: () -> Value
    @ViewBuilder let extra: () -> Extra
    /// The bar under the pointer, or the one the arrow keys reached.
    @State private var place: Int?
    @FocusState private var isFocused: Bool
    @Environment(\.windowShape) private var shape
    @Environment(\.layoutDirection) private var direction

    private var field: NumbersField { answer.field }
    /// A field can become shorter than the place that was read out.
    private var shown: Int? { place.flatMap { field.counts($0) && !answer.isEmpty ? $0 : nil } }
    /// The bar in ink, which a screen reader reads: that one, or the one that the sentence speaks of.
    private var read: Int { shown ?? field.inInk }
    /// What was said there, if it is still here.
    private var target: UUID? {
        field.values.indices.contains(read) ? field.opens(read).flatMap(leadsTo) : nil
    }
    private var reading: String? { shown.map(field.reading).flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        let under = HomeLayout.under(lift: shape.lift)
        GeometryReader { sheet in
            ScrollView {
                BarsUnderWords(page: sheet.size.height - 28 - under) {
                    words
                    if !answer.isEmpty { chart }
                }
                .frame(maxWidth: NumbersPage.width, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, shape.side)
                .padding(.top, 28)
                .padding(.bottom, under)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(DeskFade(hasHead: true))
        }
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

    /// The bars, and what the first, the middle and the last of them stand for, on a pane.
    private var chart: some View {
        VStack(spacing: 8) {
            bars
            UnderBars(count: field.values.count) {
                Text(field.marks.first)
                Text(field.marks.middle)
                Text(field.marks.last)
            }
            .lineLimit(1)
            .written(WindowType.tiny, Bauspiel.Palette.secondary)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .modifier(Pane())
    }

    private var bars: some View {
        NumbersBars(
            values: field.values, below: field.below, inInk: field.inInk,
            place: Binding(get: { shown }, set: { place = $0 })
        )
        .contentShape(.rect)
        .onTapGesture {
            if let id = field.tapped(at: place).flatMap(leadsTo) { open(id) }
        }
        .focusable(interactions: .activate)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
        .onMoveCommand(perform: move)
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            openRead()
            return .handled
        }
        .onChange(of: isFocused) { _, isFocused in if !isFocused { place = nil } }
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(field.reading(read))
        .accessibilityAdjustableAction { step in
            switch step {
            case .increment: go(1)
            case .decrement: go(-1)
            @unknown default: break
            }
        }
        // Offered only at a bar that leads somewhere.
        .accessibilityActions { if target != nil { Button(L10n.tr("Show"), action: openRead) } }
    }

    private func openRead() {
        if let target { open(target) }
    }

    private func move(_ way: MoveCommandDirection) {
        let forward = direction == .rightToLeft ? MoveCommandDirection.left : .right
        guard way == .left || way == .right else { return }
        go(way == forward ? 1 : -1)
    }

    private func go(_ step: Int) {
        let next = read + step
        place = field.counts(next) ? next : read
    }
}

/// The first mark begins where the bars do, the last ends with them, and the middle one stands under
/// the bar it speaks of. Of an even number of bars that is not the middle of the page.
private struct UnderBars: Layout {
    let count: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let tallest = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 0, height: tallest)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let middle = (CGFloat(count / 2) + 0.5) / CGFloat(max(1, count))
        for (mark, x, anchor) in [
            (subviews[0], bounds.minX, UnitPoint.topLeading),
            (subviews[1], bounds.minX + bounds.width * middle, .top),
            (subviews[2], bounds.maxX, .topTrailing),
        ] {
            mark.place(at: CGPoint(x: x, y: bounds.minY), anchor: anchor, proposal: .unspecified)
        }
    }
}

/// The words, and right under them the bars. Those take what is left of the page, so the line they
/// stand on has the same place for every question. On a tall page both end where they are still seen
/// at one look.
private struct BarsUnderWords: Layout {
    /// What the page has for both.
    let page: CGFloat

    /// `most` is for both together.
    private static let gap: CGFloat = 28, least: CGFloat = 160, most: CGFloat = 520

    private func heights(_ subviews: Subviews, in width: CGFloat?) -> (words: CGFloat, bars: CGFloat) {
        let words = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        guard subviews.count > 1 else { return (words, 0) }
        return (words, max(Self.least, min(Self.most, page) - words - Self.gap))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let tall = heights(subviews, in: proposal.width)
        return CGSize(width: proposal.width ?? 0, height: tall.words + (tall.bars > 0 ? Self.gap + tall.bars : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tall = heights(subviews, in: bounds.width)
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        guard subviews.count > 1 else { return }
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + tall.words + Self.gap),
            proposal: ProposedViewSize(width: bounds.width, height: tall.bars)
        )
    }
}

/// An ordinary bar chart that stands still: one bar for each place, as tall as its value. The one
/// that is read out is in ink, and with nobody there that is the one the sentence speaks of, or the
/// newest. Under the pointer it says its number.
private struct NumbersBars: View {
    let values: [Int]
    /// A part of each of them, under the line on which they stand.
    let below: [Int]?
    let inInk: Int
    @Binding var place: Int?

    /// The widest a bar gets, its share of the room it has, the lowest that is seen, and what the
    /// number over the tallest one takes.
    private static let widest: CGFloat = 22, share: CGFloat = 0.72, least: CGFloat = 3, label: CGFloat = 20
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { room in
            let up = CGFloat(max(1, values.max() ?? 1)), down = CGFloat(below?.max() ?? 0)
            // How tall one word is, over the line and under it.
            let unit = max(0, room.size.height - Self.label - 1) / (up + down)
            let width = min(Self.widest, max(2, room.size.width / CGFloat(max(1, values.count)) * Self.share))
            let chosen = place ?? inInk
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(values.indices, id: \.self) { index in
                        VStack(spacing: 4) {
                            if index == place { number(values[index]) }
                            bar(values[index], width: width, unit: unit, isChosen: index == chosen, hangs: false)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: Self.label + up * unit, alignment: .bottom)
                Rectangle().fill(Bauspiel.Palette.hairline).frame(height: 1)
                if let below {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(below.indices, id: \.self) { index in
                            bar(below[index], width: width, unit: unit, isChosen: index == chosen, hangs: true)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: down * unit, alignment: .top)
                }
            }
            .contentShape(.rect)
            .modifier(Strokes { stroke in point(stroke?.x, width: room.size.width) })
        }
    }

    /// It is wider than a bar, and takes no room from those beside it.
    private func number(_ value: Int) -> some View {
        Text(verbatim: NumbersAnswers.number(value))
            .bauspiel(WindowType.tiny, weight: .medium)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize()
            .frame(width: 0, height: Self.label - 4)
    }

    /// Round where it ends, and flat where it stands on the line or hangs from it. Of nothing there
    /// is no bar.
    private func bar(_ value: Int, width: CGFloat, unit: CGFloat, isChosen: Bool, hangs: Bool) -> some View {
        let round = min(4, width / 2)
        return UnevenRoundedRectangle(
            topLeadingRadius: hangs ? 0 : round, bottomLeadingRadius: hangs ? round : 0,
            bottomTrailingRadius: hangs ? round : 0, topTrailingRadius: hangs ? 0 : round, style: .continuous
        )
        .fill(isChosen ? Bauspiel.Palette.ink : others)
        .frame(width: width, height: value > 0 ? max(Self.least, CGFloat(value) * unit) : 0)
    }

    /// Pale, so that fifty of them are one calm shape and the one in ink is seen at once.
    private var others: Color {
        contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.ink.opacity(0.3)
    }

    private func point(_ x: CGFloat?, width: CGFloat) {
        guard let x, width > 0, !values.isEmpty else {
            place = nil
            return
        }
        let under = Int(min(x / width, 0.9999) * CGFloat(values.count))
        if place != under { place = under }
    }
}
