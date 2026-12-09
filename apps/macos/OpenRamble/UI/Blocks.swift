import AppKit
import SwiftUI

/// The parts every OpenRamble surface is built from: Bauspiel.
///
/// - **Blocks on a page.** Ink on a warm page; soft blocks hold what can be
///   pushed or grouped. No cards, no shadows, no gradients. Increase Contrast
///   gives every soft block a 1 pt edge.
/// - **Four colours, only as signs.** Red is your voice, blue is writing, green
///   is done, yellow needs you. Each fills a sign and nothing else: no word is
///   printed in a colour or on one, and red never means danger.
/// - **Two faces.** The app's own short labels are set lowercase in the label
///   face, Geologica Bauspiel; the person's words and every sentence are set in
///   the system face.
/// - **One press.** A pushed block travels 1 pt and its fill steps away from
///   the page; Reduce Motion keeps it still. Only what you push to speak has a
///   rim: the record block and the key cap.

// MARK: - Bundle

extension Bundle {
    /// The bundle that holds the app's assets: the app itself, or the test
    /// bundle when these sources are compiled into one.
    static let app = Bundle(for: AppBundleAnchor.self)
}

private final class AppBundleAnchor {}

// MARK: - Surface Palette

/// The page and its blocks, by the names the windows were written with.
enum SurfacePalette {
    /// The window's page.
    static func canvas(for scheme: ColorScheme) -> Color { Bauspiel.Palette.page }

    /// Where the person's words are read.
    static func paper(for scheme: ColorScheme) -> Color { Bauspiel.Palette.page }

    /// A soft block resting on the page: a group of rows.
    static func card(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft }

    /// A soft block under the pointer.
    static func cardHover(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft2 }

    /// A soft block on the page: chips, wells, tracks.
    static func recessed(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft }

    /// What a quiet control shows under the pointer.
    static func hoverFill(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft }

    /// A rule between rows.
    static func hairline(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        increasedContrast ? Bauspiel.Palette.edge : Bauspiel.Palette.soft3
    }

    /// A block's edge: only under Increase Contrast.
    static func cardStroke(for scheme: ColorScheme, increasedContrast: Bool) -> LinearGradient {
        let color = increasedContrast ? Bauspiel.Palette.edge : Color.clear
        return LinearGradient(colors: [color, color], startPoint: .top, endPoint: .bottom)
    }

    /// Blocks rest flat on the page.
    static func cardShadow(for scheme: ColorScheme) -> Color { .clear }
}

// MARK: - Type

extension Font {
    /// What the person said: the system face, regular.
    static func words(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular)
    }

    /// A section's name in a system-owned window.
    static let sectionTitle = Font.system(size: 12, weight: .semibold)

    /// The sentence under a name, and every line read as a sentence.
    static let detail = Font.system(size: 12)

    /// The smallest type the app sets, for a time or a count beside something larger.
    static let small = Font.system(size: 11)
}

extension View {
    /// Sets this text in one of the type roles: face, size, line height,
    /// tracking and figures. The label face follows Bold Text.
    func bauspiel(_ role: Bauspiel.Typography.Role) -> some View {
        modifier(RoleType(role: role))
    }

    /// A page's one title, in the label face. `size` picks the nearest role.
    func displayHeading(_ size: CGFloat) -> some View {
        bauspiel(size >= 26 ? Bauspiel.Typography.display : Bauspiel.Typography.title)
    }
}

private struct RoleType: ViewModifier {
    let role: Bauspiel.Typography.Role
    @Environment(\.legibilityWeight) private var weight

    func body(content: Content) -> some View {
        content
            .font(role.font(boldText: weight == .bold))
            .tracking(role.size * role.tracking)
            .lineSpacing(max(0, role.lineHeight - role.size * 1.2))
    }
}

/// The app talking: a short label, lowercase, in the label face. Names keep
/// their capitals (see `LabelCase`).
struct LabelText: View {
    let text: String
    var role: Bauspiel.Typography.Role

    init(_ text: String, role: Bauspiel.Typography.Role = Bauspiel.Typography.label) {
        self.text = text
        self.role = role
    }

    var body: some View {
        Text(LabelCase.text(text))
            .textCase(nil)
            .bauspiel(role)
    }
}

/// A page's title. Up to four words it is the app's label, in the label
/// face; longer, it is a sentence, set as one in the system face.
struct PageTitle: View {
    let text: String
    var role = Bauspiel.Typography.display

    init(_ text: String, role: Bauspiel.Typography.Role = Bauspiel.Typography.display) {
        self.text = text
        self.role = role
    }

    var body: some View {
        if OverlayContent.isLabel(text) {
            LabelText(text, role: role)
        } else {
            Text(text)
                .bauspiel(Bauspiel.Typography.wordsLarge)
                .fontWeight(.semibold)
        }
    }
}

// MARK: - The mark

