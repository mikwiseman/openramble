import AppKit
import SwiftUI

// Two layers. What is read lies on paper, still and solid. What is pressed floats over it and is
// the Mac's own Liquid Glass: Ramble draws no glass of its own. Glass never lies on glass, so
// whatever stands inside something that floats lies flat, and what floats over the list is paper.

/// Who gets glass: macOS 26 and later, unless the person asked for less to see through or for
/// more contrast. Everybody else gets paper with an edge.
enum Floating {
    static func isGlass(isOpaque: Bool, contrast: ColorSchemeContrast) -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        return !isOpaque && contrast != .increased
    }

    /// Whether glass that answers the press also answers the pointer. Where it doesn't, a grey
    /// block says that the pointer is there.
    static let answersPointer: Bool = {
        if #available(macOS 27.0, *) { return true }
        return false
    }()

    /// Shadow opacities for a floating paper sheet (`paperWithEdge`).
    /// Inside macOS 26 glass in the dark the glass lifts it; on macOS 14 and 15
    /// (and when glass is off) dark paper still needs a real shadow over dark surfaces.
    static func paperShadow(scheme: ColorScheme, isOnGlass: Bool) -> (near: Double, wide: Double) {
        if scheme == .light { return (0.05, 0.06) }
        return isOnGlass ? (0, 0) : (0.28, 0.36)
    }
}

extension EnvironmentValues {
    /// Buttons here stand on something that floats already, in a card, or in a row of a list.
    @Entry var pillsLieFlat = false
}

extension View {
    /// Floats over the page. `paper` is a sheet that lies on the glass, for what is read. `tint` is
    /// for the one main button, and `answersPress` for what is itself a button. `isOnGlass` says that
    /// glass lies under it: then it is only paper, and glass again as soon as it stands on the page.
    func floats<Outline: InsettableShape>(
        in outline: Outline = Capsule(style: .circular), paper: Color? = nil, tint: Color? = nil,
        isOnGlass: Bool = false, answersPress: Bool = false
    ) -> some View {
        modifier(Floats(
            outline: outline, paper: paper, tint: tint, isOnGlass: isOnGlass, answersPress: answersPress
        ))
    }
}

private struct Floats<Outline: InsettableShape>: ViewModifier {
    let outline: Outline
    let paper: Color?
    let tint: Color?
    let isOnGlass: Bool
    let answersPress: Bool
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), Floating.isGlass(isOpaque: isOpaque, contrast: contrast) {
            // A tint would not do for the paper: it only colours the glass, and in the dark that
            // turns light over something white.
            content
                .background {
                    if isOnGlass {
                        paperWithEdge(paper ?? Bauspiel.Palette.raised, isOnGlass: true)
                            // In the dark no shade lifts it, so it is as light as the glass beside it.
                            .overlay { if scheme == .dark { outline.fill(Bauspiel.Palette.wellHi) } }
                    } else {
                        outline.fill(paper ?? .clear)
                    }
                }
                // One modifier for both, so that what is held down stays the same view on its way
                // from the list to the page.
                .glassEffect(isOnGlass ? Glass.identity : Glass.regular.tint(tint).interactive(answersPress), in: outline)
        } else {
            content.background { paperWithEdge(tint ?? Bauspiel.Palette.raised, isOnGlass: false) }
        }
    }

    private func paperWithEdge(_ colour: Color, isOnGlass: Bool) -> some View {
        let shadow = Floating.paperShadow(scheme: scheme, isOnGlass: isOnGlass)
        return outline
            .fill(colour)
            .shadow(color: .black.opacity(shadow.near), radius: 1, y: 1)
            .shadow(color: .black.opacity(shadow.wide), radius: 10, y: 6)
            .overlay {
                outline.strokeBorder(
                    contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline,
                    lineWidth: Bauspiel.Line.contrastEdge
                )
            }
    }
}

// MARK: - What floats over other apps

