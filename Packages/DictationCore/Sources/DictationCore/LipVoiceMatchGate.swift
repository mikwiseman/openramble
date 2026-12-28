import Foundation

/// Pure gate deciding whether the lips may participate in a take: only when
/// visible mouth movement matches the speech sound AND (when owner-voice
/// likeness is required or supplied) coincides with the owner's voice.
///
/// Mirrors the visibility smoothing and Voice Lock constants proven in
/// `research/camera-2026-12/macbook/mouth.py` and `RULE.md` (`smooth k = 5`,
/// 13-frame face visibility window `> 0.3`, at least half of frames visible,
/// Voice Lock likeness floor `0.30`, combined weight `20.0`, `±0.30 s` window),
/// while enforcing conjunction rather than compensation: a strong owner voice
/// cannot override a mismatched face, because somebody else's face degraded
/// lip-joined transcripts by 11% in our evaluation.
public struct LipVoiceMatchGate: Sendable, Equatable {
    public struct Parameters: Sendable, Equatable {
        /// Moving-average smoothing width on 25 Hz matcher scores (`k = 5`).
        public var smoothWindow: Int
        /// Centered face-visibility window on 25 Hz `faceSeen` flags (`13` frames).
        public var visibilityWindow: Int
        /// Minimum local fraction of seen frames inside `visibilityWindow` (`0.3`).
        public var minLocalVisibility: Double
        /// Minimum share of frames in the take that must remain visible (`0.5`).
        public var minVisibleFraction: Double
        /// Strict lower bound on smoothed mouth-to-sound matcher score (`0.0`).
        public var minMouthMatch: Double
        /// Minimum owner-voice cosine likeness (`LIKE = 0.30` in `mouth.py`).
        public var minOwnerVoiceLikeness: Double
        /// Weight pairing Voice Lock likeness with matcher score (`WEIGHT = 20.0`).
        public var voiceWeight: Double
        /// Half-width in seconds around an active mouth frame when checking
        /// co-occurring owner-voice likeness (`AROUND = 0.3` in `mouth.py`).
        public var coOccurrenceRadiusSeconds: Double

        public static let `default` = Parameters()

        public init(
            smoothWindow: Int = 5,
            visibilityWindow: Int = 13,
            minLocalVisibility: Double = 0.3,
            minVisibleFraction: Double = 0.5,
            minMouthMatch: Double = 0.0,
            minOwnerVoiceLikeness: Double = 0.30,
            voiceWeight: Double = 20.0,
            coOccurrenceRadiusSeconds: Double = 0.30
        ) {
            self.smoothWindow = smoothWindow
            self.visibilityWindow = visibilityWindow
            self.minLocalVisibility = minLocalVisibility
            self.minVisibleFraction = minVisibleFraction
            self.minMouthMatch = minMouthMatch
            self.minOwnerVoiceLikeness = minOwnerVoiceLikeness
            self.voiceWeight = voiceWeight
            self.coOccurrenceRadiusSeconds = coOccurrenceRadiusSeconds
        }
    }

    /// Dense 80 ms (12.5 Hz) owner-voice likeness curves from Voice Lock
    /// (`ore_speaker_build_fddt` `[sim_short, sim_long, rel_energy, voiced]`
    /// or `ore_speaker_scan` `stepSimilarities`).
    public struct VoiceLikeness: Sendable, Equatable {
        /// Default step duration matching `ORE_SPEAKER_STEP_SAMPLES = 1280` at 16 kHz.
        public static let defaultStepSeconds: Double = 0.08
        /// Stride of row-major FDDT rows (`ORE_SPEAKER_FDDT_DIM = 4`).
        public static let fddtStride: Int = 4

        public let shortWindow: [Float]
        public let longWindow: [Float]
        public let stepSeconds: Double
        /// Optional per-step voiced mask (`fddt` column 3 > 0.5).
        public let voiced: [Bool]?
        /// Optional enrollment self-likeness recorded on the owner's solo
        /// sample. Present when the owner recorded a Voice Lock sample; `nil`
        /// keeps today's words letter-for-letter untouched.
        public let enrollmentLikeness: Double?

        public init(
            shortWindow: [Float],
            longWindow: [Float]? = nil,
            stepSeconds: Double = defaultStepSeconds,
            voiced: [Bool]? = nil,
            enrollmentLikeness: Double? = nil
        ) {
            self.shortWindow = shortWindow
            self.longWindow = longWindow ?? shortWindow
            self.stepSeconds = stepSeconds
            self.voiced = voiced
            self.enrollmentLikeness = enrollmentLikeness.flatMap { $0.isFinite ? $0 : nil }
        }

