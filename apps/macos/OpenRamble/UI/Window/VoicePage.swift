import DictationCore
import SwiftUI

/// The person chooses Start to teach their voice or Not now to leave.
/// Visiting the page never uses saved dictations to decide who is speaking.
/// The microphone is open only between Start and Stop, and closes when the page
/// is left in any way.
struct VoicePage: View {
    var state: AppState
    let window: WindowModel
    /// Back to where it was opened.
    let leave: () -> Void
    /// It was read already, and only the café is still to come.
    var isOver = false
    /// Opens the game from the taught stage; `nil` inside first-run setup.
    var openGame: (() -> Void)? = nil

    @State private var stage = VoiceStage.ready
    @State private var flow = VoiceLessonFlow()
    /// Words of the line that have been read.
    @State private var readWords = 0
    /// Counts with every sound that comes in, which is many times a second. It
    /// is not a value of the page, so the page is not made again for it.
    @State private var pace = PaceKeeper()
    /// The voice that is known is replaced, once the new one is whole.
    @State private var isFresh = false
    @State private var isKnown = false
    @State private var player = CafePlayer()
    @State private var microphones = Microphones()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private var step: VoiceTeachingStep {
        switch flow.step {
        case .spoken: .spoken
        case .whisper: .extra(.whispered)
        case .otherLanguage: .extra(.otherLanguage)
        }
    }

    /// What stands there once the voice is known, when there is something to
    /// show for it.
    private var visit: CafeVisit? { step == .spoken && stage == .taught ? state.cafeVisit : nil }

    var body: some View {
        GeometryReader { place in
            PageWithFoot(foot: foot(in: place.size.height)) {
                PageScroll(spacing: 0) { page }
            } bottom: {
                VoiceField(state: state, isListening: stage.isListening)
            }
        }
        .background { VoiceWatch(state: state, hear: hear) }
        .watches(microphones, of: state)
        .onAppear(perform: arrive)
        // Whatever takes the person away, the microphone closes.
        .onDisappear {
            player.stop()
            state.pendingVoiceLockExtraMark = nil
            state.pendingWhisperReadAgainSession = nil
            state.resetVoiceLockTeachingUI()
        }
        // Without an answer the page stays as it is.
        .task(id: step == .spoken && stage == .taught && state.canVisitCafe) {
            if step == .spoken, stage == .taught { await state.visitCafe() }
        }
        .onChange(of: visit) { _, visit in
            guard let visit else { return player.stop() }
            SystemAccessibilityAnnouncer().announce("\(CafeVisit.lead) \(visit.withVoice)", urgent: false)
        }
        .onChange(of: state.dictationState) { _, now in if now != .idle { player.stop() } }
        .onChange(of: state.pendingVoiceLockExtraMark) { _, requested in
            guard let requested, state.knowsVoice else { return }
            openExtraMark(requested)
        }
        .onChange(of: state.microphoneGranted) { _, isGranted in
            // Allowed in System Settings: Start is there again.
            if isGranted, stage == .stopped(.denied) { state.resetVoiceLockTeachingUI() }
        }
        .onChange(of: flow.step) { _, _ in
            pace.value = ReadingPace(voiceThreshold: step.voiceThreshold)
            hear(state.voiceLockTeachingState, isModelReady: state.diarizationModelState.isReady)
        }
        .onChange(of: stage) { _, now in
            guard now.announcement(for: step) != nil else { return }
            let said = lead
            SystemAccessibilityAnnouncer().announce([said, origin].compactMap(\.self).joined(separator: " "), urgent: true)
        }
    }

    /// The field gives way in a low window, so the line and its buttons always
    /// have room.
    private func foot(in sheet: CGFloat) -> CGFloat {
        visit == nil ? min(380, max(140, sheet - 364)) : min(380, max(72, sheet - 530))
    }

