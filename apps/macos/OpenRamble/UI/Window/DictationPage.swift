import Combine
import DictationCore
import SwiftUI

/// One dictation: the words above, the voice below.
struct DictationPage: View {
    var state: AppState
    let window: WindowModel
    let entry: HistoryEntry
    /// Read only by the small views that follow it, so a voice that plays does
    /// not draw this page again.
    let player: RecordingPlayer

    @State private var voice: SaidVoice?
    @State private var translating: TranslationRequest?
    @State private var microphones = Microphones()
    #if RAMBLE_CLEANUP_TRIAL
    @State private var cleanup: CleanupReview?
    #endif
    @Environment(\.windowShape) private var shape

    private var shaped: ShapeRecipe? { state.shapedRambles[entry.id]?.recipe }
    /// A short dictation has its other shapes in the menu.
    private var hasTabs: Bool { shaped != nil || SaidTab.isLong(entry.text) }

    var body: some View {
        PageWithFoot(foot: WindowSize.line + shape.lift) {
            SaidColumn(spacing: 20) {
                DictationLine(entry: entry)
                if entry.isHeldForReview, !entry.text.isEmpty {
                    SaidWarning(text: DraftHoldRule.noticeMessage(for: entry.holdReason ?? .bystanderSuspect))
                }
                if !entry.text.isEmpty {
                    ShapeTabs(state: state, entry: entry, isTranslating: translating != nil, translate: translate)
                }
                words
                if entry.text.isEmpty, microphones.isLow, let level = microphones.level {
                    LowMicrophone(microphones: microphones, level: level)
                }
                if let problem = state.shapeProblem, problem.entryID == entry.id {
                    SaidWarning(text: problem.message)
                }
                actions
                if let translation = state.translations[entry.id], !translation.text.isEmpty {
                    TranslatedWords(state: state, translation: translation)
                }
            }
        } bottom: {
            if let voice { VoiceFoot(player: player, voice: voice) }
        }
        .watches(microphones, of: state)
        #if RAMBLE_CLEANUP_TRIAL
        .sheet(item: $cleanup) { review in
            if cleanupIsCurrent {
                CleanupSheet(review: review) {
                    review.copy(
                        ifCurrent: cleanupEntry,
                        covered: state.coverHistoryText,
                        shaped: shaped != nil,
                        write: state.copyWords
                    )
                }
            }
        }
        .onChange(of: cleanupIsCurrent) { _, current in if !current { cleanup = nil } }
        #endif
        .modifier(TranslatesHere(
            request: $translating,
            done: { state.recordTranslatedText($0, in: $1, for: entry.id) },
            failed: { state.translateHistoryEntry(entry) }
        ))
        .onAppear(perform: load)
        // The same dictation with another sound: it was continued.
        .onChange(of: entry.audioFileName) { load() }
        .onChange(of: state.shapeProblem) { _, problem in
            guard let problem, problem.entryID == entry.id else { return }
            AccessibilityNotification.Announcement(problem.message).post()
        }
        .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
            // Held down it is still one press.
            if press.phase == .down { player.toggle() }
            return .handled
        }
    }

    @ViewBuilder
    private var words: some View {
        if entry.text.isEmpty {
            Text(entry.wordlessTitle)
                .written(WindowType.said(entry.wordlessTitle), Bauspiel.Palette.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if shaped != nil {
            ShapedText(text: state.activeText(for: entry), role: WindowType.wordsLong)
        } else {
            HeardWords(state: state, entry: entry, player: player, canHear: voice?.sound != nil)
        }
    }

    private var actions: some View {
        FlowRow {
            if !entry.text.isEmpty {
                CopyPill { state.copyHistoryEntry(entry) }
                if state.canContinueHistoryEntry(entry) {
                    Button(L10n.tr("Continue")) { state.beginContinueLastTake(entry: entry) }
                        .buttonStyle(.pill)
                        .disabled(state.dictationState != .idle)
                        .help(L10n.tr("Add to this dictation by speaking"))
                }
            } else if voice?.sound != nil {
                Button(Self.retryActionTitle(for: entry)) {
                    state.retranscribeHistoryEntry(entry, withoutVoiceLock: Self.retranscribesWithoutLock(entry))
                }
                .buttonStyle(.pill)
                .disabled(state.isRetranscribing || state.dictationState != .idle)
            }
            MoreMenu { more }
            if !hasTabs, translating != nil || state.shapingEntryID == entry.id {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: WindowSize.pill)
                    .accessibilityLabel(translating != nil ? L10n.tr("Translate") : L10n.tr("Shape"))
            }
        }
    }

    @ViewBuilder
    private var more: some View {
        let hasSound = voice?.sound != nil
        Button(entry.isKept ? L10n.tr("Unpin") : L10n.tr("Pin")) {
            state.setHistoryEntryKept(!entry.isKept, for: entry)
        }
        Button(Self.retryActionTitle(for: entry)) {
            state.retranscribeHistoryEntry(
                entry,
                withoutVoiceLock: Self.retranscribesWithoutLock(entry)
            )
        }
            // While it is continued its words are on their way.
            .disabled(state.isRetranscribing || !hasSound || state.dictationState != .idle)
        if !entry.text.isEmpty {
            if !hasTabs {
                Menu(L10n.tr("Shape")) { ShapeItems(state: state, entry: entry) }
                    .disabled(state.shapingEntryID != nil)
                Menu(L10n.tr("Translate")) { TranslateItems(translate: translate) }
            }
            #if RAMBLE_CLEANUP_TRIAL
            if CleanupReview.available(entry, covered: state.coverHistoryText, shaped: shaped != nil) {
                Button(CleanupWords().menu) {
                    if let latest = cleanupEntry {
                        cleanup = CleanupReview(latest, covered: state.coverHistoryText, shaped: shaped != nil)
                    }
                }
            }
            #endif
            ShareLink(item: state.activeText(for: entry)) { Text(L10n.tr("Share…")) }
        }
        Button(L10n.tr("Show in Finder")) { state.revealHistoryAudio(of: entry) }
            .disabled(!hasSound)
        Divider()
        Button(L10n.tr("Delete"), role: .destructive) {
            window.delete([entry.id], in: state, player: player)
        }
    }

    #if RAMBLE_CLEANUP_TRIAL
    private var cleanupEntry: HistoryEntry? {
        guard window.page.open == entry.id else { return nil }
        return state.history.first { $0.id == entry.id }
    }

    private var cleanupIsCurrent: Bool {
        cleanup?.matches(cleanupEntry, covered: state.coverHistoryText, shaped: shaped != nil) ?? true
    }

    #endif
    static func retranscribesWithoutLock(_ entry: HistoryEntry) -> Bool {
        entry.text.isEmpty && entry.voiceLockDeviceKey != nil
    }

    static func retryActionTitle(for entry: HistoryEntry) -> String {
        retranscribesWithoutLock(entry) ? L10n.tr("Read again without the Lock") : L10n.tr("Transcribe again")
    }

    private func load() {
        let sound = state.historyAudioURL(for: entry)
        voice = SaidVoice(id: entry.id, sound: sound, seconds: entry.durationSeconds ?? 0)
        player.load(id: entry.id, url: sound)
    }

    private func translate(into language: OfflineTranslationLanguage) {
        state.translateTargetLanguage = language.code
        if TranslatesHere.isThere {
            translating = TranslationRequest(text: state.activeText(for: entry), language: language.code)
        } else {
            // It says why this Mac cannot.
            state.translateHistoryEntry(entry)
        }
    }
}