/// OpenRamble's mark: one disc, its left half solid red (your voice), its
/// right half three ink bars (the words), apart by even gaps. The app icon's
/// drawing (design/marks), made again on this screen's own pixels, as the
/// small app icons are: the gaps are whole pixels, so they stay sharp.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            BrandMarkShape(part: .voice, pixels: displayScale).fill(Bauspiel.Palette.red)
            BrandMarkShape(part: .words, pixels: displayScale).fill(Bauspiel.Palette.ink)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One half of the mark, as `design/marks/make.py` draws it small. On the
/// 1024 canvas the disc is 608 across, its gaps 40 and its corners 12; here
/// the disc and its gaps are rounded to whole pixels, and the pixels three
/// equal lines leave over go to the top and bottom lines, an odd one to the
/// middle.
struct BrandMarkShape: Shape {
    enum Part { case voice, words }
    let part: Part
    /// Screen pixels to a point.
    var pixels: CGFloat = 2

    /// A mark is not text: it is the same in Hebrew as on the Dock, voice on
    /// the left and words on the right. Shapes mirror unless they say so.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        // Everything below is in pixels, from the disc's top left corner.
        let across = max(3, (min(rect.width, rect.height) * pixels).rounded())
        var gap = max(1, (across * 40 / 608).rounded())
        if (across - gap).truncatingRemainder(dividingBy: 2) != 0 { gap += 1 }
        let corner = across * 12 / 608 < 0.5 ? 0 : across * 12 / 608
        let radius = across / 2
        let inner = radius - corner
        let outward = radius / inner
        // From a corner's centre out to the circle.
        func onCircle(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: radius + (x - radius) * outward, y: radius + (y - radius) * outward)
        }
        func reach(_ offset: CGFloat) -> CGFloat { max(0, inner * inner - offset * offset).squareRoot() }

        var pen = Pen(
            scale: 1 / pixels,
            origin: CGPoint(x: rect.midX - radius / pixels, y: rect.midY - radius / pixels)
        )
        switch part {
        case .voice:
            let edge = (across - gap) / 2
            let rise = reach(edge - corner - radius)
            let top = onCircle(edge - corner, radius - rise), bottom = onCircle(edge - corner, radius + rise)
            pen.move(edge, radius + rise)
            pen.line(edge, radius - rise)
            pen.arc(top.x, top.y, radius: corner, sweep: false)
            pen.arc(bottom.x, bottom.y, radius: radius, sweep: false)
            pen.arc(edge, radius + rise, radius: corner, sweep: false)
            pen.close()
        case .words:
            let edge = (across + gap) / 2
            let free = across - 2 * gap
            let even = (free / 3).rounded(.down), left = free - 3 * even
            let heights = [even + (left == 2 ? 1 : 0), even + (left == 1 ? 1 : 0), even + (left == 2 ? 1 : 0)]
            var top: CGFloat = 0
            for (index, height) in heights.enumerated() {
                let bottom = top + height
                if index == 0 {                 // the cut meets the circle: no top edge
                    let y = radius - reach(edge + corner - radius)
                    let start = onCircle(edge + corner, y)
                    pen.move(edge, y)
                    pen.arc(start.x, start.y, radius: corner, sweep: true)
                } else {
                    let x = radius + reach(top + corner - radius)
                    let start = onCircle(x, top + corner)
                    pen.move(edge, top + corner)
                    pen.arc(edge + corner, top, radius: corner, sweep: true)
                    pen.line(x, top)
                    pen.arc(start.x, start.y, radius: corner, sweep: true)
                }
                if index == heights.count - 1 { // and no bottom edge
                    let y = radius + reach(edge + corner - radius)
                    let end = onCircle(edge + corner, y)
                    pen.arc(end.x, end.y, radius: radius, sweep: true)
                    pen.arc(edge, y, radius: corner, sweep: true)
                } else {
                    let x = radius + reach(bottom - corner - radius)
                    let end = onCircle(x, bottom - corner)
                    pen.arc(end.x, end.y, radius: radius, sweep: true)
                    pen.arc(x, bottom, radius: corner, sweep: true)
                    pen.line(edge + corner, bottom)
                    pen.arc(edge, bottom - corner, radius: corner, sweep: true)
                }
                pen.close()
                top = bottom + gap
            }
        }
        return pen.path
    }

    /// The SVG path commands the mark uses: move, line, a small circular arc.
    private struct Pen {
        let scale: CGFloat
        let origin: CGPoint
        var path = Path()
        private var current = CGPoint.zero

        init(scale: CGFloat, origin: CGPoint) {
            self.scale = scale
            self.origin = origin
        }

        private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }

        mutating func move(_ x: CGFloat, _ y: CGFloat) {
            current = point(x, y)
            path.move(to: current)
        }

        mutating func line(_ x: CGFloat, _ y: CGFloat) {
            current = point(x, y)
            path.addLine(to: current)
        }

        mutating func close() { path.closeSubpath() }

        /// SVG `A r r 0 0 sweep x y`: the shorter arc of a circle. `sweep`
        /// is SVG's: true turns clockwise on screen.
        mutating func arc(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, sweep: Bool) {
            guard radius > 0 else { return line(x, y) }     // a corner too small to round
            let end = point(x, y)
            let r = radius * scale
            let dx = end.x - current.x, dy = end.y - current.y
            let chord = max(hypot(dx, dy), .ulpOfOne)
            let rise = (max(0, r * r - chord * chord / 4)).squareRoot()
            // The centre sits beside the chord's middle; for the shorter arc,
            // on the side opposite the way it turns.
            let side: CGFloat = sweep ? 1 : -1
            let centre = CGPoint(
                x: (current.x + end.x) / 2 - side * rise * dy / chord,
                y: (current.y + end.y) / 2 + side * rise * dx / chord
            )
            path.addArc(
                center: centre,
                radius: r,
                startAngle: .radians(atan2(current.y - centre.y, current.x - centre.x)),
                endAngle: .radians(atan2(end.y - centre.y, end.x - centre.x)),
                clockwise: !sweep
            )
            current = end
        }
    }
}

