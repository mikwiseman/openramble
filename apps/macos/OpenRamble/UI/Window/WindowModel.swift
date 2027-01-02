import AppKit
import DictationCore
import Observation
import SwiftUI

/// Where the one window is, and what its parts tell each other. There is one
/// window and so one of these; what Ramble does and keeps is in `AppState`.
@MainActor
@Observable
final class WindowModel {
    private(set) var place = WindowPlace() {
        didSet {
            if place.page != oldValue.page {
                recordingTab = .said
                suspendedWelcome = nil
                if oldValue.page == .welcome {
                    welcomeStage = .setup
                    welcomeTrialText = ""
                    around = AroundWalk()
                }
            }
            if place.page != .recordScreen { visit = nil }
            if place.page != .home { asksAboutLips = false }
        }
    }
    /// Set while the window is here only to ask what to record from the screen.
    private(set) var visit: WindowVisit?
    /// How the open recording is read. Every page of one opens with its words.
    var recordingTab = RecordingTab.said
    /// Which beat of Welcome is active: the walk around Ramble, the list of
    /// what it needs, or the live Try-It.
    var welcomeStage = WelcomeStage.setup
    /// Where the person is on the walk around Ramble.
    var around = AroundWalk()
    /// First-run welcome progress preserved across closing the window mid-setup.
    @ObservationIgnored private var suspendedWelcome: (stage: WelcomeStage, around: AroundWalk)?
    /// Text accumulated inside the Welcome live Try-It scratchpad.
    var welcomeTrialText = ""
    /// Home says what "Read my lips" brings before it brings it.
    var asksAboutLips = false
    /// The question that the page of numbers answers.
    var numbersView = NumbersView.days
    /// The page of Settings that is open. `.dictation` is the first one.
    var settingsGroup = SettingsGroup.dictation
    /// A setting that a search or another page points at: it is scrolled to and
    /// lit for a moment. The page clears it.
    var pointedSetting: Setting?

    /// Which kind the list shows.
    var scope = LibraryScope.all
    /// While the person is still typing there is nothing to look for yet.
    let search = RecallSearch(pause: .milliseconds(120))
    /// The caret is in the search field over the list, the only one there is.
    var isTypingSidebarSearch = false
    var isTypingSearch: Bool {
        get { isTypingSidebarSearch }
        set { isTypingSidebarSearch = newValue }
    }
    /// Counts the times the sidebar search field was asked for: a new number
    /// puts the caret into it.
    private(set) var searchCalls = 0
    /// How many of them the sidebar search field has answered. It outlives the
    /// list, which a narrow window builds anew each time.
    @ObservationIgnored var answeredSearchCalls = 0
    /// What the person chose with the button at the top; the width decides
    /// until then.
    var isListHidden: Bool?
    /// What the width of the window says about the list, until somebody chose.
    var isNarrow = false
    var isChoosingFiles = false
    var isVoiceControlPresented = false
    var isWhatsNewPresented = false
    var pointedSituation: Situation?
    var chooseAfterGuide = false
    /// Follow-up route executed cleanly once `WhatsNewSheet` finishes dismissing.
    var pendingAfterWhatsNew: WindowRequest?
    /// What stands in the form of the dictionary. It waits here while another
    /// page is open.
    var dictionaryDraft = DictionaryDraft()

    func finishWhatsNewDismissal() {
        pointedSituation = nil
        if chooseAfterGuide {
            chooseAfterGuide = false
            isChoosingFiles = true
        }
        guard let next = pendingAfterWhatsNew else { return }
        pendingAfterWhatsNew = nil
        carryOut(next)
    }

    var page: WindowPage { place.page }

    func go(to page: WindowPage) { place.go(to: page) }

    func open(_ id: UUID) { place.go(to: .said([id])) }

    /// The first thing of that day in the list. What was deleted still counts,
    /// so a day can have words and nothing to open.
    func first(of day: Date, in state: AppState) -> UUID? {
        let said = state.history.map { HomeDay.Said(id: $0.id, date: $0.date) }
            + state.recordings.map { HomeDay.Said(id: $0.id, date: $0.startedAt) }
        return HomeDay.first(on: day, of: said)
    }

    func openNumbers(_ view: NumbersView) {
        numbersView = view
        place.go(to: .numbers)
    }

