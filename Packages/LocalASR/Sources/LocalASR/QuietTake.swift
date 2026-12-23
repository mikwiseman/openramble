import DictationCore
import Foundation
import os

/// A quiet voice in a dictation, raised for the engine by itself.
///
/// The numbers are those of `core/ramble-audio/src/quiet.rs`, and the tests of
/// both pin the same gains. It never touches a voice at its ordinary level, and
/// does nothing where the room itself is loud: louder noise is only more for
/// the engine to mistake for words.
///
/// A take reaches the engine in pieces, cut at its pauses, and a piece alone
/// cannot tell a whisper from somebody talking across the room while the
/// person is silent. So the loudest piece heard so far sets the measure: once
/// the person has spoken at an ordinary level, nothing in that take is raised.
///
/// Only the engine hears the raised sound. History keeps the recording as it
/// was made, and Voice Lock listens to that.
public final class QuietTake: Sendable {
    /// Speech quieter than this is raised, in dBFS as everything here.
    static let startsBelow: Float = -38
    /// Where it is raised to.
    static let target: Float = -30
    static let largestGain: Float = 30
    /// A frame counts as speech above this, and this far above the room.
    static let quietestSpeech: Float = -76
    static let aboveTheRoom: Float = 3.5
    /// A room this loud is left alone.
    static let loudRoom: Float = -46
    /// The room is never raised past this.
    static let raisedRoom: Float = -42
    /// 80 ms of speech.
    static let leastSpeech = 4
    /// Peaks above the knee are bent, so that a cough beside the microphone
    /// stays under full scale.
    static let knee: Float = 0.85
    static let ceiling: Float = 0.98
    static let lowest: Float = 1e-5

    /// The loudest speech of the take.
    private let loudest = OSAllocatedUnfairLock<Float>(initialState: -.infinity)

    public init() {}

    /// A new take: nothing was heard yet.
    public func begin() {
        loudest.withLock { $0 = -.infinity }
    }

    /// What the engine hears of a piece of this take.
    public func raised(_ samples: [Float]) -> [Float] {
        let gain = gain(samples)
        return gain > 1 ? samples.map { Self.bent($0 * gain) } : samples
    }

    /// The same for a look at the running take, whose words are only shown.
    /// It is not remembered: a look must not change what the engine hears of
    /// the take itself.
    public func raisedForALook(_ samples: [Float]) -> [Float] {
        let gain = gain(samples, remembered: false)
        return gain > 1 ? samples.map { Self.bent($0 * gain) } : samples
    }

    /// What the piece is multiplied by: 1 unless its speech is quiet, the take
    /// has been quiet so far, and the room is quieter still.
    func gain(_ samples: [Float], remembered: Bool = true) -> Float {
        guard let (speech, room) = Self.levels(samples) else { return 1 }
        let loudest = loudest.withLock {
            let loudest = max($0, speech)
            if remembered { $0 = loudest }
            return loudest
        }
        // `speech` as well, so that a sound that is not a number is left alone.
        guard speech < Self.startsBelow, loudest < Self.startsBelow, room < Self.loudRoom else { return 1 }
        return pow(10, min(Self.target - loudest, Self.largestGain, Self.raisedRoom - room) / 20)
    }

    /// The level of the speech in a piece, and of the room behind it: its
    /// 10th-percentile frame. `nil` when nothing was said.
    private static func levels(_ samples: [Float]) -> (speech: Float, room: Float)? {
        var meter = LoudnessEnvelope()
        for sample in samples { meter.push(sample) }
        let frames = meter.finish()
        guard !frames.isEmpty else { return nil }
        let room = dbfs(frames.sorted()[frames.count / 10])
        let threshold = max(quietestSpeech, room + aboveTheRoom)
        let voiced = frames.filter { dbfs($0) >= threshold }
        guard voiced.count >= leastSpeech else { return nil }
        let power = voiced.reduce(0) { $0 + $1 * $1 } / Float(voiced.count)
        return (dbfs(power.squareRoot()), room)
    }

    private static func dbfs(_ amplitude: Float) -> Float {
        20 * log10(max(amplitude, lowest))
    }

    private static func bent(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let size = abs(sample)
        guard size > knee else { return sample }
        let room = ceiling - knee
        let bent = knee + room * tanh((size - knee) / room)
        return sample < 0 ? -bent : bent
    }
}
