import Combine
import DictationCore
import SwiftUI

// A recording as it was said: who, and their words. The words that play are
// marked and stay in sight.

/// The turn that is heard now. Only the rows read it, so a voice that plays
/// draws two rows and not the page.
@MainActor
@Observable
final class TalkPlace {
    fileprivate(set) var turn: UUID?
    @ObservationIgnored fileprivate var position: TimeInterval = 0
}

/// What the rows of a recording can do.
struct TalkActions {
    let canHear: Bool
    let play: (_ from: TimeInterval) -> Void
    let words: (MeetingUtterance) -> WordActions
    /// The voice was heard long enough to be known again.
    let canRemember: (_ speaker: String) -> Bool
    let name: (_ speaker: String, _ name: String, _ isRemembered: Bool) -> Void
}

/// One stretch of speech.
struct TalkRow: View {
    static let role = WindowType.Role(face: .text, size: 17, lineHeight: 27, tracking: 0, tabular: false)

    /// Over the first line of a row, and under its last one.
    private static let around: CGFloat = 5
    /// A word that can be clicked is as high as its line. A plain text begins a little higher.
    private static let lead: CGFloat = 3.3
    /// What a plain text needs over it to begin where the words of a talk do.
    static let top = around + lead

    let turn: TalkTurn
    let role: WindowType.Role
    /// Room before the words, none where nobody is named and no time is needed.
    let side: CGFloat
    /// Somebody is named in this recording. Where nobody is, the times have their place.
    let hasNames: Bool
    /// Nothing stands over it.
    let isTop: Bool
    let place: TalkPlace
    let actions: TalkActions
    @State private var isHovered = false
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    /// Beside a name the time stands in the margin, which a narrow window does not have.
    private var margin: CGFloat { shape.isNarrow || (side > 0 && !hasNames) ? 0 : 46 }

    var body: some View {
        let isNow = place.turn == turn.id
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if margin > 0 {
                time(isShown: isHovered || isNow)
                    .frame(width: margin - 2, alignment: .trailing)
                    .padding(.trailing, 2)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if side > 0 {
                    ZStack(alignment: .leading) {
                        Color.clear.frame(height: 1)
                        if !hasNames {
                            time(isShown: turn.isFirst || isHovered || isNow)
                        } else if let name = turn.name {
                            SpeakerName(name: name, speaker: turn.said.speakerID, actions: actions)
                        }
                    }
                    .frame(width: side - 16)
                    .padding(.trailing, 16)
                }
                words
            }
            .padding(.vertical, Self.around)
            .padding(.horizontal, 10)
            .background(isNow ? Bauspiel.Palette.well : .clear, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
        }
        .padding(.leading, -margin - 10)
        .padding(.trailing, -10)
        .padding(.top, turn.isFirst && !isTop ? 14 : 0)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(still ? nil : Bauspiel.Motion.quick, value: isNow)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isNow ? .isSelected : [])
    }

    private func time(isShown: Bool) -> some View {
        TalkTime(seconds: turn.said.start, isShown: isShown, canHear: actions.canHear, play: actions.play)
    }

    @ViewBuilder
    private var words: some View {
        if turn.said.isFailed {
            Text(L10n.tr("Couldn't transcribe this part"))
                .written(role, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            SaidWords(text: turn.said.text, role: role, actions: actions.words(turn.said))
        }
    }
}

/// When it was said. A click plays from there.
private struct TalkTime: View {
    let seconds: TimeInterval
    /// Only its ink goes: a view without opacity is not there for a screen
    /// reader.
    let isShown: Bool
    let canHear: Bool
    let play: (TimeInterval) -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let ink = isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary
        Button { play(seconds) } label: {
            Text(RecordingTime.clock(seconds))
                .written(WindowType.tiny, isShown || isFocused ? ink : .clear)
                .lineLimit(1)
                .fixedSize()
                // The words are 16 high, and what is pressed is at least 24.
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .disabled(!canHear)
        .onHover { isHovered = $0 }
        .help(L10n.mac("Play from %@", RecordingTime.clock(seconds)))
        .accessibilityLabel(L10n.mac("Play from %@", RecordingTime.spoken(seconds)))
    }
}

