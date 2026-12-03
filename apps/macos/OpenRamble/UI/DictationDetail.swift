import AVFoundation
import DictationCore
import SwiftUI

/// One dictation: when, the words in the system face, and the soft blocks
/// that act on it.
struct DictationDetail: View {
    @ObservedObject var state: AppState
    let entry: HistoryEntry
    @ObservedObject var player: HistoryAudioPlayer

    @State private var copied = false

    private var audioURL: URL? { state.historyAudioURL(for: entry) }
    private var isPlaying: Bool { player.playingID == entry.id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6 * Bauspiel.grid) {
                HStack(spacing: 6) {
                    Text(entry.date.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: L10n.shared.language.locale)))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    if entry.isKept {
                        ToolIcon(symbol: "tray", size: 12)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                }

                // What was said, in the system face: the person's words.
                if entry.text.isEmpty {
                    Text(L10n.tr("Nothing recognized"))
                        .bauspiel(Bauspiel.Typography.wordsLarge)
                        .foregroundStyle(Bauspiel.Palette.grey)
                } else {
                    Text(entry.text)
                        .bauspiel(Bauspiel.Typography.wordsLarge)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Bauspiel.Size.buttonGap) {
                    if let audioURL {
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
                        .help(isPlaying ? L10n.tr("Stop playback") : L10n.tr("Play this recording"))
                        .accessibilityLabel(isPlaying ? L10n.tr("Stop playback") : L10n.tr("Play this recording"))

                        Button(L10n.tr("Recognize again")) {
                            state.retranscribeHistoryEntry(entry)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(state.isRetranscribing)
                        .help(L10n.tr("Recognize this recording again"))
                        .accessibilityLabel(L10n.tr("Recognize this recording again"))
                    } else {
                        Text(L10n.tr("Recording no longer on disk"))
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }

                    Spacer(minLength: 8)

                    if !entry.text.isEmpty {
                        Button {
                            state.copyHistoryEntry(entry)
                            copied = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
                                copied = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if copied {
                                    SignView(sign: .done, size: 16)
                                } else {
                                    ToolIcon(symbol: "doc.on.doc")
                                }
                                Text(copied ? L10n.tr("Copied") : L10n.tr("Copy"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityLabel(L10n.tr("Copy this dictation"))
                    }

                    Button {
                        state.setHistoryEntryKept(!entry.isKept, for: entry)
                    } label: {
                        HStack(spacing: 6) {
                            if entry.isKept {
                                SignView(sign: .done, size: 16)
                            } else {
                                ToolIcon(symbol: "tray")
                            }
                            Text(entry.isKept ? L10n.tr("Kept") : L10n.tr("Keep"))
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help(entry.isKept ? L10n.tr("Stop keeping this one") : L10n.tr("Keep this one"))
                    .accessibilityLabel(entry.isKept ? L10n.tr("Kept. Stop keeping") : L10n.tr("Keep this dictation"))
                }
                .padding(.top, 4 * Bauspiel.grid)
                .overlay(alignment: .top) {
                    BlockDivider()
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, (13 * Bauspiel.grid))
            .padding(.top, 42)
            .padding(.bottom, 100)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { player.stopIfPlaying(entry.id) }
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
                if let fix = waiting.lastingFix {
                    Text(fix)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note = waiting.note {
                    Text(note)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: (3 * Bauspiel.grid))
                if waiting.isCopied {
                    Button(L10n.tr("Dismiss")) { state.keepWaitingWordsForLater() }
                        .buttonStyle(QuietButtonStyle())
                    Button(L10n.tr("Copy")) { state.copyLastDictation() }
                        .buttonStyle(QuietButtonStyle())
                } else {
                    Button(L10n.tr("Later")) { state.keepWaitingWordsForLater() }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityHint(L10n.tr("Keeps the words in History"))
                    Button(L10n.tr("Copy")) { state.copyLastDictation() }
                        .buttonStyle(InkButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(waiting.isCopied ? L10n.tr("Copied") : L10n.tr("Words waiting."))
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
    private var player: AVAudioPlayer?

    func toggle(_ id: UUID, url: URL) {
        if playingID == id {
            stop()
            return
        }
        stop()
        guard let created = try? AVAudioPlayer(contentsOf: url) else { return }
        created.delegate = self
        player = created
        playingID = id
        created.play()
    }

    func stop() {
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
