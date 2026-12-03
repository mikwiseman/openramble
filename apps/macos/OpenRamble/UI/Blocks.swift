import AppKit
import SwiftUI

/// The parts every OpenRamble surface is built from.
///
/// Four principles, applied across every window and floating control:
///
/// - **Glass floats, content rests.** Floating surfaces — the dictation block,
///   the recording dock, the screen-recording HUD — are true Liquid Glass on
///   macOS 26+ (capsule for a single line, continuous panel when holding more).
///   Content never wears glass.
/// - **Layered architectural calm.** Windows use a serene adaptive canvas with
///   crisp elevated grouped cards, concentric curvature, and inset hairlines so
///   hierarchy is felt immediately without visual noise.
/// - **Your words are set in a serif.** The instrument speaks in optically
///   calibrated SF Pro and tabular SF Mono; what you said is set in New York,
///   wherever it appears.
/// - **Physical tactility.** The dictation key sits in a machined key-well and
///   depresses with the real key; every interactive control acknowledges hover
///   and press cleanly while respecting Reduced Motion.

// MARK: - Surface Palette

enum SurfacePalette {
    /// Calm layered window canvas (Settings, Onboarding, Sheets).
    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.088, green: 0.088, blue: 0.096)
            : Color(red: 0.961, green: 0.961, blue: 0.970)
    }

    /// Clean manuscript reading surface (Library detail, trial editor).
    static func paper(for scheme: ColorScheme) -> Color {
        Color(nsColor: .textBackgroundColor)
    }

    /// Elevated grouped card resting on `canvas`.
    static func card(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.135, green: 0.135, blue: 0.146)
            : Color.white
    }

    /// Subtle interactive hover fill for clickable cards.
    static func cardHover(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.165, green: 0.165, blue: 0.178)
            : Color(red: 0.992, green: 0.992, blue: 0.996)
    }

    /// Recessed surface inside a card or paper (key wells, code blocks, tracks).
    static func recessed(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.055)
            : Color.black.opacity(0.036)
    }

    /// Subtle control hover pill fill.
    static func hoverFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.055)
    }

    /// Crisp adaptive hairline divider.
    static func hairline(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast {
            return scheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(0.32)
        }
        return scheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.075)
    }

    /// Top-lit card border gradient: crisp specular rim in dark mode, delicate
    /// grounded edge in light mode.
    static func cardStroke(for scheme: ColorScheme, increasedContrast: Bool) -> LinearGradient {
        if increasedContrast {
            let color = scheme == .dark ? Color.white.opacity(0.48) : Color.black.opacity(0.42)
            return LinearGradient(colors: [color, color], startPoint: .top, endPoint: .bottom)
        }
        if scheme == .dark {
            return LinearGradient(
                colors: [Color.white.opacity(0.14), Color.white.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.black.opacity(0.06), Color.black.opacity(0.095)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Soft grounded elevation shadow under Light mode cards.
    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.045)
    }
}

// MARK: - Type

extension Font {
    /// What the person said. Regular weight, New York serif, room between lines.
    static func words(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    /// A page's one headline: the same serif, larger, never bold.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    /// Clean title-case section header above a grouped card.
    static let sectionTitle = Font.system(size: 12, weight: .semibold)

    /// The sentence under a name, and every gray line read as a sentence.
    static let detail = Font.system(size: 12)

    /// The smallest type the app sets, for a time or a count beside something larger.
    static let small = Font.system(size: 11)
}

extension View {
    /// Display serif with calibrated negative optical tracking.
    func displayHeading(_ size: CGFloat) -> some View {
        self
            .font(.display(size))
            .tracking(-size * 0.022)
    }
}

// MARK: - Brand Mark

/// OpenRamble's geometric triangle-and-waveform emblem, rendered as crisp
/// vector paths so Welcome and About stay sharp at every DPI and appearance.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let apex = CGPoint(x: w * 0.5, y: h * 0.10)
            let bottomLeft = CGPoint(x: w * 0.05, y: h * 0.88)
            let bottomRight = CGPoint(x: w * 0.95, y: h * 0.88)

            var triangle = Path()
            triangle.move(to: apex)
            triangle.addLine(to: bottomRight)
            triangle.addLine(to: bottomLeft)
            triangle.closeSubpath()

            context.drawLayer { layer in
                layer.fill(triangle, with: .foreground)

                // Cut crisp rising soundwave pills out of the triangle base,
                // faithful to OpenRamble's geometric AppIcon mark.
                layer.blendMode = .destinationOut
                let heights: [CGFloat] = size <= 30
                    ? [0.16, 0.28, 0.35, 0.23, 0.39, 0.45, 0.18]
                    : [0.14, 0.26, 0.34, 0.27, 0.20, 0.36, 0.44, 0.37, 0.16]
                let barCount = CGFloat(heights.count)
                let span = w * 0.68
                let startX = (w - span) / 2
                let step = span / barCount
                let barWidth = step * 0.58
                let baseY = h * 0.835

                for (index, ratio) in heights.enumerated() {
                    let barHeight = max(barWidth, h * ratio)
                    let x = startX + CGFloat(index) * step + (step - barWidth) / 2
                    let rect = CGRect(x: x, y: baseY - barHeight, width: barWidth, height: barHeight)
                    layer.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(.white))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Glass

/// The two shapes a floating block takes.
enum GlassShape {
    /// One line: a capsule, one unit tall.
    case capsule
    /// More than a line: a panel with the surface radius.
    case panel

    var shape: AnyShape {
        switch self {
        case .capsule: return AnyShape(Capsule(style: .continuous))
        case .panel: return AnyShape(RoundedRectangle(cornerRadius: GlassTokens.Radius.surface, style: .continuous))
        }
    }
}

extension View {
    /// One piece of Liquid Glass around this content.
    func glassBlock(_ shape: GlassShape = .capsule) -> some View {
        modifier(GlassBlock(shape: shape))
    }

    /// An elevated architectural card inside a window, for objects and hero tiles.
    func contentBlock(padding: CGFloat = GlassTokens.Block.padding) -> some View {
        modifier(ContentBlock(padding: padding, tint: nil))
    }

    /// A card carrying a semantic status tint: orange for waiting/attention,
    /// green for verified completion.
    func contentBlock(_ tint: StatusColorRole, padding: CGFloat = GlassTokens.Block.padding) -> some View {
        modifier(ContentBlock(padding: padding, tint: tint))
    }

    /// Calm elevated grouped card surface used by sections and checklists.
    func groupedCardSurface(cornerRadius: CGFloat = GlassTokens.Radius.card) -> some View {
        modifier(GroupedCardSurface(cornerRadius: cornerRadius))
    }
}

private struct GlassBlock: ViewModifier {
    let shape: GlassShape

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let outline = shape.shape
        if reduceTransparency {
            content
                .background(SurfacePalette.card(for: colorScheme), in: outline)
                .overlay { outline.stroke(.primary.opacity(0.42), lineWidth: GlassTokens.Stroke.emphasised) }
        } else if #available(macOS 26.0, *) {
            // Host Liquid Glass as the backing layer so semantic status colors
            // (recording red, working blue, waiting orange, success green) and
            // solid interactive pills keep full fidelity rather than being
            // vibrancy-stripped inside NSGlassEffectView's template pass.
            content
                .background {
                    Color.clear
                        .glassEffect(.regular, in: outline)
                }
                .overlay {
                    if contrast == .increased {
                        outline.stroke(.primary.opacity(0.42), lineWidth: GlassTokens.Stroke.emphasised)
                    }
                }
        } else {
            content
                .background(.regularMaterial, in: outline)
                .overlay {
                    outline.stroke(
                        .primary.opacity(GlassTokens.Stroke.opacity(increasedContrast: contrast == .increased)),
                        lineWidth: GlassTokens.Stroke.hairline
                    )
                }
        }
    }
}

private struct ContentBlock: ViewModifier {
    let padding: CGFloat
    let tint: StatusColorRole?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                if let tint {
                    shape.strokeBorder(
                        tint.color.opacity(contrast == .increased ? 0.65 : (colorScheme == .dark ? 0.30 : 0.22)),
                        lineWidth: contrast == .increased ? GlassTokens.Stroke.emphasised : 0.75
                    )
                } else {
                    shape.strokeBorder(
                        SurfacePalette.cardStroke(for: colorScheme, increasedContrast: contrast == .increased),
                        lineWidth: contrast == .increased ? GlassTokens.Stroke.emphasised : 0.75
                    )
                }
            }
            .shadow(
                color: tint == nil ? SurfacePalette.cardShadow(for: colorScheme) : .clear,
                radius: colorScheme == .dark ? 6 : 4,
                y: 1.5
            )
    }

    private var fill: AnyShapeStyle {
        if let tint {
            return AnyShapeStyle(tint.color.opacity(colorScheme == .dark ? 0.14 : 0.085))
        }
        return AnyShapeStyle(SurfacePalette.card(for: colorScheme))
    }
}

