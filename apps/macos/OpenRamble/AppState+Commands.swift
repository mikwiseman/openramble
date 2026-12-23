import AppKit
import DictationCore
import Foundation

/// What a command asks of the History window, which may still be closed.
enum HistoryRequest: Equatable {
    /// The recording that runs now.
    case showLiveRecording
    /// The search field, ready to type in.
    case search
    /// The panel that picks audio and video files.
    case chooseFiles
    /// A flag on the moment that plays now.
    case flagPlayback
}

/// The commands of the menu bar and the keys printed beside them.
extension AppState {
    /// ⌘N: a new recording, the one the round button in History starts. While
    /// one runs already it is shown instead. "New" must not end anything.
    func startNewRecording() {
        guard meetingState == .idle else {
            historyRequest = .showLiveRecording
            return
        }
        startRecording(includingSystemAudio: false, solo: true)
    }

    /// The window carries out a request once.
    func takeHistoryRequest() -> HistoryRequest? {
        defer { if historyRequest != nil { historyRequest = nil } }
        return historyRequest
    }

    /// The flag chord works from any app, so the system takes it before a
    /// window can see it. A running recording gets the flag. With none, it is
    /// for the recording that is open in History.
    func flagFromShortcut() {
        guard dropMomentFlag() == nil else { return }
        guard isHistoryInFront() else { return sayNothingToFlag() }
        historyRequest = .flagPlayback
    }

    func sayNothingToFlag() {
        let reason = switch meetingState {
        case .starting: L10n.tr("Starting recording")
        case .stopping: L10n.tr("Saving recording")
        case .idle, .recording, .paused: L10n.tr("No recording is running")
        }
        notify(DictationNotice(kind: .info, message: reason))
    }

    /// ⌘C in History: the chosen items as text, the oldest first, as they were
    /// said.
    func copyItems(_ ids: Set<UUID>) -> Bool {
        var texts = history.filter { ids.contains($0.id) }.map { ($0.date, activeText(for: $0)) }
        for recording in recordings where ids.contains(recording.id) {
            texts.append((recording.startedAt, plainTranscript(recording.id)))
        }
        if let live = liveRecording, ids.contains(live.id) {
            texts.append((live.startedAt, plainTranscript(live.id)))
        }
        let words = texts.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.isEmpty }
        guard !words.isEmpty else { return false }
        return copyWords(words.joined(separator: "\n\n"))
    }
}
