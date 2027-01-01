import SwiftUI

// One family. A pill is pressed. A word with two arrows, or with a line in a
// sentence, is changed. A switch is on or off. A row goes somewhere. A tab shows
// the same thing another way.

// MARK: - A pill is pressed

/// The buttons of the one window. On the page they float and are glass. Inside something that
/// floats, and in a row, they lie flat.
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
        @Environment(\.pillsLieFlat) private var liesFlat
        @Environment(\.isInSettingRow) private var isInRow
        @Environment(\.accessibilityReduceMotion) private var still
        @Environment(\.accessibilityReduceTransparency) private var isOpaque
        @Environment(\.colorSchemeContrast) private var contrast

        /// Glass answers the pointer and the press by itself.
        private var isGlass: Bool {
            isEnabled && !liesFlat && style.kind != .quiet && Floating.isGlass(isOpaque: isOpaque, contrast: contrast)
        }

        /// In a row it is as tall as the word of a menu, which can stand beside it.
        private var height: CGFloat { isInRow ? min(style.height, MenuWord.height) : style.height }

        var body: some View {
            let isPressed = configuration.isPressed && isEnabled
            configuration.label
                .bauspiel(WindowType.button)
                .lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, style.isRound ? 0 : style.height > WindowSize.pill ? 24 : 16)
                .frame(minWidth: height)
                .frame(height: height)
                .fixedSize(horizontal: true, vertical: false)
                .modifier(PillFace(
                    isGlass: isGlass, isLit: isPressed || isHovered,
                    tint: style.kind == .ink ? Bauspiel.Palette.ink : nil, fill: fill(isPressed)
                ))
                .overlay {
                    if contrast == .increased, style.kind != .ink, isEnabled {
                        Capsule(style: .circular).strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                    }
                }
                .modifier(FocusRing(shape: .capsule, isShown: isFocused))
                .offset(y: isPressed && !still && !isGlass ? Bauspiel.Motion.flatTravel : 0)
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

    private struct PillFace: ViewModifier {
        let isGlass: Bool
        let isLit: Bool
        let tint: Color?
        let fill: Color

        @ViewBuilder
        func body(content: Content) -> some View {
            if isGlass {
                content
                    .background(isLit && !Floating.answersPointer ? veil : .clear, in: .capsule)
                    .floats(tint: tint, answersPress: true)
            } else {
                content.background(fill, in: .capsule)
            }
        }

        private var veil: Color { tint == nil ? Bauspiel.Palette.well : Bauspiel.Palette.onInk.opacity(0.14) }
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

/// The edge of whatever has only a pale ground, for who asked for more contrast.
struct ContrastEdge<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if contrast == .increased {
                shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Light paper for a few words, for rows and for a field where the desk shines through the page,
/// which it still does a little here. It is no glass: these are words, and their buttons lie flat on
/// it. No pane lies on another one.
struct Pane: ViewModifier {
    var radius = WindowSize.paneRadius
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// Grey words on it keep 4.5:1 wherever they keep it on the page itself. In the light it takes
    /// more to stand out from the page over a dark desk, and in the dark the edge does that.
    private var paper: Double { scheme == .dark ? 0.6 : 0.8 }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(Bauspiel.Palette.raised.opacity(paper))
                    // Dark paper is no lighter than the page. Some light on it, and an edge as fine as
                    // that of glass, tell them apart.
                    .overlay { if scheme == .dark { shape.fill(Bauspiel.Palette.wellHi) } }
            }
            .overlay {
                if scheme == .dark || contrast == .increased {
                    shape.strokeBorder(
                        contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline,
                        lineWidth: Bauspiel.Line.contrastEdge
                    )
                    .allowsHitTesting(false)
                }
            }
            .environment(\.pillsLieFlat, true)
    }
}

