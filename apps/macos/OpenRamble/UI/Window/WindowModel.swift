import DictationCore
import Observation
import SwiftUI

/// Where the one window is, and what its parts tell each other. There is one
/// window and so one of these; what Ramble does and keeps is in `AppState`.
@MainActor
@Observable
final class WindowModel {
    private(set) var place = WindowPlace() {
        didSet { if place.page != oldValue.page { recordingTab = .said } }
    }
    /// How the open recording is read. Every page of one opens with its words.
    var recordingTab = RecordingTab.said
    /// The setting to show when Settings opens, and the one it reads now.
    var settingsGroup = SettingsGroup.dictation
    /// A setting that a search or another page points at: it is scrolled to and
    /// lit for a moment. The page clears it.
    var pointedSetting: Setting?

    /// Which kind the list shows.
    var scope = LibraryScope.all
    /// While the person is still typing there is nothing to look for yet.
    let search = RecallSearch(pause: .milliseconds(120))
    /// Counts the times the search field was asked for: a new number puts the
    /// caret into it.
    private(set) var searchCalls = 0
    /// What the person chose with the button at the top; the width decides
    /// until then.
    var isListHidden: Bool?
    var isChoosingFiles = false

    var page: WindowPage { place.page }

    func go(to page: WindowPage) { place.go(to: page) }

    func open(_ id: UUID) { place.go(to: .said([id])) }

    func openSettings(_ group: SettingsGroup, at setting: Setting? = nil) {
        settingsGroup = group
        pointedSetting = setting
        place.go(to: .settings)
    }

    func leave() { place.leave() }

    func forget(_ gone: Set<UUID>, next: UUID? = nil) { place.forget(gone, next: next) }

    func openSearch() {
        // The field is in the list, which a narrow window hides.
        isListHidden = false
        if page.isAlone { leave() }
        searchCalls += 1
    }

    /// The window was closed. It opens on Home, with nothing looked for.
    func close() {
        place = WindowPlace()
        search.query = ""
        isListHidden = nil
        pointedSetting = nil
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
