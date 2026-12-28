import Foundation

/// How one audio stretch passed to Voice 5.1 maps onto the take's 16 kHz sample
/// timeline.
public enum EyesStretchMap: Sendable, Equatable {
    /// A single contiguous range of take audio samples (whole take, committed
    /// piece, tail, merged tail, context retry, >30 s chunk, speculative pause
    /// reading, or live-words look).
    case contiguous(Range<Int>)

    /// Non-contiguous take sample ranges concatenated into one buffer (for
    /// `ThinkingPauses` / `PauseListener` second listens where long silences
    /// were shortened).
    case spliced([Range<Int>])

    /// Total number of audio samples in the stretch.
    public var sampleCount: Int {
        switch self {
        case let .contiguous(range):
            return max(0, range.count)
        case let .spliced(ranges):
            return ranges.reduce(0) { $0 + max(0, $1.count) }
        }
    }

    /// Bounding range in take samples, or `nil` when empty.
    public var boundingRange: Range<Int>? {
        switch self {
        case let .contiguous(range):
            return range.isEmpty ? nil : range
        case let .spliced(ranges):
            let nonEmpty = ranges.filter { !$0.isEmpty }
            guard let first = nonEmpty.first, let last = nonEmpty.last else { return nil }
            let lo = nonEmpty.map(\.lowerBound).min() ?? first.lowerBound
            let hi = nonEmpty.map(\.upperBound).max() ?? last.upperBound
            return lo..<hi
        }
    }
}

/// Pure timeline aligning 25 Hz (40 ms) camera pictures with Voice 5.1's 80 ms
/// encoder steps across:
/// - Separate camera and microphone clocks (origin offset, hardware latency,
///   late microphone start, and crystal clock drift between anchors).
/// - Late camera startup (leading steps stay strictly unseen).
/// - Dropped pictures, low-fps cameras, and absent faces (single-assignment
///   half-open 40 ms slots; unseen slots stay zero, never duplicated/frozen).
/// - Omitted hands-free pauses (`CapturePauseGate`: pictures during the pause
///   are discarded, the synthetic silence seam stays strictly unseen, and
///   post-resume pictures realign to resumed audio samples).
/// - Takes cut into pieces (streamed segments, tails, retries, >30 s chunks,
///   speculative readings, live-words looks).
/// - Shortened-pause second listens (`ThinkingPauses` / `PauseListener` spliced
///   buffers mapped back to exact original take steps).
///
/// Zero I/O, zero clocks of its own, zero locks.
public struct EyesTakeTimeline: Sendable, Equatable {
    public static let defaultSampleRate = 16_000
    public static let targetFPS = 25.0
    public static let stepDurationSeconds = 0.080
    public static let pictureDurationSeconds = 0.040
    public static let picturesPerStep = 2
    public static let pixelsPerPicture = LipCutFrame.eyesPixelsPerCrop  // 88 * 88 = 7,744
    /// Upper bound on 25 Hz picture slots (20 hours at 25 fps). Memory stays
    /// strictly bounded in `LiveEyesTakeHints` via rolling epochs and a fixed-size
    /// early history ring, so long (20+ minute) takes never stop aligning or grow RAM.
    public static let maxPictureSlots = 1_800_000

    /// One continuous active speaking span in the take's audio buffer.
    /// Gaps between spans represent hands-free pauses omitted by `CapturePauseGate`
    /// (both the omitted real-time interval and any synthetic silence seam).
    public struct AudioSpan: Sendable, Equatable {
        /// Take audio sample range `[lowerBound ..< upperBound)`.
        /// `upperBound == Int.max` means the span is still open while speaking.
        public var sampleRange: Range<Int>
        /// Microphone-clock monotonic timestamp (seconds) of `sampleRange.lowerBound`.
        public var startTime: Double
        /// Optional calibrated microphone-clock timestamp (seconds) of
        /// `sampleRange.upperBound` when crystal drift is measured. When `nil`,
        /// elapsed time advances at exact `sampleRate`.
        public var endTime: Double?

        public init(sampleRange: Range<Int>, startTime: Double, endTime: Double? = nil) {
            self.sampleRange = sampleRange
            self.startTime = startTime
            self.endTime = endTime
        }
    }

