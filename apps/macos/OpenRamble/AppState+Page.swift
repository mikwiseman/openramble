import DictationCore
import Foundation

/// How far the page of a recording is.
enum RecordingPageStep: Equatable {
    case making
    case made(URL)
    case failed(String)
}

/// A recording leaves the Mac as one page, when the person makes it one.
extension AppState {
    /// Where the page of this recording is, or `nil` when none was asked for.
    func pageStep(for id: UUID) -> RecordingPageStep? {
        recordingPage?.id == id ? recordingPage?.step : nil
    }

    /// Only a recording whose words are all there: a page of half a recording
    /// would look like the whole of it.
    func canMakePage(of id: UUID) -> Bool {
        id != transcribingRecordingID && id != importActivity.transcribing && !transcript(for: id).isEmpty
    }

    func makePage(of id: UUID) {
        guard recordingPage?.step != .making, canMakePage(of: id),
              let store = meetingStore, let recording = recordings.first(where: { $0.id == id }) else { return }
        recordingPage = (id, .making)
        let folder = pagesFolder
        Task { [weak self] in
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try RecordingPage.make(recording, from: store, at: .folder(folder))
                }.value
                self?.recordingPage = (id, .made(url))
                self?.openPage(url)
            } catch {
                self?.recordingPage = (id, .failed(error.localizedDescription))
            }
        }
    }

    /// The next look at a recording starts with the button again.
    func forgetPage(of id: UUID) {
        guard recordingPage?.id == id, recordingPage?.step != .making else { return }
        recordingPage = nil
    }
}
