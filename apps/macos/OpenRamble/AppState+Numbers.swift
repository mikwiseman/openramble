import DictationCore
import Foundation

/// The numbers about whispers and lips, and the dictations that the page of
/// numbers counts anew.
extension AppState {
    func loadWhispersAndLips(from support: URL) {
        let store = WhispersAndLipsStore(
            fileURL: support.appending(path: WhispersAndLipsStore.fileName, directoryHint: .notDirectory)
        )
        guard let numbers = store.load() else {
            // It stays as it is, and nothing is written over it.
            engineLog.error("whisper and lip numbers not read")
            return
        }
        whispersAndLipsStore = store
        whispersAndLips = numbers
    }

    /// Counts one dictation: whether it was a whisper, and how many of its words
    /// the lips changed. Never which. The sound is heard once more beside the
    /// main thread, and nothing of it stays.
    ///
    /// Whoever keeps no dictations is not counted, as with all other numbers.
    func countSigns(_ signs: TakeSigns, id: UUID?, at date: Date = Date(), timeZone: TimeZone = .current) {
        guard let store = whispersAndLipsStore, historyRetention != .never else { return }
        let earlier = signsCounting
        signsCounting = Task { [weak self] in
            await earlier?.value
            guard let numbers = self?.whispersAndLips else { return }
            do {
                let counted = try await Task.detached(priority: .utility) { () throws -> WhispersAndLips? in
                    var counted = numbers
                    guard counted.add(signs.counted(at: date), id: id, timeZone: timeZone) else { return nil }
                    try store.save(counted)
                    return counted
                }.value
                if let counted { self?.whispersAndLips = counted }
            } catch {
                engineLog.error("whisper and lip numbers not written")
            }
        }
    }
}

extension HistoryEntry {
    /// It for the numbers. A take that may be somebody else's, or that never came
    /// to its end, says nothing about this person.
    var spokenTake: SpokenTake? {
        guard !isHeldForReview, unconfirmedWords == nil, isUnfinished != true, !text.isEmpty else { return nil }
        return SpokenTake(id: id, date: date, text: text, seconds: durationSeconds ?? 0)
    }
}
