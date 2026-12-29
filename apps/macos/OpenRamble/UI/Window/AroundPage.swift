import AppKit
import DictationAudio
import DictationCore
import LocalASR
import Observation
import RambleCore
import SwiftUI

/// The first minutes with Ramble. Nothing is explained that can be done: the
/// person says hello and the reeds bend, holds the key, changes their mind, and
/// sends the next table's words away with the wind. One thing at a time, all of
/// it on this Mac, and every scene can be passed over.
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
    @State private var cafe = WhatsNewCafeDemo()
    @State private var gust = AroundGust()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }

    var body: some View {
        ZStack {
            switch scene {
            case .lesson:
                VoicePage(state: state, window: window, leave: { goOn() })
            case .whisper:
                goose
            default:
                stagePage
            }
        }
        .onChange(of: scene) { _, _ in arrive() }
        .onAppear(perform: arrive)
        .onDisappear {
            ear.close()
            cafe.stop()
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

    /// A dictation, a recording and whatever lies over the page have the
    /// microphone to themselves. Hello listens again after them.
    private var mayListen: Bool {
        isInFront && state.microphoneGranted && !state.gameCaptureActive
            && !window.isWhatsNewPresented && !window.isVoiceControlPresented
    }

    private func hush() {
        ear.close()
        if cafe.phase == .listening { cafe.stop() } else { cafe.player.stop() }
        if localTrial.phase == .listening { localTrial.cancel() }
    }

    // MARK: - On and on

    private func goOn(toTheLesson: Bool = false, past skipped: Set<AroundScene> = []) {
        let facts = state.aroundFacts
        var walk = window.around
        walk.goOn(facts, toTheLesson: toTheLesson, past: skipped)
        if walk.scene == .whisper, state.prepareWhisperOneLineCheck(onAVisit: true) == nil {
            walk.goOn(facts)
        }
        // The next pad is an empty one.
        localTrial.cancel()
        window.welcomeTrialText = ""
        withAnimation(still ? nil : Bauspiel.Motion.move) {
            // The list says what is still missing, and has the buttons for it.
            if walk.scene == .done, !facts.isReady, !isAgain {
                window.welcomeStage = .setup
            } else {
                window.around = walk
            }
        }
    }

    private func arrive() {
        if NSApplication.shared.isActive { isInFront = true }
        if scene != .say { ear.close(forgetting: true) }
        if scene != .cafe { cafe.stop() }
        listen()
    }

    private func listen() {
        guard scene == .say, mayListen else { return }
        ear.open(for: state)
    }

    // MARK: - The goose

    @ViewBuilder
    private var goose: some View {
        if let game = state.game {
            GamePage(
                game: game,
                leave: { goOn() },
                shortcut: window.key,
                isCaptureActive: { [state] in state.gameCaptureActive },
                isSystemAudioIntroPresented: state.isSystemAudioIntroPresented
            )
            .onAppear { game.observeOutput(true) }
            .onDisappear { game.observeOutput(false) }
        } else {
            Color.clear.onAppear { goOn() }
        }
    }

    // MARK: - The stage

    private var stagePage: some View {
        GeometryReader { place in
            let height = place.size.height
            VStack(spacing: 0) {
                PageWithFoot(foot: AroundStage.height(in: height, isNarrow: shape.isNarrow), reachesUp: true) {
                    VStack(spacing: 0) {
                        header
                        ScrollView {
                            ZStack(alignment: .topLeading) {
                                AroundWords(
                                    state: state, window: window, isAgain: isAgain, ear: ear, cafe: cafe,
                                    localTrial: localTrial, isCompact: height < 700 || shape.isNarrow, blow: gust.blow,
                                    teach: { goOn(toTheLesson: true) }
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
                    state: state, window: window, isAgain: isAgain, ear: ear, cafe: cafe, localTrial: localTrial,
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
                let steps = window.around.steps(state.aroundFacts)
                StoryReeds(lines: AroundStage.reeds(standing: steps.stand), of: steps.of)
                HStack(spacing: 12) {
                    // Waiting has a row of its own for it.
                    if scene != .wait { AroundDownload(state: state) }
                    Spacer(minLength: 0)
                    if scene != .done {
                        Button(L10n.mac("Finish"), action: leave)
                            .buttonStyle(.pill(.quiet))
                            // Where a sentence is spoken, Escape takes it back.
                            .keyboardShortcut(isAgain && scene != .key && scene != .mind ? KeyboardShortcut.cancelAction : nil)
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
        let stage = AroundStage(scene, isOnlyMe: window.around.isOnlyMe, share: state.modelState.progress ?? 0)
        return GameField(
            guests: stage.guests,
            playing: stage.playing,
            peeks: stage.peeks,
            // The sun is the recording light, here as everywhere.
            isLive: isListening,
            wind: { [state, ear, cafe, localTrial] in
                if ear.isOpen { return ear.loudness }
                return cafe.phase == .listening ? cafe.loudness : localTrial.loudness(orOf: state)
            },
            loud: { _ in AroundStage.chatter(at: ProcessInfo.processInfo.systemUptime) },
            gust: { [gust] in gust.level }
        )
    }

    private var isListening: Bool {
        ear.isOpen || cafe.phase == .listening || localTrial.phase == .listening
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
            Text(L10n.mac("The speech model, %@", share))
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
    var cafe: WhatsNewCafeDemo
    var localTrial: WelcomeLocalTrial
    let isCompact: Bool
    let blow: () -> Void
    /// To the lesson of the voice.
    let teach: () -> Void

    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var scene: AroundScene { window.around.scene }
    private var hasSentence: Bool { WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch scene {
            case .hello: hello
            case .say: say
            case .typing: typing
            case .key, .mind: key
            case .onlyYou: onlyYou
            case .cafe: inTheCafe
            case .lips: lips
            case .wait: wait
            case .done: done
            case .lesson, .whisper: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: The scenes

    @ViewBuilder
    private var hello: some View {
        Text(L10n.mac("Think out loud in a loud room."))
            .written(isCompact ? WindowType.sentence : WindowType.welcome)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        lead(L10n.mac("Ramble writes what you say. It all happens on this Mac."))
    }

    @ViewBuilder
    private var say: some View {
        let isHeard = ear.isHeard
        title(isHeard ? L10n.mac("There you are.") : L10n.mac("Say hello."), face: isHeard ? .smiles : .talks)
        lead(sayLead)
        if ear.isDeaf { ListeningMicrophone(state: state) }
    }

    private var sayLead: String {
        if ear.isHeard { return L10n.mac("The red sun is up only while the microphone is open.") }
        if ear.isDeaf { return L10n.tr("Ramble cannot hear you. Check the microphone.") }
        if state.microphoneGranted { return L10n.mac("The reeds bend when Ramble hears you.") }
        return state.microphoneRefused
            ? L10n.tr("The microphone is off for Ramble.")
            : L10n.tr("Allow the microphone so Ramble can hear you.")
    }

    @ViewBuilder
    private var typing: some View {
        title(L10n.mac("Let Ramble type for you."), face: .smiles)
        TypingStep(state: state)
    }

    @ViewBuilder
    private var key: some View {
        cue(hasSentence ? .smiles : .talks) {
            if scene == .key {
                HoldAndSpeak(state: state, role: role)
            } else {
                heading(L10n.mac("Now change your mind."))
            }
        }
        .onAppear {
            tell(scene == .key
                ? Sentence(L10n.mac("Hold %@ and speak.")).spoken([state.hotkey.title])
                : L10n.mac("Now change your mind."))
        }
        WelcomeTryItView(
            state: state, window: window, isAgain: isAgain, localTrial: localTrial,
            dare: scene == .key ? .speak : .changeYourMind, isCompact: isCompact, blow: blow
        )
    }

    @ViewBuilder
    private var onlyYou: some View {
        let isOnlyMe = window.around.isOnlyMe
        title(
            isOnlyMe ? L10n.mac("Only your words stay.") : L10n.mac("The next table talks too."),
            face: isOnlyMe ? .smiles : .sighs
        )
        lead(onlyYouLead)
        WindWords(
            line: WindLine(marked: L10n.mac(
                "Let’s launch on Tuesday [did you feed the cat] and show everybody [two flat whites, please] the new page."
            )),
            isBlown: isOnlyMe,
            role: isCompact ? WindowType.wordsLong : WindowType.words
        )
        WhoseWords(isOnlyMe: isOnlyMe) { onlyMe in
            if onlyMe, !isOnlyMe { blow() }
            window.around.isOnlyMe = onlyMe
        }
    }

    private var onlyYouLead: String {
        guard window.around.isOnlyMe else { return L10n.mac("Whose words do you want?") }
        return state.knowsVoice
            ? L10n.mac("That is Voice Lock. Ramble knows your voice already.")
            : L10n.mac("That is Voice Lock. It takes 15 seconds to learn your voice.")
    }

    @ViewBuilder
    private var inTheCafe: some View {
        switch cafe.phase {
        case let .result(visit):
            title(L10n.mac("Ramble writes only you."), face: .smiles)
            CafeWords(visit: visit, blow: blow)
        case .mixing:
            title(L10n.mac("Your voice, in a loud café."), face: .smiles)
            HStack(spacing: 10) {
                WritingSign()
                lead(L10n.mac("Mixing with the café…"))
            }
        case .idle, .listening, .tooShort, .failed:
            title(L10n.mac("Your voice, in a loud café."), face: .talks)
            lead(cafeLead)
            Text(verbatim: VoiceTeachingStep.spoken.line(at: 0))
                .written(isCompact ? WindowType.wordsLong : WindowType.words)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cafeLead: String {
        switch cafe.phase {
        case .tooShort: L10n.mac("Speak for about 4 seconds so the café mix can run.")
        case .failed: L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings.")
        default: L10n.mac("Read this line aloud, then press Stop to hear the café mix.")
        }
    }

    @ViewBuilder
    private var lips: some View {
        title(L10n.mac("It can read your lips too."), face: .hushes)
        VoiceCameraChoiceRow(state: state, teach: teach)
    }

    @ViewBuilder
    private var wait: some View {
        title(L10n.mac("The words are on their way."), face: .smiles)
        ModelStep(state: state)
    }

    @ViewBuilder
    private var done: some View {
        title(L10n.mac("Go and ramble."), face: .smiles)
        HoldAndSpeak(state: state, role: WindowType.wordsLong)
    }

    // MARK: Parts

    private var role: WindowType.Role { isCompact ? WindowType.sentenceNarrow : WindowType.sentence }

    private func cue(_ face: GameFace, @ViewBuilder words: () -> some View) -> some View {
        HStack(spacing: 14) {
            FaceView(face) { [state, ear, localTrial] in
                ear.isOpen ? ear.loudness : localTrial.loudness(orOf: state)
            }
            words()
        }
    }

    private func title(_ text: String, face: GameFace) -> some View {
        cue(face) { heading(text) }
            .onAppear { tell(text) }
            .onChange(of: text) { _, now in tell(now) }
    }

    /// The button that was pressed stays where it is, so a screen reader has to
    /// be told that something else stands above it.
    private func tell(_ text: String) {
        SystemAccessibilityAnnouncer().announce(text, urgent: false)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .written(role)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(still ? nil : Bauspiel.Motion.move, value: text)
            .accessibilityAddTraits(.isHeader)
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
    var cafe: WhatsNewCafeDemo
    var localTrial: WelcomeLocalTrial
    let goOn: (_ toTheLesson: Bool, _ past: Set<AroundScene>) -> Void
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
            main(L10n.mac("Let’s go")) {
                if state.modelState.isWaitingForAPress { state.installModel() }
                next()
            }
            quiet(L10n.tr("Not now"), leave)
        case .say: say
        case .key, .mind: key
        case .onlyYou: onlyYou
        case .cafe: inTheCafe
        case .lips: main(L10n.mac("Next"), next)
        case .wait: quiet(L10n.tr("Not now"), leave)
        case .done: main(isAgain ? L10n.tr("Done") : L10n.tr("Start"), leave)
        case .typing: skip()
        case .lesson, .whisper: EmptyView()
        }
    }

    @ViewBuilder
    private var say: some View {
        if ear.isHeard {
            main(L10n.mac("Next"), next)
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
            main(L10n.mac("Next"), next)
            if !state.accessibilityGranted { soft(L10n.tr("Try again"), speak).disabled(isTaken) }
        } else {
            if !state.accessibilityGranted {
                main(L10n.mac("Speak a test sentence"), speak).disabled(isTaken || localTrial.phase != .idle)
            }
            skip()
        }
    }

    private func speak() {
        localTrial.start(with: state) { [window] text in window.welcomeTrialText = text }
    }

    @ViewBuilder
    private var onlyYou: some View {
        if window.around.isOnlyMe {
            if !state.knowsVoice {
                main(L10n.mac("Teach it my voice")) { goOn(true, []) }
            } else if state.aroundFacts.isReady, state.aroundFacts.hasCafe {
                main(L10n.mac("Try it in a café"), next)
            }
        }
        skip(past: [.cafe])
    }

    @ViewBuilder
    private var inTheCafe: some View {
        switch cafe.phase {
        case .idle:
            main(L10n.tr("Start")) { cafe.start(with: state) }.disabled(isTaken)
            skip()
        case .listening:
            main(L10n.tr("Stop")) { cafe.finish() }
            quiet(L10n.tr("Cancel")) { cafe.stop() }
        case .mixing:
            skip()
        case .tooShort, .failed:
            main(L10n.tr("Try again")) { cafe.start(with: state) }.disabled(isTaken)
            skip()
        case let .result(visit):
            main(L10n.mac("Next"), next)
            if !visit.sound.isEmpty {
                soft(cafe.player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")) { cafe.player.toggle(visit.sound) }
                    .disabled(isTaken)
            }
        }
    }

    /// One line under the buttons, where there is something to know before the
    /// press.
    private var note: String? {
        switch scene {
        case .hello:
            state.modelState.isWaitingForAPress && state.remainingDownloadMegabytes > 0
                ? L10n.mac("Starts one download, %@ MB. No account.", String(describing: state.remainingDownloadMegabytes))
                : nil
        case .onlyYou:
            window.around.isOnlyMe && !state.knowsVoice
                ? L10n.tr("Your voice profile is about 1 KB. It stays on this Mac, and you can delete it in Settings.")
                : nil
        case .cafe:
            if case .result = cafe.phase {
                L10n.mac("Made on this Mac from what you just read. It is gone when you leave this page.")
            } else {
                nil
            }
        case .done: L10n.mac("Play it again any time: Help menu, “%@”.", L10n.mac("Show me around"))
        case .say, .typing, .key, .mind, .lesson, .whisper, .lips, .wait: nil
        }
    }

    // MARK: Parts

    private func next() { goOn(false, []) }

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

    private func skip(past skipped: Set<AroundScene> = []) -> some View {
        quiet(L10n.tr("Skip")) { goOn(false, skipped) }
    }
}

// MARK: - The field

/// Who stands in the reeds, and what they do there. Guests are drawn, so they
/// may talk without a microphone. The sun and the wind of a voice are not
/// theirs.
struct AroundStage: Equatable {
    var guests: [FfiGuest] = []
    var playing: [FfiGuest] = []
    var peeks: [FfiGuest: Double] = [:]

    init(_ scene: AroundScene, isOnlyMe: Bool = false, share: Double = 0) {
        switch scene {
        case .hello:
            guests = [.goose]
            peeks = [.goose: 0.6]
        case .onlyYou:
            guests = [.neighbours]
            playing = isOnlyMe ? [] : [.neighbours]
        case .cafe:
            guests = [.neighbours, .cafe]
        case .wait:
            // The goose comes up with the download.
            guests = [.goose]
            peeks = [.goose: 0.15 + 0.5 * min(1, max(0, share))]
        case .done:
            guests = [.radio, .cafe, .neighbours, .goose, .band]
            peeks = [.radio: 0.7, .cafe: 0.75, .neighbours: 0.7, .goose: 0.62, .band: 0.6]
        case .say, .typing, .key, .mind, .lesson, .whisper, .lips:
            break
        }
    }

    /// One height through the whole walk, so the field stays the same field. In
    /// the smallest window the words need the place more than the reeds do.
    static func height(in sheet: CGFloat, isNarrow: Bool) -> CGFloat {
        let wanted = isNarrow ? min(240, max(130, sheet * 0.30)) : min(300, max(160, sheet * 0.34))
        let room = sheet - 480 - max(0, 640 - sheet) * 0.75
        return max(80, min(wanted, room))
    }

    static func reeds(standing: Int) -> [FfiGameLine] {
        (0..<max(0, standing)).map { at in
            FfiGameLine(verdict: .through, height: 0.45 + Double(at * 5 % 7) / 14, guests: [], understood: nil)
        }
    }

    /// Two people at a table, as loud as they are drawn.
    static func chatter(at time: TimeInterval) -> Double {
        max(0, sin(time * 11) * 0.4 + 0.3)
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

    var loudness: Double { capture?.loudness ?? 0 }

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
        let language = L10n.shared.language
        return AroundFacts(
            hearsYou: microphoneGranted,
            typesForYou: accessibilityGranted,
            knowsTheWords: modelState.isReady,
            knowsYourVoice: knowsVoice,
            canLearnYourVoice: isDiarizationModelAvailable,
            hasCafe: diarizationModelState.isReady && language != .hebrew,
            heardTheCafe: cafeVisit != nil,
            canWhisper: GameRules.supports(language),
            readsLips: showsReadsMyLipsSetting,
            followsYou: ChangedMind.line(in: language.rawValue) != nil
        )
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
