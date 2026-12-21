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
                        MenuLabel(L10n.tr("Rename…"), symbol: "pencil")
                    }
                    if state.isDiarizationModelAvailable {
                        Button { state.diarizeRecording(recording.id) } label: {
                            MenuLabel(L10n.tr("Identify speakers"), symbol: "person.2.wave.2")
                        }
                        .disabled(
                            state.transcript(for: recording.id).isEmpty
                                || state.diarizingRecordingID != nil
                                || state.recordingAudioURL(recording.id) == nil
                        )
                    }
                    if state.isOnDeviceIntelligenceAvailable {
                        Button { state.summarizeRecording(recording.id) } label: {
                            MenuLabel(
                                recording.summary == nil ? L10n.tr("Summarize on-device") : L10n.tr("Regenerate summary"),
                                symbol: "sparkles"
                            )
                        }
                        .disabled(state.transcript(for: recording.id).isEmpty || state.summarizingRecordingID != nil)
                    }
                    Button { state.copyForAgent(recording.id) } label: {
                        MenuLabel(L10n.tr("Copy for agent"), symbol: "terminal")
                    }
                    .disabled(state.transcript(for: recording.id).isEmpty)
                    if let text = state.transcriptMarkdown(recording.id), !text.isEmpty {
                        ShareLink(item: text) {
                            MenuLabel(L10n.tr("Share…"), symbol: "square.and.arrow.up")
                        }
                    }
                    Button { saveTranscript() } label: {
                        MenuLabel(L10n.tr("Save transcript…"), symbol: "doc.text")
                    }
                    .disabled(state.transcript(for: recording.id).isEmpty)
                    Button { saveAudio() } label: {
                        MenuLabel(L10n.tr("Save audio…"), symbol: "waveform")
                    }
                    .disabled(state.recordingAudioURL(recording.id) == nil || state.audioExportProgress != nil)
                    if recording.captureKind == .screen {
                        Button { saveVideo() } label: {
                            MenuLabel(L10n.tr("Save video…"), symbol: "film")
                        }
                        .disabled(state.recordingVideoURL(recording.id) == nil)
                    }
                    Divider()
                    Button { state.revealRecording(recording.id) } label: {
                        MenuLabel(L10n.tr("Show in Finder"), symbol: "folder")
                    }
                    Button { showsInfo = true } label: {
                        MenuLabel(L10n.tr("Recording details…"), symbol: "info.circle")
                    }
                    Divider()
                    Button { state.trashRecording(recording.id) } label: {
                        MenuLabel(L10n.tr("Move to Trash"), symbol: "trash")
                    }
                } label: {
                    MenuLabel(L10n.tr("More recording actions"), symbol: "ellipsis")
                }
                .menuIndicator(.hidden)
                .accessibilityIdentifier("history-more")
                .help(L10n.tr("Recording details and actions"))
                .accessibilityLabel(L10n.tr("More recording actions"))
                .popover(isPresented: $showsInfo) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Recording details"))
                            .bauspiel(Bauspiel.Typography.label)
                        Text(metadataLine)
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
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
                .bauspiel(Bauspiel.Typography.wordsLarge, weight: .semibold)
                .focused($titleIsFocused)
                .onSubmit(commitRename)
                .onExitCommand(perform: cancelRename)
                .accessibilityLabel(L10n.tr("Recording name"))
                .task { titleIsFocused = true }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // The recording's name is the person's: the system face.
                    Text(recording.title ?? RecordingsPlaceholder.defaultTitle(for: recording.startedAt))
                        .bauspiel(Bauspiel.Typography.wordsLarge, weight: .semibold)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(2)
                    if isTitleHovered {
                        ToolIcon(symbol: "pencil")
                            .foregroundStyle(Bauspiel.Palette.grey)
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
                LabelText(RecordingsPlaceholder.kind(of: recording), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

                Text(recording.title == nil
                     ? RecordingTime.brief(recording.duration)
                     : recording.startedAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: L10n.shared.language.locale))
                        + " · " + RecordingTime.brief(recording.duration))
                    .font(.detail)
                    .monospacedDigit()
                    .foregroundStyle(Bauspiel.Palette.grey)

                Spacer(minLength: 8)

                if state.diarizationModelState.isReady,
                   !state.transcript(for: recording.id).isEmpty,
                   state.recordingAudioURL(recording.id) != nil {
                    if state.diarizingRecordingID == recording.id {
                        HStack(spacing: 8) {
                            WritingSign()
                            LabelText(L10n.tr("Identifying speakers"))
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .accessibilityElement(children: .combine)
                    } else if recording.speakerEmbeddings.isEmpty {
                        Button {
                            state.diarizeRecording(recording.id)
                        } label: {
                            ToolLabel(L10n.tr("Identify speakers"), symbol: "person.2.wave.2")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .help(L10n.tr("Identify separate speakers on this Mac"))
                    }
                }

                if state.isOnDeviceIntelligenceAvailable, !state.transcript(for: recording.id).isEmpty {
                    if state.summarizingRecordingID == recording.id {
                        HStack(spacing: 8) {
                            WritingSign()
                            LabelText(L10n.tr("Summarizing"))
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .accessibilityElement(children: .combine)
                    } else if recording.summary == nil {
                        Button {
                            state.summarizeRecording(recording.id)
                        } label: {
                            ToolLabel(L10n.tr("Summarize"), symbol: "sparkles")
                        }
                        .buttonStyle(SoftButtonStyle())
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
                            ToolIcon(symbol: "sparkles", size: 15)
                                .foregroundStyle(Bauspiel.Palette.ink)
                            Text(L10n.tr("Summary"))
                                .font(.sectionTitle)
                            ToolIcon(symbol: isSummaryExpanded ? "chevron.down" : "chevron.right", size: 12)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 8)

                    Button {
                        state.copySummary(recording.id)
                        copiedSummary = true
                        Task {
                            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
                            copiedSummary = false
                        }
                    } label: {
                        ToolLabel(
                            copiedSummary ? L10n.tr("Copied") : L10n.tr("Copy summary"),
                            symbol: "doc.on.doc",
                            done: copiedSummary
                        )
                    }
                    .buttonStyle(SoftButtonStyle())

                    if state.isOnDeviceIntelligenceAvailable {
                        Button {
                            state.summarizeRecording(recording.id)
                        } label: {
                            ToolIcon(symbol: "arrow.clockwise")
                        }
                        .buttonStyle(IconBlockButtonStyle())
                        .help(L10n.tr("Regenerate summary"))
                        .accessibilityLabel(L10n.tr("Regenerate summary"))
                        .disabled(state.summarizingRecordingID != nil)
                    }
                }

                if isSummaryExpanded {
                    if !summary.overview.isEmpty {
                        Text(summary.overview)
                            .bauspiel(Bauspiel.Typography.body)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    summaryList(title: L10n.tr("Decisions"), items: summary.decisions, symbol: "checkmark.seal")
                    summaryList(title: L10n.tr("Action items"), items: summary.actionItems, symbol: "checklist")
                    summaryList(title: L10n.tr("Open questions"), items: summary.openQuestions, symbol: "questionmark.circle")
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
                LabelText(title, role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Rectangle()
                            .fill(Bauspiel.Palette.ink)
                            .frame(width: 4, height: 4)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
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
                                ToolIcon(symbol: "play.fill", size: 20)
                                    .foregroundStyle(Bauspiel.Palette.onInk)
                                    .frame(width: 56, height: 56)
                                    .background(Bauspiel.Palette.ink, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("Play"))
                        }
                    }
                    .frame(maxWidth: 748)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
                            .strokeBorder(
                                contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.soft3,
                                lineWidth: Bauspiel.Line.contrastEdge
                            )
                    }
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
                HStack(spacing: (3 * Bauspiel.grid)) {
                    BlockProgress(fraction: progress)
                    Text(L10n.tr("Preparing the audio"))
                        .font(.detail.weight(.medium))
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                    Spacer(minLength: (3 * Bauspiel.grid))
                    Button(L10n.tr("Cancel")) { state.cancelAudioExport() }
                        .buttonStyle(SoftButtonStyle())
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
                    StateGlyphView(glyph: .attention, size: 16)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    Text(note)
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentBlock(padding: 14)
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
                    },
                    hasAudioForWordFix: state.recordingAudioURL(recording.id) != nil || player.videoPlayer != nil,
                    onPlayWordSlice: { utterance, wordIndex in
                        let raw = WordAudioSlice.estimateWordRange(
                            wordIndex: wordIndex,
                            in: utterance.text,
                            start: utterance.start,
                            end: utterance.end
                        )
                        let duration = player.duration > 0 ? player.duration : recording.duration
                        let slice = WordAudioSlice.range(start: raw.lowerBound, end: raw.upperBound, duration: duration)
                        player.playSlice(range: slice)
                    },
                    onFixWord: { utterance, wordIndex, spoken, written, replaceAll in
                        state.fixWordInRecording(
                            recordingID: recording.id,
                            utteranceID: utterance.id,
                            wordIndex: wordIndex,
                            spoken: spoken,
                            written: written,
                            replaceAll: replaceAll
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

/// The live recording: the voice sign and a line while nothing is said, then
/// the words as they arrive.
struct LiveRecordingDetail: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.liveTranscript.isEmpty {
                VStack(spacing: 10) {
                    StateGlyphView(glyph: state.meetingState == .paused ? .silent : .listening, size: 28)
                    Text(RecordingsPlaceholder.listening.detail)
                        .bauspiel(Bauspiel.Typography.words)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                }
                .padding((7 * Bauspiel.grid))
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
