import SwiftUI

/// The small arrow that puts one setting back the way it came.
///
/// Per setting rather than one "reset everything" button, keeping layout
/// positions rock-solid while adding crisp hover acknowledgement.
struct RevertToDefault: View {
    let isChanged: Bool
    let revert: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: revert) {
            ToolIcon(symbol: "arrow.uturn.backward")
                .foregroundStyle(isHovered && isChanged ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .frame(width: 24, height: 24)
                .background(
                    isHovered && isChanged ? Bauspiel.Palette.soft : .clear,
                    in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isChanged)
        .opacity(isChanged ? 1 : 0)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isHovered)
        .accessibilityLabel(L10n.tr("Reset to default"))
        .accessibilityHidden(!isChanged)
        .help(L10n.tr("Reset to default"))
    }
}

/// One settings row: a name, its control, and the arrow that undoes it.
struct SettingRow<Control: View>: View {
    let title: String
    let isChanged: Bool
    let revert: () -> Void
    @ViewBuilder var control: () -> Control

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                control()
                RevertToDefault(isChanged: isChanged, revert: revert)
            }
        } label: {
            Text(title)
        }
    }
}