// MARK: - Signs and tools

/// The family's signs. Each wears one of the four colours, or the ink.
enum Sign: String, CaseIterable {
    /// A red disc: record.
    case rec
    /// A red square: stop.
    case stop
    /// Five red columns: your voice, listening.
    case sky
    /// Three blue dots: writing.
    case dots
    /// A green disc with a tick: done, kept.
    case done
    /// A yellow triangle with an ink mark: needs you.
    case need
}

/// A sign at a size. `ink` draws the one-colour drawing in that colour
/// instead: grey before the microphone is live, ink where colour would shout.
struct SignView: View {
    let sign: Sign
    var size: CGFloat = 16
    var ink: Color?

    var body: some View {
        let small = size <= 16 ? "-16" : ""
        Group {
            if let ink {
                Image("sg-\(sign.rawValue)-mono\(small)", bundle: .app)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(ink)
            } else {
                Image("sg-\(sign.rawValue)\(small)", bundle: .app)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A tool icon: the family's drawing where it has one, the system symbol
/// where it does not. Ink, one colour, at 16 or 20 points.
struct ToolIcon: View {
    let symbol: String
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let name = Self.family[symbol] {
                Image(size <= 16 ? "\(name)-16" : name, bundle: .app)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.8, weight: .semibold))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    /// Whether the family draws this symbol.
    static func hasFamilyDrawing(_ symbol: String) -> Bool { family[symbol] != nil }

    /// System symbol names, as the windows were written, to the family's tools.
    static let family: [String: String] = [
        "mic": "ic-microphone", "mic.fill": "ic-microphone", "mic.circle": "ic-microphone",
        "waveform.badge.mic": "ic-microphone",
        "keyboard": "ic-key", "command": "ic-key",
        "folder": "ic-folder", "folder.fill": "ic-folder",
        "doc.on.doc": "ic-copy",
        "doc.on.clipboard": "ic-paste", "doc.on.clipboard.fill": "ic-paste", "clipboard": "ic-paste",
        "trash": "ic-delete", "trash.fill": "ic-delete",
        "square.and.arrow.up": "ic-share",
        "square.and.arrow.down": "ic-download", "arrow.down.circle": "ic-download",
        "arrow.down.circle.fill": "ic-download", "arrow.down.to.line": "ic-download",
        "arrow.up.doc": "ic-export", "square.and.arrow.up.on.square": "ic-export",
        "magnifyingglass": "ic-search",
        "gearshape": "ic-settings", "gearshape.fill": "ic-settings", "gear": "ic-settings",
        "books.vertical": "ic-history", "clock.arrow.circlepath": "ic-history", "clock": "ic-history",
        "info.circle": "ic-info", "info.circle.fill": "ic-info",
        "play": "ic-play", "play.fill": "ic-play", "play.circle": "ic-play",
        "pause": "ic-pause", "pause.fill": "ic-pause", "pause.circle": "ic-pause",
        "pencil": "ic-edit", "square.and.pencil": "ic-edit",
        "ellipsis": "ic-more", "ellipsis.circle": "ic-more",
        "doc": "ic-file", "doc.text": "ic-file", "doc.badge.plus": "ic-file",
        "person.2": "ic-meeting", "person.2.fill": "ic-meeting", "person.2.wave.2": "ic-meeting",
        "display": "ic-screen", "rectangle.inset.filled": "ic-screen",
        "rectangle.dashed.badge.record": "ic-screen", "menubar.dock.rectangle": "ic-screen",
        "video": "ic-camera", "video.fill": "ic-camera", "camera": "ic-camera", "camera.fill": "ic-camera",
        "speaker.wave.2": "ic-sound", "speaker.wave.2.fill": "ic-sound", "waveform": "ic-sound",
        "waveform.circle": "ic-sound", "waveform.path": "ic-sound",
        "text.quote": "ic-words", "character.book.closed": "ic-words", "character.cursor.ibeam": "ic-words",
        "text.cursor": "ic-words", "textformat": "ic-words",
        "chevron.left": "ic-back", "arrow.uturn.backward": "ic-back", "arrow.left": "ic-back",
        "chevron.right": "ic-forward", "arrow.right": "ic-forward",
        "xmark": "ic-close", "xmark.circle": "ic-close",
        "tray": "ic-keep", "tray.full": "ic-keep", "tray.and.arrow.down": "ic-keep",
        "laptopcomputer": "ic-device", "desktopcomputer": "ic-device", "iphone": "ic-device",
        // A link leaves, so it is the arrow. The chevron opens a list in place.
        "arrow.up.forward.app": "ic-forward", "arrow.up.forward": "ic-forward",
        "arrow.up.right.square": "ic-share",
        "chevron.down": "ic-open",
        // Clean Verbatim keeps your own wording, so it is the quotation marks, as on Windows and Linux.
        "text.append": "ic-snippets", "text.badge.plus": "ic-snippets", "list.bullet.rectangle": "ic-snippets",
        "text.badge.checkmark": "ic-snippets",
    ]
}

/// A menu or toolbar row: the family's drawing where it has one, the system
/// symbol where it does not. Menus and toolbars draw images, not views, so
/// this hands them the image itself.
struct MenuLabel: View {
    let title: String
    let symbol: String

    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        if let name = ToolIcon.family[symbol] {
            Label {
                Text(title)
            } icon: {
                Image("\(name)-16", bundle: .app)
                    .renderingMode(.template)
            }
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

// MARK: - Glass

/// The two shapes a floating block takes.
enum GlassShape {
    /// One line: the capsule, 44 tall.
    case capsule
    /// More than a line: a panel with the pane radius.
    case panel

    var shape: AnyShape {
        switch self {
        case .capsule: return AnyShape(Capsule(style: .continuous))
        case .panel: return AnyShape(RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous))
        }
    }
}

extension View {
    /// Regular glass, nearly opaque: the page at 88% over a blur, with a thin
    /// ink line inside. Reduce Transparency and Increase Contrast turn it
    /// solid, with the page inside one edge line.
    func glassBlock(_ shape: GlassShape = .capsule) -> some View {
        modifier(GlassBlock(shape: shape))
    }

    /// A soft block inside a window, for an object or a group.
    func contentBlock(padding: CGFloat = 4 * Bauspiel.grid) -> some View {
        modifier(SoftBlock(radius: Bauspiel.Radius.large, padding: padding))
    }

    /// A group of rows: one soft block.
    func groupedCardSurface(cornerRadius: CGFloat = Bauspiel.Radius.large) -> some View {
        modifier(SoftBlock(radius: Bauspiel.Radius.large, padding: 0))
    }
}

private struct GlassBlock: ViewModifier {
    let shape: GlassShape

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.shape
        if reduceTransparency || contrast == .increased {
            content
                .background(Bauspiel.Palette.page, in: outline)
                .overlay { outline.stroke(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.capsuleEdge * 2).clipShape(outline) }
        } else {
            content
                .background {
                    ZStack {
                        outline.fill(.regularMaterial)
                        outline.fill(Bauspiel.Palette.page.opacity(0.88))
                    }
                }
                .overlay { outline.stroke(Bauspiel.Palette.ink.opacity(0.14), lineWidth: 2).clipShape(outline) }
        }
    }
}

extension EnvironmentValues {
    /// Inside a soft block a soft push would vanish, so it stands on the page.
    @Entry var isOnSoftBlock = false
}

private struct SoftBlock: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .environment(\.isOnSoftBlock, true)
            .padding(padding)
            .background(Bauspiel.Palette.soft, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
    }
}

// MARK: - State signs

/// The sign each state wears. Shape and word carry the state; colour only
/// confirms it, so every state reads in greyscale and under any colour filter.
enum StateGlyph: Equatable {
    /// The voice sign in grey: the key is down and no sound has arrived.
    case silent
    /// The voice sign in red: the microphone is capturing.
    case listening
    /// The voice sign in red, with the key let go.
    case handsFree
    /// Three blue dots: the words are being written down.
    case working
    /// The yellow sign: words wait for the person.
    case waiting
    /// Done: the words are on the clipboard.
    case copied
    /// Done: the words landed.
    case pasted
    /// Done: the words are kept in history.
    case kept
    /// A flat line, in ink: nothing was heard.
    case nothing
    /// The app has something to say that is not about a take.
    case info
    /// Something needs the person, and their work is safe.
    case attention

    var colorRole: StatusColorRole? {
        switch self {
        case .listening, .handsFree: return .recording
        case .working: return .processing
        case .waiting, .attention: return .attention
        case .pasted, .copied, .kept: return .success
        case .silent, .nothing, .info: return nil
        }
    }
}

struct StateGlyphView: View {
    let glyph: StateGlyph
    var size: CGFloat = 16

    var body: some View {
        mark
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var mark: some View {
        switch glyph {
        case .silent:
            SignView(sign: .sky, size: size, ink: Bauspiel.Palette.soft3)
        case .nothing:
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                .fill(Bauspiel.Palette.ink)
                .frame(width: size, height: max(2, size / 8))
        case .info:
            ToolIcon(symbol: "info.circle", size: size)
                .foregroundStyle(Bauspiel.Palette.ink)
        default:
            if let role = glyph.colorRole {
                SignView(sign: role.sign, size: size)
            }
        }
    }
}

/// The leading sign of a setup row: done, needs you, working, or the row's tool.
struct SetupStateBadge: View {
    let glyph: StateGlyph
    var symbol: String? = nil

    var body: some View {
        Group {
            switch glyph {
            case .pasted, .attention, .working, .copied, .kept, .waiting:
                StateGlyphView(glyph: glyph, size: 20)
                    .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
            default:
                RowIconBadge(symbol: symbol ?? "circle")
            }
        }
        .accessibilityHidden(true)
    }
}

/// A row's tool in a soft square: the icon block, not pushable.
struct RowIconBadge: View {
    let symbol: String
    var tint: Color = .secondary
    var prominent: Bool = false

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        ToolIcon(symbol: symbol, size: Bauspiel.Size.icon)
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
            .background(Bauspiel.Palette.soft, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A short state beside a thing: its sign, then its word in ink ("allowed",
/// "ready"). Never a coloured word or a tinted pill.
struct StatusPill: View {
    let title: String
    var role: StatusColorRole? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let role {
                SignView(sign: role.sign, size: 16)
            }
            LabelText(title)
                .foregroundStyle(role == nil ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
        }
        .fixedSize()
    }
}

// MARK: - Key cap

/// A key: the picture of the key you hold to talk, not a button.
///
/// Its rim is the outline's heavier lower edge, in the outline's colour, and
/// it is how far the key goes down. Reduce Motion keeps it still and swaps
/// the face to the rim colour instead.
struct KeyCap: View {
    enum Size {
        /// In a line of text or a button: the Mac's key.
        case inline
        /// A setting's current value.
        case large
        /// The one thing on the screen: onboarding.
        case hero

        var height: CGFloat {
            switch self {
            case .inline: return Bauspiel.Size.keyCap
            case .large: return 40
            case .hero: return 64
            }
        }

        var radius: CGFloat {
            switch self {
            case .inline: return Bauspiel.Radius.block
            case .large, .hero: return Bauspiel.Radius.large
            }
        }

        /// How far the cap travels, and how much rim shows at rest.
        var travel: CGFloat {
            switch self {
            case .inline: return Bauspiel.Size.keyCapRim
            case .large: return 3
            case .hero: return 4
            }
        }

        /// The keys no longer sit in a well; kept for layouts that reserve room.
        var wellInset: CGFloat { 0 }

        var role: Bauspiel.Typography.Role {
            switch self {
            case .inline, .large: return Bauspiel.Typography.label
            case .hero: return Bauspiel.Typography.title
            }
        }

        var padding: CGFloat {
            switch self {
            case .inline: return Bauspiel.Size.keyCapPadding
            case .large: return 12
            case .hero: return 20
            }
        }
    }

    let title: String
    var size: Size = .inline
    var isPressed = false
    /// Drawn on an ink button: the rim would vanish into the ink, so it goes.
    var onInk = false
    /// The cap acts as a control: the face steps toward the page's soft.
    var isHovered = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let rim = onInk ? 0 : size.travel
        let travels = isPressed && !reduceMotion
        let swaps = isPressed && reduceMotion

        LabelText(title, role: size.role)
            .foregroundStyle(swaps ? Bauspiel.Palette.onKeyEdge : Bauspiel.Palette.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, size.padding)
            .padding(.bottom, 1)
            .frame(minWidth: size.height, minHeight: size.height, maxHeight: size.height)
            .background(swaps ? Bauspiel.Palette.keyEdge : (isHovered ? Bauspiel.Palette.soft : Bauspiel.Palette.keyFace), in: shape)
            .overlay { shape.strokeBorder(Bauspiel.Palette.keyEdge, lineWidth: 1) }
            .background {
                shape.fill(Bauspiel.Palette.keyEdge).offset(y: travels ? 0 : rim)
            }
            .offset(y: travels ? rim : 0)
            .padding(.bottom, rim)
            .animation(isPressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isPressed)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }
}

// MARK: - Switcher

/// One tray; the chosen part is a page block with an ink edge that slides.
/// Every part is a label sized by its word, so the tray reads as the app
/// talking and never cuts a word short.
struct BlockSwitcher<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var onChoose: () -> Void = {}

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Namespace private var chosenBlock

    var body: some View {
        let tray = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        let part = RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let chosen = option == selection
                Button {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { selection = option }
                    onChoose()
                } label: {
                    LabelText(title(option))
                        .foregroundStyle(isEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, Bauspiel.Size.segmentPadding)
                        .frame(height: Bauspiel.Size.segment)
                        .background {
                            // A page block with the one line colour: an ink
                            // block, or an ink outline, would read as the main
                            // action.
                            if chosen {
                                part.fill(Bauspiel.Palette.page)
                                    .overlay {
                                        part.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.segmentEdge)
                                    }
                                    .matchedGeometryEffect(id: "chosen", in: chosenBlock)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(Bauspiel.Size.trayInset)
        .background(Bauspiel.Palette.soft, in: tray)
        .overlay {
            if contrast == .increased {
                tray.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
            }
        }
        .fixedSize()
    }
}

// MARK: - Switch

/// The switch: a block that slides in a slot. Off, a soft slot and a grey
/// block; on, an ink slot and a page block. Never a meaning colour. Held, the
/// block stretches a quarter of its height toward the side it would go to.
/// VoiceOver and the keyboard meet the system switch underneath.
struct BlockSwitchStyle: ToggleStyle {
    /// The label stands before the slot; most rows name the switch themselves.
    var showsLabel = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            if showsLabel {
                configuration.label
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 12)
            }
            Button {
                configuration.isOn.toggle()
            } label: {
                EmptyView()
            }
            .buttonStyle(BlockSwitchSlot(isOn: configuration.isOn))
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

private struct BlockSwitchSlot: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        BlockSwitchBody(isOn: isOn, isPressed: configuration.isPressed)
    }
}

private struct BlockSwitchBody: View {
    let isOn: Bool
    let isPressed: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isOnSoftBlock) private var isOnSoftBlock
    @State private var isHovered = false

    var body: some View {
        let width = Bauspiel.Size.switchWidth
        let height = Bauspiel.Size.switchHeight
        let inset = Bauspiel.Size.switchInset
        let side = height - 2 * inset
        let held = isPressed && isEnabled
        let blockWidth = side + (held ? height / 4 : 0)
        let slot = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        ZStack(alignment: .leading) {
            slot.fill(slotFill)
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                .fill(isOn ? Bauspiel.Palette.onInk : Bauspiel.Palette.grey)
                .frame(width: blockWidth, height: side)
                .offset(x: isOn ? width - inset - blockWidth : inset)
        }
        .frame(width: width, height: height)
        .overlay {
            if contrast == .increased, !isOn {
                slot.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
            }
        }
        .opacity(isEnabled ? 1 : 0.35)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: isOn)
        .animation(reduceMotion ? nil : Bauspiel.Motion.press, value: held)
        .animation(Bauspiel.Motion.quick, value: isHovered)
        .contentShape(slot)
        .onHover { isHovered = $0 }
    }

    private var slotFill: Color {
        let hovered = isHovered && isEnabled
        if isOn { return hovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink }
        if hovered { return Bauspiel.Palette.soft2 }
        // On a soft group the soft slot would vanish: it stands on the page.
        return isOnSoftBlock ? Bauspiel.Palette.page : Bauspiel.Palette.soft
    }
}

// MARK: - Progress

/// Ten blocks; the one in progress fills in proportion. A figure always
/// stands beside it, so the blocks are hidden from VoiceOver and the caller
/// labels the whole.
struct BlockProgress: View {
    let fraction: Double

