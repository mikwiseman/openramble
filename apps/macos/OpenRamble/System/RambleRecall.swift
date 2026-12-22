import DictationCore
import Foundation

/// The search behind "Ask my rambles", away from the main thread.
///
/// Reading a long history takes most of a second, so it is read once, on the
/// first question, and later questions add only what changed. A question that
/// was replaced by another stops between two takes, and what it had read by
/// then stays read. `forget()` gives the memory back when the person is done.
actor RambleRecall {
    /// What is searched, as it was when the question was asked.
    struct Library: Sendable {
        var history: [HistoryEntry]
        var recordings: [MeetingRecordingMetadata]
        var transcripts: [UUID: [MeetingUtterance]]
        var historyStore: DictationHistoryStore?
        var meetingStore: MeetingStore?
    }

    /// What a take was read from. The same again means nothing to read.
    private enum Source: Equatable {
        case take(text: String, app: String?)
        case recording(title: String?, transcript: [MeetingUtterance]?)
    }

    private var index = LocalRambleRecallIndex()
    private var read: [UUID: Source] = [:]

    /// The takes that say it best, or `nil` when the question was cancelled.
    func hits(for question: String, in library: Library, limit: Int) -> [RecallHit]? {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return [] }
        guard update(from: library) else { return nil }
        let found = index.search(query: question, limit: limit, maxCitationsPerHit: 3)
        guard !Task.isCancelled else { return nil }

        // The words find the takes; the time each was said is read only for
        // the few that were found.
        let foundIDs = Set(found.map(\.documentID))
        let timed = LocalRambleRecallIndex(documents: library.history.filter { foundIDs.contains($0.id) }.compactMap {
            guard let words = library.historyStore?.words(for: $0), !words.isEmpty else { return nil }
            return Self.document(for: $0, words: words)
        })
        let citations = Dictionary(
            timed.search(query: question, limit: limit, maxCitationsPerHit: 3).map { ($0.documentID, $0.citations) },
            uniquingKeysWith: { first, _ in first }
        )
        return found.map { hit in
            RecallHit(
                documentID: hit.documentID,
                kind: hit.kind,
                title: hit.title,
                createdAt: hit.createdAt,
                score: hit.score,
                bm25Score: hit.bm25Score,
                ngramCosineScore: hit.ngramCosineScore,
                citations: citations[hit.documentID] ?? hit.citations
            )
        }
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
            let source = Source.take(text: entry.text, app: entry.appName)
            guard read[entry.id] != source else { continue }
            if entry.text.isEmpty {
                index.remove(id: entry.id)
            } else {
                index.upsert(Self.document(for: entry, words: nil))
            }
            read[entry.id] = source
        }
        for recording in library.recordings {
            guard !Task.isCancelled else { return false }
            let source = Source.recording(title: recording.title, transcript: library.transcripts[recording.id])
            guard read[recording.id] != source else { continue }
            let transcript = library.transcripts[recording.id]
                ?? library.meetingStore?.transcript(for: recording.id)?.utterances
            if let document = Self.document(for: recording, transcript: transcript ?? []) {
                index.upsert(document)
                read[recording.id] = source
            } else {
                // No words yet. Look again next time: they may be on their way.
                index.remove(id: recording.id)
                read[recording.id] = nil
            }
        }
        return true
    }

    private static func document(for entry: HistoryEntry, words: [WordTimestamp]?) -> RecallDocument {
        RecallDocument(
            id: entry.id,
            kind: .dictation,
            title: entry.appName,
            createdAt: entry.date,
            durationSeconds: entry.durationSeconds ?? 0,
            text: entry.text,
            wordSpans: (words ?? []).map {
                WordTimeSpan(word: $0.text, startSeconds: $0.start, endSeconds: $0.end)
            },
            audioReference: entry.audioFileName
        )
    }

    private static func document(
        for recording: MeetingRecordingMetadata, transcript: [MeetingUtterance]
    ) -> RecallDocument? {
        let spoken = transcript.filter {
            !$0.isFailed && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !spoken.isEmpty else { return nil }
        // A transcript knows when each stretch was said, not each word: the
        // words are spread evenly over their stretch.
        var spans: [WordTimeSpan] = []
        for stretch in spoken {
            let words = stretch.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !words.isEmpty else { continue }
            let step = max(0.05, (stretch.end - stretch.start) / Double(words.count))
            for (index, word) in words.enumerated() {
                let start = stretch.start + Double(index) * step
                spans.append(WordTimeSpan(
                    word: word, startSeconds: start, endSeconds: min(stretch.end, start + step)
                ))
            }
        }
        return RecallDocument(
            id: recording.id,
            kind: recording.isMeeting ? .meeting : .voiceNote,
            title: recording.title ?? RecordingsPlaceholder.defaultTitle(for: recording.startedAt),
            createdAt: recording.startedAt,
            durationSeconds: recording.duration,
            text: spoken.map(\.text).joined(separator: " "),
            wordSpans: spans,
            audioReference: recording.id.uuidString
        )
    }
}
