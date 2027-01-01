import AppKit
import DictationAudio
import DictationCore
import LocalASR
import Observation
import SwiftUI
import VoiceLessons

/// The first minutes with Ramble. Nothing is explained that can be done: the
/// person says hello and is heard, lets Ramble type, holds the key and
/// talks, and then whispers. One thing at a time, all of it on this Mac, and
/// every scene can be passed over.
///
/// Whoever knows Ramble sees the same under "Show me around". The walk itself
/// writes no setting and forgets nothing.
struct AroundPage: View {
    var state: AppState
    @Bindable var window: WindowModel
    let isAgain: Bool
    var localTrial: WelcomeLocalTrial
    /// Opens the "Only me" voice lesson from the wait scene while the main
    /// speech model continues downloading in the background.
    var teachVoice: () -> Void = {}
    /// Back to where it was asked for, or on to Home.
    let leave: () -> Void

    /// Behind another app no microphone opens by itself.
    @State private var isInFront = NSApplication.shared.isActive
    @State private var ear = AroundEar()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }

    var body: some View {
        page
        .onChange(of: scene) { _, _ in
            // What was said into the page before is no answer to this one.
            window.welcomeTrialText = ""
            arrive()
        }
        .onAppear(perform: arrive)
        .onDisappear {
            ear.close()
            // Not only where the walk stands at a lesson: another page has begun it anew by now.
            // A lesson that nobody ended opened the camera in every dictation.
            state.leaveLipLesson()
            state.leaveReading()
        }
        .onChange(of: window.welcomeTrialText) { _, words in
            window.around.hear(SecondEar.language(of: words, isEnglish: SecondEars.isEnglish))
            guard scene == .whisper || scene == .lips, WelcomeTrialRules.hasFirstSentence(words) else { return }
            state.markWhatsNewSeen()
        }
        .onChange(of: state.accessibilityGranted) { _, isGranted in
            if isGranted, scene == .typing { goOn() }
        }
        .onChange(of: state.aroundFacts.knowsTheWords) { _, isReady in
            if isReady, scene == .wait { goOn() }
        }
        .onChange(of: state.microphoneGranted) { _, isGranted in
            // macOS asks in a window of its own, and Ramble needn't be the app
            // in front once it closes. The hello was asked for all the same.
            if isGranted, ear.isAwaited { isInFront = true }
            ear.isAwaited = false
        }
        .onChange(of: mayListen) { _, may in if may { listen() } else { hush() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isInFront = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isInFront = true
        }
    }

    private var page: some View {
        stagePage
        // The lips can be ready only later: a download, a voice, a permission.
        .onChange(of: scene == .lips && state.mayTryLips, initial: true) { _, isTheir in
            // The lips are asked only about what the three microphones heard, also here.
            if isTheir { state.expectWhisper() }
        }
        // They stay for a few minutes only, or until another program listens. Whoever comes back
        // to the page is asked for a whisper once more.
        .onChange(of: isInFront) { _, isIn in
            if isIn, scene == .whisper || scene == .lips && state.mayTryLips { state.expectWhisper() }
        }
    }

    /// A dictation, a recording and whatever lies over the page have the
    /// microphone to themselves. Hello listens again after them.
    private var mayListen: Bool {
        isInFront && state.microphoneGranted && !state.gameCaptureActive
            && !window.isWhatsNewPresented && !window.isVoiceControlPresented
    }

    private func hush() {
        ear.close()
        if localTrial.phase == .listening { localTrial.cancel() }
    }

    // MARK: - On and on

    private func goOn() {
        let facts = state.aroundFacts
        var walk = window.around
        walk.goOn(facts)
        // The next pad is an empty one.
        localTrial.cancel()
        window.welcomeTrialText = ""
        if walk.scene == .over, walk.isTrial || isAgain || facts.canFinishOnboarding { return leave() }
        withAnimation(still ? nil : Bauspiel.Motion.move) {
            // The list says what is still missing, and has the buttons for it.
            if walk.scene == .over { window.welcomeStage = .setup } else { window.around = walk }
        }
    }

    private func arrive() {
        if NSApplication.shared.isActive { isInFront = true }
        if scene == .wait, state.aroundFacts.knowsTheWords {
            goOn()
            return
        }
        if scene != .say { ear.close(forgetting: true) }
        // Who came to try just this has found what Home offers. Who only walks past hasn't.
        if window.around.isTrial { state.markWhatsNewSeen() }
        if scene == .teachLips { state.beginLipLesson() } else { state.leaveLipLesson() }
        if scene == .reading { state.beginReading() } else { state.leaveReading() }
        if scene == .better { state.noteEnglishWasOffered() }
        if scene == .whisper { state.expectWhisper() }
        listen()
    }

    private func listen() {
        guard scene == .say, mayListen else { return }
        ear.open(for: state)
    }

    // MARK: - The stage

    private var stagePage: some View {
        GeometryReader { place in
            let isCompact = place.size.height < 700 || shape.isNarrow
            CalmStage {
                head
            } middle: {
                words(isCompact: isCompact)
            } foot: {
                AroundButtons(
                    state: state, window: window, isAgain: isAgain, ear: ear, localTrial: localTrial,
                    teachVoice: teachVoice, goOn: goOn, listen: listen, leave: leave
                )
            }
        }
    }

    private func words(isCompact: Bool) -> some View {
        VStack(spacing: 14) {
            // It stays while the words under it change, and answers who says hello to it.
            if hasMouth {
                SpeakingMouth(
                    isMoving: scene == .say ? ear.isHeard : scene == .lips && isListening,
                    // The lips have more under them than any other page.
                    zoom: scene == .lips && isCompact ? AroundStage.smallMouthZoom : AroundStage.mouthZoom
                )
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            ZStack(alignment: .top) {
                AroundWords(
                    state: state, window: window, isAgain: isAgain, ear: ear,
                    localTrial: localTrial, isCompact: isCompact
                )
                .id(scene)
                .transition(.asymmetric(insertion: comes, removal: .identity))
            }
        }
    }

    /// The other scenes have the key, or lines to read.
    private var hasMouth: Bool {
        switch scene {
        case .hello, .say, .typing, .wait, .better, .lips: true
        case .key, .whisper, .reading, .teachLips, .over: false
        }
    }

    private var comes: AnyTransition {
        still ? .opacity : .opacity.combined(with: .offset(y: 4))
    }

    /// What goes on by itself in the middle, and the way out in the corner, at one place on every
    /// page: × ends the walk, and "Not now" at the foot passes over one thing.
    @ViewBuilder
    private var head: some View {
        if scene == .hello {
            LanguageWord()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, mayBeLeft ? 24 + WindowSize.pill + 12 : 32)
        } else {
            linesRead
            // Waiting is about nothing else.
            if scene != .wait { AroundDownload(state: state) }
        }
        if mayBeLeft { StageClose(key: closeKey, act: close) }
    }

    /// Whoever is here for the first time begins before leaving.
    private var mayBeLeft: Bool { isAgain || scene != .hello }

    /// Where a sentence is spoken, Escape takes it back. Where something is offered, it says "Not now".
    private var closeKey: KeyboardShortcut? {
        if scene == .wait { return .cancelAction }
        return scene.hasPad(state) || scene == .better || !isAgain ? nil : .cancelAction
    }

    private func close() {
        if scene == .better { state.noteEnglishWasDeclined() }
        leave()
    }

    /// In a lesson, one for every line that counts.
    @ViewBuilder
    private var linesRead: some View {
        if scene == .teachLips, let lesson = state.lipLesson, lesson.stage == .reading {
            StepDots(done: lesson.sitting.done, of: LipSitting.enough)
        } else if scene == .reading, let reading = state.readingLesson?.reading {
            StepDots(done: reading.done, of: reading.all)
        }
    }

    private var isListening: Bool {
        ear.isOpen || localTrial.phase == .listening
            || state.dictationState == .preparing || state.dictationState == .listening
    }
}

