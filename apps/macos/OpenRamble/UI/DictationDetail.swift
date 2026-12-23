import AVFoundation
import DictationCore
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// The selected sentence is the focus. Copy stays beside it at any
/// length. Playback and recognition require the original audio.
struct DictationDetail: View {
    @ObservedObject var state: AppState
    let entry: HistoryEntry
    @ObservedObject var player: HistoryAudioPlayer
    @State private var translationTrigger = UUID()
    @State private var isTranslationActive = false
    @State private var copiedTranslation = false

    private var isPlaying: Bool { player.playingID == entry.id }
    private var activeRecipe: ShapeRecipe? { state.shapedRambles[entry.id]?.recipe }
    private var displayedText: String { state.activeText(for: entry) }
    private var readingRole: Bauspiel.Typography.Role {
        if displayedText.count <= 140 { return Bauspiel.Typography.wordsLarge }
        if displayedText.count <= 600 { return Bauspiel.Typography.words }
        return Bauspiel.Typography.wordsSmall
    }

    private var metadataLine: String {
        var parts = [
            entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale)),
        ]
        if let seconds = entry.durationSeconds, seconds >= 1 {
            parts.append(RecordingTime.brief(seconds.rounded()))
        }
        if let appName = entry.appName, !appName.isEmpty {
            parts.append(appName)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(metadataLine)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.secondary)

                if entry.text.isEmpty {
                    Text(entry.wordlessTitle)
                        .bauspiel(readingRole)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if activeRecipe != nil {
                    ShapedText(text: displayedText, role: readingRole)
                } else {
                    ClickableWordText(
                        text: entry.text,
                        role: readingRole,
                        occurrenceSource: entry.text,
                        hasAudio: state.historyAudioURL(for: entry) != nil,
                        languages: { state.dictationLanguages + [entry.language].compactMap { $0 } },
                        onPlaySlice: { wordIndex in
                            playWordSlice(wordIndex: wordIndex)
                        },
                        onCommit: { state.fixWordInHistory(entry: entry, $0) }
                    )
                }

                if let problem = state.shapeProblem, problem.entryID == entry.id {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StateGlyphView(glyph: .attention, size: 16)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        Text(problem.message)
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }

                if let translation = state.translations[entry.id], !translation.text.isEmpty {
                    translatedCard(translation)
                }

                BlockDivider(inset: 0)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        playback.fixedSize()
                        Spacer(minLength: 0)
                        detailActions.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        playback
                        detailActions
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { player.stopIfPlaying(entry.id) }
        .onChange(of: state.shapeProblem?.message) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
        .modifier(
            OfflineTranslationBridgeModifier(
                trigger: translationTrigger,
                isActive: $isTranslationActive,
                sourceText: displayedText,
                targetLanguageCode: state.translateTargetLanguage,
                onTranslated: { translated in
                    state.recordTranslatedText(translated, in: state.translateTargetLanguage, for: entry.id)
                },
                onUnavailable: {
                    state.translateHistoryEntry(entry)
                }
            )
        )
    }

    /// Every way to change how a dictation reads. The words as they were said
    /// stay underneath and are one click away.
    private var shapeMenu: some View {
        Menu {
            if activeRecipe != nil {
                Button(L10n.tr("Original")) { state.shapeHistoryEntry(entry, recipe: nil) }
                Divider()
            }
            ForEach(ShapeRecipe.offered(withLanguageModel: state.isOnDeviceIntelligenceAvailable), id: \.recipeID) { recipe in
                Button(recipe.title) { state.shapeHistoryEntry(entry, recipe: recipe) }
            }
            Divider()
            Menu(L10n.tr("Translate")) {
                ForEach(OfflineTranslationLanguage.supported) { language in
                    Button(language.displayName) {
                        state.translateTargetLanguage = language.code
                        triggerOfflineTranslation()
                    }
                }
            }
        } label: {
            ToolLabel(activeRecipe?.title ?? L10n.tr("Shape"), symbol: "text.alignleft")
        }
        .menuStyle(.button)
        .buttonStyle(SoftButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.shapingEntryID != nil)
        .overlay {
            if state.shapingEntryID == entry.id { ProgressView().controlSize(.small) }
        }
    }

    private func translatedCard(_ translation: AppState.Translation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LabelText(
                    OfflineTranslationLanguage(code: translation.language).displayName,
                    role: Bauspiel.Typography.smallLabel
                )
                .foregroundStyle(Bauspiel.Palette.secondary)
                Spacer()
                Button {
                    guard state.copyWords(translation.text) else { return }
                    copiedTranslation = true
                    AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedTranslation = false
                    }
                } label: {
                    ToolLabel(
                        copiedTranslation ? L10n.tr("Copied") : L10n.tr("Copy"),
                        symbol: "doc.on.doc",
                        done: copiedTranslation
                    )
                }
                .buttonStyle(QuietButtonStyle())
            }
            Text(translation.text)
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 14)
    }

    private var detailActions: some View {
        HStack(spacing: 8) {
            if !entry.text.isEmpty, state.canContinueHistoryEntry(entry) {
                Button {
                    state.beginContinueLastTake(entry: entry)
                } label: {
                    ToolLabel(L10n.tr("Continue"), symbol: "plus.app")
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(state.dictationState != .idle)
                .help(L10n.tr("Add to this dictation by speaking"))
            }

            if !entry.text.isEmpty { shapeMenu }

            keepButton
        }
    }

    private func triggerOfflineTranslation() {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            isTranslationActive = true
            translationTrigger = UUID()
            return
        }
        #endif
        state.translateHistoryEntry(entry)
    }

    private func playWordSlice(wordIndex: Int) {
        guard let audioURL = state.historyAudioURL(for: entry) else { return }
        let duration = entry.durationSeconds ?? DictationHistoryStore.wavDurationSeconds(at: audioURL)
        let range: Range<TimeInterval>
        if let stored = state.historyWords(for: entry), !stored.isEmpty {
            let tokens = WordFix.tokens(in: entry.text)
            let target = tokens.indices.contains(wordIndex)
                ? WordFix.stripPunctuation(tokens[wordIndex].text).core.lowercased()
                : ""
            let match = (!target.isEmpty ? stored.first(where: { WordFix.stripPunctuation($0.text).core.lowercased() == target }) : nil)
                ?? stored[min(max(wordIndex, 0), stored.count - 1)]
            range = WordAudioSlice.range(start: match.start, end: match.end, duration: duration)
        } else {
            let raw = WordAudioSlice.estimateWordRange(
                wordIndex: wordIndex,
                in: entry.text,
                start: 0,
                end: duration ?? 1
            )
            range = WordAudioSlice.range(start: raw.lowerBound, end: raw.upperBound, duration: duration)
        }
        player.playSlice(entry.id, url: audioURL, range: range)
    }

    @ViewBuilder
    private var playback: some View {
        if let audioURL = state.historyAudioURL(for: entry), player.unreadableID != entry.id {
            HStack(spacing: 8) {
                Button {
                    player.toggle(entry.id, url: audioURL)
                } label: {
                    if isPlaying {
                        SignView(sign: .stop, size: 12, ink: Bauspiel.Palette.ink)
                    } else {
                        ToolIcon(symbol: "play.fill")
                    }
                }
                .buttonStyle(IconBlockButtonStyle())
                .help(isPlaying ? L10n.tr("Stop playback") : L10n.tr("Play this audio"))
                .accessibilityLabel(isPlaying ? L10n.tr("Stop playback") : L10n.tr("Play this audio"))

                Button(L10n.tr("Transcribe again")) { state.retranscribeHistoryEntry(entry) }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(state.isRetranscribing)
                    .help(L10n.tr("Transcribe this audio again"))
            }
        } else {
            Text(L10n.mac("Audio unavailable"))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.caption)
        }
    }

    private var keepButton: some View {
        let detail = L10n.mac("Your dictations live in history, next to your recordings. Kept ones stay past the limit.")
        return Button {
            state.setHistoryEntryKept(!entry.isKept, for: entry)
        } label: {
            ToolLabel(entry.isKept ? L10n.tr("Pinned") : L10n.tr("Pin"), symbol: "tray", done: entry.isKept)
        }
        .buttonStyle(SoftButtonStyle())
        .help(detail)
        .accessibilityLabel(entry.isKept ? L10n.tr("Pinned. Unpin") : L10n.tr("Pin this dictation"))
        .accessibilityHint(detail)
    }
}