/// When, how long and where. Apart from the page, so the date is written once
/// and not with every change of it.
private struct DictationLine: View {
    let entry: HistoryEntry

    var body: some View {
        Text(SaidLine.dictation(entry)).written(WindowType.small, Bauspiel.Palette.secondary)
    }
}

/// The words of a dictation. They follow its voice, and only they are drawn
/// again while it plays.
private struct HeardWords: View {
    var state: AppState
    let entry: HistoryEntry
    let player: RecordingPlayer
    let canHear: Bool

    /// What the times of the words depend on.
    private struct Times: Equatable {
        let text: String
        let canHear: Bool
    }

    @State private var clock: WordClock?
    @State private var heard: Int?

    var body: some View {
        SaidWords(
            text: entry.text,
            role: WindowType.said(entry.text),
            heard: heard,
            actions: WordActions(
                whole: { entry.text },
                canHear: canHear,
                hear: { word in
                    if let start = clock?.start(of: word) { player.play(from: start) }
                },
                replay: { word in
                    if let slice = clock?.slice(of: word, duration: player.duration) { player.playSlice(range: slice) }
                },
                languages: { state.dictationLanguages + [entry.language].compactMap { $0 } },
                canFix: { !state.isRetranscribing },
                fix: { state.fixWordInHistory(entry: entry, $0) }
            ),
            isPage: true
        )
        .task(id: Times(text: entry.text, canHear: canHear)) {
            // Who goes down the list with the arrow keys reads no times.
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { readTimes() }
        }
        .onReceive(player.$currentTime.combineLatest(player.$duration, player.$isPlaying)) { position, length, isPlaying in
            let isUnderWay = VoicePlace.heard(position, of: length, isPlaying: isPlaying) != nil
            let next = isUnderWay ? clock?.heard(at: position) : nil
            if next != heard { heard = next }
        }
    }

    private func readTimes() {
        clock = WordClock(
            text: entry.text, stored: state.historyWords(for: entry) ?? [],
            duration: entry.durationSeconds ?? player.duration
        )
    }
}

/// The words in another language, under the ones that were said.
private struct TranslatedWords: View {
    var state: AppState
    let translation: AppState.Translation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Hairline()
            Text(OfflineTranslationLanguage(code: translation.language).displayName)
                .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            Text(translation.text)
                .written(WindowType.said(translation.text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, translation.text.runsRightToLeft ? .rightToLeft : .leftToRight)
            CopyPill(kind: .soft) { state.copyWords(translation.text) }
        }
    }
}

// MARK: - What both pages of the voice are made of

/// The column of words over the voice.
struct SaidColumn<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.windowShape) private var shape

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing, content: content)
                .modifier(SaidColumnShape(shape: shape))
        }
        .overlay(alignment: .bottom) { SheetFade(edge: .bottom) }
    }
}

struct SaidColumnShape: ViewModifier {
    let shape: WindowShape

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, shape.side)
            .padding(.top, shape.top)
            .padding(.bottom, 32)
    }
}

/// Copy, and for a second it says that it did.
struct CopyPill: View {
    var kind = PillButtonStyle.Kind.ink
    /// Whether the words are on the clipboard now.
    let copy: () -> Bool
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button(isCopied ? L10n.tr("Copied") : L10n.tr("Copy")) {
            guard copy() else { return }
            isCopied = true
            copies += 1
            AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
        }
        .buttonStyle(.pill(kind))
        .task(id: copies) {
            guard isCopied else { return }
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            if !Task.isCancelled { isCopied = false }
        }
    }
}

/// One sentence about something that went wrong, with the sign that asks for a
/// look.
struct SaidWarning: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateGlyphView(glyph: .attention, size: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(text)
                .written(WindowType.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