/// The speech model comes while the person plays, and says how far it is.
private struct AroundDownload: View {
    var state: AppState

    var body: some View {
        if let words = WelcomeModel.gettingReady(state.modelState) {
            Text(words)
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

/// Lets the person find, test pressing, and optionally change their dictation
/// key while the speech model downloads, without triggering a dictation take.
private struct WaitKeyPractice: View {
    var state: AppState
    @StateObject private var echo = KeyEcho()
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(L10n.tr("Dictation key"))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                KeyFace(
                    name: state.hotkey.shortTitle,
                    size: WindowType.small.size,
                    isDown: echo.isDown,
                    isHovered: isHovered
                )
                .accessibilityHidden(true)
                .overlay { menu }
                .onHover { isHovered = $0 }
            }
            if state.macUsesHotkeyToo {
                Text(L10n.mac("Your Mac uses this key too."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: listen)
        .onDisappear { echo.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            echo.stop()
            listen()
        }
    }

    private func listen() {
        let state = state
        echo.start(for: { state.hotkey })
    }

    private var menu: some View {
        Menu {
            Picker(L10n.tr("Dictation key"), selection: state.binding(\.hotkey)) {
                ForEach(DictationHotkey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: KeyFace.radius(WindowType.small.size), style: .continuous), isShown: isFocused))
        .accessibilityLabel(L10n.tr("Dictation key"))
        .accessibilityValue(state.hotkey.title)
        .accessibilityHint(L10n.tr("The key you hold down while dictating"))
    }
}

// MARK: - What a scene says

private struct AroundWords: View {
    var state: AppState
    @Bindable var window: WindowModel
    let isAgain: Bool
    var ear: AroundEar
    var localTrial: WelcomeLocalTrial
    let isCompact: Bool

    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }

    var body: some View {
        VStack(spacing: 14) {
            switch scene {
            case .hello: hello
            case .say: say
            case .typing: typing
            case .wait: wait
            case .key: key
            case .whisper: whisper
            case .better: better
            case .lips: lips
            case .reading: reading
            case .teachLips: teachLips
            case .over: EmptyView()
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: The scenes

    @ViewBuilder
    private var hello: some View {
        FittingTitle(
            words: L10n.mac("Talk instead of typing."),
            sizes: isCompact ? [WindowType.sentence, WindowType.sentenceNarrow] : FittingTitle.welcome
        )
        lead(L10n.mac("Ramble writes what you say. It all happens on this Mac."))
        underTheLead {}
    }

    /// One place under the words, on every page with the mouth and as high with nothing in it: so
    /// the mouth and the title stand still from page to page.
    private func underTheLead(@ViewBuilder _ thing: () -> some View) -> some View {
        ZStack(content: thing)
            .frame(maxWidth: .infinity, minHeight: AroundStage.sign, alignment: .top)
            .padding(.top, 10)
    }

    @ViewBuilder
    private var say: some View {
        title(sayTitle)
        lead(sayLead)
        underTheLead {
            if ear.isDeaf {
                ListeningMicrophone(state: state)
            } else if ear.isOpen {
                // The sign of an open microphone, as in the small window: it moves with the voice.
                ListeningSign(isHearing: true) { [ear] in ear.wind }
            }
        }
    }

    /// Nobody says hello to a microphone that is off.
    private var sayTitle: String {
        if ear.isHeard { return L10n.mac("Ramble hears you.") }
        return state.microphoneGranted ? L10n.mac("Say hello.") : L10n.mac("First, the microphone.")
    }

    private var sayLead: String {
        if ear.isDeaf, !ear.isHeard { return L10n.tr("Ramble cannot hear you. Check the microphone.") }
        if ear.isHeard || state.microphoneGranted { return L10n.mac("Red means the microphone is on.") }
        return state.microphoneRefused
            ? L10n.tr("The microphone is off for Ramble.")
            : L10n.tr("Allow the microphone so Ramble can hear you.")
    }

    @ViewBuilder
    private var typing: some View {
        title(L10n.mac("Let Ramble type for you."))
        letItType
    }

    /// What macOS does next, and what to look for there.
    @ViewBuilder
    private var letItType: some View {
        let step = state.typingStep
        lead(step.hint)
        underTheLead {
            VStack(spacing: 12) {
                if step.showsTheSwitch { SwitchInTheList() }
                if let note = step.repairLaterNote {
                    Text(note)
                        .written(WindowType.small, Bauspiel.Palette.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Nobody has to stay for it: the download goes on without this page.
    @ViewBuilder
    private var wait: some View {
        let status = state.speechModelStatus
        let model = WelcomeModel(state.modelState, status: status)
        let isWarmingUp = state.modelState.isReady && !state.isEngineReady && state.isPreparingEngine
        title(isWarmingUp ? status.title : L10n.mac("One download, then you can talk."))
        lead(isWarmingUp ? (status.progressLabel ?? status.detail ?? model.hint) : model.hint).monospacedDigit()
        underTheLead {
            VStack(spacing: 12) {
                if let share = isWarmingUp ? status.progress : model.progress {
                    ProgressView(value: min(max(share, 0), 1))
                        .progressViewStyle(.linear)
                        .tint(Bauspiel.Palette.ink)
                        .frame(maxWidth: 280)
                        .accessibilityHidden(true)
                    if !isWarmingUp, let note = AroundWait.downloadingNote(for: state.modelState) {
                        Text(note)
                            .written(WindowType.small, Bauspiel.Palette.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !isWarmingUp, AroundWait.showsKeyPractice(for: state.modelState) {
                    WaitKeyPractice(state: state)
                }
                if !isWarmingUp, state.knowsVoice, state.isOn(.onlyMe) {
                    SwitchIsOn(one: .onlyMe)
                }
            }
        }
        .onChange(of: state.speechModelStatus.announcement) { _, now in
            SystemAccessibilityAnnouncer().announce(now, urgent: state.speechModelStatus.tone == .failure)
        }
    }

    @ViewBuilder
    private var key: some View {
        hold()
        pad(.speak)
    }

    /// The usual key, and that is all there is to it.
    @ViewBuilder
    private var whisper: some View {
        hold(.whisper)
        pad(.whisper)
    }

    /// An extra, and it says so: a second download must not look like a part of the first.
    @ViewBuilder
    private var better: some View {
        title(L10n.mac("Do you often whisper in English?"), WindowType.sentenceNarrow)
        lead(VoiceOffer.extra(state.voicePack.megabytes(for: .english)))
    }

    @ViewBuilder
    private var lips: some View {
        title(L10n.mac("Ramble can read your lips."), isCompact ? WindowType.words : role)
        if AroundScene.lips.hasPad(state) {
            pad(.lips)
        } else if !state.accessibilityGranted {
            letItType
        } else {
            lipsFoot
        }
    }

    private var lipsFoot: some View {
        LipsFoot(state: state, window: window, help: state.lipsHelp).frame(maxWidth: 420)
    }

    /// Three lines aloud and three whispered, and then Ramble knows who whispers here.
    @ViewBuilder
    private var reading: some View {
        if let lesson = state.readingLesson, let line = lesson.reading.line, lesson.stage == .reading {
            hold(lesson.reading.way == .whispered ? .whisper : .read)
            pad(.line(
                line, lead: ReadingCopy.lead(lesson.reading, looks: state.isReadingForLips),
                isWhispered: lesson.reading.way == .whispered
            ))
        } else if state.readingLesson != nil || state.lipsNeedFirst != .tryIt(.reading) {
            let end = state.readingEnd
            title(ReadingCopy.title(end))
            lead(ReadingCopy.lead(end, knowsVoice: state.knowsVoice))
            if end == .done, state.isOn(.onlyMe) { SwitchIsOn(one: .onlyMe).padding(.top, 14) }
            // A download goes on, or macOS has to allow the camera, or it can be tried now.
            if end == .done { lipsFoot }
        }
    }

    /// Line after line, and then what came of them.
    @ViewBuilder
    private var teachLips: some View {
        if let lesson = state.lipLesson {
            if lesson.stage == .reading {
                hold(.read)
                pad(.line(lesson.sitting.line ?? "", lead: TeachLipsCopy.lead(after: lesson.last, wasSeen: lesson.wasSeen)))
            } else {
                title(TeachLipsCopy.title(lesson.stage))
                lead(TeachLipsCopy.lead(lesson.stage))
                if case let .learning(share) = lesson.stage {
                    BlockProgress(fraction: share)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(TeachLipsCopy.title(lesson.stage))
                        .accessibilityValue(share.formatted(.percent.precision(.fractionLength(0))))
                }
            }
        } else {
            title(TeachLipsCopy.title(.over(.failed)))
            lead(TeachLipsCopy.lead(.over(.failed)))
        }
    }

    // MARK: Parts

    private var role: WindowType.Role { isCompact ? WindowType.sentenceNarrow : WindowType.sentence }

    private func hold(_ how: HoldAndSpeak.How = .speak) -> some View {
        HoldAndSpeak(state: state, role: role, how: how)
            .onAppear { tell(HoldAndSpeak.spoken(in: state, how)) }
    }

    private func pad(_ dare: WelcomeDare) -> some View {
        WelcomeTryItView(
            state: state, window: window, isAgain: isAgain, localTrial: localTrial,
            dare: dare, isCompact: isCompact
        )
    }

    private func title(_ text: String, _ size: WindowType.Role? = nil) -> some View {
        centred(text, size ?? role)
            .accessibilityAddTraits(.isHeader)
            .onAppear { tell(text) }
            .onChange(of: text) { _, now in tell(now) }
    }

    /// The button that was pressed stays where it is, so a screen reader has to
    /// be told that something else stands above it.
    private func tell(_ text: String) {
        SystemAccessibilityAnnouncer().announce(text, urgent: false)
    }

    private func lead(_ text: String) -> some View { centred(text, WindowType.lead, Bauspiel.Palette.secondary) }

    private func centred(_ text: String, _ role: WindowType.Role, _ ink: Color = Bauspiel.Palette.ink) -> some View {
        EvenLines {
            Text(text.withShortWordsHeld)
                .written(role, ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .animation(still ? nil : Bauspiel.Motion.move, value: text)
                .accessibilityLabel(text)
        }
    }
}

// MARK: - What a scene offers

/// One way on in the middle of the foot, and under it what else can be done here.
private struct AroundButtons: View {
    var state: AppState
    @Bindable var window: WindowModel
    let isAgain: Bool
    var ear: AroundEar
    var localTrial: WelcomeLocalTrial
    let teachVoice: () -> Void
    let goOn: () -> Void
    let listen: () -> Void
    let leave: () -> Void

    private var scene: AroundScene { window.around.scene }
    /// A dictation or a recording has the microphone.
    private var isTaken: Bool { state.gameCaptureActive }
    private var hasSentence: Bool {
        WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText) && localTrial.phase == .idle
    }

    var body: some View {
        StageFoot { wayOn } rest: { others }
    }

    // MARK: The way on

    @ViewBuilder
    private var wayOn: some View {
        switch scene {
        case .hello:
            main(L10n.tr("Start")) {
                if state.modelState.isWaitingForAPress { state.installModel() }
                goOn()
            }
        case .say: sayOn
        case .typing: typingOn
        case .wait: waitOn
        case .key, .whisper: keyOn
        case .better:
            // Return went from page to page until here, so it must not begin a download.
            StageButton(VoiceOffer.actionTitle(for: .betterEnglish), key: nil) {
                state.switchOnModel(for: .english)
                goOn()
            }
        case .lips:
            if scene.hasPad(state) { keyOn } else if !state.accessibilityGranted { typingOn }
        case .reading:
            if !state.isReadingLines {
                if state.readingEnd == .done {
                    main(L10n.tr("Done"), goOn)
                } else {
                    main(L10n.tr("Try again"), state.beginReadingAgain)
                }
            }
        case .teachLips: teachLipsOn
        case .over: EmptyView()
        }
    }

    @ViewBuilder
    private var sayOn: some View {
        if ear.isHeard {
            main(L10n.mac("Next"), goOn)
        } else if !state.microphoneGranted {
            let step = WelcomeStep.microphone(isGranted: false, isRefused: state.microphoneRefused)
            ForEach(step.acts, id: \.self) { act in
                main(act.title) {
                    ear.isAwaited = true
                    if act == .microphoneSettings { state.openMicrophoneSettings() } else { state.requestMicrophone() }
                }
                .accessibilityHint(L10n.mac("The microphone"))
            }
        } else if ear.isDeaf {
            main(L10n.tr("Try again"), listen)
        }
    }

    @ViewBuilder
    private var typingOn: some View {
        if let act = state.typingStep.acts.last {
            TypingAct(state: state, act: act, kind: .ink, height: StageSize.main, words: StageSize.mainWords, key: .defaultAction)
        }
    }

    @ViewBuilder
    private var waitOn: some View {
        let status = state.speechModelStatus
        if let act = WelcomeModel(state.modelState, status: status).acts.first(where: { $0 != .cancel }) {
            main(status.title(for: act), state.installModel).accessibilityHint(status.hint(for: act))
        } else if AroundWait.offersVoiceLesson(
            modelState: state.modelState,
            isDiarizationAvailable: state.isDiarizationModelAvailable,
            diarizationState: state.diarizationModelState,
            microphoneGranted: state.microphoneGranted,
            knowsVoice: state.knowsVoice
        ) {
            StageButton(L10n.tr("Add my voice"), key: nil, act: teachVoice)
        }
    }

    @ViewBuilder
    private var keyOn: some View {
        if localTrial.phase == .listening {
            main(L10n.tr("Stop")) { localTrial.finish() }
        } else if hasSentence {
            let facts = state.aroundFacts
            let finishesWalk = window.around.isLast(facts)
                && (window.around.isTrial || isAgain || facts.canFinishOnboarding)
            main(finishesWalk ? L10n.tr("Done") : L10n.mac("Next"), goOn)
        } else if !state.accessibilityGranted {
            main(scene == .whisper && localTrial.miss == nil ? L10n.tr("Start") : localTrial.startTitle, speak)
                .disabled(isTaken || localTrial.phase != .idle)
        }
    }

    @ViewBuilder
    private var teachLipsOn: some View {
        switch state.lipLesson?.stage {
        case .reading: EmptyView()
        case .learning, .over(.better): main(L10n.tr("Done"), goOn)
        case .over, nil:
            if state.mayTeachLips { main(L10n.tr("Try again")) { state.beginLipLessonAgain() } }
        }
    }

    // MARK: What else can be done

    @ViewBuilder
    private var others: some View {
        switch scene {
        case .hello:
            if let note {
                Text(note)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .say:
            if !ear.isHeard { skip }
        case .typing:
            otherTypingActs
            skip
        case .wait:
            let status = state.speechModelStatus
            if AroundWait.offersCancel(acts: WelcomeModel(state.modelState, status: status).acts) {
                quiet(status.title(for: .cancel), state.cancelModelInstall)
                    .accessibilityHint(status.hint(for: .cancel))
            }
        case .key, .whisper: keyOthers
        case .better:
            quiet(L10n.tr("Not now")) {
                state.noteEnglishWasDeclined()
                goOn()
            }
            .keyboardShortcut(.cancelAction)
        case .lips:
            if scene.hasPad(state) {
                keyOthers
            } else {
                if !state.accessibilityGranted { otherTypingActs }
                skip
            }
            if state.mayTeachLips, !isTaken {
                quiet(L10n.mac("Let Ramble learn my lips")) { window.carryOut(.tryIt(.teachLips)) }
            }
        case .reading:
            if state.isReadingLines || state.readingEnd != .done { skip }
        case .teachLips:
            switch state.lipLesson?.stage {
            case .learning, .over(.better): EmptyView()
            case .reading, .over, nil: skip
            }
        case .over: EmptyView()
        }
    }

    @ViewBuilder
    private var otherTypingActs: some View {
        ForEach(Array(state.typingStep.acts.dropLast()), id: \.self) { act in
            TypingAct(state: state, act: act, kind: .quiet)
        }
    }

    @ViewBuilder
    private var keyOthers: some View {
        if localTrial.phase == .listening {
            quiet(L10n.tr("Cancel")) { localTrial.cancel() }
        } else if hasSentence {
            if !state.accessibilityGranted {
                quiet(L10n.tr("Try again"), speak).disabled(isTaken)
                quiet(L10n.mac("Allow typing")) { state.requestAccessibility() }
            }
        } else {
            skip
        }
    }

    private func speak() {
        localTrial.start(with: state) { [window] text in window.welcomeTrialText = text }
    }

    /// Where there is something to know before the press.
    private var note: String? {
        guard state.modelState.isWaitingForAPress, state.remainingDownloadMegabytes > 0 else { return nil }
        return L10n.mac(
            "Starts one download, %@ MB. No account.", String(describing: state.remainingDownloadMegabytes)
        )
    }

    // MARK: Parts

    private func main(_ title: String, _ act: @escaping () -> Void) -> some View {
        StageButton(title, act: act)
    }

    private func quiet(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.pill(.quiet))
    }

    private var skip: some View {
        quiet(L10n.tr("Not now"), goOn)
    }
}

extension AroundScene {
    /// A sentence can be said into this scene now. The lips need everything that
    /// belongs to them first.
    @MainActor
    func hasPad(_ state: AppState) -> Bool {
        switch self {
        case .key, .whisper: true
        case .lips: state.mayTryLips
        case .reading: state.isReadingLines
        case .teachLips: state.lipLesson?.stage == .reading
        case .hello, .say, .typing, .wait, .better, .over: false
        }
    }
}

// MARK: - The stage in numbers

enum AroundStage {
    /// As high as the listening sign, so nothing moves when it comes.
    static let sign: CGFloat = 44
    static let mouth = CGSize(width: 340, height: 160)
    /// The mouth of Home's card, seen from closer.
    static let mouthZoom: CGFloat = 1.5
    static let smallMouthZoom: CGFloat = 0.85
}

/// Somebody talks. It says it once and then rests, and once more each time `isMoving` begins.
struct SpeakingMouth: View {
    var isMoving = false
    var zoom = AroundStage.mouthZoom

    var body: some View {
        let size = zoom / AroundStage.mouthZoom
        ReedPictureView(.mouthAlone, isOn: true, isHovered: isMoving, zoom: zoom)
            .frame(width: AroundStage.mouth.width * size, height: AroundStage.mouth.height * size)
            // The picture has air of its own over the lips and under them, so the words come closer.
            .padding(.vertical, -20 * size)
    }
}

/// As large as one line allows: the first words of Ramble are short in one language and long in
/// another.
struct FittingTitle: View {
    static let welcome = [WindowType.welcome, WindowType.sentence, WindowType.sentenceNarrow]

    let words: String
    /// The largest first.
    let sizes: [WindowType.Role]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(sizes.indices, id: \.self) { at in
                Text(words)
                    .written(sizes[at])
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

/// How far a lesson is: a dot for every line, dark once it is done, and the one that is now as long
/// as two.
struct StepDots: View {
    let done: Int
    let of: Int
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<max(0, of), id: \.self) { at in
                Capsule(style: .circular)
                    .fill(at <= done ? Bauspiel.Palette.ink : Bauspiel.Palette.divider)
                    .frame(width: at == done ? 22 : 7, height: 7)
            }
        }
        .animation(still ? nil : Bauspiel.Motion.slide, value: done)
        .frame(height: 28)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Hello

/// Hears that somebody speaks, for the first scene. What was said is thrown
/// away with the microphone's last sample: no model reads it and nothing is
/// kept.
@MainActor
@Observable
final class AroundEar {
    /// So long nobody has to hurry, and nobody forgets an open microphone.
    static let patience = 30

    private(set) var isOpen = false
    private(set) var isHeard = false
    /// It was open to the end and heard nobody.
    private(set) var isDeaf = false
    /// Allow was pressed here, and macOS is asking.
    @ObservationIgnored var isAwaited = false
    @ObservationIgnored private var capture: LocalDemoAudioCapture?
    @ObservationIgnored private var work: [Task<Void, Never>] = []

    var wind: Double { capture?.wind ?? 0 }

    func open(for state: AppState) {
        guard !isOpen, !isHeard else { return }
        close()
        isDeaf = false
        let device = state.preferredInputDeviceID
        let given = state.makeGameMicrophone?(device)
        let mic = LocalDemoAudioCapture(
            source: given ?? MicrophoneAudioSource(preferredInputDeviceID: device), maxSeconds: Self.patience
        )
        let isGiven = given != nil
        capture = mic
        isOpen = true
        work = [
            Task { [weak self] in
                _ = await mic.listen { isGiven || Permissions.microphoneCaptureState.isGranted }
                guard let self, !Task.isCancelled else { return }
                isDeaf = !isHeard
                close()
            },
            Task { [weak self] in
                var hearing = AroundHearing()
                while !Task.isCancelled, !hearing.isHeard {
                    try? await Task.sleep(for: .milliseconds(50))
                    hearing.hear(mic.loudness, at: ProcessInfo.processInfo.systemUptime)
                }
                if !Task.isCancelled { self?.isHeard = true }
            },
        ]
    }

    func close(forgetting: Bool = false) {
        for task in work { task.cancel() }
        work = []
        capture?.cancel()
        capture = nil
        isOpen = false
        if forgetting {
            isHeard = false
            isDeaf = false
        }
    }
}

// MARK: - What is here

extension AppState {
    var aroundFacts: AroundFacts {
        AroundFacts(
            hearsYou: microphoneGranted,
            typesForYou: accessibilityGranted,
            knowsTheWords: AroundWait.canAdvance(
                modelReady: modelState.isReady,
                isEngineReady: isEngineReady,
                hasEngineBeenReady: hasEngineBeenReady,
                isPreparingEngine: isPreparingEngine
            ),
            canGetEnglish: mayOfferEnglish,
            isInEnglish: L10n.shared.language == .english
        )
    }

    private var mayOfferEnglish: Bool {
        !secondEars.readyLanguages.contains(.english) && voicePack.canHave(.englishHelper)
            && voicePack.model(for: .english) == .off
            && VoiceOfferPolicy.canOffer(.betterEnglish, state: voiceOfferState, now: voiceOfferClock()) == nil
    }

    /// Offered in the first steps counts like offered after a dictation.
    func noteEnglishWasOffered() {
        voiceOfferState.recordShown(.betterEnglish, at: voiceOfferClock())
    }

    func noteEnglishWasDeclined() {
        voiceOfferState.betterEnglish.notNowCount += 1
    }
}

private extension ModelState {
    /// Nothing comes before the person asks for it.
    var isWaitingForAPress: Bool {
        switch self {
        case .notInstalled, .failed, .repairRequired: true
        case .downloading, .verifying, .ready, .deleting: false
        }
    }
}
