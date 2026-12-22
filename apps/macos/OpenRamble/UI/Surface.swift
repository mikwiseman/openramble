import SwiftUI

extension View {
    /// A soft block in any shape, inside the content: a video's frame, a well.
    /// Increase Contrast gives it an edge.
    func contentSurface<S: Shape>(_ shape: S) -> some View {
        modifier(ContentSurfaceModifier(shape: shape))
    }
}

private struct ContentSurfaceModifier<S: Shape>: ViewModifier {
    let shape: S

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(Bauspiel.Palette.soft, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.stroke(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
    }
}

extension View {
    /// What stays above or below a list while it scrolls. On macOS 26 the rows
    /// fade out under it; earlier it stands on `ground`, and the rows end at it.
    @ViewBuilder
    func edgeBar(
        _ edge: VerticalEdge,
        on ground: some ShapeStyle = .bar,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) { content().background(ground) }
        }
    }
}
