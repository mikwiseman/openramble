import SwiftUI

/// The screen's one primary action on a floating/window surface:
/// tinted prominent Liquid Glass on macOS 26+, solid ink block below 26
/// or when transparency is reduced / contrast is increased.
extension View {
    func prominentActionButtonStyle() -> some View {
        modifier(ProminentActionButtonModifier())
    }

    /// A window-level floating action (such as Back in Welcome):
    /// regular Liquid Glass capsule on macOS 26+, solid soft block below 26.
    func glassActionButtonStyle() -> some View {
        modifier(GlassActionButtonModifier())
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

private struct GlassActionButtonModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency, contrast != .increased {
            content
                .buttonStyle(.glass)
                .tint(.clear)
                .controlSize(.large)
        } else {
            content
                .buttonStyle(SoftButtonStyle())
        }
    }
}
