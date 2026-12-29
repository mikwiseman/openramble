import Foundation

/// Compact single-frame face geometry passed from `OreMouthFinder` / Vision
/// so `EyesSteadyFaceGuard` can detect multiple faces, position jumps, sudden
/// size changes, and absences without retaining raw images.
public struct EyesFaceObservation: Sendable, Equatable {
    /// Total faces detected in this camera frame (`0` = none, `1` = single, `>= 2` = crowd/stranger).
    public let faceCount: Int
    /// Horizontal mouth/face center in upright source pixels.
    public let centerX: Double
    /// Vertical mouth/face center in upright source pixels.
    public let centerY: Double
    /// Characteristic face/mouth box size in upright source pixels (`> 0`).
    public let size: Double
    /// The size of the largest other face in the picture, measured like `size`. Nil where
    /// nobody measured one.
    public let nextSize: Double?

    public init(faceCount: Int, centerX: Double, centerY: Double, size: Double, nextSize: Double? = nil) {
        self.faceCount = max(0, faceCount)
        self.centerX = centerX.isFinite ? centerX : 0
        self.centerY = centerY.isFinite ? centerY : 0
        self.size = size.isFinite && size > 0 ? size : 0
        self.nextSize = nextSize
    }

    public var isSingleValidFace: Bool {
        faceCount == 1 && size > 1e-3 && centerX.isFinite && centerY.isFinite
    }
}

/// Pure freshness guard catching frozen, stalled, covered, or virtual-still
/// camera streams while preserving real silent listening faces.
///
/// Calibrated on 81 real AMI meeting films (`films/`, 8 silent listening `L`
/// films = 498 seen 80 ms steps, 73 speaking films = 3,343 seen 80 ms steps):
/// - Stillest 0.40 s window across all silent listening films had anchor-max
///   MAE = `3.76` grey levels (speaking min = `2.79`). Real uncompressed
///   webcams carry even more shot noise.
/// - Exact repeats (`0.00`), `+-1` LSB virtual-camera dither (`0.67`), and
///   covered-lens frames (`0.67`) all stay `<= 1.0` grey levels.
/// - Once a run of unchanged frames reaches `frozenDurationSeconds` (`0.40 s`),
///   the guard marks the run frozen AND returns `retroactivelyClearRange`
///   starting at the very first frozen picture so unused steps are erased as unseen.
public struct EyesFreshnessGuard: Sendable, Equatable {
    public struct Parameters: Sendable, Equatable {
        /// Maximum mean absolute pixel difference (`0...255` grey levels) from
        /// the run's first picture for a frame to count as "same or nearly the same".
        public let maxFrozenMeanAbsDiff: Double
        /// Duration of unchanged pictures before declaring the stream frozen (`0.40 s`).
        public let frozenDurationSeconds: Double
        /// Grid frame rate (`25.0` fps -> 40 ms slots).
        public let fps: Double
        /// Maximum consecutive unseen 25 Hz gap duration (`0.24 s` = `6` slots)
        /// bridged without resetting the freshness anchor, so 15 fps or dim-light
        /// 10 fps webcams (which naturally leave 1–2 unseen slots between frames)
        /// still detect frozen stretches and repeated pictures.
        public let maxUnseenBridgeSeconds: Double
        /// When `true` (default), a bit-exact duplicate of the previous picture
        /// (`MAE == 0.0`) is immediately treated as NOT a new picture (`isSeen == false`)
        /// while keeping the freeze anchor alive for retroactive freeze clearing.
        public let suppressExactRepeats: Bool

        /// Minimum consecutive unchanged 40 ms intervals (`10` intervals = `0.40 s`).
        public var frozenRunIntervals: Int {
            max(1, Int((frozenDurationSeconds * fps).rounded()))
        }

        public var maxUnseenBridgeSlots: Int {
            max(0, Int((maxUnseenBridgeSeconds * fps).rounded()))
        }

        public static let `default` = Parameters()

