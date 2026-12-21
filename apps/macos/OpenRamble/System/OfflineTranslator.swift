import Foundation
#if canImport(Translation)
import Translation
#endif

/// Availability of strictly on-device macOS Translation packs.
public enum OfflineTranslationAvailability: Sendable, Equatable {
    case available
    case unsupportedOS
    case languagePackRequired

    public var userMessage: String {
        switch self {
        case .available:
            return L10n.tr("On-device translation is ready.")
        case .unsupportedOS:
            return L10n.tr("Offline translation requires macOS 15 or newer.")
        case .languagePackRequired:
            return L10n.tr("Download the on-device language pack in System Settings → General → Language & Region → Translation Languages.")
        }
    }
}

public enum OfflineTranslationError: Error, LocalizedError, Sendable, Equatable {
    case unavailable(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .unavailable(message): return message
        case let .failed(message): return message
        }
    }
}

/// Curated target language choices for offline translation.
public struct OfflineTranslationLanguage: Identifiable, Hashable, Sendable {
    public let code: String
    public let displayName: String
    public var id: String { code }

    public static let supported: [OfflineTranslationLanguage] = [
        OfflineTranslationLanguage(code: "en", displayName: "English"),
        OfflineTranslationLanguage(code: "ru", displayName: "Russian"),
        OfflineTranslationLanguage(code: "es", displayName: "Spanish"),
        OfflineTranslationLanguage(code: "fr", displayName: "French"),
        OfflineTranslationLanguage(code: "de", displayName: "German"),
        OfflineTranslationLanguage(code: "it", displayName: "Italian"),
        OfflineTranslationLanguage(code: "pt", displayName: "Portuguese"),
        OfflineTranslationLanguage(code: "ja", displayName: "Japanese"),
        OfflineTranslationLanguage(code: "zh-Hans", displayName: "Chinese (Simplified)"),
        OfflineTranslationLanguage(code: "he", displayName: "Hebrew"),
    ]
}

/// Strictly offline translation boundary. Zero network calls.
public protocol OfflineTranslating: Sendable {
    var availability: OfflineTranslationAvailability { get }
    func translate(_ text: String, targetLanguageCode: String) async throws -> String
}

/// Default macOS local translation service.
///
/// Uses Apple's on-device `Translation` framework when installed language packs are
/// available on macOS 15+, and otherwise surfaces clear offline guidance without ever
/// opening a network connection.
public struct SystemOfflineTranslator: OfflineTranslating {
    public init() {}

    public var availability: OfflineTranslationAvailability {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return .available
        }
        #endif
        return .unsupportedOS
    }

    public func translate(_ text: String, targetLanguageCode: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            let availabilityChecker = LanguageAvailability()
            let targetLocale = Locale.Language(identifier: targetLanguageCode)
            let status = try await availabilityChecker.status(for: trimmed, to: targetLocale)
            switch status {
            case .installed:
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    let sourceLocale = Self.inferredSourceLanguage(for: trimmed, fallbackTarget: targetLanguageCode)
                    let session = TranslationSession(installedSource: sourceLocale, target: targetLocale)
                    let response = try await session.translate(trimmed)
                    return response.targetText
                }
                #endif
                // On macOS 15, installed packs execute through SwiftUI `.translationTask`.
                throw OfflineTranslationError.unavailable(
                    L10n.tr("Use Translate inside History on macOS 15 to run the installed on-device language pack.")
                )
            case .supported:
                throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.languagePackRequired.userMessage)
            case .unsupported:
                throw OfflineTranslationError.unavailable(L10n.tr("This language pair is not supported for offline translation."))
            @unknown default:
                throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.languagePackRequired.userMessage)
            }
        }
        #endif

        throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.unsupportedOS.userMessage)
    }

    private static func inferredSourceLanguage(for text: String, fallbackTarget: String) -> Locale.Language {
        var cyrillic = 0
        var hebrew = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0590...0x05FF: hebrew += 1
            case 0x0041...0x005A, 0x0061...0x007A: latin += 1
            default: break
            }
        }
        if cyrillic > latin && cyrillic > hebrew {
            return Locale.Language(identifier: "ru")
        }
        if hebrew > latin && hebrew > cyrillic {
            return Locale.Language(identifier: "he")
        }
        if fallbackTarget.lowercased().hasPrefix("en") {
            return Locale.Language(identifier: "ru")
        }
        return Locale.Language(identifier: "en")
    }
}
