import DictationCore
import SwiftUI

/// What has the keyboard at the left of the window.
enum ListFocus: Hashable {
    case search, list
    case kind(LibraryScope)
}

/// Everything that was said, with the search above it and the three places.
struct WindowSidebar: View {
    var state: AppState
    @Bindable var window: WindowModel
    let player: RecordingPlayer
    @State private var list = ListModel()
    @FocusState private var focus: ListFocus?
    @Environment(\.windowShape) private var shape
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let canChoose = LibraryScope.canChoose(state.history, state.recordings)
        VStack(spacing: 0) {
            // The window's own three buttons and the one that hides the list.
            Color.clear.frame(height: WindowSize.bar)
            SearchWell(
                text: Binding(get: { window.search.query }, set: { window.search.query = $0 }),
                focus: $focus,
                focusedValue: .search,
                onSubmit: { list.openFirst(state, window, player) { focus = .list } },
                onDownArrow: {
                    focus = .list
                    return .handled
                },
                onEscapeWhenEmpty: { focus = .list }
            )
            .padding(.horizontal, 12)
            PlaceRows(window: window)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            if canChoose {
                ListKinds(scope: $window.scope, focus: $focus)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
            }
            WindowList(state: state, window: window, player: player, list: list, focus: $focus)
        }
        .background { if shape.isListBeside { SidebarGround() } }
        .modifier(TakesTheKeyboard(window: window, list: list, focus: $focus))
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard canChoose, list.naming == nil,
                  press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty
            else { return .ignored }
            return move(right: press.key == .rightArrow)
        }
    }

    /// The list has the keyboard on opening. The first arrow can reach the
    /// switch from there, but a caret keeps its arrows.
    private func move(right: Bool) -> KeyPress.Result {
        let word: LibraryScope
        switch focus {
        case .kind(let kind): word = kind
        case .list: word = window.scope
        case .search, nil: return .ignored
        }
        let next = word.moved(right: right, rightToLeft: direction == .rightToLeft)
        window.scope = next
        focus = .kind(next)
        return .handled
    }
}

/// The list has the keyboard when the window opens, and the search field when
/// it was asked for. The list may have been hidden then: the call is answered
/// when it is there.
private struct TakesTheKeyboard: ViewModifier {
    let window: WindowModel
    let list: ListModel
    let focus: FocusState<ListFocus?>.Binding

    func body(content: Content) -> some View {
        content
            .onAppear {
                let answered = window.answeredSearchCalls
                // A field takes the caret only once it is in the window. By
                // then a window that was closed has also been told what it was
                // opened for.
                Task { @MainActor in
                    focus.wrappedValue = window.searchCalls > answered ? .search : .list
                    window.answeredSearchCalls = window.searchCalls
                }
            }
            .onChange(of: focus.wrappedValue) { _, now in window.isTypingSidebarSearch = now == .search }
            .onDisappear { window.isTypingSidebarSearch = false }
            .onChange(of: window.searchCalls) { _, calls in
                window.answeredSearchCalls = calls
                focus.wrappedValue = .search
            }
            // The field for a name is gone, and the arrows work on. Whoever went
            // from the name to the search keeps the caret there.
            .onChange(of: list.naming) { _, id in
                if id == nil, focus.wrappedValue != .search { focus.wrappedValue = .list }
            }
    }
}

// MARK: - Search

/// The search field over the list.
struct SearchWell<Focus: Hashable>: View {
    @Binding var text: String
    let focus: FocusState<Focus>.Binding
    let focusedValue: Focus
    /// Return.
    var onSubmit: (() -> Void)?
    /// Down arrow while the caret is in the field.
    var onDownArrow: (() -> KeyPress.Result)?
    /// Escape once the field is already empty.
    var onEscapeWhenEmpty: (() -> Void)?