        /// Builds from `VoiceLockSpeakerScan.stepSimilarities`.
        public init(
            stepSimilarities: [Float],
            stepSeconds: Double = defaultStepSeconds,
            enrollmentLikeness: Double? = nil
        ) {
            self.shortWindow = stepSimilarities
            self.longWindow = stepSimilarities
            self.stepSeconds = stepSeconds
            self.voiced = nil
            self.enrollmentLikeness = enrollmentLikeness.flatMap { $0.isFinite ? $0 : nil }
        }

        /// Extracts `sim_short` (column 0), `sim_long` (column 1), and `voiced`
        /// (column 3 > 0.5) from row-major `[T * 4]` FDDT output of
        /// `ore_speaker_build_fddt`.
        public init?(
            fddt: [Float],
            stepSeconds: Double = defaultStepSeconds,
            enrollmentLikeness: Double? = nil
        ) {
            guard !fddt.isEmpty, fddt.count.isMultiple(of: Self.fddtStride), stepSeconds > 0 else {
                return nil
            }
            let steps = fddt.count / Self.fddtStride
            var short: [Float] = []
            var long: [Float] = []
            var voicedFlags: [Bool] = []
            short.reserveCapacity(steps)
            long.reserveCapacity(steps)
            voicedFlags.reserveCapacity(steps)
            for idx in 0..<steps {
                let base = idx * Self.fddtStride
                short.append(fddt[base])
                long.append(fddt[base + 1])
                let v = fddt[base + 3]
                voicedFlags.append(v.isFinite && v > 0.5)
            }
            self.shortWindow = short
            self.longWindow = long
            self.stepSeconds = stepSeconds
            self.voiced = voicedFlags
            self.enrollmentLikeness = enrollmentLikeness.flatMap { $0.isFinite ? $0 : nil }
        }

        /// Mean `max(sim_short, sim_long)` over voiced 80 ms steps inside
        /// `[start - radius, end + radius]` (falling back to all finite steps
        /// in that window when none are voiced), matching `word_voice_loc`.
        func wordVoiceLikeness(start: Double, end: Double, radius: Double = 0.30) -> Double? {
            let steps = combinedSteps
            let n = steps.count
            guard n > 0, stepSeconds.isFinite, stepSeconds > 0, start.isFinite, end.isFinite else {
                return nil
            }
            let s0 = min(start, end)
            let s1 = max(start, end)
            let i0 = max(0, min(n - 1, Int(floor((s0 - radius) / stepSeconds))))
            let i1 = max(i0 + 1, min(n, Int(ceil((s1 + radius) / stepSeconds)) + 1))
            var voicedSum = 0.0
            var voicedCount = 0
            var allSum = 0.0
            var allCount = 0
            for i in i0..<i1 {
                let v = steps[i]
                guard v.isFinite else { continue }
                allSum += v
                allCount += 1
                let isVoiced = voiced.map { i < $0.count ? $0[i] : true } ?? true
                if isVoiced {
                    voicedSum += v
                    voicedCount += 1
                }
            }
            if voicedCount > 0 { return voicedSum / Double(voicedCount) }
            if allCount > 0 { return allSum / Double(allCount) }
            return nil
        }

        /// Elementwise `max(shortWindow[i], longWindow[i])`, skipping non-finite entries.
        fileprivate var combinedSteps: [Double] {
            let count = max(shortWindow.count, longWindow.count)
            guard count > 0 else { return [] }
            var out = [Double](repeating: .nan, count: count)
            for i in 0..<count {
                let s: Double? = i < shortWindow.count && shortWindow[i].isFinite ? Double(shortWindow[i]) : nil
                let l: Double? = i < longWindow.count && longWindow[i].isFinite ? Double(longWindow[i]) : nil
                if let s, let l {
                    out[i] = max(s, l)
                } else if let s {
                    out[i] = s
                } else if let l {
                    out[i] = l
                }
            }
            return out
        }

        /// Whole-take owner likeness matching `mouth.py`: `max(top(short), top(long))`.
        fileprivate var wholeTakePeak: Double? {
            let sTop = LipVoiceMatchGate.top3Mean(shortWindow)
            let lTop = LipVoiceMatchGate.top3Mean(longWindow)
            switch (sTop, lTop) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }
    }