private struct GroupedCardSurface: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .background(SurfacePalette.card(for: colorScheme), in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    SurfacePalette.cardStroke(for: colorScheme, increasedContrast: contrast == .increased),
                    lineWidth: contrast == .increased ? GlassTokens.Stroke.emphasised : 0.75
                )
            }
            .shadow(
                color: SurfacePalette.cardShadow(for: colorScheme),
                radius: colorScheme == .dark ? 5 : 3,
                y: 1
            )
    }
}

// MARK: - State glyph & Status Pill

/// The shape each state wears. Shape and word carry the state; color only
/// confirms it, so every state reads in grayscale and under any color filter.
enum StateGlyph: Equatable {
    /// A hollow gray ring: the key is down and no sound has arrived. Silence is never red.
    case silent
    /// A red disc: the microphone is capturing. Red means nothing else.
    case listening
    /// A red lock: capturing with the key let go.
    case handsFree
    /// An open blue ring: the words are being written down.
    case working
    /// An orange bar: words wait for the person. Never a dot, so it cannot
    /// pass for the system's orange microphone indicator.
    case waiting
    /// A green clipboard sign: the words are safely copied to the clipboard.
    case copied
    /// A green check: the words landed or succeeded.
    case pasted
    /// An outlined tray, in ink: the words are kept in History.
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
        case .working, .info: return .processing
        case .waiting, .attention: return .attention
        case .pasted, .copied: return .success
        case .silent, .kept, .nothing: return nil
        }
    }
}

