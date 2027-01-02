import AppKit
import DictationCore
import SwiftUI

/// The person chooses Start to teach their voice, or closes the page.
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
    var duringDownload = false
    var thirdTry = false
    var showsProgress = false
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
        CalmStage(width: StageSize.lesson) {
            if showsProgress { TourProgress(step: thirdTry ? 3 : 1, total: 3) }
            // A step that can be passed over says so at the foot, and once it is over there is Done.
            if stage != .taught, !flow.isWhisperContinuation {
                StageClose(key: window.key(.cancelAction)) {
                    if step == .spoken { leave() } else { dismissExtra() }
                }
            }
        } middle: {
            words
        } foot: {
            StageFoot { wayOn } rest: { others }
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
            guard !duringDownload, step == .spoken, stage == .taught else { return }
            await state.visitCafe()
        }
        .onChange(of: visit) { _, visit in
            guard let visit else { return player.stop() }
            if thirdTry, !visit.sound.isEmpty, NSApp.isActive, !state.gameCaptureActive,
               !NSWorkspace.shared.isVoiceOverEnabled { player.toggle(visit.sound) }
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
            if duringDownload, now == .taught { leave(); return }
            guard now.announcement(for: step) != nil else { return }
            let said = lead
            SystemAccessibilityAnnouncer().announce([said, origin].compactMap(\.self).joined(separator: " "), urgent: true)
        }
    }

    /// What the reading was for, said once it is done.
    private var saysItIsOn: Bool { stage == .taught && state.isOn(.onlyMe) }

    private var showsLevel: Bool {
        showsMicrophone && step == .extra(.whispered) && microphones.level?.canBeSet == true
    }

    @ViewBuilder
    private var words: some View {
        if let visit {
            title(CafeVisit.lead, WindowType.lead)
            CafeWords(visit: visit)
            Button(player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")) { player.toggle(visit.sound) }
                .buttonStyle(.pill)
        } else if stage == .taught {
            title(lead, WindowType.sentenceNarrow)
        } else {
            title(lead, WindowType.lead)
            LineToRead(line: step.line(at: stage.line), words: stage.isListening ? readWords : nil)
                .padding(.vertical, 10)
            if stage == .needsModel {
                VoiceModelWords(state: state)
            } else {
                microphone
            }
        }
        if saysItIsOn { SwitchIsOn(one: .onlyMe).padding(.top, 10) }
        if !thirdTry, !duringDownload, step == .spoken, stage == .taught, state.knowsVoice { extras }
        if let note {
            Text(note)
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        }
    }

    private func title(_ text: String, _ role: WindowType.Role) -> some View {
        EvenLines(widest: role.size == WindowType.lead.size ? StageSize.lead : .infinity) {
            Text(text.withShortWordsHeld)
                .written(role, stage.advice != nil || stage == .taught ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(text)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// Which microphone listens, and while it does the sign of it at the same place.
    @ViewBuilder
    private var microphone: some View {
        ZStack {
            if case let .listening(enrolled, _, _) = stage {
                HStack(spacing: 14) {
                    ListeningSign(isHearing: true) { [state, isWhisper = step == .extra(.whispered)] in
                        VoiceStage.loudness(of: state.voiceLockTeachingState, isWhisper: isWhisper)
                    }
                    Heard(seconds: enrolled, step: step)
                }
            } else if stage != .stopped(.denied) {
                ListeningMicrophone(state: state)
            }
        }
        .frame(minHeight: AroundStage.sign)
        if showsMicrophone, let level = microphones.level {
            LowMicrophone(state: state, microphones: microphones)
            if showsLevel { MicrophoneLevelSlider(microphones: microphones, level: level) }
        }
    }

    /// What goes on by itself once the voice is known.
    @ViewBuilder
    private var extras: some View {
        if state.voicePack.summary.showsQuietRow {
            VoicePackQuietRow(controller: state.voicePack).padding(.top, 10)
        }
        // Whoever came here to have their lips read sees how far that is. Nobody else is
        // offered it now: it has its card on Home.
        if state.showsReadsMyLipsSetting, state.readsMyLips {
            SettingsBlock {
                Group {
                    ReadsMyLipsRow(state: state, window: window)
                    if state.showsLearnMyLipsSetting { LearnMyLipsRow(state: state) }
                }
                .padding(.horizontal, 16)
            }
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
            return L10n.mac("Choose “Only me” to leave out most of what others say.")
        }
        if stage == .taught, flow.hasLearnedWhisper { return VoiceTeachingStep.extra(.whispered).taughtLead }
        return stage.lead(for: step, isContinuation: flow.isWhisperContinuation)
    }

    private var note: String? {
        if visit != nil {
            return L10n.mac("A test made from what you just read. It’s deleted when you leave this page.")
        }
        if flow.isWhisperContinuation, stage != .taught {
            return L10n.tr("Your voice is saved. You can add your whisper later in Settings, too.")
        }
        guard stage == .ready else { return origin }
        if offersVoiceFirst {
            return L10n.mac("Ramble tells a whisper apart better if you first read aloud once more. It takes about 15 seconds.")
        }
        // The first spoken lesson turns filtering on. A replacement
        // reading or an extra whispered sample keeps the current mode.
        if step == .spoken, !state.knowsVoice {
            return L10n.mac(
                "When you’ve read the lines, “%@” turns on. In Settings you can turn it off or delete your voice. It stays on this Mac.",
                Setting.whoIsHeard.title
            )
        }
        return L10n.tr("What Ramble learns about your voice stays on this Mac. You can delete it in Settings.")
    }

    private var offersVoiceFirst: Bool {
        step.offersVoiceFirst(for: state.activeVoiceLockProfile, isContinuation: flow.isWhisperContinuation)
    }

    /// Nobody read anything aloud, so the page says where the voice is from.
    private var origin: String? {
        guard step == .spoken, stage == .taught, state.isVoiceFromDictations else { return nil }
        return L10n.mac("Learned from your latest dictations on this Mac.")
    }

    // MARK: The buttons

    @ViewBuilder
    private var wayOn: some View {
        switch stage {
        case .listening: StageButton(L10n.tr("Stop"), key: nil) { state.stopVoiceLockTeaching() }
        case .taught: taughtOn
        case .stopped(.denied): main(L10n.tr("Open System Settings")) { state.openMicrophoneSettings() }
        case .needsModel: VoiceModelButton(state: state, key: window.key(.defaultAction))
        case .ready, .stopped: main(L10n.tr("Start"), start)
        }
    }

    @ViewBuilder
    private var others: some View {
        switch stage {
        case .taught: taughtOthers
        case .ready, .needsModel, .listening, .stopped:
            if stage == .ready, offersVoiceFirst { quiet(L10n.mac("Read aloud first"), again) }
            if flow.isWhisperContinuation {
                quiet(L10n.tr("Later"), dismissExtra).keyboardShortcut(window.key(.cancelAction))
            }
        }
    }

    /// The voice is known, and others are still written.
    private var isOff: Bool { step == .spoken && !state.isVoiceLockActive && state.knowsVoice }
    private var offersReadAgain: Bool { step == .extra(.whispered) && state.canReadAgainAfterWhisperLesson }

    @ViewBuilder
    private var taughtOn: some View {
        if isOff {
            // They turned it off once, so Return goes on without it.
            StageButton(HearsChoice.onlyMe.title(), key: nil) { _ = state.writeOnlyMe(true) }
        } else if offersReadAgain {
            main(L10n.tr("Read it again")) { state.readAgainAfterWhisperLesson() }
        } else {
            main(L10n.tr("Done"), leave)
        }
    }

    /// Reading once more and taking away what was learned stand in Settings.
    @ViewBuilder
    private var taughtOthers: some View {
        if isOff {
            quiet(L10n.tr("Done"), leave).keyboardShortcut(window.key(.defaultAction))
        } else if offersReadAgain {
            quiet(L10n.tr("Done"), leave)
        }
        if step == .spoken, !thirdTry, !duringDownload {
            if state.knowsVoice, !state.hasWhisperedVoiceMark {
                quiet(L10n.mac("Add my whisper")) { beginExtra(.whispered) }
            }
            if visit == nil, origin != nil { quiet(L10n.mac("Read it aloud instead"), again) }
            if let door = gameDoor, let openGame {
                Button(action: openGame) { Text(verbatim: door) }.buttonStyle(.pill(.quiet))
            }
        }
    }

    private func main(_ title: String, _ act: @escaping () -> Void) -> some View {
        StageButton(title, key: window.key(.defaultAction), act: act)
    }

    private func quiet(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.pill(.quiet))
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
        if isOver { stage = .taught }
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
        let showAsKnown = step == .spoken && (isKnown || isOver)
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

    var body: some View {
        EvenLines {
            text
                .bauspiel(WindowType.sentenceNarrow)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(line)
        }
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
    }
}

/// The microphone, for the moment when it is the wrong one. It cannot be
/// changed while it listens.
struct ListeningMicrophone: View {
    var state: AppState
    @State private var microphones = Microphones()

    var body: some View {
        HStack(spacing: 6) {
            // "System default" alone doesn't say of what. The language menu has its globe there.
            ToolIcon(symbol: "mic", size: 16).foregroundStyle(Bauspiel.Palette.secondary)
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
        }
        .watches(microphones, of: state)
    }
}

// MARK: - The small model

/// What tells voices apart is a download of its own. Until it is here nobody
/// can be taught, so its button stands where Start will be.
private struct VoiceModelWords: View {
    var state: AppState

    var body: some View {
        if let model = state.voiceModelStatus {
            VStack(spacing: 8) {
                Text(model.title).written(WindowType.textStrong)
                if let progress = model.progress { BlockProgress(fraction: progress) }
                if let line = model.progressLabel ?? model.detail {
                    Text(line).written(WindowType.small, Bauspiel.Palette.secondary).monospacedDigit()
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
        }
    }
}

private struct VoiceModelButton: View {
    var state: AppState
    let key: KeyboardShortcut?

    var body: some View {
        if let model = state.voiceModelStatus, let title = model.actionTitle, let role = model.actionRole {
            switch role {
            case .install: StageButton(title, key: key) { state.installDiarizationModel() }
            case .cancel: StageButton(title, key: nil) { state.cancelDiarizationModelInstall() }
            }
        } else {
            StageButton(L10n.tr("Start"), key: nil) {}.disabled(true)
        }
    }
}

extension AppState {
    /// `nil` where this Mac cannot have the model.
    var voiceModelStatus: ModelStatus.Supplement? {
        guard isDiarizationModelAvailable else { return nil }
        return ModelStatus.speakerSupplement(for: diarizationModelState, megabytes: max(1, diarizationModelMegabytes))
    }
}

// MARK: - What goes with a voice that is known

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
