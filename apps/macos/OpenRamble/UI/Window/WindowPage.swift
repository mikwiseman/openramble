import Foundation

/// What the one window shows on its sheet.
enum WindowPage: Hashable {
    case home
    case dictionary
    case settings
    /// Things that were said, or the recording that runs now: one opens, more
    /// are a choice to copy or delete.
    case said(Set<UUID>)
    /// What to record from the screen, before it starts.
    case recordScreen
    case teachVoice
    /// Reading aloud against noise.
    case game
    /// The numbers about how somebody speaks.
    case numbers
    /// The first run.
    case welcome
}

/// The five parts of Settings, in the order of the page.
enum SettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case dictation, recordings, shortcuts, privacy, ramble

    var id: Self { self }

    var title: String {
        switch self {
        case .dictation: L10n.tr("Dictation")
        case .recordings: L10n.tr("Recordings")
        case .shortcuts: L10n.tr("Shortcuts")
        case .privacy: L10n.tr("Privacy")
        case .ramble: L10n.mac("Advanced")
        }
    }
}

/// Where the window is and where it came from.
struct WindowPlace: Equatable {
    private(set) var page = WindowPage.home
    /// Where Escape and Cancel lead from a page that was opened to do one
    /// thing.
    private(set) var before = WindowPage.home

    mutating func go(to next: WindowPage) {
        guard next != page else { return }
        if !page.isPassing { before = page }
        page = next
    }

    /// Back from a page that is there to do one thing. The others stay.
    mutating func leave() {
        if page.isPassing { page = before }
    }

    /// Things that are gone from the library are gone from the sheet. `next` is
    /// what takes the place of the last of them.
    mutating func forget(_ gone: Set<UUID>, next: UUID? = nil) {
        func left(_ page: WindowPage) -> WindowPage {
            guard case let .said(ids) = page, !ids.isDisjoint(with: gone) else { return page }
            let stay = ids.subtracting(gone)
            return stay.isEmpty ? .home : .said(stay)
        }
        let isEmptied = if case let .said(ids) = page { !ids.isEmpty && ids.isSubset(of: gone) } else { false }
        page = isEmptied ? next.map { .said([$0]) } ?? .home : left(page)
        before = left(before)
    }
}

extension WindowPage {
    /// A page that is opened to do one thing and then left.
    var isPassing: Bool {
        switch self {
        case .recordScreen, .teachVoice, .game, .numbers, .welcome: true
        case .home, .dictionary, .settings, .said: false
        }
    }

    /// What is chosen in the list.
    var chosen: Set<UUID> {
        if case let .said(ids) = self { ids } else { [] }
    }

    /// The one thing that is open.
    var open: UUID? { chosen.count == 1 ? chosen.first : nil }

    /// It stands on `StageGround`, through which the desk shines, and its groups lie on that as panes
    /// of light paper (`Pane`). Paper from edge to edge is only where long text is read: what was
    /// said, words as they are said, and the game.
    var showsTheDesk: Bool {
        switch self {
        case .home, .dictionary, .settings, .recordScreen, .teachVoice, .numbers, .welcome: true
        case .said, .game: false
        }
    }

    /// The page asks for all of the window: no list and no Record button.
    var isAlone: Bool { self == .welcome }

    /// A recording that starts is shown at once, except over a page that has
    /// the microphone or sets Ramble up.
    var yieldsToAStart: Bool { self != .teachVoice && self != .game && self != .welcome }

    /// One that ends, or a file that was brought in, opens by itself only where
    /// what was said is looked at. Whoever went on to Settings stays there.
    var yieldsToAnEnd: Bool {
        switch self {
        case .home, .said, .numbers: true
        case .dictionary, .settings, .recordScreen, .teachVoice, .game, .welcome: false
        }
    }

    /// The Record button is there, except where the microphone has another job,
    /// and where a page has a button of its own that starts a recording.
    var hasRecordButton: Bool {
        switch self {
        case .recordScreen, .teachVoice, .game, .welcome: false
        case .home, .dictionary, .settings, .said, .numbers: true
        }
    }

    /// Whether the first-time system-audio question can appear over this page
    /// without leaving it first.
    var showsRecordQuestion: Bool { hasRecordButton || self == .game }
}

/// How the window is laid out at a width.
struct WindowShape: Equatable {
    /// Under this width the list lies over the page instead of beside it.
    static let narrow: CGFloat = 860
    static let listWidth: CGFloat = 288

    let isNarrow: Bool
    /// The list is beside the page or over it.
    let showsList: Bool

    /// `isListHidden` is what the person chose with the button at the top, and
    /// `nil` until they do: then the width decides.
    init(width: CGFloat, isListHidden: Bool?, page: WindowPage = .home) {
        isNarrow = width < Self.narrow
        showsList = !page.isAlone && !(isListHidden ?? isNarrow)
    }

    /// The list has a place of its own.
    var isListBeside: Bool { showsList && !isNarrow }
    /// Without the list the Record button lies on the page, and what stands at
    /// the foot of a page makes room for it. Every page keeps at least 24 points
    /// more under its last line, which then ends where the words begin to go away.
    var lift: CGFloat { showsList ? 0 : DockSize.room - 24 }
    /// From the edge of the page to its words.
    var side: CGFloat { isNarrow ? 28 : 56 }
    /// From the top of the window to the first line of the page.
    var top: CGFloat { showsList ? 64 : 80 }
}