    @ViewBuilder
    private var page: some View {
        Text(visit == nil ? lead : CafeVisit.lead)
            .written(WindowType.lead, stage.advice == nil ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if let visit {
            CafeWords(visit: visit).padding(.top, 20)
        } else {
            LineToRead(line: step.line(at: stage.line), words: stage.isListening ? readWords : nil)
                .padding(.top, 20)
        }
        if stage == .needsModel {
            VoiceModelBlock(state: state, leave: leave).padding(.top, 24)
        } else {
            buttons.padding(.top, 24)
        }
        if showsMicrophone, let level = microphones.level {
            VStack(alignment: .leading, spacing: 10) {
                if microphones.isLow { LowMicrophone(microphones: microphones, level: level) }
                if step == .extra(.whispered), level.canBeSet {
                    MicrophoneLevelSlider(microphones: microphones, level: level)
                }
            }
            .padding(.top, 20)
        }
        if step == .spoken, stage == .taught, state.knowsVoice {
            if state.voicePack.summary.showsQuietRow {
                VoicePackQuietRow(controller: state.voicePack)
                    .padding(.top, 18)
            }
            if state.showsReadsMyLipsSetting || state.showsForgetLearnedLipsSetting {
                VoiceCameraChoiceRow(state: state)
                    .padding(.top, 14)
            }
        }
        if let note {
            Text(note)
                .written(WindowType.small, Bauspiel.Palette.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
    }

    /// Ramble remembers how far it was turned up while the voice was read, so it had
    /// better not be moved then.
    private var showsMicrophone: Bool {
        switch stage {
        case .taught, .needsModel, .stopped(.denied): false
        case .listening: step != .spoken
        case .ready, .stopped: true
        }
    }

    private var lead: String {
        if stage == .taught, step == .spoken, !state.isVoiceLockActive {
            return L10n.mac("Choose “Only me” to help keep nearby voices out of your text.")
        }
        if stage == .taught, flow.hasLearnedWhisper { return VoiceTeachingStep.extra(.whispered).taughtLead }
        return stage.lead(for: step, isContinuation: flow.isWhisperContinuation)
    }

    private var note: String? {
        if visit != nil {
            return L10n.mac("Made on this Mac from what you just read. It is gone when you leave this page.")
        }
        if flow.isWhisperContinuation, stage != .taught {
            return L10n.tr("Your voice is saved. You can add your whisper later in Settings.")
        }
        guard stage == .ready else { return origin }
        if offersVoiceFirst {
            return L10n.mac("Ramble tells a whisper apart better if you first read aloud once more. It takes about 15 seconds.")
        }
        // The first spoken lesson turns filtering on. A replacement
        // reading or an extra whispered sample keeps the current mode.
        if step == .spoken, !state.knowsVoice {
            return L10n.mac(
                "Your voice profile stays on this Mac. Finishing the spoken step turns on “%@”. In Settings you can choose “%@” or delete your profile.",
                HearsChoice.onlyMe.title(), HearsChoice.everyone.title()
            )
        }
        return L10n.tr("Your voice profile is about 1 KB. It stays on this Mac, and you can delete it in Settings.")
    }

    private var offersVoiceFirst: Bool {
        step.offersVoiceFirst(for: state.activeVoiceLockProfile, isContinuation: flow.isWhisperContinuation)
    }

    /// Nobody read anything aloud, so the page says where the voice is from.
    private var origin: String? {
        guard step == .spoken, stage == .taught, state.isVoiceFromDictations else { return nil }
        return L10n.mac("Learned from your latest dictations on this Mac.")
    }

    private var buttons: some View {
        FlowRow(spacing: 8, lineSpacing: 8) {
            switch stage {
            case let .listening(enrolled, _, _):
                Button(L10n.tr("Stop")) { state.stopVoiceLockTeaching() }.buttonStyle(.pill(.ink))
                cancelOrSkip
                Heard(seconds: enrolled, step: step)
            case .taught:
                taughtButtons
            case .stopped(.denied):
                Button(L10n.tr("Open System Settings")) { state.openMicrophoneSettings() }.buttonStyle(.pill(.ink))
                cancelOrSkip
            case .ready, .stopped, .needsModel:
                Button(L10n.tr("Start"), action: start)
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(window.key(.defaultAction))
                if stage == .ready, offersVoiceFirst {
                    Button(L10n.mac("Read aloud first"), action: again).buttonStyle(.pill)
                }
                cancelOrSkip
                if case let .extra(mode) = step, state.hasVoiceLockMark(mode) {
                    removeExtraButton(for: mode)
                }
                ListeningMicrophone(state: state)
            }
        }
    }

    @ViewBuilder
    private var taughtButtons: some View {
        if !state.isVoiceLockActive, state.knowsVoice {
            Button(HearsChoice.onlyMe.title()) { _ = state.writeOnlyMe(true) }
                .buttonStyle(.pill)
        }
        switch step {
        case .spoken:
            Button(
                origin == nil ? L10n.mac("Read it again") : L10n.mac("Read it aloud instead"), action: again
            )
            .buttonStyle(.pill(visit == nil ? .soft : .quiet))
            if let visit {
                Button(player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")) { player.toggle(visit.sound) }
                    .buttonStyle(.pill)
            }
            if let door = gameDoor, let openGame {
                Button(action: openGame) { Text(verbatim: door) }.buttonStyle(.pill)
            }
            if state.knowsVoice {
                extraStepButton(for: .whispered)
            }
            Button(L10n.tr("Done"), action: leave)
                .buttonStyle(.pill(.ink))
                .keyboardShortcut(window.key(.defaultAction))
        case let .extra(mode):
            let offersReadAgain = mode == .whispered && state.canReadAgainAfterWhisperLesson
            if offersReadAgain {
                Button(L10n.tr("Read it again")) {
                    state.readAgainAfterWhisperLesson()
                }
                .buttonStyle(.pill(.ink))
                .keyboardShortcut(window.key(.defaultAction))
            }
            Button(extraAgainTitle(for: mode), action: start)
                .buttonStyle(.pill(.soft))
            removeExtraButton(for: mode)
            Button(L10n.tr("Done"), action: leave)
                .buttonStyle(.pill(offersReadAgain ? .soft : .ink))
                .keyboardShortcut(offersReadAgain ? nil : window.key(.defaultAction))
        }
    }

    private func extraStepButton(for mode: VoiceLockExtraMark) -> some View {
        Button(extraEntryTitle(for: mode)) { beginExtra(mode) }
            .buttonStyle(.pill)
    }

    private func removeExtraButton(for mode: VoiceLockExtraMark) -> some View {
        Button(extraRemoveTitle(for: mode)) { removeExtra(mode) }
            .buttonStyle(.pill(.quiet))
    }

    private func extraEntryTitle(for mode: VoiceLockExtraMark) -> String {
        switch mode {
        case .whispered:
            state.hasWhisperedVoiceMark ? L10n.mac("Whisper again") : L10n.mac("Now whisper it")
        case .otherLanguage:
            state.hasOtherLanguageVoiceMark
                ? L10n.mac("Read your other language again")
                : L10n.mac("Read it in your other language")
        }
    }

    private func extraAgainTitle(for mode: VoiceLockExtraMark) -> String {
        switch mode {
        case .whispered: L10n.mac("Whisper again")
        case .otherLanguage: L10n.mac("Read your other language again")
        }
    }

    private func extraRemoveTitle(for mode: VoiceLockExtraMark) -> String {
        switch mode {
        case .whispered: L10n.mac("Remove whisper")
        case .otherLanguage: L10n.mac("Remove other language")
        }
    }

    @ViewBuilder
    private var cancelOrSkip: some View {
        switch step {
        case .spoken:
            Button(L10n.tr("Not now"), action: leave)
                .buttonStyle(.pill(.quiet))
                .keyboardShortcut(window.key(.cancelAction))
        case .extra(.whispered):
            Button(L10n.tr("Later"), action: dismissExtra)
                .buttonStyle(.pill(.quiet))
                .keyboardShortcut(window.key(.cancelAction))
        case .extra(.otherLanguage):
            Button(L10n.mac("Skip"), action: dismissExtra)
                .buttonStyle(.pill(.quiet))
                .keyboardShortcut(window.key(.cancelAction))
        }
    }

    private var gameDoor: String? {
        guard openGame != nil else { return nil }
        let language = L10n.shared.language
        guard GameRules.mayPlay(
            knowsVoice: state.knowsVoice,
            voiceModelReady: state.diarizationModelState.isReady,
            speechModelReady: state.modelState.isReady,
            language: language
        ), state.game != nil else { return nil }
        return GameRules.doorLabel(language: language)
    }

    // MARK: What happens

    private func openExtraMark(_ requested: VoiceLockExtraMark) {
        state.pendingVoiceLockExtraMark = nil
        player.stop()
        isKnown = false
        isFresh = false
        flow = VoiceLessonFlow(requestedExtra: requested, knowsVoice: true)
        pace.value = ReadingPace(voiceThreshold: step.voiceThreshold)
        state.resetVoiceLockTeachingUI()
    }

    private func arrive() {
        if let requested = state.pendingVoiceLockExtraMark, state.knowsVoice {
            openExtraMark(requested)
            return
        }
        state.pendingVoiceLockExtraMark = nil
        flow = VoiceLessonFlow()
        let isReady = state.diarizationModelState.isReady
        isFresh = state.knowsVoice && isReady
        // Known already, and only the model has to come: there is nothing to
        // read then.
        isKnown = isOver || (state.knowsVoice && !isReady)
    }

    private func hear(_ teaching: AppState.VoiceLockTeachingState, isModelReady: Bool) {
        if step == .spoken, case .listening = teaching {
            flow.markSpokenListening()
        }
        if step == .spoken, teaching == .completed {
            let outcome = flow.spokenCompleted(
                knowsVoice: state.knowsVoice,
                hasWhisperedMark: state.hasWhisperedVoiceMark,
                isVoiceFromDictations: state.isVoiceFromDictations,
                isOver: isOver
            )
            isKnown = true
            if outcome == .advanceToWhisper {
                player.stop()
                pace.value = ReadingPace(voiceThreshold: step.voiceThreshold)
                readWords = 0
                state.resetVoiceLockTeachingUI()
                withAnimation(still ? nil : Bauspiel.Motion.move) {
                    stage = VoiceStage(.idle, isModelReady: isModelReady, isKnown: false)
                }
                SystemAccessibilityAnnouncer().announce(VoiceStage.whisperContinuationAnnouncement, urgent: true)
                Task { await state.voicePack.refresh() }
                return
            }
        }
        if teaching == .completed, flow.whisperCompleted() {
            // On to the last page of the voice lesson: `flow.step` changes, and with it the stage.
            isKnown = true
            state.resetVoiceLockTeachingUI()
            return
        }
        let showAsKnown = step == .spoken && isKnown
        let now = VoiceStage(teaching, isModelReady: isModelReady, isKnown: showAsKnown)
        if case let .listening(_, _, level, line, _) = teaching {
            pace.value.hear(
                level: level, line: line, advice: now.advice, at: ProcessInfo.processInfo.systemUptime
            )
        } else {
            pace.value = ReadingPace(voiceThreshold: step.voiceThreshold)
        }
        if now != stage {
            // A model becoming ready can reveal Start or Only me. The
            // person still decides whether to teach or switch listening mode.
            if now == .taught { Task { await state.voicePack.refresh() } }
            stage = now
        }
        let read = pace.value.words(of: ReadLine.count(step.line(at: now.line)))
        if read != readWords { readWords = read }
    }

    private func start() {
        switch step {
        case .spoken:
            flow.markSpokenListening()
            state.startVoiceLockTeaching(fresh: isFresh)
        case let .extra(mode):
            state.startVoiceLockExtraMarkTeaching(mode)
        }
    }

    private func again() {
        isKnown = false
        isFresh = true
        flow.restartSpoken()
        start()
    }

    private func beginExtra(_ mode: VoiceLockExtraMark) {
        player.stop()
        isKnown = true
        readWords = 0
        flow.openExtra(mode)
        state.resetVoiceLockTeachingUI()
    }

    private func dismissExtra() {
        state.stopVoiceLockTeaching()
        switch flow.dismissExtraStep() {
        case .leaveKeepingVoice:
            leave()
        case .returnToSpoken:
            isKnown = true
            state.resetVoiceLockTeachingUI()
        }
    }

    private func removeExtra(_ mode: VoiceLockExtraMark) {
        _ = state.removeVoiceLockMark(mode)
        state.resetVoiceLockTeachingUI()
    }
}

/// Holds the pace between two sounds.
@MainActor
private final class PaceKeeper {
    var value = ReadingPace()
}

/// The one view that is made again for every sound. It draws nothing.
private struct VoiceWatch: View {
    var state: AppState
    let hear: (AppState.VoiceLockTeachingState, Bool) -> Void

    var body: some View {
        let teaching = state.voiceLockTeachingState
        let isModelReady = state.diarizationModelState.isReady
        Color.clear
            .onChange(of: teaching, initial: true) { _, now in hear(now, isModelReady) }
            .onChange(of: isModelReady) { _, now in hear(teaching, now) }
            .accessibilityHidden(true)
    }
}

// MARK: - The line

private struct LineToRead: View {
    let line: String
    /// The words that have been read. `nil` while nobody listens: then the line
    /// stands there as a whole.
    let words: Int?
    @Environment(\.windowShape) private var shape

    var body: some View {
        text
            .bauspiel(shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(line)
    }

    private var text: Text {
        let parts = ReadLine(line, words: words ?? Int.max)
        let read: Text = Text(verbatim: parts.read).foregroundStyle(Bauspiel.Palette.ink)
        let rest: Text = Text(verbatim: parts.rest).foregroundStyle(Bauspiel.Palette.caption)
        return read + rest
    }
}

/// How much of the voice has been taken in.
private struct Heard: View {
    let seconds: Double
    let step: VoiceTeachingStep

    var body: some View {
        Text(step.progress(for: seconds))
            .written(WindowType.small, Bauspiel.Palette.secondary)
            .monospacedDigit()
            .padding(.leading, 8)
    }
}

/// The microphone, for the moment when it is the wrong one. It cannot be
/// changed while it listens.
struct ListeningMicrophone: View {
    var state: AppState
    @State private var microphones = Microphones()

    var body: some View {
        ChangeWord(
            value: microphones.name ?? L10n.tr("Microphone"), name: L10n.tr("Microphone"), role: WindowType.small
        ) {
            Picker(L10n.tr("Microphone"), selection: state.binding(\.inputDeviceUID)) {
                Text(L10n.tr("System default")).tag(String?.none)
                ForEach(microphones.all) { Text(verbatim: $0.name).tag(String?.some($0.uid)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .padding(.leading, 8)
        .watches(microphones, of: state)
    }
}

// MARK: - The small model

/// What tells voices apart is a download of its own. Until it is here nobody
/// can be taught, so it stands where Start will be.
private struct VoiceModelBlock: View {
    var state: AppState
    let leave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.isDiarizationModelAvailable, let model {
                Text(model.title).written(WindowType.textStrong)
                if let progress = model.progress { BlockProgress(fraction: progress) }
                if let line = model.progressLabel ?? model.detail {
                    Text(line).written(WindowType.small, Bauspiel.Palette.secondary).monospacedDigit()
                }
            }
            FlowRow(spacing: 8, lineSpacing: 8) {
                action
                Button(L10n.tr("Not now"), action: leave).buttonStyle(.pill(.quiet))
            }
            .padding(.top, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    private var model: ModelStatus.Supplement? {
        ModelStatus.speakerSupplement(
            for: state.diarizationModelState, megabytes: max(1, state.diarizationModelMegabytes)
        )
    }

    @ViewBuilder
    private var action: some View {
        if state.isDiarizationModelAvailable, let title = model?.actionTitle, let role = model?.actionRole {
            switch role {
            case .install: Button(title) { state.installDiarizationModel() }.buttonStyle(.pill(.ink))
            case .cancel: Button(title) { state.cancelDiarizationModelInstall() }.buttonStyle(.pill)
            }
        } else {
            Button(L10n.tr("Start")) {}.buttonStyle(.pill(.ink)).disabled(true)
        }
    }
}

// MARK: - The camera choice and quiet missing-files row

/// One camera choice of its own, because macOS asks for the camera, plus the
/// separate "Learn my lips" row directly under it where there is one.
struct VoiceCameraChoiceRow: View {
    var state: AppState
    /// To the lesson of the voice, from a page that isn't the lesson itself.
    var teach: (() -> Void)?
    @State private var asksToForget = false

    var body: some View {
        let summary = state.learnsYourLipsSummary
        let refusal = state.lipsCameraRefusal
        let problem = state.problem(of: .forgetLips)
        // Where the learned sums have their button in a row of their own, this one is only the mouth's.
        let forgetsSums = summary.hasAnyStoredSums && !state.showsLearnMyLipsSetting
        VStack(alignment: .leading, spacing: 12) {
            if state.showsReadsMyLipsSetting {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ReadsMyLipsCopy.title)
                            .written(WindowType.textStrong)
                        Text((!state.showsLearnMyLipsSetting ? problem : nil) ?? refusal?.title ?? state.missingLips ?? ReadsMyLipsCopy.hint)
                            .written(WindowType.small, Bauspiel.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if let settings = refusal?.settingsTitle {
                        Button(settings) { state.openCameraSettings() }
                            .buttonStyle(.pill)
                    }
                    if let teach { VoiceForTheLips(state: state, teach: teach) }
                    if forgetsSums || state.knowsYourMouth {
                        // A mouth is known again after the next clear whisper, so nobody is asked twice.
                        Button(L10n.tr("Forget")) { if forgetsSums { asksToForget = true } else { state.forgetYourMouth() } }
                            .buttonStyle(.pill)
                    }
                    Toggle(ReadsMyLipsCopy.title, isOn: state.binding(\.readsMyLips))
                        .toggleStyle(BlockSwitchStyle())
                        .labelsHidden()
                }
            }

            if state.showsLearnMyLipsSetting || state.showsForgetLearnedLipsSetting {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LearnMyLipsCopy.title)
                            .written(WindowType.textStrong)
                        Text(problem ?? LearnMyLipsCopy.settingsHint(for: summary))
                            .written(WindowType.small, Bauspiel.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if summary.hasAnyStoredSums {
                        Button(L10n.tr("Forget")) { asksToForget = true }
                            .buttonStyle(.pill)
                    }
                    if state.showsLearnMyLipsSetting {
                        Toggle(LearnMyLipsCopy.title, isOn: state.binding(\.learnsYourLipsEnabled))
                            .toggleStyle(BlockSwitchStyle())
                            .labelsHidden()
                    }
                }
                .padding(.leading, state.showsReadsMyLipsSetting ? 16 : 0)
            }
        }
        .saysAloud(problem)
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityElement(children: .contain)
        .confirmationDialog(
            L10n.mac("Forget what Ramble learned about your lips?"),
            isPresented: $asksToForget,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Forget"), role: .destructive) { state.forgetLearnedLips() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("The saved lip sums are removed from this Mac."))
        }
    }
}

/// The lips are switched on and have no voice to go by: one press puts that right.
struct VoiceForTheLips: View {
    var state: AppState
    let teach: () -> Void

    var body: some View {
        if state.lipsNeedVoiceLock, state.lipsCameraRefusal == nil {
            Button(state.knowsVoice ? HearsChoice.onlyMe.title() : HearsChoice.teachTitle()) {
                if state.writeOnlyMe(true) { teach() }
            }
            .buttonStyle(.pill)
            .disabled(state.dictationState != .idle || !state.isDiarizationModelAvailable)
        }
    }
}

/// One quiet row shown whenever optional helper files are missing, downloading,
/// verifying, or failed. Dictation always keeps working without them.
struct VoicePackQuietRow: View {
    var controller: VoicePackController

    var body: some View {
        let plan = VoicePackRowPlan(controller.summary)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let hint = plan.hint {
                    Text(hint)
                        .written(WindowType.small, plan.isFailure ? Bauspiel.Palette.danger : Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress = plan.progress {
                    HStack(spacing: 10) {
                        BlockProgress(fraction: progress)
                        if let label = plan.progressLabel {
                            Text(label)
                                .written(WindowType.small, Bauspiel.Palette.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if let action = plan.action {
                Button(action.title) { controller.perform(action) }
                    .buttonStyle(.pill)
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

extension VoicePackController {
    /// What the button of a row does.
    func perform(_ action: VoicePackRowPlan.Action) {
        switch action {
        case .download, .retry: installMissing()
        case .cancel: cancelInstall()
        }
    }
}

// MARK: - The voice

/// Before the first Start there is only a light breeze. Then the sun comes up,
/// and goes down again when the microphone closes.
private struct VoiceField: View {
    var state: AppState
    let isListening: Bool
    @State private var hasListened = false
    @State private var voice = ReedMotion(size: .stage)
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let isVoice = isListening || hasListened
        ZStack {
            if isVoice {
                ReedsView(motion: voice, phase: isListening ? .listening : .paused) { [state] in
                    VoiceStage.loudness(of: state.voiceLockTeachingState)
                }
                .transition(.opacity)
            } else {
                QuietReeds().transition(.opacity)
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: isVoice)
        .onChange(of: isListening) { _, isListening in if isListening { hasListened = true } }
    }
}
