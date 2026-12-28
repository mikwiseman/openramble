import Foundation

/// Where a take may be cut so the engine can start work before the person stops
/// talking.
///
/// Pure, like `SilencePolicy`: frame levels and sample counts go in, cut offsets
/// come out. Nothing here reads a device, a clock or a setting, so the whole
/// rule is testable without a microphone.
///
/// **The one rule that makes this safe: a cut is only ever placed inside
/// silence.** Never through speech, whatever it costs in latency. A previous
/// attempt in this project chunked on length alone, cut phrases in half, and
/// lost three times more words than the engine did on its own; that failure is
/// excluded here by construction rather than by tuning. When someone talks
/// without pausing, no cut is offered and the segment simply grows — the take
/// then behaves exactly as it does today, which is the worst case rather than a
/// new one.
///
/// Why cut at all, beyond latency: the engine decides one language for a whole
/// decode and imposes it on everything inside, so a long take is also a large
/// blast radius for that decision. And its cost is superlinear — measured on
/// this model, 60 s costs 1.53 s but 140 s costs 5.64 s, against a linear
/// prediction of 2.02 s. Smaller decodes are cheaper per second, not just
/// earlier.
public struct SpeechSegmenter: Sendable, Equatable {
    /// The knobs, with the values this project measured rather than guessed.
    public struct Parameters: Sendable, Equatable {
        /// Silence at least this long may carry a cut.
        ///
        /// Below roughly 300 ms a pause stops being a pause: stop closures
        /// inside ordinary words run to 150 ms, and cutting there puts a seam
        /// inside a word. Measured on five real takes, 350 ms cut a hesitation
        /// inside a spoken number and split "2024" across two decodes, while
        /// 700 ms did not; fidelity against a whole-file decode went 95.7% →
        /// 97.0% across that range. The default is the fidelity end.
        public var minimumPause: Duration
        /// How much audio must be pending before a pause is worth spending.
        ///
        /// Fifteen seconds, and a cut is not free even when it lands in
        /// silence.
        ///
        /// Every cut is a new audio boundary, and this engine chooses the
        /// language of a decode partly from where its audio stops — so each
        /// one is another draw from a distribution that is sometimes wrong.
        /// Measured across varied boundaries in real recordings, about one
        /// decode in ninety comes back in the wrong script. A cut also costs
        /// meaning at the seam: the two sides are recognized without each
        /// other's context, which on measured takes moved about 2% of words
        /// and once split a spoken year across the join.
        ///
        /// So a cut has to buy something. Below this length the whole take
        /// decodes in a fraction of a second and streaming it saves nothing
        /// anybody feels; past a minute the whole decode grows superlinearly
        /// and streaming saves seconds. Fifteen rather than thirty because
        /// thirty was measured on a fast Mac: on hardware three times slower a
        /// thirty-second tail is over a second of waiting, which is a certainty,
        /// against a couple of percentage points of extra risk that only applies
        /// to takes over half a minute. On ordinary dictation the two are
        /// identical — a take of sixteen seconds is one segment either way.
        public var minimumSegment: Duration
        /// Never hand the engine less than this.
        ///
        /// Measured, and the reason this parameter exists: below about two
        /// seconds the decoder is not merely worse, it is *non-monotonic*. The
        /// same start offset returned "Yeah." at 0.8 s, nothing at 1.0 s,
        /// "Whoa." at 1.2 s and nothing at 1.6 s. Adding audio removed output.
        /// A segment shorter than this is not shipped on its own; it stays with
        /// the audio that follows it.
        public var minimumSubmission: Duration
        /// Once the pending audio passes this, accept shorter pauses.
        ///
        /// A person mid-argument may not offer a 700 ms pause for a minute, and
        /// past this length the whole-take decode is expensive enough that
        /// waiting for a better pause costs more than taking a worse one. Still
        /// a real pause, never a cut through speech.
        public var relaxAfter: Duration
        /// The shortest pause accepted once `relaxAfter` has passed.
        public var relaxedPause: Duration
        /// A frame at or above this peak counts as speech.
        ///
        /// The same constant the application's `SilencePolicy` uses for
        /// hands-free, repeated rather than shared because that type lives in
        /// the application layer and this package must not depend on it. The
        /// reasoning is the same: a room's noise floor sits low and steady
        /// while speech has sharp transients even when quiet. A fixed threshold
        /// fails safe — in a room too noisy for it, no pause is ever detected,
        /// no cut is offered, and the take behaves as it does today.
        public static let defaultSpeechPeak: Float = 0.02
        /// Post-cut peak below this (−54 dBFS) is digital/room floor and needs
        /// no neural VAD re-check at key-up. Between this floor and `speechPeak`,
        /// the neural speech head decides whether a whispered word arrived.
        public static let defaultNeuralVADFloor: Float = 0.002
        public var speechPeak: Float
        /// Silence at least this long after speech starts a speculative decode
        /// of the pending audio while the key is still held (for takes of any
        /// length ≥ `minimumSubmission`). Zero disables speculative finish.
        public var speculativePause: Duration
        /// Trailing recorded audio kept past the last speech frame in a
        /// speculative decode so soft final syllables and consonant decays are
        /// never clipped.
        public var speculativeTrailingPad: Duration

