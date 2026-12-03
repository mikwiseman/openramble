import AVFoundation
import DictationCore
import SwiftUI

/// One dictation as an editorial manuscript page: generous margins, luminous
/// New York serif words, and a cohesive tactile action strip underneath.
struct DictationDetail: View {
    @ObservedObject var state: AppState
    let entry: HistoryEntry
    @ObservedObject var player: HistoryAudioPlayer

    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var audioURL: URL? { state.historyAudioURL(for: entry) }
    private var isPlaying: Bool { player.playingID == entry.id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 8) {
                    Text(entry.date.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: L10n.shared.language.locale)))
                        .font(.detail.weight(.medium))
                        .foregroundStyle(.secondary)
                    if entry.isKept {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(StatusColorRole.attention.color)
                            .accessibilityHidden(true)
                    }
                }

                // What was said: luminous serif with print-grade leading and measure.
                if entry.text.isEmpty {
                    Text(L10n.tr("Nothing recognized"))
                        .font(.words(28))
                        .foregroundStyle(.secondary)
                } else {
                    Text(entry.text)
                        .font(.words(28))
                        .tracking(-0.25)
                        .lineSpacing(9)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Cohesive tactile action strip anchored beneath the words.
                HStack(spacing: 8) {
                    if let audioURL {
                        Button {
                            player.toggle(entry.id, url: audioURL)
                        } label: {
                            Label(
                                isPlaying ? L10n.tr("Stop") : L10n.tr("Play"),
                                systemImage: isPlaying ? "stop.fill" : "play.fill"
                            )
                            .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(TactilePillButtonStyle(horizontalPadding: 13, height: 32))
                        .background(
                            isPlaying
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
                                : SurfacePalette.recessed(for: colorScheme),
                            in: Capsule(style: .continuous)
                        )
                        .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                        .accessibilityLabel(isPlaying ? L10n.tr("Stop playback") : L10n.tr("Play this recording"))

                        Button {
                            state.retranscribeHistoryEntry(entry)
                        } label: {
                            Label(L10n.tr("Recognize again"), systemImage: "arrow.clockwise")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(TactilePillButtonStyle(horizontalPadding: 12, height: 32))
                        .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))
                        .foregroundStyle(.secondary)
                        .disabled(state.isRetranscribing)
                        .help(L10n.tr("Recognize this recording again"))
                        .accessibilityLabel(L10n.tr("Recognize this recording again"))
                    } else {
                        Text(L10n.tr("Recording no longer on disk"))
                            .font(.detail)
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 8)

                    if !entry.text.isEmpty {
                        Button {
                            state.copyHistoryEntry(entry)
                            copied = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(1200))
                                copied = false
                            }
                        } label: {
                            Label(
                                copied ? L10n.tr("Copied") : L10n.tr("Copy"),
                                systemImage: copied ? "checkmark" : "doc.on.doc"
                            )
                            .font(.system(size: 13, weight: .medium))
                            .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(TactilePillButtonStyle(horizontalPadding: 12, height: 32))
                        .background(
                            copied
                                ? StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.20 : 0.11)
                                : SurfacePalette.recessed(for: colorScheme),
                            in: Capsule(style: .continuous)
                        )
                        .foregroundStyle(copied ? StatusColorRole.success.color : .primary)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: copied)
                        .accessibilityLabel(L10n.tr("Copy this dictation"))
                    }

                    Button {
                        state.setHistoryEntryKept(!entry.isKept, for: entry)
                    } label: {
                        Label(
                            L10n.tr("Keep"),
                            systemImage: entry.isKept ? "star.fill" : "star"
                        )
                        .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(TactilePillButtonStyle(horizontalPadding: 12, height: 32))
                    .background(
                        entry.isKept
                            ? StatusColorRole.attention.color.opacity(colorScheme == .dark ? 0.20 : 0.12)
                            : SurfacePalette.recessed(for: colorScheme),
                        in: Capsule(style: .continuous)
                    )
                    .foregroundStyle(entry.isKept ? StatusColorRole.attention.color : .secondary)
                    .help(entry.isKept ? L10n.tr("Stop keeping this one") : L10n.tr("Keep this one"))
                    .accessibilityLabel(entry.isKept ? L10n.tr("Kept. Stop keeping") : L10n.tr("Keep this dictation"))
                }
                .padding(.top, 8)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                        .frame(height: GlassTokens.Stroke.hairline)
                        .offset(y: -8)
                }
            }
            .frame(maxWidth: GlassTokens.Block.column, alignment: .leading)
            .padding(.horizontal, GlassTokens.Block.page + 8)
            .padding(.top, 42)
            .padding(.bottom, 100)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { player.stopIfPlaying(entry.id) }
    }
}

/// The waiting take, pinned cleanly to the top of the Library detail pane.
struct WaitingTakePin: View {
    @ObservedObject var state: AppState
    let waiting: WaitingWords

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StateGlyphView(glyph: waiting.glyph, size: 12)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                Text(waiting.reason(key: state.hotkey.shortTitle))
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Text(waiting.words)
                .font(.words(19))
                .lineSpacing(4)
                .lineLimit(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .center, spacing: GlassTokens.Space.inline) {
                if let fix = waiting.lastingFix {
                    Text(fix)
                        .font(.detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note = waiting.note {
                    Text(note)
                        .font(.detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: GlassTokens.Space.inline)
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
        .contentBlock(waiting.isCopied ? .success : .attention, padding: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(waiting.isCopied ? L10n.tr("Copied") : L10n.tr("Words waiting."))
    }
}

/// Audio kept after an interrupted dictation: quiet attention banner on top of the sidebar.
struct UnfinishedDictationsNote: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                StateGlyphView(glyph: .attention, size: 11)
                Text(state.recordingRecoveryStorageFaulted
                    ? L10n.tr("Keeping interrupted recordings is switched off")
                    : L10n.tr("Unfinished dictations: %@", String(describing: state.recoveredRecordingCount)))
                    .font(.detail.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(state.recordingRecoveryStorageFaulted
                ? L10n.tr("The app could not record what is safe to delete, so it stops rather than guess about your voice data.")
                : L10n.tr("Their audio was kept so nothing was lost. It is deleted within seven days."))
                .font(.small)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.tr("Show in Finder")) { state.revealRecoveredRecordings() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityHint(L10n.tr("Opens the folder holding the kept audio"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(.attention, padding: 12)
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
