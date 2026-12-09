import DictationCore
import Foundation

// AppKit-only files use the same strings and preference as dictation notices.
typealias L10n = DictationCore.L10n
typealias AppLanguage = DictationCore.AppLanguage

extension DictationCore.L10n {
    /// A word only the Mac app says. The app's own `Glossary` table is read
    /// first, then the shared one, so the Mac can name things its own way
    /// without changing what the other apps say.
    static func mac(_ key: String, _ arguments: CVarArg..., language: AppLanguage? = nil) -> String {
        let selected = language ?? shared.language
        let format = MacGlossary.format(for: key, language: selected) ?? tr(key, language: selected)
        return selected.inItsDirection(
            arguments.isEmpty ? format : String(format: format, locale: selected.locale, arguments: arguments))
    }
}

/// The Mac's own languages, in the person's order. `Locale.preferredLanguages`
/// stops answering with them once a language is chosen inside OpenRamble,
/// because that choice is stored as this app's `AppleLanguages`. macOS's own
/// windows and questions, and the head of the language list, follow the Mac.
enum MacLanguages {
    static var preferred: [String] {
        // The person's own setting, then one set for every user of this Mac
        // (a managed Mac), and only then what this process was told.
        (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])
            ?? (CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) as? [String])
            ?? Locale.preferredLanguages
    }
}

private enum MacGlossary {
    private final class Anchor {}
    private static let missing = "\u{0}"

    static func format(for key: String, language: AppLanguage) -> String? {
        let resources = Bundle(for: Anchor.self)
        guard let path = resources.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return nil }
        let value = bundle.localizedString(forKey: key, value: missing, table: "Glossary")
        return value == missing ? nil : value
    }
}
