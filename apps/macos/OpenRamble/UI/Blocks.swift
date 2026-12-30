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

// MARK: - Type

extension Font {
    /// A section's name in a system-owned window.
    static let sectionTitle = Font.system(size: 12, weight: .semibold)

    /// The sentence under a name, and every line read as a sentence.
    static let detail = Font.system(size: 12)

    /// The smallest type the app sets, for a time or a count beside something larger.
    static let small = Font.system(size: 11)
}

extension View {
    /// Sets this text in one of the type roles: face, size, line height,
    /// tracking and figures. The label face follows Bold Text. `weight`
    /// sets it heavier than the role, Greek and Hebrew included, which
    /// `.fontWeight` would leave at the role's weight.
    func bauspiel(_ role: Bauspiel.Typography.Role, weight: Font.Weight? = nil) -> some View {
        modifier(RoleType(role: role, emphasis: weight))
    }
}

extension Bauspiel.Typography.Role {
    /// The role at `weight` instead of its own.
    func font(weight: Font.Weight) -> Font {
        let font: Font = face == .system ? .system(size: size, weight: weight)
            : OnestCascade.font(OnestCascade.face(weight: weight), size: size)
        return tabular ? font.monospacedDigit() : font
    }
}

private struct RoleType: ViewModifier {
    let role: Bauspiel.Typography.Role
    var emphasis: Font.Weight?
    @Environment(\.legibilityWeight) private var weight