        public init(
            minimumPause: Duration = .milliseconds(700),
            minimumSegment: Duration = .seconds(15),
            minimumSubmission: Duration = .seconds(2),
            relaxAfter: Duration = .seconds(30),
            relaxedPause: Duration = .milliseconds(350),
            speechPeak: Float = Parameters.defaultSpeechPeak,
            speculativePause: Duration = .milliseconds(350),
            speculativeTrailingPad: Duration = .milliseconds(400)
        ) {
            self.minimumPause = minimumPause
            self.minimumSegment = minimumSegment
            self.minimumSubmission = minimumSubmission
            self.relaxAfter = relaxAfter
            self.relaxedPause = relaxedPause
            self.speechPeak = speechPeak
            self.speculativePause = speculativePause
            self.speculativeTrailingPad = speculativeTrailingPad
        }
    }

    /// What a frame of audio tells the caller to do with the pending segment.
    public enum Event: Sendable, Equatable {
        /// Keep accumulating; nothing to start, cancel, or commit.
        case none
        /// Speech paused long enough to start a speculative decode of
        /// `pending[0..<endOffset]` while the key is still held. The pending
        /// segment is not committed yet; if speech resumes, cancel this decode.
        case startSpeculative(endOffset: Int)
        /// Speech resumed while a speculative decode was active. Immediately
        /// abort any in-flight speculative work and discard its result.
        case cancelSpeculative
        /// Silence qualified for a permanent segment cut at `cutOffset` within
        /// the pending segment.
        case commit(cutOffset: Int)
    }

    public let parameters: Parameters
    private let sampleRate: Int

    /// Samples seen since the last cut. The pending segment's length.
    private var pendingSamples = 0
    /// Length of the silence currently running, in samples, or nil while the
    /// person is speaking.
    private var quietSamples: Int?
    /// Whether any speech has been heard in the pending segment.
    ///
    /// A segment of pure silence is not worth a decode, and a take that begins
    /// with someone finding their words must not be cut before the first one.
    private var heardSpeech = false
    /// Pending-relative end offset of the active speculative decode, if any.
    private var speculativeEnd: Int?

    public init(parameters: Parameters = Parameters(), sampleRate: Int = 16_000) {
        self.parameters = parameters
        self.sampleRate = sampleRate
    }

    private func samples(_ duration: Duration) -> Int {
        let seconds = Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
        return Int(seconds * Double(sampleRate))
    }

    /// The pause length required right now, given how much is pending.
    ///
    /// Exposed for the tests that pin the relaxation, and because a rule worth
    /// having is a rule worth reading.
    var requiredPauseSamples: Int {
        pendingSamples >= samples(parameters.relaxAfter)
            ? samples(parameters.relaxedPause)
            : samples(parameters.minimumPause)
    }