        public init(
            maxFrozenMeanAbsDiff: Double = 1.0,
            frozenDurationSeconds: Double = 0.40,
            fps: Double = EyesTakeTimeline.targetFPS,
            maxUnseenBridgeSeconds: Double = 0.24,
            suppressExactRepeats: Bool = true
        ) {
            self.maxFrozenMeanAbsDiff = max(0, maxFrozenMeanAbsDiff)
            self.frozenDurationSeconds = max(0.04, frozenDurationSeconds)
            self.fps = max(1.0, fps)
            self.maxUnseenBridgeSeconds = max(0, maxUnseenBridgeSeconds)
            self.suppressExactRepeats = suppressExactRepeats
        }
    }

    public struct StepResult: Sendable, Equatable {
        /// Effective `seen` flag for this slot (`false` once frozen).
        public let isSeen: Bool
        /// True whenever the stream is currently frozen.
        public let isFrozen: Bool
        /// Non-nil on the exact slot where a freeze crosses `frozenRunIntervals`:
        /// covers `[firstFrozenSlot ..< currentSlot]` (already-emitted frozen
        /// slots that should be cleared retroactively if not yet used).
        public let retroactivelyClearRange: Range<Int>?
    }

    public let parameters: Parameters
    private var anchorSlot: Int?
    private var lastSeenSlot: Int?
    private var anchorPixels: [UInt8] = []
    public private(set) var isFrozen: Bool = false

    public init(parameters: Parameters = .default) {
        self.parameters = parameters
    }

    public mutating func reset() {
        anchorSlot = nil
        lastSeenSlot = nil
        anchorPixels = []
        isFrozen = false
    }

    /// Mean absolute difference (`0...255` grey levels) between two equal-length
    /// `88 x 88` mouth pictures.
    public static func meanAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = a.count
        guard count > 0, count == b.count else { return .infinity }
        var sum: Int = 0
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                guard let ab = ap.baseAddress, let bb = bp.baseAddress else { return }
                if memcmp(ab, bb, count) == 0 { return }
                let vecEnd = count & ~15
                var acc = SIMD16<UInt32>.zero
                var i = 0
                let ra = UnsafeRawPointer(ab)
                let rb = UnsafeRawPointer(bb)
                while i < vecEnd {
                    let va = ra.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    let vb = rb.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    let diff = pointwiseMax(va, vb) &- pointwiseMin(va, vb)
                    acc &+= SIMD16<UInt32>(truncatingIfNeeded: diff)
                    i &+= 16
                }
                sum = Int(acc.wrappedSum())
                while i < count {
                    let d = Int(ab[i]) &- Int(bb[i])
                    sum &+= d < 0 ? -d : d
                    i &+= 1
                }
            }
        }
        return Double(sum) / Double(count)
    }

    /// Evaluates one 25 Hz slot in strictly increasing `slot` order.
    public mutating func ingest(slot: Int, pixels: [UInt8], seen: Bool) -> StepResult {
        guard seen, pixels.count == EyesTakeTimeline.pixelsPerPicture else {
            // Short low-fps gaps (e.g. 15 fps leaves 1 unseen 40 ms slot every
            // 2–3 slots) must NOT reset the freeze anchor, otherwise a frozen
            // 15 fps camera could never be detected! Reset only on true absence.
            if let last = lastSeenSlot, slot - last > parameters.maxUnseenBridgeSlots {
                reset()
            } else if lastSeenSlot == nil {
                reset()
            }
            return StepResult(isSeen: false, isFrozen: false, retroactivelyClearRange: nil)
        }
        if let last = lastSeenSlot, slot - last > parameters.maxUnseenBridgeSlots + 1 {
            reset()
        }
        lastSeenSlot = slot

        guard let anchor = anchorSlot, !anchorPixels.isEmpty else {
            anchorSlot = slot
            anchorPixels = pixels
            isFrozen = false
            return StepResult(isSeen: true, isFrozen: false, retroactivelyClearRange: nil)
        }
        let mad = Self.meanAbsDiff(pixels, anchorPixels)
        if mad <= parameters.maxFrozenMeanAbsDiff {
            if isFrozen {
                return StepResult(isSeen: false, isFrozen: true, retroactivelyClearRange: nil)
            }
            if slot - anchor >= parameters.frozenRunIntervals {
                isFrozen = true
                return StepResult(
                    isSeen: false,
                    isFrozen: true,
                    retroactivelyClearRange: anchor..<slot
                )
            }
            // A bit-exact repeated picture (`mad == 0.0`) is NOT a new picture
            // (e.g. a 15 fps webcam padded to 30 fps by repeating frames).
            // Reject it immediately while keeping `anchor` alive so a sustained
            // freeze still clears `anchor` retroactively at `0.40 s`.
            if parameters.suppressExactRepeats && mad == 0.0 {
                return StepResult(isSeen: false, isFrozen: false, retroactivelyClearRange: nil)
            }
            return StepResult(isSeen: true, isFrozen: false, retroactivelyClearRange: nil)
        }
        // Genuinely fresh picture arrived: advance anchor and resume seen immediately.
        anchorSlot = slot
        anchorPixels = pixels
        isFrozen = false
        return StepResult(isSeen: true, isFrozen: false, retroactivelyClearRange: nil)
    }

    /// Offline batch filter matching `ingest` slot-for-slot, clearing every frozen
    /// run from its very first frozen picture on.
    public static func apply(
        pixels: [UInt8],
        seen: [UInt8],
        parameters: Parameters = .default
    ) -> (pixels: [UInt8], seen: [UInt8], frozenSlotsCleared: Int, firstDetectedSlot: Int?) {
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        let slots = seen.count
        guard slots > 0, pixels.count == slots * pxPerPic else {
            return (pixels, seen, 0, nil)
        }
        var outPx = pixels
        var outSeen = seen
        var guardState = EyesFreshnessGuard(parameters: parameters)
        var cleared = 0
        var firstDetected: Int?
        var slice = [UInt8](repeating: 0, count: pxPerPic)

        for s in 0..<slots {
            let isSeen = seen[s] != 0
            if isSeen {
                let start = s * pxPerPic
                slice.replaceSubrange(0..<pxPerPic, with: pixels[start..<(start + pxPerPic)])
            }
            let res = guardState.ingest(slot: s, pixels: isSeen ? slice : [], seen: isSeen)
            if let retro = res.retroactivelyClearRange {
                if firstDetected == nil { firstDetected = s }
                for k in max(0, retro.lowerBound)..<min(slots, retro.upperBound) where outSeen[k] != 0 {
                    outSeen[k] = 0
                    outPx.replaceSubrange((k * pxPerPic)..<((k + 1) * pxPerPic), with: repeatElement(UInt8(0), count: pxPerPic))
                    cleared += 1
                }
            }
            if isSeen && !res.isSeen {
                outSeen[s] = 0
                outPx.replaceSubrange((s * pxPerPic)..<((s + 1) * pxPerPic), with: repeatElement(UInt8(0), count: pxPerPic))
                cleared += 1
            }
        }
        return (outPx, outSeen, cleared, firstDetected)
    }
}

