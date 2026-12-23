import DictationCore
import SwiftUI

/// The File and Edit menus: what the keys do while a Ramble window is in
/// front, printed where a Mac shows its keys.
struct AppCommands: Commands {
    @ObservedObject var state: AppState
    let openHistory: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // The round button of History: this voice alone, and no questions.
            Button(L10n.tr("Voice note")) {
                openHistory()
                state.startNewRecording()
            }
            .keyboardShortcut("n", modifiers: .command)
            // The keys of these two are chosen in Settings and work from any app.
            Button(L10n.tr("Start recording")) { state.startRecording() }
                .shortcutColumn(state.recordingShortcut)
                .disabled(state.meetingState != .idle)
            Button(L10n.tr("Record screen…")) { state.prepareScreenRecording() }
                .shortcutColumn(state.screenRecordingShortcut)
                .disabled(state.meetingState != .idle)
            Divider()
            Button(L10n.tr("Import audio or video…")) { ask(.chooseFiles) }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L10n.mac("Search History")) { ask(.search) }
                .keyboardShortcut("f", modifiers: .command)
        }
    }

    private func ask(_ request: HistoryRequest) {
        state.historyRequest = request
        openHistory()
    }
}
