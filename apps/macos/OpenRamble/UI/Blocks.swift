import AppKit
import SwiftUI

/// WAI Paper on Mac. Paper holds the words. Material is reserved for
/// floating controls. Only live input carries the voice accent.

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
    static func card(for scheme: ColorScheme) -> Color { Bauspiel.Palette.card }

    /// A soft block under the pointer.
    static func cardHover(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft2 }

    /// A soft block on the page: chips, wells, tracks.
    static func recessed(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft }

    /// What a quiet control shows under the pointer.
    static func hoverFill(for scheme: ColorScheme) -> Color { Bauspiel.Palette.soft }

    /// A rule between rows.
    static func hairline(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        increasedContrast ? Bauspiel.Palette.edge : Bauspiel.Palette.divider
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

/// A short label, preserving the spelling of the translation.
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

/// Reed at rest. Only the live meter changes height.
struct BrandMarkGlyph: View {
    enum Pose: Equatable {
        case ready, preparing, listening, frozen, writing
    }

    var size: CGFloat = 28
    var pose: Pose = .ready
    var levels: [Int] = Skyline.peak
    var ink: Color = Bauspiel.Palette.ink

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heights: [Int] {
        switch pose {
        case .ready, .preparing, .writing: return Skyline.peak
        case .listening, .frozen: return reduceMotion ? Skyline.peak : levels
        }
    }

    var body: some View {
        if pose == .ready {
            Image("brand", bundle: .app)
                .resizable()
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if pose == .writing {
            SignView(sign: .dots, size: size, ink: ink)
        } else {
            meter
        }
    }

    private var meter: some View {
        let bars = heights
        let live = pose == .listening || pose == .frozen
        let solid = pose == .preparing ? 0 : 1
        return ZStack {
            ForEach(bars.indices, id: \.self) { column in
                BrandMarkShape(
                    column: column,
                    height: CGFloat(bars[column]),
                    centered: live
                )
                .fill(ink)
                .opacity(live || column == solid ? 1 : (contrast == .increased ? 0.72 : 0.46))
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion || pose != .listening ? nil : Bauspiel.Motion.press, value: bars)
        .accessibilityHidden(true)
    }
}

/// One round-ended stroke. Coordinates and heights are in mark units.
struct BrandMarkShape: Shape {
    let column: Int
    var height: CGFloat
    var centered = false

    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 8
        let x = rect.midX + CGFloat(3 * column - 4) * unit
        let y = centered ? rect.midY - height * unit / 2 : rect.midY + (4 - height) * unit
        var path = Path()
        path.addRoundedRect(
            in: CGRect(x: x, y: y, width: 2 * unit, height: height * unit),
            cornerSize: CGSize(width: unit, height: unit),
            style: .circular
        )
        return path
    }
}

// MARK: - Signs and tools

/// Sign assets share the same names across the shipped platforms.
enum Sign: String, CaseIterable {
    case rec, stop, sky, dots, done, need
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

/// The compact drawing keeps small openings clear at menu sizes.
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
                    .flipsForRightToLeftLayoutDirection(Self.directional.contains(name))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.8, weight: .semibold))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    private static let directional: Set<String> = [
        "ic-back", "ic-forward", "ic-arrow-left", "ic-arrow-right", "ic-return", "ic-undo",
    ]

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
        "speaker.wave.2": "ic-sound", "speaker.wave.2.fill": "ic-sound", "waveform": "ic-voice",
        "waveform.circle": "ic-voice", "waveform.path": "ic-voice",
        "text.quote": "ic-words", "character.book.closed": "ic-words", "character.cursor.ibeam": "ic-words",
        "text.cursor": "ic-words", "textformat": "ic-words",
        "chevron.left": "ic-back", "arrow.uturn.backward": "ic-undo", "arrow.left": "ic-arrow-left",
        "chevron.right": "ic-forward", "arrow.right": "ic-arrow-right",
        "xmark": "ic-close", "xmark.circle": "ic-close",
        "tray": "ic-keep", "tray.full": "ic-keep", "tray.and.arrow.down": "ic-keep",
        "laptopcomputer": "ic-device", "desktopcomputer": "ic-device", "iphone": "ic-phone",
        // A link leaves, so it is the arrow. The chevron opens a list in place.
        "arrow.up.forward.app": "ic-forward", "arrow.up.forward": "ic-forward",
        "arrow.up.right.square": "ic-share",
        "chevron.down": "ic-open",
        // Clean Verbatim keeps your own wording, so it is the quotation marks, as on Windows and Linux.
        "text.append": "ic-snippets", "text.badge.plus": "ic-snippets", "list.bullet.rectangle": "ic-snippets",
        "text.badge.checkmark": "ic-snippets",
        "chevron.up.chevron.down": "ic-sort", "arrow.down": "ic-arrow-down",
        "arrow.up.right": "ic-export", "arrow.clockwise": "ic-again",
        "arrow.triangle.2.circlepath": "ic-sync", "gobackward.15": "ic-rewind", "goforward.15": "ic-advance",
        "video.slash": "ic-camera-off", "headphones": "ic-headphones", "ear": "ic-ear",
        "waveform.slash": "ic-mic-off", "waveform.and.person.filled": "ic-user",
        "waveform.badge.exclamationmark": "ic-alert", "exclamationmark.triangle.fill": "ic-alert",
        "person.crop.circle": "ic-user", "person.wave.2": "ic-user", "phone.badge.waveform": "ic-call",
        "record.circle": "ic-record", "rectangle.inset.filled.badge.record": "ic-screen", "film": "ic-film",
        "globe": "ic-globe", "safari": "ic-globe", "power": "ic-power", "circle": "ic-circle",
        "space": "ic-space", "return": "ic-return", "terminal": "ic-terminal",
        "chevron.left.forwardslash.chevron.right": "ic-code", "bolt.horizontal": "ic-bolt",
        "app": "ic-app", "macwindow": "ic-app", "dock.rectangle": "ic-screen",
        "plus.app": "ic-plus", "app.badge.checkmark": "ic-verified", "accessibility": "ic-access",
        "hand.tap": "ic-touch", "lock.open": "ic-unlock", "lock.shield.fill": "ic-shield",
        "sparkles": "ic-spark", "wand.and.stars": "ic-wand", "paperplane": "ic-send",
        "text.bubble": "ic-chat", "character.bubble": "ic-chat", "character.textbox": "ic-text",
        "text.alignleft": "ic-text", "text.viewfinder": "ic-captions", "pencil.and.outline": "ic-edit",
        "doc.plaintext": "ic-file", "doc.zipper": "ic-archive", "doc.text.magnifyingglass": "ic-find",
        "book.pages": "ic-words", "questionmark.circle": "ic-help", "checklist": "ic-checklist",
        "checkmark": "ic-check", "checkmark.circle": "ic-verified", "checkmark.seal": "ic-verified",
        "xmark.circle.fill": "ic-clear",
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
    /// Floating controls use regular material. Reading panels and both
    /// accessibility overrides use solid paper.
    func glassBlock(_ shape: GlassShape = .capsule) -> some View {
        modifier(GlassBlock(shape: shape))
    }

    /// A soft block inside a window, for an object or a group.
    func contentBlock(padding: CGFloat = 4 * Bauspiel.grid) -> some View {
        modifier(SoftBlock(radius: Bauspiel.Radius.pane, padding: padding))
    }

    /// A group of rows: one soft block.
    func groupedCardSurface(cornerRadius: CGFloat = Bauspiel.Radius.pane) -> some View {
        modifier(SoftBlock(radius: cornerRadius, padding: 0))
    }
}

