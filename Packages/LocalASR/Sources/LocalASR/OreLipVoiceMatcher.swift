import DictationCore
import Foundation
import ORE

/// On-device streaming audio-visual sync matcher backed by `ORE`'s C11
/// `ore_sync` engine (under 200 KB weights, single contiguous state arena,
/// zero heap allocation while streaming).
///
/// Fills the `LipVoiceMatching` seam for `LipReadingSource`:
/// - Scores which face matches the take's audio (`mouthMatch` centered at the
///   calibrated `ore_sync` word threshold so `> 0` means mouth fits sound).
/// - Measures and locks camera lag behind sound (`cameraDelayMs`, `delayLocked`)
///   so `LipReadingCoordinator` shifts crops only when confident.
/// - Reports `"silent mouthing / whisper / speech"` via `Signal.acousticCondition`
///   to `LipReadingPolicy`.
/// - Measures wall-clock compute cost (`computeCostMs`) per take.
///
/// Input contract:
/// - `ore_sync` weights were trained on 16 kHz mono audio, an `18 x 14` greyscale
///   mouth crop (`crop96[24..<80, 12..<84]` / `crop88[20..<76, 8..<80]` 4x4 area
///   downsampled), and normalized mouth geometry points `(opening, width)` from
///   `ore_mouth_*` or Vision / MediaPipe (`LipMouthPoints`).
/// - When `LipCropSequence.mouthPoints` is populated, `OreLipVoiceMatcher` passes
///   those points (and optional `mouth18x14` crop) straight into `ore_sync`.
/// - When `mouthPoints` is `nil`, `ore_sync_step_crop96` downsamples the `96 x 96`
///   crop in C and falls back to a mouth-cavity intensity proxy.
///
/// Missing / nil weights:
/// - When `weightsPath` is `nil`, missing, or invalid, `isAvailable` is `false`
///   and `LipReadingCoordinator` behaves letter-for-letter as today.
public final class OreLipVoiceMatcher: LipVoiceMatching, @unchecked Sendable {
    /// Summary diagnostics from the most recent take (counts and timings only;
    /// never dictated text or pictures).
    public struct Stats: Sendable, Equatable {
        public let frameCount: Int
        public let seenCount: Int
        public let computeCostMs: Double
        public let cameraDelayMs: Double?
        public let delayLocked: Bool
        public let acousticCondition: LipReadingPolicy.AcousticCondition?

        public init(
            frameCount: Int,
            seenCount: Int,
            computeCostMs: Double,
            cameraDelayMs: Double?,
            delayLocked: Bool,
            acousticCondition: LipReadingPolicy.AcousticCondition?
        ) {
            self.frameCount = frameCount
            self.seenCount = seenCount
            self.computeCostMs = computeCostMs
            self.cameraDelayMs = cameraDelayMs
            self.delayLocked = delayLocked
            self.acousticCondition = acousticCondition
        }
    }

    public typealias OwnerVoiceProvider = @Sendable (_ samples: [Float], _ sampleRate: Int) async -> LipVoiceMatchGate.VoiceLikeness?

    public static let sampleRate = Int(ORE_SYNC_SAMPLE_RATE)
    public static let hopSamples = Int(ORE_SYNC_HOP_SAMPLES)
    public static let weightBytes = Int(ORE_SYNC_WEIGHT_BYTES)
    /// Audio RMS floor separating silent mouthing (no voice) from audible whisper.
    private static let silentMouthingRMSCeiling: Float = 0.004

    private let lock = NSLock()
    private let model: OpaquePointer?
    private let session: OpaquePointer?
    private let thrWord: Float
    private let thrVad: Float
    private let ownerVoiceProvider: OwnerVoiceProvider?
    private var _lastStats: Stats?

    public let isAvailable: Bool
    public let kernelName: String
    public let arenaBytes: Int

    /// Opens `ore_sync` weights from a local file path. If `weightsPath` is
    /// `nil` or the file is absent/corrupt, `isAvailable` is `false` so the
    /// coordinator falls back letter-for-letter to today's behavior.
    public init(
        weightsPath: LipReadingPolicy.LocalModelPath?,
        ownerVoiceProvider: OwnerVoiceProvider? = nil
    ) {
        self.ownerVoiceProvider = ownerVoiceProvider
        guard let weightsPath else {
            self.model = nil
            self.session = nil
            self.thrWord = 0
            self.thrVad = 0.5
            self.isAvailable = false
            self.kernelName = "none"
            self.arenaBytes = 0
            return
        }
        var errPtr: UnsafePointer<CChar>?
        let loadedModel = weightsPath.path.withCString { cPath in
            ore_sync_model_open(cPath, &errPtr)
        }
        guard let loadedModel, let openedSession = ore_sync_open(loadedModel) else {
            if let loadedModel { ore_sync_model_close(loadedModel) }
            self.model = nil
            self.session = nil
            self.thrWord = 0
            self.thrVad = 0.5
            self.isAvailable = false
            self.kernelName = "none"
            self.arenaBytes = 0
            return
        }
        var thrs = [Float](repeating: 0, count: 4)
        ore_sync_model_thresholds(loadedModel, &thrs)
        self.model = loadedModel
        self.session = openedSession
        self.thrWord = thrs[0]
        self.thrVad = thrs[1]
        self.isAvailable = true
        self.kernelName = String(cString: ore_sync_kernels(openedSession))
        self.arenaBytes = Int(ore_sync_arena_bytes())
    }

