import Foundation

/// One locally saved speaker voiceprint (a 256-dim L2-normalized embedding
/// centroid plus the name the person chose for that speaker).
///
/// Stored strictly on this device, excluded from cloud backup, and removable
/// with one click. Never uploaded or shared.
public struct Voiceprint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var embedding: [Float]
    public var sampleCount: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        embedding: [Float],
        sampleCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.sampleCount = sampleCount
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        embedding = try c.decode([Float].self, forKey: .embedding)
        sampleCount = try c.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 1
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/// On-disk store for named local Voiceprints (`voiceprints.json`).
public struct VoiceprintStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> [Voiceprint] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        LocalFile.hardenPrivateFile(at: fileURL)
        guard let data = try? LocalFile.read(fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Voiceprint].self, from: data)) ?? []
    }

    public func save(_ voiceprints: [Voiceprint]) throws {
        if voiceprints.isEmpty {
            try clear()
            return
        }
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(voiceprints), to: fileURL)
    }

    public func clear() throws {
        try LocalFile.removeWithLeftovers(at: fileURL)
    }

    /// Saves a new named Voiceprint or updates an existing one with the same
    /// case-insensitive name by computing a weighted running centroid.
    @discardableResult
    public func upsert(name: String, embedding: [Float], now: Date = Date()) throws -> [Voiceprint] {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, let normalized = SpeakerClustering.l2Normalize(embedding) else {
            return load()
        }
        // The very same sound under another name was a slip of the keyboard.
        // Both would fit it equally well next time.
        var existing = load().filter {
            $0.embedding != normalized || $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
        }
        if let index = existing.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }),
           existing[index].embedding.count == normalized.count {
            let prev = existing[index]
            let weight = Float(max(1, prev.sampleCount))
            let blended = zip(prev.embedding, normalized).map { ($0 * weight + $1) / (weight + 1) }
            existing[index].name = cleanName
            existing[index].embedding = SpeakerClustering.l2Normalize(blended) ?? normalized
            existing[index].sampleCount = prev.sampleCount + 1
            existing[index].updatedAt = now
        } else {
            existing.append(Voiceprint(name: cleanName, embedding: normalized, sampleCount: 1, updatedAt: now))
        }
        existing.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        try save(existing)
        return existing
    }

    @discardableResult
    public func delete(id: UUID) throws -> [Voiceprint] {
        let known = load()
        let others = known.filter { $0.id != id }
        // A file that can't be read holds other people's voices all the same.
        if others.count != known.count { try save(others) }
        return others
    }
}
