import AppIntents
import Foundation
import OpenRambleKit
import UniformTypeIdentifiers

/// What the shared intents do inside the app.
@MainActor
enum IntentBridge {
    /// Hands OpenRambleKit's intents their actions; called at launch.
    static func install() {
        // The app is looked up when an intent runs: this is called while it is
        // still being made.
        IntentActions.dictate = {
            let app = AppModel.shared
            try await press(app.dictation, ready: app.waitUntilReady) { await app.dictation.start() }
        }
        IntentActions.stop = { await stop(AppModel.shared.dictation) }
        IntentActions.appendToLastTake = {
            let app = AppModel.shared
            try await press(app.dictation, ready: app.waitUntilReady) { await app.dictation.continueLastTake() }
        }
        IntentActions.startInFront = {
            // Without a model the page in front already offers it.
            if await AppModel.shared.waitUntilReady() { await AppModel.shared.dictation.start() }
        }
        IntentActions.continueInFront = {
            if await AppModel.shared.waitUntilReady() { await AppModel.shared.dictation.continueLastTake() }
        }
    }

    /// The recording a press last began, and when.
    private static var began: (take: Take.ID, at: ContinuousClock.Instant)?
    /// A tile and a button show nothing until the microphone is open, so an
    /// impatient finger presses again. That is the same press, not a stop.
    static let onePress: Duration = .milliseconds(1500)

    /// Whether the recording that goes on was begun by a press just now.
    private static func isSamePress(_ dictation: Dictation, at now: ContinuousClock.Instant) -> Bool {
        guard let began, began.take == dictation.recordingID else { return false }
        return began.at.duration(to: now) < onePress
    }

    /// Ends the recording, for "off" and for Stop. The control turns to "on" by
    /// itself when it is pressed, and the tile to Stop when the microphone is
    /// open, so the second press of an impatient finger arrives here. It would
    /// throw away what the first one began: the recording goes on.
    static func stop(_ dictation: Dictation, at now: ContinuousClock.Instant? = nil) async {
        if dictation.phase == .starting || isSamePress(dictation, at: now ?? .now) { return }
        await dictation.finish()
    }

    /// Begins with `begin`, or ends the recording that goes on.
    static func press(
        _ dictation: Dictation, at now: ContinuousClock.Instant? = nil,
        ready: () async -> Bool, begin: () async -> Void
    ) async throws {
        if dictation.isRecording || dictation.isPaused {
            if isSamePress(dictation, at: now ?? .now) { return }
            await dictation.finish()
            return
        }
        guard dictation.phase == .idle else { return }
        guard await ready() else { throw IntentFailure.modelMissing }
        guard dictation.canRecordUnasked else { throw IntentFailure.microphone }
        // Another press got there first, while the model was opening.
        guard dictation.phase == .idle else { return }
        await begin()
        guard dictation.isRecording, let take = dictation.recordingID else {
            throw IntentFailure.failed(String(localized: "The microphone did not start."))
        }
        began = (take, now ?? .now)
    }
}


/// Writes the words spoken in an audio file: a voice memo, a message, a
/// lecture. The file becomes a take in the app too.
struct TranscribeAudioIntent: AppIntent {
    static let title: LocalizedStringResource = "Write audio as text"
    static let description = IntentDescription(
        "Writes the words spoken in an audio file, on this device. The file is kept as a dictation in Ramble."
    )

    @Parameter(title: "Audio", supportedContentTypes: [.audio, .movie, .audiovisualContent])
    var audio: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let app = AppModel.shared
        guard await app.waitUntilReady() else {
            throw IntentFailure.modelMissing
        }
        let take: Take?
        if let sourceURL = audio.fileURL {
            // Stream/copy from disk without loading a big audio file into memory.
            take = await app.dictation.open(file: sourceURL)
        } else {
            let name = audio.filename.isEmpty ? "audio.m4a" : audio.filename
            let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
            try audio.data.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            take = await app.dictation.open(file: file)
        }
        guard let take else { throw IntentFailure.unreadable }
        switch take.state {
        case .written, .silent:
            return .result(value: take.text)
        case let .failed(reason):
            throw IntentFailure.failed(reason)
        case .writing:
            throw IntentFailure.failed(String(localized: "The words were not written."))
        }
    }
}

/// The newest take's words, for a shortcut to do something with.
struct LatestTakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Get latest dictation"
    static let description = IntentDescription("The words of your most recent dictation.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let take = AppModel.shared.dictation.store.latestWritten else {
            throw IntentFailure.noTakes
        }
        return .result(value: take.text)
    }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case modelMissing
    case microphone
    case unreadable
    case noTakes
    /// A sentence already in the person's language.
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .modelMissing: "Open Ramble once to download the speech model."
        case .microphone: "Open Ramble once to allow the microphone."
        case .unreadable: "That audio could not be read."
        case .noTakes: "No dictations yet."
        // Said as it is: a key that is the sentence itself finds no other
        // translation, and none is needed.
        case let .failed(reason): LocalizedStringResource(stringLiteral: reason)
        }
    }
}

struct OpenRambleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateIntent(),
            phrases: ["Dictate with \(.applicationName)", "Start \(.applicationName)"],
            shortTitle: "Dictate",
            systemImageName: "waveform"
        )
        // In the car there is no Stop to tap: the end is said, too.
        AppShortcut(
            intent: StopDictationIntent(),
            phrases: ["Stop \(.applicationName)", "Finish dictation with \(.applicationName)"],
            shortTitle: "Stop recording",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: AppendToLastTakeIntent(),
            phrases: ["Continue my last dictation in \(.applicationName)"],
            shortTitle: "Continue last dictation",
            systemImageName: "waveform.badge.plus"
        )
        AppShortcut(
            intent: TranscribeAudioIntent(),
            phrases: ["Write audio as text with \(.applicationName)"],
            shortTitle: "Write audio as text",
            systemImageName: "text.bubble"
        )
        AppShortcut(
            intent: LatestTakeIntent(),
            phrases: ["Get my latest \(.applicationName) dictation"],
            shortTitle: "Latest dictation",
            systemImageName: "text.quote"
        )
    }
}