private struct GlassBlock: ViewModifier {
    let shape: GlassShape

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.shape
        if shape == .panel || reduceTransparency || contrast == .increased {
            content
                .background(Bauspiel.Palette.page, in: outline)
                .overlay { outline.stroke(
                    contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider,
                    lineWidth: Bauspiel.Line.capsuleEdge * 2
                ).clipShape(outline) }
        } else {
            content
                .background {
                    ZStack {
                        outline.fill(.regularMaterial)
                        outline.fill(Bauspiel.Palette.card.opacity(0.9))
                    }
                }
                .overlay { outline.stroke(
                    LinearGradient(colors: [.white.opacity(0.55), Bauspiel.Palette.ink.opacity(0.16)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 2
                ).clipShape(outline) }
        }
    }
}

private struct SoftBlock: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(padding)
            .background(Bauspiel.Palette.card, in: shape)
            .overlay {
                shape.strokeBorder(
                    contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider,
                    lineWidth: contrast == .increased ? Bauspiel.Line.contrastEdge : 0.5
                )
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
    /// Writing caret and two dots.
    case working
    /// Words wait for the person.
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
            BrandMarkGlyph(size: size)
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
            case .inline: return 6
            case .large: return Bauspiel.Radius.block
            case .hero: return Bauspiel.Radius.pane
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
    var segmentPadding: CGFloat = Bauspiel.Size.segmentPadding
    var onChoose: () -> Void = {}

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Namespace private var chosenBlock

    var body: some View {
        let tray = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        let part = RoundedRectangle(cornerRadius: Bauspiel.Radius.block - Bauspiel.Size.trayInset, style: .continuous)
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let chosen = option == selection
                Button {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { selection = option }
                    onChoose()
                } label: {
                    Text(title(option))
                        .font(.body.weight(chosen ? .medium : .regular))
                        .foregroundStyle(isEnabled && chosen ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, segmentPadding)
                        .frame(height: Bauspiel.Size.segment)
                        .background {
                            if chosen {
                                part.fill(Bauspiel.Palette.page)
                                    .overlay {
                                        part.strokeBorder(
                                            contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider,
                                            lineWidth: Bauspiel.Line.segmentEdge
                                        )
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

/// Native switches preserve the system's pointer, keyboard, VoiceOver
/// and right-to-left behaviour, including the on/off labels preference.
struct BlockSwitchStyle: ToggleStyle {
    var showsLabel = false

    func makeBody(configuration: Configuration) -> some View {
        let control = Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.switch)
            .tint(Bauspiel.Palette.ink)
        if showsLabel {
            control
        } else {
            control.labelsHidden()
        }
    }
}

// MARK: - Progress

/// Adjacent text gives the exact byte count and status.
struct BlockProgress: View {
    let fraction: Double

    var body: some View {
        ProgressView(value: min(max(fraction, 0), 1))
            .progressViewStyle(.linear)
            .tint(Bauspiel.Palette.ink)
            .frame(width: 156)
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

/// A secondary push on paper.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .soft)
    }
}

/// A quiet action stays unfilled until hover.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .quiet)
    }
}

/// Label and icon buttons share the same press, focus and hover treatment.
private struct BlockButton: View {
    enum Kind { case ink, soft, quiet, icon }

    let configuration: ButtonStyleConfiguration
    let kind: Kind

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    @ViewBuilder
    private var contents: some View {
        if kind == .icon {
            configuration.label
                .labelStyle(.iconOnly)
                .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
        } else {
            configuration.label
                .font(.body.weight(kind == .quiet ? .regular : .medium))
                .textCase(nil)
                .lineLimit(1)
                .padding(.horizontal, kind == .quiet ? Bauspiel.Size.quietPadding : Bauspiel.Size.buttonPadding)
                .frame(minWidth: kind == .quiet ? nil : Bauspiel.Size.buttonMinWidth, minHeight: Bauspiel.Size.control)
        }
    }

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        contents
            .foregroundStyle(foreground)
            .background(fill(pressed: pressed), in: shape)
            .overlay {
                if contrast == .increased, kind != .ink, isEnabled {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
            .animation(Bauspiel.Motion.quick, value: isHovered)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .focusEffectDisabled()
            .overlay {
                if isFocused {
                    shape.inset(by: -Bauspiel.Line.focusGap - Bauspiel.Line.focusRing / 2)
                        .stroke(Bauspiel.Palette.ink, lineWidth: Bauspiel.Line.focusRing)
                        .allowsHitTesting(false)
                }
            }
    }

    private var foreground: Color {
        guard isEnabled else { return Bauspiel.Palette.caption }
        if configuration.role == .destructive { return Bauspiel.Palette.danger }
        return kind == .ink ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink
    }

    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return kind == .quiet ? .clear : Bauspiel.Palette.soft }
        if configuration.role == .destructive {
            return pressed || isHovered || kind != .quiet ? Bauspiel.Palette.dangerTint : .clear
        }
        switch kind {
        case .ink:
            return pressed ? Bauspiel.Palette.ink3 : (isHovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink)
        case .soft, .icon:
            return pressed ? Bauspiel.Palette.soft3 : (isHovered ? Bauspiel.Palette.soft2 : Bauspiel.Palette.soft)
        case .quiet:
            return pressed ? Bauspiel.Palette.soft2 : (isHovered ? Bauspiel.Palette.soft : .clear)
        }
    }
}

struct IconBlockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: .icon)
    }
}

/// A push's word with its tool before it. `done` shows the done sign in the
/// tool's place for a moment after copying or keeping a take.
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

/// Ink at rest. The shape distinguishes Record from Stop even in greyscale.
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
        let shape = isOn
            ? AnyShape(RoundedRectangle(cornerRadius: Bauspiel.Size.stopRadius, style: .continuous))
            : AnyShape(Circle())

        shape
            .fill(isPressed ? Bauspiel.Palette.ink3 : (isHovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink))
            .frame(width: face, height: face)
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .frame(width: Bauspiel.Size.record, height: Bauspiel.Size.record)
            .animation(isPressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isPressed)
            .animation(Bauspiel.Motion.quick, value: isHovered)
            .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: isOn)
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
            .fill(contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider)
            .frame(height: contrast == .increased ? 1 : 0.5)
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
