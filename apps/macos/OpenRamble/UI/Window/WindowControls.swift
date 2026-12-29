import SwiftUI

// One family. A pill is pressed. An underlined word is changed. A switch is on
// or off. A row goes somewhere. A text tab shows the same thing another way.

// MARK: - A pill is pressed

/// The buttons of the one window.
struct PillButtonStyle: ButtonStyle {
    enum Kind {
        /// The one thing this page is for.
        case ink
        case soft
        /// Stays unfilled until the pointer is on it.
        case quiet
    }

    var kind = Kind.soft
    var height = WindowSize.pill
    /// Holds a sign and no word, so it is round.
    var isRound = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, style: self)
    }

    private struct Pill: View {
        let configuration: Configuration
        let style: PillButtonStyle
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var still
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let isPressed = configuration.isPressed && isEnabled
            configuration.label
                .bauspiel(WindowType.button)
                .lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, style.isRound ? 0 : style.height > WindowSize.pill ? 24 : 16)
                .frame(minWidth: style.height)
                .frame(height: style.height)
                .fixedSize(horizontal: true, vertical: false)
                .background(fill(isPressed), in: .capsule)
                .overlay {
                    if contrast == .increased, style.kind != .ink, isEnabled {
                        Capsule().strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                    }
                }
                .modifier(FocusRing(shape: .capsule, isShown: isFocused))
                .offset(y: isPressed && !still ? Bauspiel.Motion.flatTravel : 0)
                .animation(isPressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isPressed)
                .animation(Bauspiel.Motion.quick, value: isHovered)
                .contentShape(.capsule)
                .onHover { isHovered = $0 }
        }

        private var ink: Color {
            guard isEnabled else { return Bauspiel.Palette.caption }
            if configuration.role == .destructive { return Bauspiel.Palette.danger }
            return style.kind == .ink ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink
        }

        private func fill(_ isPressed: Bool) -> Color {
            let isLit = isPressed || isHovered
            guard isEnabled else { return style.kind == .quiet ? .clear : Bauspiel.Palette.well }
            return switch style.kind {
            case .ink: isPressed ? Bauspiel.Palette.ink3 : isHovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink
            case .soft: isLit ? Bauspiel.Palette.wellHi : Bauspiel.Palette.well
            case .quiet: isLit ? Bauspiel.Palette.well : .clear
            }
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    /// `.pill`, `.pill(.ink)`, `.pill(.quiet, round: true)`.
    static var pill: PillButtonStyle { PillButtonStyle() }
    static func pill(
        _ kind: PillButtonStyle.Kind, height: CGFloat = WindowSize.pill, round: Bool = false
    ) -> PillButtonStyle {
        PillButtonStyle(kind: kind, height: height, isRound: round)
    }
}

/// The ring round whatever has the keyboard. One everywhere, in ink.
struct FocusRing<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .overlay {
                if isShown {
                    shape.inset(by: -Bauspiel.Line.focusGap - Bauspiel.Line.focusRing / 2)
                        .stroke(Bauspiel.Palette.ink, lineWidth: Bauspiel.Line.focusRing)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// What stands in an empty field, as pale as it is meant.
///
/// macOS 26 writes it nearly black in the light and nearly white in the dark, whatever colour
/// it was given, and it looks as if somebody had typed it. macOS 27 takes the colour. A text of
/// our own over the field would show through an accent that is only half typed.
struct PaleHint: ViewModifier {
    let isEmpty: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.opacity(Self.opacity(isEmpty: isEmpty, takesItsColour: Self.takesItsColour, contrast: contrast))
    }

    static func opacity(isEmpty: Bool, takesItsColour: Bool, contrast: ColorSchemeContrast) -> Double {
        isEmpty && !takesItsColour && contrast != .increased ? 0.78 : 1
    }

    private static let takesItsColour: Bool = {
        if #available(macOS 27.0, *) { return true }
        return false
    }()
}

/// The rest of what can be done here, behind three dots.
struct MoreMenu<Items: View>: View {
    var kind = PillButtonStyle.Kind.soft
    @ViewBuilder let items: () -> Items

