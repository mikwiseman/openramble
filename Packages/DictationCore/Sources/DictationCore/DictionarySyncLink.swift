import Foundation

/// Compact, zero-cloud encoding for moving a dictionary and voice snippets
/// between Mac, iPhone, and local AI tools via `openramble://dictionary?...`
/// deep links, QR codes, or Apple Continuity Handoff.
public enum DictionarySyncLink {
    public static let scheme = "openramble"
    public static let host = "dictionary"
    public static let currentVersion = 1

    /// Continuity Handoff activity type shared by macOS and iOS (local Bluetooth LE
    /// / peer-to-peer Wi-Fi, zero cloud).
    public static let handoffActivityType = "is.waiwai.dictation.dictionary"

    /// Local-only Darwin/Distributed notification posted when the CLI updates
    /// the Mac dictionary so the running app reloads live without restarting.
    public static let changeNotificationName = "is.waiwai.dictation.dictionaryDidChange"

    /// Local-only Distributed notification posted when a recording finishes
    /// transcribing on this Mac so local automations can react immediately.
    public static let recordingCompletedNotificationName = "is.waiwai.dictation.recordingCompleted"

    /// Local-only Distributed notification posted by `openramble listen` to ask
    /// the running Mac app to begin a hands-free take (zero sockets).
    public static let listenRequestNotificationName = "is.waiwai.dictation.listenRequest"

    /// Local-only Distributed notification posted when a dictated take is archived
    /// to History. Carries only the entry UUID in `object` — never dictated text.
    public static let dictationCompletedNotificationName = "is.waiwai.dictation.dictationCompleted"

    /// Practical upper bound for a single camera-scannable QR code. Larger
    /// dictionaries still sync cleanly via AirDrop, Handoff, or a `.json` file.
    public static let recommendedQRMaxLength = 1800

    /// Conservative payload cap for Continuity Handoff `userInfo`.
    public static let maxHandoffBytes = 64 * 1024

    /// Guard against pathological compressed URLs.
    private static let maxDecodedBytes = 2 * 1024 * 1024

    public enum SyncLinkError: Error, LocalizedError, Equatable, Sendable {
        case notADictionaryLink
        case newerVersion(Int)
        case invalidPayload
        case payloadTooLarge

        public var errorDescription: String? {
            switch self {
            case .notADictionaryLink:
                return L10n.tr("This link is not an OpenRamble dictionary sync link.")
            case let .newerVersion(version):
                return L10n.tr("This dictionary link needs a newer version of OpenRamble (format %@).", String(describing: version))
            case .invalidPayload:
                return L10n.tr("The dictionary sync link couldn't be read.")
            case .payloadTooLarge:
                return L10n.tr("The dictionary is too large for a single link. Share it as a JSON file instead.")
            }
        }
    }

    public static func isDictionaryURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == host
    }

    /// Encodes replacements and voice snippets into a compressed `openramble://dictionary` link.
    public static func encode(
        _ replacements: [DictionaryReplacement],
        snippets: [VoiceSnippet] = []
    ) throws -> URL {
        let json = try compactJSON(replacements, snippets: snippets)
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "v", value: String(currentVersion)),
            URLQueryItem(name: "z", value: base64URLEncode(compressed)),
        ]
        guard let url = components.url else {
            throw SyncLinkError.invalidPayload
        }
        return url
    }

    /// Decodes an `openramble://dictionary` URL into a dictionary + snippets bundle.
    public static func decode(_ url: URL) throws -> DictionaryTransfer.BundleContent {
        guard isDictionaryURL(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SyncLinkError.notADictionaryLink
        }
        let items = Dictionary(
            (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, latest in latest }
        )
        if let rawVersion = items["v"] {
            guard let version = Int(rawVersion), version >= 1 else {
                throw SyncLinkError.invalidPayload
            }
            guard version <= currentVersion else {
                throw SyncLinkError.newerVersion(version)
            }
        }

        let jsonData: Data
        if let encodedZ = items["z"], !encodedZ.isEmpty {
            guard let raw = base64URLDecode(encodedZ) else {
                throw SyncLinkError.invalidPayload
            }
            jsonData = try decompressPayload(raw)
        } else if let encodedJ = items["j"], !encodedJ.isEmpty {
            guard let raw = base64URLDecode(encodedJ), raw.count <= maxDecodedBytes else {
                throw SyncLinkError.invalidPayload
            }
            jsonData = raw
        } else {
            throw SyncLinkError.invalidPayload
        }

        return try DictionaryTransfer.readBundle(jsonData)
    }

    /// Compact payload for Continuity Handoff (`NSUserActivity.userInfo`).
    public static func handoffPayload(
        _ replacements: [DictionaryReplacement],
        snippets: [VoiceSnippet] = []
    ) throws -> Data {
        let json = try compactJSON(replacements, snippets: snippets)
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        guard compressed.count <= maxHandoffBytes else {
            throw SyncLinkError.payloadTooLarge
        }
        return compressed
    }

    public static func decodeHandoffPayload(_ data: Data) throws -> DictionaryTransfer.BundleContent {
        let jsonData = try decompressPayload(data)
        return try DictionaryTransfer.readBundle(jsonData)
    }

    /// Produces minimal minified JSON using the exact `DictionaryTransfer` v1 envelope
    /// so sync links and Handoff payloads stay tiny.
    private static func compactJSON(
        _ replacements: [DictionaryReplacement],
        snippets: [VoiceSnippet]
    ) throws -> Data {
        let pretty = try DictionaryTransfer.export(replacements, snippets: snippets)
        let obj = try JSONSerialization.jsonObject(with: pretty)
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func decompressPayload(_ raw: Data) throws -> Data {
        if let inflated = try? (raw as NSData).decompressed(using: .zlib) as Data,
           inflated.count <= maxDecodedBytes {
            return inflated
        }
        // Standard RFC 1950 zlib stream (e.g. Python `zlib.compress`) starts with a
        // 2-byte header (CMF 0x78) and ends with a 4-byte Adler-32 trailer. Strip
        // those and decompress the inner raw deflate stream.
        if raw.count > 6, raw[raw.startIndex] == 0x78 {
            let inner = raw.subdata(in: (raw.startIndex + 2)..<(raw.endIndex - 4))
            if let inflated = try? (inner as NSData).decompressed(using: .zlib) as Data,
               inflated.count <= maxDecodedBytes {
                return inflated
            }
        }
        throw SyncLinkError.invalidPayload
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }
}