    private static let count = 10

    var body: some View {
        let filled = min(max(fraction, 0), 1) * Double(Self.count)
        let side = Bauspiel.Size.progressBlock
        let block = RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
        HStack(spacing: Bauspiel.Size.progressGap) {
            ForEach(0..<Self.count, id: \.self) { index in
                let part = min(max(filled - Double(index), 0), 1)
                block.fill(Bauspiel.Palette.soft3)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Bauspiel.Palette.blue)
                            .frame(width: side * part)
                    }
                    .clipShape(block)
                    .frame(width: side, height: side)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// The one main action: a filled ink block.
struct InkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .ink)
    }
}

/// Any other push: a soft block with a bold ink word.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .soft)
    }
}

/// A quiet action — later, back, delete: a bold word on a 2 pt ink slab.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .quiet)
    }
}

private struct BlockButton: View {
    enum Kind { case ink, soft, quiet }

    let configuration: ButtonStyleConfiguration
    let kind: Kind

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.legibilityWeight) private var weight
    @Environment(\.isOnSoftBlock) private var isOnSoftBlock
    @State private var isHovered = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        let role = Bauspiel.Typography.label

        configuration.label
            .font(role.font(boldText: weight == .bold))
            .tracking(role.size * role.tracking)
            .textCase(.lowercase)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .overlay(alignment: .bottom) {
                if kind == .quiet, isEnabled {
                    Rectangle()
                        .fill(Bauspiel.Palette.ink)
                        .frame(height: Bauspiel.Line.quietUnderline)
                        .offset(y: 3)
                }
            }
            .padding(.horizontal, kind == .quiet ? Bauspiel.Size.quietPadding : Bauspiel.Size.buttonPadding)
            .padding(.bottom, 1)
            .frame(minWidth: kind == .quiet ? nil : Bauspiel.Size.buttonMinWidth, minHeight: Bauspiel.Size.control)
            .background(fill(pressed: pressed), in: shape)
            .overlay {
                if contrast == .increased, kind == .soft, isEnabled {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            .offset(y: pressed && !reduceMotion ? Bauspiel.Motion.flatTravel : 0)
            .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
            .animation(Bauspiel.Motion.quick, value: isHovered)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }

    private var foreground: Color {
        guard isEnabled else { return Bauspiel.Palette.grey }
        return kind == .ink ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink
    }

    private var rest: Color { isOnSoftBlock ? Bauspiel.Palette.page : Bauspiel.Palette.soft }

    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return .clear }
        switch kind {
        case .ink:
            return pressed ? Bauspiel.Palette.ink3 : (isHovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink)
        case .soft:
            return pressed ? Bauspiel.Palette.soft3 : (isHovered ? Bauspiel.Palette.soft2 : rest)
        case .quiet:
            return pressed ? Bauspiel.Palette.soft2 : (isHovered ? Bauspiel.Palette.soft : .clear)
        }
    }
}

