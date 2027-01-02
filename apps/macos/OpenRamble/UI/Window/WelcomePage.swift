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
    @State private var readingOnTour = false
    @State private var localTrial = WelcomeLocalTrial()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if isTeaching || showsCafe {
                VoicePage(
                    state: state, window: window, leave: finishLesson, isOver: isInCafe || showsCafe,
                    duringDownload: isWaiting, thirdTry: isThird,
                    showsProgress: readingOnTour || (!window.around.isTrial && (isThird || isWaiting))
                )
            } else if window.welcomeStage == .around {
                AroundPage(
                    state: state,
                    window: window,
                    isAgain: isAgain,
                    localTrial: localTrial,
                    teachVoice: teachVoice,
                    leave: leave
                )
            } else if window.welcomeStage == .tryIt {
                tryItPage
            } else {
                setupPage
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: window.welcomeStage)
        .onChange(of: state.readingLesson?.stage) { _, stage in
            guard state.isReadingCafeLesson, stage == .over(.done), state.canVisitCafe else { return }
            isInCafe = true
            isTeaching = true
        }
        .background { StageGround().ignoresSafeArea() }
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

    private var isWaiting: Bool { window.welcomeStage == .around && window.around.scene == .wait }
    private var isThird: Bool { window.around.scene == .nearby || state.isReadingCafeLesson }
    private var showsCafe: Bool {
        window.welcomeStage == .around && window.around.scene == .nearby && state.canVisitCafe
    }

    private func teachVoice() {
        state.pendingVoiceLockExtraMark = nil
        if window.around.scene == .nearby, state.canReadForCafe {
            readingOnTour = !window.around.isTrial
            state.isReadingCafeLesson = true
            window.around = AroundWalk(trying: .reading)
        } else {
            isInCafe = false
            isTeaching = true
        }
    }

    private func finishLesson() {
        if isThird { leave() } else { isTeaching = false }
    }

    // MARK: - Beat 1: Essentials setup

    private var setupPage: some View {
        GeometryReader { sheet in
            CalmStage(width: StageSize.lesson) {
                LanguageWord().frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 32)
            } middle: {
                setupWords(isCompact: sheet.size.height < 750)
            } foot: {
                WayOut(state: state, isAgain: isAgain, tryIt: { window.welcomeStage = .tryIt }, leave: leave)
            }
        }
        .background {
            if isAgain {
                Button("", action: leave)
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
        }
    }

    @ViewBuilder
    private func setupWords(isCompact: Bool) -> some View {
        if !isCompact {
            // It speaks once, and once more as soon as Ramble may listen.
            SpeakingMouth(isMoving: state.microphoneGranted, zoom: 1)
        }
        VStack(spacing: isCompact ? 6 : 10) {
            FittingTitle(
                words: L10n.mac("Talk instead of typing."),
                sizes: isCompact ? [WindowType.sentenceNarrow] : FittingTitle.welcome
            )
            let how = L10n.mac("Ramble writes what you say. It all happens on this Mac.")
            EvenLines {
                Text(how.withShortWordsHeld)
                    .written(WindowType.lead, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(how)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, isCompact ? 6 : 18)

        VStack(alignment: .leading, spacing: 8) {
            // The one to press now is dark.
            let hears = state.microphoneGranted, types = state.accessibilityGranted
            MicrophoneStep(state: state, isNext: true)
            TypingStep(state: state, isNext: hears)
            ModelStep(state: state, isNext: hears && types)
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
    /// The title and the buttons belong to the scene.
    var dare: WelcomeDare?
    var isCompact = false
    var back: () -> Void = {}
    var finish: () -> Void = {}

    @FocusState private var padFocused: Bool
    @State private var focusAnchor = ScratchpadFocusAnchor()
    @State private var liveTail = LiveTail()
    @State private var trialTake = WelcomeTrialTake()
    /// What was said about the last try, where nothing came of it.
    @State private var missed: DictationNotice?
    /// A try is over, and by now its words would be here.
    @State private var hasTried = false
    @State private var isTakenBack = false
    @State private var microphones = Microphones()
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
    /// Where the dictation into this pad is. The next one can listen while the one before is written.
    private var trial: DictationState { isTrialDictating ? state.menuBarState : .idle }
    private var isListening: Bool { trial == .preparing || trial == .listening || localTrial.phase == .listening }
    /// The red dot asks the person to speak, so it waits for the microphone, as the panel does.
    private var saysListening: Bool { trial == .listening && !state.isRamblePaused || localTrial.hears }
    private var isWriting: Bool { trial == .transcribing || trial == .inserting || localTrial.phase == .transcribing }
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
            VStack(spacing: 14) { sayAndSee(compact: isCompact) }
        }
    }

    /// What to do, the sentence, and under it what came out.
    @ViewBuilder
    private func sayAndSee(compact: Bool) -> some View {
        if dare == .lips {
            // Before anybody looks at a camera, it is said when it is on.
            VStack(spacing: 4) {
                leadLine
                smallLine(L10n.mac("The camera is on only while you dictate, and no picture is saved."))
            }
        } else {
            leadLine
        }
        help
        sentenceToSay(compact: compact)
        scratchpad
        if dare == .lips, hasSentence || hasTried || !compact {
            // Who has tried it once wants to know how much it can. Its place is kept.
            let isTime = hasSentence || hasTried
            smallLine(ReadsMyLipsCopy.soundless())
                .opacity(isTime ? 1 : 0)
                .accessibilityHidden(!isTime)
        }
    }

    private func smallLine(_ words: String) -> some View {
        EvenLines {
            Text(words.withShortWordsHeld)
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(words)
        }
    }

    private var wholePage: some View {
        GeometryReader { sheet in
            let isSmall = sheet.size.height < 700
            CalmStage {
                LanguageWord().frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 32)
            } middle: {
                headline(compact: isSmall)
                sayAndSee(compact: isSmall)
            } foot: {
                StageFoot { wayOn } rest: { others }
            }
        }
    }

    var body: some View {
        page
        .watches(microphones, of: state)
        // Turned up, here or in the Mac's settings: there is nothing to say any more.
        .onChange(of: microphones.level?.hasRoom) { _, hasRoom in
            if hasRoom == false, missed?.offersLouderMicrophone == true { forgetTheTry() }
        }
        .onAppear {
            if dare == .lips { state.isPadAsking = true }
            if dare?.line != nil { state.readingPad = focusAnchor }
            focusPadIfNeeded(evenWithSentence: true)
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .dictation {
                localTrial.cancel()
                focusPadIfNeeded(evenWithSentence: true)
            }
            observeTrialTake()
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
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focusPadIfNeeded()
            observeTrialTake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            focusPadIfNeeded()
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
        .onChange(of: isCovered) { _, _ in
            focusPadIfNeeded()
        }
        .onChange(of: isListening) { _, listening in
            guard listening else { return }
            forgetTheTry()
            state.louderMicrophone = nil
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
        HoldAndSpeak(state: state, role: compact ? WindowType.sentenceNarrow : WindowType.sentence)
    }

    /// One reason, and the one thing to press for it.
    @ViewBuilder
    private var help: some View {
        let isWrongForTheLips = hasSentence && dare == .lips && signs?.lips == .without(.notAimed)
        if isBusy || told != nil {
            EmptyView()
        } else if isWrongForTheLips || !hasSentence && (isDeaf || localTrial.miss == .deaf) {
            ListeningMicrophone(state: state)
        } else if hasSentence {
            EmptyView()
        } else if missed?.offersLouderMicrophone == true {
            Button(MicrophoneLevel.turnUpTitle) { microphones.turnUp() }.buttonStyle(.pill(.ink))
        } else if isOnlyMeInTheWay {
            Button(WelcomeTrialRules.turnOffOnlyMe) {
                _ = state.writeOnlyMe(false)
                forgetTheTry()
            }
            .buttonStyle(.pill(.ink))
        } else if mode == .dictation, state.macUsesHotkeyToo, dare?.line == nil {
            Button(L10n.tr("Keyboard settings…"), action: state.openKeyboardSettings)
                .buttonStyle(.pill(.ink))
                .help(state.hotkeyWarning ?? "")
        } else if dare?.isForAWhisper == true || localTrial.miss == .silent {
            // Before anybody whispers for nothing.
            LowMicrophone(state: state, microphones: microphones)
        }
    }

    /// "Only me" left the last try out. The lips read only for whom it knows, so there it stays.
    private var isOnlyMeInTheWay: Bool {
        hasTried && dare?.line == nil && dare != .lips && whyEmpty == .refused && state.isOn(.onlyMe)
    }

    /// What a press on one of these buttons did, until the next try.
    private var told: String? { hasSentence || isBusy ? nil : state.louderMicrophone }

    private func forgetTheTry() {
        missed = nil
        hasTried = false
    }

    private var whyEmpty: AppState.EmptyTake.Why? {
        state.emptyTake.flatMap { $0.session == trialTake.session ? $0.why : nil }
    }

    /// The microphone brought no sound, so another one may help.
    private var isDeaf: Bool { missed?.topic == .noSound }

    /// Why the last try brought no words.
    private var whyNothingCame: String? {
        guard !isBusy, !hasSentence else { return nil }
        // Whether a line was heard is told by the lesson, and here only what has to be repaired.
        if dare?.line != nil {
            return missed.flatMap { $0.kind == .info && !$0.offersLouderMicrophone ? nil : WelcomeTrialRules.missed($0) }
        }
        return WelcomeTrialRules.whyNothingCame(
            dare, notice: missed, hasTried: hasTried, why: whyEmpty, obstacle: state.lipsObstacle
        ) ?? localTrial.miss?.text
    }

    private var leadLine: some View {
        let dictationState = isTrialDictating ? state.dictationState : .idle
        let hasKeyConflict = mode == .dictation && state.macUsesHotkeyToo && dare?.line == nil
        let text = if let dare {
            WelcomeTrialRules.leadOnTheWalk(
                dare,
                mode: mode,
                hasSentence: hasSentence,
                lips: signs?.lips,
                missed: whyNothingCame,
                dictationState: dictationState,
                isHandsFree: state.isHandsFreeActive,
                hotkeyInSentence: state.hotkey.titleInSentence,
                hotkeyShort: state.hotkey.shortTitle,
                isRightOfSpace: state.hotkey.isRightOfSpace,
                macUsesHotkeyToo: state.macUsesHotkeyToo
            )
        } else {
            WelcomeTrialRules.lead(
                mode: mode,
                hasSentence: hasSentence,
                missed: whyNothingCame,
                dictationState: dictationState,
                isHandsFree: state.isHandsFreeActive,
                hotkeyInSentence: state.hotkey.titleInSentence,
                hotkeyShort: state.hotkey.shortTitle,
                isRightOfSpace: state.hotkey.isRightOfSpace,
                macUsesHotkeyToo: state.macUsesHotkeyToo
            )
        }
        let isDone = hasSentence && !isBusy
            && WelcomeTrialRules.isDone(dare, lips: signs?.lips)
        // Said in ink with a sign, because the next try fails too if nobody reads it.
        let told = told, isProblem = told == nil && !hasSentence && !isBusy && (whyNothingCame != nil || hasKeyConflict)
        // Until it is known what the lips did, the line still says what to do.
        let isAnswer = told != nil || isProblem || hasSentence && !isBusy && (dare != .lips || signs?.lips != nil)
        // Who can't see the line under the words of the lips hears them here.
        let underlined = dare == .lips && hasSentence && signs?.lips == .brought ? signs?.line?.arrivals : nil
        return EvenLines(widest: dare == .lips ? StageSize.lead : .infinity) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if isDone || told != nil || isProblem {
                    SignView(sign: isProblem ? .need : .done, size: 16)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        .accessibilityHidden(true)
                }
                Text((told ?? text).withShortWordsHeld)
                    .written(WindowType.lead, isAnswer ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: WindowType.lead.lineHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [told ?? text, underlined].compactMap(\.self).joined(separator: " ")))
        // Of a first sentence that isn't only a try, the message tells the same,
        // except in voice-note mode where DictationOverlay does not run.
        .saysAloud(told ?? (mode.announcesFailure(isAgain: isAgain) ? whyNothingCame : nil))
    }

    /// The largest words of the page, because they are what the person does.
    private func sentenceToSay(compact: Bool) -> some View {
        VStack(spacing: 4) {
            if dare == .lips {
                // The title is about the lips, so the key is told here.
                HoldAndSpeak(state: state, role: WindowType.lead, how: .whisper)
            } else if dare != .languages {
                Text(WelcomeTrialRules.askFor(dare ?? .speak))
                    .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            }
            Text(WelcomeTrialRules.samplePrompt(for: dare ?? .speak))
                .written(compact ? WindowType.wordsLong : WindowType.words)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, compact ? 4 : 10)
    }

    /// What came out, on paper. A line that is read for a lesson is answered by the lesson, so
    /// there it only says that Ramble listens and has no box.
    private var scratchpad: some View {
        let shape = RoundedRectangle(cornerRadius: WindowSize.paneRadius, style: .continuous)
        let borderColor: Color = if saysListening {
            Bauspiel.Palette.live.opacity(0.55)
        } else if contrast == .increased {
            Bauspiel.Palette.edge
        } else {
            Bauspiel.Palette.hairline
        }
        return scratchpadBody
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: Self.boxWidth)
            .background(isBox ? Bauspiel.Palette.sheet : .clear, in: shape)
            .overlay {
                if isBox { shape.strokeBorder(borderColor, lineWidth: saysListening ? 1.5 : 1) }
            }
            .animation(still ? nil : Bauspiel.Motion.quick, value: saysListening)
    }

    private var isBox: Bool { dare?.line == nil }
    private static let boxWidth: CGFloat = 520
    /// Two lines of words, or one where there is little room. It grows with them.
    private var wordsHeight: CGFloat { isBox && !isCompact ? 64 : 34 }

    private var textDirection: LayoutDirection {
        guard !window.welcomeTrialText.isEmpty else { return InterfaceDirection.ofContent(in: L10n.shared.language) }
        return window.welcomeTrialText.runsRightToLeft ? .rightToLeft : .leftToRight
    }

    /// Beside other people the lips decide at the end which words were the person's. Until then
    /// words of others would stand there.
    private var showsLiveWords: Bool {
        isTrialDictating && !liveTail.isEmpty && !state.coverHistoryText && dare?.line == nil && dare != .lips
    }

    /// No words stand in the pad: neither what came out nor what is being said.
    private var isWaitingForWords: Bool { mode == .dictation ? !showsEditor : !hasSentence }

    private var scratchpadBody: some View {
        // The first word stands where the hint stood.
        ZStack(alignment: isBox ? .topLeading : .top) {
            if isCovered {
                coveredScratchpad
            } else if mode == .dictation {
                editor
            } else if hasSentence, windy == nil {
                Text(verbatim: window.welcomeTrialText)
                    .written(WindowType.wordsLong)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, textDirection)
            }

            if !isCovered, !showsLiveWords {
                if let windy {
                    WindWords(line: windy, isBlown: isTakenBack, role: WindowType.wordsLong, marksNew: dare == .lips)
                        .id(windy)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.layoutDirection, textDirection)
                        .allowsHitTesting(false)
                } else if isWaitingForWords {
                    whatHappens.allowsHitTesting(false)
                }
            }

            if showsLiveWords {
                let quiet: Text = Text(verbatim: liveTail.quiet).foregroundStyle(Bauspiel.Palette.caption)
                let fresh: Text = Text(verbatim: liveTail.fresh).foregroundStyle(Bauspiel.Palette.ink)
                (quiet + fresh)
                    .written(WindowType.wordsLong)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, liveTail.fresh.runsRightToLeft ? .rightToLeft : .leftToRight)
                    .allowsHitTesting(false)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: wordsHeight, alignment: isBox ? .topLeading : .top)
    }

    /// It stays mounted while live words show, so that macOS keeps the same focused element
    /// for TextInserter's check. The words themselves give it its height.
    private var editor: some View {
        Text(verbatim: showsEditor ? window.welcomeTrialText : " ")
            .written(WindowType.wordsLong)
            // What is longer scrolls.
            .lineLimit(5)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(0)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, minHeight: wordsHeight, alignment: .topLeading)
            .overlay {
                TextEditor(text: $window.welcomeTrialText)
                    .font(WindowType.wordsLong.font())
                    .lineSpacing(WindowType.wordsLong.lineHeight - WindowType.wordsLong.size * 1.2)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .scrollContentBackground(.hidden)
                    .focused($padFocused)
                    .background {
                        ScratchpadFocusAnchor.Place(anchor: focusAnchor)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // The Mac begins a line of its own so far inside.
                    .padding(.horizontal, -5)
                    .opacity(showsEditor && !showsLiveWords ? 1 : 0.01)
                    .allowsHitTesting(!showsLiveWords)
                    .accessibilityLabel(L10n.mac("Your first sentence"))
            }
            .environment(\.layoutDirection, textDirection)
    }

    /// Where the words will stand, before they are there.
    @ViewBuilder
    private var whatHappens: some View {
        if localTrial.hears {
            // No other window says it: without the permission to type there is none.
            ListeningSign(isHearing: true) { [state, localTrial] in localTrial.wind(orOf: state) }
        } else if saysListening {
            HStack(spacing: 8) {
                Circle()
                    .fill(Bauspiel.Palette.live)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(L10n.tr("Listening")).written(WindowType.textStrong)
            }
            .frame(minHeight: Self.hintHeight)
        } else if isListening {
            // Paused, or the microphone isn't there yet: nobody is asked to speak now.
            Text(state.isRamblePaused ? L10n.tr("Paused") : L10n.tr("Turning on the microphone"))
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .frame(minHeight: Self.hintHeight)
        } else if isWriting {
            HStack(spacing: 8) {
                WritingSign()
                Text(L10n.mac("Writing")).written(WindowType.textStrong, Bauspiel.Palette.secondary)
            }
            .frame(minHeight: Self.hintHeight)
        } else if isBox {
            Text(L10n.tr("Your words")).written(WindowType.wordsLong, Bauspiel.Palette.caption)
        }
    }

    /// As high as the first line of the words.
    private static let hintHeight: CGFloat = 25

    private var coveredScratchpad: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.mac("Your text is hidden."))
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func focusPadIfNeeded(evenWithSentence: Bool = false) {
        if WelcomeTrialRules.shouldFocusPad(
            mode: mode,
            isCovered: isCovered,
            hasSentence: evenWithSentence ? false : hasSentence,
            isEditorFocused: focusAnchor.isEditorFocused
        ) {
            padFocused = true
        }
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
        if let session = state.currentDictationSession {
            let isAsked = updated.session == session && WelcomeTrialRules.isInEnglish(dare)
            if isAsked { state.askedForEnglish = session } else if state.askedForEnglish == session { state.askedForEnglish = nil }
        }
        return updated.isActive(
            dictationState: state.dictationState,
            currentSession: state.currentDictationSession
        )
    }

    // MARK: The buttons, where no walk has its own

    @ViewBuilder
    private var wayOn: some View {
        if mode == .voiceNote, localTrial.phase == .listening {
            StageButton(L10n.tr("Stop")) { localTrial.finish() }
        } else if mode == .voiceNote, localTrial.phase == .transcribing {
            StageButton(L10n.mac("Writing"), key: nil) {}.disabled(true)
        } else if hasSentence {
            StageButton(isAgain ? L10n.tr("Done") : L10n.tr("Start"), act: finish)
        } else if mode == .voiceNote {
            StageButton(localTrial.startTitle, act: startLocalVoiceNote)
        }
    }

    @ViewBuilder
    private var others: some View {
        if mode == .voiceNote, localTrial.phase == .listening {
            quiet(L10n.tr("Cancel")) { localTrial.cancel() }
        } else if mode == .dictation || localTrial.phase == .idle {
            if mode == .voiceNote, hasSentence {
                quiet(L10n.tr("Try again"), startLocalVoiceNote)
                quiet(L10n.mac("Allow typing")) { state.requestAccessibility() }
            } else {
                quiet(L10n.mac("Back"), back)
                if !hasSentence { quiet(isAgain ? L10n.tr("Done") : L10n.tr("Not now"), finish) }
            }
            if hasSentence, !isBusy {
                quiet(L10n.mac("Clear")) {
                    window.welcomeTrialText = ""
                    liveTail = LiveTail()
                    if mode == .dictation { padFocused = true }
                }
            }
        }
    }

    private func quiet(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.pill(.quiet))
    }

    private func startLocalVoiceNote() {
        // A failed retry must be able to explain why it brought no words.
        window.welcomeTrialText = ""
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
                ink: Bauspiel.Palette.ink,
                isCentred: true,
                besideControl: KeyFace.air(role.size)
            ) { _ in
                KeyWord(state: state, name: key, role: role)
            }
            .accessibilityAddTraits(.isHeader)
        } else {
            Text(Self.spoken(in: state, how))
                .written(role)
                .multilineTextAlignment(.center)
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

    private(set) var phase = Phase.idle { didSet { hears = false } }
    /// The microphone is open. Who speaks before that loses the first word.
    private(set) var hears = false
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
        mic.onFirstSound = { [weak self, weak mic] in
            Task { @MainActor in
                guard let self, let mic, self.capture === mic, self.phase == .listening else { return }
                if !self.hears {
                    self.hears = true
                    SystemAccessibilityAnnouncer().playCue()
                }
            }
        }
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
    /// A line stands between two rows, and none over the first or under the last.
    var isFirst = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        RowLayout {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).written(Self.name)
                Text(hint)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
            // Two lines have as much air to the lines between the rows as one.
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isDone ? L10n.tr("Done") : "")
            HStack(spacing: 8) {
                if keepsControl || !isDone { control() }
                if isDone {
                    ToolIcon(symbol: "checkmark", size: 22)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(minHeight: 52)
        .padding(.top, isFirst ? 0 : 8)
        .overlay(alignment: .top) { if !isFirst { Hairline() } }
    }
}

