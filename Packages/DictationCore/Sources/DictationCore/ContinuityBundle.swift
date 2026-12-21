import CryptoKit
import Foundation

/// Self-contained, SHA-256 integrity-checked `.ramblepack` archive encoder and
/// decoder for zero-cloud AirDrop / Files / USB continuity between Mac and iPhone.
///
/// Binary layout:
/// - Bytes 0..<4:   ASCII magic `"ORPK"`
/// - Bytes 4..<8:   Format version (`UInt32` big-endian)
/// - Byte  8:       Compression flag (`0x01` = zlib compressed JSON payload)
/// - Bytes 9..<41:  Raw 32-byte `SHA256` digest of the encoded body bytes
/// - Bytes 41...:   Payload body bytes
///
/// Zero network APIs; local file I/O uses `LocalFile.read` and atomic `Data.write`.
public enum ContinuityBundle {
    public static let fileExtension = "ramblepack"
    public static let formatVersion = 1
    public static let jsonFormatIdentifier = "openramble.ramblepack.v1"

    private static let magicBytes: [UInt8] = [0x4F, 0x52, 0x50, 0x4B] // "ORPK"
    private static let headerSize = 4 + 4 + 1 + 32
    private static let compressionFlagZlib: UInt8 = 1
    /// Upper guard against corrupted decompression bombs (128 MiB).
    private static let maxDecodedPayloadBytes = 128 * 1024 * 1024

    public struct TakeItem: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var rambleID: UUID?
        public var createdAt: Date
        public var duration: TimeInterval
        public var text: String
        public var shapedText: String?
        public var shapeRecipeID: String?
        public var language: String?
        public var momentFlags: [MomentFlag]
        public var audioData: Data?
        public var audioFileExtension: String?