    /// How each 80 ms encoder step of an audio stretch maps to the take's 80 ms
    /// hint table.
    public enum StepMapping: Sendable, Equatable {
        /// Contiguous slice starting at `baseStep` in the take's hint table
        /// (passed directly to `ore_session_set_hints_offset` with zero copy).
        case offset(baseStep: Int, stepCount: Int)
        /// Per-step source index in the take's hint table (`nil` = unseen zero).
        case gathered([Int?])

        public var stepCount: Int {
            switch self {
            case let .offset(_, count): return count
            case let .gathered(steps): return steps.count
            }
        }
    }

    public let sampleRate: Int
    /// Additive offset translating camera timestamps onto the microphone clock:
    /// `t_mic = t_cam + cameraClockOffset`.
    public var cameraClockOffset: Double
    /// Active speaking spans, ordered by strictly increasing `sampleRange` and `startTime`.
    public private(set) var spans: [AudioSpan]

    /// Audio samples per 40 ms picture slot (`640` at 16 kHz).
    public var samplesPerPicture: Int { max(1, sampleRate / 25) }
    /// Audio samples per 80 ms encoder step (`1,280` at 16 kHz).
    public var samplesPerStep: Int { max(1, (sampleRate * 2) / 25) }

    public init(
        audioStartTime: Double,
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate,
        cameraClockOffset: Double = 0,
        totalSamples: Int? = nil,
        audioEndTime: Double? = nil
    ) {
        self.sampleRate = max(1, sampleRate)
        self.cameraClockOffset = cameraClockOffset.isFinite ? cameraClockOffset : 0
        let upper = totalSamples.map { max(0, $0) } ?? Int.max
        let validEnd = (audioEndTime.map { $0.isFinite && $0 > audioStartTime } ?? false) ? audioEndTime : nil
        self.spans = [
            AudioSpan(
                sampleRange: 0..<upper,
                startTime: audioStartTime,
                endTime: upper < Int.max ? validEnd : nil
            )
        ]
    }

    public init(
        spans: [AudioSpan],
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate,
        cameraClockOffset: Double = 0
    ) {
        self.sampleRate = max(1, sampleRate)
        self.cameraClockOffset = cameraClockOffset.isFinite ? cameraClockOffset : 0
        self.spans = spans
    }

    /// Microphone-clock start time of audio sample 0.
    public var audioStartTime: Double { spans.first?.startTime ?? 0 }

    /// Updates sample 0's anchor (for example, when the first audio callback
    /// arrives after key-down). Returns the integer 80 ms step shift between the
    /// old origin and the new origin (`new - old`), useful when pictures were
    /// already streamed on the key-down grid.
    @discardableResult
    public mutating func reanchorAudioStart(to newAudioStart: Double) -> Int {
        guard newAudioStart.isFinite, !spans.isEmpty else { return 0 }
        let oldStart = spans[0].startTime
        let delta = newAudioStart - oldStart
        spans[0].startTime = newAudioStart
        return Self.nearestStepDelta(seconds: delta)
    }

    /// Nearest integer 80 ms step shift for a time delta in seconds.
    public static func nearestStepDelta(seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int((seconds / stepDurationSeconds).rounded())
    }

    /// Records a hands-free pause left out of the audio stream (`CapturePauseGate`).
    ///
    /// - Parameters:
    ///   - pauseSample: number of committed audio samples before the pause began.
    ///   - seamSamples: synthetic silence samples admitted at the start of the pause
    ///     (`6,400` = 400 ms in `MicrophoneCapture`). Those samples have NO active
    ///     span and stay strictly unseen.
    ///   - pauseStartTime: microphone-clock time when pause began.
    ///   - resumeTime: microphone-clock time when recording resumed (`>= pauseStartTime`).
    public mutating func recordOmittedPause(
        atSample pauseSample: Int,
        seamSamples: Int,
        pauseStartTime: Double,
        resumeTime: Double
    ) {
        guard pauseSample >= 0,
              seamSamples >= 0,
              pauseStartTime.isFinite,
              resumeTime.isFinite,
              resumeTime >= pauseStartTime,
              let lastIndex = spans.indices.last else {
            return
        }
        var current = spans[lastIndex]
        let clampedPause = max(current.sampleRange.lowerBound, pauseSample)
        let originalUpper = current.sampleRange.upperBound
        let resumedLower = clampedPause + seamSamples

        if clampedPause > current.sampleRange.lowerBound {
            current.sampleRange = current.sampleRange.lowerBound..<clampedPause
            current.endTime = pauseStartTime > current.startTime ? pauseStartTime : nil
            spans[lastIndex] = current
        } else {
            // Pause occurred before any audio arrived in the current span.
            spans.remove(at: lastIndex)
        }

        let nextUpper = originalUpper == Int.max ? Int.max : max(resumedLower, originalUpper)
        spans.append(AudioSpan(
            sampleRange: resumedLower..<nextUpper,
            startTime: resumeTime,
            endTime: nil
        ))
    }

