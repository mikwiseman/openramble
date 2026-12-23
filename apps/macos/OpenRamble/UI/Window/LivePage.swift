import DictationCore
import SwiftUI

/// The recording that runs now: which sounds it hears, the words as they come,
/// and at the foot the voice as wind in the reeds. The sun over them is the
/// recording light, and a press on it stops the recording.
struct LivePage: View {
    var state: AppState
    let window: WindowModel
    @State private var troubles: [LiveTrouble] = []
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in
            let foot = LiveField.height(in: place.size.height, hasTrouble: !troubles.isEmpty)
            PageWithFoot(foot: foot) {
                VStack(alignment: .leading, spacing: 0) {
                    LiveHeader(state: state, troubles: troubles)
                    LiveWordsColumn(state: state)
                    LiveDelayLine(state: state)
                }
            } bottom: {
                LiveReeds(state: state, hasSun: LiveField.hasSun(state.liveRecording))
            }
        }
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
            LiveSoundLine(state: state)
            ForEach(troubles) { TroubleBlock(state: state, trouble: $0) }
        }
        .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
        .padding(.horizontal, shape.side)
        .padding(.top, shape.top)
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
            ScrollViewReader { reader in
                column(reader)
            }
        }
    }

    private func column(_ reader: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if words.parts.isEmpty {
                    Text(RecordingsPlaceholder.listening.detail)
                        .written(WindowType.words, Bauspiel.Palette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(words.parts) { LiveParagraph(part: $0) }
                Color.clear.frame(height: 1).id(Self.end)
            }
            .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, shape.side)
            .padding(.top, 20)
            .background { HeightWatch { showNewest(reader) } }
        }
        // A warning or a lower window takes some of the height, and the newest
        // words stay in sight.
        .background { HeightWatch { showNewest(reader) } }
        .modifier(TranscriptScrollTracking { follow.userScrolled(distanceFromBottom: $0) })
        .overlay(alignment: .top) { TopFade() }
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

/// Words go away under the line at the top without a hard edge.
private struct TopFade: View {
    var body: some View {
        LinearGradient(
            colors: [Bauspiel.Palette.sheet, Bauspiel.Palette.sheet.opacity(0)],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 20)
        .allowsHitTesting(false)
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

// MARK: - The voice

private struct LiveReeds: View {
    var state: AppState
    let hasSun: Bool

    var body: some View {
        // A field with a sun and one without are two different fields.
        LiveReedField(state: state, hasSun: hasSun).id(hasSun)
    }
}

private struct LiveReedField: View {
    var state: AppState
    let hasSun: Bool
    @State private var reeds: ReedMotion

    init(state: AppState, hasSun: Bool) {
        self.state = state
        self.hasSun = hasSun
        _reeds = State(initialValue: ReedMotion(size: .stage, hears: hasSun))
    }

    var body: some View {
        // The wind is everybody who talks: you and the others. The field asks
        // for it with every picture, so nothing here is made again for a voice.
        ReedsView(motion: reeds, phase: LiveField.phase(state.meetingState)) { [state] in
            ReedField.loudness(peak: max(state.liveLevels.microphone, state.liveLevels.system))
        }
        .overlay {
            if hasSun, state.meetingState == .recording {
                GeometryReader { field in
                    SunButton(place: SunPlace(in: field.size)) { state.stopRecording() }
                }
            }
        }
    }
}

/// Lies over the sun that the field draws. It has no face of its own.
private struct SunButton: View {
    let place: SunPlace
    let act: () -> Void

    var body: some View {
        Button(action: act) { Color.clear }
            .buttonStyle(SunButtonStyle())
            .frame(width: place.diameter, height: place.diameter)
            .spot(.sun)
            .help(L10n.tr("Stop"))
            .accessibilityLabel(L10n.tr("Stop recording"))
            .accessibilityHint(L10n.tr("Ends the recording and keeps it"))
            .position(place.center)
    }
}

private struct SunButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .background(Color.black.opacity(configuration.isPressed ? 0.12 : 0), in: .circle)
                .contentShape(.circle)
                .modifier(FocusRing(shape: .circle, isShown: isFocused))
                .animation(Bauspiel.Motion.quick, value: configuration.isPressed)
        }
    }
}
