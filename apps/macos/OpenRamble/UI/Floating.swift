import AppKit
import SwiftUI

// Two layers. What is read lies on paper, still and solid. What is pressed floats over it and is
// the Mac's own Liquid Glass: Ramble draws no glass of its own. Glass never lies on glass, so
// whatever stands inside something that floats lies flat.

/// Who gets glass: macOS 26 and later, unless the person asked for less to see through or for
/// more contrast. Everybody else gets paper with an edge.
enum Floating {
    static func isGlass(isOpaque: Bool, contrast: ColorSchemeContrast) -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        return !isOpaque && contrast != .increased
    }
}

extension EnvironmentValues {
    /// Buttons here stand on something that floats already, or in a row of a list.
    @Entry var pillsLieFlat = false
}

extension View {
    /// Floats over the page. `tint` is for the one thing that a page is for, and `answersPress`
    /// for what is itself a button.
    func floats<Outline: InsettableShape>(
        in outline: Outline = Capsule(style: .circular), tint: Color? = nil, answersPress: Bool = false
    ) -> some View {
        modifier(Floats(outline: outline, tint: tint, answersPress: answersPress))
    }
}

private struct Floats<Outline: InsettableShape>: ViewModifier {
    let outline: Outline
    let tint: Color?
    let answersPress: Bool
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), Floating.isGlass(isOpaque: isOpaque, contrast: contrast) {
            content.glassEffect(Glass.regular.tint(tint).interactive(answersPress), in: outline)
        } else {
            let shade = scheme == .light ? 1.0 : 0
            content.background {
                outline
                    .fill(tint ?? Bauspiel.Palette.raised)
                    .shadow(color: .black.opacity(0.05 * shade), radius: 1, y: 1)
                    .shadow(color: .black.opacity(0.06 * shade), radius: 10, y: 6)
                    .overlay {
                        outline.strokeBorder(
                            contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline,
                            lineWidth: Bauspiel.Line.contrastEdge
                        )
                    }
            }
        }
    }
}

/// Things that float beside each other. In one group the Mac draws them at once, and lets them
/// run into each other when they come close.
struct FloatingGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

// MARK: - The dock

/// What can be done with a page, in one piece of glass at its foot. The words scroll under it.
/// Every page that has something to do has it here and nowhere else.
struct Dock<Content: View>: View {
    static var height: CGFloat { 52 }

    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 4, content: content)
            .padding(.horizontal, 8)
            .frame(height: Self.height)
            .environment(\.pillsLieFlat, true)
            .floats()
    }
}

extension View {
    /// Lays a dock at the foot of a page that scrolls. What is written there ends above it and
    /// goes on under it.
    func dock<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        modifier(HasDock(bar: content))
    }
}

private struct HasDock<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar
    @Environment(\.windowShape) private var shape

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Dock(content: bar)
                .padding(.leading, shape.side)
                // Without the list, Record lies in the corner beside it.
                .padding(.trailing, shape.showsList ? shape.side : WindowShape.recordCorner)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .bottom) { SheetFade(edge: .bottom, height: 72, closed: 0.1) }
        }
    }
}

// MARK: - The ground under the list

/// What the list stands on: the Mac's own ground for a sidebar, which takes its colour from what
/// lies behind the window. The Mac makes it solid by itself where the person asked for that.
struct SidebarGround: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let ground = NSVisualEffectView()
        ground.material = .sidebar
        ground.blendingMode = .behindWindow
        ground.state = .followsWindowActiveState
        return ground
    }

    func updateNSView(_ ground: NSVisualEffectView, context: Context) {}
}
