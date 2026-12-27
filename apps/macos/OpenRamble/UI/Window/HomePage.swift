import DictationCore
import LocalASR
import SwiftUI

/// What Ramble does in one sentence, whose words are its settings, and the days
/// below. While the person speaks the words come under the sentence, and the
/// reeds and the red sun stand where the days were.
struct HomePage: View {
    var state: AppState
    let window: WindowModel
    @State private var microphones = Microphones()
    @State private var need: HomeNeed?
    /// How much room the words take while nobody speaks, once that is known.
    @State private var words: CGSize?
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var canIntroduce: Bool {
        state.homeVisit == .waiting && state.microphoneGranted && state.modelState.isReady
            && state.canShowExample && !window.isTypingSearch && !window.isChoosingFiles
            && !(shape.isNarrow && shape.showsList)
    }

    var body: some View {
        let isTaking = state.dictationState != .idle
        let example = state.homeExample
        GeometryReader { place in
            let sheet = place.size.height
            let field = HomeLayout.days(in: sheet, hasCard: need != nil || example != nil, words: words?.height)
            PageWithFoot(foot: HomeLayout.foot(days: field)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if isTaking || state.isDictationReady || (example == nil && state.accessibilityGranted) {
                            HomeSentence(state: state, window: window, microphones: microphones)
                            UnderSentence(state: state, microphones: microphones, isTaking: isTaking)
                        } else if example == nil {
                            Text(L10n.tr("Dictation"))
                                .written(shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence)
                                .accessibilityAddTraits(.isHeader)
                        }
                        if let example {
                            if state.isDictationReady { Hairline().padding(.vertical, 16) }
                            HomeExampleView(state: state, window: window, example: example)
                        }
                        if let need, !isTaking {
                            NeedCard(state: state, need: need)
                                .padding(.top, 24)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, shape.side)
                    .padding(.top, shape.top)
                    .padding(.bottom, 24)
                    // Measured again when the person is done: the card may have
                    // gone meanwhile.
                    .onGeometryChange(for: CGSize?.self) { isTaking ? nil : $0.size } action: { new in
                        guard let new, new != words else { return }
                        // At the same width a card came or went, and the days
                        // go along with it. At another one the page opens, or
                        // the window is drawn wider, and they keep up at once.
                        withAnimation(still || new.width != words?.width ? nil : Bauspiel.Motion.move) { words = new }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .bottom) { SheetFade(edge: .bottom) }
            } bottom: {
                // It stays where it is while the person speaks, so the reeds of
                // the days do not grow again after every dictation.
                HomeFoot(state: state, window: window, field: field)
                    .opacity(isTaking ? 0 : 1)
                    .allowsHitTesting(!isTaking)
                    .accessibilityHidden(isTaking)
            }
            .overlay(alignment: .bottom) {
                if isTaking {
                    HomeStage(state: state)
                        .frame(height: HomeLayout.live(in: sheet))
                        .transition(.opacity)
                }
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: isTaking)
        .animation(still ? nil : Bauspiel.Motion.move, value: need)
        .background { NeedWatch(state: state, need: $need) }
        .onAppear { microphones.start(for: state) }
        .task(id: canIntroduce) {
            guard canIntroduce else { return }
            // NeedWatch gives permissions half a second to settle. No delayed
            // offer after a dictation, a recording or covering the window.
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, canIntroduce else { return }
            state.introduceOnHome(need: need)
        }
        .onDisappear {
            microphones.stop()
            if case .showing = state.homeVisit { state.quietHomeExample() }
        }
        .onChange(of: state.inputDeviceUID) { microphones.ask() }
    }
}

/// The two spoken lines are examples. The preview changes this view only.
private struct HomeExampleView: View {
    var state: AppState
    let window: WindowModel
    let example: HomeExample
    @State private var onlyMe = true
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if state.isDiarizationModelAvailable {
                    TextTabs<HomeExample>(
                        name: L10n.mac("Try an example"), options: [.voice, .recording],
                        choice: example, title: { $0.title }, choose: { _ = state.revisitHomeExample($0) }
                    )
                } else {
                    Text(HomeExample.recording.title).written(WindowType.textStrong)
                }
                Spacer(minLength: 4)
                Button(L10n.tr("Done")) {
                    state.rememberHomeExample()
                    state.quietHomeExample()
                }
                .buttonStyle(.pill(.quiet, height: 28))
            }
            if example == .voice {
                voice
            } else {
                recording
            }
        }
        .frame(maxWidth: 580, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.mac("Try an example"))
        .onChange(of: example) { onlyMe = true }
        .task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, state.isHistoryInFront(), state.homeExample != nil {
                state.rememberHomeExample()
            }
        }
    }

    @ViewBuilder
    private var voice: some View {
        FlowRow(spacing: 10, lineSpacing: 0) {
            Text(L10n.mac("Let’s meet at five.")).written(WindowType.wordsLong)
            Text(L10n.mac("Two coffees, please."))
                .strikethrough(onlyMe, color: Bauspiel.Palette.red)
                .written(WindowType.wordsLong, onlyMe ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
                .accessibilityHidden(onlyMe)
        }
        .animation(still ? nil : Bauspiel.Motion.slide, value: onlyMe)
        .accessibilityElement(children: .combine)
        Text(L10n.mac("Choose “Only me” to help keep nearby voices out of your text."))
            .written(WindowType.text, Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
        FlowRow(spacing: 8, lineSpacing: 4) {
            let other = onlyMe ? L10n.mac("Everyone here") : L10n.mac("Only me")
            Button(L10n.mac("Preview “%@”", other)) { onlyMe.toggle() }
                .buttonStyle(.pill(.soft))
                .accessibilityValue(onlyMe ? L10n.mac("Only me") : L10n.mac("Everyone here"))
            if let request = example.speakerSettings(onlyMe: state.isVoiceLockActive) {
                speakerSettings(request)
            }
        }
    }

    private func speakerSettings(_ request: WindowRequest) -> some View {
        Button(L10n.tr("Settings…")) { window.carryOut(request) }
            .buttonStyle(.pill(.quiet))
    }

    @ViewBuilder
    private var recording: some View {
        Text(L10n.mac("Click “%@” below to start a voice note.", L10n.tr("Record")))
            .written(WindowType.wordsLong)
            .fixedSize(horizontal: false, vertical: true)
        if let request = example.speakerSettings(onlyMe: state.isVoiceLockActive) {
            FlowRow(spacing: 8, lineSpacing: 4) {
                Text(L10n.mac("For a group, first choose “%@”.", L10n.mac("Everyone here")))
                    .written(WindowType.text, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                speakerSettings(request)
            }
        }
        if PermissionsPlan.needsPerson(state.systemAudioPermission) {
            Button(Setting.permissions.title) { window.openSettings(.privacy, at: .permissions) }
                .buttonStyle(.pill(.soft))
        } else if state.systemAudioMode == .enabled {
            Text(L10n.mac("For a call, click the arrow and choose “%@”.", L10n.mac("With this Mac’s sound")))
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Under the sentence

/// One line on what happens with the words. A microphone that is missing or
/// silent is said here instead, and while the person speaks the words
/// themselves come.
private struct UnderSentence: View {
    var state: AppState
    let microphones: Microphones
    let isTaking: Bool
    /// A dictation heard nothing, and why that may be.
    @State private var silence: String?
    @State private var hasWords = false

    var body: some View {
        let showsWords = isTaking && hasWords
        ZStack(alignment: .topLeading) {
            UnderLine(words: whileTaking, problem: microphones.missing ?? silence)
                .opacity(showsWords ? 0 : 1)
                .accessibilityHidden(showsWords)
            if isTaking, let take = state.shownTake {
                WordsAsTheyCome(state: state, take: take, hasWords: $hasWords)
            }
        }
        .onChange(of: state.lastNotice) { _, notice in
            silence = notice?.reason == .silentInput ? notice?.message : nil
        }
        // Words arrived: the microphone hears again. Another silent dictation
        // says nothing new, so it may not take the line away.
        .onChange(of: state.rambleStats.totalWords) { silence = nil }
        .onChange(of: state.inputDeviceUID) { silence = nil }
        .onChange(of: isTaking) { hasWords = false }
    }

    private var whileTaking: String? {
        HomeWords.whileTaking(state.dictationState, isHandsFree: state.isHandsFreeActive, key: state.hotkey.titleInSentence)
    }
}

private struct UnderLine: View {
    /// What to say instead of the line that is always there.
    let words: String?
    let problem: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if problem != nil {
                SignView(sign: .need, size: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }
            Text(problem ?? words ?? L10n.mac("Your words land at the cursor, in any app. Press twice to talk with your hands free."))
                .written(WindowType.lead, problem == nil ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 660, alignment: .leading)
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
    }
}

/// The words while they are being said, the newest in ink. Until the first one
/// comes, and where Ramble is not to show them, the line before stays.
private struct WordsAsTheyCome: View {
    var state: AppState
    @ObservedObject var take: OverlayModel
    @Binding var hasWords: Bool
    @State private var tail = LiveTail()

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !tail.isEmpty {
                LastLines {
                    words
                    Text(verbatim: "–\n–\n–\n–").hidden()
                    // That something left at the top needs no sign here.
                    Color.clear.frame(width: 0, height: 0)
                }
                .written(WindowType.words)
                .clipped()
                .environment(\.layoutDirection, tail.fresh.runsRightToLeft ? .rightToLeft : .leftToRight)
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.top, 28)
            }
        }
        .onChange(of: take.livePreview, initial: true) { _, words in
            if let words, !state.coverHistoryText {
                tail = LiveTail(words)
            } else if state.dictationState == .preparing || state.dictationState == .listening {
                // Taken away while the person speaks: a password field has the
                // caret, or the words are covered. After the key is up they
                // stay until they have landed.
                tail = LiveTail()
            }
            hasWords = !tail.isEmpty
        }
    }

    private var words: Text {
        let quiet: Text = Text(verbatim: tail.quiet).foregroundStyle(Bauspiel.Palette.caption)
        let fresh: Text = Text(verbatim: tail.fresh).foregroundStyle(Bauspiel.Palette.ink)
        return quiet + fresh
    }
}

// MARK: - The voice

/// The reeds and the sun of one dictation. The sun is red for as long as the
/// microphone is open, and a new dictation grows a new field.
private struct HomeStage: View {
    var state: AppState
    @State private var reeds = ReedMotion(size: .stage)

    var body: some View {
        let take = state.shownTake
        ReedsView(motion: reeds, phase: phase) { take?.loudness ?? 0 }
    }

    private var phase: ReedField.Phase {
        switch state.dictationState {
        case .preparing, .listening: state.isRamblePaused ? .paused : .listening
        case .transcribing, .inserting, .idle: .writing
        }
    }
}

/// Whoever shows the dictation that runs, and so knows its words and how loud it
/// is. Both change too often to be kept by the state of the app.
@MainActor
protocol TakeShowing: AnyObject {
    var shownTake: OverlayModel { get }
}

private extension AppState {
    var shownTake: OverlayModel? { (overlay as? any TakeShowing)?.shownTake }
}
