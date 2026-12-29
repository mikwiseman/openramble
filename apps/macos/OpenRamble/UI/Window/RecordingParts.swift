import AppKit
import AVFoundation
import Combine
import DictationCore
import SwiftUI

// What stands on the page of a recording beside its words: the work that goes
// on, what went wrong, the film, the summary, the moments and the notes.

/// What is being made of the recording now, one line for each.
struct RecordingWork: View {
    var state: AppState
    let recording: MeetingRecordingMetadata

    // With nothing to say there is no view at all, and so no gap on the page.
    var body: some View {
        if let coming { WordsComing(state: state, coming: coming) }
        if state.recordingWaitingForVoices == recording.id, let share = state.diarizationModelState.progress {
            WorkLine(title: L10n.mac("Downloading what Ramble needs to tell voices apart"), share: share)
        }
        if state.diarizingRecordingID == recording.id {
            WorkLine(title: L10n.mac("Finding out who said what"))
        }
        if state.summarizingRecordingID == recording.id {
            WorkLine(title: L10n.tr("Summarizing"))
        }
        if let progress = state.audioExportProgress {
            WorkLine(title: L10n.tr("Preparing the audio"), share: progress) {
                Button(L10n.tr("Cancel")) { state.cancelAudioExport() }.buttonStyle(.pill(.quiet))
            }
        }
        pageOutcome
    }

    var coming: WordsOnTheWay? {
        let isDictating = state.dictationState != .idle
        let line = WordsOnTheWay.of(
            recording.id,
            transcribing: state.transcribingRecordingID,
            delay: LiveDelay(
                isPaused: state.isTranscriptionPaused, isEngineReady: state.isEngineReady,
                isDictating: isDictating, backlog: state.transcriptBacklogSeconds
            ),
            activity: state.importActivity,
            isDictating: isDictating
        )
        // An earlier note can still be finishing. Only the current note
        // owns the live delay and the button to resume transcription.
        if line == nil, state.areWordsComing(for: recording.id) {
            return WordsOnTheWay(title: RecordingsPlaceholder.stillTranscribing.title)
        }
        return line
    }

    @ViewBuilder
    private var pageOutcome: some View {
        switch state.pageStep(for: recording.id) {
        case .making:
            WorkLine(title: L10n.tr("Making the page…"))
        case let .made(page):
            HStack(spacing: 8) {
                SignView(sign: .done)
                Text(verbatim: page.lastPathComponent)
                    .written(WindowType.small)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(L10n.tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([page]) }
                    .buttonStyle(.pill)
            }
        case let .failed(why):
            HStack(spacing: 8) {
                SaidWarning(text: L10n.tr("The page was not made. %@", why))
                Button(L10n.tr("Retry")) { state.makePage(of: recording.id) }
                    .buttonStyle(.pill)
            }
        case nil:
            EmptyView()
        }
    }
}

/// The words are still being written.
private struct WordsComing: View {
    var state: AppState
    let coming: WordsOnTheWay

    var body: some View {
        if coming.canGoOn {
            HStack(spacing: 8) {
                SaidWarning(text: coming.title)
                Button(L10n.tr("Retry")) { state.resumeTranscription() }.buttonStyle(.pill)
            }
        } else {
            WorkLine(title: coming.title, share: coming.share)
        }
    }
}

/// Something that takes a while, with how far it has got where that is known.
private struct WorkLine<Control: View>: View {
    let title: String
    let share: Double?
    let control: Control

    init(title: String, share: Double? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.share = share
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if let share { BlockProgress(fraction: share) } else { WritingSign() }
                Text(title)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(share.map { L10n.tr("%@ percent", String(Int($0 * 100))) } ?? "")
            control
        }
    }
}

extension WorkLine where Control == EmptyView {
    init(title: String, share: Double? = nil) {
        self.init(title: title, share: share) { EmptyView() }
    }
}

