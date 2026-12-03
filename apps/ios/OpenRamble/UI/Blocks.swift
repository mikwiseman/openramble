import SwiftUI

// Bauspiel's blocks on the iPhone: each control in every state the design
// system draws. A block is 44 tall; one press for every flat block (1 pt
// down in 90 ms, the fill one step further from the page, back on a 150 ms
// spring); under Reduce Motion nothing travels and only the fill changes.

private typealias Palette = Bauspiel.Palette
private typealias Size = Bauspiel.Size
private typealias Motion = Bauspiel.Motion

/// The one press every flat block shares.
private struct FlatPress: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: pressed && !reduceMotion ? Motion.flatTravel : 0)
            .animation(pressed ? Motion.press : Motion.release, value: pressed)
    }
}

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

/// The one main action on a screen: an ink block with the word in the page colour.
struct InkButtonStyle: ButtonStyle {
    /// Across the screen, 52 tall.
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Palette.onInk : Palette.grey)
            .padding(.horizontal, wide ? 24 : Size.buttonPadding)
            .frame(minWidth: Size.buttonMinWidth, maxWidth: wide ? .infinity : nil,
                   minHeight: wide ? Size.controlWide : Size.control)
            .background(isEnabled ? (configuration.isPressed ? Palette.ink3 : Palette.ink) : .clear, in: block)
            .contentShape(block)
            .modifier(FlatPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// Any other action: a soft block holding a bold word.
struct SoftButtonStyle: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Palette.ink : Palette.grey)
            .padding(.horizontal, wide ? 24 : Size.buttonPadding)
            .frame(minWidth: Size.buttonMinWidth, maxWidth: wide ? .infinity : nil,
                   minHeight: wide ? Size.controlWide : Size.control)
            .background(isEnabled ? (configuration.isPressed ? Palette.soft3 : Palette.soft) : .clear, in: block)
            .modifier(ContrastEdge(shape: block, shown: isEnabled))
            .contentShape(block)
            .modifier(FlatPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// A quiet action: a bold ink word standing on a 2 pt ink slab as wide as
/// the word. Delete is one too, never red.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typeset(Bauspiel.Typography.label)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Palette.ink : Palette.grey)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isEnabled ? Palette.ink : .clear)
                    .frame(height: Bauspiel.Line.quietUnderline)
            }
            .padding(.horizontal, Size.quietPadding)
            .frame(minHeight: Size.control)
            .background(configuration.isPressed ? Palette.soft2 : .clear, in: block)
            .contentShape(block)
            .modifier(FlatPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// One sign in a soft square: 36 seen, 44 to the touch.
struct IconBlockStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Palette.ink : Palette.grey)
            .frame(width: Size.iconBlock, height: Size.iconBlock)
            .background(isEnabled ? (configuration.isPressed ? Palette.soft3 : Palette.soft) : .clear, in: block)
            .modifier(ContrastEdge(shape: block, shown: isEnabled))
            .frame(width: Size.target, height: Size.target)
            .contentShape(.rect)
            .modifier(FlatPress(pressed: configuration.isPressed && isEnabled))
    }
}

/// A tool beside the record block: the system's own glass, round, with one of
/// our tools in ink. Under Reduce Transparency the system makes it solid.
struct GlassCircle: View {
    let tool: String
    var diameter: CGFloat = 52
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(tool)
                .resizable()
                .frame(width: Size.icon, height: Size.icon)
                .foregroundStyle(Palette.ink)
                .frame(width: diameter, height: diameter)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// The record block: the thing you push to speak. A red disc on a darker rim
/// that is how far it travels; while you speak it is the stop block, the same
/// block squared at 6/7 the size. It never greys out: when something stands
/// in the way, pressing it starts the fix.
struct RecordBlock: View {
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            EmptyView()
        }
        .buttonStyle(RecordBlockStyle(recording: recording))
        .accessibilityLabel(recording ? "Stop" : "Record")
        .accessibilityHint(recording ? "Stops listening and writes your words." : "Starts listening.")
    }
}

