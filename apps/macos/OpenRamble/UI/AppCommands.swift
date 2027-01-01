import AppKit
import DictationCore
import SwiftUI

/// The menus at the top of the screen while Ramble is in front: what the keys
/// do, printed where a Mac shows its keys.
struct AppCommands: Commands {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.tr("Settings…")) { show(.settings(.dictation)) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            RecordCommands(state: state, show: show)
            Divider()
            Button(L10n.tr("Import audio or video…")) { ask(.chooseFiles) }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L10n.mac("Search")) { ask(.search) }
                .keyboardShortcut("f", modifiers: .command)
        }
        // In the View menu, in place of the rows that hide a toolbar and choose
        // its buttons. The strip at the top has one button, and it stays.
        CommandGroup(replacing: .toolbar) {
            Button(L10n.mac("Home")) { show(.page(.home)) }
                .keyboardShortcut("1", modifiers: .command)
            Button(L10n.tr("Dictionary")) { show(.page(.dictionary)) }
                .keyboardShortcut("2", modifiers: .command)
            Divider()
            // The keys that do it in the Mac's own apps.
            ToggleListCommand(state: state, show: show)
            CoverCommand(state: state)
        }
        CommandGroup(replacing: .help) {
            Button(L10n.mac("What’s New in Ramble")) {
                show(.whatsNew)
            }
            VoiceControlCommand(state: state, show: show)
            // The first minutes once more. Nothing of the person's is changed.
            Button(L10n.mac("Show me around")) { state.startOnboardingReplay() }
            Button(L10n.tr("How Ramble works")) { NSWorkspace.shared.open(RambleLinks.guide) }
            Button(L10n.mac("Give feedback on GitHub…")) { NSWorkspace.shared.open(RambleLinks.feedback) }
        }
    }

    /// The window carries it out once it is there.
    private func ask(_ request: HistoryRequest) {
        state.historyRequest = request
        show(.asItIs)
    }
}

/// The words in the window under bars, while somebody else looks at the screen.
/// Its tick changes, so it is a view of its own as well.
private struct CoverCommand: View {
    var state: AppState

    var body: some View {
        Toggle(L10n.mac("Hide the text"), isOn: state.binding(\.coverHistoryText))
    }
}

/// Yields ⌃⌘S when a global shortcut already saved it in an earlier version.
private struct ToggleListCommand: View {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some View {
        let key: KeyboardShortcut? = ShortcutPlan.isUsed(.controlCommandS, in: ShortcutKeys.all(state))
            ? nil : KeyboardShortcut("s", modifiers: [.command, .control])
        Button(L10n.mac("Show or hide the list")) { show(.turnTheList) }
            .keyboardShortcut(key)
    }
}

/// Yields ⇧⌘K when a global shortcut already saved it in an earlier version.
private struct VoiceControlCommand: View {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some View {
        if let label = VoiceControlSheet.menuTitle(for: L10n.shared.language) {
            let key: KeyboardShortcut? = ShortcutPlan.isUsed(.shiftCommandK, in: ShortcutKeys.all(state))
                ? nil : KeyboardShortcut("k", modifiers: [.command, .shift])
            Button(label) { show(.voiceControl) }
                .keyboardShortcut(key)
        }
    }
}

/// The rows that change with the recording and with the keys in Settings: a
/// view of their own, which is drawn again when those change.
private struct RecordCommands: View {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some View {
        Button(L10n.tr("Record")) {
            state.startNewRecording()
            show(.asItIs)
        }
        .keyboardShortcut("n", modifiers: .command)
        // The rest print the keys chosen in Settings, which work from any
        // app. ⌘M stays Minimize while a recording runs: in a meeting that
        // is how a person puts the window away.
        if state.systemAudioMode == .enabled {
            Button(L10n.mac("Record me and this Mac’s sound")) {
                state.startRecording()
                show(.asItIs)
            }
            .shortcutColumn(state.recordingShortcut)
            .disabled(state.meetingState != .idle)
        }
        ScreenRecordingCommand(state: state, show: show)
        if state.isRecordingInProgress {
            Button(L10n.mac("Bookmark this moment")) { state.dropMomentFlag() }
                .shortcutColumn(state.momentFlagShortcut)
        }
    }
}

/// The same choices and the same keys in File and in the menu bar icon.
struct ScreenRecordingCommand: View {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some View {
        Button(L10n.mac("Record the screen…")) {
            state.prepareScreenRecording()
            show(.page(.recordScreen))
        }
        .shortcutColumn(state.screenRecordingShortcut)
        .disabled(state.meetingState != .idle)
    }
}