    /// Opens `ore_sync` weights already in memory (`ore_sync_model_open_memory`).
    public init(
        weightsData: Data,
        ownerVoiceProvider: OwnerVoiceProvider? = nil
    ) {
        self.ownerVoiceProvider = ownerVoiceProvider
        var errPtr: UnsafePointer<CChar>?
        let loadedModel: OpaquePointer? = weightsData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return ore_sync_model_open_memory(base, raw.count, &errPtr)
        }
        guard let loadedModel, let openedSession = ore_sync_open(loadedModel) else {
            if let loadedModel { ore_sync_model_close(loadedModel) }
            self.model = nil
            self.session = nil
            self.thrWord = 0
            self.thrVad = 0.5
            self.isAvailable = false
            self.kernelName = "none"
            self.arenaBytes = 0
            return
        }
        var thrs = [Float](repeating: 0, count: 4)
        ore_sync_model_thresholds(loadedModel, &thrs)
        self.model = loadedModel
        self.session = openedSession
        self.thrWord = thrs[0]
        self.thrVad = thrs[1]
        self.isAvailable = true
        self.kernelName = String(cString: ore_sync_kernels(openedSession))
        self.arenaBytes = Int(ore_sync_arena_bytes())
    }

    deinit {
        if let session { ore_sync_close(session) }
        if let model { ore_sync_model_close(model) }
    }

    public var lastStats: Stats? {
        lock.withLock { _lastStats }
    }

    public func match(
        samples: [Float],
        sampleRate: Int,
        crops: LipCropSequence,
        snapshot _: LipCutTakeSnapshot
    ) async -> LipVoiceMatchGate.Signal? {
        guard isAvailable, let session, crops.isValid, sampleRate > 0 else { return nil }

        let ownerVoice = await ownerVoiceProvider?(samples, sampleRate)
        let started = ContinuousClock.now
        let pcm16k = sampleRate == Self.sampleRate ? samples : Self.resampleLinear(samples, from: sampleRate, to: Self.sampleRate)

        let nFrames = crops.frameCount
        let cropPixels = LipCropSequence.pixelsPerFrame
        let hop = Self.hopSamples

        var mouthMatch = [Float](repeating: 0, count: nFrames)
        var rawOwnerLogit = [Float](repeating: 0, count: nFrames)
        var mouthRhythm = [Float](repeating: 0, count: nFrames)
        var seenCount = 0
        var whispSilentCount = 0
        var voicedActiveCount = 0
        var audioEnergySum: Double = 0
        var audVadSum: Double = 0
        var lockedDelayMs: Double?
        var bestLockedConf: Float = -.infinity
        var lastFrameDelayMs: Double?
        var lastFrameLocked = false

        var framePCM = [Float](repeating: 0, count: hop)

        lock.withLock {
            ore_sync_reset(session)
            crops.lip.withUnsafeBufferPointer { lipBuf in
                guard let lipBase = lipBuf.baseAddress else { return }
                for t in 0..<nFrames {
                    let s0 = t * hop
                    let avail = max(0, min(hop, pcm16k.count - s0))
                    var frameSq: Double = 0
                    if avail > 0 {
                        for i in 0..<avail {
                            let v = pcm16k[s0 + i]
                            framePCM[i] = v
                            frameSq += Double(v) * Double(v)
                        }
                    }
                    if avail < hop {
                        for i in avail..<hop { framePCM[i] = 0 }
                    }

                    let pt = crops.mouthPoints?[t]
                    // A picture that only stands in for one the camera left out is no news here.
                    let isSeen = crops.faceSeen[t] && (crops.mouthPoints == nil || pt != nil)
                    var out = ore_sync_frame()

                    let status: ore_status
                    if isSeen, let pt, let m18 = pt.mouth18x14 {
                        status = m18.withUnsafeBufferPointer { mBuf in
                            ore_sync_step_raw_f32(
                                session, framePCM, 1, pt.opening, pt.width, mBuf.baseAddress, &out
                            )
                        }
                    } else if isSeen {
                        let cropPtr = lipBase.advanced(by: t * cropPixels)
                        if let pt {
                            var cPts = ore_sync_mouth_points(opening: pt.opening, width: pt.width)
                            status = ore_sync_step_crop96(session, framePCM, 1, cropPtr, &cPts, &out)
                        } else {
                            status = ore_sync_step_crop96(session, framePCM, 1, cropPtr, nil, &out)
                        }
                    } else {
                        status = ore_sync_step_raw_f32(session, framePCM, 0, 0, 0, nil, &out)
                    }

                    guard status == ORE_OK else { continue }

                    // Center owner_logit at the calibrated word threshold for LipVoiceMatchGate,
                    // while keeping raw owner_logit intact for SeeingLockRule.
                    mouthMatch[t] = out.owner_logit - thrWord
                    rawOwnerLogit[t] = out.owner_logit
                    mouthRhythm[t] = out.mouth_rhythm_prob

                    if isSeen {
                        seenCount += 1
                        audioEnergySum += frameSq / Double(hop)
                        audVadSum += Double(out.aud_vad_prob)
                        if out.is_whisper_silent != 0 {
                            whispSilentCount += 1
                        }
                        if out.voiced_audio_prob >= 0.50 || (out.vad_prob >= thrVad && out.aud_vad_prob >= 0.45) {
                            voicedActiveCount += 1
                        }
                    }

                    if out.delay_locked != 0 {
                        if t >= nFrames / 2 && out.delay_conf >= bestLockedConf {
                            bestLockedConf = out.delay_conf
                            lockedDelayMs = Double(out.delay_ms)
                        }
                    }
                    if t == nFrames - 1 {
                        lastFrameDelayMs = Double(out.delay_ms)
                        lastFrameLocked = out.delay_locked != 0
                    }
                }
            }
        }

        let finalLocked: Bool
        let finalDelayMs: Double?
        if lastFrameLocked, let d = lastFrameDelayMs {
            finalLocked = true
            finalDelayMs = d
        } else if let d = lockedDelayMs {
            finalLocked = true
            finalDelayMs = d
        } else {
            finalLocked = false
            finalDelayMs = lastFrameDelayMs
        }

        let condition = Self.classifyTakeCondition(
            seenCount: seenCount,
            whispSilentCount: whispSilentCount,
            voicedActiveCount: voicedActiveCount,
            meanRMS: seenCount > 0 ? Float(sqrt(audioEnergySum / Double(seenCount))) : 0,
            meanAudVad: seenCount > 0 ? Float(audVadSum / Double(seenCount)) : 0
        )

        let elapsed = started.duration(to: ContinuousClock.now)
        let costMs = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15

        lock.withLock {
            _lastStats = Stats(
                frameCount: nFrames,
                seenCount: seenCount,
                computeCostMs: costMs,
                cameraDelayMs: finalDelayMs,
                delayLocked: finalLocked,
                acousticCondition: condition
            )
        }

        return LipVoiceMatchGate.Signal(
            mouthMatch: mouthMatch,
            faceSeen: crops.faceSeen,
            visualFPS: LipCropSequence.targetFPS,
            ownerVoice: ownerVoice,
            cameraDelayMs: finalDelayMs,
            delayLocked: finalLocked,
            acousticCondition: condition,
            computeCostMs: costMs,
            mouthRhythm: mouthRhythm,
            rawOwnerLogit: rawOwnerLogit
        )
    }

    private static func classifyTakeCondition(
        seenCount: Int,
        whispSilentCount: Int,
        voicedActiveCount: Int,
        meanRMS: Float,
        meanAudVad: Float
    ) -> LipReadingPolicy.AcousticCondition? {
        guard seenCount > 0 else { return nil }
        let whispFloor = max(3, seenCount / 6)
        if whispSilentCount >= whispFloor {
            if meanRMS < silentMouthingRMSCeiling || (meanRMS < 0.012 && meanAudVad < 0.25) {
                return .silentMouthing
            }
            return .whisper
        }
        if voicedActiveCount >= min(3, seenCount) {
            return .speech
        }
        return nil
    }

    private static func resampleLinear(_ input: [Float], from srcRate: Int, to dstRate: Int) -> [Float] {
        guard !input.isEmpty, srcRate > 0, dstRate > 0 else { return [] }
        if srcRate == dstRate { return input }
        let ratio = Double(srcRate) / Double(dstRate)
        let outCount = max(1, Int((Double(input.count) / ratio).rounded()))
        var out = [Float](repeating: 0, count: outCount)
        let last = input.count - 1
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let i0 = min(Int(pos), last)
            let i1 = min(i0 + 1, last)
            let frac = Float(pos - Double(i0))
            out[i] = input[i0] * (1 - frac) + input[i1] * frac
        }
        return out
    }
}

/// Builds an `OreLipVoiceMatcher` when a valid local `ore_sync` weights file is
/// present, or returns `nil` otherwise so `LipReadingSource` behaves
/// letter-for-letter as today.
public func makeOreLipVoiceMatcher(
    weightsPath: LipReadingPolicy.LocalModelPath?,
    ownerVoiceProvider: OreLipVoiceMatcher.OwnerVoiceProvider? = nil
) -> (any LipVoiceMatching)? {
    guard let weightsPath else { return nil }
    let matcher = OreLipVoiceMatcher(weightsPath: weightsPath, ownerVoiceProvider: ownerVoiceProvider)
    return matcher.isAvailable ? matcher : nil
}
