import Foundation

/// When a hands-free dictation has heard enough silence to stop itself.
///
/// Pure, so the rule can be tested without a microphone: peaks and a clock go
/// in, a decision comes out. Nothing here reads a device or a setting.
///
/// Only for hands-free. While the key is held, the person is holding it — they
/// are saying, with their hand, that they have not finished, and a pause for
/// thought is not an ending. Stopping under a held key would take the sentence
/// away mid-thought, which is the failure mode that makes voice input feel
/// hostile.
struct SilencePolicy: Equatable {
    /// Below this a frame always counts as silence.
    static let threshold: Float = 0.02

    /// Above the threshold, require several readings within a narrow band
    /// throughout the pause. A pair of delayed meter updates isn't enough.
    private static let roomSpread: Float = 1.3
    private static let minimumRoomFrames = 8

    /// The original switch meant either manual finish or two quiet seconds.
    /// A missing or invalid saved delay preserves that choice on upgrade.
    enum Wait: Int, CaseIterable {
        case manual = 0, two = 2, five = 5, ten = 10, thirty = 30

        init(enabled: Bool, seconds: Int) {
            guard enabled else { self = .manual; return }
            self = seconds > 0 ? (Self(rawValue: seconds) ?? .two) : .two
        }
    }

    /// Speech must have been heard before silence can end anything.
    ///
    /// Otherwise starting hands-free in a quiet room would stop the recording
    /// before a word was said, and the person would be left holding a feature
    /// that appears broken.
    private var speechPeak: Float = 0
    var hasHeardSpeech: Bool { speechPeak >= Self.threshold }
    private(set) var quietSince: ContinuousClock.Instant?

    // At most three times the quiet threshold and a third of the loudest speech.
    private var roomCeiling: Float = 0.06
    // The range heard before the first word, then during each possible pause.
    private var low: Float = .infinity
    private var high: Float = 0
    private var frames = 0

    /// Feed one frame's peak. Returns `true` when the take should finish.
    mutating func observe(peak: Float, at now: ContinuousClock.Instant, wait: Wait = .two) -> Bool {
        guard wait != .manual else {
            reset()
            return false
        }
        if !hasHeardSpeech {
            measureRoom(peak)
            // A word can come before we hear the room. Once the room is steady,
            // only a rise can start a take, never a fan switching off.
            let firstWord = frames <= Self.minimumRoomFrames ? high : peak
            guard firstWord >= Self.threshold, firstWord > min(roomCeiling, low * Self.roomSpread) else {
                return false
            }
            speechPeak = firstWord
        }
        speechPeak = max(speechPeak, peak)

        // A rise above the room can be a soft word. Give it a fresh pause.
        let limit = min(roomCeiling, speechPeak / 3, low * Self.roomSpread)
        if peak >= Self.threshold, peak > limit {
            quietSince = nil
            low = .infinity
            return false
        }
        // If the level fell further, the earlier frames could still have been speech.
        guard let quietSince, high < Self.threshold || high <= peak * Self.roomSpread else {
            self.quietSince = now
            low = peak
            high = peak
            frames = 1
            return false
        }
        measureRoom(peak)
        guard high < Self.threshold || frames >= Self.minimumRoomFrames else { return false }
        return quietSince.duration(to: now) >= .seconds(wait.rawValue)
    }

    private mutating func measureRoom(_ peak: Float) {
        low = min(low, peak)
        high = max(high, peak)
        frames += 1
        // Keep the original threshold in a quiet room. A later soft sentence
        // must never raise the level we accept as background.
        if frames >= Self.minimumRoomFrames {
            roomCeiling = min(roomCeiling, high < Self.threshold ? high : low * Self.roomSpread)
        }
    }

    /// A new take starts hearing nothing, from nobody.
    mutating func reset() {
        self = SilencePolicy()
    }
}