extension View {
    /// Floats over other apps, in a window that is clear for `FloatingPanel.margin` round it. It is
    /// read, so paper lies in the glass, and the glass ends in a clear rim.
    func floatsOverApps<Outline: InsettableShape>(in outline: Outline) -> some View {
        modifier(FloatsOverApps(outline: outline))
    }
}

private struct FloatsOverApps<Outline: InsettableShape>: ViewModifier {
    let outline: Outline
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), Floating.isGlass(isOpaque: isOpaque, contrast: contrast) {
            // A view of its own under the words. The reeds move thirty times a second, and nothing
            // of the glass is drawn again for them.
            content.background { GroundOverApps(outline: outline) }
        } else {
            content.floats(in: outline)
        }
    }
}

@available(macOS 26.0, *)
private struct GroundOverApps<Outline: InsettableShape>: View {
    let outline: Outline
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        paper
            .overlay { light }
            .glassEffect(.regular, in: outline)
            .overlay { ShadeOutside(outline: outline, isDark: scheme == .dark) }
            .accessibilityHidden(true)
    }

    /// Goes over into the clear rim. Thin sheets, each half a point smaller than the one under it,
    /// make that soft edge: a blur would be worked out again with everything that moves over it.
    private var paper: some View {
        let sheets = 6
        let sheet = 1 - pow(1 - PaperOnGlass.share, 1 / Double(sheets))
        return ZStack {
            ForEach(0..<sheets, id: \.self) { number in
                outline
                    .inset(by: PaperOnGlass.rim + CGFloat(number) / 2)
                    .fill(Bauspiel.Palette.page.opacity(sheet))
            }
        }
    }

    /// Light falls on the rim from above, and a little of it comes back from below.
    private var light: some View {
        let (top, side, foot) = scheme == .dark ? (0.5, 0.12, 0.26) : (0.85, 0.25, 0.5)
        return outline.strokeBorder(
            LinearGradient(
                stops: [
                    Gradient.Stop(color: .white.opacity(top), location: 0),
                    Gradient.Stop(color: .white.opacity(side), location: 0.45),
                    Gradient.Stop(color: .white.opacity(side), location: 0.7),
                    Gradient.Stop(color: .white.opacity(foot), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            ),
            lineWidth: 1
        )
    }
}

/// The shade of something that floats, cut out where the thing itself is: through glass it would be
/// seen as dirt. One picture, drawn again only when the size changes.
private struct ShadeOutside<Outline: InsettableShape>: View {
    let outline: Outline
    let isDark: Bool

    var body: some View {
        let room = FloatingPanel.margin
        // A narrow one where it ends, and a wide one under it. Three times the radius and the way
        // down fit into the room, so no edge of the window cuts them.
        let near = isDark ? 0.34 : 0.14
        let wide = isDark ? 0.4 : 0.2
        Canvas { context, size in
            let block = outline.path(in: CGRect(origin: .zero, size: size).insetBy(dx: room, dy: room))
            context.clip(to: block, options: .inverse)
            var first = context
            first.addFilter(.shadow(color: .black.opacity(wide), radius: 6.5, y: 4, options: .shadowOnly))
            first.fill(block, with: .color(.black))
            var second = context
            second.addFilter(.shadow(color: .black.opacity(near), radius: 1, y: 0.5, options: .shadowOnly))
            second.fill(block, with: .color(.black))
        }
        .padding(-room)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - What floats beside each other

/// Pieces of glass that belong together. They are drawn as one, and what comes flows out of what
/// it stands beside, and back into it. `spacing` is the room between them: with more, they would
/// melt together at rest.
struct FloatingGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

extension View {
    /// Which piece of a `FloatingGroup` this is. Stands after `floats`.
    @ViewBuilder
    func piece(_ name: String, of group: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffectID(name, in: group)
        } else {
            self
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
    /// width, and one middle with the words over it. Where Record lies at its end, both together are
    /// as wide as the words.
    static let width: CGFloat = 520
    /// With less its buttons and the line of a sound stand too close.
    static let least: CGFloat = 430
    static let height: CGFloat = 52
    /// Under it, to the edge of the window: as much as Record has at its side in the list.
    static let foot: CGFloat = 12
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
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Dock(content: bar)
                    .frame(maxWidth: room.end > 0 ? WindowSize.page - shape.side * 2 - room.end : DockSize.width)
                    .padding(.trailing, room.end)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, shape.side)
                    .padding(.top, DockSize.head + room.over)
                    .padding(.bottom, DockSize.foot)
                    .background(alignment: .bottom) { DockFade(over: room.over) }
                    // A recording that ends elsewhere gives Record its place back: both move as one.
                    .animation(still ? nil : Bauspiel.Motion.move, value: room)
            }
            .preference(key: PageHasDock.self, value: true)
    }
}

/// The words grow pale as they come near to what floats at the foot, and behind it there are none:
/// half a line under glass would still be read. This is for a page of paper. Where the desk shines
/// through, `DeskFade` does the same with a mask.
struct DockFade: View {
    /// Room for something that floats over the dock.
    var over: CGFloat = 0

    var body: some View {
        let height = DockSize.room + over
        SheetFade(edge: .bottom, height: height, closed: 1 - DockSize.fade / height)
    }
}

// MARK: - The grounds

/// What the list stands on: glass that shows what lies behind the window, with enough paper on it to
/// read. Before macOS 26, and for whoever asked for less to see through, it is the Mac's own ground
/// for a sidebar, which turns solid by itself.
struct SidebarGround: View {
    /// How much paper lies on the glass. With less, the small grey lines are under 4.5:1 where a dark
    /// or a glaring part of the desk lies behind them. In the light it is white, which lets more of
    /// the desk through for the same words.
    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Bauspiel.Palette.ground.opacity(0.65) : Bauspiel.Palette.sheet.opacity(0.63)
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if #available(macOS 26.0, *), Floating.isGlass(isOpaque: isOpaque, contrast: contrast) {
            Self.paper(scheme)
                .glassEffect(.regular, in: .rect)
                .accessibilityHidden(true)
        } else {
            SystemGround(material: .sidebar).accessibilityHidden(true)
        }
    }
}

