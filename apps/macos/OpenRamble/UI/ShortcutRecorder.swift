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

/// Tactile keycap-styled shortcut recorder: click once, press the keys you want.
struct ShortcutRecorder: View {
    @Binding var shortcut: KeyCombination?
    /// Shortcuts already spoken for elsewhere, with the name to blame.
    var reserved: [KeyCombination: String] = [:]

    @State private var isRecording = false
    @State private var isHovered = false
    @State private var problem: String?
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Button {
                isRecording.toggle()
                problem = nil
            } label: {
                Text(label)
                    .font(.system(size: 12.5, weight: shortcut != nil || isRecording ? .semibold : .medium).monospacedDigit())
                    .tracking(shortcut != nil && !isRecording ? 0.6 : 0)
                    .foregroundStyle(labelColor)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 82, minHeight: 28)
                    .background(pillBackground, in: shape)
                    .overlay {
                        shape.strokeBorder(pillBorder, lineWidth: isRecording ? 1.5 : 0.75)
                    }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRecording)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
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
                    .foregroundStyle(StatusColorRole.attention.color)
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
        RoundedRectangle(cornerRadius: 8, style: .continuous)
    }

    private var pillBackground: Color {
        if isRecording {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
        }
        if isHovered {
            return SurfacePalette.hoverFill(for: colorScheme)
        }
        return SurfacePalette.recessed(for: colorScheme)
    }

    private var pillBorder: Color {
        if isRecording { return .accentColor }
        if contrast == .increased { return .primary.opacity(0.45) }
        return colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.18 : 0.11)
            : Color.black.opacity(isHovered ? 0.15 : 0.09)
    }

    private var label: String {
        if isRecording { return L10n.tr("Press keys…") }
        return shortcut?.displayString ?? L10n.tr("Off")
    }

    private var labelColor: Color {
        if isRecording { return .accentColor }
        return shortcut == nil ? .secondary : .primary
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