/// A sound that was lost, an end that was not meant, and words that stop before
/// the sound does. They stay on the page.
struct RecordingWarnings: View {
    var state: AppState
    let recording: MeetingRecordingMetadata
    let hasWords: Bool

    var body: some View {
        let isWorkedOn = state.areWordsComing(for: recording.id)
        let unfinished = hasWords && !isWorkedOn
            ? RecordingsPlaceholder.unfinishedNote(for: recording.transcriptionState) : nil
        if let lost = RecordingsPlaceholder.endNote(for: recording.endReason) ?? RecordingsPlaceholder.degradedNote(for: recording) {
            SaidWarning(text: lost)
        }
        if let unfinished {
            FlowRow(spacing: 12) {
                SaidWarning(text: unfinished)
                if state.canTranscribeAgain(recording) {
                    Button(L10n.tr("Transcribe again")) { state.transcribeAgain(recording.id) }.buttonStyle(.pill)
                }
            }
        }
    }
}

/// In place of the words: why there are none.
struct NoWordsYet: View {
    var state: AppState
    let recording: MeetingRecordingMetadata
    /// Its sound is gone as well.
    let isGone: Bool

    var body: some View {
        let why = placeholder
        let isComing = state.areWordsComing(for: recording.id)
        VStack(alignment: .leading, spacing: 6) {
            // While they are being written, the line over this one says so.
            if !isComing { Text(why.title).written(WindowType.textStrong) }
            Text(why.detail).written(WindowType.text, Bauspiel.Palette.secondary)
            if state.canTranscribeAgain(recording) {
                Button(L10n.tr("Transcribe again")) { state.transcribeAgain(recording.id) }
                    .buttonStyle(.pill)
                    .padding(.top, 10)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var placeholder: RecordingsPlaceholder {
        if isGone { return .audioMissing }
        if let waiting = RecordingsPlaceholder.importing(recording.id, activity: state.importActivity) { return waiting }
        if state.areWordsComing(for: recording.id) { return .stillTranscribing }
        return .transcript(for: recording.transcriptionState)
    }
}

// MARK: - The film

/// A film of the screen over its words. It is not so tall that nothing is left
/// for them.
struct RecordingFilm: View {
    private static let height: CGFloat = 320

    let player: RecordingPlayer
    @State private var film: AVPlayer?
    @State private var still: NSImage?
    @State private var hasFailed = false
    /// It stands at its start, where a player shows black.
    @State private var isAtStart = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // A stack is there before the film is, or nothing would wait for it.
        ZStack { content }
            .onReceive(player.$videoPlayer) { if $0 !== film { film = $0 } }
            .onReceive(player.$videoPreviewImage) { if $0 !== still { still = $0 } }
            .onReceive(player.$videoFailedToLoad) { if $0 != hasFailed { hasFailed = $0 } }
            .onReceive(player.$currentTime.combineLatest(player.$isPlaying)) { position, isPlaying in
                let next = !isPlaying && position < 0.05
                if next != isAtStart { isAtStart = next }
            }
    }

    @ViewBuilder
    private var content: some View {
        let outline = RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
        if let film {
            ZStack {
                LocalRecordingVideo(player: film) { player.currentTime }
                if isAtStart { cover }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: Self.height * 16 / 9)
            .clipShape(outline)
            .overlay {
                outline.strokeBorder(
                    contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline,
                    lineWidth: Bauspiel.Line.contrastEdge
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("Screen recording video"))
        } else if hasFailed {
            VStack(alignment: .leading, spacing: 4) {
                SaidWarning(text: L10n.tr("Video unavailable"))
                Text(L10n.tr("The audio and transcript are still available."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
            }
        }
    }

    private var cover: some View {
        ZStack {
            if let still {
                Image(nsImage: still).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(Bauspiel.Palette.well).overlay { ProgressView() }
            }
            Button { player.toggle() } label: { ToolIcon(symbol: "play.fill", size: 20, solid: true) }
                .buttonStyle(.pill(.ink, height: 56, round: true))
                .accessibilityLabel(L10n.tr("Play"))
        }
    }
}

// MARK: - Summary, moments and notes

private enum NamedSize {
    static let name: CGFloat = 92
    static let gap: CGFloat = 16
    static let around: CGFloat = 10
}

/// A name at the side and what belongs to it, as the words of a talk stand.
private struct NamedRow<Name: View, Content: View>: View {
    @ViewBuilder let name: () -> Name
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NamedSize.gap) {
            name().frame(width: NamedSize.name, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, NamedSize.around)
    }
}

struct RecordingSummary: View {
    var state: AppState
    let recording: MeetingRecordingMetadata

    var body: some View {
        if let summary = recording.summary {
            VStack(alignment: .leading, spacing: 0) {
                if !summary.overview.isEmpty {
                    line(summary.overview).padding(.vertical, 10)
                }
                // The names stand on one line each, and their column is as wide
                // as the longest of them.
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: NamedSize.gap, verticalSpacing: 0) {
                    part(L10n.tr("Decisions"), summary.decisions)
                    part(L10n.tr("Tasks"), summary.actionItems)
                    part(L10n.tr("Open questions"), summary.openQuestions)
                }
            }
        } else {
            Button(L10n.mac("Make a summary")) { state.summarizeRecording(recording.id) }
                .buttonStyle(.pill)
                .disabled(state.summarizingRecordingID != nil)
                .help(L10n.tr("Make a summary on this Mac, with Apple Intelligence"))
                .padding(.top, 10)
        }
    }

    @ViewBuilder
    private func part(_ name: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            GridRow {
                Text(name)
                    .written(WindowType.button)
                    .fixedSize()
                    .frame(minWidth: NamedSize.name, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in line(item) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, NamedSize.around)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .written(TalkRow.role)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct MomentRows: View {
    let moments: [SaidMoment]
    let canHear: Bool
    let play: (TimeInterval) -> Void
    let remove: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(moments) { moment in
                NamedRow {
                    PlaceButton(seconds: moment.time, canHear: canHear, play: play)
                } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        if let label = moment.label { Text(label).written(WindowType.button) }
                        if let speaker = moment.speaker {
                            Text(speaker).written(WindowType.small, Bauspiel.Palette.secondary)
                        }
                        Text(moment.words ?? L10n.mac("Nobody spoke at this moment."))
                            .written(TalkRow.role, moment.words == nil ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
                            .textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(.rect)
                .contextMenu {
                    Button(L10n.mac("Remove this bookmark"), role: .destructive) { remove(moment.id) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: Text(L10n.mac("Remove this bookmark"))) { remove(moment.id) }
            }
        }
    }
}

/// Notes that were written here before the notepad went away.
struct NoteRows: View {
    let notes: [ManualNoteBullet]
    let canHear: Bool
    let play: (TimeInterval) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(notes) { note in
                NamedRow {
                    if let place = note.offsetSeconds {
                        PlaceButton(seconds: place, canHear: canHear, play: play)
                    } else {
                        Color.clear.frame(height: 1)
                    }
                } content: {
                    Text(note.text)
                        .written(TalkRow.role)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A time in the recording. A click plays from there.
private struct PlaceButton: View {
    private static let role = WindowType.Role(face: .label, size: 14, lineHeight: 19, tracking: 0, tabular: true)

    let seconds: TimeInterval
    let canHear: Bool
    let play: (TimeInterval) -> Void
    @State private var isHovered = false

    var body: some View {
        Button { play(seconds) } label: {
            Text(RecordingTime.clock(seconds))
                .written(Self.role)
                .underlined(Self.role, isLit: isHovered)
                .fixedSize()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canHear)
        .onHover { isHovered = $0 }
        .help(L10n.mac("Play from %@", RecordingTime.clock(seconds)))
        .accessibilityLabel(L10n.mac("Play from %@", RecordingTime.spoken(seconds)))
    }
}
