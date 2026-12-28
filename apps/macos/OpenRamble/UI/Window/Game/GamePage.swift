import AppKit
import DictationCore
import RambleCore
import SwiftUI
import UniformTypeIdentifiers

/// Reed aloud: a story of twelve pages read aloud while noisier guests join in.
/// Knows only `GameRunning`; wind and loudness go into the face and field as
/// closures so 20 Hz updates never rebuild the page.
struct GamePage: View {
    let game: any GameRunning
    /// Back to where the game was opened.
    let leave: () -> Void
    /// Maps Return and Escape to `nil` while typing in the sidebar search.
    var shortcut: (KeyboardShortcut) -> KeyboardShortcut? = { $0 }
    /// Asked when the game pauses or capture state changes, so VoiceOver does
    /// not speak into an opening dictation or recording.
    var isCaptureActive: @MainActor () -> Bool = { false }
    /// True while the first-time system-audio question sheet is over the game.
    var isSystemAudioIntroPresented = false
    /// Override for previews and tests; defaults to the app's interface language.
    var language: AppLanguage? = nil
    var announcer: (any AccessibilityAnnouncing)? = nil
    /// Override for tests so the end-screen counting timeout runs immediately.
    var countingWait: TimeInterval = GameRules.countingWait

    @State private var snapshot = GameSnapshot()
    @State private var hasSnapshot = false
    @State private var goose: GooseTexts?
    @State private var askedGoose = false
    @State private var isTimedOut = false
    @State private var isSaving = false
    @State private var savedPicture = false
    @State private var saveCount = 0
    @State private var saveProblem: String?
    @State private var announced: GameScreen?
    @State private var deferredAnnouncement: String?
    @State private var hasLeft = false

    @Environment(\.windowShape) private var shape
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var still

    /// The top of the sheet lies under the window's own bar, which takes the
    /// clicks. The header sits below it so Finish can always be pressed.
    private static let bar = WindowSize.bar - WindowSize.margin
    private static let scrollTop = "game-top"

    private struct SpokenKey: Equatable {
        let ready: Bool
        let screen: GameScreen
    }

    private struct GooseFetchKey: Equatable {
        let isReady: Bool
        let story: Int
    }

    private var activeLanguage: AppLanguage { language ?? L10n.shared.language }
    private var words: [String: String] { GameRules.words(for: activeLanguage) }
    private var numberLocale: Locale { language?.locale ?? locale }

    private var screen: GameScreen {
        switch snapshot.round {
        case .noise:
            GameRules.view(
                of: snapshot.gameView,
                story: snapshot.currentStory,
                outcome: snapshot.outcome,
                writing: snapshot.writing,
                goose: goose,
                problem: snapshot.problem,
                isTimedOut: isTimedOut,
                isStarting: snapshot.isStarting,
                offersOneLine: snapshot.gameView == nil && WhisperPair(set: snapshot.currentWhisperSet) != nil
            )
        case .whisper:
            GameRules.whisperView(
                of: snapshot.whisperView,
                set: snapshot.currentWhisperSet,
                outcome: snapshot.whisperOutcome,
                problem: snapshot.problem,
                isStarting: snapshot.isStarting,
                oneLine: snapshot.oneLine,
                writing: snapshot.writing,
                isTimedOut: isTimedOut
            )
        case .twoLanguages:
            GameRules.twoLanguagesView(
                of: snapshot.twoView,
                set: snapshot.currentTwoSet,
                outcome: snapshot.twoOutcome,
                writing: snapshot.writing,
                problem: snapshot.problem,
                isTimedOut: isTimedOut,
                isStarting: snapshot.isStarting
            )
        }
    }