    /// Closes the trailing open span at the final recorded sample count and
    /// optional measured end timestamp (for crystal drift calibration).
    public mutating func seal(totalSamples: Int, endTime: Double? = nil) {
        guard totalSamples >= 0, let lastIndex = spans.indices.last else { return }
        let lo = min(spans[lastIndex].sampleRange.lowerBound, totalSamples)
        spans[lastIndex].sampleRange = lo..<totalSamples
        if let endTime, endTime.isFinite, endTime > spans[lastIndex].startTime {
            let expected = Double(totalSamples - lo) / Double(sampleRate)
            let actual = endTime - spans[lastIndex].startTime
            // Only treat endTime as a drift calibration when it plausibly spans
            // the recorded audio (guards against synthetic test clocks).
            if expected > 0, actual >= expected * 0.5, actual <= expected * 2.0 {
                spans[lastIndex].endTime = endTime
            }
        }
    }

    /// Nearest 80 ms encoder step for an audio sample offset (matches `ore.c`
    /// `llround(offset_ms / enc_frame_ms)`).
    public func stepIndex(forSample sample: Int) -> Int {
        guard sample > 0 else { return 0 }
        let step = samplesPerStep
        return (sample + step / 2) / step
    }

    /// Number of 80 ms encoder steps needed to cover `sampleCount` audio samples.
    public func stepCount(forSampleCount sampleCount: Int) -> Int {
        guard sampleCount > 0 else { return 0 }
        let step = samplesPerStep
        return (sampleCount + step - 1) / step
    }

    /// Number of 25 Hz (40 ms) picture slots covering `sampleCount` audio samples.
    public func pictureSlotCount(forSampleCount sampleCount: Int) -> Int {
        guard sampleCount > 0 else { return 0 }
        let pic = samplesPerPicture
        return min((sampleCount + pic - 1) / pic, Self.maxPictureSlots)
    }

    /// Whether `sample` lies inside an active speaking span (not inside a
    /// synthetic hands-free pause seam or outside the take).
    public func isSampleActive(_ sample: Int) -> Bool {
        guard sample >= 0 else { return false }
        return spans.contains { $0.sampleRange.contains(sample) }
    }

