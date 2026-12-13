import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What a recorder does with a key press. Pure, so the rules are testable
/// without a keyboard.
enum ShortcutRecording {
    enum Outcome: Equatable {
        /// Recorded; stop listening.
        case commit(KeyCombination)
        /// Binding removed; stop listening.
        case clear
        /// Stop listening, change nothing.
        case cancel
        /// Not a shortcut anyone can use — keep listening and say why.
        case reject(String)
    }

    /// Escape leaves the field alone; Delete empties it. Both are what a
    /// person expects from every other recorder on the machine, and neither
    /// can be recorded as a shortcut because of it.
    static func outcome(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Outcome {
        let combination = KeyCombination(keyCode: keyCode, modifiers: modifiers)
        if keyCode == UInt16(kVK_Escape), combination.modifierFlags.isEmpty {
            return .cancel
        }
        if keyCode == UInt16(kVK_Delete) || keyCode == UInt16(kVK_ForwardDelete),
           combination.modifierFlags.isEmpty {
            return .clear
        }
        guard combination.isValid else {
            return .reject(L10n.tr("Add ⌘, ⌃ or ⌥ — a plain key would fire while you type."))
        }
        return .commit(combination)
    }
}

/// A shortcut field: click once, press the keys you want. While it listens
/// for keys its edge is the 3 pt ink line of a focused field.
struct ShortcutRecorder: View {
    @Binding var shortcut: KeyCombination?
    /// Shortcuts already spoken for elsewhere, with the name to blame.
    var reserved: [KeyCombination: String] = [:]

    @State private var isRecording = false
    @State private var isHovered = false
    @State private var problem: String?
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Button {
                isRecording.toggle()
                problem = nil
            } label: {
                LabelText(label)
                    .foregroundStyle(labelColor)
                    .padding(.horizontal, Bauspiel.Size.fieldPadding)
                    .frame(minWidth: 82, minHeight: Bauspiel.Size.control)
                    .background(pillBackground, in: shape)
                    .overlay {
                        shape.strokeBorder(pillBorder, lineWidth: isRecording ? Bauspiel.Line.fieldFocus : Bauspiel.Line.field)
                    }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isRecording)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isHovered)
            .accessibilityLabel(L10n.tr("Shortcut"))
            .accessibilityValue(shortcut?.displayString ?? L10n.tr("None"))
            .accessibilityHint(
                isRecording
                    ? L10n.tr("Press the keys you want. Escape cancels, Delete removes it.")
                    : L10n.tr("Activate, then press the keys you want")
            )

            if let problem {
                Text(problem)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.danger)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: isRecording) { _, recording in
            if recording { KeyCatcher.shared.start(handler: handle) } else { KeyCatcher.shared.stop() }
        }
        .onDisappear { KeyCatcher.shared.stop() }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
    }

    private var pillBackground: Color {
        isHovered && !isRecording ? Bauspiel.Palette.soft : Bauspiel.Palette.page
    }

    private var pillBorder: Color {
        if isRecording { return Bauspiel.Palette.ink }
        return contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider
    }

    private var label: String {
        if isRecording { return L10n.tr("Press keys") }
        return shortcut?.displayString ?? L10n.tr("Off")
    }

    private var labelColor: Color {
        if isRecording { return Bauspiel.Palette.ink }
        return shortcut == nil ? Bauspiel.Palette.grey : Bauspiel.Palette.ink
    }

    private func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        switch ShortcutRecording.outcome(keyCode: keyCode, modifiers: modifiers) {
        case let .commit(combination):
            if let owner = reserved[combination] {
                problem = L10n.tr("%@ is already %@.", String(describing: combination.displayString), String(describing: owner))
                return
            }
            shortcut = combination
            problem = nil
            isRecording = false
        case .clear:
            shortcut = nil
            problem = nil
            isRecording = false
        case .cancel:
            problem = nil
            isRecording = false
        case let .reject(reason):
            problem = reason
        }
    }
}

/// Catches the next key press for whoever is recording.
@MainActor
private final class KeyCatcher {
    static let shared = KeyCatcher()

    private var monitor: Any?

    func start(handler: @escaping (UInt16, NSEvent.ModifierFlags) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            handler(event.keyCode, event.modifierFlags)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