private struct MicrophoneStep: View {
    var state: AppState
    /// Everything before it is there, so this is what to press now.
    let isNext: Bool

    var body: some View {
        let step = WelcomeStep.microphone(isGranted: state.microphoneGranted, isRefused: state.microphoneRefused)
        let title = L10n.mac("Hear you")
        StepRow(title: title, hint: step.hint, isDone: step.isDone, isFirst: true) {
            ForEach(step.acts, id: \.self) { act in
                Button(act.title) {
                    if act == .microphoneSettings { state.openMicrophoneSettings() } else { state.requestMicrophone() }
                }
                .buttonStyle(.pill(isNext ? .ink : .soft))
                .accessibilityLabel("\(act.title), \(title)")
            }
        }
    }
}

private struct TypingStep: View {
    var state: AppState
    let isNext: Bool

    var body: some View {
        let step = state.typingStep
        VStack(alignment: .leading, spacing: 8) {
            StepRow(title: TypingAct.name, hint: step.hint, isDone: step.isDone) {
                FlowRow(spacing: 8, lineSpacing: 8) {
                    ForEach(step.acts, id: \.self) { act in
                        TypingAct(state: state, act: act, kind: act != step.acts.last ? .quiet : isNext ? .ink : .soft)
                    }
                }
            }
            if let note = step.repairLaterNote {
                Text(note)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // In a list of rows only while the person looks for it.
            if step.acts.contains(.typingSettings) { SwitchInTheList().padding(.bottom, 8) }
        }
    }
}

/// Ramble's row in System Settings, drawn, so that it is known again over there. Its switch goes on
/// once, in the colour that it has on this Mac.
struct SwitchInTheList: View {
    @State private var isOn = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
            Text(verbatim: "Ramble").written(WindowType.text)
            Spacer(minLength: 24)
            toggle
        }
        .padding(.horizontal, 12)
        .frame(width: 280, height: AroundStage.sign)
        .background(Bauspiel.Palette.sheet, in: shape)
        .overlay { shape.strokeBorder(Bauspiel.Palette.hairline, lineWidth: 1) }
        .task {
            if !still { try? await Task.sleep(for: .seconds(0.9)) }
            guard !Task.isCancelled else { return }
            withAnimation(still ? nil : Bauspiel.Motion.slide) { isOn = true }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var toggle: some View {
        Capsule(style: .circular)
            .fill(isOn ? Color(nsColor: .controlAccentColor) : Bauspiel.Palette.divider)
            .frame(width: 36, height: 22)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(Color.white).frame(width: 18, height: 18).padding(2)
            }
    }
}

