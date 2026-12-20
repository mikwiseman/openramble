import SwiftUI

/// The screen's one primary action on a floating/window surface:
/// tinted prominent Liquid Glass on macOS 26+, solid ink block below 26
/// or when transparency is reduced / contrast is increased.
extension View {
    func prominentActionButtonStyle() -> some View {
        modifier(ProminentActionButtonModifier())
    }
}

private struct ProminentActionButtonModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency, contrast != .increased {
            content
                .buttonStyle(.glassProminent)
                .tint(Bauspiel.Palette.ink)
                .controlSize(.large)
        } else {
            content
                .buttonStyle(InkButtonStyle())
        }
    }
}
