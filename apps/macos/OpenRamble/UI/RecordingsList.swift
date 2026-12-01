import DictationAudio
import DictationCore
import SwiftUI

/// Newest first, grouped by local day. The recording in progress stays pinned
/// above the archive. Dictations lead with their own serif words; recordings
/// wear a quiet rounded-square type emblem and tabular duration.
struct RecordingsList: View {
    @ObservedObject var state: AppState
    @Binding var selection: Set<UUID>
    let days: [LibraryDay]
    let onRename: (UUID, String?) -> Void
    let onDelete: (Set<UUID>) -> Void
    @State private var editingID: UUID?
    @State private var draftTitle = ""
    @FocusState private var focusedEditingID: UUID?

    var body: some View {
        List(selection: $selection) {
            if let live = state.liveRecording {
                LiveRecordingRow(state: state)
                    .tag(live.id)
                    .listRowSeparator(.hidden)
            }
            ForEach(days) { day in
                Section {
                    ForEach(day.items) { item in
                        switch item {
                        case let .dictation(entry):
                            DictationRow(entry: entry)
                                .tag(entry.id)
                                .listRowSeparator(.hidden)
                                .contextMenu {
                                    Button {
                                        state.copyHistoryEntry(entry)
                                    } label: {
                                        Label(L10n.tr("Copy"), systemImage: "doc.on.doc")
                                    }
                                    .disabled(entry.text.isEmpty)

                                    Button {
                                        state.setHistoryEntryKept(!entry.isKept, for: entry)
                                    } label: {
                                        Label(
                                            entry.isKept ? L10n.tr("Stop keeping this one") : L10n.tr("Keep this one"),
                                            systemImage: entry.isKept ? "star.slash" : "star"
                                        )
                                    }

                                    Divider()

                                    Button(role: .destructive) {
                                        onDelete([entry.id])
                                    } label: {
                                        Label(L10n.tr("Delete"), systemImage: "trash")
                                    }
                                }
                        case let .recording(recording):
                            RecordingRow(
                                recording: recording,
                                showsSeconds: day.needsSeconds(for: recording),
                                isEditing: editingID == recording.id,
                                editingTitle: $draftTitle,
                                focusedEditingID: $focusedEditingID,
                                onCommit: { commitRenaming(recording) },
                                onCancel: cancelRenaming,
                                importLine: RecordingsPlaceholder.importLine(
                                    for: recording.id,
                                    activity: state.importActivity,
                                    isDictating: state.dictationState != .idle
                                ),
                                importFraction: state.importActivity.transcribing == recording.id
                                    ? state.importActivity.fraction
                                    : nil
                            )
                                .tag(recording.id)
                                .listRowSeparator(.hidden)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    guard editingID == nil else { return }
                                    beginRenaming(recording)
                                }
                                .accessibilityAction(named: L10n.tr("Rename")) { beginRenaming(recording) }
                                .contextMenu {
                                    Button {
                                        beginRenaming(recording)
                                    } label: {
                                        Label(L10n.tr("Rename…"), systemImage: "pencil")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        onDelete([recording.id])
                                    } label: {
                                        Label(L10n.tr("Move to Trash"), systemImage: "trash")
                                    }
                                }
                        }
                    }
                } header: {
                    Text(day.title)
                        .font(.small.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                }
            }
        }
        .listStyle(.sidebar)
        .onKeyPress(.return) {
            guard editingID == nil else { return .ignored }
            guard selection.count == 1,
                  let id = selection.first,
                  let recording = state.recordings.first(where: { $0.id == id }) else { return .ignored }
            beginRenaming(recording)
            return .handled
        }
        .onDeleteCommand {
            guard editingID == nil else { return }
            onDelete(selection)
        }
        .onChange(of: focusedEditingID) { oldValue, newValue in
            guard let oldValue, newValue == nil, editingID == oldValue else { return }
            guard let recording = state.recordings.first(where: { $0.id == oldValue }) else {
                cancelRenaming()
                return
            }
            commitRenaming(recording)
        }
        .onChange(of: selection) { _, newSelection in
            guard let editingID, newSelection != [editingID],
                  let recording = state.recordings.first(where: { $0.id == editingID }) else { return }
            commitRenaming(recording)
        }
    }

    private func beginRenaming(_ recording: MeetingRecordingMetadata) {
        if let editingID, editingID != recording.id,
           let previous = state.recordings.first(where: { $0.id == editingID }) {
            commitRenaming(previous)
        }
        selection = [recording.id]
        draftTitle = recording.title ?? ""
        editingID = recording.id
        focusedEditingID = recording.id
    }

    private func commitRenaming(_ recording: MeetingRecordingMetadata) {
        onRename(recording.id, draftTitle)
        editingID = nil
        focusedEditingID = nil
    }

    private func cancelRenaming() {
        editingID = nil
        focusedEditingID = nil
    }
}

/// A dictation in the list: the person's own serif words take full width,
/// anchored by a quiet tabular timestamp and kept star underneath.
struct DictationRow: View {
    let entry: HistoryEntry

    private var time: String {
        entry.date.formatted(Date.FormatStyle.dateTime.hour().minute().locale(L10n.shared.language.locale))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.text.isEmpty ? L10n.tr("Nothing recognized") : entry.text)
                .font(entry.text.isEmpty ? .system(size: 13) : .words(14))
                .foregroundStyle(entry.text.isEmpty ? .secondary : .primary)
                .lineSpacing(2)
                .lineLimit(2)

