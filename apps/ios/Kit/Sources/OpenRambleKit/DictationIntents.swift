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
    /// Stops the take being recorded and writes it. A take that a press began
    /// a moment ago goes on: this is the same press, made twice.
    public static var stop: (@MainActor () async -> Void)?
    /// Appends a new recording onto the latest take within the rolling window,
    /// or starts a fresh take when no recent take is eligible.
    public static var appendToLastTake: (@MainActor () async throws -> Void)?
    /// Starts once more with the app in front, where the person can answer
    /// the microphone's question or read what is wrong.
    public static var startInFront: (@MainActor () async -> Void)?
    /// The same for "Continue last dictation", which must not become a new one.
    public static var continueInFront: (@MainActor () async -> Void)?
}

extension AppIntent {
    /// Begins a recording. A tile, a control and the Action button have no
    /// place to say why it did not begin, and a press that does nothing reads
    /// as a broken button. So the app opens and says it. Where it cannot open,
    /// as on a locked phone or in the car, the reason is thrown for Siri to say.
    @MainActor
    fileprivate func begin(
        _ work: (@MainActor () async throws -> Void)?, inFront again: (@MainActor () async -> Void)?
    ) async throws {
        do {
            try await work?()
        } catch {
            guard #available(iOS 26.0, *), systemContext.currentMode.canContinueInForeground else { throw error }
            do { try await continueInForeground(alwaysConfirm: false) } catch _ { throw error }
            await again?()
        }
    }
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
    /// Records behind everything else, and comes to the front if it cannot begin there.
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    public init() {}

    /// A plain result: a control runs silently, and the Live Activity is
    /// what the person sees.
    @MainActor
    public func perform() async throws -> some IntentResult {
        try await begin(IntentActions.dictate, inFront: IntentActions.startInFront)
        return .result()
    }
}

/// Control Center toggle intent bound to whether dictation is currently running.
public struct ToggleDictationIntent: SetValueIntent, AudioRecordingIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Dictate"
    public static let description = IntentDescription("Start or stop dictation on this device.")
    public static let isDiscoverable = false
    /// Records behind everything else, and comes to the front if it cannot begin there.
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Listening")
    public var value: Bool

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if value {
            try await begin(IntentActions.dictate, inFront: IntentActions.startInFront)
        } else {
            await IntentActions.stop?()
        }
        return .result()
    }
}

/// The Stop button in the Dynamic Island, on the Lock Screen and on the tile,
/// and "Stop Ramble" said to Siri.
public struct StopDictationIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop recording"
    public static let description = IntentDescription("Stops the dictation and writes its words.")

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
    public static let title: LocalizedStringResource = "Continue last dictation"
    public static let description = IntentDescription(
        "Goes on with your last dictation, or starts a new one."
    )
    /// Records behind everything else, and comes to the front if it cannot begin there.
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        try await begin(IntentActions.appendToLastTake, inFront: IntentActions.continueInFront)
        return .result()
    }
}