    var body: some View {
        let title = L10n.mac("Search")
        let shape = Capsule(style: .circular)
        HStack(spacing: 12) {
            ToolIcon(symbol: "magnifyingglass", size: 18)
                .foregroundStyle(Bauspiel.Palette.secondary)
            TextField(
                title, text: $text,
                prompt: Text(title).foregroundStyle(Bauspiel.Palette.secondary)
            )
            .textFieldStyle(.plain)
            .written(WindowType.row)
            .modifier(PaleHint(isEmpty: text.isEmpty))
            .focused(focus, equals: focusedValue)
            .onSubmit { onSubmit?() }
            .onKeyPress(.downArrow) { onDownArrow?() ?? .ignored }
            .onExitCommand { leave() }
            .accessibilityLabel(title)
            if !text.isEmpty {
                ClearSearch {
                    text = ""
                    focus.wrappedValue = focusedValue
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 12 : (WindowSize.row - SearchSign.size) / 2)
        .frame(height: WindowSize.row)
        .background(Bauspiel.Palette.well, in: shape)
        // The grey of the field comes on top of a dark desk that shines through the list. With this
        // much more paper under it "Search" keeps 4.5:1 there, and on every other desk nobody sees it.
        .background(Bauspiel.Palette.ground.opacity(0.6), in: shape)
        .modifier(ContrastEdge(shape: shape))
        .modifier(FocusRing(shape: shape, isShown: focus.wrappedValue == focusedValue))
        .contentShape(.rect)
        .onTapGesture { focus.wrappedValue = focusedValue }
    }

    /// The first Escape empties the field, the second one leaves it.
    private func leave() {
        if text.isEmpty { onEscapeWhenEmpty?() } else { text = "" }
    }
}

/// What is pressed inside the field.
private enum SearchSign {
    static let size: CGFloat = 28
}

private struct ClearSearch: View {
    let act: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let label = L10n.mac("Clear search")
        Button(action: act) {
            ToolIcon(symbol: "xmark.circle.fill", size: 16)
                .foregroundStyle(isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                .frame(width: SearchSign.size, height: SearchSign.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .circle, isShown: isFocused))
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Above the scrolling rows, so the same three words stay in reach during a search.
private struct ListKinds: View {
    @Binding var scope: LibraryScope
    let focus: FocusState<ListFocus?>.Binding
    @Namespace private var block
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // A whole line at its natural width. Give up space before type size.
        ViewThatFits(in: .horizontal) {
            line(WindowType.button, side: 12)
            line(WindowType.button, side: 6)
            line(WindowType.smallStrong, side: 6)
            line(WindowType.tiny, side: 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("Show"))
        .accessibilityValue(scope.title)
        // A click while typing leaves the caret alone. Once the switch has
        // the keyboard, its ring follows a change made elsewhere too.
        .onChange(of: scope) { _, kind in
            if case let .kind(previous) = focus.wrappedValue, previous != kind {
                focus.wrappedValue = .kind(kind)
            }
        }
        .onKeyPress(.downArrow) {
            focus.wrappedValue = .list
            return .handled
        }
        .onKeyPress(.upArrow) {
            focus.wrappedValue = .search
            return .handled
        }
    }

    private func line(_ role: WindowType.Role, side: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(LibraryScope.allCases) { kind in
                // As wide as the field above it: its edges are the list's edges.
                if kind != LibraryScope.allCases.first { Spacer(minLength: 0) }
                TextTab(
                    title: kind.title, role: role, isChosen: kind == scope,
                    block: block, isFocused: focus.wrappedValue == .kind(kind), side: side
                ) { scope = kind }
                .focused(focus, equals: .kind(kind))
            }
        }
        .padding(TextTab.inset)
        .background(Bauspiel.Palette.well, in: .capsule)
        .animation(still ? nil : Bauspiel.Motion.slide, value: scope)
    }
}

extension EnvironmentValues {
    /// As in the Mac's own lists, the names in it step back while the window is not in front. Only the
    /// chosen one stays, since the block under it takes some of the light behind it already.
    var inkOfTheList: Color { controlActiveState == .inactive ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink }
}

// MARK: - Places

/// The three places that are always there.
private struct PlaceRows: View {
    let window: WindowModel

    private enum Place: CaseIterable {
        case home, dictionary, settings
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Place.allCases, id: \.self) { place in
                PlaceRow(title: title(of: place), isChosen: isOpen(place)) {
                    open(place)
                } icon: {
                    icon(of: place)
                }
            }
        }
    }

    /// While the list shows what a search found, no place is marked. The numbers belong to Home,
    /// where they are opened.
    private func isOpen(_ place: Place) -> Bool {
        guard window.search.isBlank else { return false }
        return window.page == page(of: place) || place == .home && window.page == .numbers
    }

    private func title(of place: Place) -> String {
        switch place {
        case .home: L10n.mac("Home")
        case .dictionary: L10n.tr("Dictionary")
        case .settings: L10n.tr("Settings")
        }
    }

    private func page(of place: Place) -> WindowPage {
        switch place {
        case .home: .home
        case .dictionary: .dictionary
        case .settings: .settings
        }
    }

    @ViewBuilder
    private func icon(of place: Place) -> some View {
        switch place {
        case .home: HomeSign()
        case .dictionary: ToolIcon(symbol: "character.book.closed", size: 18)
        case .settings: ToolIcon(symbol: "gearshape", size: 18)
        }
    }

    private func open(_ place: Place) {
        if place == .settings {
            window.openSettings(.dictation)
        } else {
            window.go(to: page(of: place))
        }
        window.putListAway()
    }
}

private struct PlaceRow<Icon: View>: View {
    let title: String
    let isChosen: Bool
    let act: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.inkOfTheList) private var inkOfTheList
    private var ink: Color { isChosen ? Bauspiel.Palette.ink : inkOfTheList }

    var body: some View {
        Button(action: act) {
            HStack(spacing: 12) {
                icon()
                Text(title).written(WindowType.button, ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background { RowBlock(isChosen: isChosen, isHovered: isHovered) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A house in the line of the other signs. The family has none.
private struct HomeSign: View {
    var body: some View {
        House()
            .stroke(style: StrokeStyle(lineWidth: 1.75 * 18 / 24, lineCap: .round, lineJoin: .round))
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }

    private struct House: Shape {
        func path(in rect: CGRect) -> Path {
            let unit = rect.width / 24
            var house = Path()
            house.move(to: CGPoint(x: 4, y: 10.5))
            house.addLine(to: CGPoint(x: 12, y: 3.5))
            house.addLine(to: CGPoint(x: 20, y: 10.5))
            house.addArc(tangent1End: CGPoint(x: 20, y: 20.5), tangent2End: CGPoint(x: 12, y: 20.5), radius: 1.5)
            house.addArc(tangent1End: CGPoint(x: 4, y: 20.5), tangent2End: CGPoint(x: 4, y: 10.5), radius: 1.5)
            house.closeSubpath()
            house.move(to: CGPoint(x: 10, y: 20.5))
            house.addLine(to: CGPoint(x: 10, y: 15))
            house.addLine(to: CGPoint(x: 14, y: 15))
            house.addLine(to: CGPoint(x: 14, y: 20.5))
            return house.applying(CGAffineTransform(scaleX: unit, y: unit)).offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }
}
