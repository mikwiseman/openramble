import SwiftUI

// The solid paper controls use native type. Glass is reserved for tools
// that float above the page. Every control has a 44 pt minimum target.

private typealias Palette = Bauspiel.Palette
private typealias Size = Bauspiel.Size
private typealias Motion = Bauspiel.Motion

/// With Increase Contrast every soft block gains a 1 pt edge.
private struct ContrastEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    var shown = true
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if shown, contrast == .increased {
                shape.strokeBorder(Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
            }
        }
    }
}

private var block: RoundedRectangle { RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous) }
/// A capsule around one line. Around two its ends would cut the words.
private var button: RoundedRectangle { RoundedRectangle(cornerRadius: Size.controlWide / 2, style: .continuous) }

/// The one main action on a screen: an ink block with the word in the page colour.
struct InkButtonStyle: ButtonStyle {
    /// Across the screen, 52 tall.
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            // One line, two at the largest text sizes rather than cut short.
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? Palette.onInk : Palette.secondary)
            .padding(.horizontal, wide ? 24 : Size.buttonPadding)
            .frame(minWidth: Size.buttonMinWidth, maxWidth: wide ? .infinity : nil,
                   minHeight: wide ? Size.controlWide : Size.control)
            .background(isEnabled ? (configuration.isPressed ? Palette.ink3 : Palette.ink) : Palette.well, in: button)
            .contentShape(button)
            .modifier(PaperPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// Any other action: a soft block holding a bold word.
struct SoftButtonStyle: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            // One line, two at the largest text sizes rather than cut short.
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? Palette.ink : Palette.secondary)
            .padding(.horizontal, wide ? 24 : Size.buttonPadding)
            .frame(minWidth: Size.buttonMinWidth, maxWidth: wide ? .infinity : nil,
                   minHeight: wide ? Size.controlWide : Size.control)
            .background(isEnabled && configuration.isPressed ? Palette.wellHi : Palette.well, in: button)
            .modifier(ContrastEdge(shape: button, shown: isEnabled))
            .contentShape(button)
            .modifier(PaperPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// Keep the entire height tappable even when only the title is visible.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            // One line, two at the largest text sizes rather than cut short.
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? Palette.ink : Palette.secondary)
            .padding(.horizontal, Size.quietPadding)
            .frame(minWidth: Size.target, minHeight: Size.control)
            .background(configuration.isPressed ? Palette.well : .clear, in: block)
            .contentShape(block)
            .modifier(PaperPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// One sign in a soft square: 36 seen, 44 to the touch.
struct IconBlockStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Palette.ink : Palette.secondary)
            .frame(width: Size.iconBlock, height: Size.iconBlock)
            .background(isEnabled ? (configuration.isPressed ? Palette.wellHi : Palette.well) : .clear, in: block)
            .modifier(ContrastEdge(shape: block, shown: isEnabled))
            .frame(width: Size.target, height: Size.target)
            .contentShape(.rect)
            .modifier(PaperPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// The shared drawings used in menus and toolbars.
enum Tool {
    /// For a menu or a list row, where the system sizes it.
    static func image(_ name: String) -> Image {
        Image(name)
    }
}

/// A tool at the icon size, scaling with Dynamic Type.
struct ToolImage: View {
    let name: String
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = Bauspiel.Size.icon

    var body: some View {
        Image(name)
            .resizable()
            .frame(width: iconSize, height: iconSize)
    }
}

/// A floating circular control: real system Liquid Glass on iOS 26+,
/// solid soft disc below 26 or when Reduce Transparency / Increase Contrast is on.
struct GlassCircle: View {
    let tool: String
    var diameter: CGFloat = 52
    let label: LocalizedStringKey
    /// The word under the disc, where the sign alone does not say what it does.
    var caption: LocalizedStringKey?
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            ToolImage(name: tool)
                .foregroundStyle(Palette.ink)
                .frame(width: diameter, height: diameter)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(FloatingGlassCircleModifier(reduceTransparency: reduceTransparency, highContrast: contrast == .increased))
        .accessibilityLabel(label)
        .accessibilityInputLabels(caption.map { [Text($0), Text(label)] } ?? [Text(label)])
        .overlay(alignment: .top) {
            if let caption {
                Text(caption)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Palette.secondary)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .fixedSize()
                    .padding(.top, diameter + 3)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct FloatingGlassCircleModifier: ViewModifier {
    let reduceTransparency: Bool
    let highContrast: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency, !highContrast {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
                .background(Palette.raised, in: Circle())
                .overlay {
                    Circle().strokeBorder(
                        highContrast ? Palette.edge : Palette.hairline,
                        lineWidth: highContrast ? Bauspiel.Line.contrastEdge : 1
                    )
                }
        }
    }
}

extension View {
    /// Floating capsule control: real system Liquid Glass on iOS 26+, solid `soft` fallback below.
    func floatingGlassCapsule(interactive: Bool = true) -> some View {
        modifier(FloatingGlassCapsuleModifier(interactive: interactive))
    }

    /// Screen's one prominent tinted glass button ("Get started", Copy on Stage result).
    func prominentGlassAction() -> some View {
        modifier(ProminentGlassActionModifier())
    }
}

/// What stands over words that scroll. `well` is see-through and would let
/// them show between its own, so this one is opaque.
private struct OverWordsModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let block = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        content
            .background(Palette.raised, in: block)
            .overlay {
                block.strokeBorder(
                    contrast == .increased ? Palette.edge : Palette.hairline,
                    lineWidth: contrast == .increased ? Bauspiel.Line.contrastEdge : 1
                )
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func standsOverWords() -> some View { modifier(OverWordsModifier()) }
}

private struct FloatingGlassCapsuleModifier: ViewModifier {
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency, contrast != .increased {
            if interactive {
                content.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content.glassEffect(.regular, in: .capsule)
            }
        } else {
            content
                .background(Palette.raised, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        contrast == .increased ? Palette.edge : Palette.hairline,
                        lineWidth: contrast == .increased ? Bauspiel.Line.contrastEdge : 1
                    )
                }
        }
    }
}

