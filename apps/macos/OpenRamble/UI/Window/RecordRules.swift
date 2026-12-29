import CoreGraphics

/// Where Record stands and how large it is. There is one of it, and it glides: somebody may hold
/// it down while the page under it changes.
struct RecordPlace: Equatable {
    enum Spot: Equatable {
        /// At the foot of the list.
        case list
        /// The list is away and the page has nothing at its foot.
        case page
        /// The list is away and the page has a dock: the dot and the word, at the dock's end.
        case besideDock
        /// The same while it records. Its time and its buttons don't fit beside the dock.
        case overDock
        /// On the page of the recording that runs it is the dock.
        case dock
    }

    let spot: Spot
    let size: CGSize
    /// From the leading edge of the window, and from its lower one.
    let leading: CGFloat
    let foot: CGFloat
    /// What it takes from the dock of the page.
    let room: DockRoom

    /// `width` is the window's, and `short` how wide the dot and the word are.
    init(in width: CGFloat, shape: WindowShape, short: CGFloat, hasDock: Bool, isRunning: Bool, isItsPage: Bool) {
        let start = shape.isListBeside ? WindowShape.listWidth : 0
        let page = width - start
        let whole = CGSize(width: WindowSize.recordWidth, height: DockSize.height)
        /// The dock of the page, where something as wide as this lies at its end.
        func dock(with end: CGFloat) -> CGFloat { min(DockSize.width, page - shape.side * 2 - end) }

        if isItsPage, shape.isListBeside || !shape.showsList {
            spot = .dock
            size = CGSize(width: dock(with: 0), height: DockSize.height)
            leading = start + (page - size.width) / 2
            foot = DockSize.foot
        } else if shape.showsList {
            // A list that lies over the page is a pane with an edge of its own.
            let inset = shape.isListBeside ? 0 : WindowSize.paneInset
            spot = .list
            size = whole
            leading = inset + (WindowShape.listWidth - whole.width) / 2
            foot = inset + DockSize.foot
        } else if hasDock, !isRunning {
            spot = .besideDock
            size = CGSize(width: short, height: DockSize.height)
            // Both together stand in the middle of the page.
            let end = DockSize.gap + short
            leading = start + (page + dock(with: end) + end) / 2 - short
            foot = DockSize.foot
        } else {
            spot = hasDock ? .overDock : .page
            size = whole
            leading = (width - whole.width) / 2
            foot = hasDock ? DockSize.foot + DockSize.height + DockSize.gap : DockSize.foot
        }

        room = switch spot {
        case .besideDock: DockRoom(end: short + DockSize.gap)
        case .overDock: DockRoom(over: whole.height + DockSize.gap)
        case .list, .page, .dock: DockRoom()
        }
    }
}
