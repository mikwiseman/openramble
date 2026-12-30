import CoreGraphics

/// Where Record stands and how large it is. There is one of it, and it glides: somebody may hold
/// it down while the page under it changes.
struct RecordPlace: Equatable {
    enum Spot: Equatable {
        /// At the foot of the list.
        case list
        /// The list is away and the page has nothing at its foot.
        case page
        /// The list is away and the page has a dock: at the dock's end, no wider than it needs.
        case besideDock
        /// The same while it records. Its time and its buttons don't fit beside the dock.
        case overDock
        /// On the page of the recording that runs it is the dock.
        case dock
    }

    let spot: Spot
    let size: CGSize
    /// The arrow for what else can be recorded. Only in the smallest window the dock needs its room.
    let hasArrow: Bool
    /// From the leading edge of the window, and from its lower one.
    let leading: CGFloat
    let foot: CGFloat
    /// What it takes from the dock of the page.
    let room: DockRoom

    /// `width` is the window's, `short` how wide the dot and the word are, and `arrow` how much more it
    /// is with the arrow.
    init(
        in width: CGFloat, shape: WindowShape, short: CGFloat, arrow: CGFloat,
        hasDock: Bool, isRunning: Bool, isItsPage: Bool
    ) {
        let start = shape.isListBeside ? WindowShape.listWidth : 0
        let page = width - start
        let whole = CGSize(width: WindowSize.recordWidth, height: DockSize.height)
        /// As wide as the words of the page.
        let column = min(WindowSize.page, page) - shape.side * 2
        hasArrow = shape.showsList || !hasDock || column - DockSize.gap - short - arrow >= DockSize.least

        if isItsPage, shape.isListBeside || !shape.showsList {
            spot = .dock
            size = CGSize(width: min(DockSize.width, column), height: DockSize.height)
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
            size = CGSize(width: hasArrow ? short + arrow : short, height: DockSize.height)
            // It ends where the words end, and the dock begins where they begin.
            leading = (width + column) / 2 - size.width
            foot = DockSize.foot
        } else {
            spot = hasDock ? .overDock : .page
            size = whole
            leading = (width - whole.width) / 2
            foot = hasDock ? DockSize.foot + DockSize.height + DockSize.gap : DockSize.foot
        }

        room = switch spot {
        case .besideDock: DockRoom(end: size.width + DockSize.gap)
        case .overDock: DockRoom(over: whole.height + DockSize.gap)
        case .list, .page, .dock: DockRoom()
        }
    }
}
