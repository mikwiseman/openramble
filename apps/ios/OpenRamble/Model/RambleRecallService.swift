import DictationCore
import Foundation

/// Strictly offline "Ask My Rambles" local semantic recall service over `TakeStore`.
/// Returns ranked hits with clickable `[mm:ss]` `AudioCitationChip` timestamps.
@MainActor
enum RambleRecallService {
    struct Response: Sendable, Equatable {
        let query: String
        let answerSummary: String
        let hits: [RecallHit]
    }

    static func buildIndex(from store: TakeStore) -> LocalRambleRecallIndex {
        let documents: [RecallDocument] = store.takes
            .filter { $0.hasWords && $0.voiceLockSuppressed != true }
            .map { take in
                let spans = store.times(for: take.id).map { word in
                    WordTimeSpan(word: word.text, startSeconds: word.start, endSeconds: word.end)
                }
                return RecallDocument(
                    id: take.id,
                    kind: .dictation,
                    title: nil,
                    createdAt: take.recordedAt,
                    durationSeconds: take.duration,
                    text: take.text,
                    wordSpans: spans,
                    audioReference: take.audioFileName
                )
            }
        return LocalRambleRecallIndex(documents: documents)
    }

    static func ask(query: String, in store: TakeStore, limit: Int = 8) -> Response {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Response(query: "", answerSummary: "", hits: [])
        }
        let index = buildIndex(from: store)
        let hits = index.search(query: trimmed, limit: limit, maxCitationsPerHit: 3)
        let summary = index.answerSummary(for: trimmed, limit: min(5, limit))
        return Response(query: trimmed, answerSummary: summary, hits: hits)
    }
}
