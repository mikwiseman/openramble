import Foundation

/// What the computer is playing, and how loud, as a dictation starts.
/// Volumes are in decibels, as the device itself counts them.
public struct PlayingSound: Sendable, Equatable {
    public var route: MediaOutputRoute
    /// Another app is playing, and was not just paused.
    public var isPlaying: Bool
    /// A likely call, including one the person only listens to.
    public var isInCall: Bool
    public var volume: Double
    /// The softest the device can be set to.
    public var softest: Double

    public init(route: MediaOutputRoute, isPlaying: Bool, isInCall: Bool, volume: Double, softest: Double) {
        self.route = route
        self.isPlaying = isPlaying
        self.isInCall = isInCall
        self.volume = volume
        self.softest = softest
    }
}

/// Turns the computer's own sound down while the person dictates.
///
/// What the loudspeakers play reaches the microphone, and its words land in the
/// text. In headphones it does not, so there it is left alone. The numbers are
/// in `research/music-on-2026-12`. `ramble_core::quieter` is the same rule.
public enum QuieterSoundPolicy {
    /// How much softer it gets.
    public static let decibels = 15.0
    /// It is never turned down to nothing: this much is left above the softest.
    static let margin = 6.0
    /// Less than this would be heard as a flicker and help nobody.
    static let least = 6.0

    /// The volume for the time of the dictation, or `nil` to leave it as it is.
    public static func volume(during sound: PlayingSound) -> Double? {
        guard sound.isPlaying, !sound.isInCall, sound.route == .speakers else { return nil }
        let quieter = max(sound.volume - decibels, sound.softest + margin)
        return sound.volume - quieter >= least ? quieter : nil
    }
}

/// Only the device and starting position go to disk. On relaunch the device's
/// curve gives us the request again, but the reading is lost.
public struct TurnedDownVolume: Codable, Sendable, Equatable {
    /// The device it belongs to: the default can be another one by the end.
    public let device: String
    /// Starting, requested and observed positions of the control, from 0 to 1.
    public let before: Double
    public private(set) var during: Double?
    public private(set) var observed: Double?

    /// A hand was seen while the device could still answer.
    public private(set) var isHandSeen = false
    /// The starting level was asked for again. It can arrive late, and is no hand.
    public var isReturning = false
    private static let tolerance = 0.055

    // Reconstruct the requested level from the device's curve on relaunch.
    private enum CodingKeys: String, CodingKey { case device, before }

    public init(device: String, before: Double, during: Double) {
        self.device = device
        self.before = before
        self.during = during
    }

    /// Trust any change on the synchronous read. Later, a full keyboard
    /// step could be a hand, so accept only readings close to the request.
    public mutating func deviceTook(_ volume: Double, immediately: Bool = true) {
        guard !isHandSeen, observed == nil, volume != before, let during,
              immediately || (during - Self.tolerance...during + Self.tolerance).contains(volume) else { return }
        observed = volume
    }

    /// Some devices repeat the request first and show their own step a moment
    /// later. A first reading that is just the request may be corrected once.
    /// Slow or not, a device stays between the old level and the request.
    public mutating func deviceSettled(at volume: Double) {
        if let during, volume > before || volume < during - Self.tolerance { isHandSeen = true }
        guard !isHandSeen else { return }
        let first = observed
        if let during, let first, Float(first) == Float(during) { observed = nil }
        deviceTook(volume, immediately: false)
        observed = observed ?? first
    }

    /// On resume or restore, the first reading can still be the device's
    /// rounded step, or the starting level before a late write arrives.
    public mutating func checkForHand(at volume: Double) {
        deviceTook(volume, immediately: false)
        if volume == before && (observed == nil || isReturning) { return }
        if !isUntouched(at: volume) { isHandSeen = true }
    }

    /// Once seen, even the smallest change belongs to the person. After a
    /// hand, so does every level: a drag can end just where the device stood.
    public func isUntouched(at volume: Double) -> Bool {
        !isHandSeen && volume == (observed ?? during)
    }
}