/// Who speaks. A voice that was told apart can be given a name.
private struct SpeakerName: View {
    let name: String
    let speaker: String?
    let actions: TalkActions
    @State private var isNaming = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        if let speaker {
            Button { isNaming = true } label: {
                label.underline(isHovered || isFocused).lineLimit(2)
                    .contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .modifier(FocusRing(shape: .rect(cornerRadius: 4), isShown: isFocused))
            .onHover { isHovered = $0 }
            .help(L10n.tr("Name this speaker"))
            .accessibilityHint(L10n.tr("Name this speaker"))
            .popover(isPresented: $isNaming, arrowEdge: .bottom) {
                SpeakerNameForm(
                    // A number that Ramble gave is no name to correct.
                    name: name == MeetingTranscriptFormatter.speakerLabel(speaker) ? "" : name,
                    placeholder: MeetingTranscriptFormatter.speakerLabel(speaker),
                    canRemember: actions.canRemember(speaker),
                    save: { written, isRemembered in
                        actions.name(speaker, written, isRemembered)
                        isNaming = false
                    },
                    cancel: { isNaming = false }
                )
            }
        } else {
            label.lineLimit(2)
        }
    }

    private var label: Text {
        Text(name)
            .font(WindowType.button.font(weight: .medium))
            .foregroundStyle(Bauspiel.Palette.ink)
    }
}

/// A view of its own, so that typing draws it and not the recording.
private struct SpeakerNameForm: View {
    let placeholder: String
    let canRemember: Bool
    let save: (_ name: String, _ isRemembered: Bool) -> Void
    let cancel: () -> Void
    @State private var name: String
    @State private var isRemembered = true
    @FocusState private var isFocused: Bool

    init(
        name: String, placeholder: String, canRemember: Bool,
        save: @escaping (_ name: String, _ isRemembered: Bool) -> Void, cancel: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self.canRemember = canRemember
        self.save = save
        self.cancel = cancel
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Name this speaker")).written(WindowType.textStrong)
            TextField(L10n.tr("Name this speaker"), text: $name, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(finish)
            if canRemember {
                Toggle(L10n.tr("Remember this voice, only on this Mac"), isOn: $isRemembered)
                    .toggleStyle(BlockSwitchStyle(showsLabel: true))
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.tr("Cancel"), action: cancel)
                    .buttonStyle(.pill(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save"), action: finish)
                    .buttonStyle(.pill(.ink))
            }
        }
        .padding(16)
        .frame(width: 280)
        // The Mac makes a popover of glass.
        .environment(\.pillsLieFlat, true)
        .tint(Bauspiel.Palette.ink)
        .onAppear { isFocused = true }
    }

    private func finish() { save(name, canRemember && isRemembered) }
}

// MARK: - Keeping the voice in sight

/// Marks the turn that is heard and scrolls to it, until the person scrolls to
/// read somewhere else. Play, or another place in the line, takes it up again.
struct FollowsTheVoice: ViewModifier {
    let player: RecordingPlayer
    let talk: Talk
    /// The words are on the page, and not the summary.
    let isReading: Bool
    let place: TalkPlace
    let reader: ScrollViewProxy

    @State private var isFollowing = true
    @State private var wasPlaying = false
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .modifier(TranscriptScrollTracking { _ in if isFollowing { isFollowing = false } })
            .onReceive(player.$currentTime.combineLatest(player.$duration, player.$isPlaying)) { position, length, isPlaying in
                let isElsewhere = abs(position - place.position) > 1.5
                if isElsewhere || (isPlaying && !wasPlaying) { isFollowing = true }
                if isPlaying != wasPlaying { wasPlaying = isPlaying }
                place.position = position
                mark(position, of: length, isPlaying: isPlaying)
            }
            // The words came after the voice: a search opened them at a place.
            .onChange(of: talk) { mark(player.currentTime, of: player.duration, isPlaying: player.isPlaying) }
            .onChange(of: isReading) { if isReading, let turn = place.turn { show(turn, isMoving: false) } }
            .onAppear { if let turn = place.turn { show(turn, isMoving: false) } }
    }

    private func mark(_ position: TimeInterval, of length: TimeInterval, isPlaying: Bool) {
        let isUnderWay = VoicePlace.heard(position, of: length, isPlaying: isPlaying) != nil
        let next = isUnderWay ? talk.turn(at: position) : nil
        guard next != place.turn else { return }
        place.turn = next
        if let next, isFollowing, isReading { show(next, isMoving: true) }
    }

    private func show(_ turn: UUID, isMoving: Bool) {
        // The rows are there after this turn of the run loop.
        Task { @MainActor in
            withAnimation(isMoving && !still ? Bauspiel.Motion.move : nil) {
                reader.scrollTo(turn, anchor: UnitPoint(x: 0.5, y: 0.35))
            }
        }
    }
}