    var body: some View {
        // An icon hides itself from a screen reader, and a menu whose whole
        // label is hidden goes with it.
        Menu(content: items) { ToolIcon(symbol: "ellipsis", size: 18).accessibilityHidden(false) }
            .menuStyle(.button)
            .buttonStyle(.pill(kind, round: true))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.tr("More"))
            .accessibilityLabel(L10n.tr("More"))
    }
}

// MARK: - An underlined word is changed

/// A word with a line under it: a click opens what it can be instead.
struct ChangeWord<Items: View>: View {
    let value: String
    /// What the word stands for, for a screen reader.
    let name: String
    var role = WindowType.textStrong
    @ViewBuilder let items: () -> Items
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Menu(content: items) {
            Text(value)
                .written(role)
                .underlined(role, isLit: isHovered || isFocused)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 6), isShown: isFocused))
        .onHover { isHovered = $0 }
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

/// The same word for one choice out of a few.
struct ChoiceWord<Option: Hashable>: View {
    let name: String
    let options: [Option]
    @Binding var choice: Option
    var role = WindowType.textStrong
    let title: (Option) -> String

    var body: some View {
        ChangeWord(value: title(choice), name: name, role: role) {
            Picker(name, selection: $choice) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

extension View {
    /// The line that says a word can be changed.
    func underlined(_ role: WindowType.Role, isLit: Bool) -> some View {
        let width: CGFloat = role.size > 20 ? 2 : 1.5
        return padding(.bottom, width)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isLit ? Bauspiel.Palette.ink : Bauspiel.Palette.edge)
                    .frame(height: width)
                    .animation(Bauspiel.Motion.quick, value: isLit)
            }
    }
}

// MARK: - A text tab shows the same thing another way

struct TextTabs<Option: Hashable>: View {
    /// What the tabs choose, for a screen reader.
    let name: String
    let options: [Option]
    let choice: Option
    var role = WindowType.text
    let title: (Option) -> String
    let choose: (Option) -> Void
    @Namespace private var line
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        FlowRow(spacing: role.size < 14 ? 18 : 22, lineSpacing: 4) {
            ForEach(options, id: \.self) { option in
                TextTab(title: title(option), role: role, isChosen: option == choice, line: line) {
                    withAnimation(still ? nil : Bauspiel.Motion.slide) { choose(option) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

private struct TextTab: View {
    let title: String
    let role: WindowType.Role
    let isChosen: Bool
    let line: Namespace.ID
    let act: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: act) {
            Text(title)
                .bauspiel(role, weight: .medium)
                .foregroundStyle(isChosen || isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.caption)
                .lineLimit(1)
                .fixedSize()
                .padding(.vertical, 6)
                .overlay(alignment: .bottom) {
                    if isChosen {
                        Rectangle().fill(Bauspiel.Palette.ink).frame(height: 2)
                            .matchedGeometryEffect(id: "line", in: line)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 4), isShown: isFocused))
        .onHover { isHovered = $0 }
        .animation(Bauspiel.Motion.quick, value: isHovered)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// One after another, and on to the next line when there is no more room.
/// A line is as tall as its tallest part, and the parts stand on one baseline.
/// A part without words has none: it stands in the middle of the words beside it.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    private struct Line {
        var parts: [(index: Int, x: CGFloat, size: CGSize, ascent: CGFloat?)] = []
        var width: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var height: CGFloat { ascent + descent }

        mutating func placeWhatHasNoWords() {
            let middle = (descent - ascent) / 2
            for index in parts.indices where parts[index].ascent == nil {
                let half = parts[index].size.height / 2
                parts[index].ascent = half - middle
                ascent = max(ascent, half - middle)
                descent = max(descent, half + middle)
            }
        }
    }

    private func lines(_ subviews: Subviews, in width: CGFloat) -> [Line] {
        var lines = [Line()]
        for (index, part) in subviews.enumerated() {
            var size = part.dimensions(in: .unspecified)
            if size.width > width { size = part.dimensions(in: ProposedViewSize(width: width, height: nil)) }
            let gap = lines[lines.count - 1].parts.isEmpty ? 0 : spacing
            if gap > 0 || !lines[lines.count - 1].parts.isEmpty, lines[lines.count - 1].width + gap + size.width > width + 0.5 {
                lines.append(Line())
            }
            var line = lines.removeLast()
            let x = line.parts.isEmpty ? 0 : line.width + spacing
            // Without words the baseline is the lower edge.
            let baseline = size[.firstTextBaseline]
            let hasWords = baseline < size.height - 0.5
            line.parts.append((index, x, CGSize(width: size.width, height: size.height), hasWords ? baseline : nil))
            line.width = x + size.width
            if hasWords {
                line.ascent = max(line.ascent, baseline)
                line.descent = max(line.descent, size.height - baseline)
            }
            lines.append(line)
        }
        for index in lines.indices { lines[index].placeWhatHasNoWords() }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, in: proposal.width ?? .infinity)
        return CGSize(
            width: lines.map(\.width).max() ?? 0,
            height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, in: bounds.width) {
            for part in line.parts {
                subviews[part.index].place(
                    at: CGPoint(x: bounds.minX + part.x, y: y + line.ascent - (part.ascent ?? 0)),
                    proposal: ProposedViewSize(width: part.size.width, height: part.size.height)
                )
            }
            y += line.height + lineSpacing
        }
    }
}

// MARK: - Rows and fields

/// One setting: its name, a hint under it where the name is not enough, and
/// what changes it. A hairline ends the row.
struct SettingRow<Control: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        RowLayout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).written(WindowType.text)
                if let hint { Text(hint).written(WindowType.small, Bauspiel.Palette.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) { control() }
        }
        .padding(.vertical, 8)
        .frame(minHeight: WindowSize.settingRow)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// A setting that is on or off.
struct SwitchRow: View {
    let title: String
    var hint: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, hint: hint) {
            Toggle(title, isOn: $isOn).toggleStyle(BlockSwitchStyle())
        }
        .accessibilityElement(children: .combine)
    }
}