    /// Time-aligned inputs for one take.
    public struct Signal: Sendable, Equatable {
        /// Per-frame mouth-to-sound scores (`> 0` fits sound).
        public let mouthMatch: [Float]
        /// Per-frame face detection flags on the same grid as `mouthMatch`.
        public let faceSeen: [Bool]
        /// Visual frame rate in Hz (default `25.0`, matching `LipCropSequence.targetFPS`).
        public let visualFPS: Double
        /// Optional dense 80 ms owner-voice likeness from Voice Lock.
        public let ownerVoice: VoiceLikeness?
        /// Self-found camera lag behind sound in milliseconds (`+` = camera late).
        public let cameraDelayMs: Double?
        /// `true` when `cameraDelayMs` passed confidence lock (PSR >= 2.5, interior peak).
        public let delayLocked: Bool
        /// Mouth+audio condition reported by `ore_sync` (`.silentMouthing`,
        /// `.whisper`, `.speech`, or `nil` when not classified).
        public let acousticCondition: LipReadingPolicy.AcousticCondition?
        /// Wall-clock compute cost of running lip-voice matching, in milliseconds.
        public let computeCostMs: Double?
        /// Optional per-frame visual articulation rhythm probability (`[0, 1]`).
        public let mouthRhythm: [Float]?
        /// Optional unshifted per-frame `ore_sync` `owner_logit` stream used by
        /// `SeeingLockRule`. When `nil`, `SeeingLockRule` reads `mouthMatch`.
        public let rawOwnerLogit: [Float]?

        public init(
            mouthMatch: [Float],
            faceSeen: [Bool],
            visualFPS: Double = LipCropSequence.targetFPS,
            ownerVoice: VoiceLikeness? = nil,
            cameraDelayMs: Double? = nil,
            delayLocked: Bool = false,
            acousticCondition: LipReadingPolicy.AcousticCondition? = nil,
            computeCostMs: Double? = nil,
            mouthRhythm: [Float]? = nil,
            rawOwnerLogit: [Float]? = nil
        ) {
            self.mouthMatch = mouthMatch
            self.faceSeen = faceSeen
            self.visualFPS = visualFPS
            self.ownerVoice = ownerVoice
            self.cameraDelayMs = cameraDelayMs
            self.delayLocked = delayLocked
            self.acousticCondition = acousticCondition
            self.computeCostMs = computeCostMs
            self.mouthRhythm = mouthRhythm
            self.rawOwnerLogit = rawOwnerLogit
        }
    }

    /// Why the lips were withheld for this take.
    public enum Reason: String, Sendable, Equatable {
        case noSignal
        case insufficientFaceVisibility
        case mouthDoesNotMatchSound
        case ownerVoiceUnavailable
        case voiceNotOwner
        case mouthAndVoiceNotTogether
    }

    /// Pure gate outcome with summary numbers (never dictated text or pictures).
    public struct Decision: Sendable, Equatable {
        public let allowsLips: Bool
        public let reason: Reason?
        public let visibleFraction: Double
        public let bestMouthMatch: Double?
        public let bestCoOccurringVoiceLikeness: Double?
        public let combinedScore: Double?
        public let cameraDelayMs: Double?
        public let delayLocked: Bool
        public let acousticCondition: LipReadingPolicy.AcousticCondition?
        public let computeCostMs: Double?

        public init(
            allowsLips: Bool,
            reason: Reason?,
            visibleFraction: Double,
            bestMouthMatch: Double?,
            bestCoOccurringVoiceLikeness: Double?,
            combinedScore: Double?,
            cameraDelayMs: Double? = nil,
            delayLocked: Bool = false,
            acousticCondition: LipReadingPolicy.AcousticCondition? = nil,
            computeCostMs: Double? = nil
        ) {
            self.allowsLips = allowsLips
            self.reason = reason
            self.visibleFraction = visibleFraction
            self.bestMouthMatch = bestMouthMatch
            self.bestCoOccurringVoiceLikeness = bestCoOccurringVoiceLikeness
            self.combinedScore = combinedScore
            self.cameraDelayMs = cameraDelayMs
            self.delayLocked = delayLocked
            self.acousticCondition = acousticCondition
            self.computeCostMs = computeCostMs
        }
    }

    /// Frozen word-keeping rule combining Voice Lock's solo enrollment mark
    /// (`enrollmentSelfLikeness`) with per-word 80 ms owner likeness (`v_loc`)
    /// and, when a face is visible, `ore_sync`'s bounded closed-mouth veto.
    ///
    /// Frozen from 16-fold leave-one-meeting-out CV on 62 speakers (22 ES/IS +
    /// 40 TS, `>= 99.0%` own words kept, `PLAN-5.md`):
    /// 1. **Without a recorded enrollment mark (`enrollmentLikeness == nil`)**:
    ///    returns exact raw `voiceLikeness` and leaves every word untouched
    ///    letter for letter (`didDropWords == false`; within-take `I4` removed).
    /// 2. **With a mark, without a camera or visible face (`M_NoCam`)**:
    ///    shifts `v_loc` relative to `v_ref = 0.75 * enroll + 0.25 * 0.631822`
    ///    (`v_cal = v_loc - 0.65 * (v_ref - 0.631822)`) and keeps a word iff
    ///    `v_cal >= +0.063814`. Works without a face for plain Voice Lock too.
    /// 3. **With a mark and a visible face (`M_Cam`)**:
    ///    keeps unseen words under `M_NoCam`, and on visible words applies the
    ///    bounded sigmoid closed-mouth veto
    ///    `s_cam = v_cal - 0.16 * sigmoid((-m - 0.8) / 1.0)` against `-0.016428`.
    ///    A take never comes out empty because of the mouth alone: if `M_NoCam`
    ///    kept words and the mouth veto would drop every remaining word, the
    ///    pre-mouth words are restored (`preventedEmptyTake == true`).
    public struct SeeingLockRule: Sendable, Equatable {
        /// Per-take anchor derived strictly from the owner's solo enrollment
        /// mark and face visibility (zero ground-truth labels).
        public struct TakeAnchor: Sendable, Equatable {
            /// True iff a finite solo enrollment mark was supplied.
            public let hasMark: Bool
            /// True iff the camera saw at least one visible finite mouth frame.
            public let hasVisibleFace: Bool
            /// Shrunk owner enrollment reference (`0.75 * enroll + 0.25 * mu0`).
            public let voiceRef: Double

