import AppKit
import Combine
import DictationAudio
import DictationCore
import LocalASR
import Observation
import SwiftUI

/// First-start onboarding: the walk around Ramble (`AroundPage`), and for
/// whoever comes back to it the list of what it needs, with an optional Voice
/// Lock step and a live first-sentence "Try it" beat.
struct WelcomePage: View {
    var state: AppState
    let window: WindowModel
    /// Asked for by a person who has all of this already. Nothing of theirs is
    /// changed by it.
    @State private var isAgain = false
    @State private var isTeaching = false
    /// The voice is known, and the speech model came after the lesson.
    @State private var isInCafe = false
    @State private var localTrial = WelcomeLocalTrial()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if isTeaching {
                VoicePage(state: state, window: window, leave: { isTeaching = false }, isOver: isInCafe)
            } else if window.welcomeStage == .around {
                AroundPage(state: state, window: window, isAgain: isAgain, localTrial: localTrial, leave: leave)
            } else if window.welcomeStage == .tryIt {
                tryItPage
            } else {
                setupPage
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: window.welcomeStage)
        .onAppear {
            if state.hasCompletedOnboarding { isAgain = true }
        }
        .onDisappear {
            localTrial.cancel()
            state.endPractice()
            state.forgetLesson()
            if !isAgain, state.microphoneGranted, state.accessibilityGranted, state.modelState.isReady {
                state.finishOnboarding()
            }
        }
        .onChange(of: state.onboardingLaunchRequest, initial: true) { _, request in
            guard let request else { return }
            isAgain = request.isReplay
            window.around = AroundWalk()
            window.welcomeStage = request.isReplay ? .around : .setup
            state.consumeOnboardingLaunchRequest()
        }
    }

    // MARK: - Beat 1: Essentials setup

    private var setupPage: some View {
        GeometryReader { sheet in
            let place = WelcomePlace(sheet: sheet.size.height, moreRows: moreRows)
            let compact = sheet.size.height < 750
            PageWithFoot(foot: place.foot, reachesUp: true) {
                WordsOverWayOut {
                    ScrollView {
                        setupWords(compact: compact)
                            .frame(maxWidth: 636, alignment: .leading)
                            .padding(.horizontal, 32)
                            .padding(.top, place.top)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // A row can end right at the edge, and then nothing else tells
                    // that there are more.
                    .scrollIndicatorsFlash(onAppear: true)
                    WayOut(
                        state: state,
                        isAgain: isAgain,
                        tryIt: { window.welcomeStage = .tryIt },
                        leave: leave
                    )
                    .frame(maxWidth: 636, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, compact ? 12 : 24)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
                }
            } bottom: {
                GrowingReeds(state: state, place: place)
            }
        }
        .overlay(alignment: .topTrailing) {
            LanguageWord().padding(.top, WindowSize.bar).padding(.trailing, 32)
        }
        .background {
            if isAgain {
                Button("", action: leave)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func setupWords(compact: Bool) -> some View {
        let title = compact ? WindowType.sentenceNarrow : WindowType.welcome
        return VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            VStack(alignment: .leading, spacing: compact ? 6 : 10) {
                Text(L10n.mac("Talk instead of typing."))
                    .written(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.mac("Ramble writes what you say. It all happens on this Mac."))
                    .written(WindowType.lead, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, compact ? 2 : 6)

            MicrophoneStep(state: state)
            TypingStep(state: state)
            ModelStep(state: state)
            if let voice {
                let action = voice.action(canVisitCafe: state.canVisitCafe)
                VoiceStep(step: voice, action: action) {
                    if action == .onlyMe {
                        _ = state.writeOnlyMe(true)
                        return
                    }
                    state.pendingVoiceLockExtraMark = nil
                    isInCafe = action == .cafe
                    isTeaching = true
                }
            }
            MoreModels(state: state)
        }
    }

    /// What stands under the three things everybody needs.
    private var moreRows: Int {
        [voice != nil, state.upgradeState != nil, state.isHebrewModelAvailable && state.offersHebrewModelInSetup]
            .count { $0 } + state.secondEars.shown.count
    }

    // MARK: - Beat 2: Live "Try dictation"

    private var tryItPage: some View {
        WelcomeTryItView(
            state: state,
            window: window,
            isAgain: isAgain,
            localTrial: localTrial,
            back: {
                localTrial.cancel()
                window.welcomeStage = .setup
            },
            finish: leave
        )
    }

    private var voice: WelcomeVoice? {
        WelcomeVoice(
            isAvailable: state.isDiarizationModelAvailable,
            isKnown: state.knowsVoice,
            isFiltering: state.isVoiceLockActive,
            voiceModel: state.diarizationModelState,
            speechModel: state.modelState
        )
    }

    private func leave() {
        localTrial.cancel()
        if isAgain {
            window.leave()
        } else {
            state.finishOnboarding()
            window.go(to: .home)
        }
    }
}

// MARK: - Live "Try dictation" beat

struct WelcomeTryItView: View {
    var state: AppState
    @Bindable var window: WindowModel
    let isAgain: Bool
    var localTrial: WelcomeLocalTrial
    /// On the walk around Ramble only what is said and the pad are drawn here.
    /// The title, the buttons and the field belong to the scene.
    var dare: WelcomeDare?
    var isCompact = false
    /// The wind takes what the lips sent away.
    var blow: () -> Void = {}
    var back: () -> Void = {}
    var finish: () -> Void = {}

    @FocusState private var padFocused: Bool
    @State private var focusAnchor = ScratchpadFocusAnchor()
    @State private var reeds = ReedMotion(size: .stage)
    @State private var liveTail = LiveTail()
    @State private var trialTake = WelcomeTrialTake()
    @State private var hasUsedVoice = false
    /// What was said about the last try, where nothing came of it.
    @State private var missed: DictationNotice?
    /// A try is over, and by now its words would be here.
    @State private var hasTried = false
    @State private var isTakenBack = false
    /// On the walk only this sentence is uncovered, and History stays covered.
    @State private var revealedSentence: String?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still

    private var mode: WelcomeTrialRules.Mode {
        WelcomeTrialRules.mode(accessibilityGranted: state.accessibilityGranted)
    }

    private var isTrialDictating: Bool {
        trialTake.isActive(dictationState: state.dictationState, currentSession: state.currentDictationSession)
    }
    private var isListening: Bool {
        (isTrialDictating && (state.dictationState == .preparing || state.dictationState == .listening))
            || localTrial.phase == .listening
    }
    /// The red dot asks the person to speak, so it waits for the microphone, as the panel does.
    private var saysListening: Bool {
        isListening && (state.microphoneHears && !state.isRamblePaused || localTrial.phase == .listening)
    }
    private var isWriting: Bool {
        (isTrialDictating && (state.dictationState == .transcribing || state.dictationState == .inserting))
            || localTrial.phase == .transcribing
    }
    private var isBusy: Bool { isListening || isWriting }
    /// A line that is read for a lesson isn't answered with what was heard.
    private var hasSentence: Bool {
        dare?.line == nil && WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText)
    }
    private var isCovered: Bool {
        state.coverHistoryText && hasSentence && revealedSentence != window.welcomeTrialText
    }

    /// What the lips changed, only where they changed something.
    private var windy: WindLine? {
        guard hasSentence, dare == .lips, let line = signs?.line, !line.isCalm else { return nil }
        return line
    }

    /// What Ramble told of the sentence in this pad, and not of one that went
    /// into another app since.
    private var signs: AppState.PadSigns? {
        guard let signs = state.padSigns, trialTake.session.map({ $0 == signs.session }) ?? true else { return nil }
        return signs
    }

    /// What was inserted waits until it is known what the lips did, or the end of
    /// it would be seen first.
    private var showsEditor: Bool { hasSentence && windy == nil && !(dare == .lips && isBusy) }

    @ViewBuilder
    private var page: some View {
        if dare == nil {
            wholePage
        } else {
            VStack(alignment: .leading, spacing: 14) {
                leadLine
                otherMicrophone
                scratchpad(compact: isCompact)
            }
        }
    }

    private var wholePage: some View {
        GeometryReader { sheet in
            let compact = sheet.size.height < 700
            let foot = min(200, max(76, sheet.size.height - (compact ? 450 : 510)))
            PageWithFoot(foot: foot, reachesUp: true) {
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 14 : 18) {
                        headline(compact: compact)
                        leadLine
                        otherMicrophone
                        scratchpad(compact: compact)
                        actions
                    }
                    .frame(maxWidth: 636, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, compact ? 76 : 96)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            } bottom: {
                reedsFoot
            }
        }
        .overlay(alignment: .topTrailing) {
            LanguageWord().padding(.top, WindowSize.bar).padding(.trailing, 32)
        }
    }

    var body: some View {
        page
        .onAppear {
            if dare == .lips { state.isPadAsking = true }
            if dare?.line != nil { state.readingPad = focusAnchor }
            if mode == .dictation {
                padFocused = true
            }
        }
        .onDisappear {
            if dare == .lips { state.isPadAsking = false }
            localTrial.cancel()
            trialTake.reset()
            liveTail = LiveTail()
        }
        .onChange(of: state.dictationState, initial: true) { _, _ in
            observeTrialTake()
        }
        .onChange(of: state.currentDictationSession, initial: true) { _, _ in
            observeTrialTake()
        }
        .onChange(of: padFocused) { _, _ in
            observeTrialTake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            observeTrialTake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            observeTrialTake()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didActivateApplicationNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            observeTrialTake()
        }
        .onChange(of: isTrialDictating) { _, active in
            if !active { liveTail = LiveTail() }
        }
        .task(id: isTrialDictating) {
            guard !isTrialDictating, trialTake.session != nil else { return }
            try? await Task.sleep(for: .seconds(0.4))
            guard !Task.isCancelled else { return }
            hasTried = true
        }
        .onChange(of: window.welcomeTrialText) { _, _ in revealedSentence = nil }
        .onChange(of: state.coverHistoryText) { _, covered in
            revealedSentence = nil
            if covered { liveTail = LiveTail() }
        }
        .onChange(of: isCovered) { _, covered in
            if !covered, mode == .dictation, !hasSentence {
                padFocused = true
            }
        }
        .onChange(of: isListening) { _, listening in
            guard listening else { return }
            hasUsedVoice = true
            missed = nil
            hasTried = false
            // A second try stands there alone.
            if dare != nil { window.welcomeTrialText = "" }
        }
        .onChange(of: state.lastNotice) { _, notice in
            guard let notice, notice.wordsDidNotLand, trialTake.session != nil else { return }
            missed = notice
        }
        .task(id: windy) {
            isTakenBack = false
            guard windy != nil else { return }
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            isTakenBack = true
            blow()
        }
        .onChange(of: state.lastDictation) { _, latest in
            guard let latest,
                  trialTake.acceptsCompletion(
                      session: latest.session,
                      targetPID: latest.targetProcessIdentifier
                  )
            else { return }
            let text = latest.insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if !window.welcomeTrialText.contains(text) {
                window.welcomeTrialText = window.welcomeTrialText.isEmpty ? text : "\(window.welcomeTrialText) \(text)"
            }
        }
        .background {
            if isTrialDictating, let take = state.shownTake {
                WelcomeLivePreviewWatch(state: state, take: take, liveTail: $liveTail) {
                    observeTrialTake()
                }
            }
        }
    }

    private func headline(compact: Bool) -> some View {
        HoldAndSpeak(state: state, role: compact ? WindowType.sentenceNarrow : WindowType.welcome)
    }

    @ViewBuilder
    private var otherMicrophone: some View {
        let isWrongForTheLips = hasSentence && dare == .lips && signs?.lips == .without(.notAimed)
        if !isBusy, isWrongForTheLips || !hasSentence && (isDeaf || localTrial.miss == .deaf) {
            ListeningMicrophone(state: state)
        }
    }

    /// The microphone brought no sound, so another one may help.
    private var isDeaf: Bool { missed?.reason == .silentInput }

    /// Why the last try brought no words.
    private var whyNothingCame: String? {
        guard !isBusy, !hasSentence else { return nil }
        // Whether a line was heard is told by the lesson, and here only what has to be repaired.
        if dare?.line != nil { return missed.flatMap { $0.kind == .info ? nil : WelcomeTrialRules.missed($0) } }
        let empty = state.emptyTake
        return WelcomeTrialRules.whyNothingCame(
            dare, notice: missed, hasTried: hasTried,
            why: empty.flatMap { $0.session == trialTake.session ? $0.why : nil }, obstacle: state.lipsObstacle,
            isSoundless: state.isTrying(.onlyLips)
        ) ?? localTrial.miss?.text
    }

    private var leadLine: some View {
        let dictationState = isTrialDictating ? state.dictationState : .idle
        let text = if let dare {
            WelcomeTrialRules.leadOnTheWalk(
                dare,
                mode: mode,
                hasSentence: hasSentence,
                lips: signs?.lips,
                isSoundless: state.isTrying(.onlyLips),
                missed: whyNothingCame,
                dictationState: dictationState,
                isHandsFree: state.isHandsFreeActive,
                hotkeyInSentence: state.hotkey.titleInSentence,
                hotkeyShort: state.hotkey.shortTitle
            )
        } else {
            WelcomeTrialRules.lead(
                mode: mode,
                hasSentence: hasSentence,
                missed: whyNothingCame,
                dictationState: dictationState,
                isHandsFree: state.isHandsFreeActive,
                hotkeyInSentence: state.hotkey.titleInSentence,
                hotkeyShort: state.hotkey.shortTitle
            )
        }
        let isDone = hasSentence && !isBusy
            && WelcomeTrialRules.isDone(dare, lips: signs?.lips)
        // Who can't see the line under the words of the lips hears them here.
        let underlined = dare == .lips && hasSentence && signs?.lips == .brought ? signs?.line?.arrivals : nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if isDone {
                ToolIcon(symbol: "checkmark", size: 16)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityHidden(true)
            }
            Text(text)
                .written(WindowType.lead, hasSentence && !isBusy ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [text, underlined].compactMap(\.self).joined(separator: " ")))
        // Of a first sentence that isn't only a try, the message tells the same.
        .saysAloud(isAgain ? whyNothingCame : nil)
    }

    private func scratchpad(compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let borderColor: Color = if saysListening {
            Bauspiel.Palette.live.opacity(0.55)
        } else if contrast == .increased {
            Bauspiel.Palette.edge
        } else {
            Bauspiel.Palette.hairline
        }
        return VStack(alignment: .leading, spacing: 10) {
            scratchpadHeader
            scratchpadBody(compact: compact)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Bauspiel.Palette.well, in: shape)
        .overlay {
            shape.strokeBorder(borderColor, lineWidth: saysListening ? 1.5 : 1)
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: saysListening)
    }

    private var scratchpadHeader: some View {
        HStack(spacing: 8) {
            if saysListening {
                Circle()
                    .fill(Bauspiel.Palette.live)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(L10n.tr("Listening"))
                    .written(WindowType.smallStrong)
            } else if isListening {
                // Paused, or the microphone isn't there yet: nobody is asked to speak now.
                Text(state.isRamblePaused ? L10n.tr("Paused") : L10n.tr("Turning on the microphone"))
                    .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            } else if isWriting {
                WritingSign()
                Text(L10n.mac("Writing"))
                    .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            } else if hasSentence {
                ToolIcon(symbol: "checkmark", size: 14)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityHidden(true)
                Text(dare == nil || dare == .speak ? L10n.mac("Your first sentence") : L10n.tr("Your words"))
                    .written(WindowType.smallStrong)
            } else {
                Text(WelcomeTrialRules.askFor(dare ?? .speak))
                    .written(WindowType.smallStrong, Bauspiel.Palette.caption)
            }
            Spacer(minLength: 8)
            // On the walk the next try clears it.
            if dare == nil, hasSentence, !isBusy {
                Button(L10n.mac("Clear")) {
                    window.welcomeTrialText = ""
                    liveTail = LiveTail()
                    if mode == .dictation { padFocused = true }
                }
                .buttonStyle(.pill(.quiet, height: 28))
            }
        }
        .frame(minHeight: 28)
    }

    @ViewBuilder
    private func scratchpadBody(compact: Bool) -> some View {
        let minHeight: CGFloat = compact ? 72 : 96
        let textDirection: LayoutDirection = if !window.welcomeTrialText.isEmpty {
            window.welcomeTrialText.runsRightToLeft ? .rightToLeft : .leftToRight
        } else {
            InterfaceDirection.ofContent(in: L10n.shared.language)
        }
        let showsLiveWords = isTrialDictating && !liveTail.isEmpty && !state.coverHistoryText && dare?.line == nil
        ZStack(alignment: .topLeading) {
            if isCovered {
                coveredScratchpad(minHeight: minHeight)
            } else if mode == .dictation {
                ZStack(alignment: .topLeading) {
                    if !hasSentence, !showsLiveWords {
                        Text(WelcomeTrialRules.samplePrompt(for: dare ?? .speak))
                            .written(WindowType.wordsLong, dare?.line == nil ? Bauspiel.Palette.caption : Bauspiel.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .allowsHitTesting(false)
                    }
                    // Keep the editor mounted while live words show so macOS
                    // retains the same focused element for TextInserter's check.
                    TextEditor(text: $window.welcomeTrialText)
                        .font(WindowType.wordsLong.font())
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .scrollContentBackground(.hidden)
                        .focused($padFocused)
                        .frame(minHeight: minHeight, maxHeight: 150)
                        .background {
                            ScratchpadFocusAnchor.Place(anchor: focusAnchor)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .opacity(showsEditor && !showsLiveWords ? 1 : 0.01)
                        .allowsHitTesting(!showsLiveWords)
                        .accessibilityLabel(L10n.mac("Your first sentence"))
                }
                .environment(\.layoutDirection, textDirection)
            } else if hasSentence, windy == nil {
                Text(verbatim: window.welcomeTrialText)
                    .written(WindowType.wordsLong)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                    .environment(\.layoutDirection, textDirection)
            } else if !hasSentence {
                Text(WelcomeTrialRules.samplePrompt(for: dare ?? .speak))
                    .written(WindowType.wordsLong, Bauspiel.Palette.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            }

            if let windy, !isCovered, !showsLiveWords {
                WindWords(line: windy, isBlown: isTakenBack, role: WindowType.wordsLong, marksNew: dare == .lips)
                    .id(windy)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                    .environment(\.layoutDirection, textDirection)
                    .allowsHitTesting(false)
            }

            if showsLiveWords {
                let quiet: Text = Text(verbatim: liveTail.quiet).foregroundStyle(Bauspiel.Palette.caption)
                let fresh: Text = Text(verbatim: liveTail.fresh).foregroundStyle(Bauspiel.Palette.ink)
                (quiet + fresh)
                    .written(WindowType.wordsLong)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                    .environment(\.layoutDirection, liveTail.fresh.runsRightToLeft ? .rightToLeft : .leftToRight)
                    .allowsHitTesting(false)
            }
        }
    }

    private func coveredScratchpad(minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.mac("Your text is hidden"))
                .written(WindowType.wordsLong, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.tr("Show text")) {
                if dare == nil {
                    state.coverHistoryText = false
                } else {
                    revealedSentence = window.welcomeTrialText
                }
            }
            .buttonStyle(.pill(.soft, height: 28))
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
    }

    @discardableResult
    private func observeTrialTake() -> Bool {
        var updated = trialTake
        updated.observe(
            state: state.dictationState,
            session: state.currentDictationSession,
            mode: mode,
            padFocused: focusAnchor.isEditorFocused,
            targetPID: state.currentDictationTargetPID
        )
        if updated != trialTake { trialTake = updated }
        // Whoever only wants to be shown around finds History as it was.
        if isAgain || dare?.line != nil, let session = state.currentDictationSession {
            state.practise(session, isForThePad: updated.session == session)
        }
        return updated.isActive(
            dictationState: state.dictationState,
            currentSession: state.currentDictationSession
        )
    }

    private var actions: some View {
        FlowRow(spacing: 8, lineSpacing: 8) {
            switch mode {
            case .dictation:
                if hasSentence {
                    Button(isAgain ? L10n.tr("Done") : L10n.tr("Start"), action: finish)
                        .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                        .keyboardShortcut(.defaultAction)
                    Button(L10n.mac("Back"), action: back)
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                } else {
                    Button(L10n.mac("Back"), action: back)
                        .buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
                    Button(isAgain ? L10n.tr("Done") : L10n.tr("Not now"), action: finish)
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                }

            case .voiceNote:
                if localTrial.phase == .listening {
                    Button(L10n.tr("Stop")) { localTrial.finish() }
                        .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                    Button(L10n.tr("Cancel")) { localTrial.cancel() }
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                } else if localTrial.phase == .transcribing {
                    Button(L10n.mac("Writing")) {}
                        .buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
                        .disabled(true)
                } else if hasSentence {
                    Button(isAgain ? L10n.tr("Done") : L10n.tr("Start"), action: finish)
                        .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                        .keyboardShortcut(.defaultAction)
                    Button(L10n.tr("Try again")) { startLocalVoiceNote() }
                        .buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
                    Button(L10n.mac("Allow typing")) { state.requestAccessibility() }
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                } else {
                    Button(localTrial.startTitle) { startLocalVoiceNote() }
                        .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                        .keyboardShortcut(.defaultAction)
                    Button(L10n.mac("Back"), action: back)
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                    Button(isAgain ? L10n.tr("Done") : L10n.tr("Not now"), action: finish)
                        .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                }
            }
        }
    }

    @ViewBuilder
    private var reedsFoot: some View {
        let active = isBusy || hasUsedVoice
        ZStack {
            if active {
                ReedsView(motion: reeds, phase: reedPhase) { [state, localTrial] in
                    localTrial.wind(orOf: state)
                }
                .transition(.opacity)
            } else {
                QuietReeds().transition(.opacity)
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: active)
    }

    private var reedPhase: ReedField.Phase {
        if isListening { return saysListening ? .listening : .paused }
        if isWriting { return .writing }
        return .paused
    }

    private func startLocalVoiceNote() {
        localTrial.start(with: state) { text in
            window.welcomeTrialText = text
        }
    }
}

/// "Hold [right ⌘] and speak.", or without the key's permission only what to do.
struct HoldAndSpeak: View {
    var state: AppState
    enum How {
        case speak
        /// The same key, and a softer voice.
        case whisper
        /// What stands below.
        case read
    }

    let role: WindowType.Role
    var how = How.speak

    /// All of it, for a screen reader.
    static func spoken(in state: AppState, _ how: How = .speak) -> String {
        guard WelcomeTrialRules.mode(accessibilityGranted: state.accessibilityGranted) == .dictation else {
            return how == .whisper ? L10n.mac("Whisper a sentence.") : L10n.mac("Speak your first sentence.")
        }
        return hold(how).spoken([state.hotkey.title])
    }

    private static func hold(_ how: How) -> Sentence {
        let words = switch how {
        case .speak: L10n.mac("Hold %@ and speak.")
        case .whisper: L10n.mac("Hold %@ and whisper.")
        case .read: L10n.mac("Hold %@ and read aloud.")
        }
        return Sentence(words)
    }

    var body: some View {
        if WelcomeTrialRules.mode(accessibilityGranted: state.accessibilityGranted) == .dictation {
            let hold = Self.hold(how)
            let key = HomeWords.key(state.hotkey.shortTitle, isFirst: hold.isFirst(0))
            SentenceLine(
                sentence: hold,
                role: role,
                spoken: hold.spoken([state.hotkey.title]),
                ink: Bauspiel.Palette.ink
            ) { _ in
                KeyWord(state: state, name: key, role: role)
            }
            .accessibilityAddTraits(.isHeader)
        } else {
            Text(Self.spoken(in: state, how))
                .written(role)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

private struct WelcomeLivePreviewWatch: View {
    var state: AppState
    @ObservedObject var take: OverlayModel
    @Binding var liveTail: LiveTail
    let mayShowPreview: @MainActor () -> Bool

    var body: some View {
        Color.clear
            .onChange(of: take.livePreview, initial: true) { _, words in
                guard mayShowPreview() else {
                    liveTail = LiveTail()
                    return
                }
                if let words, !state.coverHistoryText {
                    liveTail = LiveTail(words)
                } else if state.dictationState == .preparing || state.dictationState == .listening {
                    liveTail = LiveTail()
                }
            }
            .accessibilityHidden(true)
    }
}

/// Runs an in-setup local voice-note test when Accessibility was skipped.
@MainActor
@Observable
final class WelcomeLocalTrial {
    enum Phase: Equatable {
        case idle, listening, transcribing
    }

    private(set) var phase = Phase.idle
    /// Why nothing came of the last try.
    private(set) var miss: WelcomeMiss?
    /// What stands on the button that starts one.
    var startTitle: String { miss == nil ? L10n.mac("Speak a test sentence") : L10n.tr("Try again") }
    @ObservationIgnored private var capture: LocalDemoAudioCapture?
    @ObservationIgnored private var task: Task<Void, Never>?

    var wind: Double { capture?.wind ?? 0 }

    /// Of whichever microphone is open: this one, or the one of a dictation.
    func wind(orOf state: AppState) -> Double {
        phase == .listening ? wind : state.shownTake?.loudness ?? 0
    }

    func start(with state: AppState, onResult: @escaping @MainActor (String) -> Void) {
        cancel()
        let device = state.preferredInputDeviceID
        let given = state.makeGameMicrophone?(device)
        let mic = LocalDemoAudioCapture(
            source: given ?? MicrophoneAudioSource(preferredInputDeviceID: device), maxSeconds: 10
        )
        let isGiven = given != nil
        capture = mic
        phase = .listening
        task = Task { @MainActor [weak self, weak state] in
            let samples = await mic.listen { isGiven || Permissions.microphoneCaptureState.isGranted }
            guard let self, let state, !Task.isCancelled else { return }
            self.capture = nil
            guard !WelcomeMiss.isDeaf(samples) else {
                self.phase = .idle
                self.miss = .deaf
                return
            }
            self.phase = .transcribing
            let raw = await state.recognizeGamePage(samples: samples, withVoice: false, deviceUID: nil)
            guard !Task.isCancelled else { return }
            self.phase = .idle
            let words = raw.map {
                state.makePipeline(for: nil).run($0).output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            self.miss = WelcomeMiss(words: words)
            if let words, !words.isEmpty { onResult(words) }
        }
    }

    func finish() {
        capture?.finish()
    }

    func cancel() {
        task?.cancel()
        task = nil
        capture?.cancel()
        capture = nil
        phase = .idle
        miss = nil
    }
}

private extension AppState {
    var shownTake: OverlayModel? { (overlay as? any TakeShowing)?.shownTake }
}

/// Checks whether the scratchpad's own editor owns first responder in the
/// active key window, including offscreen windows hosted without activating NSApp.
@MainActor
private final class ScratchpadFocusAnchor: ReadingPad {
    weak var view: NSView?

    var isEditorFocused: Bool {
        guard let view, let window = view.window, window.isKeyWindow,
              let responder = window.firstResponder as? NSTextView,
              responder.isEditable, !responder.isFieldEditor,
              responder.window === window
        else { return false }
        let anchorFrame = view.convert(view.bounds, to: nil)
        let editorView: NSView = if let scroll = responder.enclosingScrollView { scroll } else { responder }
        let editorFrame = editorView.convert(editorView.bounds, to: nil)
        return !anchorFrame.isEmpty && anchorFrame.intersects(editorFrame)
    }

    struct Place: NSViewRepresentable {
        let anchor: ScratchpadFocusAnchor

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            anchor.view = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }
}

// MARK: - The three things

/// What it is for, what macOS calls it, and its button or its check mark.
private struct StepRow<Control: View>: View {
    private static var name: WindowType.Role {
        WindowType.Role(face: .text, size: 17, lineHeight: 24, tracking: 0, tabular: false)
    }

    let title: String
    let hint: String
    let isDone: Bool
    /// The button stays beside the check mark: there is one more thing to do.
    var keepsControl = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        RowLayout {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).written(Self.name)
                Text(hint)
                    .written(WindowType.small, Bauspiel.Palette.caption)
                    .monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isDone ? L10n.tr("Done") : "")
            HStack(spacing: 8) {
                if keepsControl || !isDone { control() }
                if isDone {
                    ToolIcon(symbol: "checkmark", size: 22)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .padding(.trailing, 14)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(minHeight: 60)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct MicrophoneStep: View {
    var state: AppState

    var body: some View {
        let step = WelcomeStep.microphone(isGranted: state.microphoneGranted, isRefused: state.microphoneRefused)
        let title = L10n.mac("Hear you")
        StepRow(title: title, hint: step.hint, isDone: step.isDone) {
            ForEach(step.acts, id: \.self) { act in
                Button(act.title) {
                    if act == .microphoneSettings { state.openMicrophoneSettings() } else { state.requestMicrophone() }
                }
                .buttonStyle(.pill(.ink))
                .accessibilityLabel("\(act.title), \(title)")
            }
        }
    }
}

struct TypingStep: View {
    var state: AppState
    @State private var asksToRepair = false

    var body: some View {
        let step = WelcomeStep.typing(
            state.accessibilityState,
            returnedWithoutGrant: state.accessibilityReturnedWithoutGrant,
            modelState: state.modelState
        )
        let title = L10n.mac("Type for you")
        StepRow(title: title, hint: step.hint, isDone: step.isDone) {
            FlowRow(spacing: 8, lineSpacing: 8) {
                ForEach(step.acts, id: \.self) { act in
                    Button(act.title) { carryOut(act) }
                        .buttonStyle(.pill(act == step.acts.last ? .ink : .quiet))
                        .disabled(act == .repairLater)
                        .help(help(act))
                        .accessibilityLabel("\(act.title), \(title)")
                        .accessibilityHint(help(act))
                }
            }
        }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"), isPresented: $asksToRepair, titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) { state.repairAccessibility() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    private func carryOut(_ act: WelcomeStep.Act) {
        switch act {
        case .allowTyping: state.requestAccessibility()
        case .typingSettings: state.openAccessibilitySettings()
        case .showFile: state.revealApplicationForAccessibility()
        case .repair, .askRepair: asksToRepair = true
        case .repairLater, .allowMicrophone, .microphoneSettings: break
        }
    }

    private func help(_ act: WelcomeStep.Act) -> String {
        switch act {
        case .repair, .askRepair: L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app.")
        case .repairLater: L10n.tr("Available once the model has downloaded.")
        case .allowTyping, .typingSettings, .showFile, .allowMicrophone, .microphoneSettings: ""
        }
    }
}

struct ModelStep: View {
    var state: AppState

    var body: some View {
        let status = ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .onboarding,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine,
            hasMirror: state.modelHasMirror
        )
        let model = WelcomeModel(state.modelState, status: status)
        StepRow(title: L10n.mac("Understand you"), hint: model.hint, isDone: model.isDone) {
            ModelControls(status: status, progress: model.progress, acts: model.acts, isMain: true) { act in
                if act == .cancel { state.cancelModelInstall() } else { state.installModel() }
            }
        }
        .onChange(of: status.announcement) { _, now in
            SystemAccessibilityAnnouncer().announce(now, urgent: status.tone == .failure)
        }
    }
}

private struct VoiceStep: View {
    let step: WelcomeVoice
    let action: WelcomeVoice.Action
    let open: () -> Void

    var body: some View {
        let title = HearsChoice.onlyMe.title()
        let act = switch action {
        case .cafe: L10n.mac("Test it in café noise")
        case .onlyMe: L10n.tr("Turn on")
        case .teach, .finished: L10n.tr("Add my voice")
        }
        StepRow(title: title, hint: step.hint, isDone: step.isFiltering, keepsControl: action == .cafe) {
            Button(act, action: open)
                .buttonStyle(.pill)
                .disabled(!step.canTeach)
                .accessibilityLabel("\(act), \(title)")
        }
    }
}

/// A download's bar and buttons.
private struct ModelControls: View {
    let status: ModelStatus
    let progress: Double?
    let acts: [ModelStatus.Action]
    let isMain: Bool
    let carryOut: (ModelStatus.Action) -> Void

    var body: some View {
        FlowRow(spacing: 8, lineSpacing: 8) {
            if let progress {
                ShareBar(share: progress)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status.title)
                    .accessibilityValue(status.progressLabel ?? "")
                    .help(status.progressLabel ?? "")
            }
            ForEach(acts, id: \.self) { act in
                Button(status.title(for: act)) { carryOut(act) }
                    .buttonStyle(.pill(kind(act)))
                    .accessibilityHint(status.hint(for: act))
            }
        }
    }

    private func kind(_ act: ModelStatus.Action) -> PillButtonStyle.Kind {
        if act == .cancel { return .quiet }
        return isMain ? .ink : .soft
    }
}

/// How much of a download is here.
private struct ShareBar: View {
    let share: Double

    var body: some View {
        Capsule()
            .fill(Bauspiel.Palette.wellHi)
            .frame(width: 120, height: 6)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Bauspiel.Palette.ink)
                    .frame(width: max(6, 120 * min(1, max(0, share))), height: 6)
            }
            .frame(height: WindowSize.pill)
    }
}

/// Models that are offered and not needed: a newer one, while the old one goes
/// on writing, Hebrew for a Mac with a Hebrew keyboard, and a better one for each
/// language the person speaks. Nobody is asked which: their keyboards tell.
private struct MoreModels: View {
    var state: AppState

    var body: some View {
        if let upgrade = state.upgradeState {
            let status = ModelStatus.upgrade(
                state: upgrade,
                downloadMegabytes: state.remainingDownloadMegabytes,
                modelName: state.availableUpgradeName
            )
            row(status) { act in
                if act == .cancel { state.cancelModelInstall() } else { state.installModel() }
            }
        }
        if state.isHebrewModelAvailable, state.offersHebrewModelInSetup {
            let status = ModelStatus.hebrew(
                state: state.hebrewModelState,
                place: .onboarding,
                downloadMegabytes: state.hebrewModelMegabytes,
                hasKeyboard: state.hasHebrewKeyboard
            )
            row(status) { act in
                switch act {
                case .cancel: state.cancelHebrewModelInstall()
                case .keyboardSettings: state.openKeyboardSettings()
                case .install, .upgrade, .retry, .repair, .delete: state.installHebrewModel()
                }
            }
        }
        ForEach(state.secondEars.shown, id: \.self) { language in
            let plan = state.modelPlan(for: language, isFirstStart: true)
            StepRow(title: plan.title, hint: plan.hint, isDone: false) {
                LanguageModelSwitch(state: state, language: language)
            }
        }
    }

    private func row(_ status: ModelStatus, carryOut: @escaping (ModelStatus.Action) -> Void) -> some View {
        StepRow(
            title: status.title, hint: status.progressLabel ?? status.detail ?? "", isDone: status.tone == .success
        ) {
            ModelControls(
                status: status, progress: status.progress, acts: status.actions, isMain: false, carryOut: carryOut
            )
        }
    }
}

// MARK: - The way out

/// The words, and right under them the way out. Without room for all of them the
/// words scroll, and the way out stays in sight: a row more once pushed it out.
private struct WordsOverWayOut: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: parts.map(\.width).max() ?? 0, height: parts.map(\.height).reduce(0, +))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let whole = ProposedViewSize(width: bounds.width, height: nil)
        let wayOut = subviews[1].sizeThatFits(whole).height
        let words = min(subviews[0].sizeThatFits(whole).height, max(0, bounds.height - wayOut))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: words))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + words),
            proposal: ProposedViewSize(width: bounds.width, height: wayOut)
        )
    }
}