/// One thing that can be done so that Ramble may type.
struct TypingAct: View {
    var state: AppState
    let act: WelcomeStep.Act
    let kind: PillButtonStyle.Kind
    var height = WindowSize.pill
    /// The least that its words take.
    var words: CGFloat?
    /// Where it is the one thing to do on a page, Return does it as on every other.
    var key: KeyboardShortcut?
    @State private var asksToRepair = false

    static var name: String { L10n.mac("Type for you") }

    var body: some View {
        Button(action: carryOut) { Text(act.title).frame(minWidth: words) }
            .buttonStyle(.pill(kind, height: height))
            .keyboardShortcut(key)
            .disabled(act == .repairLater)
            .help(help)
            .accessibilityLabel("\(act.title), \(Self.name)")
            .accessibilityHint(help)
            .confirmationDialog(
                L10n.tr("Repair Accessibility access?"), isPresented: $asksToRepair, titleVisibility: .visible
            ) {
                Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) { state.repairAccessibility() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
            }
    }

    private func carryOut() {
        switch act {
        case .allowTyping: state.requestAccessibility()
        case .typingSettings: state.openAccessibilitySettings()
        case .showFile: state.revealApplicationForAccessibility()
        case .repair, .askRepair: asksToRepair = true
        case .repairLater, .allowMicrophone, .microphoneSettings: break
        }
    }

