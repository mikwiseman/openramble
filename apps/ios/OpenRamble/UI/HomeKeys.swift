import Observation
import SwiftUI

/// What the keys of an attached keyboard ask of Home, as the menus of the Mac
/// ask its History. Home alone knows its pages, so it carries the asking out.
@MainActor
@Observable
final class HomeKeys {
    enum Request { case start, search }

    /// Home is there: not the first run, and not without the speech model.
    var isHome = false
    /// Home takes it up at once.
    var request: Request?

    enum Record { case start, stop }

    /// What a key for the recording does now, if anything.
    func record(in phase: Dictation.Phase) -> Record? {
        switch phase {
        case .idle: return isHome ? Record.start : nil
        // The microphone is still opening: pressed again, it is the same press.
        case .starting: return nil
        case .recording, .paused: return .stop
        }
    }

    /// Covered text is not found either.
    func searches(in phase: Dictation.Phase, covered: Bool) -> Bool {
        isHome && phase == .idle && !covered
    }
}

/// Which keys the page of a dictation answers to.
struct TakeKeys: Equatable {
    /// Its words are there to be read, and nothing lies over them.
    var isRead: Bool
    /// Something is typed in the search beside it.
    var isSearching: Bool

    var copies: Bool { isRead }
    /// Space is a letter while something is typed.
    var plays: Bool { isRead && !isSearching }
}

/// The keys that work on every page. Their titles are what the iPad lists
/// while Command is held down, and what stands in its menu bar.
struct KeyCommands: Commands {
    let keys: HomeKeys
    let dictation: Dictation

    var body: some Commands {
        CommandGroup(replacing: .newItem) { RecordItems(keys: keys, dictation: dictation) }
        // In place of the system's Find, which has the same key.
        CommandGroup(replacing: .textEditing) { SearchItem(keys: keys, dictation: dictation) }
    }
}

/// Views of their own, so that they follow the recording.
private struct RecordItems: View {
    let keys: HomeKeys
    let dictation: Dictation

    var body: some View {
        let record = keys.record(in: dictation.phase)
        Button("Dictate") { keys.request = .start }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(record != .start)
        Button(record == .stop ? "Stop recording" : "Dictate") {
            switch keys.record(in: dictation.phase) {
            case .start: keys.request = .start
            case .stop: Task { await dictation.finish() }
            case nil: break
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(record == nil)
    }
}

private struct SearchItem: View {
    let keys: HomeKeys
    let dictation: Dictation

    var body: some View {
        Button("Search dictations") { keys.request = .search }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(!keys.searches(in: dictation.phase, covered: dictation.coverHistoryText))
    }
}
