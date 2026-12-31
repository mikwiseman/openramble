import AppKit
import DictationCore
import Foundation

/// What a command asks of the window, which may still be closed.
enum HistoryRequest: Equatable {
    /// The recording that runs now.
    case showLiveRecording
    /// The search field, ready to type in.
    case search
    /// The panel that picks audio and video files.
    case chooseFiles
    /// A mark on the moment that plays now.
    case flagPlayback
}

/// The commands of the menu bar and the keys printed beside them.
extension AppState {
    /// ⌘N: a new recording. While one runs already it is shown instead: "new"
    /// must not end anything.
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
    /// for the recording that is open in the window.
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
        notify(DictationNotice(kind: .info, topic: .bookmarked, message: reason))
    }

    /// ⌘C in the list: the chosen items as text, the oldest first, in the
    /// version that is read.
    func copyItems(_ ids: Set<UUID>, recordingTab: RecordingTab = .said) -> Bool {
        if recordingTab != .said, ids.count == 1, let id = ids.first,
           let recording = recordings.first(where: { $0.id == id }) {
            return copyRecording(recording, tab: recordingTab)
        }
        var texts = history.filter { ids.contains($0.id) }.map { ($0.date, shownText(for: $0)) }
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

    /// The page and ⌘C share the same versions. When a tab disappears the page shows the transcript.
    func copyRecording(_ recording: MeetingRecordingMetadata, tab: RecordingTab, talk: Talk? = nil) -> Bool {
        let id = recording.id
        switch tab {
        case .summary where recording.summary != nil: return copySummary(id)
        case .moments:
            let flags = momentFlags(for: id)
            guard !flags.isEmpty else { return copyTranscript(id) }
            let words = talk ?? Talk(transcript(for: id), speakerNames: recording.speakerNames, isImported: recording.isImported)
            let moments = SaidMoment.all(flags, in: words, speakerNames: recording.speakerNames)
            return copyWords(moments.map(\.line).joined(separator: "\n"))
        case .notes:
            let notes = meetingNotes(for: id)
            guard !notes.isEmpty else { return copyTranscript(id) }
            return copyWords(notes.map(\.text).joined(separator: "\n"))
        case .said, .summary: return copyTranscript(id)
        }
    }
}