private struct ProminentGlassActionModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency, contrast != .increased {
            content
                .typeset(Bauspiel.Typography.label)
                .foregroundStyle(Palette.onInk)
                .buttonStyle(.glassProminent)
                .tint(Palette.ink)
                .controlSize(.large)
        } else {
            content
                .buttonStyle(.ink)
        }
    }
}

/// Groups neighbouring glass controls into one `GlassEffectContainer` on iOS 26+
/// so they merge and share backdrop sampling without nesting glass on glass.
struct FloatingGlassGroup<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// A determinate download. The leading edge follows the reading direction.
struct ProgressBlocks: View {
    let fraction: Double
    var stalled = false

    var body: some View {
        ProgressView(value: min(1, max(0, fraction)))
            .progressViewStyle(.linear)
            .tint(stalled ? Palette.secondary : Palette.ink)
            .frame(minWidth: 120, maxWidth: 240, minHeight: 16)
            .accessibilityLabel("Speech model")
    }
}

/// A writing surface with the focus ring outside its edge.
struct FieldBlock<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .typeset(Bauspiel.Typography.body)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Size.fieldPadding)
            .frame(minHeight: Size.control)
            .background(Palette.well, in: block)
            .overlay {
                block.strokeBorder(Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                if focused {
                    block.inset(by: -Bauspiel.Line.focusGap)
                        .strokeBorder(Palette.ink, lineWidth: Bauspiel.Line.focusRing)
                }
            }
            .animation(Motion.quick, value: focused)
    }
}

/// The chosen segment uses the card surface and an inset corner radius.
struct Switcher<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var label: LocalizedStringKey
    @Namespace private var chosen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isChosen = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .typeset(Bauspiel.Typography.labelCompact)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        // As large as the segment holds, and never without its end.
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, Size.segmentPadding)
                        .frame(maxWidth: .infinity, minHeight: Size.segment)
                        .background {
                            if isChosen {
                                let segment = RoundedRectangle(cornerRadius: Bauspiel.Radius.block - Size.trayInset)
                                segment
                                    .fill(Palette.raised)
                                    .overlay {
                                        segment.strokeBorder(Palette.hairline, lineWidth: Bauspiel.Line.segmentEdge)
                                    }
                                    .modifier(ContrastEdge(shape: segment))
                                    .matchedGeometryEffect(id: "chosen", in: chosen)
                            }
                        }
                        // The tray's inset above and below belongs to the
                        // segment, so each one answers to a full 44 pt.
                        .padding(.vertical, Size.trayInset)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, Size.trayInset)
        .background(Palette.well, in: block)
        .modifier(ContrastEdge(shape: block))
        .animation(reduceMotion ? nil : Motion.slide, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A take in a list: plain text at rest, the next soft step while pressed.
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Palette.well : .clear, in: block)
            .contentShape(.rect)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == InkButtonStyle {
    static var ink: InkButtonStyle { InkButtonStyle() }
    static var inkWide: InkButtonStyle { InkButtonStyle(wide: true) }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

extension ButtonStyle where Self == IconBlockStyle {
    static var iconBlock: IconBlockStyle { IconBlockStyle() }
}

extension View {
    /// A person's own words, across the width and aligned by their language
    /// rather than the interface's: an English take stays at the left when
    /// the app is in Hebrew.
    func inItsOwnDirection(_ words: String) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, words.runsRightToLeft ? .rightToLeft : .leftToRight)
    }

    /// Says a message aloud when it comes, for whoever does not see it appear.
    func announces(_ message: String?) -> some View {
        onChange(of: message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }
}