    var body: some View {
        let current = screen
        let activeCapture = isCaptureActive()
        GeometryReader { place in
            VStack(spacing: 0) {
                PageWithFoot(foot: stageHeight(in: place.size.height, scene: current.scene), reachesUp: true) {
                    topContent(current)
                } bottom: {
                    GameField(
                        guests: current.stage.guests,
                        playing: current.stage.playing,
                        peeks: current.stage.peeks,
                        isLive: current.isLive,
                        wind: { [game] in game.wind() },
                        loud: { [game] in game.loud($0) }
                    )
                }
                footer(current)
            }
        }
        .overlay(alignment: .top) {
            // Front and End have no top header of their own; fade scrolled
            // text under the window's toolbar buttons when the list is hidden.
            if !shape.isListBeside, !current.showPages, !current.showCornerLeave {
                SheetFade(edge: .top, height: WindowSize.bar, closed: 0.6)
            }
        }
        .background { GameWatch(game: game, update: hear) }
        .onDisappear(perform: leaveOnce)
        .onChange(of: SpokenKey(ready: hasSnapshot, screen: current)) { _, now in
            if now.ready { announceIfNeeded(now.screen, captureActive: isCaptureActive()) }
        }
        .onChange(of: isSystemAudioIntroPresented, initial: true) { _, presented in
            if presented { game.say(.halt) }
        }
        .onChange(of: activeCapture) { _, active in
            guard !active, let pending = deferredAnnouncement else { return }
            deferredAnnouncement = nil
            if current.scene == .paused {
                (announcer ?? SystemAccessibilityAnnouncer()).announce(pending, urgent: false)
            }
        }
        .saysAloud(saveProblem)
        .task(id: current.scene == .over && current.isCounting) {
            guard current.scene == .over, current.isCounting else { return }
            try? await Task.sleep(for: .seconds(countingWait))
            if !Task.isCancelled { isTimedOut = true }
        }
        .task(id: GooseFetchKey(isReady: current.round == .noise && current.scene == .over && snapshot.writing == 0, story: snapshot.story)) {
            guard current.round == .noise, current.scene == .over, snapshot.writing == 0, !askedGoose else { return }
            askedGoose = true
            let heard = await game.overTheGoose()
            guard !Task.isCancelled else { return }
            goose = heard
        }
        .task(id: saveCount) {
            guard savedPicture else { return }
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            if !Task.isCancelled { savedPicture = false }
        }
    }

    // MARK: - Top and scrolling body