    /// Feed one frame of committed audio and return the full segmenter event
    /// (speculative start, speculative cancel, permanent commit, or none).
    public mutating func observeEvent(peak: Float, count: Int) -> Event {
        precondition(count >= 0, "a frame cannot have a negative sample count")
        pendingSamples += count

        guard peak < parameters.speechPeak else {
            heardSpeech = true
            quietSamples = nil
            if speculativeEnd != nil {
                speculativeEnd = nil
                return .cancelSpeculative
            }
            return .none
        }

        // Silence before the first word is not a pause between words. Without
        // this, a take that starts with a breath would be cut before it began.
        guard heardSpeech else { return .none }

        let quiet = (quietSamples ?? 0) + count
        quietSamples = quiet

        if quiet >= requiredPauseSamples, pendingSamples >= samples(parameters.minimumSegment) {
            // The midpoint of the silence observed so far. `pendingSamples` already
            // includes this frame, so the silence occupies the last `quiet` samples.
            let cut = pendingSamples - quiet / 2

            // Never ship less than the engine can be trusted with. A segment this
            // short waits for the audio after it instead.
            if cut >= samples(parameters.minimumSubmission) {
                pendingSamples -= cut
                quietSamples = quiet - quiet / 2
                heardSpeech = false
                speculativeEnd = nil
                return .commit(cutOffset: cut)
            }
        }

        let specPause = samples(parameters.speculativePause)
        if speculativeEnd == nil, specPause > 0, quiet >= specPause {
            let lastSpeech = pendingSamples - quiet
            let pad = min(quiet, max(specPause, samples(parameters.speculativeTrailingPad)))
            let endOffset = min(pendingSamples, lastSpeech + pad)
            if endOffset >= samples(parameters.minimumSubmission) {
                speculativeEnd = endOffset
                return .startSpeculative(endOffset: endOffset)
            }
        }

        return .none
    }

    /// Feed one frame of committed audio.
    ///
    /// `peak` is the frame's peak magnitude and `count` its sample count. The
    /// return value is the offset **within the pending segment** at which to
    /// cut permanently, or `nil` for "keep going". The offset is measured from
    /// the start of the pending segment, so the caller never has to track
    /// absolute positions.
    ///
    /// The cut lands in the middle of the silence that earned it, which leaves
    /// quiet on both sides of the seam: the segment that closes ends in silence
    /// and the one that opens begins in it. Recordings padded with silence at
    /// either edge decode exactly as they do without it, so this costs nothing
    /// and spares both decodes a hard edge against speech.
    public mutating func observe(peak: Float, count: Int) -> Int? {
        if case let .commit(cutOffset) = observeEvent(peak: peak, count: count) {
            return cutOffset
        }
        return nil
    }

    /// Forget the pending segment. For a new take.
    public mutating func reset() {
        pendingSamples = 0
        quietSamples = nil
        heardSpeech = false
        speculativeEnd = nil
    }

    /// Advance past `count` samples committed by an external valley cut while
    /// keeping remaining pending accounting aligned with the caller's buffer.
    public mutating func consumeExternally(_ count: Int) {
        guard count > 0 else { return }
        pendingSamples = max(0, pendingSamples - count)
        quietSamples = nil
        heardSpeech = pendingSamples > 0
        speculativeEnd = nil
    }

    /// Whether a speculative end-of-speech decode is currently valid for the
    /// ongoing pause.
    public var isSpeculativeActive: Bool { speculativeEnd != nil }

    /// Pending-relative end offset of the active speculative decode, if any.
    public var speculativeEndOffset: Int? { speculativeEnd }

    /// Peak absolute amplitude in `samples[cut...]`, or `0` when no samples
    /// follow `cut`.
    public static func postCutPeak(in samples: [Float], after cut: Int) -> Float {
        guard cut >= 0, cut < samples.count else { return 0 }
        var peak: Float = 0
        for index in cut..<samples.count {
            let magnitude = abs(samples[index])
            if magnitude > peak { peak = magnitude }
        }
        return peak
    }

