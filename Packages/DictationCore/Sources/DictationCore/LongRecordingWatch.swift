import Foundation

/// When a long recording should ask "Still recording?", and when, with
/// nobody answering, it should stop itself.
///
/// A recording outlives its reason in two ways: the call it was for ends, or
/// the room goes quiet and stays quiet. Either way the person may have walked
/// off and left the microphone on, so the recorder asks. It never stops while
/// anyone could still be there: only after five more minutes with no answer
/// and no sound. Then the silent end is cut, keeping a moment after the last
/// sound, and one tap starts recording again.
///
/// Pure, like `SilencePolicy`: the recording's own clock (seconds of audio,
/// so a pause stops it) and what was heard go in, a decision comes out.
/// Nothing here reads a device.
public struct LongRecordingWatch: Sendable {
    public enum Reason: Equatable, Sendable {
        /// The calling app let go of the microphone.
        case callEnded
        /// Nobody has made a sound for two minutes.
        case silence
    }

    public enum Decision: Equatable, Sendable {
        case none
        case ask(Reason)
        /// The reason for the question went away: someone spoke after a
        /// silence, or the call came back.
        case withdraw
        /// Stop, keeping the recording up to this second of recording time.
        case stop(keepingUntil: TimeInterval)
    }

    /// Quiet this long asks.
    public static let silenceBeforeAsking: TimeInterval = 120
    /// A question nobody answers for this long, with no sound either, stops.
    public static let answerWait: TimeInterval = 300
    /// What is kept after the last sound, so a last word is never clipped.
    public static let tailKept: TimeInterval = 2
    /// The calling app must be off the microphone this long to count as
    /// ended, which rides over a device switch inside a call.
    public static let callGoneAfter: TimeInterval = 5
    /// Another app must hold the microphone this long to count as a call,
    /// so a voice memo or a moment of another dictation app is not one.
    public static let callSeenAfter: TimeInterval = 20
    /// A peak at or above this is a sound worth keeping the recording for:
    /// about -44 dBFS, under a voice across a room, over a quiet room's
    /// hum. Set low on purpose: a recording that is cut wrongly loses words,
    /// one that asks once too seldom only runs on.
    public static let soundPeak: Float = 0.006

    private var lastHeard: TimeInterval = 0
    private var asking: (reason: Reason, since: TimeInterval)?
    private var otherMicrophoneSince: TimeInterval?
    private var callSeen = false
    private var callGoneSince: TimeInterval?
    private var stopped = false

    public init() {}

    /// Whether a question is out.
    public var isAsking: Bool { asking != nil }

    /// One look at the recording `at` its own time, in seconds.
    public mutating func observe(at time: TimeInterval, heard: Bool, otherAppUsesMicrophone: Bool) -> Decision {
        guard !stopped else { return .none }
        if heard { lastHeard = time }

        // The call: another app holding the microphone for a while, then
        // letting go of it for a few seconds. Coming back within those
        // seconds (a headset switch) is the same call.
        var callCameBack = false
        if otherAppUsesMicrophone {
            let since = otherMicrophoneSince ?? time
            otherMicrophoneSince = since
            if callGoneSince != nil {
                callCameBack = true
                callGoneSince = nil
            } else if time - since >= Self.callSeenAfter {
                callSeen = true
            }
        } else {
            otherMicrophoneSince = nil
            if callSeen, callGoneSince == nil { callGoneSince = time }
        }

        if let question = asking {
            switch question.reason {
            case .silence where heard:
                asking = nil
                return .withdraw
            case .callEnded where callCameBack:
                asking = nil
                return .withdraw
            default:
                break
            }
            if time - max(question.since, lastHeard) >= Self.answerWait {
                stopped = true
                asking = nil
                return .stop(keepingUntil: min(time, lastHeard + Self.tailKept))
            }
            return .none
        }

        if callSeen, let gone = callGoneSince, time - gone >= Self.callGoneAfter {
            asking = (.callEnded, time)
            return .ask(.callEnded)
        }
        if time - lastHeard >= Self.silenceBeforeAsking {
            asking = (.silence, time)
            return .ask(.silence)
        }
        return .none
    }

    /// The person answered Keep going: the wait starts again, and the call
    /// that just ended is not asked about again.
    public mutating func keepGoing(at time: TimeInterval) {
        asking = nil
        lastHeard = time
        if callGoneSince != nil {
            callSeen = false
            callGoneSince = nil
        }
    }
}