            public static let noMark = TakeAnchor(
                hasMark: false,
                hasVisibleFace: false,
                voiceRef: 0.631822
            )

            public init(
                hasMark: Bool,
                hasVisibleFace: Bool,
                voiceRef: Double
            ) {
                self.hasMark = hasMark
                self.hasVisibleFace = hasVisibleFace
                self.voiceRef = voiceRef
            }
        }

        // Frozen Round 5 mark-anchored constants (PLAN-5.md).
        public let priorEnrollmentMedian: Double
        public let enrollmentBlend: Double
        public let enrollmentShiftWeight: Double
        public let noCameraThreshold: Double

        // Frozen Round 5 bounded closed-mouth veto (visible words only).
        public let sigmoidVetoWeight: Double
        public let sigmoidVetoOffset: Double
        public let sigmoidVetoScale: Double
        public let cameraThreshold: Double

        // Untouched fallback threshold when no enrollment mark is present.
        public let voiceOnlyThreshold: Double

        public static let `default` = SeeingLockRule()

        public init(
            priorEnrollmentMedian: Double = 0.631822,
            enrollmentBlend: Double = 0.75,
            enrollmentShiftWeight: Double = 0.65,
            noCameraThreshold: Double = 0.063814,
            sigmoidVetoWeight: Double = 0.16,
            sigmoidVetoOffset: Double = 0.8,
            sigmoidVetoScale: Double = 1.0,
            cameraThreshold: Double = -0.016428,
            voiceOnlyThreshold: Double = 0.018164
        ) {
            self.priorEnrollmentMedian = priorEnrollmentMedian
            self.enrollmentBlend = enrollmentBlend
            self.enrollmentShiftWeight = enrollmentShiftWeight
            self.noCameraThreshold = noCameraThreshold
            self.sigmoidVetoWeight = sigmoidVetoWeight
            self.sigmoidVetoOffset = sigmoidVetoOffset
            self.sigmoidVetoScale = sigmoidVetoScale
            self.cameraThreshold = cameraThreshold
            self.voiceOnlyThreshold = voiceOnlyThreshold
        }

        @inline(__always)
        private static func sigmoid(_ x: Double) -> Double {
            let clamped = min(max(x, -30.0), 30.0)
            return 1.0 / (1.0 + exp(-clamped))
        }

        /// Computes median owner self-likeness on a solo Voice Lock enrollment
        /// sample (`max(sim_short, sim_long)` over voiced 80 ms steps, falling
        /// back to all finite steps when `voiced` is nil).
        public static func enrollmentSelfLikeness(from voice: VoiceLikeness) -> Double? {
            let steps = voice.combinedSteps
            guard !steps.isEmpty else { return nil }
            var values: [Double] = []
            values.reserveCapacity(steps.count)
            for i in 0..<steps.count where steps[i].isFinite {
                if let voiced = voice.voiced, i < voiced.count, !voiced[i] { continue }
                values.append(steps[i])
            }
            if values.isEmpty {
                for v in steps where v.isFinite { values.append(v) }
            }
            guard !values.isEmpty else { return nil }
            values.sort()
            let mid = values.count / 2
            if values.count.isMultiple(of: 2) {
                return 0.5 * (values[mid - 1] + values[mid])
            }
            return values[mid]
        }

        /// Outcome of filtering timed words under the frozen `SeeingLockRule`.
        public struct WordFilterOutcome: Sendable, Equatable {
            public let keptIndices: [Int]
            public let anchor: TakeAnchor
            public let didDropWords: Bool
            /// `true` when the mouth veto alone would have emptied a take that
            /// `M_NoCam` still kept words on, and the guard restored them.
            public let preventedEmptyTake: Bool

            public init(
                keptIndices: [Int],
                anchor: TakeAnchor,
                didDropWords: Bool,
                preventedEmptyTake: Bool
            ) {
                self.keptIndices = keptIndices
                self.anchor = anchor
                self.didDropWords = didDropWords
                self.preventedEmptyTake = preventedEmptyTake
            }
        }

