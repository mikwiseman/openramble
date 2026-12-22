import DictationCore
import Foundation

/// The search in History, away from the main thread.
///
/// Reading a long history takes most of a second, so it is read once, on the
/// first search, and later ones add only what changed. A search that was
/// replaced by another stops between two takes, and what it had read by then
/// stays read. `forget()` gives the memory back when the person is done.
actor RambleRecall {
    /// What is searched, as it was when the words were typed.
    struct Library: Sendable {
        var history: [HistoryEntry]
        var recordings: [MeetingRecordingMetadata]
        var transcripts: [UUID: [MeetingUtterance]]
        var meetingStore: MeetingStore?
    }

    /// What a take was read from. The same again means nothing to read.
    private enum Source: Equatable {
        case take(text: String)
        case recording(title: String?, transcript: [MeetingUtterance]?)
    }

    private var index = LocalRambleRecallIndex()
    private var read: [UUID: Source] = [:]

    /// What was found, or `nil` when the search was cancelled.
    func find(_ query: String, in library: Library) -> RecallResults? {
        guard !query.allSatisfy(\.isWhitespace) else { return RecallResults.none }
        guard update(from: library) else { return nil }
        let found = index.find(query)
        return Task.isCancelled ? nil : found
    }

    func forget() {
        index = LocalRambleRecallIndex()
        read = [:]
    }

    /// Whether the index now holds the whole library.
    private func update(from library: Library) -> Bool {
        let present = Set(library.history.map(\.id)).union(library.recordings.map(\.id))
        for id in read.keys where !present.contains(id) {
            index.remove(id: id)
            read[id] = nil
        }
        for entry in library.history {
            guard !Task.isCancelled else { return false }
            let source = Source.take(text: entry.text)
            guard read[entry.id] != source else { continue }
            if entry.text.isEmpty {
                index.remove(id: entry.id)
            } else {
                index.upsert(RecallDocument(id: entry.id, createdAt: entry.date, text: entry.text))
            }
            read[entry.id] = source
        }
        for recording in library.recordings {
            guard !Task.isCancelled else { return false }
            let source = Source.recording(title: recording.title, transcript: library.transcripts[recording.id])
            guard read[recording.id] != source else { continue }
            let transcript = library.transcripts[recording.id]
                ?? library.meetingStore?.transcript(for: recording.id)?.utterances
            let document = Self.document(for: recording, transcript: transcript ?? [])
            if document.title == nil, document.text.isEmpty {
                index.remove(id: recording.id)
            } else {
                index.upsert(document)
            }
            // No words yet. Look again next time: they may be on their way.
            read[recording.id] = document.text.isEmpty ? nil : source
        }
        return true
    }

    /// A transcript knows when each line was said, and nothing finer.
    private static func document(
        for recording: MeetingRecordingMetadata, transcript: [MeetingUtterance]
    ) -> RecallDocument {
        let spoken = transcript.filter {
            !$0.isFailed && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return RecallDocument(
            id: recording.id,
            title: recording.title,
            createdAt: recording.startedAt,
            text: spoken.map(\.text).joined(separator: "\n"),
            spans: spoken.map { SpokenSpan(text: $0.text, startSeconds: $0.start) }
        )
    }
}
