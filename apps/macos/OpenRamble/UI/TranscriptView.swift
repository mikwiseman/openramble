import DictationCore
import SwiftUI

/// The words as a reading column: a speaker's name above each turn, times
/// that seek, and the turn playing now marked with the selection bar.
struct TranscriptView: View {
    let utterances: [MeetingUtterance]
    var currentTime: TimeInterval?
    var onSeek: ((TimeInterval) -> Void)?
    var followsLive = false
    /// `false` for an imported file without diarized speakers.
    var showsSpeakers = true
    var speakerNames: [String: String] = [:]
    var canSaveVoiceprint: (String) -> Bool = { _ in false }
    var onRenameSpeaker: ((_ speakerID: String, _ name: String, _ saveAsVoiceprint: Bool) -> Void)?
    var hasAudioForWordFix = false
    var onPlayWordSlice: ((_ utterance: MeetingUtterance, _ wordIndex: Int) -> Void)?
    var wordLanguages: () -> [String] = { [] }
    var onFixWord: ((_ utterance: MeetingUtterance, _ correction: WordCorrection) -> Void)?
    /// What stands before the words and scrolls with them.
    var lead: AnyView?

    @State private var follow = TranscriptFollowState()
    @State private var contentHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let bottomID = "transcript-bottom"

    var body: some View {
        let fullTranscriptText = utterances.filter { !$0.isFailed }.map(\.text).joined(separator: "\n")
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    if let lead {
                        lead.padding(.horizontal, 10).padding(.bottom, 6)
                    }
                    ForEach(TranscriptSection.make(utterances)) { section in
                        Section {
                            ForEach(section.utterances) { utterance in
                                TranscriptTurnView(
                                    utterance: utterance,
                                    isCurrent: isCurrent(utterance),
                                    onTap: onSeek.map { seek in { seek(utterance.start) } },
                                    namesSpeaker: showsSpeakers || utterance.speakerID != nil,
                                    speakerNames: speakerNames,
                                    fullTranscriptText: fullTranscriptText,
                                    hasAudioForWordFix: hasAudioForWordFix,
                                    onPlayWordSlice: onPlayWordSlice.map { handler in { idx in handler(utterance, idx) } },
                                    wordLanguages: wordLanguages,
                                    onFixWord: onFixWord.map { handler in { handler(utterance, $0) } }
                                )
                                .id(utterance.id)
                            }
                        } header: {
                            if showsSpeakers || section.speakerID != nil {
                                SpeakerSectionHeader(
                                    channel: section.channel,
                                    speakerID: section.speakerID,
                                    displayName: sectionDisplayName(section),
                                    dotColor: speakerColor(for: section),
                                    canSaveVoiceprint: section.speakerID.map(canSaveVoiceprint) ?? false,
                                    onRename: section.speakerID.flatMap { id in
                                        onRenameSpeaker.map { handler in
                                            { newName, saveVP in handler(id, newName, saveVP) }
                                        }
                                    }
                                )
                            }
                        }
                    }
                    Color.clear.frame(height: 12).id(bottomID)
                }
                // The words keep the header's column: a turn is 10 wider on
                // both sides, for the block behind the one that plays.
                .frame(maxWidth: 768, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: TranscriptHeightKey.self, value: geometry.size.height)
                    }
                }
            }
            .onPreferenceChange(TranscriptHeightKey.self) { contentHeight = $0 }
            .background {
                // A notice below takes some of the height: the newest words
                // stay in sight, not only when the next ones arrive.
                GeometryReader { place in
                    Color.clear.onChange(of: place.size.height) { _, _ in
                        guard followsLive, follow.followsLatest else { return }
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                }
            }
            .modifier(TranscriptScrollTracking { distance in
                if followsLive { follow.userScrolled(distanceFromBottom: distance) }
            })
            .overlay(alignment: .bottom) {
                if followsLive && !follow.followsLatest {
                    Button {
                        follow.returnToLatest()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: Bauspiel.Motion.Seconds.capsuleIn)) {
                            proxy.scrollTo(bottomID, anchor: .bottom)
                        }
                    } label: {
                        ToolLabel(L10n.tr("Jump to latest"), symbol: "arrow.down")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .onAppear {
                if followsLive {
                    proxy.scrollTo(bottomID, anchor: .bottom)
                } else if let current = utterances.first(where: isCurrent) {
                    // A search opened the recording at these words.
                    proxy.scrollTo(current.id, anchor: .center)
                }
            }
            .onChange(of: utterances) { _, _ in
                if followsLive && follow.followsLatest {
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
            }
            .onChange(of: contentHeight) { _, _ in
                if followsLive && follow.followsLatest { proxy.scrollTo(bottomID, anchor: .bottom) }
            }
        }
    }

    private func isCurrent(_ utterance: MeetingUtterance) -> Bool {
        guard let currentTime else { return false }
        return currentTime >= utterance.start && currentTime < utterance.end
    }

    private func sectionDisplayName(_ section: TranscriptSection) -> String {
        if let id = section.speakerID {
            return speakerNames[id] ?? MeetingTranscriptFormatter.speakerLabel(id)
        }
        return MeetingTranscriptFormatter.defaultNames[section.channel] ?? section.channel.rawValue
    }

    /// Recorded speech uses the speaker name and neutral ink.
    private func speakerColor(for section: TranscriptSection) -> Color {
        section.channel == .microphone ? Bauspiel.Palette.ink : Bauspiel.Palette.caption
    }
}