/// Pure single-steady-face guard keeping stranger walk-bys, multi-face crowds,
/// sudden face jumps/scale switches, and post-absence flickers out of Eyes.
///
/// Rules:
/// - Starting cleanly with one valid face is accepted immediately.
/// - More than one face (`faceCount > 1`), a center jump exceeding
///   `maxJumpFraction * referenceSize`, a sudden size ratio exceeding
///   `maxSizeChangeRatio`, or an absence (`!faceSeen` or a gap exceeding
///   `maxAbsenceGapSeconds`) marks frames unseen until `steadySettleFrames`
///   consecutive steady single-face frames have been observed.
/// - `Parameters.asCounted` (what a take uses): an absence alone asks for nothing.
public struct EyesSteadyFaceGuard: Sendable, Equatable {
    public struct Parameters: Sendable, Equatable {
        /// Maximum single-frame center displacement as a fraction of face size
        /// (`0.50`, matching `LiveVisionFaceFinder`'s existing jump-reset limit).
        public let maxJumpFraction: Double
        /// Maximum single-frame scale ratio `max(s1/s2, s2/s1)` before counting
        /// as a sudden face/size switch (`1.35` = 35% instant jump).
        public let maxSizeChangeRatio: Double
        /// Timestamp gap above which a face counts as returning after an absence (`0.20 s`).
        public let maxAbsenceGapSeconds: Double
        /// Consecutive steady single-face duration required after instability (`0.32 s`).
        public let steadySettleDurationSeconds: Double
        /// Nominal frame rate (`25.0` fps -> `8` steady frames = `0.32 s`).
        public let fps: Double
        /// Whether a face that was away has to settle even where it comes back at its old place and size.
        public let settlesAfterAbsence: Bool

