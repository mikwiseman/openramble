import Foundation

/// Whether a take that Voice Lock left without a word was whispered.
///
/// Voice Lock compares voices, and a whisper is little like the voice in the lesson. Where
/// nobody taught it, Ramble hears nothing in a quiet room with one person in it. What is said
/// there without the Lock waits for a click, and the click is the person's word that it is
/// theirs. Whoever talks beside them has a pitch, and what a colleague says is never offered.
public enum BlankWhisper {
    /// So many seconds of a take are looked at, as many as for the offer of a lesson.
    static let mostSamples = VoiceOfferSignal.maximumAnalysisSamples
    /// How far the breath has to rise over the room. Nobody at all comes near it, and the
    /// reading without the Lock then has no words either.
    static let leastBreathRiseDB = VoiceLockGate.defaultMinSecondTryBreathRiseDB

    /// - Parameter samples: the take as it was recorded, 16 kHz mono.
    public static func isOne(_ samples: [Float]) -> Bool {
        let heard = samples.count > mostSamples ? Array(samples.prefix(mostSamples)) : samples
        let look = WhenToLook.evaluate(samples: heard)
        guard look.hasSignal, look.voicing.isFinite, look.voicing < VoiceLockGate.defaultMostPitchOfAWhisper else {
            return false
        }
        return VoiceLockGate.whisperSigns(samples: heard).breathRiseDB >= leastBreathRiseDB
    }
}
