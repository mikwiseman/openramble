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

    var body: some View {
        VStack(spacing: 0) {
            // The window's own three buttons and the one that hides the list.
            Color.clear.frame(height: WindowSize.bar)
            SearchWell(window: window, search: window.search, list: list, focus: $focus)
                .padding(.horizontal, 12)
            PlaceRows(window: window)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            TextTabs(
                name: L10n.tr("Show"),
                options: LibraryScope.allCases,
                choice: window.scope,
                role: WindowType.small,
                title: { $0.title },
                choose: { window.scope = $0 }
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 4)
            WindowList(state: state, window: window, player: player, list: list, focus: $focus)
        }
        .background(Bauspiel.Palette.ground)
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

    /// The last call that was answered. It outlives the list, which a narrow
    /// window builds anew each time.
    @MainActor private static var answered = 0

    func body(content: Content) -> some View {
        content
            .onAppear {
                let isAsked = window.searchCalls > Self.answered
                Self.answered = window.searchCalls
                // A field takes the caret only once it is in the window.
                Task { @MainActor in focus.wrappedValue = isAsked ? .search : .list }
            }
            .onChange(of: window.searchCalls) { _, calls in
                Self.answered = calls
                focus.wrappedValue = .search
            }
            // The field for a name is gone, and the arrows work on.
            .onChange(of: list.naming) { _, id in if id == nil { focus.wrappedValue = .list } }
    }
}

// MARK: - Search

private struct SearchWell: View {
    let window: WindowModel
    @Bindable var search: RecallSearch
    let list: ListModel
    let focus: FocusState<ListFocus?>.Binding

    var body: some View {
        let title = L10n.mac("Search")
        let shape = RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
        HStack(spacing: 12) {
            ToolIcon(symbol: "magnifyingglass", size: 18)
                .foregroundStyle(Bauspiel.Palette.secondary)
            TextField(
                title, text: $search.query,
                prompt: Text(title).foregroundStyle(Bauspiel.Palette.caption)
            )
            .textFieldStyle(.plain)
            .written(WindowType.row)
            .focused(focus, equals: .search)
            .onSubmit { openFirst() }
            .onKeyPress(.downArrow) {
                focus.wrappedValue = .list
                return .handled
            }
            .onExitCommand { leave() }
            .accessibilityLabel(title)
            if search.query.isEmpty {
                Text(verbatim: "⌘F")
                    .written(WindowType.tiny, Bauspiel.Palette.caption)
                    .accessibilityHidden(true)
            } else {
                ClearSearch {
                    search.query = ""
                    focus.wrappedValue = .search
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: WindowSize.row)
        .background(Bauspiel.Palette.well, in: shape)
        .modifier(FocusRing(shape: shape, isShown: focus.wrappedValue == .search))
        .contentShape(.rect)
        .onTapGesture { focus.wrappedValue = .search }
    }

    /// The first Escape empties the field, the second one leaves it.
    private func leave() {
        if search.query.isEmpty { focus.wrappedValue = .list } else { search.query = "" }
    }

    /// Return opens the first thing that was found.
    private func openFirst() {
        guard !search.isBlank else { return }
        if let find = list.finds.first {
            window.open(find)
        } else if let id = list.contents.parts.first?.items.first?.id {
            window.open(id)
            focus.wrappedValue = .list
        }
    }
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
                .frame(width: 24, height: 24)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .circle, isShown: isFocused))
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        // Its sign ends where the ⌘F did.
        .padding(.trailing, -4)
    }
}

// MARK: - Places

/// The three places that are always there.
private struct PlaceRows: View {
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    private enum Place: CaseIterable {
        case home, dictionary, settings
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Place.allCases, id: \.self) { place in
                PlaceRow(title: title(of: place), isChosen: window.page == page(of: place)) {
                    open(place)
                } icon: {
                    icon(of: place)
                }
            }
        }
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
        // Settings opens at its start. Clicked again, it stays where it is read.
        if place == .settings, window.page != .settings {
            window.openSettings(.dictation)
        } else {
            window.go(to: page(of: place))
        }
        if shape.isNarrow { window.isListHidden = nil }
    }
}

private struct PlaceRow<Icon: View>: View {
    let title: String
    let isChosen: Bool
    let act: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: act) {
            HStack(spacing: 12) {
                icon()
                Text(title).written(WindowType.button).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Bauspiel.Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: WindowSize.row)
            .background { RaisedGround(isChosen: isChosen, isHovered: isHovered) }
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
