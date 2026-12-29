import AppKit
import DictationAudio
import DictationCore
import LocalASR
import Observation
import RambleCore
import SwiftUI
import VoiceLessons

/// The first minutes with Ramble. Nothing is explained that can be done: the
/// person says hello and the reeds bend, lets Ramble type, holds the key and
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
    /// Back to where it was asked for, or on to Home.
    let leave: () -> Void

    /// Behind another app no microphone opens by itself.
    @State private var isInFront = NSApplication.shared.isActive
    @State private var ear = AroundEar()
    @State private var gust = AroundGust()
    @State private var neighbour = AroundNeighbour()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }

    var body: some View {
        page
        .onChange(of: scene) { _, _ in arrive() }
        .onAppear(perform: arrive)
        .onDisappear {
            ear.close()
            neighbour.leave(state)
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
        .onChange(of: state.modelState.isReady) { _, isReady in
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
            if isTheir {
                // The lips are asked only about what the three microphones heard, also here.
                state.expectWhisper()
                neighbour.sitDown(beside: state)
            } else {
                neighbour.leave(state)
            }
        }
        .onChange(of: scene == .lips && isInFront && isListening) { _, isWhispering in
            if isWhispering { neighbour.talk() } else { neighbour.hush() }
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
        if walk.scene == .over, walk.isTrial || isAgain || facts.isReady { return leave() }
        withAnimation(still ? nil : Bauspiel.Motion.move) {
            // The list says what is still missing, and has the buttons for it.
            if walk.scene == .over { window.welcomeStage = .setup } else { window.around = walk }
        }
    }

    private func arrive() {
        if NSApplication.shared.isActive { isInFront = true }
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
            let height = place.size.height
            let isCompact = height < 700 || shape.isNarrow
            VStack(spacing: 0) {
                PageWithFoot(foot: AroundStage.height(
                    in: height, isNarrow: shape.isNarrow, isUnderAPicture: scene == .lips && !isCompact
                ), reachesUp: true) {
                    VStack(spacing: 0) {
                        header
                        ScrollView {
                            ZStack(alignment: .topLeading) {
                                AroundWords(
                                    state: state, window: window, isAgain: isAgain, ear: ear,
                                    localTrial: localTrial, isCompact: isCompact,
                                    isWhispering: neighbour.isTalking, blow: gust.blow
                                )
                                .id(scene)
                                .transition(.asymmetric(insertion: comes, removal: .identity))
                            }
                            .frame(maxWidth: 720, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, shape.side)
                            .padding(.vertical, 12)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                } bottom: {
                    field
                }
                AroundButtons(
                    state: state, window: window, isAgain: isAgain, ear: ear, localTrial: localTrial,
                    goOn: goOn, listen: listen, leave: leave
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            if scene == .hello {
                LanguageWord().padding(.top, WindowSize.bar).padding(.trailing, 32)
            }
        }
    }

    private var comes: AnyTransition {
        still ? .opacity : .opacity.combined(with: .offset(y: 4))
    }

    private var header: some View {
        ZStack {
            if scene != .hello {
                if !window.around.isTrial {
                    let steps = window.around.steps(state.aroundFacts)
                    StoryReeds(lines: AroundStage.reeds(standing: steps.stand), of: steps.of)
                } else if scene == .teachLips, let lesson = state.lipLesson, lesson.stage == .reading {
                    // One for every line that counts.
                    StoryReeds(lines: AroundStage.reeds(standing: lesson.sitting.done), of: LipSitting.enough)
                } else if scene == .reading, let reading = state.readingLesson?.reading {
                    StoryReeds(lines: AroundStage.reeds(standing: reading.done), of: reading.all)
                }
                HStack(spacing: 12) {
                    // Waiting has a row of its own for it.
                    if scene != .wait { AroundDownload(state: state) }
                    Spacer(minLength: 0)
                    // To try one thing has its way back under the field, and so has the waiting.
                    if !window.around.isTrial, scene != .better, scene != .wait {
                        Button(isAgain ? L10n.tr("Done") : L10n.mac("Skip setup"), action: leave)
                            .buttonStyle(.pill(.quiet))
                            // Where a sentence is spoken, Escape takes it back.
                            .keyboardShortcut(isAgain && !scene.hasPad(state) ? KeyboardShortcut.cancelAction : nil)
                    }
                }
            }
        }
        .frame(minHeight: WindowSize.pill)
        .padding(.leading, max(shape.side, 76))
        .padding(.trailing, shape.side)
        .padding(.top, WindowSize.bar - WindowSize.margin)
        .padding(.bottom, 6)
    }

    private var field: some View {
        GameField(
            guests: [], playing: [], peeks: [:],
            // The sun is the recording light, here as everywhere. It comes up when the microphone hears.
            isLive: ear.isOpen || localTrial.phase == .listening || state.microphoneHears && !state.isRamblePaused,
            wind: { [state, ear, localTrial] in ear.isOpen ? ear.wind : localTrial.wind(orOf: state) },
            loud: { _ in 0 },
            gust: { [gust] in gust.level }
        )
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
        if case .downloading = state.modelState {
            let share = (state.modelState.progress ?? 0)
                .formatted(.percent.precision(.fractionLength(0)).locale(L10n.shared.language.locale))
            Text(L10n.mac("Downloading the speech model, %@", share))
                .written(WindowType.small, Bauspiel.Palette.caption)
                .monospacedDigit()
                .lineLimit(1)
        }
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
    /// The key is held beside the two who talk.
    let isWhispering: Bool
    let blow: () -> Void

    @State private var microphones = Microphones()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: The scenes

    @ViewBuilder
    private var hello: some View {
        Text(L10n.mac("Talk instead of typing."))
            .written(isCompact ? WindowType.sentence : WindowType.welcome)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        lead(L10n.mac("Ramble writes what you say. It all happens on this Mac."))
    }

    @ViewBuilder
    private var say: some View {
        title(ear.isHeard ? L10n.mac("Ramble hears you.") : L10n.mac("Say hello."))
        lead(sayLead)
        if ear.isDeaf { ListeningMicrophone(state: state) }
    }

    private var sayLead: String {
        if ear.isHeard { return L10n.mac("The red dot means the microphone is on.") }
        if ear.isDeaf { return L10n.tr("Ramble cannot hear you. Check the microphone.") }
        if state.microphoneGranted { return L10n.mac("The grass bends when Ramble hears you.") }
        return state.microphoneRefused
            ? L10n.tr("The microphone is off for Ramble.")
            : L10n.tr("Allow the microphone so Ramble can hear you.")
    }

    @ViewBuilder
    private var typing: some View {
        title(L10n.mac("Let Ramble type for you."))
        TypingStep(state: state)
    }

    /// Nobody has to stay for it: the download goes on without this page.
    @ViewBuilder
    private var wait: some View {
        title(L10n.mac("One download, then you can talk."))
        ModelStep(state: state)
    }

    @ViewBuilder
    private var key: some View {
        hold()
        pad(.speak)
    }

    /// The usual key, and that is all there is to it.
    @ViewBuilder
    private var whisper: some View {
        holdToWhisper
        pad(.whisper)
    }

    @ViewBuilder
    private var holdToWhisper: some View {
        hold(.whisper)
            .watches(microphones, of: state)
        if microphones.isLow, let level = microphones.level {
            LowMicrophone(microphones: microphones, level: level)
        }
    }

    /// The same words as in the small window after somebody's first whisper.
    @ViewBuilder
    private var better: some View {
        title(VoiceOfferCopy.message(for: .betterEnglish))
        lead(VoiceOffer.size(state.voicePack.megabytes(for: .english)))
    }

    @ViewBuilder
    private var lips: some View {
        if !isCompact {
            ReedPictureView(.mouthAlone, isOn: true, isHovered: isWhispering)
                .frame(width: 220, height: 100)
                // The mouth stands over the first word.
                .padding(.leading, -46)
        }
        hold(.whisper)
        if AroundScene.lips.hasPad(state) {
            pad(.lips)
        } else if !state.accessibilityGranted {
            TypingStep(state: state)
        } else {
            LipsFoot(state: state, window: window, help: state.lipsHelp) {
                if let first = state.turnOnLips() { window.carryOut(first) }
            }
        }
    }

    /// Three lines aloud and three whispered, and then Ramble knows who whispers here.
    @ViewBuilder
    private var reading: some View {
        if let lesson = state.readingLesson, let line = lesson.reading.line, lesson.stage == .reading {
            if lesson.reading.way == .whispered { holdToWhisper } else { hold(.read) }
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
            if end == .done {
                LipsFoot(state: state, window: window, help: state.lipsHelp) {
                    if let first = state.turnOnLips() { window.carryOut(first) }
                }
            }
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
            dare: dare, isCompact: isCompact, blow: blow
        )
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .written(role)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(still ? nil : Bauspiel.Motion.move, value: text)
            .accessibilityAddTraits(.isHeader)
            .onAppear { tell(text) }
            .onChange(of: text) { _, now in tell(now) }
    }

    /// The button that was pressed stays where it is, so a screen reader has to
    /// be told that something else stands above it.
    private func tell(_ text: String) {
        SystemAccessibilityAnnouncer().announce(text, urgent: false)
    }

    private func lead(_ text: String) -> some View {
        Text(text)
            .written(WindowType.lead, Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(still ? nil : Bauspiel.Motion.move, value: text)
    }
}

// MARK: - What a scene offers

/// The buttons stand in one place through the whole walk, under the field and
/// never behind it.
private struct AroundButtons: View {
    var state: AppState
    @Bindable var window: WindowModel
    let isAgain: Bool
    var ear: AroundEar
    var localTrial: WelcomeLocalTrial
    let goOn: () -> Void
    let listen: () -> Void
    let leave: () -> Void

    @Environment(\.windowShape) private var shape

    private var scene: AroundScene { window.around.scene }
    /// A dictation or a recording has the microphone.
    private var isTaken: Bool { state.gameCaptureActive }

    var body: some View {
        VStack(spacing: 10) {
            FlowRow(spacing: 10, lineSpacing: 10) { buttons }
                .frame(minHeight: WindowSize.pillLarge)
            Text(note ?? " ")
                .written(WindowType.small, Bauspiel.Palette.caption)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(note == nil)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, shape.side)
        .padding(.top, 10)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private var buttons: some View {
        switch scene {
        case .hello:
            main(L10n.tr("Start")) {
                if state.modelState.isWaitingForAPress { state.installModel() }
                goOn()
            }
            if isAgain { quiet(L10n.tr("Not now"), leave) }
        case .say: say
        case .typing: skip()
        case .wait: quiet(L10n.tr("Not now"), leave).keyboardShortcut(.cancelAction)
        case .key, .whisper: key
        case .better: better
        case .lips:
            if scene.hasPad(state) { key } else { skip() }
            if state.mayTeachLips, !isTaken {
                soft(L10n.mac("Let Ramble learn my lips")) { window.carryOut(.tryIt(.teachLips)) }
            }
        case .reading: reading
        case .teachLips: teachLips
        case .over: EmptyView()
        }
    }

    @ViewBuilder
    private var reading: some View {
        if state.isReadingLines {
            skip()
        } else if state.readingEnd == .done {
            main(L10n.tr("Done"), goOn)
        } else {
            main(L10n.tr("Try again"), state.beginReadingAgain)
            skip()
        }
    }

    @ViewBuilder
    private var teachLips: some View {
        switch state.lipLesson?.stage {
        case .reading: skip()
        case .learning, .over(.better): main(L10n.tr("Done"), goOn)
        case .over, nil:
            if state.mayTeachLips { main(L10n.tr("Try again")) { state.beginLipLessonAgain() } }
            skip()
        }
    }

    /// Return went from page to page until here, so it must not begin a download.
    @ViewBuilder
    private var better: some View {
        Button(VoiceOffer.actionTitle(for: .betterEnglish)) {
            state.switchOnModel(for: .english)
            goOn()
        }
        .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
        quiet(L10n.tr("Not now")) {
            state.dismissVoiceOfferAsNotNow(.betterEnglish)
            goOn()
        }
        .keyboardShortcut(.cancelAction)
    }

    private var onwards: String { window.around.isLast(state.aroundFacts) ? L10n.tr("Done") : L10n.mac("Next") }

    @ViewBuilder
    private var say: some View {
        if ear.isHeard {
            main(L10n.mac("Next"), goOn)
        } else if !state.microphoneGranted {
            let step = WelcomeStep.microphone(isGranted: false, isRefused: state.microphoneRefused)
            ForEach(step.acts, id: \.self) { act in
                main(act.title) {
                    ear.isAwaited = act == .allowMicrophone
                    if act == .microphoneSettings { state.openMicrophoneSettings() } else { state.requestMicrophone() }
                }
                .accessibilityHint(L10n.mac("The microphone"))
            }
            skip()
        } else {
            if ear.isDeaf { main(L10n.tr("Try again"), listen) }
            skip()
        }
    }

    @ViewBuilder
    private var key: some View {
        let hasSentence = WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText)
        if localTrial.phase == .listening {
            main(L10n.tr("Stop")) { localTrial.finish() }
            quiet(L10n.tr("Cancel")) { localTrial.cancel() }
        } else if hasSentence, localTrial.phase == .idle {
            main(onwards, goOn)
            if !state.accessibilityGranted { soft(L10n.tr("Try again"), speak).disabled(isTaken) }
        } else {
            if !state.accessibilityGranted {
                main(scene == .whisper && localTrial.miss == nil ? L10n.tr("Start") : localTrial.startTitle, speak)
                    .disabled(isTaken || localTrial.phase != .idle)
            }
            skip()
        }
    }

    private func speak() {
        localTrial.start(with: state) { [window] text in window.welcomeTrialText = text }
    }

    /// One line under the buttons, where there is something to know before the
    /// press.
    private var note: String? {
        guard scene == .hello, state.modelState.isWaitingForAPress, state.remainingDownloadMegabytes > 0 else {
            return nil
        }
        return L10n.mac(
            "Starts one download, %@ MB. No account.", String(describing: state.remainingDownloadMegabytes)
        )
    }

    // MARK: Parts

    private func main(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act)
            .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
            .keyboardShortcut(.defaultAction)
    }

    private func soft(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.pill(.soft, height: WindowSize.pillLarge))
    }

    private func quiet(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
    }

    private func skip() -> some View {
        quiet(window.around.isTrial ? L10n.tr("Not now") : L10n.tr("Skip"), goOn)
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

// MARK: - The field

enum AroundStage {
    /// One height through the whole walk, so the field stays the same field. In
    /// the smallest window the words need the place more than the reeds do. The lips are
    /// tried on a page of their own, and there the mouth over the words needs it as well.
    static func height(in sheet: CGFloat, isNarrow: Bool, isUnderAPicture: Bool = false) -> CGFloat {
        let wanted = isNarrow ? min(240, max(130, sheet * 0.30)) : min(300, max(160, sheet * 0.34))
        let room = sheet - (isUnderAPicture ? 620 : 480) - max(0, 640 - sheet) * 0.75
        return max(80, min(wanted, room))
    }

    static func reeds(standing: Int) -> [FfiGameLine] {
        (0..<max(0, standing)).map { at in
            FfiGameLine(verdict: .through, height: 0.45 + Double(at * 5 % 7) / 14, guests: [], understood: nil)
        }
    }
}

/// Wind that nobody spoke. It bends the reeds and carries words off, and no sun
/// comes up with it.
@MainActor
final class AroundGust {
    private var began: TimeInterval?

    func blow() { began = ProcessInfo.processInfo.systemUptime }

    var level: Double {
        guard let began else { return 0 }
        return Self.level(after: ProcessInfo.processInfo.systemUptime - began)
    }

    /// Up at once, and slowly down again.
    nonisolated static func level(after time: TimeInterval) -> Double {
        guard time >= 0, time < 1.4 else { return 0 }
        return time < 0.15 ? time / 0.15 : (1.4 - time) / 1.25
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

// MARK: - The next table

/// Two people at the next table, out of this Mac's own speakers. They talk only
/// while a whisper is tried out beside them.
@MainActor
@Observable
final class AroundNeighbour {
    /// Half as loud as the game begins with: that one is read aloud.
    static let volume = 0.07

    private(set) var isTalking = false
    @ObservationIgnored private var output: (any GameNoiseOutput)?

    func sitDown(beside state: AppState) {
        guard output == nil else { return }
        let output: any GameNoiseOutput = state.makeGameOutput?() ?? GameSoundPlayer()
        output.observeOutput(true)
        self.output = output
        // "Turn sound down while I talk" would turn them down, too.
        state.hasNextTable = true
    }

    func talk() {
        guard let output, !isTalking else { return }
        isTalking = true
        // Other speakers may be much louder.
        output.watchRoute { [weak self] in self?.hush() }
        // Lips are read in English, so the words that are in the way are English, too.
        output.start(language: .english)
        output.setGuests([FfiGuestShare(guest: .neighbours, share: 1)], seconds: 0)
        output.setVolume(Self.volume, seconds: 0.3)
    }

    func hush() {
        guard isTalking else { return }
        isTalking = false
        output?.setVolume(0, seconds: 0.2)
        output?.pause(after: 0.2)
    }

    func leave(_ state: AppState) {
        isTalking = false
        state.hasNextTable = false
        output?.observeOutput(false)
        output = nil
    }
}

// MARK: - What is here

extension AppState {
    var aroundFacts: AroundFacts {
        AroundFacts(
            hearsYou: microphoneGranted, typesForYou: accessibilityGranted, knowsTheWords: modelState.isReady,
            canGetEnglish: mayOfferEnglish, isInEnglish: L10n.shared.language == .english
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