private struct RecordBlockStyle: ButtonStyle {
    let recording: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let side = recording ? Size.stop : Size.record
        let rim = recording ? Size.stopRim : Size.recordRim
        let radius = recording ? Size.stopRadius : Size.record / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Under Reduce Motion the face stays and takes the rim's colour.
        let travel = pressed && !reduceMotion ? rim : 0
        ZStack {
            shape.fill(Palette.redRim)
                .frame(width: side, height: side)
                .offset(y: rim)
            shape.fill(pressed && reduceMotion ? Palette.redRim : Palette.red)
                .frame(width: side, height: side)
                .offset(y: travel)
        }
        .frame(width: Size.record, height: Size.record)
        .padding(.bottom, Size.recordRim)
        .contentShape(.rect)
        .animation(pressed ? Motion.press : Motion.release, value: pressed)
        .animation(reduceMotion ? .linear(duration: Motion.Seconds.crossFade) : Motion.move, value: recording)
    }
}

/// The listening sign while you speak: five columns of red blocks that the
/// voice builds. Before the microphone is live the row is soft.
struct LiveSkyline: View {
    let levels: [Float]
    var live = true
    /// A block's width.
    var unit: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sky = Skyline()

    var body: some View {
        let blockHeight = unit * 0.55
        HStack(alignment: .bottom, spacing: unit * 0.28) {
            ForEach(0..<Skyline.columns, id: \.self) { column in
                VStack(spacing: unit * 0.2) {
                    ForEach(0..<sky.heights[column], id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(live ? Palette.red : Palette.soft3)
                            .frame(width: unit, height: blockHeight)
                    }
                }
            }
        }
        .frame(height: unit * 4.2, alignment: .bottom)
        .onAppear { sky = Skyline(reduceMotion: reduceMotion) }
        .onChange(of: reduceMotion) { _, reduce in sky = Skyline(reduceMotion: reduce) }
        .onChange(of: levels) { _, levels in
            guard live else { return }
            sky.hear(levels, at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }
}

/// Ten blocks; the one in progress fills in proportion. Blue while bytes
/// arrive, grey while the network is quiet.
struct ProgressBlocks: View {
    let fraction: Double
    var stalled = false

    var body: some View {
        let fill = stalled ? Palette.grey : Palette.blue
        HStack(spacing: Size.progressGap) {
            ForEach(0..<10, id: \.self) { index in
                let part = min(1, max(0, fraction * 10 - Double(index)))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Palette.soft3)
                        Rectangle().fill(fill).frame(width: geometry.size.width * part)
                    }
                }
                .frame(width: Size.progressBlock, height: Size.progressBlock)
                .clipShape(block)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel("Voice model")
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// A field: a soft block with a writing line along its lower edge, 3 pt of
/// ink while you are in it.
struct FieldBlock<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let top = UnevenRoundedRectangle(
            topLeadingRadius: Bauspiel.Radius.block, bottomLeadingRadius: 0,
            bottomTrailingRadius: 0, topTrailingRadius: Bauspiel.Radius.block, style: .continuous
        )
        HStack(spacing: 8) { content }
            .typeset(Bauspiel.Typography.body)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Size.fieldPadding)
            .frame(minHeight: Size.control)
            .background(Palette.soft, in: top)
            .modifier(ContrastEdge(shape: top))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(focused ? Palette.ink : Palette.grey)
                    .frame(height: focused ? Bauspiel.Line.fieldFocus : Bauspiel.Line.field)
            }
            .animation(Motion.quick, value: focused)
    }
}

/// One soft tray of touching segments; the chosen one is a page block with a
/// 1 pt edge, and it slides. Never ink: ink is the one main action.
struct Switcher<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var label: String
    @Namespace private var chosen
    @Environment(\.colorSchemeContrast) private var contrast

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
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, Size.segmentPadding)
                        .frame(maxWidth: .infinity, minHeight: Size.segment)
                        .background {
                            if isChosen {
                                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                                    .fill(Palette.page)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                                            .strokeBorder(Palette.edge, lineWidth: Bauspiel.Line.segmentEdge)
                                    }
                                    .matchedGeometryEffect(id: "chosen", in: chosen)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(Size.trayInset)
        .background(Palette.soft, in: block)
        .modifier(ContrastEdge(shape: block))
        .animation(Motion.slide, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A take in a list: plain text at rest, the next soft step while pressed.
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Palette.soft2 : .clear, in: block)
            .contentShape(.rect)
            .modifier(FlatPress(pressed: configuration.isPressed))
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
