import Foundation
import Observation

/// The languages the interface is written in: every language the voice model
/// understands, so nobody dictates in a language the app cannot speak back.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case russian = "ru"
    case bulgarian = "bg"
    case croatian = "hr"
    case czech = "cs"
    case danish = "da"
    case dutch = "nl"
    case estonian = "et"
    case finnish = "fi"
    case french = "fr"
    case german = "de"
    case greek = "el"
    case hebrew = "he"
    case hungarian = "hu"
    case italian = "it"
    case latvian = "lv"
    case lithuanian = "lt"
    case maltese = "mt"
    case polish = "pl"
    case portuguese = "pt"
    case romanian = "ro"
    case slovak = "sk"
    case slovenian = "sl"
    case spanish = "es"
    case swedish = "sv"
    case ukrainian = "uk"

    public var id: Self { self }

    /// The language's name in the language itself: the one name its speakers
    /// recognise whatever language the screen is in right now.
    public var title: String {
        switch self {
        case .english: return "English"
        case .russian: return "Русский"
        case .bulgarian: return "Български"
        case .croatian: return "Hrvatski"
        case .czech: return "Čeština"
        case .danish: return "Dansk"
        case .dutch: return "Nederlands"
        case .estonian: return "Eesti"
        case .finnish: return "Suomi"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .greek: return "Ελληνικά"
        case .hebrew: return "עברית"
        case .hungarian: return "Magyar"
        case .italian: return "Italiano"
        case .latvian: return "Latviešu"
        case .lithuanian: return "Lietuvių"
        case .maltese: return "Malti"
        case .polish: return "Polski"
        case .portuguese: return "Português"
        case .romanian: return "Română"
        case .slovak: return "Slovenčina"
        case .slovenian: return "Slovenščina"
        case .spanish: return "Español"
        case .swedish: return "Svenska"
        case .ukrainian: return "Українська"
        }
    }

    public var locale: Locale { Locale(identifier: rawValue) }

    /// Hebrew is written from the right; every window mirrors with it.
    public var isRightToLeft: Bool { self == .hebrew }

    /// Text takes its direction from its first letter. A Hebrew sentence that
    /// opens with a Latin name ("OpenRamble …", "macOS …") would therefore be
    /// laid out from the left, its full stop at the wrong end. A right-to-left
    /// mark in front draws nothing and gives the sentence its direction back.
    /// Text with no Hebrew in it, a product name or an English example, stays
    /// as it is.
    public func inItsDirection(_ text: String) -> String {
        guard isRightToLeft else { return text }
        var opensFromTheLeft = false
        for scalar in text.unicodeScalars {
            if Self.readsFromTheRight(scalar) { return opensFromTheLeft ? "\u{200F}" + text : text }
            if scalar.properties.isAlphabetic { opensFromTheLeft = true }
        }
        return text
    }

    /// Hebrew and Arabic letters, their presentation forms, and the mark itself.
    private static func readsFromTheRight(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x200F: return true
        default: return false
        }
    }

    /// The order of a list a person scans for their own language: by each
    /// language's own name, the Latin alphabet first, then Greek, Cyrillic and
    /// Hebrew. It never changes with the language the list is shown in, so a
    /// person who cannot read the screen still finds theirs in the same place.
    public static let listed: [AppLanguage] = [
        .czech, .danish, .german, .estonian, .english, .spanish, .french, .croatian,
        .italian, .latvian, .lithuanian, .hungarian, .maltese, .dutch, .polish,
        .portuguese, .romanian, .slovak, .slovenian, .finnish, .swedish,
        .greek, .bulgarian, .russian, .ukrainian, .hebrew,
    ]

    /// The first of the device's preferred languages the app speaks, or English.
    public static func preferred(by identifiers: [String]) -> AppLanguage {
        suggested(by: identifiers).first ?? .english
    }

    /// Every one of the device's preferred languages the app speaks, in the
    /// person's own order: the head of a language list, before all the rest.
    public static func suggested(by identifiers: [String]) -> [AppLanguage] {
        var found: [AppLanguage] = []
        for identifier in identifiers {
            let code = Locale(identifier: identifier).language.languageCode?.identifier
            if let language = code.flatMap(AppLanguage.init(rawValue:)), !found.contains(language) {
                found.append(language)
            }
        }
        return found
    }
}

/// One preference for SwiftUI, AppKit and messages produced off the main thread.
/// The registrar observes the UserDefaults-backed property without duplicating
/// its storage. Changing it redraws translated text without rebuilding windows
/// or losing an unfinished recording or edit.
public final class L10n: Observable, Sendable {
    public static let shared = L10n()
    public static let preferenceKey = "interfaceLanguage"
    private let observation = ObservationRegistrar()
    private let suiteName: String?

    public init(suiteName: String? = nil) { self.suiteName = suiteName }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    public var language: AppLanguage {
        get {
            observation.access(self, keyPath: \.language)
            return defaults.string(forKey: Self.preferenceKey)
                .flatMap(AppLanguage.init(rawValue:)) ?? .english
        }
        set {
            observation.withMutation(of: self, keyPath: \.language) {
                defaults.set(newValue.rawValue, forKey: Self.preferenceKey)
                // System-owned panels and permission prompts use this on the
                // next launch; the app's own text switches immediately.
                defaults.set([newValue.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    /// Until the person chooses, speak the Mac's language. Registered, not
    /// stored: the registration domain lives only in this process, so a Mac
    /// switched to another language is followed at the next launch, and a
    /// choice made in Settings outranks it. Called once by the app at launch —
    /// not by tests, which keep the English fallback whatever Mac runs them.
    public func followTheMacUntilChosen(preferredLanguages: [String] = Locale.preferredLanguages) {
        defaults.register(defaults: [
            Self.preferenceKey: AppLanguage.preferred(by: preferredLanguages).rawValue,
        ])
    }

    private static let words = LanguageBundles(in: .module)

    public static func tr(_ key: String, _ arguments: CVarArg..., language: AppLanguage? = nil) -> String {
        let selected = language ?? shared.language
        let format = (words[selected] ?? .module).localizedString(forKey: key, value: key, table: nil)
        return selected.inItsDirection(
            arguments.isEmpty ? format : String(format: format, locale: selected.locale, arguments: arguments))
    }
}

/// The folder with the words of each language. A screen asks for a hundred
/// words each time it is drawn, so a folder is looked for once and kept.
public final class LanguageBundles: @unchecked Sendable {
    private let resources: Bundle
    private let lock = NSLock()
    private var found: [AppLanguage: Bundle?] = [:]

    public init(in resources: Bundle) { self.resources = resources }

    /// `nil` where these resources do not speak the language.
    public subscript(language: AppLanguage) -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        if let known = found[language] { return known }
        let bundle = resources.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
        found[language] = .some(bundle)
        return bundle
    }
}