        public var steadySettleFrames: Int {
            max(1, Int((steadySettleDurationSeconds * fps).rounded()))
        }

        public static let `default` = Parameters()
        /// The gain of the mouth was counted with every picture that had a face in it, also the first
        /// one after a gap. Whoever comes back elsewhere, larger, smaller or with company still settles.
        public static let asCounted = Parameters(settlesAfterAbsence: false)

        public init(
            maxJumpFraction: Double = 0.50,
            maxSizeChangeRatio: Double = 1.35,
            maxAbsenceGapSeconds: Double = 0.20,
            steadySettleDurationSeconds: Double = 0.32,
            fps: Double = EyesTakeTimeline.targetFPS,
            settlesAfterAbsence: Bool = true
        ) {
            self.settlesAfterAbsence = settlesAfterAbsence
            self.maxJumpFraction = max(0.05, maxJumpFraction)
            self.maxSizeChangeRatio = max(1.05, maxSizeChangeRatio)
            self.maxAbsenceGapSeconds = max(0.04, maxAbsenceGapSeconds)
            self.steadySettleDurationSeconds = max(0.04, steadySettleDurationSeconds)
            self.fps = max(1.0, fps)
        }
    }

    public let parameters: Parameters
    private var lastObservation: EyesFaceObservation?
    private var lastTimestamp: Double?
    private var settleStartTimestamp: Double?
    private var needsSettle: Bool = false
    private var steadyRun: Int = 0

    public init(parameters: Parameters = .default) {
        self.parameters = parameters
    }

    public mutating func reset() {
        lastObservation = nil
        lastTimestamp = nil
        settleStartTimestamp = nil
        needsSettle = false
        steadyRun = 0
    }

    /// Evaluates one frame in non-decreasing timestamp order. Returns `true`
    /// only when a single steady face has held steady across elapsed TIME
    /// (independent of whether the webcam runs at 15, 24, 25, or 30 fps).
    public mutating func ingest(
        timestamp: Double,
        faceSeen: Bool,
        observation: EyesFaceObservation?
    ) -> Bool {
        guard timestamp.isFinite, faceSeen else {
            if parameters.settlesAfterAbsence || !timestamp.isFinite || (observation?.faceCount ?? 0) > 1 {
                markUnstable(newObservation: nil, timestamp: nil)
            } else {
                // Only away: where he was stays known. Who was still settling starts over.
                settleStartTimestamp = nil
                steadyRun = 0
            }
            return false
        }

        // Multiple faces or invalid zero-face observation -> unseen & must settle.
        if let obs = observation {
            guard obs.isSingleValidFace else {
                markUnstable(newObservation: nil, timestamp: nil)
                return false
            }
        }

        // Absence gap between seen frames -> unseen & must settle starting here.
        if parameters.settlesAfterAbsence || needsSettle, let prevT = lastTimestamp,
           timestamp - prevT > parameters.maxAbsenceGapSeconds {
            markUnstable(newObservation: observation, timestamp: timestamp)
            return false
        }

        // Check position jump and sudden size change against the previous steady face.
        if let obs = observation, let prev = lastObservation {
            let refSize = max(min(prev.size, obs.size), 1.0)
            let dist = hypot(obs.centerX - prev.centerX, obs.centerY - prev.centerY)
            let sizeRatio = max(obs.size / prev.size, prev.size / obs.size)
            if dist > parameters.maxJumpFraction * refSize || sizeRatio > parameters.maxSizeChangeRatio {
                // Start settling on the new candidate face from this frame (run = 1).
                markUnstable(newObservation: obs, timestamp: timestamp)
                return false
            }
        }

        lastObservation = observation
        lastTimestamp = timestamp

        if needsSettle {
            if settleStartTimestamp == nil {
                settleStartTimestamp = timestamp
            }
            steadyRun += 1
            // Span of `steadySettleFrames` at nominal `fps` (7 intervals = 0.28 s
            // at 25 fps, matching 8 frames on 25 fps, 5 frames on 15 fps, 10 frames on 30 fps).
            let requiredSpan = max(0, Double(parameters.steadySettleFrames - 1) / parameters.fps)
            let elapsed = timestamp - (settleStartTimestamp ?? timestamp)
            if steadyRun >= 2 && elapsed + 1e-6 >= requiredSpan {
                needsSettle = false
                settleStartTimestamp = nil
                return true
            }
            return false
        }
        return true
    }

