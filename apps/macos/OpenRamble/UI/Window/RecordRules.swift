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
    /// Only beside a dock in the smallest window does the screen button give up its room.
    let hasScreenButton: Bool
    /// From the leading edge of the window, and from its lower one.
    let leading: CGFloat
    let foot: CGFloat
    /// What it takes from the dock of the page.
    let room: DockRoom

    /// The short pill holds the dot and the word. The screen button adds `screen` points.
    init(
        in width: CGFloat, shape: WindowShape, short: CGFloat, screen: CGFloat,
        hasDock: Bool, isRunning: Bool, isItsPage: Bool
    ) {
        let start = shape.isListBeside ? WindowShape.listWidth : 0
        let page = width - start
        let whole = CGSize(width: WindowSize.recordWidth, height: DockSize.height)
        /// As wide as the words of the page.
        let column = min(WindowSize.page, page) - shape.side * 2
        hasScreenButton = shape.showsList || !hasDock || column - DockSize.gap - short - screen >= DockSize.least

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
            size = CGSize(width: hasScreenButton ? short + screen : short, height: DockSize.height)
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

/// Right-click anywhere on Record, even when only the dot and the word fit.
enum RecordChoice: Hashable {
    case sound, withMacSound, screen, file

    static func menu(when phase: AppState.MeetingState, hasMacSound: Bool) -> [Self] {
        guard phase == .idle else { return [] }
        return hasMacSound ? [.sound, .withMacSound, .screen, .file] : [.sound, .screen, .file]
    }
}