            HStack(spacing: 6) {
                Text(time)
                    .font(.small)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if entry.isKept {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(StatusColorRole.attention.color)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .help(entry.date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: L10n.shared.language.locale)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Dictation"))
        .accessibilityValue(
            entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale))
                + (entry.isKept ? ", " + L10n.tr("Kept") : "")
        )
    }
}

struct RecordingRow: View {
    let recording: MeetingRecordingMetadata
    var showsSeconds = false
    var isEditing = false
    var editingTitle: Binding<String>? = nil
    var focusedEditingID: FocusState<UUID?>.Binding? = nil
    var onCommit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var importLine: String? = nil
    var importFraction: Double? = nil

    private var startTime: String {
        let format = Date.FormatStyle.dateTime.hour().minute().locale(L10n.shared.language.locale)
        return recording.startedAt.formatted(showsSeconds ? format.second() : format)
    }

    private var warning: String? {
        RecordingsPlaceholder.endNote(for: recording.endReason)
            ?? RecordingsPlaceholder.degradedNote(for: recording)
    }

    private var symbol: String {
        if recording.captureKind == .screen { return "rectangle.inset.filled" }
        if recording.isImported { return "waveform" }
        return recording.isMeeting ? "person.2.fill" : "mic.fill"
    }

    private var kind: String { RecordingsPlaceholder.kind(of: recording) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RowDisc(symbol: symbol)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if isEditing, let editingTitle, let focusedEditingID {
                        TextField(
                            L10n.tr("Recording name"),
                            text: editingTitle,
                            prompt: Text(RecordingsPlaceholder.defaultTitle(for: recording.startedAt))
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        .focused(focusedEditingID, equals: recording.id)
                        .onSubmit { onCommit?() }
                        .onExitCommand { onCancel?() }
                        .accessibilityLabel(L10n.tr("Recording name"))
                    } else {
                        Text(recording.title ?? kind)
                            .font(.system(size: 13.5, weight: .medium))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(RecordingTime.clock(recording.duration))
                        .font(.small.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                Text(importLine ?? startTime)
                    .font(.small)
                    .monospacedDigit()
                    .foregroundStyle(importLine != nil ? StatusColorRole.processing.color : .secondary)
                    .lineLimit(1)

                if let fraction = importFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(StatusColorRole.processing.color)
                        .controlSize(.mini)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }

                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.small)
                        .foregroundStyle(StatusColorRole.attention.color)
                        .lineLimit(2)
                        .padding(.top, 1)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .help(recording.startedAt.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: L10n.shared.language.locale)))
        .accessibilityElement(children: isEditing ? .contain : .ignore)
        .accessibilityLabel(recording.title ?? RecordingsPlaceholder.defaultTitle(for: recording.startedAt))
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        var parts = [
            kind,
            RecordingTime.spoken(recording.duration),
            recording.startedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale)),
        ]
        if let importLine { parts.append(importLine) }
        if let note = RecordingsPlaceholder.endNote(for: recording.endReason) { parts.append(note) }
        if let note = RecordingsPlaceholder.degradedNote(for: recording) { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}

struct LiveRecordingRow: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                if state.meetingState == .recording {
                    Circle()
                        .fill(StatusColorRole.recording.color.opacity(0.24))
                        .frame(width: 16, height: 16)
                }
                Circle()
                    .fill(state.meetingState == .paused ? Color.secondary : StatusColorRole.recording.color)
                    .frame(width: 8, height: 8)
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)

            Text(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording"))
                .font(.system(size: 13.5, weight: .semibold))

            Spacer(minLength: 6)

            Text(RecordingTime.clock(state.liveDuration))
                .font(.small.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(state.meetingState == .paused ? .secondary : StatusColorRole.recording.color)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Recording, paused") : L10n.tr("Recording"))
        .accessibilityValue(RecordingTime.spoken(state.liveDuration))
    }
}

/// Both physical audio sources stay legible while browsing an older recording.
struct LiveLevelMeters: View {
    let levels: MeetingCapture.Levels
    let isPaused: Bool
    let showsOthers: Bool
    let othersDegraded: Bool
    var youDegraded: Bool = false
    @State private var you: [Float] = Array(repeating: 0, count: 20)
    @State private var others: [Float] = Array(repeating: 0, count: 20)

    var body: some View {
        HStack(spacing: 16) {
            meter(L10n.tr("You"), samples: you, color: youDegraded ? StatusColorRole.attention.color : .accentColor)
            if showsOthers {
                meter(L10n.tr("Others"), samples: others, color: othersDegraded ? StatusColorRole.attention.color : .secondary)
            }
        }
        .onChange(of: levels) { _, levels in
            you.removeFirst()
            you.append(levels.microphone)
            others.removeFirst()
            others.append(levels.system)
        }
        .accessibilityHidden(true)
    }

    private func meter(_ title: String, samples: [Float], color: Color) -> some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.small.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            RecordingWaveform(samples: samples, color: isPaused ? .secondary : color, height: 18)
                .frame(width: 64, height: 18)
        }
    }
}
