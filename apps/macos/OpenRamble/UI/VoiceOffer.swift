import DictationCore
import Foundation

/// One quiet line on Home after a finished take, leading straight to `VoicePage`
/// (spoken voice or whisper lesson), or fetching the better model for a language. The
/// small window offers nothing.
struct VoiceOffer: Equatable, Sendable {
    let kind: VoiceOfferKind
    let message: String
    let actionTitle: String
    let dismissTitle: String?

    init(
        kind: VoiceOfferKind,
        knowsVoice: Bool = false,
        megabytes: Int = 0,
        language: AppLanguage = L10n.shared.language
    ) {
        self.kind = kind
        // What it costs stands beside the button, not behind it.
        message = VoiceOfferCopy.message(for: kind, language: language) + (
            kind.model != nil ? " " + Self.size(megabytes, language: language) : ""
        )
        actionTitle = Self.actionTitle(for: kind, knowsVoice: knowsVoice, language: language)
        dismissTitle = kind.model != nil ? L10n.tr("Not now", language: language) : nil
    }

    /// "One download, 995 MB."
    static func size(_ megabytes: Int, language: AppLanguage = L10n.shared.language) -> String {
        L10n.mac("One download, %@.", weight(megabytes, language), language: language)
    }

    /// In the first run, where one download is on its way already.
    static func extra(_ megabytes: Int, language: AppLanguage = L10n.shared.language) -> String {
        L10n.mac("One more download, %@, makes fewer mistakes. It can wait.", weight(megabytes, language), language: language)
    }

    /// With the letters that the language has for megabytes.
    private static func weight(_ megabytes: Int, _ language: AppLanguage) -> String {
        (Int64(megabytes) * 1_000_000).formatted(.byteCount(style: .file).locale(language.locale))
    }

    static func actionTitle(
        for kind: VoiceOfferKind,
        knowsVoice: Bool = false,
        language: AppLanguage = L10n.shared.language
    ) -> String {
        if kind.model != nil { return L10n.mac("Get it", language: language) }
        if kind == .onlyMe { return HearsChoice.onlyMe.title(language: language) }
        // The lesson begins with the voice and asks for the whisper behind it.
        if kind == .voice || kind == .firstWhisper && !knowsVoice {
            return L10n.mac("Add my voice…", language: language)
        }
        return L10n.mac("Add my whisper…", language: language)
    }
}
