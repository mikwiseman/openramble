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
        // With ⌘ alone nearly every key means something already: ⌘C, ⌘W, ⌘Q.
        // A shortcut works from any app, so it would take the key from all.
        if combination.modifierFlags == .command, keyCode != UInt16(kVK_Escape), !combination.isFunctionKey {
            return .reject(L10n.tr("Add ⌃ or ⌥. With ⌘ alone the key would stop working in other apps."))
        }
        return .commit(combination)
    }
}

/// One shortcut of the list: what it does and its keys. While it waits for new
/// ones, the row says how to answer and offers the keys it came with. What is
/// wrong with the keys just pressed is said in the same place.
struct ShortcutRow: View {
    let title: String
    var detail: String?
    let symbol: String
    @Binding var shortcut: KeyCombination?
    let standard: KeyCombination?
    /// Shortcuts already spoken for elsewhere, with the name to blame.
    let reserved: [KeyCombination: String]
    /// Some row is waiting for keys: the app's own shortcuts rest meanwhile.
    @Binding var isListening: Bool

    @State private var problem: String?
    @State private var isRecording = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(
                title: title,
                detail: problem ?? (isRecording ? ShortcutRecorder.howToAnswer : detail),
                symbol: symbol
            ) {
                ShortcutRecorder(
                    name: title,
                    shortcut: $shortcut,
                    reserved: reserved,
                    problem: $problem,
                    isRecording: $isRecording,
                    isListening: $isListening
                )
            }
            if isRecording, shortcut != standard {
                Button(L10n.tr("Reset to default")) {
                    problem = ShortcutRecording.assign(standard, to: $shortcut, reserved: reserved)
                    isRecording = problem != nil
                }
                .buttonStyle(SoftButtonStyle())
                .padding(.leading, BlockDivider.words)
                .padding(.trailing, 16)
                .padding(.bottom, 10)
            }
        }
    }
}

extension ShortcutRecording {
    /// Takes the keys unless another row has them, and says whose they are.
    static func assign(
        _ keys: KeyCombination?,
        to shortcut: Binding<KeyCombination?>,
        reserved: [KeyCombination: String]
    ) -> String? {
        if let keys, let owner = reserved[keys] {
            return L10n.tr("%@ is already %@.", String(describing: keys.displayString), String(describing: owner))
        }
        shortcut.wrappedValue = keys
        return nil
    }
}

/// A shortcut field: click once, press the keys you want. While it listens
/// for keys its edge is the 3 pt ink line of a focused field.
struct ShortcutRecorder: View {
    static var howToAnswer: String { L10n.tr("Press the keys you want. Escape cancels, Delete removes it.") }

    /// What the shortcut does, for VoiceOver.
    let name: String
    @Binding var shortcut: KeyCombination?
    let reserved: [KeyCombination: String]
    @Binding var problem: String?
    @Binding var isRecording: Bool
    @Binding var isListening: Bool

    @State private var owner = UUID()
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
        .accessibilityLabel(name)
        .accessibilityValue(label)
        .accessibilityHint(
            isRecording
                ? Self.howToAnswer
                : L10n.tr("Activate, then press the keys you want")
        )
        .onChange(of: isRecording) { _, recording in
            if recording {
                KeyCatcher.shared.start(for: owner, handler: handle) { isRecording = false }
            } else {
                KeyCatcher.shared.stop(for: owner)
            }
            isListening = KeyCatcher.shared.isListening
        }
        .onChange(of: problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
        // Another window or app has the keyboard: this field waits no longer.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            isRecording = false
        }
        .onDisappear {
            KeyCatcher.shared.stop(for: owner)
            isListening = KeyCatcher.shared.isListening
        }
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
            problem = ShortcutRecording.assign(combination, to: $shortcut, reserved: reserved)
            isRecording = problem != nil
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

/// Catches the next key press for whoever is recording. One field listens at a
/// time: the next one to start tells the last one that it no longer does.
@MainActor
final class KeyCatcher {
    static let shared = KeyCatcher()

    private var monitor: Any?
    private var owner: UUID?
    private var lost: (() -> Void)?

    var isListening: Bool { owner != nil }

    func start(for next: UUID, handler: @escaping (UInt16, NSEvent.ModifierFlags) -> Void, lost tell: @escaping () -> Void) {
        let last = owner == next ? nil : lost
        end()
        owner = next
        lost = tell
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            handler(event.keyCode, event.modifierFlags)
            return nil
        }
        last?()
    }

    /// Only the field that listens can stop listening.
    func stop(for asked: UUID) {
        guard asked == owner else { return }
        end()
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        owner = nil
        lost = nil
    }
}