struct StateGlyphView: View {
    let glyph: StateGlyph
    var size: CGFloat = 14

    var body: some View {
        mark
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var color: Color { glyph.colorRole?.color ?? .primary }

    @ViewBuilder
    private var mark: some View {
        switch glyph {
        case .silent:
            Circle()
                .strokeBorder(.secondary, lineWidth: max(1.25, size / 8.5))
                .padding(size / 14)
        case .listening:
            Circle()
                .fill(color)
                .padding(size / 14)
        case .handsFree:
            symbol("lock.fill")
        case .working:
            Circle()
                .trim(from: 0.12, to: 0.88)
                .stroke(color, style: StrokeStyle(lineWidth: max(1.5, size / 6.8), lineCap: .round))
                .rotationEffect(.degrees(90))
                .padding(size / 7)
        case .waiting:
            RoundedRectangle(cornerRadius: size / 5, style: .continuous)
                .fill(color)
                .frame(width: size, height: size * 0.44)
        case .copied:
            symbol("doc.on.clipboard")
        case .pasted:
            symbol("checkmark")
        case .kept:
            symbol("tray")
        case .nothing:
            Capsule()
                .fill(.secondary)
                .frame(width: size, height: max(1.5, size / 8))
        case .info:
            symbol("info.circle.fill")
        case .attention:
            symbol("exclamationmark.triangle.fill")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.86, weight: .bold))
            .foregroundStyle(glyph.colorRole == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(color))
    }
}

/// Tactile circular medallion for setup checklist rows.
struct SetupStateBadge: View {
    let glyph: StateGlyph
    var symbol: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Circle()
                .fill(background)
                .overlay {
                    Circle()
                        .strokeBorder(border, lineWidth: 0.75)
                }

            switch glyph {
            case .pasted:
                Image(systemName: "checkmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white)
            case .attention:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StatusColorRole.attention.color)
            case .working:
                StateGlyphView(glyph: .working, size: 14)
            default:
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Circle()
                        .strokeBorder(.secondary.opacity(0.65), lineWidth: 1.5)
                        .frame(width: 12, height: 12)
                }
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    private var background: Color {
        switch glyph {
        case .pasted:
            return StatusColorRole.success.color
        case .attention:
            return StatusColorRole.attention.color.opacity(colorScheme == .dark ? 0.20 : 0.14)
        case .working:
            return StatusColorRole.processing.color.opacity(colorScheme == .dark ? 0.20 : 0.12)
        default:
            return SurfacePalette.recessed(for: colorScheme)
        }
    }