/// What lies under a sentence that stands on the page by itself: a pane where the desk shines
/// through, and a grey on paper, on which light paper would not be seen.
struct NoteGround: ViewModifier {
    let isOnPaper: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOnPaper {
            let shape = RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
            content
                .background(Bauspiel.Palette.well, in: shape)
                .modifier(ContrastEdge(shape: shape))
        } else {
            content.modifier(Pane(radius: WindowSize.rowRadius))
        }
    }
}

/// What stands in an empty field, as pale as it is meant.
///
/// macOS 26 writes it nearly black in the light and nearly white in the dark, whatever colour
/// it was given, and it looks as if somebody had typed it. macOS 27 takes the colour. A text of
/// our own over the field would show through an accent that is only half typed.
struct PaleHint: ViewModifier {
    /// In the dark the pane under it turns lighter over a white desk, and `caption` falls to 4.2:1.
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Bauspiel.Palette.secondary : Bauspiel.Palette.caption
    }

    let isEmpty: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.opacity(Self.opacity(isEmpty: isEmpty, takesItsColour: Self.takesItsColour, contrast: contrast))
    }

    static func opacity(isEmpty: Bool, takesItsColour: Bool, contrast: ColorSchemeContrast) -> Double {
        isEmpty && !takesItsColour && contrast != .increased ? 0.78 : 1
    }

    static let takesItsColour: Bool = {
        if #available(macOS 27.0, *) { return true }
        if #available(macOS 26.0, *) { return false }
        return true
    }()
}

/// The rest of what can be done here, behind three dots.
struct MoreMenu<Items: View>: View {
    var kind = PillButtonStyle.Kind.soft
    /// What the rest belongs to, where a page has several of these.
    var name = L10n.tr("More")
    @ViewBuilder let items: () -> Items

    var body: some View {
        // An icon hides itself from a screen reader, and a menu whose whole
        // label is hidden goes with it.
        Menu(content: items) { ToolIcon(symbol: "ellipsis", size: 18).accessibilityHidden(false) }
            .menuStyle(.button)
            .buttonStyle(.pill(kind, round: true))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(name)
            .accessibilityLabel(name)
    }
}

// MARK: - A word is changed

/// A word that opens what it can be instead. In a sentence it has a line under it. Everywhere else
/// it stands in a block of its own with the Mac's own sign for a menu, so that nobody takes it for
/// a link, or for something that only is so.
struct ChangeWord<Items: View>: View {
    let value: String
    /// What the word stands for, for a screen reader.
    let name: String
    var role = WindowType.textStrong
    @ViewBuilder let items: () -> Items
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var isInSentence: Bool { role.size > 20 }

    var body: some View {
        Menu(content: items) {
            if isInSentence {
                Text(value)
                    .written(role)
                    .underlined(role, isLit: isHovered || isFocused)
                    .contentShape(.rect)
            } else {
                MenuWord(value: value, isLit: isHovered)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: isInSentence ? 6 : MenuWord.height / 2), isShown: isFocused))
        .onHover { isHovered = $0 }
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

/// What is chosen now, and the two arrows that say there is more to choose from.
struct MenuWord: View {
    static let height: CGFloat = 32

    let value: String
    let isLit: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(value).written(WindowType.button).lineLimit(1)
            ToolIcon(symbol: "chevron.up.chevron.down", size: 14).foregroundStyle(Bauspiel.Palette.secondary)
        }
        // Inside a menu's label even a hidden icon becomes a menu of its own.
        .accessibilityElement(children: .combine)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .background(isLit ? Bauspiel.Palette.wellHi : Bauspiel.Palette.well, in: .capsule)
        .modifier(ContrastEdge(shape: Capsule(style: .circular)))
        .animation(Bauspiel.Motion.quick, value: isLit)
        .contentShape(.capsule)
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

// MARK: - A tab shows the same thing another way

/// A few ways to look at one thing, in one piece of glass. The chosen one has a block that slides
/// to where it is pressed.
struct TextTabs<Option: Hashable>: View {
    /// What the tabs choose, for a screen reader.
    let name: String
    let options: [Option]
    let choice: Option
    var role = WindowType.button
    let title: (Option) -> String
    let choose: (Option) -> Void
    @FocusState private var focused: Option?
    @Namespace private var block
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        FlowRow(spacing: 0, lineSpacing: 0) {
            ForEach(options, id: \.self) { option in
                TextTab(
                    title: title(option), role: role, isChosen: option == choice,
                    block: block, isFocused: focused == option
                ) {
                    withAnimation(still ? nil : Bauspiel.Motion.slide) { choose(option) }
                }
                .focused($focused, equals: option)
            }
        }
        .padding(TextTab.inset)
        .modifier(TabsGround())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// On the page the tabs float. In a sheet, which floats already, they lie in it.
private struct TabsGround: ViewModifier {
    @Environment(\.pillsLieFlat) private var liesFlat