    private var help: String {
        switch act {
        case .repair, .askRepair: L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app.")
        case .repairLater: L10n.tr("Available once the model has downloaded.")
        case .allowTyping, .typingSettings, .showFile, .allowMicrophone, .microphoneSettings: ""
        }
    }
}

extension AppState {
    /// How far the permission to type is, in the words of the first run.
    var typingStep: WelcomeStep {
        WelcomeStep.typing(
            accessibilityState, returnedWithoutGrant: accessibilityReturnedWithoutGrant, modelState: modelState
        )
    }

    /// The same for the speech model.
    var speechModelStatus: ModelStatus {
        ModelStatus.make(
            state: modelState,
            preparation: enginePreparation,
            place: .onboarding,
            downloadMegabytes: remainingDownloadMegabytes,
            isEngineReady: isEngineReady,
            isPreparingEngine: isPreparingEngine,
            hasMirror: modelHasMirror
        )
    }
}

private struct ModelStep: View {
    var state: AppState
    let isNext: Bool

    var body: some View {
        let status = state.speechModelStatus
        let model = WelcomeModel(state.modelState, status: status)
        StepRow(title: L10n.mac("Understand you"), hint: model.hint, isDone: model.isDone) {
            ModelControls(status: status, progress: model.progress, acts: model.acts, isMain: isNext) { act in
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
        isMain && act != .cancel ? .ink : .soft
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
/// on writing, and Hebrew for a Mac with a Hebrew keyboard. A better one for a language isn't
/// here: the first whisper offers it, "Show me around" does for English, and Settings have it.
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
        StageFoot {
            switch exit {
            case .tryDictation, .tryWithoutTyping: StageButton(L10n.mac("Try it"), act: tryIt)
            case .notYet: StageButton(L10n.tr("Start"), act: leave).disabled(true)
            case .done:
                if canTry { StageButton(L10n.mac("Try it"), act: tryIt) } else { StageButton(L10n.tr("Done"), act: leave) }
            }
        } rest: {
            switch exit {
            // Everything is there, and a try is only a try.
            case .tryDictation: Button(L10n.tr("Done"), action: leave)
            case .tryWithoutTyping, .notYet: Button(L10n.tr("Not now"), action: leave)
            case .done: if canTry { Button(L10n.tr("Done"), action: leave) }
            }
        }
        .buttonStyle(.pill(.quiet))
    }

    private var canTry: Bool { state.microphoneGranted && state.modelState.isReady }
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