/// One sign in a soft square, 28 points: copy, play, close.
struct IconBlockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconBlockBody(configuration: configuration)
    }
}

private struct IconBlockBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isOnSoftBlock) private var isOnSoftBlock
    @State private var isHovered = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        configuration.label
            .labelStyle(.iconOnly)
            .foregroundStyle(isEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
            .background(fill(pressed: pressed), in: shape)
            .overlay {
                if contrast == .increased, isEnabled {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            .offset(y: pressed && !reduceMotion ? Bauspiel.Motion.flatTravel : 0)
            .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
            .animation(Bauspiel.Motion.quick, value: isHovered)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }

    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return .clear }
        return pressed ? Bauspiel.Palette.soft3 : (isHovered ? Bauspiel.Palette.soft2 : isOnSoftBlock ? Bauspiel.Palette.page : Bauspiel.Palette.soft)
    }
}

/// A push's word with its tool before it. `done` shows the done sign in the
/// tool's place for a moment: copied, kept. The word is a label: lowercase,
/// names keep their capitals, no ellipsis.
struct ToolLabel: View {
    let title: String
    var symbol: String?
    var done = false

    init(_ title: String, symbol: String? = nil, done: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.done = done
    }

    var body: some View {
        HStack(spacing: 6) {
            if done {
                SignView(sign: .done, size: 16)
            } else if let symbol {
                ToolIcon(symbol: symbol)
            }
            LabelText(title)
        }
    }
}