private extension ShapeRecipe {
    var title: String {
        switch self {
        case .bullets: L10n.tr("Bullets")
        case .actionItems: L10n.tr("Tasks")
        case .spec: L10n.tr("Spec")
        case .email: L10n.tr("Email")
        case .post: L10n.tr("Post")
        case .shorten: L10n.tr("Shorten")
        case .custom: L10n.tr("Shape")
        }
    }
}

/// The waiting take, pinned to the top of the history detail pane.
struct WaitingTakePin: View {
    @ObservedObject var state: AppState
    let waiting: WaitingWords

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StateGlyphView(glyph: waiting.glyph, size: 16)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(waiting.reason(key: state.hotkey.shortTitle))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Text(waiting.words)
                .bauspiel(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .center, spacing: (3 * Bauspiel.grid)) {
                if let note = waiting.note ?? waiting.lastingFix {
                    Text(note)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(waiting.isKeptNowhereElse ? Bauspiel.Palette.danger : Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: (3 * Bauspiel.grid))
                if waiting.isCopied {
                    Button(L10n.tr("Dismiss")) { state.keepWaitingWordsForLater() }
                        .buttonStyle(QuietButtonStyle())
                    Button(L10n.tr("Copy")) { state.copyLastDictation() }
                        .buttonStyle(QuietButtonStyle())
                } else {
                    if waiting.canKeepForLater {
                        Button(L10n.tr("Not now")) { state.keepWaitingWordsForLater() }
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityHint(L10n.mac("Keeps the words in Ramble"))
                    }
                    Button(L10n.tr("Copy")) { state.copyLastDictation() }
                        .buttonStyle(InkButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(waiting.isCopied ? L10n.tr("Copied") : L10n.tr("Your last dictation was not pasted."))
    }
}

/// Audio kept after an interrupted dictation: a soft block with the
/// needs-you sign on top of the sidebar.
struct UnfinishedDictationsNote: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                StateGlyphView(glyph: .attention, size: 16)
                Text(state.recordingRecoveryStorageFaulted
                    ? L10n.tr("Keeping interrupted recordings is switched off")
                    : L10n.tr("Unfinished dictations: %@", String(describing: state.recoveredRecordingCount)))
                    .font(.detail.weight(.semibold))
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(state.recordingRecoveryStorageFaulted
                ? L10n.tr("The app could not record what is safe to delete, so it stops rather than guess about your voice data.")
                : L10n.tr("Their audio was kept so nothing was lost. It is deleted within seven days."))
                .font(.small)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
            Button { state.revealRecoveredRecordings() } label: {
                Text(LabelCase.text(L10n.tr("Show in Finder"))).textCase(nil)
            }
                .buttonStyle(SoftButtonStyle())
                .accessibilityHint(L10n.tr("Opens the folder holding the kept audio"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 12)
        .accessibilityElement(children: .contain)
    }
}

@MainActor
final class HistoryAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: UUID?
    /// The dictation whose sound did not open: the page says so instead of a
    /// button that does nothing.
    @Published private(set) var unreadableID: UUID?
    private var player: AVAudioPlayer?
    private var sliceStopTask: Task<Void, Never>?

    func toggle(_ id: UUID, url: URL) {
        if playingID == id {
            stop()
            return
        }
        stop()
        guard let created = open(url, of: id) else { return }
        created.delegate = self
        player = created
        playingID = id
        created.play()
    }

    /// Plays a bounded slice (e.g. ~0.6s padded around a clicked word) and stops cleanly.
    func playSlice(_ id: UUID, url: URL, range: Range<TimeInterval>) {
        stop()
        guard let created = open(url, of: id) else { return }
        let maxEnd = created.duration > 0 ? created.duration : range.upperBound
        let start = max(0, min(maxEnd, range.lowerBound))
        let end = max(start, min(maxEnd, range.upperBound))
        let span = max(0.1, end - start)
        created.delegate = self
        created.currentTime = start
        player = created
        playingID = id
        created.play()
        sliceStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((span * 1_000).rounded(.up))))
            guard !Task.isCancelled, let self, self.playingID == id else { return }
            self.stop()
        }
    }

    /// Plays from `offset` seconds onward (used by Ask My Rambles `[mm:ss]` citations).
    func playFrom(_ id: UUID, url: URL, offset: TimeInterval) {
        stop()
        guard let created = open(url, of: id) else { return }
        let clamped = max(0, min(created.duration, offset))
        created.delegate = self
        created.currentTime = clamped
        player = created
        playingID = id
        created.play()
    }

    private func open(_ url: URL, of id: UUID) -> AVAudioPlayer? {
        let opened = try? AVAudioPlayer(contentsOf: url)
        unreadableID = opened == nil ? id : nil
        return opened
    }

    func stop() {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        player?.stop()
        player = nil
        playingID = nil
    }

    func stopIfPlaying(_ id: UUID) {
        guard playingID == id else { return }
        stop()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor [weak self] in self?.stop() }
    }
}