    @ViewBuilder
    private func topContent(_ screen: GameScreen) -> some View {
        if screen.showPages || screen.showCornerLeave {
            VStack(spacing: 0) {
                header(screen)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            pageBody(screen)
                        }
                        .id(Self.scrollTop)
                        .frame(maxWidth: 720, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, shape.side)
                        .padding(.top, 12)
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.automatic)
                    .clipped()
                    .onChange(of: screen.scene) { _, _ in proxy.scrollTo(Self.scrollTop, anchor: .top) }
                }
            }
        } else {
            ScrollViewReader { proxy in
                PageScroll(width: 720 + shape.side * 2, spacing: 14) {
                    VStack(alignment: .leading, spacing: 14) {
                        pageBody(screen)
                    }
                    .id(Self.scrollTop)
                }
                .onChange(of: screen.scene) { _, _ in proxy.scrollTo(Self.scrollTop, anchor: .top) }
            }
        }
    }

    private func header(_ screen: GameScreen) -> some View {
        ZStack {
            if screen.showPages {
                StoryReeds(lines: screen.lines, of: screen.of)
            }
            HStack {
                Spacer(minLength: 0)
                if screen.showCornerLeave {
                    let label = say("leave")
                    if !label.isEmpty {
                        Button(action: exitPage) { Text(verbatim: label) }
                            .buttonStyle(.pill(.quiet))
                            .keyboardShortcut(shortcut(.cancelAction))
                    }
                }
            }
        }
        .frame(minHeight: WindowSize.pill)
        .padding(.leading, shape.isListBeside ? shape.side : max(shape.side, 60))
        .padding(.trailing, shape.side)
        .padding(.top, shape.isListBeside ? 14 : Self.bar)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func pageBody(_ screen: GameScreen) -> some View {
        if let face = screen.face, let cueKey = screen.cue {
            let faceSize: CGFloat = shape.isNarrow ? 48 : 56
            HStack(spacing: 14) {
                FaceView(face, loud: { [game, still] in still ? 0 : game.wind() })
                    .frame(width: faceSize, height: faceSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: say(cueKey))
                        .written(WindowType.wordsLong)
                        .fixedSize(horizontal: false, vertical: true)
                    if let tag = screen.languageTag {
                        Text(verbatim: tag)
                            .written(WindowType.small, Bauspiel.Palette.caption)
                    }
                }
            }
        }

        sceneBody(screen)

        if screen.scene == .page || screen.scene == .done {
            GameWordsView(words: screen.words, pageText: screen.pageText)
        }

        if screen.hasHintRoom {
            let hintText = screen.hint.map(say) ?? ""
            Text(verbatim: hintText.isEmpty ? " " : hintText)
                .bauspiel(WindowType.lead, weight: .medium)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(minHeight: WindowType.lead.lineHeight, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(hintText.isEmpty)
        }

        if let problem = shownProblem(of: screen) {
            ProblemNote(problem)
        }
    }

    @ViewBuilder
    private func sceneBody(_ screen: GameScreen) -> some View {
        switch screen.scene {
        case .front:
            VStack(alignment: .leading, spacing: 12) {
                if let h1 = screen.h1 { titleView(say(h1)) }
                if snapshot.availableRounds.count > 1 {
                    roundRow()
                }
                ForEach(Array(screen.texts.enumerated()), id: \.offset) { _, item in
                    switch item {
                    case let .text(key):
                        leadView(say(key))
                    case let .story(key):
                        storyRow(templateKey: key)
                    }
                }
            }

        case .room, .missing, .paused:
            VStack(alignment: .leading, spacing: 12) {
                if let h1 = screen.h1 { titleView(say(h1)) }
                if let textKey = screen.text { leadView(say(textKey)) }
            }

        case .comes:
            VStack(alignment: .leading, spacing: 12) {
                if let beatenKey = screen.beaten { leadView(say(beatenKey)) }
                if let h1 = screen.h1 { titleView(say(h1)) }
            }

        case .over:
            VStack(alignment: .leading, spacing: 12) {
                if let h1 = screen.h1 { titleView(say(h1)) }
                let countText = GameRules.formatCount(screen.count, in: words, number: formatNumber)
                if !countText.isEmpty { leadView(countText) }
                let bonusText = GameRules.formatCount(screen.bonusCount, in: words, number: formatNumber)
                if !bonusText.isEmpty { leadView(bonusText) }
                let unwrittenText = GameRules.formatCount(screen.unwritten, in: words, number: formatNumber)
                if !unwrittenText.isEmpty { leadView(unwrittenText) }
                if !screen.readings.isEmpty {
                    leadView(screen.pageText)
                    ForEach(screen.readings) { reading in
                        readingBlock(reading)
                    }
                    if let tip = screen.text { leadView(say(tip)) }
                }
                if let goose = screen.goose {
                    gooseBlock(goose).padding(.top, 8)
                }
            }

        case .page, .done:
            EmptyView()
        }
    }

    private func titleView(_ text: String) -> some View {
        Text(verbatim: text)
            .written(shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func leadView(_ text: String) -> some View {
        Text(verbatim: text)
            .written(WindowType.lead, Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func roundRow() -> some View {
        let template = say("round")
        if !template.isEmpty {
            let label = GameRules.storyLabel(template)
            let pieces = GameRules.splitTemplate(template)
            let selection = Binding<GameRound>(
                get: { snapshot.round },
                set: { if $0 != snapshot.round { game.chooseRound($0) } }
            )
            FlowRow(spacing: 0, lineSpacing: 4) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    if piece == "{word}" {
                        ChangeWord(value: say(snapshot.round.wordKey), name: label, role: WindowType.lead) {
                            Picker(selection: selection) {
                                ForEach(snapshot.availableRounds, id: \.self) { option in
                                    Text(verbatim: say(option.wordKey)).tag(option)
                                }
                            } label: {
                                Text(verbatim: label)
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        .disabled(snapshot.isStarting)
                    } else {
                        Text(verbatim: piece)
                            .written(WindowType.lead, Bauspiel.Palette.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func storyRow(templateKey: String) -> some View {
        let titles = snapshot.deckTitles
        if let title = snapshot.currentDeckTitle, !titles.isEmpty {
            let template = say(templateKey)
            let label = GameRules.storyLabel(template)
            let pieces = GameRules.splitTemplate(template)
            let storySelection = Binding<Int>(
                get: { max(0, min(titles.count - 1, snapshot.deckSelection)) },
                set: { if $0 != snapshot.deckSelection { game.choose($0) } }
            )
            FlowRow(spacing: 0, lineSpacing: 4) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    if piece == "{word}" {
                        ChangeWord(value: title, name: label, role: WindowType.lead) {
                            Picker(selection: storySelection) {
                                ForEach(Array(titles.enumerated()), id: \.offset) { index, item in
                                    Text(verbatim: item).tag(index)
                                }
                            } label: {
                                Text(verbatim: label)
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        .disabled(snapshot.isStarting)
                    } else {
                        Text(verbatim: piece)
                            .written(WindowType.lead, Bauspiel.Palette.secondary)
                    }
                }
            }
        }
    }

    /// What Ramble wrote over the goose, and under it what it would have
    /// written without knowing the voice, matching `InTheCafe` in `VoicePage`.
    private func gooseBlock(_ goose: GameScreen.Goose) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: say(goose.withLabel))
                .written(WindowType.small, Bauspiel.Palette.caption)
            Text(verbatim: goose.withText)
                .written(shape.isNarrow ? WindowType.lead : WindowType.words)
                .padding(.top, 4)
            Text(verbatim: say(goose.withoutLabel))
                .written(WindowType.small, Bauspiel.Palette.caption)
                .padding(.top, 20)
            if !goose.withoutText.isEmpty {
                Text(verbatim: goose.withoutText)
                    .written(WindowType.text, Bauspiel.Palette.secondary)
                    .padding(.top, 4)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 760, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func readingBlock(_ reading: GameScreen.Reading) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: say(reading.id))
                    .written(WindowType.small, Bauspiel.Palette.caption)
                if let n = reading.matches?.n, let of = reading.matches?.of {
                    Text(verbatim: "\(formatNumber(n)) / \(formatNumber(of))")
                        .written(WindowType.small)
                        .accessibilityLabel(Text(verbatim: GameRules.formatCount(reading.matches, in: words, number: formatNumber)))
                    if let last = reading.previous {
                        Text(verbatim: "\(say("pairLast")) \(formatNumber(last)) / \(formatNumber(of))")
                            .written(WindowType.small, Bauspiel.Palette.caption)
                            .padding(.leading, 8)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if let placeholder = reading.placeholder {
                Text(verbatim: say(placeholder))
                    .written(WindowType.text, Bauspiel.Palette.secondary)
            } else if let heard = reading.heard {
                Text(verbatim: heard)
                    .written(WindowType.lead)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Footer

    private func footer(_ screen: GameScreen) -> some View {
        VStack(spacing: 10) {
            FlowRow(spacing: 10, lineSpacing: 10) {
                ForEach(screen.buttons) { button in
                    pillButton(button)
                }
            }
            .frame(minHeight: WindowSize.pillLarge)
            if let smallKey = screen.small {
                let smallText = say(smallKey)
                if !smallText.isEmpty {
                    Text(verbatim: smallText)
                        .written(WindowType.small, Bauspiel.Palette.caption)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, shape.side)
        .padding(.top, 10)
        .padding(.bottom, 24)
    }

    private func pillButton(_ button: GameScreen.Button) -> some View {
        let title = button.action == .keepPicture && savedPicture
            ? L10n.tr("Saved")
            : say(button.id)
        let kind: PillButtonStyle.Kind = switch button.kind {
        case .ink: .ink
        case .soft: .soft
        case .quiet: .quiet
        }
        let isDisabled = button.isDisabled || button.isBusy || (button.action == .keepPicture && isSaving)
        let key: KeyboardShortcut? = switch button.action {
        case .begin, .resume, .nextStory: shortcut(.defaultAction)
        case .leave: shortcut(.cancelAction)
        case .oneLine, .again, .next, .alone, .keepPicture: nil
        }
        return Button {
            guard !isDisabled else { return }
            perform(button.action)
        } label: {
            Text(verbatim: title)
        }
        .buttonStyle(.pill(kind, height: WindowSize.pillLarge))
        .disabled(isDisabled)
        .keyboardShortcut(key)
        .accessibilityHint(Text(verbatim: button.action == .oneLine ? say("oneLineHow") : ""))
    }

    /// Gives the field the proportions of `game.css` while keeping words and
    /// buttons readable in a low window.
    private func stageHeight(in sheet: CGFloat, scene: GameScreen.Scene) -> CGFloat {
        switch scene {
        case .front:
            min(300, max(96, sheet - 460))
        case .over:
            min(200, max(96, sheet * 0.20))
        case .room, .comes, .missing, .page, .done, .paused:
            shape.isNarrow
                ? min(240, max(130, sheet * 0.30))
                : min(300, max(160, sheet * 0.34))
        }
    }

    // MARK: - Actions and state

    private func say(_ key: String) -> String {
        GameRules.say(key, in: words)
    }

    private func formatNumber(_ value: Int) -> String {
        value.formatted(.number.locale(numberLocale))
    }

    private func shownProblem(of screen: GameScreen) -> String? {
        if let problem = screen.problem, !problem.isEmpty { return problem }
        return saveProblem
    }

    private static func isOver(_ snap: GameSnapshot) -> Bool {
        snap.scene == .over || snap.whisperView?.scene == .over || snap.twoView?.scene == .over
    }

    private func hear(_ next: GameSnapshot) {
        if Self.isOver(snapshot), !Self.isOver(next) {
            resetEndState()
        }
        snapshot = next
        hasSnapshot = true
    }

    private func resetEndState() {
        goose = nil
        askedGoose = false
        isTimedOut = false
        savedPicture = false
        saveProblem = nil
        deferredAnnouncement = nil
    }

    private func perform(_ action: GameScreen.Action) {
        switch action {
        case .begin:
            saveProblem = nil
            savedPicture = false
            game.begin()
        case .oneLine:
            game.tryOneLine()
        case .leave:
            exitPage()
        case .again:
            game.say(.again)
        case .next:
            game.say(.next)
        case .alone:
            game.say(.alone)
        case .resume:
            game.say(.resume)
        case .nextStory:
            saveProblem = nil
            savedPicture = false
            game.begin()
        case .keepPicture:
            keepPicture()
        }
    }

    private func leaveOnce() {
        guard !hasLeft else { return }
        hasLeft = true
        game.leave()
    }

    private func exitPage() {
        leaveOnce()
        leave()
    }

    private func announceIfNeeded(_ next: GameScreen, captureActive: Bool) {
        guard !words.isEmpty else { return }
        if next.scene != .paused { deferredAnnouncement = nil }
        let previous = announced
        announced = next
        guard let spoken = GameRules.announce(
            from: previous,
            to: next,
            words: words,
            number: formatNumber
        ) else { return }
        if captureActive {
            if next.scene == .paused { deferredAnnouncement = spoken }
            return
        }
        (announcer ?? SystemAccessibilityAnnouncer()).announce(
            spoken,
            urgent: next.scene == .paused || next.problem != nil
        )
    }

    private func keepPicture() {
        guard !isSaving, screen.scene == .over, !screen.isCounting else { return }
        let content = GameRules.cardContent(
            outcome: snapshot.outcome,
            story: snapshot.currentStory,
            lines: screen.lines,
            words: words,
            number: formatNumber
        )
        guard let image = GameCard.picture(
            lines: content.lines,
            beaten: content.beaten,
            title: content.title,
            head: content.head,
            text: content.text,
            game: content.game
        ), let png = Self.pngData(of: image) else {
            saveProblem = L10n.tr("Couldn’t save the file")
            return
        }
        isSaving = true
        saveProblem = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = GameRules.pictureFileName(game: content.game)
        panel.canCreateDirectories = true
        panel.begin { response in
            defer { isSaving = false }
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                saveProblem = nil
                savedPicture = true
                saveCount += 1
            } catch {
                saveProblem = L10n.tr("Couldn’t save the file") + " " + error.localizedDescription
            }
        }
    }

    private static func pngData(of image: NSImage) -> Data? {
        var rect = NSRect(origin: .zero, size: image.size)
        if let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff)
        else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// The one view that is made again for every sound. It draws nothing.
private struct GameWatch: View {
    let game: any GameRunning
    let update: (GameSnapshot) -> Void

    var body: some View {
        let now = GameSnapshot(
            round: game.round,
            availableRounds: game.availableRounds,
            stories: game.stories,
            story: game.story,
            view: game.view,
            outcome: game.outcome,
            whisperSets: game.whisperSets,
            whisperSet: game.whisperSet,
            whisperView: game.whisperView,
            whisperOutcome: game.whisperOutcome,
            oneLine: game.oneLine,
            twoSets: game.twoSets,
            twoSet: game.twoSet,
            twoView: game.twoView,
            twoOutcome: game.twoOutcome,
            writing: game.writing,
            isStarting: game.isStarting,
            problem: game.problem
        )
        Color.clear
            .onChange(of: now, initial: true) { _, next in update(next) }
            .accessibilityHidden(true)
    }
}

/// What is read aloud: grey until the voice comes through, then ink, and once
/// done understood words stay ink while missed words go pale.
private struct GameWordsView: View {
    let words: [GameScreen.Word]
    let pageText: String
    @Environment(\.windowShape) private var shape

    var body: some View {
        text
            .bauspiel(shape.isNarrow ? WindowType.wordsLong : WindowType.words)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: pageText))
    }

    private var text: Text {
        words.reduce(Text(verbatim: "")) { result, token in
            let part: Text = Text(verbatim: token.text)
                .foregroundStyle(token.isWord && token.isInk ? Bauspiel.Palette.ink : Bauspiel.Palette.caption)
            return result + part
        }
    }
}
