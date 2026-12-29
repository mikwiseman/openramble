import DictationCore
import SwiftUI

/// The recording that runs now: that it listens, to which sounds, and the words
/// as they come. The Record button beside it has the time, Pause and Stop.
struct LivePage: View {
    var state: AppState
    let window: WindowModel
    @State private var troubles: [LiveTrouble] = []
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveHeader(state: state, troubles: troubles)
            LiveWordsColumn(state: state)
            LiveDelayLine(state: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Clear of the Record button.
        .padding(.bottom, max(24, shape.lift))
        .animation(still ? nil : Bauspiel.Motion.move, value: troubles.isEmpty)
        .background { TroubleWatch(state: state, troubles: $troubles) }
    }
}

/// How the sounds arrive is looked at every second. Only this empty view is
/// made again for it, and the page only when a warning comes or goes.
private struct TroubleWatch: View {
    var state: AppState
    @Binding var troubles: [LiveTrouble]

    var body: some View {
        let now = LiveTrouble.all(microphone: state.liveMicrophoneHealth, mac: state.liveCaptureHealth)
        Color.clear
            .onChange(of: now, initial: true) { _, now in troubles = now }
            .accessibilityHidden(true)
    }
}

// MARK: - Which sounds

private struct LiveHeader: View {
    var state: AppState
    let troubles: [LiveTrouble]
    @Environment(\.windowShape) private var shape

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                if state.meetingState == .recording, LiveField.hasMicrophone(state.liveRecording) {
                    // Everybody who talks moves it: you and the others.
                    ListeningSign(isHearing: true) { [state] in
                        ReedField.loudness(peak: max(state.liveLevels.microphone, state.liveLevels.system))
                    }
                }
                LiveSoundLine(state: state)
            }
            // The words stay where they are in a pause.
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            ForEach(troubles) { TroubleBlock(state: state, trouble: $0) }
        }
        .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
        .padding(.horizontal, shape.side)
        .padding(.top, shape.top)
        // The words that go away at the top stay clear of this line.
        .padding(.bottom, 10)
    }
}

/// "AirPods Pro and this Mac's sound".
private struct LiveSoundLine: View {
    var state: AppState
    @State private var microphones = Microphones()

    var body: some View {
        let sound = LiveSound(
            meeting: state.meetingState, microphone: state.liveMicrophoneHealth, mac: state.liveCaptureHealth
        )
        Text(sound.title(microphone: microphones.name ?? L10n.tr("Microphone")))
            .written(WindowType.small, Bauspiel.Palette.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
            .onAppear { microphones.start(for: state) }
            .onDisappear { microphones.stop() }
            .onChange(of: state.inputDeviceUID) { microphones.ask() }
            .onChange(of: sound) { microphones.ask() }
    }
}

/// A sound that is being lost, why, and what helps.
private struct TroubleBlock: View {
    var state: AppState
    let trouble: LiveTrouble

    var body: some View {
        NeedBlock(title: trouble.title, detail: trouble.detail) {
            if trouble.isPermission {
                Button(L10n.tr("Open System Settings")) { state.openSystemAudioSettings() }.buttonStyle(.pill)
                Text(L10n.tr("Finish the current recording first. Relaunching now would end it."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
            }
        }
    }
}

// MARK: - The words

private struct LiveWordsColumn: View {
    var state: AppState
    @State private var words = RunningWords()
    @State private var follow = TranscriptFollowState()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private static let end = "end of the words"
    /// Between two who speak.
    private static let gap: CGFloat = 14

    var body: some View {
        if state.coverHistoryText {
            // The words are still written and kept. Only the sight of them is
            // put away.
            Button(L10n.tr("Show text")) { state.coverHistoryText = false }
                .buttonStyle(.pill)
                .padding(.horizontal, shape.side)
                .padding(.top, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            GeometryReader { place in
                ScrollViewReader { reader in
                    column(reader).padding(.bottom, LiveField.rest(under: place.size.height))
                }
            }
        }
    }

    private func column(_ reader: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Self.gap) {
                if words.parts.isEmpty {
                    Text(RecordingsPlaceholder.listening.detail)
                        .written(WindowType.words, Bauspiel.Palette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(words.parts) { LiveParagraph(part: $0) }
                Color.clear.frame(height: LiveField.end - Self.gap).id(Self.end)
            }
            .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, shape.side)
            .padding(.top, LiveField.start)
            .background { HeightWatch { showNewest(reader) } }
        }
        // A warning or a lower window takes some of the height, and the newest
        // words stay in sight.
        .background { HeightWatch { showNewest(reader) } }
        .modifier(TranscriptScrollTracking { follow.userScrolled(distanceFromBottom: $0) })
        .overlay(alignment: .top) { SheetFade(edge: .top, height: LiveField.fade, closed: 0.55) }
        .overlay(alignment: .bottom) {
            if !follow.followsLatest { toNewest(reader) }
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: follow.followsLatest)
        .onChange(of: state.liveTranscript, initial: true) { _, spoken in
            words = RunningWords(spoken)
        }
    }

    private func toNewest(_ reader: ScrollViewProxy) -> some View {
        Button {
            follow.returnToLatest()
            withAnimation(still ? nil : Bauspiel.Motion.move) { reader.scrollTo(Self.end, anchor: .bottom) }
        } label: {
            Text(L10n.tr("Jump to latest"))
        }
        .buttonStyle(.pill)
        // Under the glass of a pill the words would show through.
        .background(Bauspiel.Palette.sheet, in: .capsule)
        .padding(.bottom, 12)
        .transition(.opacity)
    }

    private func showNewest(_ reader: ScrollViewProxy) {
        guard follow.followsLatest else { return }
        reader.scrollTo(Self.end, anchor: .bottom)
    }
}

/// Says when what it lies behind gets taller or lower.
private struct HeightWatch: View {
    let changed: () -> Void

    var body: some View {
        GeometryReader { place in
            Color.clear.onChange(of: place.size.height) { changed() }
        }
        .accessibilityHidden(true)
    }
}

private struct LiveParagraph: View {
    let part: RunningWords.Part

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let speaker = part.speaker, let name = MeetingTranscriptFormatter.defaultNames[speaker] {
                Text(name).written(WindowType.small, Bauspiel.Palette.secondary)
            }
            if part.isFailed {
                Text(L10n.tr("Couldn't transcribe this part"))
                    .written(WindowType.lead, Bauspiel.Palette.caption)
            } else {
                words
                    .bauspiel(WindowType.words)
                    .textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(RecordingTime.clock(part.start))
        .accessibilityElement(children: .combine)
    }

    private var words: Text {
        let quiet: Text = Text(verbatim: part.quiet).foregroundStyle(Bauspiel.Palette.caption)
        let fresh: Text = Text(verbatim: part.fresh).foregroundStyle(Bauspiel.Palette.ink)
        return quiet + fresh
    }
}

/// "Words come later", and why. The sound is recorded all the same.
private struct LiveDelayLine: View {
    var state: AppState
    @Environment(\.windowShape) private var shape

    var body: some View {
        if let delay {
            HStack(spacing: 12) {
                Text(delay.title)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if delay == .stopped {
                    Button(L10n.tr("Retry")) { state.resumeTranscription() }.buttonStyle(.pill)
                }
            }
            .padding(.horizontal, shape.side)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
        }
    }

    private var delay: LiveDelay? {
        LiveDelay(
            isPaused: state.isTranscriptionPaused,
            isEngineReady: state.isEngineReady,
            isDictating: state.dictationState != .idle,
            backlog: state.transcriptBacklogSeconds
        )
    }
}
