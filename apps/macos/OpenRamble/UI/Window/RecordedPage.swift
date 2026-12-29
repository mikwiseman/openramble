import AppKit
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// One recording: who said what, and over the foot of it what can be done with it.
struct RecordedPage: View {
    var state: AppState
    let window: WindowModel
    let recording: MeetingRecordingMetadata
    /// Read only by the small views that follow it, so a voice that plays does
    /// not draw this page again.
    let player: RecordingPlayer

    @State private var voice: SaidVoice?
    @State private var isRenaming = false
    @State private var place = TalkPlace()
    @State private var talks = Kept<Source, Talk>()
    @Environment(\.windowShape) private var shape

    /// What the words on the page are made of.
    private struct Source: Equatable {
        let said: [MeetingUtterance]
        let names: [String: String]
        let isImported: Bool
    }

    private var talk: Talk {
        let source = Source(
            said: state.transcript(for: recording.id), names: recording.speakerNames, isImported: recording.isImported
        )
        return talks.of(source) { Talk($0.said, speakerNames: $0.names, isImported: $0.isImported) }
    }

    private var hasSound: Bool { voice?.sound != nil || voice?.film != nil }

    var body: some View {
        let talk = talk
        let moments = state.momentFlags(for: recording.id)
        let notes = state.meetingNotes(for: recording.id)
        let isNote = Talk.isNote(recording, people: talk.people, letters: talk.letters, moments: moments.count)
        let tabs = RecordingTab.offered(
            hasWords: !talk.turns.isEmpty, hasSummary: recording.summary != nil,
            canSummarize: state.isOnDeviceIntelligenceAvailable && !isNote,
            moments: moments.count, hasNotes: !notes.isEmpty
        )
        let tab = tabs.contains(window.recordingTab) ? window.recordingTab : .said

        ScrollViewReader { reader in
            ScrollView {
                // An hour of talk is long. Its rows are made as they come
                // into sight.
                LazyVStack(alignment: .leading, spacing: 0) {
                    head(talk, isNote: isNote, tabs: tabs, tab: tab, moments: moments)
                        // A note has no name and stands close under its line, as a dictation does.
                        .padding(.bottom, isNote && tabs.isEmpty ? 15 : 32)
                    switch tab {
                    case .said:
                        words(talk, isNote: isNote)
                    case .summary:
                        RecordingSummary(state: state, recording: recording)
                            .padding(.leading, talk.side(isNote: isNote))
                    case .moments:
                        MomentRows(
                            moments: SaidMoment.all(moments, in: talk, speakerNames: recording.speakerNames),
                            side: talk.side(isNote: false), canHear: hasSound,
                            play: { player.play(from: $0) },
                            remove: { state.removeMomentFlag(id: $0, from: recording.id) }
                        )
                    case .notes:
                        NoteRows(notes: notes, side: talk.side(isNote: false), canHear: hasSound) { player.play(from: $0) }
                    }
                }
                .modifier(SaidColumnShape(shape: shape))
            }
            .modifier(FollowsTheVoice(player: player, talk: talk, isReading: tab == .said, place: place, reader: reader))
        }
        .dock {
            DockVoice(
                player: player, voice: voice, moments: moments,
                removeMoment: { state.removeMomentFlag(id: $0, from: recording.id) }
            )
            buttons(tab, talk)
        }
        .onAppear(perform: load)
        .onDisappear { state.forgetPage(of: recording.id) }
        .onChange(of: state.pageStep(for: recording.id)) { _, step in
            switch step {
            case let .made(page): AccessibilityNotification.Announcement(page.lastPathComponent).post()
            case let .failed(why): AccessibilityNotification.Announcement(L10n.tr("The page was not made. %@", why)).post()
            case .making, nil: break
            }
        }
        .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
            guard !isRenaming else { return .ignored }
            // Held down it is still one press.
            if press.phase == .down { player.toggle() }
            return .handled
        }
    }

    private func load() {
        state.loadTranscript(recording.id)
        state.loadMeetingNotes(for: recording.id)
        let sound = state.recordingAudioURL(recording.id)
        let film = recording.captureKind == .screen ? state.recordingVideoURL(recording.id) : nil
        voice = SaidVoice(
            id: recording.id, sound: sound, film: film, peaks: state.recordingPeaksURL(recording.id), seconds: recording.duration
        )
        player.load(id: recording.id, url: sound, videoURL: film)
    }

    // MARK: - Over the words

    @ViewBuilder
    private func head(
        _ talk: Talk, isNote: Bool, tabs: [RecordingTab], tab: RecordingTab, moments: [MomentFlag]
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                if !isNote || isRenaming {
                    RecordingName(recording: recording, isRenaming: $isRenaming) {
                        state.renameRecording(recording.id, title: $0)
                    }
                }
                RecordingLine(recording: recording, people: talk.people, isNote: isNote)
            }
            // Their buttons stand in a line of words.
            Group {
                RecordingWork(state: state, recording: recording)
                RecordingWarnings(state: state, recording: recording, hasWords: !talk.turns.isEmpty)
            }
            .environment(\.pillsLieFlat, true)
            if recording.captureKind == .screen { RecordingFilm(player: player) }
            if !tabs.isEmpty {
                TextTabs(
                    name: L10n.mac("Versions of this text"), options: tabs, choice: tab,
                    title: { $0.title(moments: moments.count) }, choose: { window.recordingTab = $0 }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func buttons(_ tab: RecordingTab, _ talk: Talk) -> some View {
        CopyPill { copy(tab, talk) }
            .disabled(tab == .said && talk.turns.isEmpty)
        Menu {
            RecordingShareItems(state: state, recording: recording, hasWords: !talk.turns.isEmpty, voice: voice)
        } label: {
            Text(L10n.mac("Share"))
        }
        .menuStyle(.button)
        .buttonStyle(.pill(.quiet))
        .menuIndicator(.hidden)
        .fixedSize()
        MoreMenu(kind: .quiet) { more(hasWords: !talk.turns.isEmpty) }
    }

    /// Copies what is on the page.
    private func copy(_ tab: RecordingTab, _ talk: Talk) -> Bool {
        switch tab {
        case .said: return state.copyTranscript(recording.id)
        case .summary where recording.summary != nil: return state.copySummary(recording.id)
        case .summary: return state.copyTranscript(recording.id)
        case .moments:
            let moments = SaidMoment.all(
                state.momentFlags(for: recording.id), in: talk, speakerNames: recording.speakerNames
            )
            return state.copyWords(moments.map(\.line).joined(separator: "\n"))
        case .notes:
            return state.copyWords(state.meetingNotes(for: recording.id).map(\.text).joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private func more(hasWords: Bool) -> some View {
        Button(L10n.tr("Rename…")) { isRenaming = true }
        Button(L10n.mac("Bookmark this moment")) { state.dropMomentFlag(at: player.currentTime, itemID: recording.id) }
            .disabled(!hasSound)
        if state.canTranscribeAgain(recording) {
            Button(L10n.tr("Transcribe again")) { state.transcribeAgain(recording.id) }
        }
        if state.isDiarizationModelAvailable {
            Button(tellApart) { state.diarizeRecording(recording.id) }
                .disabled(
                    !hasWords || voice?.sound == nil
                        || state.diarizingRecordingID != nil || state.recordingWaitingForVoices != nil
                        || state.areWordsComing(for: recording.id)
                )
        }
        if state.isOnDeviceIntelligenceAvailable {
            Button(recording.summary == nil ? L10n.mac("Make a summary") : L10n.tr("Make a new summary")) {
                state.summarizeRecording(recording.id)
                window.recordingTab = .summary
            }
            .disabled(!hasWords || state.summarizingRecordingID != nil)
        }
        Divider()
        Button(L10n.tr("Show in Finder")) { state.revealRecording(recording.id) }
        // What it is, for a person who looks for a file or for a fault.
        Text(details)
        Divider()
        Button(L10n.tr("Move to Trash"), role: .destructive) {
            window.delete([recording.id], in: state, player: player)
        }
    }

    /// Whoever hasn't got yet what it takes sees the download and its size before the click.
    private var tellApart: String {
        let name = L10n.mac("Show who said what")
        guard !state.diarizationModelState.isReady else { return name }
        return "\(name) (\(L10n.mac("Download · %@ MB", String(state.diarizationModelMegabytes))))"
    }

    private var details: String {
        var parts = [RecordingsPlaceholder.kind(of: recording)]
        if let transport = recording.systemAudio.outputTransport, recording.isMeeting {
            parts.append(L10n.tr("the others through %@", transport))
        }
        if let bytes = state.recordingBytes(recording.id) {
            parts.append(bytes.formatted(.byteCount(style: .file).locale(L10n.shared.language.locale)))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - The words

    @ViewBuilder
    private func words(_ talk: Talk, isNote: Bool) -> some View {
        if talk.turns.isEmpty {
            NoWordsYet(state: state, recording: recording, isGone: voice != nil && !hasSound)
        } else {
            let role = isNote ? (talk.letters <= 140 ? WindowType.words : WindowType.wordsLong) : TalkRow.role
            let actions = actions
            let side = talk.side(isNote: isNote)
            let first = talk.turns.first?.id
            ForEach(talk.turns) { turn in
                TalkRow(
                    turn: turn, role: role, side: side, hasNames: talk.names > 0, isTop: turn.id == first,
                    place: place, actions: actions
                )
            }
        }
    }

    private var actions: TalkActions {
        TalkActions(
            canHear: hasSound,
            play: { player.play(from: $0) },
            words: wordActions,
            canRemember: { recording.speakerEmbeddings[$0] != nil },
            name: { speaker, name, isRemembered in
                state.renameSpeaker(
                    recordingID: recording.id, speakerID: speaker, to: name, saveAsVoiceprint: isRemembered
                )
            }
        )
    }

    private func wordActions(_ said: MeetingUtterance) -> WordActions {
        WordActions(
            whole: {
                state.transcript(for: recording.id).filter { !$0.isFailed }.map(\.text).joined(separator: "\n")
            },
            canHear: hasSound,
            hear: { player.play(from: Self.span(of: $0, in: said).lowerBound) },
            replay: { word in
                let span = Self.span(of: word, in: said)
                player.playSlice(range: WordAudioSlice.range(
                    start: span.lowerBound, end: span.upperBound,
                    duration: player.duration > 0 ? player.duration : recording.duration
                ))
            },
            languages: { state.dictationLanguages },
            canFix: { !state.areWordsComing(for: recording.id) },
            fix: { state.fixWordInRecording(recordingID: recording.id, utteranceID: said.id, $0) }
        )
    }

    /// A recording keeps the times of its sentences. A word has its share of
    /// one.
    private static func span(of word: Int, in said: MeetingUtterance) -> Range<TimeInterval> {
        WordAudioSlice.estimateWordRange(wordIndex: word, in: said.text, start: said.start, end: said.end)
    }
}

/// When, how long and who. Apart from the page, so the date is written once.
private struct RecordingLine: View {
    let recording: MeetingRecordingMetadata
    let people: Int?
    let isNote: Bool

    var body: some View {
        Text(SaidLine.recording(recording, people: people, isNote: isNote))
            .written(WindowType.small, Bauspiel.Palette.secondary)
    }
}

/// The name of a recording. A click writes another one in its place.
private struct RecordingName: View {
    let recording: MeetingRecordingMetadata
    @Binding var isRenaming: Bool
    let rename: (String) -> Void
    @State private var draft = NameDraft()
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    /// The keyboard is on the name, and not in the field for it.
    @FocusState private var isReached: Bool

    var body: some View {
        if isRenaming {
            TextField(
                L10n.tr("Recording name"), text: $draft.text, prompt: Text(RecordingTime.moment(recording.startedAt))
            )
            .textFieldStyle(.plain)
            .written(WindowType.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focused($isFocused)
            .onSubmit { isRenaming = false }
            .onExitCommand {
                draft = NameDraft(recording.title)
                isRenaming = false
            }
            .onAppear {
                draft = NameDraft(recording.title)
                // A field takes the caret only once it is in the window. Asked
                // before, macOS 26 gives it to the search field.
                DispatchQueue.main.async { isFocused = true }
            }
            .onChange(of: isFocused) { if !isFocused { isRenaming = false } }
            // However it ends, the name is kept once.
            .onDisappear { if let name = draft.written { rename(name) } }
        } else {
            Button { isRenaming = true } label: {
                Text(RecordingTime.title(of: recording))
                    .written(WindowType.title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .bottom) {
                        if isHovered || isReached { Rectangle().fill(Bauspiel.Palette.edge).frame(height: 2) }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($isReached)
            .modifier(FocusRing(shape: .rect(cornerRadius: 6), isShown: isReached))
            .onHover { isHovered = $0 }
            .help(L10n.tr("Rename…"))
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(L10n.tr("Rename…"))
        }
    }
}

/// What a recording can be handed on as.
private struct RecordingShareItems: View {
    var state: AppState
    let recording: MeetingRecordingMetadata
    let hasWords: Bool
    let voice: SaidVoice?

    var body: some View {
        Button(L10n.mac("Web page with words and sound")) { state.makePage(of: recording.id) }
            // One page is made at a time.
            .disabled(!state.canMakePage(of: recording.id) || state.recordingPage?.step == .making)
        Button(L10n.tr("Words")) { save("md", as: UTType(filenameExtension: "md") ?? .plainText, state.exportTranscript) }
            .disabled(!hasWords)
        Button(L10n.mac("Sound")) { save("m4a", as: .mpeg4Audio, state.exportAudio) }
            .disabled(voice?.sound == nil || state.audioExportProgress != nil)
        if recording.captureKind == .screen {
            Button(L10n.mac("Video")) { save("mp4", as: .mpeg4Movie, state.exportVideo) }
                .disabled(voice?.film == nil)
        }
        Button(L10n.mac("For an AI app")) { state.copyForAgent(recording.id) }
            .disabled(!hasWords)
            .help(L10n.tr("Copy for an AI app"))
        if hasWords, let words = state.transcriptMarkdown(recording.id) {
            Divider()
            ShareLink(item: words) { Text(L10n.tr("Share…")) }
        }
    }

    private func save(_ ending: String, as type: UTType, _ export: (UUID, URL) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(state.exportName(recording.id)).\(ending)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(recording.id, url)
    }
}
