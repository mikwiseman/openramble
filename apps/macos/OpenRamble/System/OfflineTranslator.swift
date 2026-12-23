import Foundation
import NaturalLanguage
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
            return L10n.tr("Translation runs on this Mac. Download the languages once in System Settings → General → Language & Region.")
        case .unsupportedOS:
            return L10n.tr("Translation needs macOS 15 or later.")
        case .languagePackRequired:
            return L10n.tr("Download this language first in System Settings → General → Language & Region.")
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
    public var id: String { code }

    /// The language's name in the language the app is shown in.
    public var displayName: String {
        let locale = L10n.shared.language.locale
        let name = locale.localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    public static let supported = ["en", "ru", "es", "fr", "de", "it", "pt", "ja", "zh-Hans", "he"]
        .map(OfflineTranslationLanguage.init(code:))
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
                    L10n.mac("On macOS 15, translate in Ramble’s window.")
                )
            case .supported:
                throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.languagePackRequired.userMessage)
            case .unsupported:
                throw OfflineTranslationError.unavailable(L10n.tr("macOS can’t translate between these two languages."))
            @unknown default:
                throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.languagePackRequired.userMessage)
            }
        }
        #endif

        throw OfflineTranslationError.unavailable(OfflineTranslationAvailability.unsupportedOS.userMessage)
    }

    static func inferredSourceLanguage(for text: String, fallbackTarget: String) -> Locale.Language {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let recognized = NLLanguageRecognizer.dominantLanguage(for: trimmed),
           recognized != .undetermined {
            return Locale.Language(identifier: recognized.rawValue)
        }

        var cyrillic = 0
        var hebrew = 0
        var kana = 0
        var cjk = 0
        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0590...0x05FF: hebrew += 1
            case 0x3040...0x30FF: kana += 1
            case 0x4E00...0x9FFF: cjk += 1
            default: break
            }
        }
        if cyrillic > 0 && cyrillic >= hebrew {
            return Locale.Language(identifier: "ru")
        }
        if hebrew > 0 {
            return Locale.Language(identifier: "he")
        }
        if kana > 0 {
            return Locale.Language(identifier: "ja")
        }
        if cjk > 0 {
            return Locale.Language(identifier: "zh-Hans")
        }
        return Locale.Language(identifier: "en")
    }
}
