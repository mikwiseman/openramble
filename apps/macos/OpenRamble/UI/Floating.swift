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
                    .fill(Bauspiel.Palette.raised)
                    .shadow(color: .black.opacity(0.05 * shade), radius: 1, y: 1)
                    .shadow(color: .black.opacity(0.06 * shade), radius: 10, y: 6)
                    .overlay { outline.fill(tint ?? .clear) }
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
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 4, content: content)
            .padding(.horizontal, (DockSize.height - WindowSize.pill) / 2)
            .frame(height: DockSize.height)
            .environment(\.pillsLieFlat, true)
            .floats()
            .accessibilityElement(children: .contain)
    }
}

/// Record has the same height and the same foot, so that everything at the foot of the window
/// stands on one line.
enum DockSize {
    /// No wider than its buttons and a line of sound are taken in at one look. Every dock has this
    /// width, and one middle with the words over it.
    static let width: CGFloat = 520
    static let height: CGFloat = 52
    /// Under it, to the edge of the window.
    static let foot: CGFloat = 16
    /// Between two things that float beside or over each other.
    static let gap: CGFloat = 10
    /// Over it, before the words begin to go away.
    static let head: CGFloat = 32
    /// All that it takes of the foot of a page.
    static let room = foot + height + head
    /// How far down from there the words go away. They are gone before the middle of the dock, where
    /// its own words stand.
    static let fade: CGFloat = 45
}

/// What Record takes from the dock of a page while there is no list to hold it.
struct DockRoom: Equatable {
    /// At its end, where Record lies beside it.
    var end: CGFloat = 0
    /// Over it, where Record has more to say than fits beside it.
    var over: CGFloat = 0
}

extension EnvironmentValues {
    @Entry var dockRoom = DockRoom()
}

/// Says to the window that the page has a dock, so that Record makes room for it.
struct PageHasDock: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

extension View {
    /// Lays a dock at the foot of a page that scrolls. What is written there ends above it and
    /// goes on under it. It has the same width also where it holds little, so that a button has the
    /// same place on every page: a `Spacer` or the line of a sound fills it.
    func dock<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        modifier(HasDock(bar: content))
    }
}

private struct HasDock<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar
    @Environment(\.windowShape) private var shape
    @Environment(\.dockRoom) private var room

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Dock(content: bar)
                    .frame(maxWidth: DockSize.width)
                    // With Record at its end, both together stand in the middle.
                    .padding(.trailing, room.end)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, shape.side)
                    .padding(.top, DockSize.head + room.over)
                    .padding(.bottom, DockSize.foot)
                    .background(alignment: .bottom) { DockFade(over: room.over) }
            }
            .preference(key: PageHasDock.self, value: true)
    }
}

/// The words grow pale as they come near to what floats at the foot, and behind it there are none:
/// half a line under glass would still be read.
struct DockFade: View {
    /// Room for something that floats over the dock.
    var over: CGFloat = 0

    var body: some View {
        let height = DockSize.room + over
        SheetFade(edge: .bottom, height: height, closed: 1 - DockSize.fade / height)
    }
}

// MARK: - The ground under the list

/// What the list and the first run stand on: glass that shows what lies behind the window, dense
/// enough to read on. Before macOS 26, and for whoever asked for less to see through, it is the
/// Mac's own ground for a sidebar, which turns solid by itself.
struct SidebarGround: View {
    /// How much of the window's own colour is in the glass. With less, the small grey lines are
    /// under 4.5:1 where a dark or a glaring part of the desk lies behind them.
    static let paper = 0.65

    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast
    /// The first run has no small grey lines, so more of the desk may show.
    var paper = SidebarGround.paper

    var body: some View {
        if #available(macOS 26.0, *), Floating.isGlass(isOpaque: isOpaque, contrast: contrast) {
            Color.clear
                .glassEffect(Glass.regular.tint(Bauspiel.Palette.ground.opacity(paper)), in: .rect)
                .accessibilityHidden(true)
        } else {
            SystemGround().accessibilityHidden(true)
        }
    }

    private struct SystemGround: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let ground = NSVisualEffectView()
            ground.material = .sidebar
            ground.blendingMode = .behindWindow
            ground.state = .followsWindowActiveState
            return ground
        }

        func updateNSView(_ ground: NSVisualEffectView, context: Context) {}
    }
}
