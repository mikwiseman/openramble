import Foundation

/// Pause boundary captured when audio enters the hardware ring, rather than
/// sampled later when a worker thread dequeues it.
///
/// Encoding is strictly monotonic across a take:
/// - `0`: initial running state (unpaused)
/// - odd (`1, 3, 5, ...`): paused; each distinct pause has its own odd value
/// - even (`2, 4, 6, ...`): resumed after the preceding pause
public struct CapturePauseStamp: Sendable, Hashable, Comparable {
    public let rawValue: UInt64

    public static let running = CapturePauseStamp(rawValue: 0)

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public var isPaused: Bool { (rawValue & 1) == 1 }

    /// Non-zero monotonic identifier of the pause interval while paused; `0`
    /// while unpaused.
    public var pauseGeneration: UInt64 {
        isPaused ? ((rawValue + 1) >> 1) : 0
    }

    /// Returns the next monotonic stamp for `paused`, or `self` if unchanged.
    public func transitioning(toPaused paused: Bool) -> CapturePauseStamp {
        guard paused != isPaused else { return self }
        return CapturePauseStamp(rawValue: rawValue &+ 1)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Pure pause-gating and sample-accounting state machine shared by single-mic
/// and live three-mic capture.
///
/// Records pause and resume transitions on the input's monotonic host clock so
/// buffers crossing a pause or resume boundary are split at the exact sample
/// boundary before joining, and delayed worker delivery never admits private
/// paused speech or drops pre-pause speech. When no host timestamp is supplied
/// (inputs without host timestamps), falls back to the capture-time stamp or
/// live pause state for bit-exact parity with synchronous tests.
public struct CapturePauseLedger: Sendable {
    public struct Transition: Sendable, Equatable {
        public let hostSeconds: Double
        public let stamp: CapturePauseStamp

        public init(hostSeconds: Double, stamp: CapturePauseStamp) {
            self.hostSeconds = hostSeconds
            self.stamp = stamp
        }
    }

    public enum Slice: Sendable, Equatable {
        /// Admit frames in `range` from the incoming buffer verbatim.
        case speech(Range<Int>)
        /// Substitute `samples16k` samples of digital silence (at 16 kHz) from
        /// the current pause's seam allowance.
        case silence(samples16k: Int)
    }

    public let seamSamples: Int
    public private(set) var currentStamp: CapturePauseStamp = .running
    private var transitions: [Transition] = []
    private var activePauseGeneration: UInt64 = 0
    private var seamLeft = 0
    public private(set) var committedSampleCount = 0

    public init(seamSamples: Int) {
        self.seamSamples = max(0, seamSamples)
    }

    public var isPaused: Bool { currentStamp.isPaused }

    public mutating func reset() {
        currentStamp = .running
        transitions.removeAll(keepingCapacity: false)
        activePauseGeneration = 0
        seamLeft = 0
        committedSampleCount = 0
    }

    /// Transitions the capture-time pause state. When `hostSeconds` is supplied
    /// on the input's monotonic host clock, records the boundary so crossing
    /// buffers can be split accurately before joining or committing.
    @discardableResult
    public mutating func setPaused(
        _ value: Bool,
        atHostSeconds hostSeconds: Double? = nil
    ) -> CapturePauseStamp? {
        let next = currentStamp.transitioning(toPaused: value)
        guard next != currentStamp else { return nil }
        currentStamp = next
        if let hostSeconds, hostSeconds.isFinite {
            let monotonic = transitions.last.map { max($0.hostSeconds, hostSeconds) } ?? hostSeconds
            transitions.append(Transition(hostSeconds: monotonic, stamp: next))
            if transitions.count > 256 {
                transitions.removeFirst(transitions.count - 256)
            }
        }
        return next
    }

    /// Splits a buffer of `frameCount` frames at `sampleRate` against recorded
    /// host-clock pause/resume boundaries, keeping the silence seam allowance
    /// on the exact same timeline.
    public mutating func planSlices(
        frameCount: Int,
        sampleRate: Double,
        bufferStartHostSeconds: Double? = nil,
        at stamp: CapturePauseStamp? = nil
    ) -> [Slice] {
        guard frameCount > 0, sampleRate > 0 else { return [] }
        guard let start = bufferStartHostSeconds, start.isFinite, !transitions.isEmpty else {
            let effective = stamp ?? currentStamp
            guard effective.isPaused else { return [.speech(0..<frameCount)] }
            let samples16k = Int((Double(frameCount) * 16_000.0 / sampleRate).rounded())
            let granted = consumeSeam(upTo: samples16k, generation: effective.pauseGeneration)
            return granted > 0 ? [.silence(samples16k: granted)] : []
        }

        let end = start + Double(frameCount) / sampleRate
        var state = CapturePauseStamp.running
        var firstCrossingIndex = transitions.count
        for (idx, transition) in transitions.enumerated() {
            if transition.hostSeconds <= start {
                state = transition.stamp
            } else {
                firstCrossingIndex = idx
                break
            }
        }

        var slices: [Slice] = []
        var cursor = 0
        var idx = firstCrossingIndex
        while idx < transitions.count {
            let transition = transitions[idx]
            guard transition.hostSeconds < end else { break }
            let split = max(
                cursor,
                min(frameCount, Int(((transition.hostSeconds - start) * sampleRate).rounded()))
            )
            appendSegment(
                range: cursor..<split,
                sampleRate: sampleRate,
                state: state,
                into: &slices
            )
            cursor = split
            state = transition.stamp
            idx += 1
        }
        appendSegment(
            range: cursor..<frameCount,
            sampleRate: sampleRate,
            state: state,
            into: &slices
        )
        return slices
    }

    /// For live three-mic capture where samples are counted as they enter the
    /// joiner. Returns `nil` when captured unpaused; returns how many opening
    /// silence-seam samples (`0...count`) to feed when captured paused.
    public mutating func silence(upTo count: Int, at stamp: CapturePauseStamp? = nil) -> Int? {
        let effective = stamp ?? currentStamp
        guard effective.isPaused else { return nil }
        return consumeSeam(upTo: count, generation: effective.pauseGeneration)
    }

    public mutating func commit(_ count: Int) {
        guard count > 0 else { return }
        committedSampleCount += count
    }

    /// For single-microphone capture: admits frames captured unpaused, or
    /// splits crossing buffers on the host clock and replaces the opening
    /// `seamSamples` of each pause with digital silence.
    public mutating func admit(
        _ samples: [Float],
        sampleRate: Double = 16_000,
        bufferStartHostSeconds: Double? = nil,
        at stamp: CapturePauseStamp? = nil
    ) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if let start = bufferStartHostSeconds, start.isFinite, !transitions.isEmpty {
            let slices = planSlices(
                frameCount: samples.count,
                sampleRate: sampleRate,
                bufferStartHostSeconds: start,
                at: stamp
            )
            if slices.count == 1, case let .speech(range) = slices[0], range == 0..<samples.count {
                committedSampleCount += samples.count
                return samples
            }
            var out: [Float] = []
            for slice in slices {
                switch slice {
                case let .speech(range):
                    out.append(contentsOf: samples[range])
                case let .silence(samples16k):
                    if samples16k > 0 {
                        out.append(contentsOf: [Float](repeating: 0, count: samples16k))
                    }
                }
            }
            committedSampleCount += out.count
            return out
        }

        let effective = stamp ?? currentStamp
        guard effective.isPaused else {
            committedSampleCount += samples.count
            return samples
        }
        let granted = consumeSeam(upTo: samples.count, generation: effective.pauseGeneration)
        committedSampleCount += granted
        return [Float](repeating: 0, count: granted)
    }

    private mutating func consumeSeam(upTo count: Int, generation: UInt64) -> Int {
        if generation != activePauseGeneration {
            activePauseGeneration = generation
            seamLeft = seamSamples
        }
        let granted = min(seamLeft, max(0, count))
        seamLeft -= granted
        return granted
    }

    private mutating func appendSegment(
        range: Range<Int>,
        sampleRate: Double,
        state: CapturePauseStamp,
        into slices: inout [Slice]
    ) {
        guard !range.isEmpty else { return }
        if !state.isPaused {
            slices.append(.speech(range))
        } else {
            let samples16k = Int((Double(range.count) * 16_000.0 / sampleRate).rounded())
            let granted = consumeSeam(upTo: samples16k, generation: state.pauseGeneration)
            if granted > 0 {
                slices.append(.silence(samples16k: granted))
            }
        }
    }
}
