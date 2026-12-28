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
    func countSigns(_ signs: TakeSigns, id: UUID?, at date: Date = Date()) {
        guard whispersAndLipsStore != nil else { return }
        let earlier = signsCounting
        signsCounting = Task { [weak self] in
            await earlier?.value
            let counted = await Task.detached(priority: .utility) { signs.counted(at: date) }.value
            self?.count(counted, id: id)
        }
    }

    private func count(_ take: CountedSigns, id: UUID?) {
        var numbers = whispersAndLips
        guard let store = whispersAndLipsStore, numbers.add(take, id: id) else { return }
        do {
            try store.save(numbers)
            whispersAndLips = numbers
        } catch {
            engineLog.error("whisper and lip numbers not written")
        }
    }

    /// What was said here and is still in the library. A take that was somebody
    /// else's, or that never came to its end, says nothing about this person.
    var spokenTakes: [SpokenTake] {
        history.compactMap { entry in
            guard entry.isOtherVoice != true, entry.isUnfinished != true, !entry.text.isEmpty else { return nil }
            return SpokenTake(id: entry.id, date: entry.date, text: entry.text, seconds: entry.durationSeconds ?? 0)
        }
    }
}
