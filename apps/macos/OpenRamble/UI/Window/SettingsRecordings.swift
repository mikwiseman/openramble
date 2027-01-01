import DictationCore
import SwiftUI

// The rows about recordings.

/// The people whose voices were saved from recordings. Each one can be
/// forgotten.
struct KnownVoicesRow: View {
    var state: AppState
    @State private var problem: String?

    var body: some View {
        let voices = state.voiceprints
        SettingRow(title: Setting.knownVoices.title, hint: problem ?? hint(isEmpty: voices.isEmpty)) {
            if !voices.isEmpty {
                ChangeWord(value: VoiceNames.value(voices.map(\.name)), name: Setting.knownVoices.title) {
                    ForEach(voices) { voice in
                        Button(L10n.mac("Delete the voice of %@", voice.name)) { forget(voice) }
                    }
                }
            }
        }
        .saysAloud(problem)
    }

    private func hint(isEmpty: Bool) -> String {
        isEmpty
            ? L10n.mac("Name a person in a recording, and Ramble can remember their voice.")
            : L10n.mac("Kept only on this Mac")
    }

    private func forget(_ voice: Voiceprint) {
        state.deleteVoiceprint(voice.id)
        problem = state.voiceprints.contains { $0.id == voice.id }
            ? L10n.mac("The voice of %@ was not deleted. Try again.", voice.name)
            : nil
    }
}

extension ScreenVideoQuality {
    func title(language: AppLanguage? = nil) -> String {
        let size = String(megabytesPerHour)
        return switch self {
        case .small: L10n.mac("Small file · ≈%@ MB/h", size, language: language)
        case .sharp: L10n.mac("Sharp · ≈%@ MB/h", size, language: language)
        case .best: L10n.mac("Best · ≈%@ MB/h", size, language: language)
        }
    }
}

struct VideoQualityRow: View {
    var state: AppState

    var body: some View {
        let title = Setting.videoQuality.title
        SettingRow(title: title, hint: L10n.mac("Estimated sizes for new screen recordings at 1080p.")) {
            ChoiceWord(
                name: title,
                options: ScreenVideoQuality.allCases,
                choice: state.binding(\.screenVideoQuality)
            ) { $0.title() }
        }
    }
}
