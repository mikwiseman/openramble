import DictationCore
import SwiftUI

/// A calm editorial reading column with frosted sticky speaker headers,
/// hover-reactive seekable timestamps, and crisp active-playback tracking.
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

    @State private var follow = TranscriptFollowState()
    @State private var contentHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let bottomID = "transcript-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(TranscriptSection.make(utterances)) { section in
                        Section {
                            ForEach(section.utterances) { utterance in
                                TranscriptTurnView(
                                    utterance: utterance,
                                    isCurrent: isCurrent(utterance),
                                    onTap: onSeek.map { seek in { seek(utterance.start) } },
                                    namesSpeaker: showsSpeakers || utterance.speakerID != nil,
                                    speakerNames: speakerNames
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
                .frame(maxWidth: 748, alignment: .leading)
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
            .modifier(TranscriptScrollTracking { distance in
                if followsLive { follow.userScrolled(distanceFromBottom: distance) }
            })
            .overlay(alignment: .bottom) {
                if followsLive && !follow.followsLatest {
                    Button {
                        follow.returnToLatest()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: GlassTokens.Motion.surfaceChange)) {
                            proxy.scrollTo(bottomID, anchor: .bottom)
                        }
                    } label: {
                        Label(L10n.tr("Jump to Latest"), systemImage: "arrow.down")
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassBlock(.capsule)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .onAppear {
                if followsLive { proxy.scrollTo(bottomID, anchor: .bottom) }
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
            return speakerNames[id] ?? id
        }
        return MeetingTranscriptFormatter.defaultNames[section.channel] ?? section.channel.rawValue
    }

    private func speakerColor(for section: TranscriptSection) -> Color {
        guard let id = section.speakerID else {
            return section.channel == .microphone ? Color.accentColor : Color.secondary.opacity(0.65)
        }
        let palette: [Color] = [.teal, .indigo, .orange, .pink, .green, .purple, .mint]
        let number = Int(id.split(separator: " ").last ?? "") ?? abs(id.hashValue)
        return palette[max(0, number - 1) % palette.count]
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
                    draftName = displayName.hasPrefix("Speaker ") ? "" : displayName
                    saveAsVoiceprint = canSaveVoiceprint
                    isEditing = true
                } label: {
                    pillLabel(interactive: true)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Rename speaker or save local Voiceprint"))
                .popover(isPresented: $isEditing) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.tr("Name this speaker"))
                            .font(.sectionTitle)
                        TextField(speakerID ?? displayName, text: $draftName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(commit)
                        if canSaveVoiceprint {
                            Toggle(L10n.tr("Remember this voice locally"), isOn: $saveAsVoiceprint)
                                .toggleStyle(.checkbox)
                                .font(.detail)
                        }
                        HStack {
                            Spacer()
                            Button(L10n.tr("Cancel")) { isEditing = false }
                                .controlSize(.small)
                            Button(L10n.tr("Save"), action: commit)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                    }
                    .padding(14)
                    .frame(width: 250)
                }
            } else {
                pillLabel(interactive: false)
            }
            Spacer()
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func pillLabel(interactive: Bool) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
                .accessibilityHidden(true)
            Text(displayName)
                .font(.sectionTitle)
                .foregroundStyle(.primary.opacity(0.82))
            if interactive {
                Image(systemName: "pencil")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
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

    @State private var isTimeHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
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
                        .foregroundStyle(StatusColorRole.attention.color)
                } else {
                    Text(utterance.text)
                        .textSelection(.enabled)
                }
            }
            .font(.system(size: 15))
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(
                (namesSpeaker ? speaker + ": " : "")
                    + (utterance.isFailed ? L10n.tr("Couldn't transcribe this part") : utterance.text)
            )
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(
            isCurrent
                ? Color.accentColor.opacity(contrast == .increased ? 0.28 : (colorScheme == .dark ? 0.16 : 0.085))
                : .clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 7)
                    .padding(.leading, 3)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isCurrent)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var timestamp: some View {
        Text(RecordingTime.clock(utterance.start))
            .font(.small.weight(isCurrent || isTimeHovered ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(isCurrent || isTimeHovered ? Color.accentColor : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                isTimeHovered ? SurfacePalette.hoverFill(for: colorScheme) : .clear,
                in: Capsule(style: .continuous)
            )
            .fixedSize()
    }
}

enum TranscriptStatusPolicy {
    static let backlogVisibleAfter: TimeInterval = 3
}

/// Sleek recessed status strip while an imported file's words are being decoded.
struct ImportStatusLine: View {
    let text: String
    let fraction: Double?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            if let fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(StatusColorRole.processing.color)
                    .frame(width: 110)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "clock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StatusColorRole.processing.color)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.detail.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))
        .padding(.horizontal, 36)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct TranscriptStatusLine: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let line {
            HStack(spacing: 10) {
                Image(systemName: line.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(line.role.color)
                    .accessibilityHidden(true)
                Text(line.text)
                    .font(.detail.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.isTranscriptionPaused {
                    Spacer(minLength: 8)
                    Button(L10n.tr("Retry")) { state.resumeTranscription() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))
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
            return ("waveform", .processing, L10n.tr("Transcribing — about %@ seconds behind.", String(describing: Int(state.transcriptBacklogSeconds.rounded()))))
        }
        return nil
    }
}