struct Hairline: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// A field to write in: a well with room around the words.
struct WellField: View {
    /// What goes in it: shown while it is empty, and its name for a screen
    /// reader.
    let title: String
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(title).foregroundStyle(Bauspiel.Palette.caption))
            .textFieldStyle(.plain)
            .written(WindowType.text)
            .modifier(PaleHint(isEmpty: text.isEmpty))
            .focused($isFocused)
            .padding(.horizontal, 14)
            .frame(height: WindowSize.field)
            .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
            .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
            .accessibilityLabel(title)
    }
}

// MARK: - A page

/// A page that scrolls: its words under one another, no wider than can be read,
/// clear of the window's own buttons at the top and of the Record button at the
/// foot.
struct PageScroll<Content: View>: View {
    var width = WindowSize.page
    var spacing: CGFloat = 20
    @ViewBuilder let content: () -> Content
    @Environment(\.windowShape) private var shape

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing, content: content)
                .frame(maxWidth: width - shape.side * 2, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, shape.side)
                .padding(.top, shape.top)
                .padding(.bottom, 32 + shape.lift)
        }
        .scrollIndicators(.automatic)
    }
}

/// Words that scroll go away at an edge of the sheet without being cut. The
/// sheet is one colour, so this looks like a mask and costs nothing.
struct SheetFade: View {
    let edge: VerticalEdge
    var height: CGFloat = 28
    /// The share of it, from the edge, where nothing shows through.
    var closed: CGFloat = 0

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Bauspiel.Palette.sheet, location: closed),
                .init(color: Bauspiel.Palette.sheet.opacity(0), location: 1),
            ],
            startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A page with the voice at its foot. What is said scrolls above it.
struct PageWithFoot<Content: View, Foot: View>: View {
    let foot: CGFloat
    /// What stands in the foot is taller than it. The words then lie in front
    /// of it, so that their buttons keep the clicks.
    var reachesUp = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottom: () -> Foot

    var body: some View {
        VStack(spacing: 0) {
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .zIndex(reachesUp ? 1 : 0)
            bottom().frame(maxWidth: .infinity).frame(height: foot)
        }
    }
}

struct PageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .written(WindowType.title)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
