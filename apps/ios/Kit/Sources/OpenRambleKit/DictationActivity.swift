import ActivityKit
import Foundation

/// What the Lock Screen and the Dynamic Island show while a take is recorded
/// and written. Shared by the app, which starts and updates it, and the widget
/// extension, which draws it.
///
/// It never carries the words themselves: the Lock Screen is visible to anyone
/// holding the phone. It says that the words were written and copied.
public struct DictationActivityAttributes: ActivityAttributes {
    /// How long the card is believed without hearing from the app. The app
    /// says it is still recording far more often than this.
    public static let patience: TimeInterval = 120
    /// The tile on the Home Screen and in the car that shows the same take.
    public static let widgetKind = "is.waiwai.dictation.start"

    public struct ContentState: Codable, Hashable, Sendable {
        public enum Stage: String, Codable, Hashable, Sendable {
            case listening
            /// The recording waits for the person to go on.
            case paused
            case writing
            case written
            /// Nobody spoke, so there is nothing to write.
            case silent
            case failed
            /// The app was closed while it recorded or wrote. Never sent: a
            /// closed app sends nothing. `seen(isStale:)` works it out.
            case interrupted

            /// Recording, or paused and waiting to go on: there is a take to stop.
            public var isRunning: Bool { self == .listening || self == .paused }

            /// True only as long as the app is there to do it.
            public var needsTheApp: Bool { isRunning || self == .writing }
        }

        public var stage: Stage
        /// When recording began, so the system can count the time itself.
        public var startedAt: Date
        /// Seconds recorded, once recording has stopped or paused.
        public var duration: TimeInterval?
        /// How many words were written.
        public var wordCount: Int?
        /// Whether the words are on the clipboard.
        public var copied: Bool

        public init(stage: Stage, startedAt: Date, duration: TimeInterval? = nil, wordCount: Int? = nil, copied: Bool) {
            self.stage = stage
            self.startedAt = startedAt
            self.duration = duration
            self.wordCount = wordCount
            self.copied = copied
        }

        /// What the card may still say. While it records or writes, the app
        /// says so again and again; when it has gone quiet for longer than it
        /// ever does, it is not running, and the card stops saying it listens.
        public func seen(isStale: Bool) -> ContentState {
            guard isStale, stage.needsTheApp else { return self }
            return ContentState(stage: .interrupted, startedAt: startedAt, copied: false)
        }
    }

    public init() {}
}
