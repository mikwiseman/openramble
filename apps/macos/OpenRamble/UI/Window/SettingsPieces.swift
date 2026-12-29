import DictationCore
import SwiftUI

// What the pages of Settings are made of, besides the controls of the window.

/// Rows that belong together stand in one calm block. Its edge ends the last of them, so that
/// one needs no line of its own.
struct SettingsBlock<Rows: View>: View {
    @ViewBuilder let rows: () -> Rows
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: WindowSize.rowRadius + RowGlow.inset, style: .continuous)
        VStack(alignment: .leading, spacing: 0, content: rows)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, -1)
            .background(Bauspiel.Palette.well.opacity(0.6), in: outline)
            .clipShape(outline)
            .overlay {
                if contrast == .increased {
                    outline.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
    }
}

/// What the rows under it are about.
struct SettingsHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 8)
            .padding(.leading, 16)
    }
}

/// A row that lights up: under the pointer, or because a search led to it.
struct RowGlow: View {
    static let inset: CGFloat = 4
    /// For the ring round a whole row. It stays inside the block, which ends at the edge of the row.
    static var ring: some InsettableShape {
        RoundedRectangle(cornerRadius: WindowSize.rowRadius + inset, style: .continuous).inset(by: 2 * inset)
    }

    let isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
            .fill(Bauspiel.Palette.wellHi)
            .padding(Self.inset)
            .opacity(isShown ? 1 : 0)
            .animation(still ? nil : Bauspiel.Motion.quick, value: isShown)
    }
}

/// A row that opens a page of its own, or what stands under it.
struct DoorRow: View {
    let title: String
    var hint: String?
    /// Whether what stands under it is open. A door to a page has no such state.
    var isOpen: Bool?
    let open: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: open) {
            SettingRow(title: title, hint: hint) {
                ToolIcon(symbol: isOpen == nil ? "chevron.right" : "chevron.down", size: 16)
                    .foregroundStyle(Bauspiel.Palette.caption)
                    .rotationEffect(.degrees(isOpen == true ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background { RowGlow(isShown: isHovered) }
        .focused($isFocused)
        .modifier(FocusRing(shape: RowGlow.ring, isShown: isFocused))
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(hint ?? "")
    }
}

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
        .padding(24)
        .frame(width: width)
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