    private var border: Color {
        switch glyph {
        case .pasted:
            return StatusColorRole.success.color.opacity(0.25)
        case .attention:
            return StatusColorRole.attention.color.opacity(0.30)
        case .working:
            return StatusColorRole.processing.color.opacity(0.28)
        default:
            return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
        }
    }
}

/// Subtle leading rounded-square icon badge for settings and setup rows.
struct RowIconBadge: View {
    let symbol: String
    var tint: Color = .secondary
    var prominent: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(prominent ? .white : tint)
            .frame(width: 26, height: 26)
            .background(
                prominent
                    ? AnyShapeStyle(tint.gradient)
                    : AnyShapeStyle(
                        tint == .secondary
                            ? SurfacePalette.recessed(for: colorScheme)
                            : tint.opacity(colorScheme == .dark ? 0.20 : 0.13)
                    ),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Quiet semantic status capsule (e.g., "Allowed", "Ready").
struct StatusPill: View {
    let title: String
    var role: StatusColorRole? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(role?.color ?? .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                (role?.color ?? .primary).opacity(colorScheme == .dark ? 0.16 : 0.10),
                in: Capsule(style: .continuous)
            )
    }
}

// MARK: - Key cap

/// A key, machined as the physical object a finger rests on.
///
/// The dictation key is the one physical gesture the app owns, so it sits in a
/// sculpted keyboard well with a lit concave face, a crisp specular top edge,
/// and physical travel that responds directly to the real key.
struct KeyCap: View {
    enum Size {
        /// Inside a line of text or a button.
        case inline
        /// A setting's current value.
        case large
        /// The one thing on the screen: onboarding.
        case hero

        var height: CGFloat {
            switch self {
            case .inline: return 22
            case .large: return 58
            case .hero: return 126
            }
        }

        var radius: CGFloat {
            switch self {
            case .inline: return 6
            case .large: return 13
            case .hero: return 24
            }
        }

        /// How far the cap travels, and how much of its side shows at rest.
        var travel: CGFloat {
            switch self {
            case .inline: return 1.5
            case .large: return 4
            case .hero: return 7
            }
        }

        var wellInset: CGFloat {
            switch self {
            case .inline: return 0
            case .large: return 4
            case .hero: return 7
            }
        }
    }

    let title: String
    var size: Size = .inline
    var isPressed = false
    /// Drawn on the ink of a primary button rather than on a surface.
    var onInk = false
    /// Subtle hover highlight when the cap acts as a clickable control.
    var isHovered = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if size == .inline || onInk {
                capBody
            } else {
                // Machined recessed keyboard well surrounding large/hero keys.
                let wellRadius = size.radius + size.wellInset
                capBody
                    .padding(.horizontal, size.wellInset)
                    .padding(.top, size.wellInset)
                    .padding(.bottom, size.wellInset)
                    .background(
                        RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
                            .fill(wellFill)
                            .overlay {
                                RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
                                    .strokeBorder(wellBorder, lineWidth: 1)
                            }
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var capBody: some View {
        label
            .frame(minWidth: minWidth, minHeight: size.height, maxHeight: size.height)
            .background(face, in: shape)
            .overlay {
                // Crisp specular top highlight that makes the key read as machined hardware.
                shape.strokeBorder(edgeGradient, lineWidth: size == .inline ? 0.75 : 1)
            }
            .offset(y: isPressed ? size.travel : 0)
            .background {
                // Physical key-skirt visible below the cap at rest, disappearing on travel.
                shape.fill(side).offset(y: size.travel)
            }
            .padding(.bottom, size.travel)
            .shadow(
                color: shadow,
                radius: isPressed ? shadowRadius * 0.3 : shadowRadius,
                y: isPressed ? 1 : shadowOffsetY
            )
            .animation(reduceMotion ? nil : .spring(duration: 0.13, bounce: 0.18), value: isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size.radius, style: .continuous)
    }

    private var minWidth: CGFloat {
        switch size {
        case .inline: return size.height
        case .large: return 126
        case .hero: return 248
        }
    }

    @ViewBuilder
    private var label: some View {
        switch size {
        case .inline:
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
        case .large:
            Text(title)
                .font(.system(size: 19, weight: .medium))
                .tracking(-0.2)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 20)
        case .hero:
            Text(title)
                .font(.system(size: 34, weight: .medium))
                .tracking(-0.6)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 38)
        }
    }

    private var isDark: Bool { colorScheme == .dark }