private struct WayOut: View {
    var state: AppState
    let isAgain: Bool
    let tryIt: () -> Void
    let leave: () -> Void

    var body: some View {
        let exit = WelcomeExit(
            isAgain: isAgain,
            hearsYou: state.microphoneGranted,
            typesForYou: state.accessibilityGranted,
            knowsTheWords: state.modelState.isReady
        )
        FlowRow(spacing: 8, lineSpacing: 8) {
            switch exit {
            case .tryDictation, .tryWithoutTyping:
                Button(L10n.mac("Try it"), action: tryIt)
                    .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                    .keyboardShortcut(.defaultAction)
                Button(L10n.tr("Skip"), action: leave)
                    .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
            case .notYet:
                Button(L10n.tr("Start"), action: leave)
                    .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                    .keyboardShortcut(.defaultAction)
                    .disabled(true)
                Button(L10n.tr("Not now"), action: leave)
                    .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
            case .done:
                Button(L10n.tr("Done"), action: leave)
                    .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                    .keyboardShortcut(.defaultAction)
                if state.microphoneGranted, state.modelState.isReady {
                    Button(L10n.mac("Try it"), action: tryIt)
                        .buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
                }
            }
        }
    }
}

// MARK: - The language and the field

/// A person who cannot read the page still finds the one word that changes it:
/// a globe, and the language by its own name.
struct LanguageWord: View {
    var body: some View {
        let own = AppLanguage.suggested(by: MacLanguages.preferred)
        HStack(spacing: 6) {
            ToolIcon(symbol: "globe", size: 16)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .accessibilityHidden(true)
            ChangeWord(
                value: L10n.shared.language.title, name: L10n.tr("Interface language"), role: WindowType.small
            ) {
                Picker(L10n.tr("Interface language"), selection: language) {
                    ForEach(own) { Text($0.title).tag($0) }
                    if !own.isEmpty { Divider() }
                    ForEach(AppLanguage.listed.filter { !own.contains($0) }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var language: Binding<AppLanguage> {
        Binding(get: { L10n.shared.language }, set: { L10n.shared.language = $0 })
    }
}

private struct GrowingReeds: View {
    var state: AppState
    let place: WelcomePlace

    var body: some View {
        QuietReeds()
            .frame(height: place.field * WelcomeModel.growth(state.modelState))
            .frame(height: place.foot, alignment: .bottom)
    }
}