    /// Back to the first page of Settings.
    func leaveSettingsGroup() { settingsGroup = .dictation }

    func openSettings(_ group: SettingsGroup, at hit: ListFind.Hit) {
        switch hit {
        case let .row(setting): openSettings(group, at: setting)
        case let .situation(row):
            pointedSituation = row
            carryOut(.whatsNew)
        }
    }

    func openSettings(_ group: SettingsGroup, at setting: Setting? = nil) {
        // The page that has the row, wherever the asker thought it was.
        settingsGroup = setting?.group ?? group
        pointedSetting = setting
        place.go(to: .settings)
    }

    /// Escape: off a page that was only passed by, and from an opened page of Settings to its first.
    func leave() {
        if page == .settings { leaveSettingsGroup() } else { place.leave() }
    }

    /// The first run has a key of its own for the way out, and none where Escape takes back what is being said.
    func escape() { if page != .welcome { leave() } }

    func askForTheScreen(from visit: WindowVisit?) {
        go(to: .recordScreen)
        // Asked for twice, it still goes back to where it was at first.
        if self.visit == nil { self.visit = visit }
    }

    /// The button at the top, and its row in the View menu.
    func turnTheList() {
        if !page.isAlone { isListHidden = !(isListHidden ?? isNarrow) }
    }

    /// A list that lies over the page goes when a page was asked for. Beside
    /// it, it stays.
    func putListAway() { if isListHidden == false { isListHidden = nil } }

    /// The list covers the page in a narrow window.
    var isListOverThePage: Bool { !page.isAlone && isNarrow && isListHidden == false }

    /// The key of a button on the page. While somebody types a search, or the
    /// list covers the page in a narrow window, Return and Escape belong to the list.
    func key(_ shortcut: KeyboardShortcut) -> KeyboardShortcut? {
        isTypingSearch || isListOverThePage ? nil : shortcut
    }

    func forget(_ gone: Set<UUID>, next: UUID? = nil) { place.forget(gone, next: next) }

    func openSearch() {
        // The field is in the list, which a narrow window hides.
        isListHidden = false
        if page.isAlone { leave() }
        searchCalls += 1
    }

    func consumeSuspendedWelcome() -> (stage: WelcomeStage, around: AroundWalk)? {
        defer { suspendedWelcome = nil }
        return suspendedWelcome
    }

    /// The window was closed. It opens on Home, with nothing looked for.
    func close() {
        let resume: (stage: WelcomeStage, around: AroundWalk)? =
            (place.page == .welcome && !around.isTrial && (welcomeStage != .around || around.scene != .hello))
            ? (stage: welcomeStage, around: around)
            : nil
        place = WindowPlace()
        suspendedWelcome = resume
        search.query = ""
        isListHidden = nil
        pointedSetting = nil
    }
}

/// The window came forward out of another app to ask one thing. When that is
/// answered, everything stands as before.
struct WindowVisit: Equatable {
    /// It was closed, and closes again.
    let wasClosed: Bool
    /// The app that was in front.
    let from: NSRunningApplication?

    @MainActor
    func end(_ close: DismissWindowAction) {
        if wasClosed { close(id: RambleWindow.windowID) }
        guard let from, !from.isTerminated else { return }
        NSApp.yieldActivation(to: from)
        from.activate(from: .current, options: [])
    }
}

extension AppState {
    /// A value of the app as something a control can change.
    func binding<Value>(_ path: ReferenceWritableKeyPath<AppState, Value>) -> Binding<Value> {
        Binding(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
    }
}

private struct HomeFolderKey: EnvironmentKey {
    static let defaultValue = FileManager.default.homeDirectoryForCurrentUser
}

extension EnvironmentValues {
    /// Where the command line tool is linked and the AI apps keep their
    /// settings. A test puts a folder of its own here.
    var homeFolder: URL {
        get { self[HomeFolderKey.self] }
        set { self[HomeFolderKey.self] = newValue }
    }
}

private struct WindowShapeKey: EnvironmentKey {
    static let defaultValue = WindowShape(width: 1080, isListHidden: nil)
}

extension EnvironmentValues {
    /// How the window is laid out now.
    var windowShape: WindowShape {
        get { self[WindowShapeKey.self] }
        set { self[WindowShapeKey.self] = newValue }
    }
}
