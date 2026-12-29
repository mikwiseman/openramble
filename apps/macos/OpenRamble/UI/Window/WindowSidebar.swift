import DictationCore
import SwiftUI

/// What has the keyboard at the left of the window.
enum ListFocus: Hashable {
    case search, list
}

/// Everything that was said, with the search above it and the three places.
struct WindowSidebar: View {
    var state: AppState
    @Bindable var window: WindowModel
    let player: RecordingPlayer
    @State private var list = ListModel()
    @FocusState private var focus: ListFocus?
    @Environment(\.windowShape) private var shape

    var body: some View {
        VStack(spacing: 0) {
            // The window's own three buttons and the one that hides the list.
            Color.clear.frame(height: WindowSize.bar)
            SearchWell(
                text: Binding(get: { window.search.query }, set: { window.search.query = $0 }),
                focus: $focus,
                focusedValue: .search,
                filter: Binding(get: { window.scope }, set: { window.scope = $0 }),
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
            if window.scope != .all {
                FilterPill(title: window.scope.title) { window.scope = .all }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
            }
            WindowList(state: state, window: window, player: player, list: list, focus: $focus)
        }
        .background { if shape.isListBeside { SidebarGround() } }
        .modifier(TakesTheKeyboard(window: window, list: list, focus: $focus))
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
    /// Which half of the list is shown.
    let filter: Binding<LibraryScope>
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
            HStack(spacing: 0) {
                if !text.isEmpty {
                    ClearSearch {
                        text = ""
                        focus.wrappedValue = focusedValue
                    }
                }
                FilterMenu(scope: filter)
            }
        }
        .padding(.leading, 12)
        // The signs at the end stand in rounds of their own, as far from the end as from the edge.
        .padding(.trailing, (WindowSize.row - SearchSign.size) / 2)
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

/// Everything, or only the dictations or the recordings.
private struct FilterMenu: View {
    @Binding var scope: LibraryScope
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let name = L10n.tr("Show")
        Menu {
            Picker(name, selection: $scope) {
                ForEach(LibraryScope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            // An icon hides itself from a screen reader, and a menu whose whole
            // label is hidden goes with it.
            ToolIcon(symbol: "line.3.horizontal.decrease", size: 16)
                .accessibilityHidden(false)
                .foregroundStyle(isHovered || scope != .all ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                .frame(width: SearchSign.size, height: SearchSign.size)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isFocused)
        .modifier(FocusRing(shape: .circle, isShown: isFocused))
        .onHover { isHovered = $0 }
        .help("\(name): \(scope.title)")
        .accessibilityLabel(name)
        .accessibilityValue(scope.title)
    }
}

/// Only a part of the list is shown, and a press shows the rest again.
private struct FilterPill: View {
    let title: String
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            HStack(spacing: 6) {
                Text(title)
                ToolIcon(symbol: "xmark", size: 12).foregroundStyle(Bauspiel.Palette.secondary)
            }
        }
        .buttonStyle(.pill(.soft, height: 28))
        // It stands in the list, which is glass itself.
        .environment(\.pillsLieFlat, true)
        .help(L10n.tr("Show all"))
        .accessibilityHint(L10n.tr("Show all"))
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
