import DictationCore
import Foundation
import LocalASR

/// The line under words that were whispered, for the AI apps the person picked.
/// It says how they sounded, never why, and stands nowhere but in that app.
extension AppState {
    func setWhisperNote(_ isOn: Bool, forBundleIdentifier identifier: String) {
        var next = whisperNotePolicy
        next.setEnabled(isOn, forBundleIdentifier: identifier)
        whisperNotePolicy = next
    }

    func whisperNotes() -> WhisperNoteSource {
        WhisperNoteSource(
            isWanted: { [weak self] in self?.whisperNotePolicy.isEnabled(for: $0) == true },
            listen: { OreWhisperFinder.parts(of: $0) },
            line: { [weak self] note, text in
                // In the language of the words it stands under, where Ramble has it.
                let spoken = self.flatMap { WrittenLanguage.code(of: text, keyboards: $0.keyboardLanguages()) }
                let code = spoken.flatMap { Locale.Language(identifier: $0).languageCode?.identifier }
                return Self.line(for: note, language: code.flatMap(AppLanguage.init(rawValue:)))
            }
        )
    }

    static func line(for note: WhisperNote, language: AppLanguage? = nil) -> String {
        let quotes = note.quotes.map { L10n.mac("\"%@\"", $0, language: language) }
        return L10n.mac("↳ whispered: %@", quotes.joined(separator: ", "), language: language)
    }
}

extension WhisperNotePolicy {
    /// A damaged preference picks no app.
    static func saved(in defaults: UserDefaults) -> WhisperNotePolicy {
        defaults.data(forKey: RoadmapKeys.whisperNotePolicy).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
            ?? WhisperNotePolicy()
    }
}