        public init(
            id: UUID = UUID(),
            rambleID: UUID? = nil,
            createdAt: Date,
            duration: TimeInterval,
            text: String,
            shapedText: String? = nil,
            shapeRecipeID: String? = nil,
            language: String? = nil,
            momentFlags: [MomentFlag] = [],
            audioData: Data? = nil,
            audioFileExtension: String? = nil
        ) {
            self.id = id
            self.rambleID = rambleID
            self.createdAt = createdAt
            self.duration = max(0, duration)
            self.text = text
            self.shapedText = shapedText
            self.shapeRecipeID = shapeRecipeID
            self.language = language
            self.momentFlags = momentFlags
            self.audioData = audioData
            self.audioFileExtension = audioFileExtension
        }
    }

    public struct VoiceLockMetadata: Codable, Sendable, Equatable {
        public var enrolledSeconds: Double
        public var sampleCount: Int
        public var prototypeCount: Int
        public var updatedAt: Date
        public var profile: VoiceLockProfile?

        public init(
            enrolledSeconds: Double,
            sampleCount: Int,
            prototypeCount: Int,
            updatedAt: Date = Date(),
            profile: VoiceLockProfile? = nil
        ) {
            self.enrolledSeconds = enrolledSeconds
            self.sampleCount = sampleCount
            self.prototypeCount = prototypeCount
            self.updatedAt = updatedAt
            self.profile = profile
        }
    }

    public struct Payload: Codable, Sendable, Equatable {
        public var bundleID: UUID
        public var createdAt: Date
        public var sourcePlatform: String
        public var takes: [TakeItem]
        public var dictionaryEntries: [DictionaryReplacement]
        public var snippets: [VoiceSnippet]
        public var voiceLock: VoiceLockMetadata?

        public init(
            bundleID: UUID = UUID(),
            createdAt: Date = Date(),
            sourcePlatform: String,
            takes: [TakeItem] = [],
            dictionaryEntries: [DictionaryReplacement] = [],
            snippets: [VoiceSnippet] = [],
            voiceLock: VoiceLockMetadata? = nil
        ) {
            self.bundleID = bundleID
            self.createdAt = createdAt
            self.sourcePlatform = sourcePlatform
            self.takes = takes
            self.dictionaryEntries = dictionaryEntries
            self.snippets = snippets
            self.voiceLock = voiceLock
        }
    }

    public struct DecodedBundle: Sendable, Equatable {
        public let formatVersion: Int
        public let sha256Hex: String
        public let payload: Payload

        public init(formatVersion: Int, sha256Hex: String, payload: Payload) {
            self.formatVersion = formatVersion
            self.sha256Hex = sha256Hex
            self.payload = payload
        }
    }

    public enum BundleError: Error, Sendable, Equatable, LocalizedError {
        case invalidMagic
        case unsupportedVersion(Int)
        case truncatedData
        case checksumMismatch(expected: String, actual: String)
        case payloadTooLarge
        case decodingFailed(String)
        case notAFileURL

        public var errorDescription: String? {
            switch self {
            case .invalidMagic:
                return "This file is not a valid .ramblepack continuity bundle."
            case let .unsupportedVersion(version):
                return "This .ramblepack bundle requires a newer version of OpenRamble (format \(version))."
            case .truncatedData:
                return "This .ramblepack bundle is incomplete or truncated."
            case .checksumMismatch:
                return "This .ramblepack bundle failed SHA-256 integrity verification."
            case .payloadTooLarge:
                return "This .ramblepack bundle exceeds the maximum safe decoded size."
            case let .decodingFailed(detail):
                return "Couldn't decode .ramblepack bundle: \(detail)"
            case .notAFileURL:
                return "Continuity bundles can only be read from and written to local files."
            }
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func encode(_ payload: Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let rawJSON = try encoder.encode(payload)
        let compressed = try (rawJSON as NSData).compressed(using: .zlib) as Data
        let digestBytes = Data(SHA256.hash(data: compressed))

        var output = Data()
        output.reserveCapacity(headerSize + compressed.count)
        output.append(contentsOf: magicBytes)
        var versionBE = UInt32(formatVersion).bigEndian
        withUnsafeBytes(of: &versionBE) { output.append(contentsOf: $0) }
        output.append(compressionFlagZlib)
        output.append(digestBytes)
        output.append(compressed)
        return output
    }

    public static func decode(_ data: Data) throws -> DecodedBundle {
        if data.count >= 4, Array(data.prefix(4)) == magicBytes {
            return try decodeBinaryORPK(data)
        }
        if let firstNonWhitespace = data.first(where: { !isJSONWhitespace($0) }),
           firstNonWhitespace == 0x7B { // '{'
            return try decodeJSONV1(data)
        }
        guard data.count >= headerSize else {
            throw BundleError.truncatedData
        }
        throw BundleError.invalidMagic
    }

    private static func decodeBinaryORPK(_ data: Data) throws -> DecodedBundle {
        guard data.count >= headerSize else {
            throw BundleError.truncatedData
        }

        let versionBytes = data.subdata(in: 4..<8)
        let rawVersion = versionBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let version = Int(rawVersion)
        guard version >= 1, version <= formatVersion else {
            throw BundleError.unsupportedVersion(version)
        }

        let compressionFlag = data[8]
        let expectedDigest = data.subdata(in: 9..<41)
        let body = data.subdata(in: headerSize..<data.count)
        let actualDigest = Data(SHA256.hash(data: body))

        let expectedHex = expectedDigest.map { String(format: "%02x", $0) }.joined()
        let actualHex = actualDigest.map { String(format: "%02x", $0) }.joined()
        guard expectedDigest == actualDigest else {
            throw BundleError.checksumMismatch(expected: expectedHex, actual: actualHex)
        }

        let jsonBytes: Data
        if compressionFlag == compressionFlagZlib {
            do {
                jsonBytes = try (body as NSData).decompressed(using: .zlib) as Data
            } catch {
                throw BundleError.decodingFailed(error.localizedDescription)
            }
        } else if compressionFlag == 0 {
            jsonBytes = body
        } else {
            throw BundleError.decodingFailed("unknown compression flag \(compressionFlag)")
        }

        guard jsonBytes.count <= maxDecodedPayloadBytes else {
            throw BundleError.payloadTooLarge
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let payload = try decoder.decode(Payload.self, from: jsonBytes)
            return DecodedBundle(formatVersion: version, sha256Hex: actualHex, payload: payload)
        } catch {
            throw BundleError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - Cross-platform openramble.ramblepack.v1 JSON decoder

    private struct CrossPlatformV1Envelope: Decodable {
        let format: String
        let schemaVersion: Int
        let payloadCRC32: UInt32?
        let payloadSHA256: String
        let payload: CrossPlatformV1Payload

        private enum CodingKeys: String, CodingKey {
            case format
            case schemaVersion = "schema_version"
            case payloadCRC32 = "payload_crc32"
            case payloadSHA256 = "payload_sha256"
            case payload
        }
    }

    private struct CrossPlatformV1Payload: Decodable {
        let exportedAtUnixSecs: Int64
        let sourceDeviceLabel: String?
        let takes: [CrossPlatformV1Take]
        let momentFlags: [CrossPlatformV1TakeFlags]
        let wordbook: [CrossPlatformV1WordBookItem]
        let voiceLock: CrossPlatformV1VoiceLockMetadata?

        private enum CodingKeys: String, CodingKey {
            case exportedAtUnixSecs = "exported_at_unix_secs"
            case sourceDeviceLabel = "source_device_label"
            case takes
            case momentFlags = "moment_flags"
            case wordbook
            case voiceLock = "voice_lock"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            exportedAtUnixSecs = try container.decode(Int64.self, forKey: .exportedAtUnixSecs)
            sourceDeviceLabel = try container.decodeIfPresent(String.self, forKey: .sourceDeviceLabel)
            takes = try container.decodeIfPresent([CrossPlatformV1Take].self, forKey: .takes) ?? []
            momentFlags = try container.decodeIfPresent([CrossPlatformV1TakeFlags].self, forKey: .momentFlags) ?? []
            wordbook = try container.decodeIfPresent([CrossPlatformV1WordBookItem].self, forKey: .wordbook) ?? []
            voiceLock = try container.decodeIfPresent(CrossPlatformV1VoiceLockMetadata.self, forKey: .voiceLock)
        }
    }

    private struct CrossPlatformV1Take: Decodable {
        let id: String
        let date: Double
        let text: String
        let audioFileName: String?

        private enum CodingKeys: String, CodingKey {
            case id
            case date
            case text
            case audioFileName
            case audioFileNameSnake = "audio_file_name"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            date = try container.decode(Double.self, forKey: .date)
            text = try container.decode(String.self, forKey: .text)
            audioFileName = try container.decodeIfPresent(String.self, forKey: .audioFileName)
                ?? container.decodeIfPresent(String.self, forKey: .audioFileNameSnake)
        }
    }

    private struct CrossPlatformV1TakeFlags: Decodable {
        let takeID: String
        let flags: [CrossPlatformV1MomentFlag]

        private enum CodingKeys: String, CodingKey {
            case takeID = "take_id"
            case flags
        }
    }

    private struct CrossPlatformV1MomentFlag: Decodable {
        let id: String
        let offsetMs: UInt64
        let label: String?
        let createdAtMs: Int64

        private enum CodingKeys: String, CodingKey {
            case id
            case offsetMs = "offset_ms"
            case label
            case createdAtMs = "created_at_ms"
        }
    }

    private struct CrossPlatformV1WordBookItem: Decodable {
        let id: String
        let spoken: String
        let written: String
        let inflects: Bool?
        let noAcousticBoost: Bool?
        let allowsPhoneticMatching: Bool?

        private enum CodingKeys: String, CodingKey {
            case id
            case spoken
            case written
            case inflects
            case noAcousticBoost = "no_acoustic_boost"
            case allowsPhoneticMatching = "allows_phonetic_matching"
        }
    }

    private struct CrossPlatformV1VoiceLockMetadata: Decodable {
        let profileID: String
        let enrolledAtUnixSecs: Int64
        let embeddingDim: UInt32
        let embeddingSHA256: String
        let threshold: Float
        let enabled: Bool

        private enum CodingKeys: String, CodingKey {
            case profileID = "profile_id"
            case enrolledAtUnixSecs = "enrolled_at_unix_secs"
            case embeddingDim = "embedding_dim"
            case embeddingSHA256 = "embedding_sha256"
            case threshold
            case enabled
        }
    }

    private static func decodeJSONV1(_ data: Data) throws -> DecodedBundle {
        guard data.count <= maxDecodedPayloadBytes else {
            throw BundleError.payloadTooLarge
        }

        let envelope: CrossPlatformV1Envelope
        do {
            envelope = try JSONDecoder().decode(CrossPlatformV1Envelope.self, from: data)
        } catch {
            throw BundleError.decodingFailed(error.localizedDescription)
        }

        guard envelope.format == jsonFormatIdentifier else {
            throw BundleError.invalidMagic
        }
        guard envelope.schemaVersion >= 1, envelope.schemaVersion <= formatVersion else {
            throw BundleError.unsupportedVersion(envelope.schemaVersion)
        }

        guard let rawPayloadSlice = extractTopLevelJSONValue(named: "payload", from: data) else {
            throw BundleError.decodingFailed("missing payload object")
        }
        let canonicalPayload = compactJSONWhitespace(rawPayloadSlice)

        if let expectedCRC = envelope.payloadCRC32 {
            let actualCRC = crc32IEEE(of: canonicalPayload)
            guard actualCRC == expectedCRC else {
                throw BundleError.checksumMismatch(
                    expected: String(format: "crc32:%08x", expectedCRC),
                    actual: String(format: "crc32:%08x", actualCRC)
                )
            }
        }

        let expectedSHA = envelope.payloadSHA256.lowercased()
        let actualSHA = sha256Hex(of: canonicalPayload)
        guard actualSHA == expectedSHA else {
            throw BundleError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
        }

        var flagsByTakeID: [String: [MomentFlag]] = [:]
        for group in envelope.payload.momentFlags {
            let mapped = group.flags.map { flag in
                MomentFlag(
                    id: UUID(uuidString: flag.id) ?? deterministicUUID(namespace: "flag", raw: flag.id),
                    offsetSeconds: TimeInterval(flag.offsetMs) / 1_000.0,
                    label: flag.label,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(flag.createdAtMs) / 1_000.0)
                )
            }
            flagsByTakeID[group.takeID, default: []].append(contentsOf: mapped)
        }

        let takes: [TakeItem] = envelope.payload.takes.map { take in
            let audioExt: String? = take.audioFileName.flatMap { name in
                let ext = URL(fileURLWithPath: name).pathExtension
                return ext.isEmpty ? nil : ext
            }
            return TakeItem(
                id: UUID(uuidString: take.id) ?? deterministicUUID(namespace: "take", raw: take.id),
                rambleID: nil,
                createdAt: Date(timeIntervalSinceReferenceDate: take.date),
                duration: 0,
                text: take.text,
                shapedText: nil,
                shapeRecipeID: nil,
                language: nil,
                momentFlags: flagsByTakeID[take.id] ?? [],
                audioData: nil,
                audioFileExtension: audioExt
            )
        }

        let dictionaryEntries: [DictionaryReplacement] = envelope.payload.wordbook.map { item in
            DictionaryReplacement(
                id: UUID(uuidString: item.id) ?? deterministicUUID(namespace: "wordbook", raw: item.id),
                spoken: item.spoken,
                written: item.written,
                inflects: item.inflects ?? true,
                noAcousticBoost: item.noAcousticBoost ?? false,
                allowsPhoneticMatching: item.allowsPhoneticMatching ?? true
            )
        }

        let voiceLock: VoiceLockMetadata? = envelope.payload.voiceLock.map { meta in
            VoiceLockMetadata(
                enrolledSeconds: 0,
                sampleCount: 0,
                prototypeCount: 0,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(meta.enrolledAtUnixSecs)),
                profile: nil
            )
        }

        let trimmedSource = envelope.payload.sourceDeviceLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourcePlatform = (trimmedSource?.isEmpty == false ? trimmedSource : nil) ?? "OpenRamble"
        let payload = Payload(
            bundleID: deterministicUUID(namespace: "bundle", raw: actualSHA),
            createdAt: Date(timeIntervalSince1970: TimeInterval(envelope.payload.exportedAtUnixSecs)),
            sourcePlatform: sourcePlatform,
            takes: takes,
            dictionaryEntries: dictionaryEntries,
            snippets: [],
            voiceLock: voiceLock
        )
        return DecodedBundle(formatVersion: envelope.schemaVersion, sha256Hex: actualSHA, payload: payload)
    }

    private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// Standard IEEE 802.3 CRC-32 matching `core/ramble-history/src/continuity.rs`.
    private static func crc32IEEE(of data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(0) &- (crc & 1)
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    /// Stable UUID derived from a non-UUID cross-platform identifier so repeated
    /// imports deduplicate deterministically.
    private static func deterministicUUID(namespace: String, raw: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("\(jsonFormatIdentifier):\(namespace):\(raw)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 marker
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Extracts the exact raw UTF-8 slice for a top-level object member value without
    /// altering field order, number literals, or string escapes.
    private static func extractTopLevelJSONValue(named targetKey: String, from data: Data) -> Data? {
        let bytes = Array(data)
        let count = bytes.count
        var index = 0

        func skipWhitespace() {
            while index < count, isJSONWhitespace(bytes[index]) {
                index += 1
            }
        }

        func readStringLiteralRange() -> Range<Int>? {
            guard index < count, bytes[index] == 0x22 else { return nil } // '"'
            let start = index
            index += 1
            var escaped = false
            while index < count {
                let byte = bytes[index]
                index += 1
                if escaped {
                    escaped = false
                } else if byte == 0x5C { // '\'
                    escaped = true
                } else if byte == 0x22 { // '"'
                    return start..<index
                }
            }
            return nil
        }

        func skipValue() -> Bool {
            skipWhitespace()
            guard index < count else { return false }
            switch bytes[index] {
            case 0x22: // '"'
                return readStringLiteralRange() != nil
            case 0x7B, 0x5B: // '{' or '['
                var depth = 0
                var inString = false
                var escaped = false
                while index < count {
                    let byte = bytes[index]
                    index += 1
                    if inString {
                        if escaped {
                            escaped = false
                        } else if byte == 0x5C {
                            escaped = true
                        } else if byte == 0x22 {
                            inString = false
                        }
                    } else {
                        if byte == 0x22 {
                            inString = true
                        } else if byte == 0x7B || byte == 0x5B {
                            depth += 1
                        } else if byte == 0x7D || byte == 0x5D {
                            depth -= 1
                            if depth == 0 {
                                return true
                            }
                        }
                    }
                }
                return false
            default:
                let start = index
                while index < count {
                    let byte = bytes[index]
                    if isJSONWhitespace(byte) || byte == 0x2C || byte == 0x7D || byte == 0x5D {
                        break
                    }
                    index += 1
                }
                return index > start
            }
        }

        skipWhitespace()
        guard index < count, bytes[index] == 0x7B else { return nil } // '{'
        index += 1

        while index < count {
            skipWhitespace()
            if index < count, bytes[index] == 0x7D { return nil } // '}'

            guard let keyRange = readStringLiteralRange() else { return nil }
            let keyData = Data(bytes[keyRange])
            let decodedKey = try? JSONDecoder().decode(String.self, from: keyData)

            skipWhitespace()
            guard index < count, bytes[index] == 0x3A else { return nil } // ':'
            index += 1

            skipWhitespace()
            let valueStart = index
            guard skipValue() else { return nil }
            let valueEnd = index

            if decodedKey == targetKey {
                return Data(bytes[valueStart..<valueEnd])
            }

            skipWhitespace()
            guard index < count else { return nil }
            if bytes[index] == 0x2C { // ','
                index += 1
            } else if bytes[index] == 0x7D { // '}'
                return nil
            } else {
                return nil
            }
        }
        return nil
    }

    /// Strips insignificant JSON whitespace outside strings so pretty-printed
    /// `serde_json::to_vec_pretty` output reproduces the exact `serde_json::to_vec` bytes.
    private static func compactJSONWhitespace(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                out.append(byte)
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
            } else {
                if isJSONWhitespace(byte) { continue }
                out.append(byte)
                if byte == 0x22 {
                    inString = true
                }
            }
        }
        return out
    }

    @discardableResult
    public static func write(_ payload: Payload, to fileURL: URL) throws -> String {
        guard fileURL.isFileURL else { throw BundleError.notAFileURL }
        let encoded = try encode(payload)
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoded.write(to: fileURL, options: .atomic)
        let digest = encoded.subdata(in: 9..<41)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func read(from fileURL: URL) throws -> DecodedBundle {
        guard fileURL.isFileURL else { throw BundleError.notAFileURL }
        let data = try LocalFile.read(fileURL)
        return try decode(data)
    }
}