    private var wellFill: LinearGradient {
        if isDark {
            return LinearGradient(
                colors: [Color(white: 0.045), Color(white: 0.085)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.black.opacity(0.085), Color.black.opacity(0.045)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var wellBorder: Color {
        if contrast == .increased { return .primary.opacity(0.35) }
        return isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    /// Lit from above: subtle matte keycap dish with hover brightness lift.
    private var face: LinearGradient {
        let colors: [Color]
        if onInk {
            colors = isDark
                ? [Color.black.opacity(0.07), Color.black.opacity(0.12)]
                : [Color.white.opacity(0.22), Color.white.opacity(0.14)]
        } else if isDark {
            let top = isHovered ? 0.30 : 0.265
            let bottom = isHovered ? 0.235 : 0.205
            colors = [Color(white: top), Color(white: bottom)]
        } else {
            let top = isHovered ? 1.0 : 0.995
            let bottom = isHovered ? 0.975 : 0.952
            colors = [Color(white: top), Color(white: bottom)]
        }
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private var edgeGradient: LinearGradient {
        if onInk {
            let color = isDark ? Color.black.opacity(0.30) : Color.white.opacity(0.45)
            return LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .top, endPoint: .bottom)
        }
        if contrast == .increased {
            let color = Color.primary.opacity(0.55)
            return LinearGradient(colors: [color, color], startPoint: .top, endPoint: .bottom)
        }
        if isDark {
            return LinearGradient(
                colors: [Color.white.opacity(isHovered ? 0.32 : 0.24), Color.white.opacity(0.07)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.white, Color.black.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var side: Color {
        if onInk { return .clear }
        return isDark ? Color(white: 0.115) : Color(white: 0.81)
    }

    private var shadow: Color {
        guard !onInk, size != .inline else { return .clear }
        return .black.opacity(isDark ? 0.45 : 0.14)
    }

    private var shadowRadius: CGFloat {
        switch size {
        case .inline: return 0
        case .large: return 4
        case .hero: return 9
        }
    }

    private var shadowOffsetY: CGFloat {
        switch size {
        case .inline: return 0
        case .large: return 2.5
        case .hero: return 5
        }
    }
}

// MARK: - Buttons

/// The one decisive action a block or step offers: crisp high-contrast ink capsule.
struct InkButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        InkButtonBody(configuration: configuration, prominent: prominent)
    }
}

private struct InkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let dark = colorScheme == .dark
        let baseFill = dark ? Color.white : Color(white: 0.10)
        let fillOpacity: Double = configuration.isPressed ? 0.82 : (isHovered && isEnabled ? 0.91 : 1.0)

        configuration.label
            .font(.system(size: prominent ? 13.5 : 13, weight: .semibold))
            .foregroundStyle(dark ? Color.black : Color.white)
            .padding(.horizontal, prominent ? 20 : 15)
            .frame(minHeight: prominent ? 38 : 34)
            .background(baseFill.opacity(fillOpacity), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        dark ? Color.black.opacity(0.08) : Color.white.opacity(0.16),
                        lineWidth: 0.5
                    )
            }
            .shadow(
                color: prominent && isEnabled ? Color.black.opacity(dark ? 0.25 : 0.14) : .clear,
                radius: isHovered ? 6 : 3,
                y: 1.5
            )
            .opacity(isEnabled ? 1 : 0.38)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.2), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .contentShape(Capsule(style: .continuous))
            .onHover { isHovered = $0 }
    }
}

/// The quiet exit or secondary action: words that reveal a soft capsule on hover.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietButtonBody(configuration: configuration)
    }
}

private struct QuietButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isHovered && isEnabled ? .primary : .secondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(
                fillColor,
                in: Capsule(style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .spring(duration: 0.15, bounce: 0.15), value: configuration.isPressed)
            .contentShape(Capsule(style: .continuous))
            .onHover { isHovered = $0 }
    }

    private var fillColor: Color {
        if configuration.isPressed { return Color.primary.opacity(0.11) }
        if isHovered && isEnabled { return SurfacePalette.hoverFill(for: colorScheme) }
        return .clear
    }
}

/// Tactile hover-reactive pill or circular icon button used in transports and HUDs.
struct TactilePillButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 12
    var height: CGFloat = 34
    var isCircular: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        TactilePillButtonBody(
            configuration: configuration,
            horizontalPadding: horizontalPadding,
            height: height,
            isCircular: isCircular
        )
    }
}