    /// Maps a camera-clock timestamp to its 25 Hz (40 ms) picture slot and
    /// distance (seconds) from that slot's nominal center, or `nil` if the
    /// picture falls before the take, inside an omitted hands-free pause, inside
    /// a synthetic silence seam, or past the end of the take.
    public func pictureSlot(forCameraTime cameraTime: Double) -> (slot: Int, distanceSeconds: Double)? {
        guard cameraTime.isFinite else { return nil }
        let tMic = cameraTime + cameraClockOffset
        let picSamples = Double(samplesPerPicture)
        let halfSlotSeconds = 0.5 / Self.targetFPS

        for (index, span) in spans.enumerated() {
            guard !span.sampleRange.isEmpty else { continue }
            let spanStart = span.startTime
            let isOpen = span.sampleRange.upperBound == Int.max
            let rate: Double
            let spanEnd: Double
            if isOpen {
                rate = Double(sampleRate)
                spanEnd = .infinity
            } else if let et = span.endTime, et > spanStart {
                spanEnd = et
                rate = Double(span.sampleRange.count) / (et - spanStart)
            } else {
                rate = Double(sampleRate)
                spanEnd = spanStart + Double(span.sampleRange.count) / rate
            }
            guard rate > 0 else { continue }

            // Allow half-slot tolerance before sample 0 of the very first span
            // (a picture 10 ms before sample 0 still belongs to slot 0), but
            // never steal pictures from an omitted hands-free pause.
            let lowerTime = index == 0 ? spanStart - halfSlotSeconds : spanStart
            guard tMic >= lowerTime else {
                // Spans are time-ordered; no later span can contain an earlier time.
                return nil
            }
            guard isOpen || tMic < spanEnd else { continue }

            let samplePos = Double(span.sampleRange.lowerBound) + (tMic - spanStart) * rate
            let lowerSlot = (samplePos / picSamples).rounded(.down)
            let midpointSample = (lowerSlot + 0.5) * picSamples
            let slotDouble = samplePos >= midpointSample.nextDown ? lowerSlot + 1 : lowerSlot
            guard abs(slotDouble) < 1e9 else { return nil }
            let slot = Int(slotDouble)
            guard slot >= 0, slot < Self.maxPictureSlots else { return nil }

            // Keep slot centers strictly inside this active span so synthetic
            // pause seams remain 100% unseen.
            let slotCenterSample = slot * samplesPerPicture
            if span.sampleRange.lowerBound > 0 && slotCenterSample < span.sampleRange.lowerBound {
                return nil
            }
            if !isOpen && slotCenterSample >= span.sampleRange.upperBound {
                return nil
            }

            let distanceSamples = abs(samplePos - Double(slotCenterSample))
            return (slot: slot, distanceSeconds: distanceSamples / rate)
        }
        return nil
    }

    /// Maps an audio stretch (contiguous piece or spliced second listen) onto
    /// the take's 80 ms encoder steps.
    public func stepMapping(for stretch: EyesStretchMap) -> StepMapping {
        switch stretch {
        case let .contiguous(range):
            guard !range.isEmpty, range.lowerBound >= 0 else {
                return .offset(baseStep: 0, stepCount: 0)
            }
            let base = stepIndex(forSample: range.lowerBound)
            let count = stepCount(forSampleCount: range.count)
            return .offset(baseStep: base, stepCount: count)

        case let .spliced(ranges):
            let total = stretch.sampleCount
            guard total > 0 else { return .gathered([]) }
            let count = stepCount(forSampleCount: total)
            let step = samplesPerStep
            let halfStep = step / 2
            var sourceSteps = [Int?](repeating: nil, count: count)

            // Walk ranges in order with a running cursor: O(steps + ranges).
            var segIndex = 0
            var segListenStart = 0
            while segIndex < ranges.count && ranges[segIndex].isEmpty { segIndex += 1 }

            for j in 0..<count {
                let listenMid = min(j * step + halfStep, total - 1)
                while segIndex < ranges.count && listenMid >= segListenStart + ranges[segIndex].count {
                    segListenStart += ranges[segIndex].count
                    segIndex += 1
                    while segIndex < ranges.count && ranges[segIndex].isEmpty { segIndex += 1 }
                }
                guard segIndex < ranges.count else { break }
                let seg = ranges[segIndex]
                let delta = listenMid - segListenStart
                let origSample = seg.lowerBound + delta
                if origSample >= 0, isSampleActive(origSample) {
                    sourceSteps[j] = stepIndex(forSample: origSample)
                }
            }
            return .gathered(sourceSteps)
        }
    }
}

/// Offline batch alignment of compact camera pictures onto `EyesTakeTimeline`'s
/// 25 Hz (40 ms) picture grid and 80 ms encoder steps.
public struct EyesAlignedPictures: Sendable, Equatable {
    /// Number of 25 Hz picture slots (`0 ... EyesTakeTimeline.maxPictureSlots`).
    public let slotCount: Int
    /// Contiguous `[slotCount * 7744]` 88 x 88 greyscale pixels (unseen slots are all zeros).
    public let pixels: [UInt8]
    /// Per-slot seen flags (`count == slotCount`, `0` = unseen, `1` = seen).
    public let seen: [UInt8]
    /// Per-80 ms-step seen flags (`count == (slotCount + 1) / 2`).
    /// `stepSeen[s]` is `true` iff picture `2*s` or `2*s + 1` was seen (SPEC.md rule 5).
    public let stepSeen: [Bool]