    private mutating func markUnstable(newObservation: EyesFaceObservation?, timestamp: Double?) {
        needsSettle = true
        lastObservation = newObservation
        lastTimestamp = timestamp
        settleStartTimestamp = (newObservation != nil) ? timestamp : nil
        steadyRun = newObservation != nil ? 1 : 0
    }
}

/// Pure single-place coverage rule: a take (or stretch) where fewer than one
/// third (`< 1/3`) of the voiced 80 ms steps were seen is read without hints,
/// letter for letter as today.
public enum EyesCoverageRule {
    public struct Parameters: Sendable, Equatable {
        /// Exact rational minimum fraction `1 / 3` (`seenVoiced * 3 >= voiced`).
        public let minNumerator: Int
        public let minDenominator: Int
        /// Absolute 80 ms RMS floor separating voice from digital silence (`~-42 dBFS`).
        public let minVoicedRMS: Float
        /// Relative RMS floor as a share of the stretch's peak 80 ms step RMS.
        public let relativePeakFraction: Float

        public var minimumFraction: Double {
            Double(minNumerator) / Double(max(1, minDenominator))
        }

        public static let `default` = Parameters()

        public init(
            minNumerator: Int = 1,
            minDenominator: Int = 3,
            minVoicedRMS: Float = 0.008,
            relativePeakFraction: Float = 0.12
        ) {
            self.minNumerator = max(0, minNumerator)
            self.minDenominator = max(1, minDenominator)
            self.minVoicedRMS = max(0, minVoicedRMS)
            self.relativePeakFraction = max(0, min(1, relativePeakFraction))
        }
    }

    public struct Decision: Sendable, Equatable {
        public let allowsHints: Bool
        public let voicedSteps: Int
        public let seenVoicedSteps: Int
        public let coverageFraction: Double

        public init(
            allowsHints: Bool,
            voicedSteps: Int,
            seenVoicedSteps: Int,
            coverageFraction: Double
        ) {
            self.allowsHints = allowsHints
            self.voicedSteps = voicedSteps
            self.seenVoicedSteps = seenVoicedSteps
            self.coverageFraction = coverageFraction
        }
    }