        /// Builds the take anchor from the owner's solo enrollment mark and
        /// optional camera signal.
        ///
        /// - Without a finite mark (`enrollmentLikeness == nil`): returns
        ///   `.noMark` so downstream scoring stays bit-for-bit identical to
        ///   today's Voice Lock.
        /// - With a finite mark and no camera/face: returns `hasMark == true`,
        ///   `hasVisibleFace == false` (`M_NoCam`).
        /// - With a finite mark and visible finite mouth frames: returns
        ///   `hasMark == true`, `hasVisibleFace == true` (`M_Cam`).
        public func calibrateTake(
            signal: Signal? = nil,
            enrollmentLikeness: Double? = nil
        ) -> TakeAnchor {
            guard let enroll = enrollmentLikeness ?? signal?.ownerVoice?.enrollmentLikeness,
                  enroll.isFinite else {
                return .noMark
            }
            let vRef = enrollmentBlend * enroll + (1.0 - enrollmentBlend) * priorEnrollmentMedian

            var anyFace = false
            if let signal {
                let logits = signal.rawOwnerLogit ?? signal.mouthMatch
                let nVis = min(logits.count, signal.faceSeen.count)
                if nVis > 0, signal.visualFPS.isFinite, signal.visualFPS > 0 {
                    var seenCount = 0
                    for i in 0..<nVis where signal.faceSeen[i] && logits[i].isFinite {
                        seenCount += 1
                        if seenCount >= 3 {
                            anyFace = true
                            break
                        }
                    }
                }
            }
            return TakeAnchor(
                hasMark: true,
                hasVisibleFace: anyFace,
                voiceRef: vRef
            )
        }

        /// Filters timed words under the frozen Round 5 rule (`M_Cam` when a
        /// face is visible, `M_NoCam` when no camera or face is present).
        ///
        /// Guarantees:
        /// - Without an enrollment mark (`enrollmentLikeness == nil`): returns
        ///   every word untouched (`didDropWords == false`), letter for letter
        ///   as today.
        /// - With an enrollment mark and no camera/face (`signal == nil` or
        ///   unseen face): runs frozen `M_NoCam` using `ownerVoice` alone.
        /// - With an enrollment mark and visible face: runs `M_Cam` on visible
        ///   words and `M_NoCam` on unseen words.
        /// - A take never comes out empty because of the mouth alone: if
        ///   `M_NoCam` kept at least one word and `M_Cam` would empty the take,
        ///   returns `M_NoCam`'s kept indices with `preventedEmptyTake == true`.
        public func filterWords(
            words: [ASRResult.Word],
            ownerVoice: VoiceLikeness? = nil,
            signal: Signal? = nil,
            enrollmentLikeness: Double? = nil
        ) -> WordFilterOutcome {
            let allIndices = Array(words.indices)
            guard !words.isEmpty,
                  let voice = ownerVoice ?? signal?.ownerVoice else {
                return WordFilterOutcome(
                    keptIndices: allIndices,
                    anchor: .noMark,
                    didDropWords: false,
                    preventedEmptyTake: false
                )
            }
            let effectiveMark = enrollmentLikeness ?? voice.enrollmentLikeness
            let anchor = calibrateTake(signal: signal, enrollmentLikeness: effectiveMark)
            guard anchor.hasMark else {
                return WordFilterOutcome(
                    keptIndices: allIndices,
                    anchor: anchor,
                    didDropWords: false,
                    preventedEmptyTake: false
                )
            }

            let logits = signal.map { $0.rawOwnerLogit ?? $0.mouthMatch } ?? []
            let faceSeen = signal?.faceSeen ?? []
            let nVis = min(logits.count, faceSeen.count)
            let fps = signal?.visualFPS ?? 0.0

            var noCamKept: [Int] = []
            var camKept: [Int] = []
            noCamKept.reserveCapacity(words.count)
            camKept.reserveCapacity(words.count)

            for (idx, word) in words.enumerated() {
                guard let vLoc = voice.wordVoiceLikeness(start: word.start, end: word.end) else {
                    noCamKept.append(idx)
                    camKept.append(idx)
                    continue
                }
                let keepNoCam = keepWord(
                    voiceLikeness: vLoc,
                    mouthLogit: 0.0,
                    faceSeen: false,
                    anchor: anchor
                )
                if keepNoCam {
                    noCamKept.append(idx)
                }

                if anchor.hasVisibleFace {
                    let (mWord, wordSeen) = Self.wordMouthLogit(
                        logits: logits,
                        faceSeen: faceSeen,
                        count: nVis,
                        fps: fps,
                        start: word.start,
                        end: word.end
                    )
                    if wordSeen {
                        if keepWord(
                            voiceLikeness: vLoc,
                            mouthLogit: mWord,
                            faceSeen: true,
                            anchor: anchor
                        ) {
                            camKept.append(idx)
                        }
                    } else if keepNoCam {
                        camKept.append(idx)
                    }
                } else if keepNoCam {
                    camKept.append(idx)
                }
            }

            if anchor.hasVisibleFace && camKept.isEmpty && !noCamKept.isEmpty {
                // Never empty a take because of the mouth alone: keep M_NoCam words.
                return WordFilterOutcome(
                    keptIndices: noCamKept,
                    anchor: anchor,
                    didDropWords: noCamKept.count < words.count,
                    preventedEmptyTake: true
                )
            }
            return WordFilterOutcome(
                keptIndices: camKept,
                anchor: anchor,
                didDropWords: camKept.count < words.count,
                preventedEmptyTake: false
            )
        }

