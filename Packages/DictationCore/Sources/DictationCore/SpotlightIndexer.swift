import Foundation
#if canImport(CoreSpotlight)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

/// Opt-in on-device Spotlight indexing for recordings, dictations, and iOS takes.
///
/// Indexing is strictly local to the device's Spotlight index and is disabled
/// by default. Turning the setting off removes every OpenRamble item from
/// Spotlight immediately. Zero network access, zero cloud sync.
public enum SpotlightIndexer {
    public static let domainIdentifier = "is.waiwai.dictation.library"

    public static func recordingIdentifier(for id: UUID) -> String {
        "openramble.recording.\(id.uuidString)"
    }

    public static func dictationIdentifier(for id: UUID) -> String {
        "openramble.dictation.\(id.uuidString)"
    }

    public static func takeIdentifier(for id: UUID) -> String {
        "openramble.take.\(id.uuidString)"
    }

    /// Parses a Spotlight unique identifier back into a kind and UUID.
    public enum ItemReference: Equatable, Sendable {
        case recording(UUID)
        case dictation(UUID)
        case take(UUID)
    }

    public static func parseIdentifier(_ identifier: String) -> ItemReference? {
        if let raw = identifier.removingPrefix("openramble.recording."), let id = UUID(uuidString: raw) {
            return .recording(id)
        }
        if let raw = identifier.removingPrefix("openramble.dictation."), let id = UUID(uuidString: raw) {
            return .dictation(id)
        }
        if let raw = identifier.removingPrefix("openramble.take."), let id = UUID(uuidString: raw) {
            return .take(id)
        }
        return nil
    }

    /// Plain-text searchable body capped so huge transcripts remain snappy in Spotlight.
    public static func searchableSnippet(from text: String, maxCharacters: Int = 16_000) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters else { return trimmed }
        return String(trimmed.prefix(maxCharacters))
    }

    public static func indexRecording(
        id: UUID,
        title: String,
        transcript: String,
        summary: MeetingSummary? = nil,
        speakers: [String] = [],
        date: Date
    ) {
        #if canImport(CoreSpotlight)
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        var combined = transcript
        if let summary, !summary.overview.isEmpty {
            combined = summary.overview + "\n\n" + transcript
        }
        let body = searchableSnippet(from: combined)
        guard !body.isEmpty || !title.isEmpty else { return }

        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title.isEmpty ? "Ramble Recording" : title
        attributes.contentDescription = body
        attributes.textContent = body
        attributes.contentCreationDate = date
        attributes.contentModificationDate = date
        attributes.keywords = Array(Set(["Ramble", "OpenRamble", "transcript", "recording"] + speakers))

        let item = CSSearchableItem(
            uniqueIdentifier: recordingIdentifier(for: id),
            domainIdentifier: domainIdentifier,
            attributeSet: attributes
        )
        item.expirationDate = .distantFuture
        CSSearchableIndex.default().indexSearchableItems([item]) { _ in }
        #endif
    }

    public static func indexDictation(id: UUID, text: String, date: Date) {
        #if canImport(CoreSpotlight)
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let body = searchableSnippet(from: text)
        guard !body.isEmpty else { return }

        let title = firstLineTitle(from: body, fallback: "Ramble Dictation")
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.contentDescription = body
        attributes.textContent = body
        attributes.contentCreationDate = date
        attributes.contentModificationDate = date
        attributes.keywords = ["Ramble", "OpenRamble", "dictation"]

        let item = CSSearchableItem(
            uniqueIdentifier: dictationIdentifier(for: id),
            domainIdentifier: domainIdentifier,
            attributeSet: attributes
        )
        item.expirationDate = .distantFuture
        CSSearchableIndex.default().indexSearchableItems([item]) { _ in }
        #endif
    }

    public static func indexTake(id: UUID, text: String, date: Date) {
        #if canImport(CoreSpotlight)
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let body = searchableSnippet(from: text)
        guard !body.isEmpty else { return }

        let title = firstLineTitle(from: body, fallback: "Ramble Dictation")
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.contentDescription = body
        attributes.textContent = body
        attributes.contentCreationDate = date
        attributes.contentModificationDate = date
        attributes.keywords = ["Ramble", "OpenRamble", "take", "dictation"]

        let item = CSSearchableItem(
            uniqueIdentifier: takeIdentifier(for: id),
            domainIdentifier: domainIdentifier,
            attributeSet: attributes
        )
        item.expirationDate = .distantFuture
        CSSearchableIndex.default().indexSearchableItems([item]) { _ in }
        #endif
    }

    public static func remove(identifiers: [String]) {
        #if canImport(CoreSpotlight)
        guard !identifiers.isEmpty, CSSearchableIndex.isIndexingAvailable() else { return }
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers) { _ in }
        #endif
    }

    public static func removeAll() {
        #if canImport(CoreSpotlight)
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { _ in }
        #endif
    }

    static func firstLineTitle(from text: String, fallback: String) -> String {
        let line = text
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !line.isEmpty else { return fallback }
        if line.count <= 72 { return line }
        return String(line.prefix(71)) + "…"
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
