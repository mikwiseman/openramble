import CoreSpotlight
import DictationCore
import Foundation
import UniformTypeIdentifiers

/// Keeps Spotlight the same as History. It is given the takes after every
/// change, so nothing that removes a take has to remember Spotlight as well.
@MainActor
final class SpotlightShelf {
    /// The system's index. Tests put one of their own here.
    struct Index {
        var put: (Take.ID, Shown) -> Void = { id, shown in Index.send([id: shown]) }
        var remove: ([Take.ID]) -> Void = { ids in
            SpotlightIndexer.remove(identifiers: ids.map(SpotlightIndexer.takeIdentifier))
        }
        /// Returns when it is done: what is put next must not be swept away with the old.
        var removeAll: () async -> Void = {
            try? await CSSearchableIndex.default()
                .deleteSearchableItems(withDomainIdentifiers: [SpotlightIndexer.domainIdentifier])
        }
        /// Many with one call, where the index has one.
        var putMany: (([Take.ID: Shown]) -> Void)?

        static var system: Index { Index(putMany: { Index.send($0) }) }

        /// Each as `SpotlightIndexer.indexTake` would make it, which makes one
        /// call to the system for every take.
        private static func send(_ takes: [Take.ID: Shown]) {
            guard CSSearchableIndex.isIndexingAvailable() else { return }
            let items = takes.compactMap { id, shown -> CSSearchableItem? in
                let body = SpotlightIndexer.searchableSnippet(from: shown.text)
                guard !body.isEmpty else { return nil }
                let line = String(body.prefix { !$0.isNewline }).trimmingCharacters(in: .whitespacesAndNewlines)
                let attributes = CSSearchableItemAttributeSet(contentType: .text)
                attributes.title = line.count <= 72 ? line : String(line.prefix(71)) + "…"
                attributes.contentDescription = body
                attributes.textContent = body
                attributes.contentCreationDate = shown.recordedAt
                attributes.contentModificationDate = shown.recordedAt
                attributes.keywords = ["Ramble", "OpenRamble", "take", "dictation"]
                let item = CSSearchableItem(
                    uniqueIdentifier: SpotlightIndexer.takeIdentifier(for: id),
                    domainIdentifier: SpotlightIndexer.domainIdentifier,
                    attributeSet: attributes
                )
                item.expirationDate = .distantFuture
                return item
            }
            guard !items.isEmpty else { return }
            CSSearchableIndex.default().indexSearchableItems(items) { _ in }
        }
    }

    struct Shown: Equatable {
        let text: String
        let recordedAt: Date
    }

    private let index: Index
    private var shown: [Take.ID: Shown] = [:]
    private var rebuilding: Task<Void, Never>?

    /// How many are sent before the page has its turn.
    private static let atOnce = 50

    init(index: Index = .system) {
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
        put(changed)
    }

    private func put(_ takes: [Take.ID: Shown]) {
        if takes.count > 1, let putMany = index.putMany { return putMany(takes) }
        for (id, take) in takes { index.put(id, take) }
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
            let ids = Array(shown.keys)
            for start in stride(from: 0, to: ids.count, by: Self.atOnce) {
                // A long History does not hold up the screen.
                if start > 0 { await Task.yield() }
                guard !Task.isCancelled else { return }
                // As they are now: one deleted meanwhile is not sent, and one
                // deleted later is removed after it was sent.
                var part: [Take.ID: Shown] = [:]
                for id in ids[start..<min(start + Self.atOnce, ids.count)] { part[id] = shown[id] }
                put(part)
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
