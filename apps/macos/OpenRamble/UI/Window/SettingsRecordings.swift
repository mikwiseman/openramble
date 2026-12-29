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
            if voices.isEmpty {
                RowFact(L10n.mac("None yet"))
            } else {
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
            ? L10n.mac("Name a person in a recording, and Ramble can remember their voice")
            : L10n.mac("Kept only on this Mac")
    }

    private func forget(_ voice: Voiceprint) {
        state.deleteVoiceprint(voice.id)
        problem = state.voiceprints.contains { $0.id == voice.id }
            ? L10n.mac("The voice of %@ was not deleted. Try again.", voice.name)
            : nil
    }
}
