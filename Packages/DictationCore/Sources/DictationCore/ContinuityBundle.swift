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
        guard data.count >= headerSize else {
            throw BundleError.truncatedData
        }
        guard Array(data.prefix(4)) == magicBytes else {
            throw BundleError.invalidMagic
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
