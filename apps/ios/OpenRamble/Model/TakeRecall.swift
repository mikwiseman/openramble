import DictationCore
import Foundation

/// The search over every dictation, away from the main thread.
///
/// The history is read once, on the first search, and later ones add only
/// what changed. A search replaced by another stops between two takes.
actor TakeRecall {
    private var index = LocalRambleRecallIndex()
    private var read: [Take.ID: String] = [:]
    /// The list all of which has been read: with the next letter it is mostly
    /// the very same one.
    private var seen: [Take]?

    /// What was found, or `nil` when the search was cancelled.
    func find(_ query: String, in takes: [Take]) -> RecallResults? {
        guard !query.allSatisfy(\.isWhitespace) else { return RecallResults.none }
        if takes != seen {
            seen = nil
            // Words of a speaker the lock left out are never shown, here neither.
            let searched = takes.filter { $0.hasWords && $0.voiceLockSuppressed != true }
            let present = Set(searched.map(\.id))
            for id in read.keys where !present.contains(id) {
                index.remove(id: id)
                read[id] = nil
            }
            for take in searched where read[take.id] != take.text {
                guard !Task.isCancelled else { return nil }
                index.upsert(RecallDocument(id: take.id, createdAt: take.recordedAt, text: take.text))
                read[take.id] = take.text
            }
            seen = takes
        }
        let found = index.find(query)
        return Task.isCancelled ? nil : found
    }
}