/// The record block: a red disc on its rim that starts your voice, squared
/// into stop while it runs. It is never grey: without a microphone it stays
/// red, and pressing it starts the fix. Its label is spoken, not drawn.
struct RecordButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        RecordBlock(isOn: isOn, isPressed: configuration.isPressed)
            .overlay { configuration.label.opacity(0).accessibilityHidden(true) }
            .contentShape(Rectangle())
    }
}

private struct RecordBlock: View {
    let isOn: Bool
    let isPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let face = isOn ? Bauspiel.Size.stop : Bauspiel.Size.record
        let restingRim = isOn ? Bauspiel.Size.stopRim : Bauspiel.Size.recordRim
        let lift = Bauspiel.Size.recordLift
        let rim: CGFloat = reduceMotion ? restingRim : (isPressed ? 0 : (isHovered ? restingRim + lift : restingRim))
        let rise: CGFloat = reduceMotion ? 0 : (isPressed ? restingRim : (isHovered ? -lift : 0))
        let shape = isOn
            ? AnyShape(RoundedRectangle(cornerRadius: Bauspiel.Size.stopRadius, style: .continuous))
            : AnyShape(Circle())

        ZStack {
            shape
                .fill(Bauspiel.Palette.redRim)
                .frame(width: face, height: face)
                .offset(y: rise + rim)
            shape
                .fill(isPressed && reduceMotion ? Bauspiel.Palette.redRim : Bauspiel.Palette.red)
                .frame(width: face, height: face)
                .offset(y: rise)
        }
        .frame(width: Bauspiel.Size.record, height: Bauspiel.Size.record)
        .padding(.bottom, Bauspiel.Size.recordRim)
        .animation(isPressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isPressed)
        .animation(Bauspiel.Motion.release, value: isHovered)
        .animation(reduceMotion ? .linear(duration: Bauspiel.Motion.Seconds.crossFade) : Bauspiel.Motion.move, value: isOn)
        .onHover { isHovered = $0 }
    }
}

