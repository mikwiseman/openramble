import DictationCore
import SwiftUI

/// The recording that runs now: which sounds it has, and the words as they come. Record lies over
/// the foot of it with the time, Pause and Stop.
struct LivePage: View {
    var state: AppState
    let window: WindowModel
    @State private var troubles: [LiveTrouble] = []
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveHeader(state: state, troubles: troubles)
            LiveWordsColumn(state: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            HStack(spacing: 16) {
                LiveSoundLine(state: state)
                Spacer(minLength: 0)
                LiveDelayLine(state: state)
            }
            // Its own height, so that the words stay where they are when a button comes into it.
            .frame(height: WindowSize.pill)
            .environment(\.pillsLieFlat, true)
            ForEach(troubles) { TroubleBlock(state: state, trouble: $0) }
        }
        .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, shape.side)
        // The first line stands where every page has it.
        .padding(.top, shape.top - (WindowSize.pill - WindowType.small.lineHeight) / 2)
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
        Text(sound.title(microphone: LiveSound.name(of: microphones.name)))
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
        NeedBlock(title: trouble.title, detail: trouble.detail, isOnPaper: true) {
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
    /// What came last while the page was open. It comes softly, and what was there stands still.
    @State private var newest: Set<UUID> = []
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
            HiddenWords(state: state)
                .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
                .padding(.horizontal, shape.side)
                .padding(.top, LiveField.start)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            GeometryReader { place in
                ScrollViewReader { reader in
                    column(reader, foot: DockSize.room + LiveField.rest(under: place.size.height - DockSize.room))
                }
            }
        }
    }

    /// `foot` stays free under the newest line, where Record lies.
    private func column(_ reader: ScrollViewProxy, foot: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Self.gap) {
                if words.parts.isEmpty {
                    Text(RecordingsPlaceholder.listening.detail)
                        .written(WindowType.words, Bauspiel.Palette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(words.parts) { LiveParagraph(part: $0, isNew: newest.contains($0.id)) }
                Color.clear.frame(height: LiveField.end - Self.gap + foot).id(Self.end)
            }
            .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, shape.side)
            .padding(.top, LiveField.start)
            .background { HeightWatch { showNewest(reader) } }
        }
        // A warning or a lower window takes some of the height, and the newest
        // words stay in sight.
        .background { HeightWatch { showNewest(reader) } }
        .modifier(TranscriptScrollTracking { follow.userScrolled(distanceFromBottom: $0) })
        .overlay(alignment: .top) { SheetFade(edge: .top, height: LiveField.fade, closed: 0.55) }
        .overlay(alignment: .bottom) { DockFade() }
        .overlay(alignment: .bottom) {
            if !follow.followsLatest { toNewest(reader) }
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: follow.followsLatest)
        .onChange(of: state.liveTranscript, initial: true) { before, spoken in
            // At first both are the same, and nothing is new.
            newest = Set(spoken.map(\.id)).subtracting(before.map(\.id))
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
        .padding(.bottom, DockSize.foot + DockSize.height + DockSize.gap)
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
    /// How many of its letters stand there whole, and how clear the others are by now.
    @State private var seen: Int
    @State private var clear = 0.0
    @Environment(\.accessibilityReduceMotion) private var still

    private static let steps = 8

    init(part: RunningWords.Part, isNew: Bool) {
        self.part = part
        _seen = State(initialValue: isNew ? 0 : part.length)
    }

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
        .task(id: part.length) { await show() }
    }

    /// Only their colour changes: every letter has its place from the first moment.
    private func show() async {
        if !still, seen < part.length {
            for _ in 0..<Self.steps where clear < 1 {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled else { return }
                clear = min(1, clear + 1 / Double(Self.steps))
            }
        }
        seen = part.length
        clear = 0
    }

    private var words: Text {
        part.parted(after: still ? part.length : seen).reduce(Text(verbatim: "")) { words, piece in
            let ink = piece.isFresh ? Bauspiel.Palette.ink : Bauspiel.Palette.caption
            let next: Text = Text(verbatim: String(piece.text)).foregroundStyle(ink.opacity(piece.isComing ? clear : 1))
            return words + next
        }
    }
}

/// "Words come later", and why. The sound is recorded all the same.
private struct LiveDelayLine: View {
    var state: AppState

    var body: some View {
        if let delay {
            HStack(spacing: 12) {
                Text(delay.title).written(WindowType.small, Bauspiel.Palette.secondary).lineLimit(1)
                if delay == .stopped {
                    Button(L10n.tr("Retry")) { state.resumeTranscription() }.buttonStyle(.pill)
                }
            }
            .layoutPriority(1)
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