    public var stepCount: Int { stepSeen.count }
    public var seenPictureCount: Int { seen.reduce(0) { $0 + ($1 != 0 ? 1 : 0) } }
    public var seenStepCount: Int { stepSeen.reduce(0) { $0 + ($1 ? 1 : 0) } }
    public var hasAnySeenPicture: Bool { seen.contains(1) }

    /// Aligns `cuts` onto `timeline` covering `sampleCount` audio samples.
    ///
    /// Rules:
    /// - Single-assignment half-open 40 ms slots (never duplicates a picture across slots).
    /// - Closer picture wins a contested slot; equal distance keeps the first.
    /// - A closer unseen picture clears the slot rather than freezing a face.
    /// - Unseen slots and hands-free pause seams stay zeroed with `seen == 0`.
    public static func align(
        cuts: [LipCutFrame],
        timeline: EyesTakeTimeline,
        sampleCount: Int,
        steadyFace: EyesSteadyFaceGuard.Parameters? = nil,
        freshness: EyesFreshnessGuard.Parameters? = nil
    ) -> EyesAlignedPictures {
        let slots = timeline.pictureSlotCount(forSampleCount: sampleCount)
        guard slots > 0 else {
            return EyesAlignedPictures(slotCount: 0, pixels: [], seen: [], stepSeen: [])
        }
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var pixels = [UInt8](repeating: 0, count: slots * pxPerPic)
        var seen = [UInt8](repeating: 0, count: slots)
        var bestDistance = [Double](repeating: .infinity, count: slots)
        var steadyGuard = steadyFace.map { EyesSteadyFaceGuard(parameters: $0) }

        for cut in cuts where cut.isValid {
            let effectiveCut: LipCutFrame
            if var guardState = steadyGuard {
                let isSteady = guardState.ingest(
                    timestamp: cut.timestampSeconds,
                    faceSeen: cut.faceSeen,
                    observation: cut.faceObservation
                )
                steadyGuard = guardState
                effectiveCut = isSteady ? cut : .unseen(at: cut.timestampSeconds)
            } else {
                effectiveCut = cut
            }
            guard let mapped = timeline.pictureSlot(forCameraTime: effectiveCut.timestampSeconds),
                  mapped.slot < slots,
                  mapped.distanceSeconds < bestDistance[mapped.slot] else {
                continue
            }
            bestDistance[mapped.slot] = mapped.distanceSeconds
            let offset = mapped.slot * pxPerPic
            if effectiveCut.hasEyesPicture, effectiveCut.copyEyesPixels(into: &pixels, at: offset) {
                seen[mapped.slot] = 1
            } else {
                pixels.replaceSubrange(offset..<(offset + pxPerPic), with: repeatElement(UInt8(0), count: pxPerPic))
                seen[mapped.slot] = 0
            }
        }

        if let freshness {
            let filtered = EyesFreshnessGuard.apply(pixels: pixels, seen: seen, parameters: freshness)
            pixels = filtered.pixels
            seen = filtered.seen
        }

        let steps = (slots + 1) / 2
        var stepSeen = [Bool](repeating: false, count: steps)
        for s in 0..<steps {
            let p0 = seen[2 * s] != 0
            let p1 = (2 * s + 1 < slots) && (seen[2 * s + 1] != 0)
            stepSeen[s] = p0 || p1
        }
        return EyesAlignedPictures(slotCount: slots, pixels: pixels, seen: seen, stepSeen: stepSeen)
    }
}

/// Pure online incremental slot feeder matching `EyesAlignedPictures.align`
/// slot-for-slot while the dictation key is held.
///
/// Holds at most one settling slot (`pending`) so that a nearer camera picture
/// in the same 40 ms bin replaces a farther one before the slot is handed to
/// `ore_eyes_feed`. Emits exact unseen zero gaps for late camera starts, dropped
/// pictures, and hands-free pause seams.
public struct EyesLiveSlotBuffer: Sendable {
    public struct Batch: Sendable, Equatable {
        /// First 25 Hz slot index represented by this batch.
        public let firstSlot: Int
        /// Number of 25 Hz slots in this batch (`pixels.count == count * 7744`, `seen.count == count`).
        public let count: Int
        public let pixels: [UInt8]
        public let seen: [UInt8]
    }