    func body(content: Content) -> some View {
        content
            .font(emphasis.map(role.font(weight:)) ?? role.font(boldText: weight == .bold))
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

// MARK: - The mark

/// The mark, standing still.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28
    var ink: Color = Bauspiel.Palette.ink

    var body: some View {
        Image("brand", bundle: .app)
            .resizable()
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Words are being written. It stands still: its upright caret and two dots read
/// clearly even on short waits.
struct WritingSign: View {
    var size: CGFloat = 16

    var body: some View { SignView(sign: .dots, size: size, ink: Bauspiel.Palette.ink) }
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
    var solid: Bool = false

    var body: some View {
        Group {
            if let asset = Self.assetName(for: symbol, solid: solid) {
                Image(size <= 16 ? "\(asset)-16" : asset, bundle: .app)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .flipsForRightToLeftLayoutDirection(Self.directional.contains(asset))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.8, weight: .semibold))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    private static let directional: Set<String> = [
        "il-back", "il-forward", "il-arrow-right", "il-return", "il-undo",
        "ic-back", "ic-forward", "ic-return", "ic-undo",
    ]

    private static let solidAssets: Set<String> = [
        "alert", "check", "clear", "close", "copy", "download", "eye", "eye-off",
        "history", "meeting", "microphone", "pause", "play", "record", "screen",
        "settings", "shield", "user", "verified", "voice", "voice-lock", "voice-lock-open",
    ]

    static func assetName(for symbol: String, solid: Bool = false) -> String? {
        guard let line = family[symbol] else { return nil }
        if solid, line.hasPrefix("il-") {
            let stem = String(line.dropFirst(3))
            if solidAssets.contains(stem) {
                return "ic-\(stem)"
            }
        }
        return line
    }

    /// Whether the family draws this symbol.
    static func hasFamilyDrawing(_ symbol: String) -> Bool { family[symbol] != nil }

    /// System symbol names, as the windows were written, to the Reed Line cut
    /// (`il-*`). Pass `solid: true` for chips, state signs, and solid contexts.
    static let family: [String: String] = [
        "mic": "il-microphone", "mic.fill": "il-microphone", "mic.circle": "il-microphone",
        "waveform.badge.mic": "il-microphone",
        "keyboard": "il-key", "command": "il-key",
        "folder": "il-folder", "folder.fill": "il-folder",
        "doc.on.doc": "il-copy",
        "doc.on.clipboard": "il-paste", "doc.on.clipboard.fill": "il-paste", "clipboard": "il-paste",
        "trash": "il-delete", "trash.fill": "il-delete",
        "square.and.arrow.up": "il-share",
        "square.and.arrow.down": "il-download", "arrow.down.circle": "il-download",
        "arrow.down.circle.fill": "il-download", "arrow.down.to.line": "il-download",
        "arrow.up.doc": "il-export", "square.and.arrow.up.on.square": "il-export",
        "magnifyingglass": "il-search",
        "gearshape": "il-settings", "gearshape.fill": "il-settings", "gear": "il-settings",
        "books.vertical": "il-history", "clock.arrow.circlepath": "il-history", "clock": "il-history",
        "info.circle": "il-info", "info.circle.fill": "il-info",
        "play": "il-play", "play.fill": "il-play", "play.circle": "il-play",
        "pause": "il-pause", "pause.fill": "il-pause", "pause.circle": "il-pause",
        "pencil": "il-edit", "square.and.pencil": "il-edit",
        "ellipsis": "il-more", "ellipsis.circle": "il-more",
        "doc": "il-file", "doc.text": "il-file", "doc.badge.plus": "il-file",
        "person.2": "il-meeting", "person.2.fill": "il-meeting", "person.2.wave.2": "il-meeting",
        "display": "il-screen", "rectangle.inset.filled": "il-screen",
        "rectangle.dashed.badge.record": "il-screen", "menubar.dock.rectangle": "il-screen",
        "video": "il-camera", "video.fill": "il-camera", "camera": "il-camera", "camera.fill": "il-camera",
        "speaker.wave.2": "il-sound", "speaker.wave.2.fill": "il-sound", "waveform": "il-voice",
        "waveform.circle": "il-voice", "waveform.path": "il-voice",
        "text.quote": "il-words", "character.book.closed": "il-words", "character.cursor.ibeam": "il-words",
        "text.cursor": "il-words", "textformat": "il-words",
        "chevron.left": "il-back", "arrow.uturn.backward": "il-undo",
        "chevron.right": "il-forward", "arrow.right": "il-arrow-right",
        "xmark": "il-close", "xmark.circle": "il-close",
        "tray": "il-keep", "tray.full": "il-keep", "tray.and.arrow.down": "il-keep",
        "laptopcomputer": "il-device", "desktopcomputer": "il-device", "iphone": "il-phone",
        // A link leaves, so it is the arrow. The chevron opens a list in place.
        "arrow.up.forward.app": "il-forward", "arrow.up.forward": "il-forward",
        "arrow.up.right.square": "il-share",
        "chevron.down": "il-open",
        // Clean Verbatim keeps your own wording, so it is the quotation marks, as on Windows and Linux.
        "text.append": "il-snippets", "text.badge.plus": "il-snippets", "list.bullet.rectangle": "il-snippets",
        "text.badge.checkmark": "il-snippets",
        "chevron.up.chevron.down": "il-sort", "arrow.down": "il-arrow-down",
        "arrow.up.right": "il-export", "arrow.clockwise": "il-again",
        "arrow.triangle.2.circlepath": "il-sync", "gobackward.15": "il-rewind", "goforward.15": "il-advance",
        "video.slash": "il-camera-off", "headphones": "il-headphones", "ear": "il-ear",
        "waveform.slash": "il-mic-off", "waveform.and.person.filled": "il-user",
        "waveform.badge.exclamationmark": "il-alert", "exclamationmark.triangle.fill": "il-alert",
        "person.crop.circle": "il-user", "person.wave.2": "il-voice-lock",
        "voice-lock": "il-voice-lock", "voice-lock-open": "il-voice-lock-open",
        "eye": "il-eye", "eye.slash": "il-eye-off",
        "phone.badge.waveform": "il-call",
        "record.circle": "il-record", "rectangle.inset.filled.badge.record": "il-screen", "film": "il-film",
        "globe": "il-globe", "safari": "il-globe", "power": "il-power",
        "space": "il-space", "return": "il-return", "terminal": "il-terminal",
        "chevron.left.forwardslash.chevron.right": "il-code", "bolt.horizontal": "il-bolt",
        "app": "il-app", "macwindow": "il-app", "dock.rectangle": "il-screen",
        "plus.app": "il-plus", "app.badge.checkmark": "il-verified", "accessibility": "il-access",
        "hand.tap": "il-touch", "lock.open": "il-unlock", "lock.shield.fill": "il-shield",
        "sparkles": "il-spark", "wand.and.stars": "il-wand", "paperplane": "il-send",
        "text.bubble": "il-chat", "character.bubble": "il-chat", "character.textbox": "il-text",
        "text.alignleft": "il-text", "text.viewfinder": "il-captions", "pencil.and.outline": "il-edit",
        "doc.plaintext": "il-file", "doc.zipper": "il-archive", "doc.text.magnifyingglass": "il-find",
        "book.pages": "il-words", "questionmark.circle": "il-help", "checklist": "il-checklist",
        "checkmark": "il-check", "checkmark.circle": "il-verified", "checkmark.seal": "il-verified",
        "xmark.circle.fill": "il-clear",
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
    /// Solid, whatever stands behind it: the words of another window that shine through make its
    /// own unreadable.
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

    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.shape
        if shape == .panel || contrast == .increased {
            content
                .background(Bauspiel.Palette.page, in: outline)
                .overlay { outline.stroke(
                    contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider,
                    lineWidth: Bauspiel.Line.capsuleEdge * 2
                ).clipShape(outline) }
        } else {
            content
                .background(Bauspiel.Palette.raised, in: outline)
                .overlay {
                    outline.stroke(Bauspiel.Palette.divider, lineWidth: Bauspiel.Line.capsuleEdge * 2)
                        .clipShape(outline)
                }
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

/// The leading sign of a row: needs you, or working.
struct SetupStateBadge: View {
    let glyph: StateGlyph

    var body: some View {
        StateGlyphView(glyph: glyph, size: 20)
            .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
    }
}

/// A row's tool in a soft square: the icon block, not pushable.
struct RowIconBadge: View {
    let symbol: String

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

// MARK: - Key cap

/// A key: the picture of the key you hold to talk, not a button.
///
/// Its rim is the outline's heavier lower edge, in the outline's colour, and
/// it is how far the key goes down. Reduce Motion keeps it still and swaps
/// the face to the rim colour instead.
struct KeyCap: View {
    let title: String
    var isPressed = false
    /// Drawn on an ink button: the rim would vanish into the ink, so it goes.
    var onInk = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        // How far the cap travels, and how much rim shows at rest.
        let rim = onInk ? 0 : Bauspiel.Size.keyCapRim
        let travels = isPressed && !reduceMotion
        let swaps = isPressed && reduceMotion

        LabelText(title)
            .foregroundStyle(swaps ? Bauspiel.Palette.onKeyEdge : Bauspiel.Palette.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Bauspiel.Size.keyCapPadding)
            .padding(.bottom, 1)
            .frame(
                minWidth: Bauspiel.Size.keyCap, minHeight: Bauspiel.Size.keyCap, maxHeight: Bauspiel.Size.keyCap
            )
            // Offered too little room, a cap that shrank would leave its own
            // name hanging over both edges.
            .fixedSize(horizontal: true, vertical: false)
            .background(swaps ? Bauspiel.Palette.keyEdge : Bauspiel.Palette.keyFace, in: shape)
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
    /// The small window is as light as a soft button in the dark, so there it takes one step more.
    var isOnCapsule = false

    func makeBody(configuration: Configuration) -> some View {
        BlockButton(configuration: configuration, kind: isOnCapsule ? .softOnCapsule : .soft)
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
    enum Kind { case ink, soft, softOnCapsule, quiet, icon }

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
        case .softOnCapsule:
            return pressed || isHovered ? Bauspiel.Palette.divider : Bauspiel.Palette.soft3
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

/// Use the library control in the floating transport, screen HUD and call banner.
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
        RecordDisc(active: isOn, diameter: Bauspiel.Size.record, showsRing: false)
            .scaleEffect(reduceMotion ? 1 : isPressed ? 0.92 : isHovered ? 1.06 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.2), value: isPressed)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Rows

/// A grouped section: its name above, a soft block holding its rows.
struct BlockSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)
                .padding(.bottom, 8)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupedCardSurface()
        }
    }
}

/// Words and their control: side by side while the words have room to be read,
/// the control under them where it would squeeze them, as three buttons or a
/// long language do in a narrow window.
struct RowLayout: Layout {
    /// The least the words get beside a control.
    static let readableWidth: CGFloat = 160
    static let spacing: CGFloat = 12
    static let stackedSpacing: CGFloat = 8

    static func isBeside(words: CGFloat, control: CGFloat, in width: CGFloat) -> Bool {
        width - control - spacing >= min(words, readableWidth)
    }

    /// The words, and the control when it takes any room.
    private func parts(_ subviews: Subviews) -> (words: LayoutSubview, control: LayoutSubview?)? {
        guard let words = subviews.first else { return nil }
        return (words, subviews.dropFirst().first { $0.sizeThatFits(.unspecified).width > 0 })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let (words, control) = parts(subviews) else { return .zero }
        let ideal = [words, control].compactMap { $0?.sizeThatFits(.unspecified).width }
        let width = proposal.width ?? ideal.reduce(0, +) + CGFloat(ideal.count - 1) * Self.spacing
        return CGSize(width: width, height: arrange(words, control, in: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let (words, control) = parts(subviews) else { return }
        let places = arrange(words, control, in: bounds.width)
        for (part, frame) in [(words, places.words), (control, places.control)] {
            guard let part else { continue }
            part.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: Self.offer(part, frame.width)
            )
        }
    }

    /// The width a part is told, the same when it is measured and when it is
    /// placed: a line that just fits must not leave room for a second one.
    ///
    /// Two buttons told their exact width together share it in halves, and the
    /// longer one loses its end. Told nothing, each takes its own.
    private static func offer(_ part: LayoutSubview, _ width: CGFloat) -> ProposedViewSize {
        part.sizeThatFits(.unspecified).width <= width + 0.5 ? .unspecified : ProposedViewSize(width: width, height: nil)
    }

    private func arrange(
        _ words: LayoutSubview, _ control: LayoutSubview?, in width: CGFloat
    ) -> (words: CGRect, control: CGRect, height: CGFloat) {
        func height(_ width: CGFloat) -> CGFloat { words.sizeThatFits(Self.offer(words, width)).height }
        guard let control else {
            let tall = height(width)
            return (CGRect(x: 0, y: 0, width: width, height: tall), .zero, tall)
        }
        let size = control.sizeThatFits(.unspecified)

        if Self.isBeside(words: words.sizeThatFits(.unspecified).width, control: size.width, in: width) {
            let rest = width - size.width - Self.spacing
            let lines = height(rest)
            let tall = max(lines, size.height)
            return (
                CGRect(x: 0, y: (tall - lines) / 2, width: rest, height: lines),
                CGRect(x: width - size.width, y: (tall - size.height) / 2, width: size.width, height: size.height),
                tall
            )
        }
        let lines = height(width)
        let under = control.sizeThatFits(Self.offer(control, width))
        return (
            CGRect(x: 0, y: 0, width: width, height: lines),
            CGRect(x: 0, y: lines + Self.stackedSpacing, width: min(under.width, width), height: under.height),
            lines + Self.stackedSpacing + under.height
        )
    }
}

/// One row inside a group: its tool, its name, its control on the right.
struct BlockRow<Control: View>: View {
    let title: String
    var detail: String?
    var symbol: String?
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                RowIconBadge(symbol: symbol)
            }
            RowLayout {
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
                HStack(spacing: 0) { control() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
    }
}

/// A rule between rows inside a group.
struct BlockDivider: View {
    /// Where the words of a row with a tool begin.
    static let words: CGFloat = 16 + Bauspiel.Size.iconBlock + 12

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

// MARK: - The dictation key, pressed

/// Whether the dictation key is down, heard through this app's own windows.
@MainActor
final class KeyEcho: ObservableObject {
    @Published private(set) var isDown = false

    private var monitor: Any?

    func start(for hotkey: @escaping @MainActor () -> DictationHotkey) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags.rawValue
            MainActor.assumeIsolated {
                let key = hotkey()
                guard keyCode == key.keyCode else { return }
                self?.isDown = flags & key.sideMask != 0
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