        private static func wordMouthLogit(
            logits: [Float],
            faceSeen: [Bool],
            count n: Int,
            fps: Double,
            start: Double,
            end: Double
        ) -> (logit: Double, seen: Bool) {
            guard n > 0, fps.isFinite, fps > 0, start.isFinite, end.isFinite else {
                return (0.0, false)
            }
            let s0 = min(start, end)
            let s1 = max(start, end)
            let i0 = max(0, min(n - 1, Int((s0 * fps).rounded())))
            let i1 = max(i0 + 1, min(n, Int(((s1 + 0.12) * fps).rounded())))
            let total = i1 - i0
            guard total > 0 else { return (0.0, false) }
            var sum = 0.0
            var seenCount = 0
            for i in i0..<i1 where faceSeen[i] && logits[i].isFinite {
                sum += Double(logits[i])
                seenCount += 1
            }
            guard Double(seenCount) / Double(total) >= 0.5 else {
                return (0.0, false)
            }
            return (sum / Double(seenCount), true)
        }

        /// Calibrated word score under the frozen Round 5 rule.
        ///
        /// - Without an enrollment mark (`!anchor.hasMark`): returns
        ///   `voiceLikeness` bit-for-bit unchanged.
        /// - With a mark and no visible face (`!faceSeen || !anchor.hasVisibleFace`
        ///   or non-finite `mouthLogit`): returns mark-anchored `v_cal` (`M_NoCam`).
        /// - With a mark and visible face: returns `v_cal - 0.16 * sigmoid((-m - 0.8)/1.0)` (`M_Cam`).
        public func score(
            voiceLikeness: Double,
            mouthLogit: Double,
            faceSeen: Bool,
            anchor: TakeAnchor
        ) -> Double {
            guard anchor.hasMark, voiceLikeness.isFinite else {
                return voiceLikeness
            }
            let vCal = voiceLikeness - enrollmentShiftWeight * (anchor.voiceRef - priorEnrollmentMedian)
            guard faceSeen, anchor.hasVisibleFace, mouthLogit.isFinite else {
                return vCal
            }
            let veto = -sigmoidVetoWeight * Self.sigmoid((-mouthLogit - sigmoidVetoOffset) / sigmoidVetoScale)
            return vCal + veto
        }

        /// Calibrated keep/drop decision under the frozen Round 5 rule.
        ///
        /// - Without an enrollment mark (`!anchor.hasMark`): evaluates
        ///   `voiceLikeness >= (voiceOnlyThreshold ?? self.voiceOnlyThreshold)`
        ///   bit-for-bit identically to today's Voice Lock.
        /// - With a mark and no visible face: compares `v_cal >= noCameraThreshold` (`M_NoCam`).
        /// - With a mark and visible face: compares `s_cam >= cameraThreshold` (`M_Cam`).
        public func keepWord(
            voiceLikeness: Double,
            mouthLogit: Double,
            faceSeen: Bool,
            anchor: TakeAnchor,
            voiceOnlyThreshold: Double? = nil
        ) -> Bool {
            guard anchor.hasMark else {
                return voiceLikeness >= (voiceOnlyThreshold ?? self.voiceOnlyThreshold)
            }
            let useMouth = faceSeen && anchor.hasVisibleFace && mouthLogit.isFinite
            let s = score(
                voiceLikeness: voiceLikeness,
                mouthLogit: mouthLogit,
                faceSeen: useMouth,
                anchor: anchor
            )
            return s >= (useMouth ? cameraThreshold : noCameraThreshold)
        }
    }

    public static let `default` = LipVoiceMatchGate()

    public let parameters: Parameters

    public init(parameters: Parameters = .default) {
        self.parameters = parameters
    }

