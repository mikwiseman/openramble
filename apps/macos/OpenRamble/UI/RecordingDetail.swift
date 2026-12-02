import AppKit
import DictationAudio
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// One finished recording: borderless editorial header, clean video/transcript
/// reading flow, and an integrated precision audio playback deck.
struct RecordingDetail: View {
    @ObservedObject var state: AppState
    let recording: MeetingRecordingMetadata
    @ObservedObject var player: RecordingPlayer

    @State private var showsInfo = false
    @State private var isRenaming = false
    @State private var isTitleHovered = false
    @State private var draftTitle = ""
    @State private var isSummaryExpanded = true
    @State private var copiedSummary = false
    @FocusState private var titleIsFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 36)
                .padding(.top, 28)
                .padding(.bottom, 16)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            RecordingTransport(player: player)
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 6)
        }
        .onAppear(perform: load)
        .onChange(of: recording.id) { _, _ in load() }
        .onKeyPress(.space) {
            guard !isRenaming, !titleIsFocused else { return .ignored }
            player.toggle()
            return .handled
        }
        .onChange(of: titleIsFocused) { _, focused in
            guard !focused, isRenaming else { return }
            commitRename()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { beginRenaming() } label: {
                        Label(L10n.tr("Rename…"), systemImage: "pencil")
                    }
                    if state.isDiarizationModelAvailable {
                        Button { state.diarizeRecording(recording.id) } label: {
                            Label(L10n.tr("Identify Speakers"), systemImage: "person.2.wave.2")
                        }
                        .disabled(
                            state.transcript(for: recording.id).isEmpty
                                || state.diarizingRecordingID != nil
                                || state.recordingAudioURL(recording.id) == nil
                        )
                    }
                    if state.isOnDeviceIntelligenceAvailable {
                        Button { state.summarizeRecording(recording.id) } label: {
                            Label(
                                recording.summary == nil ? L10n.tr("Summarize On-Device") : L10n.tr("Regenerate Summary"),
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(state.transcript(for: recording.id).isEmpty || state.summarizingRecordingID != nil)
                    }
                    Button { state.copyForAgent(recording.id) } label: {
                        Label(L10n.tr("Copy for Agent"), systemImage: "terminal")
                    }
                    .disabled(state.transcript(for: recording.id).isEmpty)
                    Button { saveTranscript() } label: {
                        Label(L10n.tr("Save Transcript…"), systemImage: "doc.text")
                    }
                    .disabled(state.transcript(for: recording.id).isEmpty)
                    Button { saveAudio() } label: {
                        Label(L10n.tr("Save Audio…"), systemImage: "waveform")
                    }
                    .disabled(state.recordingAudioURL(recording.id) == nil || state.audioExportProgress != nil)
                    if recording.captureKind == .screen {
                        Button { saveVideo() } label: {
                            Label(L10n.tr("Save Video…"), systemImage: "film")
                        }
                        .disabled(state.recordingVideoURL(recording.id) == nil)
                    }
                    Divider()
                    Button { state.revealRecording(recording.id) } label: {
                        Label(L10n.tr("Show in Finder"), systemImage: "folder")
                    }
                    Button { showsInfo = true } label: {
                        Label(L10n.tr("Recording Details…"), systemImage: "info.circle")
                    }
                    Divider()
                    Button(role: .destructive) { state.trashRecording(recording.id) } label: {
                        Label(L10n.tr("Move to Trash"), systemImage: "trash")
                    }
                } label: {
                    Label(L10n.tr("More recording actions"), systemImage: "ellipsis.circle")
                }
                .help(L10n.tr("Recording details and actions"))
                .accessibilityLabel(L10n.tr("More recording actions"))
                .popover(isPresented: $showsInfo) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Recording Details"))
                            .font(.system(size: 14, weight: .semibold))
                        Text(metadataLine)
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                    .frame(width: 300, alignment: .leading)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isRenaming {
                TextField(
                    L10n.tr("Recording name"),
                    text: $draftTitle,
                    prompt: Text(RecordingsPlaceholder.defaultTitle(for: recording.startedAt))
                )
                .textFieldStyle(.plain)
                .displayHeading(26)
                .focused($titleIsFocused)
                .onSubmit(commitRename)
                .onExitCommand(perform: cancelRename)
                .accessibilityLabel(L10n.tr("Recording name"))
                .task { titleIsFocused = true }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(recording.title ?? RecordingsPlaceholder.defaultTitle(for: recording.startedAt))
                        .displayHeading(26)
                        .lineLimit(2)
                    if isTitleHovered {
                        Image(systemName: "pencil")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onHover { isTitleHovered = $0 }
                .onTapGesture(count: 2, perform: beginRenaming)
                .help(L10n.tr("Double-click to rename"))
                .accessibilityIdentifier("rename-recording")
            }

            HStack(spacing: 8) {
                Text(RecordingsPlaceholder.kind(of: recording))
                    .font(.small.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))

                Text(recording.title == nil
                     ? RecordingTime.brief(recording.duration)
                     : recording.startedAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: L10n.shared.language.locale))
                        + " · " + RecordingTime.brief(recording.duration))
                    .font(.detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if state.diarizationModelState.isReady,
                   !state.transcript(for: recording.id).isEmpty,
                   state.recordingAudioURL(recording.id) != nil {
                    if state.diarizingRecordingID == recording.id {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.tr("Identifying speakers…"))
                                .font(.detail.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if recording.speakerEmbeddings.isEmpty {
                        Button {
                            state.diarizeRecording(recording.id)
                        } label: {
                            Label(L10n.tr("Identify Speakers"), systemImage: "person.2.wave.2")
                                .font(.detail.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help(L10n.tr("Identify separate speakers on this Mac"))
                    }
                }

                if state.isOnDeviceIntelligenceAvailable, !state.transcript(for: recording.id).isEmpty {
                    if state.summarizingRecordingID == recording.id {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.tr("Summarizing…"))
                                .font(.detail.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if recording.summary == nil {
                        Button {
                            state.summarizeRecording(recording.id)
                        } label: {
                            Label(L10n.tr("Summarize"), systemImage: "sparkles")
                                .font(.detail.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help(L10n.tr("Summarize locally with Apple Intelligence"))
                    }
                }
            }
        }
        .frame(maxWidth: 748, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var summaryCard: some View {
        if let summary = recording.summary {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isSummaryExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(L10n.tr("Summary"))
                                .font(.sectionTitle)
                            Image(systemName: isSummaryExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 8)

                    Button {
                        state.copySummary(recording.id)
                        copiedSummary = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1200))
                            copiedSummary = false
                        }
                    } label: {
                        Label(
                            copiedSummary ? L10n.tr("Copied") : L10n.tr("Copy Summary"),
                            systemImage: copiedSummary ? "checkmark" : "doc.on.doc"
                        )
                        .font(.small.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)

                    if state.isOnDeviceIntelligenceAvailable {
                        Button {
                            state.summarizeRecording(recording.id)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(L10n.tr("Regenerate Summary"))
                        .disabled(state.summarizingRecordingID != nil)
                    }
                }

                if isSummaryExpanded {
                    if !summary.overview.isEmpty {
                        Text(summary.overview)
                            .font(.system(size: 13.5))
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    summaryList(title: L10n.tr("Decisions"), items: summary.decisions, symbol: "checkmark.seal")
                    summaryList(title: L10n.tr("Action Items"), items: summary.actionItems, symbol: "checklist")
                    summaryList(title: L10n.tr("Open Questions"), items: summary.openQuestions, symbol: "questionmark.circle")
                }
            }
            .frame(maxWidth: 748, alignment: .leading)
            .padding(16)
            .groupedCardSurface(cornerRadius: 14)
            .padding(.horizontal, 36)
        }
    }

    @ViewBuilder
    private func summaryList(title: String, items: [String], symbol: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label(title, systemImage: symbol)
                    .font(.small.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .foregroundStyle(.tertiary)
                        Text(item)
                            .font(.detail)
                            .lineSpacing(2.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var metadataLine: String {
        var parts = [
            recording.startedAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: L10n.shared.language.locale)),
            RecordingTime.brief(recording.duration),
            RecordingsPlaceholder.kind(of: recording),
        ]
        if let transport = recording.systemAudio.outputTransport, recording.isMeeting {
            parts.append(L10n.tr("other side via %@", String(describing: transport)))
        }
        if let bytes = state.recordingBytes(recording.id) {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if recording.captureKind == .screen {
                if let videoPlayer = player.videoPlayer {
                    ZStack {
                        LocalRecordingVideo(player: videoPlayer)
                        if !player.isPlaying, player.currentTime < 0.05 {
                            if let preview = player.videoPreviewImage {
                                Image(nsImage: preview)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .transition(.opacity)
                            } else {
                                Rectangle()
                                    .fill(Color(nsColor: .windowBackgroundColor))
                                    .overlay { ProgressView() }
                            }
                            Button { player.toggle() } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .offset(x: 1.5)
                                    .frame(width: 56, height: 56)
                                    .background(.black.opacity(0.48), in: Circle())
                                    .overlay {
                                        Circle().strokeBorder(.white.opacity(0.32), lineWidth: 1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("Play"))
                        }
                    }
                    .frame(maxWidth: 748)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: GlassTokens.Radius.card, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: GlassTokens.Radius.card, style: .continuous)
                            .strokeBorder(
                                SurfacePalette.cardStroke(for: colorScheme, increasedContrast: contrast == .increased),
                                lineWidth: 0.75
                            )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 10, y: 3)
                    .padding(.horizontal, 36)
                    .accessibilityLabel(L10n.tr("Screen recording video"))
                } else if player.videoFailedToLoad {
                    LocalRecordingVideoPlaceholder(
                        title: L10n.tr("Video unavailable"),
                        detail: L10n.tr("The audio and transcript are still available.")
                    )
                    .padding(.horizontal, 36)
                }
            }

            if let progress = state.audioExportProgress {
                HStack(spacing: GlassTokens.Space.inline) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(StatusColorRole.processing.color)
                        .frame(maxWidth: 200)
                    Text(L10n.tr("Preparing the audio…"))
                        .font(.detail.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: GlassTokens.Space.inline)
                    Button(L10n.tr("Cancel")) { state.cancelAudioExport() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .groupedCardSurface(cornerRadius: 12)
                .padding(.horizontal, 36)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.tr("Preparing the audio"))
                .accessibilityValue(L10n.tr("%@ percent", String(describing: Int(progress * 100))))
            }

            if let note = RecordingsPlaceholder.endNote(for: recording.endReason)
                ?? RecordingsPlaceholder.degradedNote(for: recording) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StateGlyphView(glyph: .attention, size: 12)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                    Text(note)
                        .font(.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentBlock(.attention, padding: 14)
                .padding(.horizontal, 36)
            }

            summaryCard

            let utterances = state.transcript(for: recording.id)
            if !utterances.isEmpty {
                TranscriptView(
                    utterances: utterances,
                    currentTime: player.isPlaying || player.currentTime > 0 ? player.currentTime : nil,
                    onSeek: { time in
                        player.seek(to: time)
                        if !player.isPlaying { player.toggle() }
                    },
                    showsSpeakers: !recording.isImported || utterances.contains { $0.speakerID != nil },
                    speakerNames: recording.speakerNames,
                    canSaveVoiceprint: { speakerID in recording.speakerEmbeddings[speakerID] != nil },
                    onRenameSpeaker: { speakerID, name, saveVP in
                        state.renameSpeaker(
                            recordingID: recording.id,
                            speakerID: speakerID,
                            to: name,
                            saveAsVoiceprint: saveVP
                        )
                    }
                )
            } else if player.failedToLoad && player.videoPlayer == nil {
                RecordingsPlaceholderView(placeholder: .audioMissing)
            } else {
                RecordingsPlaceholderView(
                    placeholder: RecordingsPlaceholder.importing(recording.id, activity: state.importActivity)
                        ?? (state.transcribingRecordingID == recording.id
                            ? .stillTranscribing
                            : .transcript(for: recording.transcriptionState))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if state.transcribingRecordingID == recording.id {
                TranscriptStatusLine(state: state)
            } else if state.importActivity.transcribing == recording.id || !utterances.isEmpty,
                      let line = RecordingsPlaceholder.importLine(
                          for: recording.id,
                          activity: state.importActivity,
                          isDictating: state.dictationState != .idle
                      ) {
                ImportStatusLine(
                    text: line,
                    fraction: state.importActivity.transcribing == recording.id ? state.importActivity.fraction : nil
                )
            }
        }
    }

    private func load() {
        state.loadTranscript(recording.id)
        player.load(
            id: recording.id,
            url: state.recordingAudioURL(recording.id),
            videoURL: recording.captureKind == .screen ? state.recordingVideoURL(recording.id) : nil
        )
    }

    private func beginRenaming() {
        draftTitle = recording.title ?? ""
        isRenaming = true
        titleIsFocused = true
    }

    private func commitRename() {
        state.renameRecording(recording.id, title: draftTitle)
        isRenaming = false
        titleIsFocused = false
    }

    private func cancelRename() {
        isRenaming = false
        titleIsFocused = false
    }

    private func saveTranscript() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(state.exportName(recording.id)).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.exportTranscript(recording.id, to: url)
    }

    private func saveAudio() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = "\(state.exportName(recording.id)).m4a"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.exportAudio(recording.id, to: url)
    }

    private func saveVideo() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "\(state.exportName(recording.id)).mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.exportVideo(recording.id, to: url)
    }
}

/// The live recording document: quiet centered listening prompt that yields
/// seamlessly to live utterances as you speak.
struct LiveRecordingDetail: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.liveTranscript.isEmpty {
                VStack(spacing: 10) {
                    StateGlyphView(glyph: state.meetingState == .paused ? .silent : .listening, size: 12)
                    Text(RecordingsPlaceholder.listening.detail)
                        .font(.words(20))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(GlassTokens.Space.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Recording paused") : RecordingsPlaceholder.listening.title)
                .accessibilityValue(RecordingsPlaceholder.listening.detail)
            } else {
                TranscriptView(utterances: state.liveTranscript, followsLive: true)
            }
            TranscriptStatusLine(state: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
