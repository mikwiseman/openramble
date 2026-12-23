import CoreSpotlight
import DictationCore
import Foundation

/// Keeps Spotlight the same as History. It is given the takes after every
/// change, so nothing that removes a take has to remember Spotlight as well.
@MainActor
final class SpotlightShelf {
    /// The system's index. Tests put one of their own here.
    struct Index {
        /// Beside the page, since a long History is thousands of calls. In
        /// line, so that what was deleted never comes after it was removed.
        private static let line = DispatchQueue(label: "is.waiwai.dictation.spotlight", qos: .utility)

        var put: (Take.ID, Shown) -> Void = { id, shown in
            line.async { SpotlightIndexer.indexTake(id: id, text: shown.text, date: shown.recordedAt) }
        }
        var remove: ([Take.ID]) -> Void = { ids in
            line.async { SpotlightIndexer.remove(identifiers: ids.map(SpotlightIndexer.takeIdentifier)) }
        }
        /// Returns when it is done: what is put next must not be swept away with the old.
        var removeAll: () async -> Void = {
            await withCheckedContinuation { over in line.async { over.resume() } }
            try? await CSSearchableIndex.default()
                .deleteSearchableItems(withDomainIdentifiers: [SpotlightIndexer.domainIdentifier])
        }
    }

    struct Shown: Equatable, Sendable {
        let text: String
        let recordedAt: Date
    }

    private let index: Index
    private var shown: [Take.ID: Shown] = [:]
    private var rebuilding: Task<Void, Never>?

    init(index: Index = Index()) {
        self.index = index
    }

    /// The takes changed: what is gone leaves Spotlight, what is new or
    /// reworded goes in.
    func follow(_ takes: [Take]) {
        let wanted = Self.shown(takes)
        let gone = shown.keys.filter { wanted[$0] == nil }
        let changed = wanted.filter { shown[$0.key] != $0.value }
        shown = wanted
        if !gone.isEmpty { index.remove(gone) }
        for (id, take) in changed { index.put(id, take) }
    }

    /// Empties Spotlight and fills it with these takes: at launch, when it may
    /// still show some that are gone, and when the person turns it on or off.
    func rebuild(_ takes: [Take]) {
        shown = Self.shown(takes)
        let previous = rebuilding
        previous?.cancel()
        rebuilding = Task {
            await previous?.value
            await index.removeAll()
            for (count, id) in Array(shown.keys).enumerated() {
                // A long History does not hold up the screen.
                if count % 20 == 19 { await Task.yield() }
                guard !Task.isCancelled else { return }
                if let take = shown[id] { index.put(id, take) }
            }
        }
    }

    /// Waits until a rebuild is through (tests).
    func settle() async { await rebuilding?.value }

    private static func shown(_ takes: [Take]) -> [Take.ID: Shown] {
        Dictionary(takes.filter { $0.hasWords && $0.voiceLockSuppressed != true }
            .map { ($0.id, Shown(text: $0.text, recordedAt: $0.recordedAt)) }, uniquingKeysWith: { $1 })
    }
}