/// Bridges macOS 15+ strictly on-device `Translation` framework without ever making network calls.
private struct OfflineTranslationBridgeModifier: ViewModifier {
    let trigger: UUID
    @Binding var isActive: Bool
    let sourceText: String
    let targetLanguageCode: String
    let onTranslated: @MainActor (String) -> Void
    let onUnavailable: @MainActor () -> Void

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(
                MacOS15TranslationBridge(
                    trigger: trigger,
                    isActive: $isActive,
                    sourceText: sourceText,
                    targetLanguageCode: targetLanguageCode,
                    onTranslated: onTranslated,
                    onUnavailable: onUnavailable
                )
            )
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct SendableTranslationSession: @unchecked Sendable {
    let session: TranslationSession

    nonisolated func translateText(_ text: String) async throws -> String {
        try await session.translate(text).targetText
    }
}

@available(macOS 15.0, *)
private struct MacOS15TranslationBridge: ViewModifier {
    let trigger: UUID
    @Binding var isActive: Bool
    let sourceText: String
    let targetLanguageCode: String
    let onTranslated: @MainActor (String) -> Void
    let onUnavailable: @MainActor () -> Void
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: trigger) { _, _ in
                guard isActive else { return }
                let target = Locale.Language(identifier: targetLanguageCode)
                configuration = TranslationSession.Configuration(source: nil, target: target)
            }
            .translationTask(configuration) { session in
                let trimmed = await MainActor.run {
                    sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !trimmed.isEmpty else {
                    await MainActor.run {
                        isActive = false
                        configuration = nil
                    }
                    return
                }
                let box = SendableTranslationSession(session: session)
                do {
                    let translated = try await box.translateText(trimmed)
                    await MainActor.run {
                        isActive = false
                        configuration = nil
                        onTranslated(translated)
                    }
                } catch {
                    await MainActor.run {
                        isActive = false
                        configuration = nil
                        onUnavailable()
                    }
                }
            }
    }
}
#endif
