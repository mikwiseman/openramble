import AppIntents
import Foundation

// Intents the widget extension draws and the app performs.
//
// They live in this package, which the app and the extension both link
// statically, so the type is one and the same in both: the system then runs a
// Live Activity button's or a control's intent in the app, which is the process
// that holds the microphone. A copy compiled into each target would be two
// different types, and the system ran the extension's, which can do nothing.

/// What the intents do, supplied by the app when it launches. Empty in the
/// widget extension, which never performs them.
@MainActor
public enum IntentActions {
    /// Starts a take, or stops the one being recorded. Throws what went
    /// wrong, in words for the person.
    public static var dictate: (@MainActor () async throws -> Void)?
    /// Stops the take being recorded and writes it.
    public static var stop: (@MainActor () async -> Void)?
    /// Appends a new recording onto the latest take within the rolling window,
    /// or starts a fresh take when no recent take is eligible.
    public static var appendToLastTake: (@MainActor () async throws -> Void)?
}

/// Starts a take, or stops the one being recorded. The Action button, Control
/// Center, the Lock Screen and Siri all reach it.
///
/// An `AudioRecordingIntent` may start the microphone with the app in the
/// background, on condition that a Live Activity shows the recording, which
/// the app starts with every take. It is a `LiveActivityIntent` as well, which
/// is what makes the system run it in the app rather than in the widget
/// extension that draws the control.
public struct DictateIntent: AudioRecordingIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Dictate"
    /// App Store Connect refuses an intent whose words name the device
    /// ("iPhone"), so they say "device".
    public static let description = IntentDescription(
        "Start or stop dictation on this device."
    )

    public init() {}

    /// A plain result: a control runs silently, and the Live Activity is
    /// what the person sees. A failure is thrown, and Siri or Shortcuts say it.
    @MainActor
    public func perform() async throws -> some IntentResult {
        try await IntentActions.dictate?()
        return .result()
    }
}

/// Control Center toggle intent bound to whether dictation is currently running.
public struct ToggleDictationIntent: SetValueIntent, AudioRecordingIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Dictate"
    public static let description = IntentDescription("Start or stop dictation on this device.")
    public static let isDiscoverable = false

    @Parameter(title: "Listening")
    public var value: Bool

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if value {
            try await IntentActions.dictate?()
        } else {
            await IntentActions.stop?()
        }
        return .result()
    }
}

/// The Stop button in the Dynamic Island and on the Lock Screen.
public struct StopDictationIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop recording"
    public static let description = IntentDescription("Stops the dictation and writes its words.")
    public static let isDiscoverable = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        await IntentActions.stop?()
        return .result()
    }
}

/// Appends new speech onto the most recent take within the 45-minute rolling
/// ramble window (or starts a new take if none is recent).
public struct AppendToLastTakeIntent: AudioRecordingIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Append to Last Take"
    public static let description = IntentDescription(
        "Continue recording onto your most recent dictation on this device."
    )

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        try await IntentActions.appendToLastTake?()
        return .result()
    }
}