    private struct PendingSlot: Sendable {
        let slot: Int
        let distance: Double
        let cut: LipCutFrame
    }

    public private(set) var timeline: EyesTakeTimeline
    /// Next 25 Hz slot index that has not yet been emitted to `ore_eyes_feed`.
    public private(set) var emittedSlotCount: Int = 0
    /// Whether any seen picture has ever been emitted or staged.
    public private(set) var hasAnySeenPicture: Bool = false
    /// When `true`, if the very first seen picture arrives after a long leading
    /// unseen stretch (`>= 64` slots), jump `emittedSlotCount` to the even slot
    /// at that picture instead of allocating a giant leading zero batch.
    public let compactLeadingUnseen: Bool
    private var pending: PendingSlot?

    public init(timeline: EyesTakeTimeline, compactLeadingUnseen: Bool = false) {
        self.timeline = timeline
        self.compactLeadingUnseen = compactLeadingUnseen
    }

    /// Updates the timeline (e.g. recording a hands-free pause or re-anchoring
    /// before the first picture is emitted).
    public mutating func updateTimeline(_ mutate: (inout EyesTakeTimeline) -> Void) {
        mutate(&timeline)
    }

    /// Ingests one compact camera cut in non-decreasing timestamp order.
    /// Returns a contiguous batch of settled slots ready for `ore_eyes_feed`, or
    /// `nil` if the current slot is still settling or no seen picture has arrived yet.
    public mutating func ingest(_ cut: LipCutFrame) -> Batch? {
        guard cut.isValid, let mapped = timeline.pictureSlot(forCameraTime: cut.timestampSeconds) else {
            return nil
        }
        let candidate = PendingSlot(slot: mapped.slot, distance: mapped.distanceSeconds, cut: cut)
        guard candidate.slot >= emittedSlotCount else {
            // Out-of-order picture for an already-emitted slot; ignore safely.
            return nil
        }
        guard let current = pending else {
            pending = candidate
            if candidate.cut.hasEyesPicture { hasAnySeenPicture = true }
            return nil
        }
        if candidate.slot == current.slot {
            if candidate.distance < current.distance {
                pending = candidate
                if candidate.cut.hasEyesPicture { hasAnySeenPicture = true }
            }
            return nil
        }
        guard candidate.slot > current.slot else {
            return nil
        }
        // `candidate` moved into a later slot, so `current` is permanently settled.
        pending = candidate
        if candidate.cut.hasEyesPicture { hasAnySeenPicture = true }
        return emitSettled(current)
    }

    /// Flushes the final pending slot and optional trailing unseen slots up to
    /// `targetSlotCount` (e.g. `timeline.pictureSlotCount(forSampleCount:)` at key release).
    /// Returns `nil` if nothing needs to be emitted (or if no seen picture ever arrived).
    public mutating func flush(upToSlotCount targetSlotCount: Int? = nil) -> Batch? {
        let clampedTarget = targetSlotCount.map { min(max(0, $0), EyesTakeTimeline.maxPictureSlots) }
        var settled = pending
        pending = nil
        if let s = settled, let cap = clampedTarget, s.slot >= cap {
            settled = nil
        }
        guard hasAnySeenPicture || emittedSlotCount > 0 else { return nil }

        let targetEnd: Int
        if let cap = clampedTarget {
            targetEnd = max(emittedSlotCount, cap)
        } else if let s = settled {
            targetEnd = max(emittedSlotCount, s.slot + 1)
        } else {
            return nil
        }
        guard targetEnd > emittedSlotCount else { return nil }

        if compactLeadingUnseen, emittedSlotCount == 0, let s = settled, s.slot >= 64 {
            emittedSlotCount = s.slot & ~1
        }
        let start = emittedSlotCount
        // Never allocate a runaway multi-minute all-zero gap in a single batch.
        if compactLeadingUnseen, let s = settled, s.slot - start > EyesHintsPolicy.liveRolloverPictures {
            let jumped = s.slot & ~1
            emittedSlotCount = jumped
        }
        let effectiveStart = emittedSlotCount
        let count = targetEnd - effectiveStart
        guard count > 0 else { return nil }
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var pixels = [UInt8](repeating: 0, count: count * pxPerPic)
        var seen = [UInt8](repeating: 0, count: count)
        if let s = settled, s.slot >= effectiveStart, s.slot < targetEnd {
            let local = s.slot - effectiveStart
            if s.cut.hasEyesPicture, s.cut.copyEyesPixels(into: &pixels, at: local * pxPerPic) {
                seen[local] = 1
            }
        }
        emittedSlotCount = targetEnd
        return Batch(firstSlot: effectiveStart, count: count, pixels: pixels, seen: seen)
    }

