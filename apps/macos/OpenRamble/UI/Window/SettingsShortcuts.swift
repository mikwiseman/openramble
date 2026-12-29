import AppKit
import DictationCore
import SwiftUI

// The rows about keys that work in every app, and what else can start a
// dictation.

/// The five shortcuts, each with the row it stands in.
@MainActor
enum ShortcutKeys {
    /// What every row has now.
    static func all(_ state: AppState) -> [(row: Setting, keys: KeyCombination?)] {
        [
            (row: .recordKeys, keys: state.recordingShortcut),
            (row: .screenKeys, keys: state.screenRecordingShortcut),
            (row: .momentKeys, keys: state.momentFlagShortcut),
            (row: .pasteKeys, keys: state.lastTakeShortcut),
            (row: .editKeys, keys: state.editSelectionShortcut),
        ]
    }
}

/// A shortcut as an underlined word. A click waits for new keys; meanwhile the
/// row says how to answer and offers to take the keys away or to bring back
/// those it came with. What is wrong with the keys just pressed is said there
/// too.
struct KeysRow: View {
    var state: AppState
    let setting: Setting
    let path: ReferenceWritableKeyPath<AppState, KeyCombination?>
    /// The keys the app comes with.
    let standard: KeyCombination?
    /// What the keys need before they do anything.
    var hint: String?

    @State private var owner = UUID()
    @State private var isRecording = false
    @State private var problem: String?
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let keys = state[keyPath: path]
        SettingRow(title: setting.title, hint: problem ?? (isRecording ? ShortcutRecorder.howToAnswer : hint)) {
            if isRecording {
                if keys != standard {
                    Button(L10n.tr("Reset to default")) { take(standard) }.buttonStyle(.pill(.quiet))
                }
                if keys != nil {
                    Button(L10n.tr("Remove")) { take(nil) }.buttonStyle(.pill(.quiet))
                }
            }
            word(for: keys)
        }
        .saysAloud(problem)
        .onChange(of: isRecording) { _, isRecording in
            if isRecording {
                KeyCatcher.shared.start(for: owner, handler: handle) { self.isRecording = false }
            } else {
                KeyCatcher.shared.stop(for: owner)
            }
            // The app's own shortcuts rest while a row waits for keys.
            state.isRecordingShortcut = KeyCatcher.shared.isListening
        }
        // Another window or app has the keyboard: the row waits no longer.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            isRecording = false
        }
        .onDisappear {
            KeyCatcher.shared.stop(for: owner)
            state.isRecordingShortcut = KeyCatcher.shared.isListening
        }
    }

    private func word(for keys: KeyCombination?) -> some View {
        let text = isRecording ? L10n.tr("Press keys") : keys?.displayString ?? L10n.tr("Off")
        return Button {
            isRecording.toggle()
            problem = nil
        } label: {
            Text(text)
                .written(WindowType.textStrong)
                .underlined(WindowType.textStrong, isLit: isHovered || isRecording)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 4), isShown: isFocused))
        .fixedSize()
        .onHover { isHovered = $0 }
        .accessibilityLabel(setting.title)
        .accessibilityValue(text)
        .accessibilityHint(isRecording ? ShortcutRecorder.howToAnswer : L10n.tr("Activate, then press the keys you want"))
    }

    /// The row keeps waiting when the keys belong to another one.
    private func take(_ keys: KeyCombination?) {
        let taken = ShortcutPlan.taken(ShortcutKeys.all(state), except: setting)
        problem = ShortcutRecording.assign(keys, to: state.binding(path), reserved: taken)
        isRecording = problem != nil
    }

    private func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        switch ShortcutRecording.outcome(keyCode: keyCode, modifiers: modifiers) {
        case let .commit(keys): take(keys)
        case .clear: take(nil)
        case .cancel:
            problem = nil
            isRecording = false
        case let .reject(reason): problem = reason
        }
    }
}

/// Choices in the "Dictate with the mouse or a remote" menu, shared with Settings search.
enum ClickerChoice: CaseIterable, Sendable {
    case mouseSideButtons
    case bluetoothClicker
    case both
    case off

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .mouseSideButtons: L10n.tr("Mouse side buttons", language: language)
        case .bluetoothClicker: L10n.tr("Presentation remote", language: language)
        case .both: L10n.mac("Both", language: language)
        case .off: L10n.tr("Off", language: language)
        }
    }
}

/// Buttons in the hand instead of a key.
struct ClickerRow: View {
    @ObservedObject var triggers: HardwareTriggerController

    var body: some View {
        SettingRow(title: Setting.clicker.title, hint: hint) {
            ChangeWord(value: value, name: Setting.clicker.title) {
                Toggle(ClickerChoice.mouseSideButtons.title(), isOn: Binding(
                    get: { triggers.isMouseSideButtonsEnabled },
                    set: { triggers.setMouseSideButtonsEnabled($0) }
                ))
                Toggle(ClickerChoice.bluetoothClicker.title(), isOn: Binding(
                    get: { triggers.isBluetoothClickerEnabled },
                    set: { triggers.setBluetoothClickerEnabled($0) }
                ))
            }
        }
    }

    private var value: String {
        switch (triggers.isMouseSideButtonsEnabled, triggers.isBluetoothClickerEnabled) {
        case (false, false): ClickerChoice.off.title()
        case (true, false): ClickerChoice.mouseSideButtons.title()
        case (false, true): ClickerChoice.bluetoothClicker.title()
        case (true, true): ClickerChoice.both.title()
        }
    }

    private var hint: String? {
        var lines: [String] = []
        if triggers.isMouseSideButtonsEnabled {
            lines.append(L10n.tr("Hold Back or Forward to dictate. While this is on, they no longer go back and forward."))
        }
        if triggers.isBluetoothClickerEnabled {
            lines.append(L10n.mac("Press Page Up on the remote to start dictating. Press it again to finish."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
