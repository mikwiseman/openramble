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
