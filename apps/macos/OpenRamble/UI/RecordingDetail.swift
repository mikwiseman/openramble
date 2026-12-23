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
    @State private var showFlaggedOnly = false
    @State private var showsNotesPane = false
    @FocusState private var titleIsFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 36)
                .padding(.top, 28)
                .padding(.bottom, 16)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            RecordingTransport(
                player: player, flags: state.momentFlags(for: recording.id), flagShortcut: state.momentFlagShortcut
            ) {
                _ = state.dropMomentFlag(at: player.currentTime, itemID: recording.id)
            }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 6)
                // The words fade out behind it, and none shows below it.
                .background {
                    LinearGradient(
                        stops: [
                            .init(color: Bauspiel.Palette.page.opacity(0), location: 0),
                            .init(color: Bauspiel.Palette.page, location: 0.5),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
        }
        .onAppear(perform: load)
        .onChange(of: recording.id) { left, _ in
            state.forgetPage(of: left)
            load()
        }
        .onDisappear { state.forgetPage(of: recording.id) }
        .onChange(of: state.pageStep(for: recording.id)) { _, step in
            switch step {
            case .made(let page): AccessibilityNotification.Announcement(page.lastPathComponent).post()
            case .failed(let why): AccessibilityNotification.Announcement(L10n.tr("The page was not made. %@", why)).post()
            case .making, nil: break
            }
        }
        // Held down it is still one press.
        .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
            guard !isRenaming, !titleIsFocused else { return .ignored }
            if press.phase == .down { player.toggle() }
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
                        MenuLabel(L10n.tr("Copy for AI agent"), symbol: "terminal")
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
                    prompt: Text(RecordingTime.moment(recording.startedAt))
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
                    Text(RecordingTime.title(of: recording))
                        .bauspiel(Bauspiel.Typography.wordsLarge, weight: .semibold)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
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

            // Beside the date where there is room, under it where there is not.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    facts.fixedSize()
                    Spacer(minLength: 16)
                    HStack(spacing: 8) { tools }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 12) {
                    facts
                    // Two lines rather than names without their ends.
                    WordFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) { tools }
                }
            }

            PageOutcome(state: state, id: recording.id)
        }
        .frame(maxWidth: 748, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var facts: some View {
        HStack(spacing: 8) {
            LabelText(RecordingsPlaceholder.kind(of: recording), role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            Text(RecordingTime.line(for: recording))
                .font(.detail)
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(Bauspiel.Palette.grey)
        }
    }

    @ViewBuilder
    private var tools: some View {
        Group {
            let flags = state.momentFlags(for: recording.id)
            if !flags.isEmpty {
                Button {
                    showFlaggedOnly.toggle()
                } label: {
                    ToolLabel(
                        L10n.tr("Flags (%@)", String(describing: flags.count)), symbol: "flag", done: showFlaggedOnly
                    )
                }
                .buttonStyle(SoftButtonStyle())
                .help(L10n.tr("Show only what was said near the flags"))
                .accessibilityAddTraits(showFlaggedOnly ? .isSelected : [])
                .contextMenu {
                    ForEach(flags) { flag in
                        Button(role: .destructive) {
                            state.removeMomentFlag(id: flag.id, from: recording.id)
                        } label: {
                            Text(verbatim: "\(flag.formattedTimestamp) · \(L10n.tr("Remove flag"))")
                        }
                    }
                }
            }

            if !state.meetingNotes(for: recording.id).isEmpty {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        showsNotesPane.toggle()
                    }
                } label: {
                    ToolLabel(L10n.tr("Notes"), symbol: "doc.text", done: showsNotesPane)
                }
                .buttonStyle(SoftButtonStyle())
                .accessibilityAddTraits(showsNotesPane ? .isSelected : [])
            }

            if state.diarizationModelState.isReady,
               !state.transcript(for: recording.id).isEmpty,
               state.recordingAudioURL(recording.id) != nil {
                if state.diarizingRecordingID == recording.id {
                    AtWork(L10n.tr("Identifying speakers"))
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
                    AtWork(L10n.tr("Summarizing"))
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

            if state.canMakePage(of: recording.id) {
                PageTool(state: state, id: recording.id)
            }
        }
    }

    /// Above the words and scrolled away with them: a long summary must not
    /// leave them no room.
    @ViewBuilder
    private var summaryCard: some View {
        if let summary = recording.summary {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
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
                    .accessibilityValue(isSummaryExpanded ? L10n.tr("On") : L10n.tr("Off"))

                    Spacer(minLength: 8)

                    Button {
                        guard state.copySummary(recording.id) else { return }
                        copiedSummary = true
                        AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .groupedCardSurface()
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
            parts.append(bytes.formatted(.byteCount(style: .file).locale(L10n.shared.language.locale)))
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
                    Spacer(minLength: (3 * Bauspiel.grid))
                    Button(L10n.tr("Cancel")) { state.cancelAudioExport() }
                        .buttonStyle(SoftButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .groupedCardSurface(cornerRadius: Bauspiel.Radius.block)
                .padding(.horizontal, 36)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.tr("Preparing the audio"))
                .accessibilityValue(L10n.tr("%@ percent", String(describing: Int(progress * 100))))
            }

            let utterances = state.transcript(for: recording.id)
            let again: (() -> Void)? = state.canTranscribeAgain(recording) ? { state.transcribeAgain(recording.id) } : nil
            let unfinished = utterances.isEmpty || isBeingTranscribed
                ? nil : RecordingsPlaceholder.unfinishedNote(for: recording.transcriptionState)

            let notes = [
                RecordingsPlaceholder.endNote(for: recording.endReason) ?? RecordingsPlaceholder.degradedNote(for: recording),
                unfinished,
            ].compactMap { $0 }
            if !notes.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StateGlyphView(glyph: .attention, size: 16)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    Text(notes.joined(separator: " "))
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if unfinished != nil, let again {
                        Spacer(minLength: 8)
                        Button(L10n.tr("Transcribe again"), action: again)
                            .buttonStyle(SoftButtonStyle())
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentBlock(padding: 14)
                .padding(.horizontal, 36)
            }

            let flags = state.momentFlags(for: recording.id)
            let displayedUtterances: [MeetingUtterance] = {
                guard showFlaggedOnly, !flags.isEmpty else { return utterances }
                let timeline = MomentFlagTimeline(flags: flags)
                var matchedIDs = Set<UUID>()
                for flag in flags {
                    if let hit = timeline.matchingUtterance(for: flag, in: utterances) {
                        matchedIDs.insert(hit.id)
                    }
                }
                return utterances.filter { matchedIDs.contains($0.id) }
            }()

            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    if !displayedUtterances.isEmpty {
                        TranscriptView(
                            utterances: displayedUtterances,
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
                            wordLanguages: { state.dictationLanguages },
                            onFixWord: { utterance, correction in
                                state.fixWordInRecording(
                                    recordingID: recording.id, utteranceID: utterance.id, correction
                                )
                            },
                            lead: recording.summary == nil ? nil : AnyView(summaryCard)
                        )
                    } else if showFlaggedOnly && !utterances.isEmpty {
                        VStack(spacing: 8) {
                            Text(L10n.tr("No words near these flags yet."))
                                .bauspiel(Bauspiel.Typography.body)
                                .foregroundStyle(Bauspiel.Palette.grey)
                            Button(L10n.tr("Show the whole transcript")) { showFlaggedOnly = false }
                                .buttonStyle(SoftButtonStyle())
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if player.failedToLoad && player.videoPlayer == nil {
                        RecordingsPlaceholderView(placeholder: .audioMissing)
                    } else {
                        RecordingsPlaceholderView(
                            placeholder: RecordingsPlaceholder.importing(recording.id, activity: state.importActivity)
                                ?? (state.transcribingRecordingID == recording.id
                                    ? .stillTranscribing
                                    : .transcript(for: recording.transcriptionState)),
                            again: again
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsNotesPane, !state.meetingNotes(for: recording.id).isEmpty {
                    Rectangle()
                        .fill(Bauspiel.Palette.divider)
                        .frame(width: 1)
                    notesPane
                        .frame(width: 292)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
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

    /// Notes written here before the notepad went away: to read, to copy and
    /// to jump to their moment.
    private var notesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LabelText(L10n.tr("Notes"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .padding(.bottom, 6)
                ForEach(state.meetingNotes(for: recording.id)) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let offset = note.offsetSeconds {
                            Button(MomentFlag.formatTimestamp(offset)) { player.seek(to: offset) }
                                .buttonStyle(.plain)
                                .font(.small.monospacedDigit())
                                .foregroundStyle(Bauspiel.Palette.secondary)
                        }
                        Text(note.text)
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .background(Bauspiel.Palette.card.opacity(0.45))
    }

    private var isBeingTranscribed: Bool {
        state.transcribingRecordingID == recording.id
            || RecordingsPlaceholder.importing(recording.id, activity: state.importActivity) != nil
    }

    private func load() {
        state.loadTranscript(recording.id)
        state.loadMeetingNotes(for: recording.id)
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

/// Makes a page of the recording, and then says in the same place where it is.
private struct PageTool: View {
    @ObservedObject var state: AppState
    let id: UUID

    var body: some View {
        Group {
            switch state.pageStep(for: id) {
            case nil:
                Button { state.makePage(of: id) } label: {
                    ToolLabel(L10n.tr("Make a page"), symbol: "square.and.arrow.up")
                }
                .buttonStyle(SoftButtonStyle())
                // One page at a time: a press while another is made did nothing.
                .disabled(state.recordingPage?.step == .making)
                .help(L10n.tr("One file with the words and the sound. It opens in any browser."))
            case .making:
                AtWork(L10n.tr("Making the page…"))
            case .made, .failed:
                EmptyView()
            }
        }
    }
}

/// Where the page is, or why there is none: a line of its own, so the name of
/// a file and a reason have room.
private struct PageOutcome: View {
    @ObservedObject var state: AppState
    let id: UUID

    var body: some View {
        Group {
            switch state.pageStep(for: id) {
            case nil, .making:
                EmptyView()
            case .made(let page):
                HStack(spacing: 8) {
                    SignView(sign: .done)
                    Text(verbatim: page.lastPathComponent)
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([page]) } label: {
                        LabelText(L10n.tr("Show in Finder"))
                    }
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
                }
            case .failed(let why):
                HStack(spacing: 8) {
                    SignView(sign: .need)
                    Text(L10n.tr("The page was not made. %@", why))
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { state.makePage(of: id) } label: { LabelText(L10n.tr("Retry")) }
                        .buttonStyle(SoftButtonStyle())
                        .fixedSize()
                }
            }
        }
    }
}

/// In place of a button, while what it started is going on.
private struct AtWork: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            WritingSign()
            LabelText(title)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        // In one line with the buttons beside it.
        .padding(.horizontal, Bauspiel.Size.quietPadding)
        .frame(minHeight: Bauspiel.Size.control)
        .accessibilityElement(children: .combine)
    }
}

/// The live recording: the voice sign and a line while nothing is said, then
/// the words as they arrive, with a flag for a moment to come back to.
struct LiveRecordingDetail: View {
    @ObservedObject var state: AppState
    @State private var reeds = ReedMotion(size: .stage)

    private var phase: ReedField.Phase {
        switch state.meetingState {
        case .starting, .recording: return .listening
        case .paused: return .paused
        case .stopping: return .writing
        case .idle: return .resting
        }
    }
    /// The field's part of the page: most of it until there are words to read.
    private var share: CGFloat { state.liveTranscript.isEmpty ? 0.6 : 0.3 }
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in page(height: place.size.height) }
    }

    private func page(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let live = state.liveRecording {
                let flags = state.momentFlags(for: live.id).count
                // The clock is in the bar below, beside pause and stop.
                Button {
                    _ = state.dropMomentFlag(at: state.liveDuration, itemID: live.id)
                } label: {
                    ToolLabel(
                        flags == 0 ? L10n.tr("Flag") : L10n.tr("Flag (%@)", String(describing: flags)),
                        symbol: "flag"
                    )
                }
                .buttonStyle(SoftButtonStyle())
                .help(RecordingTransport.flagHelp(state.momentFlagShortcut))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 8)
            }

            Group {
                if state.liveTranscript.isEmpty {
                    Text(RecordingsPlaceholder.listening.detail)
                        .bauspiel(Bauspiel.Typography.words)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                    .padding((4 * Bauspiel.grid))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Recording paused") : RecordingsPlaceholder.listening.title)
                    .accessibilityValue(RecordingsPlaceholder.listening.detail)
                } else {
                    TranscriptView(utterances: state.liveTranscript, followsLive: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            TranscriptStatusLine(state: state)
            // The wind is everybody who talks: you and the others.
            ReedsView(motion: reeds, phase: phase) { [state] in
                ReedField.loudness(peak: max(state.liveLevels.microphone, state.liveLevels.system))
            }
            .frame(height: height * share)
            // With the first words the field sinks to make room for them.
            .animation(still ? nil : .smooth(duration: 0.5), value: share)
        }
    }
}