private struct TactilePillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let horizontalPadding: CGFloat
    let height: CGFloat
    let isCircular: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = isCircular ? AnyShape(Circle()) : AnyShape(Capsule(style: .continuous))
        configuration.label
            .padding(.horizontal, isCircular ? 0 : horizontalPadding)
            .frame(minWidth: isCircular ? height : nil, minHeight: height, maxHeight: height)
            .background(background, in: shape)
            .opacity(isEnabled ? 1 : 0.38)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .spring(duration: 0.15, bounce: 0.2), value: configuration.isPressed)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }

    private var background: Color {
        if configuration.isPressed { return Color.primary.opacity(0.13) }
        if isHovered && isEnabled { return SurfacePalette.hoverFill(for: colorScheme) }
        return .clear
    }
}

/// Tactile recording red primary capsule/circle button (Record / Stop).
struct RecordingPillButtonStyle: ButtonStyle {
    var height: CGFloat = 38
    var horizontalPadding: CGFloat = 16
    var isCircular: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        RecordingPillButtonBody(
            configuration: configuration,
            height: height,
            horizontalPadding: horizontalPadding,
            isCircular: isCircular
        )
    }
}

private struct RecordingPillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let height: CGFloat
    let horizontalPadding: CGFloat
    let isCircular: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = isCircular ? AnyShape(Circle()) : AnyShape(Capsule(style: .continuous))
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, isCircular ? 0 : horizontalPadding)
            .frame(minWidth: isCircular ? height : nil, minHeight: height, maxHeight: height)
            .background(StatusColorRole.recording.color, in: shape)
            .overlay {
                if configuration.isPressed {
                    shape.fill(Color.black.opacity(0.14))
                } else if isHovered && isEnabled {
                    shape.fill(Color.white.opacity(0.08))
                }
            }
            .overlay {
                shape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(
                color: StatusColorRole.recording.color.opacity(isHovered && isEnabled ? 0.34 : 0.22),
                radius: isHovered ? 7 : 4,
                y: 1.5
            )
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.25), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }
}

/// A control that floats on content: Liquid Glass on macOS 26, bordered before it.
extension View {
    @ViewBuilder
    func floatingButtonStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}

/// Compact rounded-square type emblem for recording rows in the Library sidebar.
struct RowDisc: View {
    let symbol: String
    var tint: Color = .secondary

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background(
                tint == .secondary
                    ? SurfacePalette.recessed(for: colorScheme)
                    : tint.opacity(colorScheme == .dark ? 0.20 : 0.12),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Labels

/// Quiet uppercase-free label above an instrument tile or section.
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
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.sectionTitle)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - A page

/// A page of settings: one centred reading column over a serene canvas.
struct BlockPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                content()
            }
            .frame(maxWidth: GlassTokens.Block.column, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A grouped settings section: title above, elevated card holding its rows,
/// calm explanatory footer beneath.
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
                            .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 9)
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

/// Rows with no heading, grouped in a single elevated card.
struct BlockRows<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
    }
}

/// One row inside a grouped card: optional leading icon, name on the left, control on the right.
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
                RowIconBadge(symbol: symbol, tint: symbolTint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.detail)
                        .foregroundStyle(.secondary)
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

/// One line of a setup list: status badge, title + detail, and right-aligned action or status.
struct SetupRow<Action: View, Below: View>: View {
    let glyph: StateGlyph
    let title: String
    var detail: String?
    var symbol: String? = nil
    var spoken: (label: String, value: String)?
    @ViewBuilder var action: () -> Action
    @ViewBuilder var below: () -> Below

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            SetupStateBadge(glyph: glyph, symbol: symbol)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    words
                        .frame(maxWidth: .infinity, alignment: .leading)
                    action()
                        .fixedSize()
                }
                below()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 54)
    }
}

extension SetupRow {
    @ViewBuilder
    private var words: some View {
        let text = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.detail)
                    .foregroundStyle(.secondary)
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

/// Inset hairline divider between rows inside a grouped card.
struct BlockDivider: View {
    var inset: CGFloat = 16

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
            .frame(height: contrast == .increased ? GlassTokens.Stroke.emphasised : GlassTokens.Stroke.hairline)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// Free-form content inside a grouped card, matching row horizontal insets.
struct BlockCell<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 48)
    }
}

// MARK: - The dictation key, as a control

/// The dictation key drawn as a machined keycap that opens the list of keys.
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
