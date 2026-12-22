import AppIntents
import Foundation
import OpenRambleKit
import UniformTypeIdentifiers

/// What the shared intents do inside the app.
@MainActor
enum IntentBridge {
    /// Hands OpenRambleKit's intents their actions; called at launch.
    static func install() {
        IntentActions.dictate = { try await dictate() }
        IntentActions.stop = { await AppModel.shared.dictation.finish() }
        IntentActions.appendToLastTake = { try await appendToLastTake() }
    }

    static func dictate() async throws {
        let app = AppModel.shared
        if app.dictation.isRecording || app.dictation.isPaused {
            await app.dictation.finish()
            return
        }
        guard await app.waitUntilReady() else { throw IntentFailure.modelMissing }
        guard app.dictation.canRecordUnasked else { throw IntentFailure.microphone }
        await app.dictation.start()
        guard app.dictation.isRecording else { throw IntentFailure.failed(String(localized: "The microphone did not start.")) }
    }

    static func appendToLastTake() async throws {
        let app = AppModel.shared
        if app.dictation.isRecording || app.dictation.isPaused {
            await app.dictation.finish()
            return
        }
        guard await app.waitUntilReady() else { throw IntentFailure.modelMissing }
        guard app.dictation.canRecordUnasked else { throw IntentFailure.microphone }
        await app.dictation.continueLastTake()
        guard app.dictation.isRecording else { throw IntentFailure.failed(String(localized: "The microphone did not start.")) }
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