    @ViewBuilder
    func body(content: Content) -> some View {
        // As round as one line is high, also where a long language needs two.
        let outline = RoundedRectangle(cornerRadius: WindowSize.pill / 2, style: .circular)
        if liesFlat {
            content.background(Bauspiel.Palette.well, in: outline)
        } else {
            content.floats(in: outline)
        }
    }
}

struct TextTab: View {
    /// Between the block and the edge of the glass, so that both are round about one middle.
    static let inset: CGFloat = 4

    let title: String
    let role: WindowType.Role
    let isChosen: Bool
    let block: Namespace.ID
    let isFocused: Bool
    var side: CGFloat = 12
    let act: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: act) {
            Text(title)
                .bauspiel(role, weight: .medium)
                .foregroundStyle(isChosen || isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.ink3)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, side)
                .frame(height: WindowSize.pill - 2 * Self.inset)
                .background {
                    if isChosen {
                        Capsule(style: .circular).fill(Bauspiel.Palette.wellHi)
                            .modifier(ContrastEdge(shape: Capsule(style: .circular)))
                            .matchedGeometryEffect(id: "block", in: block)
                    } else if isHovered {
                        Capsule(style: .circular).fill(Bauspiel.Palette.well)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: .capsule, isShown: isFocused))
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

extension EnvironmentValues {
    /// Whether this stands at the end of a row, where every control is of one height.
    @Entry var isInSettingRow = false
}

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
            HStack(spacing: 12) { control() }
        }
        .environment(\.pillsLieFlat, true)
        .environment(\.isInSettingRow, true)
        // Two lines need more air round them than one. The first page of Settings still fits a
        // window 800 high.
        .padding(.vertical, hint == nil ? 8 : 10)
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
        // The row and its switch have the same name, which would be read twice.
        .accessibilityLabel([title, hint].compactMap(\.self).joined(separator: ", "))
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

/// A field to write in: light paper with room around the words.
struct WellField: View {
    /// What goes in it: shown while it is empty, and its name for a screen
    /// reader.
    let title: String
    @Binding var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TextField(title, text: $text, prompt: Text(title).foregroundStyle(PaleHint.ink(scheme)))
            .textFieldStyle(.plain)
            .written(WindowType.text)
            .modifier(PaleHint(isEmpty: text.isEmpty))
            .focused($isFocused)
            .padding(.horizontal, 14)
            .frame(height: WindowSize.field)
            .modifier(Pane(radius: WindowSize.rowRadius))
            .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
            .accessibilityLabel(title)
    }
}

// MARK: - A page

/// A page that scrolls: its words under one another, no wider than can be read,
/// clear of the window's own buttons at the top and of the Record button at the
/// foot. The head stands still over them, so that the way back is always there.
struct PageScroll<Head: View, Content: View>: View {
    var width = WindowSize.page
    var spacing: CGFloat = 20
    /// Then its words end where the page ends, and its buttons can be glass.
    var isOnPaper = false
    @ViewBuilder let head: () -> Head
    @ViewBuilder let content: () -> Content
    @Environment(\.windowShape) private var shape

    private var hasHead: Bool { Head.self != EmptyView.self }