    private mutating func emitSettled(_ settled: PendingSlot) -> Batch? {
        // Stay completely idle (zero allocations, zero engine calls) until the
        // first seen picture arrives so a face-free take never touches Eyes.
        guard hasAnySeenPicture || emittedSlotCount > 0 else { return nil }
        guard settled.slot >= emittedSlotCount else { return nil }
        if compactLeadingUnseen {
            if emittedSlotCount == 0, settled.slot >= 64 {
                emittedSlotCount = settled.slot & ~1
            } else if settled.slot - emittedSlotCount > EyesHintsPolicy.liveRolloverPictures {
                emittedSlotCount = settled.slot & ~1
            }
        }
        let start = emittedSlotCount
        let end = settled.slot + 1
        let count = end - start
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        var pixels = [UInt8](repeating: 0, count: count * pxPerPic)
        var seen = [UInt8](repeating: 0, count: count)
        let local = settled.slot - start
        if settled.cut.hasEyesPicture, settled.cut.copyEyesPixels(into: &pixels, at: local * pxPerPic) {
            seen[local] = 1
        }
        emittedSlotCount = end
        return Batch(firstSlot: start, count: count, pixels: pixels, seen: seen)
    }
}

/// Pure helper that slices or gathers 80 ms hint vectors `[totalSteps * dim]`
/// for any `EyesTakeTimeline.StepMapping`.
public enum EyesHintGather {
    /// Checks whether any step in `[stepOffset ..< stepOffset + stepCount)` has a
    /// non-zero float inside `values` (`[totalSteps * dimension]`).
    public static func hasNonZero(
        in values: [Float],
        totalSteps: Int,
        dimension: Int,
        stepOffset: Int,
        stepCount: Int
    ) -> Bool {
        guard dimension > 0, totalSteps > 0, stepCount > 0, values.count == totalSteps * dimension else {
            return false
        }
        let lo = max(0, stepOffset)
        let hi = min(totalSteps, stepOffset + stepCount)
        guard lo < hi else { return false }
        let start = lo * dimension
        let end = hi * dimension
        for i in start..<end where values[i] != 0 {
            return true
        }
        return false
    }

    /// Gathers a compact `[sourceSteps.count * dimension]` hint array for a
    /// spliced second listen, filling `nil` or out-of-range steps with exact zeros.
    public static func gather(
        from values: [Float],
        totalSteps: Int,
        dimension: Int,
        sourceSteps: [Int?]
    ) -> (values: [Float], hasNonZero: Bool) {
        guard dimension > 0, !sourceSteps.isEmpty, values.count == totalSteps * dimension else {
            return ([], false)
        }
        var out = [Float](repeating: 0, count: sourceSteps.count * dimension)
        var anyNonZero = false
        for (dstStep, maybeSrc) in sourceSteps.enumerated() {
            guard let srcStep = maybeSrc, srcStep >= 0, srcStep < totalSteps else { continue }
            let srcStart = srcStep * dimension
            let dstStart = dstStep * dimension
            var rowNonZero = false
            for d in 0..<dimension {
                let v = values[srcStart + d]
                if v != 0 { rowNonZero = true }
                out[dstStart + d] = v
            }
            if rowNonZero { anyNonZero = true }
        }
        return (anyNonZero ? out : [], anyNonZero)
    }
}
