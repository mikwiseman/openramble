import DictationCore
import SwiftUI

// What the rows of Settings are made of, besides the controls of the window.

/// Something that is so and is not changed here.
struct RowFact: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .written(WindowType.text, Bauspiel.Palette.secondary)
            .multilineTextAlignment(.trailing)
    }
}

/// How far a download is, in the place of the row's control.
struct RowProgress: View {
    let name: String
    let fraction: Double
    let label: String?

    var body: some View {
        HStack(spacing: 10) {
            if let label {
                Text(label)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            BlockProgress(fraction: fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(label ?? fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// A switch for one value of the app. A row of its own, so that a change draws
/// this row again and not the page.
struct SettingSwitch: View {
    var state: AppState
    let title: String
    let path: ReferenceWritableKeyPath<AppState, Bool>
    var hint: String?

    var body: some View {
        // Read here, so that a change from elsewhere draws the row again.
        let _ = state[keyPath: path]
        SwitchRow(title: title, hint: hint, isOn: state.binding(path))
    }
}

/// A sentence about something that went wrong or was done, on the page it
/// belongs to.
struct ProblemNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .written(WindowType.text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
    }
}

extension View {
    /// What went wrong in a row stands under its name. A screen reader says it
    /// at once.
    func saysAloud(_ problem: String?) -> some View {
        onChange(of: problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }
}

/// Something that does not fit a row: a small sheet over the page.
struct SettingsSheet<Content: View>: View {
    let title: String
    var width: CGFloat = 520
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .written(WindowType.wordsLong)
                .accessibilityAddTraits(.isHeader)
            content()
            HStack {
                Spacer(minLength: 0)
                Button(L10n.tr("Done")) { dismiss() }
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: width)
        .background(Bauspiel.Palette.sheet)
        .onExitCommand { dismiss() }
        .followingInterfaceLanguage()
    }
}

/// Words to be typed or copied into a terminal.
struct TerminalWords: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Bauspiel.Palette.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
            // A command reads from the left in every language.
            .environment(\.layoutDirection, .leftToRight)
    }
}