    /// Computes per-80 ms-step voiced flags directly from mono 16 kHz audio samples.
    public static func voicedStepMask(
        samples: [Float],
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate,
        parameters: Parameters = .default
    ) -> [Bool] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        let stepSamples = max(1, (sampleRate * 2) / 25)  // 1,280 samples = 80 ms at 16 kHz
        let stepCount = (samples.count + stepSamples - 1) / stepSamples
        var rms = [Float](repeating: 0, count: stepCount)
        var peak: Float = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for s in 0..<stepCount {
                let lo = s * stepSamples
                let hi = min(samples.count, lo + stepSamples)
                let len = hi - lo
                guard len > 0 else { continue }
                var sumSq: Float = 0
                for i in lo..<hi {
                    let v = base[i]
                    sumSq += v * v
                }
                let r = sqrtf(sumSq / Float(len))
                rms[s] = r
                if r > peak { peak = r }
            }
        }
        return voicedStepMask(fromRMS: rms, peak: peak, parameters: parameters)
    }

    static func voicedStepMask(
        fromRMS rms: [Float],
        peak: Float,
        parameters: Parameters = .default
    ) -> [Bool] {
        guard !rms.isEmpty else { return [] }
        guard peak > 0 else { return [Bool](repeating: false, count: rms.count) }
        let threshold = max(parameters.minVoicedRMS, peak * parameters.relativePeakFraction)
        var voiced = rms.map { $0 >= threshold }
        // If a quiet whisper take sat below `minVoicedRMS` everywhere, fall back
        // to the relative peak threshold so non-silent speech steps are still counted.
        if !voiced.contains(true) {
            let quietFloor = peak * parameters.relativePeakFraction
            voiced = rms.map { $0 >= quietFloor && $0 > 0 }
        }
        return voiced
    }

    /// Evaluates whether at least `1/3` of the voiced 80 ms steps were seen.
    public static func evaluate(
        voicedSteps: [Bool],
        stepSeen: [Bool],
        parameters: Parameters = .default
    ) -> Decision {
        let total = voicedSteps.count
        guard total > 0 else {
            return Decision(allowsHints: false, voicedSteps: 0, seenVoicedSteps: 0, coverageFraction: 0)
        }
        var voicedCount = 0
        var seenVoicedCount = 0
        for s in 0..<total where voicedSteps[s] {
            voicedCount += 1
            if s < stepSeen.count, stepSeen[s] {
                seenVoicedCount += 1
            }
        }
        guard voicedCount > 0 else {
            // Completely silent buffer: fall back to overall seen coverage.
            let seenAll = (0..<min(total, stepSeen.count)).reduce(0) { $0 + (stepSeen[$1] ? 1 : 0) }
            let ok = seenAll * parameters.minDenominator >= total * parameters.minNumerator
            return Decision(
                allowsHints: ok,
                voicedSteps: 0,
                seenVoicedSteps: seenAll,
                coverageFraction: Double(seenAll) / Double(total)
            )
        }
        let ok = seenVoicedCount * parameters.minDenominator >= voicedCount * parameters.minNumerator
        return Decision(
            allowsHints: ok,
            voicedSteps: voicedCount,
            seenVoicedSteps: seenVoicedCount,
            coverageFraction: Double(seenVoicedCount) / Double(voicedCount)
        )
    }

    /// Single enforcement point: returns `hints` unchanged when at least `1/3`
    /// of the voiced 80 ms steps in `samples` carry non-zero hints, or `nil`
    /// otherwise so Voice 5.1 reads the take letter-for-letter as today.
    public static func filter(
        _ hints: EncoderHints?,
        samples: [Float],
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate,
        parameters: Parameters = .default,
        precomputedVoicedSteps: [Bool]? = nil,
        precomputedStepNonZero: [Bool]? = nil
    ) -> EncoderHints? {
        guard let hints, hints.hasNonZeroValues, hints.dimension > 0, !samples.isEmpty else {
            return nil
        }
        let voiced = precomputedVoicedSteps ?? voicedStepMask(
            samples: samples, sampleRate: sampleRate, parameters: parameters
        )
        guard !voiced.isEmpty else { return nil }
        let totalHints = hints.totalStepCount
        let dim = hints.dimension
        let stepSeen: [Bool]
        if let precomputed = precomputedStepNonZero, precomputed.count == totalHints {
            stepSeen = (0..<voiced.count).map { localStep in
                let idx = hints.stepOffset + localStep
                guard idx >= 0, idx < totalHints else { return false }
                return precomputed[idx]
            }
        } else {
            stepSeen = (0..<voiced.count).map { localStep in
                let idx = hints.stepOffset + localStep
                guard idx >= 0, idx < totalHints else { return false }
                let start = idx * dim
                let end = start + dim
                for k in start..<end where hints.values[k] != 0 {
                    return true
                }
                return false
            }
        }
        let decision = evaluate(voicedSteps: voiced, stepSeen: stepSeen, parameters: parameters)
        return decision.allowsHints ? hints : nil
    }
}

/// Incremental per-80 ms-step RMS accumulator fed during key-hold so
/// `EyesCoverageRule.voicedStepMask` is ready at key-up in O(tail) time with
/// bit-identical `Float` addition order to batch `voicedStepMask(samples:)`.
public struct EyesVoicedRMSAccumulator: Sendable {
    public let sampleRate: Int
    private let stepSamples: Int
    private var completedRMS: [Float] = []
    private var completedPeak: Float = 0
    private var currentSumSq: Float = 0
    private var currentCount: Int = 0
    public private(set) var totalSamples: Int = 0
    private var hash1: UInt64 = 0xcbf29ce484222325
    private var hash2: UInt64 = 0x9e3779b97f4a7c15