    /// Edge-padded moving average (`mouth.py::smooth`), preserving non-finite frames as `NaN`.
    public static func smooth(_ values: [Float], window: Int) -> [Double] {
        let n = values.count
        guard n > 0 else { return [] }
        let doubles = values.map { $0.isFinite ? Double($0) : Double.nan }
        let k = max(1, window)
        guard n >= k, k > 1 else { return doubles }
        let half = k / 2
        let invK = 1.0 / Double(k)
        var out = [Double](repeating: .nan, count: n)
        for i in 0..<n {
            guard doubles[i].isFinite else { continue }
            var sum = 0.0
            var count = 0
            for d in -half...(k - 1 - half) {
                let idx = min(max(i + d, 0), n - 1)
                let v = doubles[idx]
                if v.isFinite {
                    sum += v
                    count += 1
                }
            }
            if count == k {
                out[i] = sum * invK
            } else if count > 0 {
                out[i] = sum / Double(count)
            }
        }
        return out
    }

    /// Centered local face-visibility mask (`mouth.py::visible`), O(n) via prefix sum.
    public static func visibleMask(seen: [Bool], window: Int, minFraction: Double) -> [Bool] {
        let n = seen.count
        guard n > 0 else { return [] }
        let k = max(1, window)
        guard n >= k, k > 1 else { return seen }
        var prefix = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            prefix[i + 1] = prefix[i] + (seen[i] ? 1 : 0)
        }
        let half = k / 2
        let invK = 1.0 / Double(k)
        var mask = [Bool](repeating: false, count: n)
        for i in 0..<n {
            let lo = max(0, i - half)
            let hi = min(n, i + (k - half))
            let fraction = Double(prefix[hi] - prefix[lo]) * invK
            mask[i] = fraction > minFraction
        }
        return mask
    }

    /// Mean of the up-to-three largest finite values (`mouth.py::top`) without allocations.
    static func top3Mean(_ values: [Float]) -> Double? {
        var top0 = -Double.infinity
        var top1 = -Double.infinity
        var top2 = -Double.infinity
        var count = 0
        for raw in values where raw.isFinite {
            let v = Double(raw)
            count += 1
            if v >= top0 {
                top2 = top1
                top1 = top0
                top0 = v
            } else if v >= top1 {
                top2 = top1
                top1 = v
            } else if v > top2 {
                top2 = v
            }
        }
        switch count {
        case 0: return nil
        case 1: return top0
        case 2: return 0.5 * (top0 + top1)
        default: return (top0 + top1 + top2) / 3.0
        }
    }

    static func top3Mean(_ values: [Double], in range: ClosedRange<Int>) -> Double? {
        var top0 = -Double.infinity
        var top1 = -Double.infinity
        var top2 = -Double.infinity
        var count = 0
        for j in range {
            let v = values[j]
            guard v.isFinite else { continue }
            count += 1
            if v >= top0 {
                top2 = top1
                top1 = top0
                top0 = v
            } else if v >= top1 {
                top2 = top1
                top1 = v
            } else if v > top2 {
                top2 = v
            }
        }
        switch count {
        case 0: return nil
        case 1: return top0
        case 2: return 0.5 * (top0 + top1)
        default: return (top0 + top1 + top2) / 3.0
        }
    }

    /// Decides whether the lips may participate in this take.
    ///
    /// - Parameters:
    ///   - signal: Aligned mouth-movement matcher scores, face visibility flags,
    ///     and optional 80 ms Voice Lock owner likeness.
    ///   - requireOwnerVoice: Pass `true` whenever Voice Lock is active so a
    ///     missing owner-voice curve fails closed (keeping the text without lips).
    public func evaluate(_ signal: Signal, requireOwnerVoice: Bool = true) -> Decision {
        func makeDecision(
            allowsLips: Bool,
            reason: Reason?,
            visibleFraction: Double,
            bestMouthMatch: Double?,
            bestCoOccurringVoiceLikeness: Double?,
            combinedScore: Double?
        ) -> Decision {
            Decision(
                allowsLips: allowsLips,
                reason: reason,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouthMatch,
                bestCoOccurringVoiceLikeness: bestCoOccurringVoiceLikeness,
                combinedScore: combinedScore,
                cameraDelayMs: signal.cameraDelayMs,
                delayLocked: signal.delayLocked,
                acousticCondition: signal.acousticCondition,
                computeCostMs: signal.computeCostMs
            )
        }

        let n = min(signal.mouthMatch.count, signal.faceSeen.count)
        guard n > 0, signal.visualFPS.isFinite, signal.visualFPS > 0 else {
            return makeDecision(
                allowsLips: false,
                reason: .noSignal,
                visibleFraction: 0,
                bestMouthMatch: nil,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: nil
            )
        }

        let matchSlice = Array(signal.mouthMatch.prefix(n))
        guard matchSlice.contains(where: \.isFinite) else {
            return makeDecision(
                allowsLips: false,
                reason: .noSignal,
                visibleFraction: 0,
                bestMouthMatch: nil,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: nil
            )
        }

        let smoothed = Self.smooth(matchSlice, window: parameters.smoothWindow)
        let mask = Self.visibleMask(
            seen: Array(signal.faceSeen.prefix(n)),
            window: parameters.visibilityWindow,
            minFraction: parameters.minLocalVisibility
        )

        var visibleCount = 0
        var bestMouth: Double?
        for i in 0..<n where mask[i] && smoothed[i].isFinite {
            visibleCount += 1
            if let current = bestMouth {
                if smoothed[i] > current { bestMouth = smoothed[i] }
            } else {
                bestMouth = smoothed[i]
            }
        }
        let visibleFraction = Double(visibleCount) / Double(n)
        guard visibleCount > 0, visibleFraction >= parameters.minVisibleFraction, let bestMouth else {
            return makeDecision(
                allowsLips: false,
                reason: .insufficientFaceVisibility,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: nil
            )
        }

        // Silent mouthing: mouth is visibly articulating with no voiced audio.
        // Without Voice Lock, allow lips directly; with Voice Lock required,
        // still fail closed because silence cannot authenticate the owner's voice.
        if signal.acousticCondition == .silentMouthing {
            if requireOwnerVoice {
                return makeDecision(
                    allowsLips: false,
                    reason: .ownerVoiceUnavailable,
                    visibleFraction: visibleFraction,
                    bestMouthMatch: bestMouth,
                    bestCoOccurringVoiceLikeness: nil,
                    combinedScore: nil
                )
            }
            return makeDecision(
                allowsLips: true,
                reason: nil,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: bestMouth
            )
        }

        // Conjunctive check 1: the visible mouth must actually match the speech sound.
        // A strong owner voice cannot rescue somebody else's non-matching face.
        guard bestMouth > parameters.minMouthMatch else {
            return makeDecision(
                allowsLips: false,
                reason: .mouthDoesNotMatchSound,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: nil
            )
        }

        guard let voice = signal.ownerVoice,
              voice.stepSeconds.isFinite,
              voice.stepSeconds > 0,
              let takeVoicePeak = voice.wholeTakePeak else {
            if requireOwnerVoice {
                return makeDecision(
                    allowsLips: false,
                    reason: .ownerVoiceUnavailable,
                    visibleFraction: visibleFraction,
                    bestMouthMatch: bestMouth,
                    bestCoOccurringVoiceLikeness: nil,
                    combinedScore: nil
                )
            }
            return makeDecision(
                allowsLips: true,
                reason: nil,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: nil,
                combinedScore: bestMouth
            )
        }

        // Conjunctive check 2: the owner's voice must be present in the take.
        guard takeVoicePeak >= parameters.minOwnerVoiceLikeness else {
            return makeDecision(
                allowsLips: false,
                reason: .voiceNotOwner,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: takeVoicePeak,
                combinedScore: bestMouth + parameters.voiceWeight * (takeVoicePeak - parameters.minOwnerVoiceLikeness)
            )
        }

        // Conjunctive check 3: mouth movement and the owner's voice must go
        // together in time (co-occur within ±coOccurrenceRadiusSeconds).
        let combinedVoice = voice.combinedSteps
        let voiceRate = 1.0 / voice.stepSeconds
        let radius = max(0, parameters.coOccurrenceRadiusSeconds)

        var bestCoVoice: Double?
        var bestCombined: Double?
        var hasCoOccurrence = false

        for i in 0..<n where mask[i] && smoothed[i].isFinite && smoothed[i] > parameters.minMouthMatch {
            let t = Double(i) / signal.visualFPS
            let lo = max(0, Int(floor((t - radius) * voiceRate)))
            let hi = min(combinedVoice.count - 1, Int(floor((t + radius) * voiceRate)))
            guard lo <= hi, let localVoice = Self.top3Mean(combinedVoice, in: lo...hi) else { continue }
            let combined = smoothed[i] + parameters.voiceWeight * (localVoice - parameters.minOwnerVoiceLikeness)
            if bestCoVoice.map({ localVoice > $0 }) ?? true { bestCoVoice = localVoice }
            if bestCombined.map({ combined > $0 }) ?? true { bestCombined = combined }
            if localVoice >= parameters.minOwnerVoiceLikeness && combined > 0 {
                hasCoOccurrence = true
            }
        }

        guard hasCoOccurrence else {
            return makeDecision(
                allowsLips: false,
                reason: .mouthAndVoiceNotTogether,
                visibleFraction: visibleFraction,
                bestMouthMatch: bestMouth,
                bestCoOccurringVoiceLikeness: bestCoVoice,
                combinedScore: bestCombined
            )
        }

        return makeDecision(
            allowsLips: true,
            reason: nil,
            visibleFraction: visibleFraction,
            bestMouthMatch: bestMouth,
            bestCoOccurringVoiceLikeness: bestCoVoice,
            combinedScore: bestCombined
        )
    }
}