/// What every page stands on that is no page of paper (`WindowPage.showsTheDesk`), and the first run,
/// which has the whole window and no list. A window is no control, so
/// this is no glass: it is the Mac's own material under a window, the desk shines through it, and the
/// buttons on it can be glass. It is solid for whoever asked for that, and stays awake behind other
/// windows: macOS asks for its permissions in front of this one.
struct StageGround: View {
    /// Over a black desk in the light, and over a white one in the dark, `secondary` keeps 4.5:1.
    /// `caption` doesn't, so no small words stand in it here.
    ///
    /// In the light it is white paper on the Mac's brightest material: the colours of the desk come
    /// through, and the page stays as fresh as the white ones. The dark has its own pair.
    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Bauspiel.Palette.ground.opacity(0.35) : Bauspiel.Palette.sheet.opacity(0.65)
    }

    static func material(_ scheme: ColorScheme) -> NSVisualEffectView.Material {
        scheme == .dark ? .underWindowBackground : .popover
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    private var isSolid: Bool { isOpaque || contrast == .increased }

    var body: some View {
        SystemGround(material: Self.material(scheme), state: .active)
            .overlay { isSolid ? Bauspiel.Palette.ground : Self.paper(scheme) }
            .accessibilityHidden(true)
    }
}

/// A material of the Mac's own that shows what lies behind the window.
private struct SystemGround: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var state = NSVisualEffectView.State.followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let ground = NSVisualEffectView()
        ground.material = material
        ground.blendingMode = .behindWindow
        ground.state = state
        return ground
    }

    func updateNSView(_ ground: NSVisualEffectView, context: Context) { ground.material = material }
}
