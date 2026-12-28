import DictationCore
import Foundation

/// One quiet offer shown in the small dictation window after a finished take,
/// leading straight to `VoicePage` (spoken voice or whisper lesson).
struct VoiceOffer: Equatable, Sendable {
    let id: UUID
    let kind: VoiceOfferKind
    let message: String
    let actionTitle: String
    let dismissTitle: String

    init(
        id: UUID = UUID(),
        kind: VoiceOfferKind,
        knowsVoice: Bool = false,
        language: AppLanguage = L10n.shared.language
    ) {
        self.id = id
        self.kind = kind
        message = VoiceOfferCopy.message(for: kind, language: language)
        actionTitle = Self.actionTitle(for: kind, knowsVoice: knowsVoice, language: language)
        dismissTitle = L10n.tr("Not now", language: language)
    }

    static func actionTitle(
        for kind: VoiceOfferKind,
        knowsVoice: Bool = false,
        language: AppLanguage = L10n.shared.language
    ) -> String {
        // The lesson begins with the voice and asks for the whisper behind it.
        if kind == .voice || kind == .firstWhisper && !knowsVoice {
            return L10n.mac("Teach it my voice…", language: language)
        }
        return L10n.mac("Now whisper it…", language: language)
    }

    /// Read once by VoiceOver when the offer appears.
    var accessibilityAnnouncement: String { message }
}
