import DictationCore
import SwiftUI

/// Teaches Ramble one voice: from the dictations this Mac keeps, where they
/// agree on one, and otherwise with a line to read, and at the foot the voice as
/// wind.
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
    /// Words of the line that have been read.
    @State private var readWords = 0
    /// Counts with every sound that comes in, which is many times a second. It
    /// is not a value of the page, so the page is not made again for it.
    @State private var pace = PaceKeeper()
    /// The voice that is known is replaced, once the new one is whole.
    @State private var isFresh = false
    @State private var isKnown = false
    @State private var player = CafePlayer()
    @Environment(\.windowShape) private var shape

    /// What stands there once the voice is known, when there is something to
    /// show for it.
    private var visit: CafeVisit? { stage == .taught ? state.cafeVisit : nil }

    var body: some View {
        GeometryReader { place in
            PageWithFoot(foot: foot(in: place.size.height)) {
                PageScroll(spacing: 0) { page }
            } bottom: {
                VoiceField(state: state, isListening: stage.isListening)
            }
        }
        .background { VoiceWatch(state: state, hear: hear) }
        .onAppear(perform: arrive)
        // Whatever takes the person away, the microphone closes.
        .onDisappear {
            player.stop()
            state.resetVoiceLockTeachingUI()
        }
        // Without an answer the page stays as it is.
        .task(id: stage == .taught && state.canVisitCafe) {
            if stage == .taught { await state.visitCafe() }
        }
        .onChange(of: visit) { _, visit in
            guard let visit else { return player.stop() }
            SystemAccessibilityAnnouncer().announce("\(CafeVisit.lead) \(visit.withVoice)", urgent: false)
        }
        .onChange(of: state.dictationState) { _, now in if now != .idle { player.stop() } }
        .onChange(of: state.microphoneGranted) { _, isGranted in
            // Allowed in System Settings: Start is there again.
            if isGranted, stage == .stopped(.denied) { state.resetVoiceLockTeachingUI() }
        }
        .onChange(of: stage) { _, now in
            guard let said = now.announcement else { return }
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
        Text(visit == nil ? stage.lead : CafeVisit.lead)
            .written(WindowType.lead, stage.advice == nil ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if let visit {
            InTheCafe(visit: visit).padding(.top, 20)
        } else {
            LineToRead(line: lineToRead(stage.line), words: stage.isListening ? readWords : nil)
                .padding(.top, 20)
        }
        if stage == .needsModel {
            VoiceModelBlock(state: state, leave: leave).padding(.top, 24)
        } else {
            buttons.padding(.top, 24)
        }
        if let note {
            Text(note)
                .written(WindowType.small, Bauspiel.Palette.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
    }

    private var note: String? {
        if visit != nil {
            return L10n.mac("Made on this Mac from what you just read. It is gone when you leave this page.")
        }
        guard stage == .ready else { return origin }
        return L10n.tr("Your voice profile is about 1 KB. It stays on this Mac, and you can delete it in Settings.")
    }

    /// Nobody read anything aloud, so the page says where the voice is from.
    private var origin: String? {
        guard stage == .taught, state.isVoiceFromDictations else { return nil }
        return L10n.mac("Learned from your latest dictations on this Mac.")
    }

    private var buttons: some View {
        FlowRow(spacing: 8, lineSpacing: 8) {
            switch stage {
            case let .listening(enrolled, _, _):
                Button(L10n.tr("Stop")) { state.stopVoiceLockTeaching() }.buttonStyle(.pill(.ink))
                notNow
                Heard(seconds: enrolled)
            case .taught:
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
                Button(L10n.tr("Done"), action: finish)
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(window.key(.defaultAction))
            case .stopped(.denied):
                Button(L10n.tr("Open System Settings")) { state.openMicrophoneSettings() }.buttonStyle(.pill(.ink))
                notNow
            case .ready, .stopped, .needsModel:
                Button(L10n.tr("Start"), action: start)
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(window.key(.defaultAction))
                notNow
                MicrophoneWord(state: state)
            }
        }
    }

    private var notNow: some View {
        Button(L10n.tr("Not now"), action: leave)
            .buttonStyle(.pill(.quiet))
            .keyboardShortcut(window.key(.cancelAction))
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

    private func arrive() {
        let isReady = state.diarizationModelState.isReady
        isFresh = state.knowsVoice && isReady
        // Known already, and only the model has to come: there is nothing to
        // read then.
        isKnown = isOver || (state.knowsVoice && !isReady)
        state.learnVoiceFromDictations()
    }

    private func hear(_ teaching: AppState.VoiceLockTeachingState, isModelReady: Bool) {
        let now = VoiceStage(teaching, isModelReady: isModelReady, isKnown: isKnown)
        if case let .listening(_, _, level, line, _) = teaching {
            pace.value.hear(
                level: level, line: line, advice: now.advice, at: ProcessInfo.processInfo.systemUptime
            )
        } else {
            pace.value = ReadingPace()
        }
        if now != stage {
            // The model has come for a voice that is known.
            if now == .taught, isKnown { _ = state.writeOnlyMe(true) }
            // It has come, and the dictations are already here.
            if now == .ready, stage == .needsModel { state.learnVoiceFromDictations() }
            stage = now
        }
        let read = pace.value.words(of: ReadLine.count(lineToRead(now.line)))
        if read != readWords { readWords = read }
    }

    private func start() { state.startVoiceLockTeaching(fresh: isFresh) }

    private func again() {
        isKnown = false
        isFresh = true
        start()
    }

    private func finish() {
        // Taught, so from now on only this voice is written.
        _ = state.writeOnlyMe(true)
        leave()
    }

    private func lineToRead(_ index: Int) -> String {
        let lines = ReadLine.readAloudLines
        let named = lines[index % lines.count]
        return L10n.tr(named)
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

/// What Ramble writes in the café, and under it what it would have written
/// without the voice.
private struct InTheCafe: View {
    let visit: CafeVisit
    @Environment(\.windowShape) private var shape

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: visit.withVoice)
                .written(shape.isNarrow ? WindowType.lead : WindowType.words)
            if let other = visit.other {
                Text(other.title)
                    .written(WindowType.small, Bauspiel.Palette.caption)
                    .padding(.top, 20)
                if !other.text.isEmpty {
                    Text(verbatim: other.text)
                        .written(WindowType.text, Bauspiel.Palette.secondary)
                        .padding(.top, 4)
                }
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 760, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// How much of the voice has been taken in.
private struct Heard: View {
    let seconds: Double

    var body: some View {
        Text(L10n.tr("%@ of 12 s", String(min(12, Int(seconds)))))
            .written(WindowType.small, Bauspiel.Palette.secondary)
            .monospacedDigit()
            .padding(.leading, 8)
    }
}

/// The microphone, for the moment when it is the wrong one. It cannot be
/// changed while it listens.
private struct MicrophoneWord: View {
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
        .onAppear { microphones.start(for: state) }
        .onDisappear { microphones.stop() }
        .onChange(of: state.inputDeviceUID) { microphones.ask() }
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