/// A recording's kind in a list: its tool in a small soft square.
struct RowDisc: View {
    let symbol: String
    var tint: Color = .secondary

    var body: some View {
        ToolIcon(symbol: symbol, size: Bauspiel.Size.icon)
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: 24, height: 24)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Labels

/// A quiet name above a tile or section, with its tool.
struct BlockLabel: View {
    let text: String
    var symbol: String? = nil

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                ToolIcon(symbol: symbol, size: 16)
            }
            Text(text)
                .font(.sectionTitle)
        }
        .foregroundStyle(Bauspiel.Palette.grey)
    }
}

// MARK: - A page

/// A page of settings: one reading column on the page.
struct BlockPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7 * Bauspiel.grid) {
                content()
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 10 * Bauspiel.grid)
            .padding(.vertical, 8 * Bauspiel.grid)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A grouped section: its name above, a soft block holding its rows, a
/// sentence beneath.
struct BlockSection<Content: View, Accessory: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self.footer = footer
        self.content = content
        self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if title != nil || Accessory.self != EmptyView.self {
                HStack(alignment: .firstTextBaseline) {
                    if let title {
                        Text(title)
                            .font(.sectionTitle)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 8)
                    accessory()
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 8)
            }

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupedCardSurface()

            if let footer {
                Text(footer)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
            }
        }
    }
}