    public init(sampleRate: Int = EyesTakeTimeline.defaultSampleRate) {
        self.sampleRate = sampleRate
        self.stepSamples = sampleRate > 0 ? max(1, (sampleRate * 2) / 25) : 0
    }

    public mutating func reset() {
        completedRMS.removeAll(keepingCapacity: false)
        completedPeak = 0
        currentSumSq = 0
        currentCount = 0
        totalSamples = 0
        hash1 = 0xcbf29ce484222325
        hash2 = 0x9e3779b97f4a7c15
    }

    public mutating func append(_ chunk: [Float]) {
        guard !chunk.isEmpty, stepSamples > 0 else { return }
        chunk.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            Self.mix(base: base, count: buf.count, h1: &hash1, h2: &hash2)
            var idx = 0
            while idx < buf.count {
                let take = min(buf.count - idx, stepSamples - currentCount)
                var sq = currentSumSq
                for k in 0..<take {
                    let v = base[idx + k]
                    sq += v * v
                }
                currentSumSq = sq
                currentCount += take
                idx += take
                if currentCount == stepSamples {
                    let r = sqrtf(currentSumSq / Float(stepSamples))
                    completedRMS.append(r)
                    if r > completedPeak { completedPeak = r }
                    currentSumSq = 0
                    currentCount = 0
                }
            }
        }
        totalSamples += chunk.count
    }

    /// Returns the bit-identical voiced step mask for `samples`, using the
    /// incrementally accumulated steps whenever `samples[0..<totalSamples]`
    /// matches what was fed live (falling back cleanly to batch otherwise).
    public func voicedStepMask(
        samples: [Float],
        parameters: EyesCoverageRule.Parameters = .default
    ) -> (mask: [Bool], usedFastPath: Bool) {
        guard !samples.isEmpty, stepSamples > 0 else { return ([], false) }
        guard totalSamples > 0, samples.count >= totalSamples else {
            return (EyesCoverageRule.voicedStepMask(samples: samples, sampleRate: sampleRate, parameters: parameters), false)
        }
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x9e3779b97f4a7c15
        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                Self.mix(base: base, count: totalSamples, h1: &h1, h2: &h2)
            }
        }
        guard h1 == hash1 && h2 == hash2 else {
            return (EyesCoverageRule.voicedStepMask(samples: samples, sampleRate: sampleRate, parameters: parameters), false)
        }

        let stepCount = (samples.count + stepSamples - 1) / stepSamples
        var rms = completedRMS
        rms.reserveCapacity(stepCount)
        var peak = completedPeak
        var sq = currentSumSq
        var cnt = currentCount
        if samples.count > totalSamples {
            samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                var idx = totalSamples
                while idx < samples.count {
                    let take = min(samples.count - idx, stepSamples - cnt)
                    for k in 0..<take {
                        let v = base[idx + k]
                        sq += v * v
                    }
                    cnt += take
                    idx += take
                    if cnt == stepSamples {
                        let r = sqrtf(sq / Float(stepSamples))
                        rms.append(r)
                        if r > peak { peak = r }
                        sq = 0
                        cnt = 0
                    }
                }
            }
        }
        if cnt > 0 {
            let r = sqrtf(sq / Float(cnt))
            rms.append(r)
            if r > peak { peak = r }
        }
        return (EyesCoverageRule.voicedStepMask(fromRMS: rms, peak: peak, parameters: parameters), true)
    }

    static func sampleSignature(_ samples: [Float]) -> (UInt64, UInt64) {
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x9e3779b97f4a7c15
        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                mix(base: base, count: buf.count, h1: &h1, h2: &h2)
            }
        }
        return (h1, h2)
    }

    private static func mix(base: UnsafePointer<Float>, count: Int, h1: inout UInt64, h2: inout UInt64) {
        var a = h1
        var b = h2
        for i in 0..<count {
            let bits = UInt64(base[i].bitPattern)
            a = (a ^ bits) &* 0x100000001b3
            b = (b &+ bits &+ 0x9e3779b97f4a7c15) ^ (b >> 27)
            b = b &* 0xbf58476d1ce4e5b9
        }
        h1 = a
        h2 = b
    }
}