    /// Whether a speculative decode of
    /// `samples[speculativeBaseOffset ..< speculativeBaseOffset + speculativeSampleCount]`
    /// is safe to reuse on the fast peak check at key-up (before optional neural
    /// VAD verification for sub-threshold whispers).
    public static func canReuseSpeculative(
        samples: [Float],
        consumedSamples: Int,
        speculativeBaseOffset: Int,
        speculativeSampleCount: Int,
        minimumSubmissionSamples: Int,
        speechPeak: Float = Parameters.defaultSpeechPeak
    ) -> Bool {
        guard speculativeBaseOffset == consumedSamples,
              speculativeSampleCount >= minimumSubmissionSamples,
              speculativeBaseOffset >= 0,
              speculativeSampleCount > 0 else {
            return false
        }
        let speculativeEnd = speculativeBaseOffset + speculativeSampleCount
        guard speculativeEnd <= samples.count else { return false }
        return postCutPeak(in: samples, after: speculativeEnd) < speechPeak
    }

    /// Whether a pause was read from the sound that stands in the finished take from
    /// `offset` on. The take may end as another one: three microphones joined where
    /// the pause was read from the first alone, or the other way round. Joined once
    /// more over a longer stretch it is never the same to the last digit, but near:
    /// on 60 real takes four of five such pauses were within 3 % of the energy, and in
    /// noise none that was read from the other sound.
    static func isSameSound(_ read: [Float], in samples: [Float], from offset: Int) -> Bool {
        guard offset >= 0, offset + read.count <= samples.count else { return false }
        var (apart, all) = (0.0, 0.0)
        for (index, value) in read.enumerated() {
            let final = Double(samples[offset + index]), difference = Double(value) - final
            apart += difference * difference
            all += final * final
        }
        return apart <= 0.03 * all
    }

    /// Whether the remaining audio after `consumedSamples` (following at least
    /// one committed segment cut) is silent on the fast peak check and can be
    /// skipped at key-up instead of re-decoding the previous committed segment.
    public static func canSkipSilentTail(
        samples: [Float],
        consumedSamples: Int,
        speechPeak: Float = Parameters.defaultSpeechPeak
    ) -> Bool {
        guard consumedSamples > 0, consumedSamples <= samples.count else { return false }
        return postCutPeak(in: samples, after: consumedSamples) < speechPeak
    }

    /// Whether something longer than a tap or a key stands out from the room
    /// after `cut` in 16 kHz `samples`. The room is their quietest tenth.
    ///
    /// The engine's ear for speech misses most last words that are said softly:
    /// in a test it let 83 of 111 go. With this beside it 10 were lost. The same
    /// rule as `stands_out_after` in `core/ramble-audio/src/pauses.rs`.
    ///
    /// - Parameter quiet: where the pause before `cut` began. Then the room is no louder
    ///   than the middle of that pause: in a short take without gaps the soft word
    ///   itself can be the quietest tenth.
    public static func standsOut(in samples: [Float], after cut: Int, since quiet: Int? = nil) -> Bool {
        var envelope = LoudnessEnvelope()
        for sample in samples { envelope.push(sample) }
        let frames = envelope.finish()
        guard cut >= 0, !frames.isEmpty else { return false }
        // A microphone that gives nothing between words has no room to go by.
        let end = min(cut / LoudnessEnvelope.frame, frames.count)
        let pause = frames[min(max(0, quiet ?? cut) / LoudnessEnvelope.frame, end)..<end].sorted()
        let room = max(min(frames.sorted()[frames.count / 10], pause.isEmpty ? .infinity : pause[pause.count / 2]), 1e-4)
        // With what comes right before the cut: a word may lie across it.
        return frames.dropFirst(max(0, cut / LoudnessEnvelope.frame - 4)).count { $0 > room * 2 } >= 5
    }

    /// Whether the pending audio is worth handing to the engine on its own.
    ///
    /// The tail at key-release goes through this: a tail shorter than
    /// `minimumSubmission` must be merged with what came before rather than
    /// decoded alone, because on its own it may decode to nothing at all.
    public var pendingIsSubmittable: Bool {
        pendingSamples >= samples(parameters.minimumSubmission)
    }

    /// How much audio is waiting, for the caller's own accounting.
    public var pendingSampleCount: Int { pendingSamples }
}
