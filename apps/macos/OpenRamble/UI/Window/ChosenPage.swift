import DictationCore
import SwiftUI

/// More than one thing is chosen in the list: how each of them begins, and over the foot of the
/// page what is done with all of them.
struct ChosenPage: View {
    var state: AppState
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    var body: some View {
        // A search or a tab may have taken some of them out of sight since.
        let ids = window.shownChoice(in: state)
        let chosen = things(ids)
        let dictations = chosen.count { $0.isDictation }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(chosen) { ChosenRow(thing: $0) }
            }
            .modifier(SaidColumnShape(shape: shape))
        }
        .dock {
            Text(L10n.mac("%lld selected", ids.count))
                .written(WindowType.button)
                .lineLimit(1)
                .padding(.leading, 12)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            CopyPill { state.copyItems(ids) }
                .disabled(ids.isEmpty)
            Button(L10n.tr("Delete"), role: .destructive) { window.delete(ids, in: state) }
                .buttonStyle(.pill(.quiet))
                .help(SaidDelete.title(dictations: dictations, of: ids.count))
                .accessibilityLabel(SaidDelete.title(dictations: dictations, of: ids.count))
                .disabled(ids.isEmpty)
            Button { window.go(to: .home) } label: { ToolIcon(symbol: "xmark", size: 16) }
                .buttonStyle(.pill(.quiet, round: true))
                .keyboardShortcut(window.key(.cancelAction))
                .help(L10n.tr("Cancel"))
                .accessibilityLabel(L10n.tr("Cancel"))
        }
    }

    /// The newest first, wherever they stand in the list.
    private func things(_ ids: Set<UUID>) -> [ChosenThing] {
        let all = state.history.filter { ids.contains($0.id) }.map { ChosenThing.dictation($0, words: state.shownText(for: $0)) }
            + state.recordings.filter { ids.contains($0.id) }.map(ChosenThing.recording)
        return all.sorted { $0.date > $1.date }
    }
}

private enum ChosenThing: Identifiable {
    /// The words are the version that is read, and that Copy takes.
    case dictation(HistoryEntry, words: String)
    case recording(MeetingRecordingMetadata)

    var id: UUID {
        switch self {
        case let .dictation(entry, _): entry.id
        case let .recording(recording): recording.id
        }
    }

    var date: Date {
        switch self {
        case let .dictation(entry, _): entry.date
        case let .recording(recording): recording.startedAt
        }
    }

    var isDictation: Bool { if case .dictation = self { true } else { false } }

    var facts: String {
        switch self {
        case let .dictation(entry, _): SaidLine.dictation(entry)
        case let .recording(recording): SaidLine.recording(recording, people: nil, isNote: false)
        }
    }

    /// Three lines are shown of it, and a long one is not laid out for them.
    var beginning: String {
        switch self {
        case let .dictation(entry, words): words.isEmpty ? entry.wordlessTitle : String(words.prefix(400))
        case let .recording(recording): RecordingTime.title(of: recording)
        }
    }
}

private struct ChosenRow: View {
    let thing: ChosenThing

    var body: some View {
        let beginning = thing.beginning
        VStack(alignment: .leading, spacing: 4) {
            Text(thing.facts).written(WindowType.small, Bauspiel.Palette.secondary)
            Text(beginning)
                .written(WindowType.lead)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, beginning.runsRightToLeft ? .rightToLeft : .leftToRight)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension WindowModel {
    /// What was heard last may be among them, but nothing plays while more
    /// than one thing is chosen, so there is no player to stop.
    func delete(_ ids: Set<UUID>, in state: AppState) {
        let order = listContents(of: state.history, state.recordings).order
        state.deleteHistoryEntries(ids)
        let recordings = state.recordings.map(\.id).filter { ids.contains($0) && $0 != state.liveRecording?.id }
        if !recordings.isEmpty { state.trashRecordings(Set(recordings)) }
        forgetWhatIsGone(from: state, order: order)
    }
}