private struct SpeakerSectionHeader: View {
    let channel: MeetingChannel
    let speakerID: String?
    let displayName: String
    let dotColor: Color
    let canSaveVoiceprint: Bool
    let onRename: ((_ name: String, _ saveAsVoiceprint: Bool) -> Void)?

    @State private var isEditing = false
    @State private var draftName = ""
    @State private var saveAsVoiceprint = true

    var body: some View {
        HStack(spacing: 8) {
            if onRename != nil {
                Button {
                    draftName = displayName == speakerID.map(MeetingTranscriptFormatter.speakerLabel) ? "" : displayName
                    saveAsVoiceprint = canSaveVoiceprint
                    isEditing = true
                } label: {
                    pillLabel(interactive: true)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Rename speaker or remember this voice locally"))
                .popover(isPresented: $isEditing) {
                    VStack(alignment: .leading, spacing: 12) {
                        LabelText(L10n.tr("Name this speaker"), role: Bauspiel.Typography.heading)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        TextField(speakerID.map(MeetingTranscriptFormatter.speakerLabel) ?? displayName, text: $draftName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(commit)
                        if canSaveVoiceprint {
                            Toggle(L10n.tr("Remember this voice locally"), isOn: $saveAsVoiceprint)
                                .toggleStyle(BlockSwitchStyle(showsLabel: true))
                        }
                        HStack {
                            Spacer()
                            Button(L10n.tr("Cancel")) { isEditing = false }
                                .buttonStyle(QuietButtonStyle())
                                .keyboardShortcut(.cancelAction)
                            Button(L10n.tr("Save"), action: commit)
                                .buttonStyle(InkButtonStyle())
                        }
                    }
                    .padding(14)
                    .frame(width: 250)
                    .tint(Bauspiel.Palette.ink)
                }
            } else {
                pillLabel(interactive: false)
            }
            Spacer()
        }
        // The name belongs to the words under it, not to the turn above.
        .padding(.top, 14)
        .padding(.horizontal, 12)
        .background(Bauspiel.Palette.page)
        .padding(.top, 6)
    }

    private func pillLabel(interactive: Bool) -> some View {
        HStack(spacing: 7) {
            Rectangle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(displayName)
                .font(.sectionTitle)
                .foregroundStyle(Bauspiel.Palette.ink)
            if interactive {
                ToolIcon(symbol: "pencil", size: 12)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
    }

    private func commit() {
        onRename?(draftName, canSaveVoiceprint && saveAsVoiceprint)
        isEditing = false
    }
}

private struct TranscriptHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct TranscriptTurnView: View {
    let utterance: MeetingUtterance
    let isCurrent: Bool
    var onTap: (() -> Void)?
    var namesSpeaker = true
    var speakerNames: [String: String] = [:]
    var fullTranscriptText: String?
    var hasAudioForWordFix = false
    var onPlayWordSlice: ((_ wordIndex: Int) -> Void)?
    var wordLanguages: () -> [String] = { [] }
    var onFixWord: ((WordCorrection) -> Void)?

    @State private var isTimeHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var speaker: String {
        MeetingTranscriptFormatter.speakerDisplayName(for: utterance, speakerNames: speakerNames)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Group {
                if let onTap {
                    Button(action: onTap) { timestamp }
                        .buttonStyle(.plain)
                        .onHover { isTimeHovered = $0 }
                        .help(L10n.tr("Play from ") + RecordingTime.clock(utterance.start))
                        .accessibilityLabel(L10n.tr("Play from ") + RecordingTime.spoken(utterance.start))
                } else {
                    timestamp
                }
            }
            .frame(minWidth: 48, alignment: .trailing)

            Group {
                if utterance.isFailed {
                    Text(L10n.tr("Couldn't transcribe this part"))
                        .italic()
                        .foregroundStyle(Bauspiel.Palette.grey)
                } else if let onFixWord {
                    ClickableWordText(
                        text: utterance.text,
                        role: Bauspiel.Typography.wordsSmall,
                        occurrenceSource: fullTranscriptText ?? utterance.text,
                        hasAudio: hasAudioForWordFix,
                        languages: wordLanguages,
                        onPlaySlice: { idx in onPlayWordSlice?(idx) },
                        onCommit: onFixWord
                    )
                } else {
                    Text(utterance.text)
                        .textSelection(.enabled)
                }
            }
            .bauspiel(Bauspiel.Typography.wordsSmall)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(
                (namesSpeaker ? speaker + ": " : "")
                    + (utterance.isFailed ? L10n.tr("Couldn't transcribe this part") : utterance.text)
            )
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background { if isCurrent { SelectionBlock() } }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isCurrent)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var timestamp: some View {
        Text(RecordingTime.clock(utterance.start))
            .bauspiel(Bauspiel.Typography.meta)
            .monospacedDigit()
            .foregroundStyle(isCurrent || isTimeHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                isTimeHovered ? Bauspiel.Palette.soft2 : .clear,
                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
            )
            .fixedSize()
    }
}

enum TranscriptStatusPolicy {
    static let backlogVisibleAfter: TimeInterval = 3
}

/// A soft strip while an imported file's words are being written.
struct ImportStatusLine: View {
    let text: String
    let fraction: Double?


    var body: some View {
        HStack(spacing: 10) {
            if let fraction {
                BlockProgress(fraction: fraction)
            } else {
                WritingSign()
            }
            Text(text)
                .font(.detail.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        .padding(.horizontal, 36)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct TranscriptStatusLine: View {
    @ObservedObject var state: AppState

    var body: some View {
        if let line {
            HStack(spacing: 10) {
                SignView(sign: line.role.sign, size: 16)
                Text(line.text)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if state.isTranscriptionPaused {
                    Spacer(minLength: 8)
                    Button(L10n.tr("Retry")) { state.resumeTranscription() }
                        .buttonStyle(SoftButtonStyle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .padding(.horizontal, 36)
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
        }
    }

    private var line: (symbol: String, role: StatusColorRole, text: String)? {
        if state.isTranscriptionPaused {
            return ("exclamationmark.triangle.fill", .attention, L10n.tr("Transcription paused."))
        }
        if !state.isEngineReady {
            return ("clock", .processing, L10n.tr("Waiting for the speech model."))
        }
        if state.dictationState != .idle {
            return ("waveform", .processing, L10n.tr("Transcription paused while you dictate."))
        }
        if state.transcriptBacklogSeconds >= TranscriptStatusPolicy.backlogVisibleAfter {
            return ("waveform", .processing, L10n.tr("Transcribing, about %@ seconds behind.", String(describing: Int(state.transcriptBacklogSeconds.rounded()))))
        }
        return nil
    }
}