extension BlockSection where Accessory == EmptyView {
    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title, footer: footer, content: content, accessory: { EmptyView() })
    }
}

/// Rows with no heading.
struct BlockRows<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
    }
}

/// One row inside a group: its tool, its name, its control on the right.
struct BlockRow<Control: View>: View {
    let title: String
    var detail: String?
    var symbol: String?
    var symbolTint: Color = .secondary
    var isChanged = false
    var revert: (() -> Void)?
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                RowIconBadge(symbol: symbol)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if let revert {
                RevertToDefault(isChanged: isChanged, revert: revert)
            }
            control()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
    }
}

/// One line of a setup list: its sign, title and sentence, and its action.
struct SetupRow<Action: View, Below: View>: View {
    let glyph: StateGlyph
    let title: String
    var detail: String?
    var symbol: String? = nil
    var spoken: (label: String, value: String)?
    @ViewBuilder var action: () -> Action
    @ViewBuilder var below: () -> Below

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SetupStateBadge(glyph: glyph, symbol: symbol)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    words
                        .frame(maxWidth: .infinity, alignment: .leading)
                    action()
                        .fixedSize()
                }
                .frame(minHeight: Bauspiel.Size.iconBlock)
                below()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
    }
}

extension SetupRow {
    @ViewBuilder
    private var words: some View {
        let text = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .lineSpacing(1.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        if let spoken {
            text
                .accessibilityLabel(spoken.label)
                .accessibilityValue(spoken.value)
        } else {
            text
        }
    }
}

/// A rule between rows inside a group.
struct BlockDivider: View {
    var inset: CGFloat = 16

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.page)
            .frame(height: contrast == .increased ? 1 : Bauspiel.Line.field)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// Free-form content inside a group, on the rows' insets.
struct BlockCell<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
    }
}

// MARK: - The dictation key, as a control

/// The dictation key drawn as its key cap, opening the list of keys.
struct DictationKeyMenu: View {
    @Binding var hotkey: DictationHotkey
    var size: KeyCap.Size = .large
    var isPressed = false

    @State private var isHovered = false

    var body: some View {
        Menu {
            Picker(L10n.tr("Dictation key"), selection: $hotkey) {
                ForEach(DictationHotkey.allCases, id: \.self) { key in
                    Text(key.title).tag(key)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            KeyCap(
                title: hotkey.shortTitle,
                size: size,
                isPressed: isPressed,
                isHovered: isHovered
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .accessibilityLabel(L10n.tr("Dictation key"))
        .accessibilityValue(hotkey.title)
        .accessibilityHint(L10n.tr("The key you hold down while dictating"))
    }
}

/// Whether the dictation key is down, heard through this app's own windows.
@MainActor
final class KeyEcho: ObservableObject {
    @Published private(set) var isDown = false
    /// The key was pressed at least once since this started listening.
    @Published private(set) var wasPressed = false

    private var monitor: Any?

    func start(for hotkey: @escaping @MainActor () -> DictationHotkey) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags.rawValue
            MainActor.assumeIsolated {
                let key = hotkey()
                guard keyCode == key.keyCode else { return }
                let down = flags & key.sideMask != 0
                self?.isDown = down
                if down { self?.wasPressed = true }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isDown = false
    }
}