    var body: some View {
        VStack(spacing: 0) {
            if hasHead {
                column(head())
                    .padding(.top, shape.top)
                    .padding(.bottom, spacing - DeskFade.over)
            }
            if isOnPaper { words } else { words.modifier(DeskFade(hasHead: hasHead)) }
        }
    }

    private var words: some View {
        ScrollView {
            column(VStack(alignment: .leading, spacing: spacing, content: content))
                .padding(.top, hasHead ? 0 : shape.top)
                .padding(.bottom, 8)
        }
        // Not a part of the page, so that a row that is scrolled to by a key or a screen reader
        // stops where nothing fades, and over Record and not behind it.
        .contentMargins(
            .vertical,
            EdgeInsets(top: hasHead ? DeskFade.over : 0, leading: 0, bottom: DeskFade.under + shape.lift, trailing: 0),
            for: .scrollContent
        )
        .scrollIndicators(.automatic)
    }

    /// One middle for every page, and for what floats over it.
    private func column(_ part: some View) -> some View {
        part
            .frame(maxWidth: width - shape.side * 2, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, shape.side)
    }
}

extension PageScroll where Head == EmptyView {
    init(
        width: CGFloat = WindowSize.page, spacing: CGFloat = 20, isOnPaper: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(width: width, spacing: spacing, isOnPaper: isOnPaper, head: { EmptyView() }, content: content)
    }
}

/// Where the desk shines through a page no paper can lie over words that scroll away. The whole
/// `ScrollView` is seen through a mask that stands still: at rest nothing stands where it fades, so it
/// need not know how far the page was scrolled. Glass sees nothing from inside a mask, so what
/// scrolls lies flat.
struct DeskFade: ViewModifier {
    static let over: CGFloat = 12, under: CGFloat = 24
    /// Wide enough for the Mac's own bar for scrolling, which does not fade. No words stand there.
    private static let bar: CGFloat = 16

    /// Something of the page stands still over the words.
    let hasHead: Bool
    @Environment(\.windowShape) private var shape

    func body(content: Content) -> some View {
        content
            .environment(\.pillsLieFlat, true)
            .mask {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if hasHead {
                            fade(.top, Self.over)
                        } else if !shape.isListBeside {
                            // There the window's own buttons lie on the page.
                            fade(.top, WindowSize.bar, closed: 0.6)
                        }
                        Color.black
                        if shape.lift > 0 {
                            // Record floats there, and behind it there are no words.
                            fade(.bottom, DockSize.room, closed: 1 - DockSize.fade / DockSize.room)
                        } else {
                            fade(.bottom, Self.under)
                        }
                    }
                    Color.black.frame(width: Self.bar)
                }
            }
    }

    /// `closed` is the share of it, from the edge, where nothing is seen.
    private func fade(_ edge: VerticalEdge, _ height: CGFloat, closed: CGFloat = 0) -> some View {
        LinearGradient(
            stops: [.init(color: .clear, location: closed), .init(color: .black, location: 1)],
            startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: height)
    }
}

/// Words that scroll go away at an edge of a page of paper without being cut. The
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

/// The title of a page that was opened from another one, and before it the way back to that, as the
/// Mac's own apps have it. Its name is said by the pointer and by a screen reader.
struct OpenedTitle: View {
    let title: String
    let from: String
    /// For a page that has no other view for its keys.
    let shortcut: KeyboardShortcut?
    let back: () -> Void

    init(_ title: String, from: String, shortcut: KeyboardShortcut? = nil, back: @escaping () -> Void) {
        self.title = title
        self.from = from
        self.shortcut = shortcut
        self.back = back
    }

    var body: some View {
        HStack(spacing: 14) {
            Button(action: back) { ToolIcon(symbol: "chevron.left", size: 18).accessibilityHidden(false) }
                .buttonStyle(.pill(.soft, round: true))
                .keyboardShortcut(shortcut)
                .help(from)
                .accessibilityLabel(from)
                .accessibilityHint(L10n.mac("Back"))
            PageTitle(title)
        }
        .frame(minHeight: WindowSize.pill)
    }
}
