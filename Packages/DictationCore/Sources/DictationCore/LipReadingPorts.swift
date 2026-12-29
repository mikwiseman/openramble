import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Process-wide monotonic clock in seconds backed by `ContinuousClock`, with
/// exact conversion from Darwin `mach_absolute_time()` host ticks (`AVAudioTime.hostTime`
/// and `CMClockGetHostTimeClock()`).
///
/// Audio capture and lip camera capture share this single monotonic timeline so
/// frame timestamps and audio boundaries are directly comparable without wall-clock
/// drift from NTP, sleep, or time-zone changes.
public enum LipMonotonicClock {
    private static let origin = ContinuousClock.now

    public static func seconds(for instant: ContinuousClock.Instant = .now) -> Double {
        let elapsed = origin.duration(to: instant)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    #if canImport(Darwin)
    private static let hostTimebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), max(1, UInt64(info.denom)))
    }()

    /// Converts raw `mach_absolute_time()` ticks into host-clock seconds.
    public static func hostTimeSeconds(for hostTicks: UInt64) -> Double {
        (Double(hostTicks) * Double(hostTimebase.numer)) / Double(hostTimebase.denom) * 1e-9
    }

    /// Maps a Darwin `mach_absolute_time()` timestamp (such as CoreAudio
    /// `AVAudioTime.hostTime` / `AudioTimeStamp.mHostTime`) onto
    /// `LipMonotonicClock` seconds.
    public static func seconds(forHostTime hostTicks: UInt64) -> Double {
        let nowTicks = mach_absolute_time()
        let nowMono = seconds()
        guard hostTicks > 0 else { return nowMono }
        let signedDiff = Int64(bitPattern: hostTicks &- nowTicks)
        let deltaSeconds = (Double(signedDiff) * Double(hostTimebase.numer)) / Double(hostTimebase.denom) * 1e-9
        guard deltaSeconds.isFinite, abs(deltaSeconds) < 10.0 else {
            return nowMono
        }
        return nowMono + deltaSeconds
    }

    /// Maps a `CMClockGetHostTimeClock()` timestamp in seconds (such as
    /// `CMSampleBufferGetPresentationTimeStamp`) onto `LipMonotonicClock` seconds,
    /// optionally subtracting a known positive hardware/format pipeline delay.
    public static func seconds(
        forHostClockSeconds hostSeconds: Double,
        subtractingPipelineDelaySeconds pipelineDelay: Double = 0
    ) -> Double {
        let nowMono = seconds()
        guard hostSeconds.isFinite else { return nowMono }
        let nowHost = hostTimeSeconds(for: mach_absolute_time())
        let delta = hostSeconds - nowHost
        guard delta.isFinite, abs(delta) < 10.0 else { return nowMono }
        let delay = (pipelineDelay.isFinite && pipelineDelay > 0 && pipelineDelay < 2.0) ? pipelineDelay : 0
        return nowMono + delta - delay
    }
    #endif
}

/// One transient raw in-memory camera picture handed to an online cutter
/// (`LipFrameCutting`) and dropped immediately once cut.
///
/// Raw frames must NEVER be accumulated in an array or returned from
/// `LipCameraTake.finish`: at 1280 x 720 and 30 fps raw pictures reach ~1.7 GB
/// per minute. Pictures live in memory only and are never written to disk.
public struct LipCameraFrame: Sendable, Equatable {
    /// Monotonic timestamp in seconds on the same clock as audio capture.
    /// Frames in a take arrive in strictly non-decreasing timestamp order.
    public let timestampSeconds: Double
    /// Image width in pixels.
    public let width: Int
    /// Image height in pixels.
    public let height: Int
    /// Row stride in bytes (`>= width`).
    public let bytesPerRow: Int
    /// 8-bit unsigned grayscale (or Y-plane luma), top-to-bottom row-major,
    /// values in `0...255`, length `>= height * bytesPerRow`.
    public let luma: Data

    public init(
        timestampSeconds: Double,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        luma: Data
    ) {
        self.timestampSeconds = timestampSeconds
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.luma = luma
    }

    public var isValid: Bool {
        guard timestampSeconds.isFinite, width > 0, height > 0, bytesPerRow >= width else {
            return false
        }
        let (requiredBytes, overflow) = height.multipliedReportingOverflow(by: bytesPerRow)
        return !overflow && luma.count >= requiredBytes
    }
}

/// Normalized mouth geometry points for `ore_sync`, supplied by `ore_mouth_*`
/// or Vision / MediaPipe mouth landmarks.
///
/// Exact input geometry expected by `ore_sync` weights:
/// - `opening`: inner lip vertical span divided by face height.
/// - `width`: outer mouth corner distance divided by face width.
/// - `mouth18x14`: optional 18 x 14 greyscale mouth crop (252 bytes) matching
///   `crop96[24..<80, 12..<84]` (equivalently `crop88[20..<76, 8..<80]`)
///   area-downsampled 4 x 4. When `nil`, `ore_sync` downsamples the 96 x 96
///   mouth crop in C with zero allocation.
public struct LipMouthPoints: Sendable, Equatable {
    public static let mouthWidth = 18
    public static let mouthHeight = 14
    public static let mouthPixels = mouthWidth * mouthHeight

    public let opening: Float
    public let width: Float
    public let mouth18x14: [UInt8]?

    public init(opening: Float, width: Float, mouth18x14: [UInt8]? = nil) {
        self.opening = opening.isFinite ? opening : 0
        self.width = width.isFinite ? width : 0
        if let crop = mouth18x14, crop.count == Self.mouthPixels {
            self.mouth18x14 = crop
        } else {
            self.mouth18x14 = nil
        }
    }

    /// Converts raw 2D mouth landmarks (`ore_mouth_*`, Vision, or MediaPipe)
    /// into normalized `(opening, width)`.
    public static func fromLandmarks(
        leftX: Float, leftY: Float,
        rightX: Float, rightY: Float,
        innerTopX: Float, innerTopY: Float,
        innerBottomX: Float, innerBottomY: Float,
        faceWidth: Float, faceHeight: Float,
        mouth18x14: [UInt8]? = nil
    ) -> LipMouthPoints {
        guard faceWidth.isFinite, faceHeight.isFinite, faceWidth > 1e-6, faceHeight > 1e-6 else {
            return LipMouthPoints(opening: 0, width: 0, mouth18x14: mouth18x14)
        }
        let dxW = (rightX.isFinite ? rightX : 0) - (leftX.isFinite ? leftX : 0)
        let dyW = (rightY.isFinite ? rightY : 0) - (leftY.isFinite ? leftY : 0)
        let dxO = (innerBottomX.isFinite ? innerBottomX : 0) - (innerTopX.isFinite ? innerTopX : 0)
        let dyO = (innerBottomY.isFinite ? innerBottomY : 0) - (innerTopY.isFinite ? innerTopY : 0)
        return LipMouthPoints(
            opening: hypot(dxO, dyO) / faceHeight,
            width: hypot(dxW, dyW) / faceWidth,
            mouth18x14: mouth18x14
        )
    }
}

/// Compact in-memory `96 x 96` lip and face cuts extracted from one camera picture.
///
/// At 25 fps, two `96 x 96` 8-bit grayscale cuts cost `460,800` bytes/s
/// (`< 0.5 MB/s`), compared to ~1.7 GB/min for raw frames. Frames where no face
/// was detected keep empty pixel arrays (0 bytes) and `faceSeen == false`, never
/// a frozen copy of an earlier picture.
public struct LipCutFrame: Sendable, Equatable {
    public static let cropSize = LipCropSequence.cropSize
    public static let pixelsPerCrop = LipCropSequence.pixelsPerFrame
    /// Side length of the compact greyscale mouth picture expected by Eyes (`88 x 88`).
    public static let eyesCropSize = 88
    /// Pixels per compact `88 x 88` mouth picture (`7,744` bytes).
    public static let eyesPixelsPerCrop = eyesCropSize * eyesCropSize
    /// Bytes stored per seen legacy frame: two 96 x 96 8-bit cuts (18,432 bytes).
    public static let bytesPerSeenFrame = pixelsPerCrop * 2
    /// Steady-state memory rate at 25 fps: 460,800 bytes/s (< 0.5 MB/s).
    public static let maxBytesPerSecond = Int(LipCropSequence.targetFPS) * bytesPerSeenFrame

    public let timestampSeconds: Double
    /// `96 x 96` grayscale mouth crop when `faceSeen == true` on the legacy path, empty otherwise.
    public let lip: [UInt8]
    /// `96 x 96` grayscale face crop when `faceSeen == true` on the legacy path, empty otherwise.
    public let face: [UInt8]
    /// `88 x 88` grayscale mouth crop (`7,744` bytes) from `MouthFinder` when present, empty otherwise.
    public let mouth88: [UInt8]
    /// `true` only when a face was actually detected in this camera picture.
    public let faceSeen: Bool
    /// Optional mouth landmark geometry (`ore_mouth_*` / Vision) for `ore_sync`.
    public let mouthPoints: LipMouthPoints?
    /// Optional single-frame face geometry (`OreMouthFinder` / Vision) for
    /// `EyesSteadyFaceGuard` (multi-face, jump, scale-change, absence filtering).
    public let faceObservation: EyesFaceObservation?

    public init(
        timestampSeconds: Double,
        lip: [UInt8],
        face: [UInt8],
        faceSeen: Bool,
        mouth88: [UInt8] = [],
        mouthPoints: LipMouthPoints? = nil,
        faceObservation: EyesFaceObservation? = nil
    ) {
        self.timestampSeconds = timestampSeconds
        self.lip = faceSeen ? lip : []
        self.face = faceSeen ? face : []
        self.mouth88 = faceSeen ? mouth88 : []
        self.faceSeen = faceSeen
        self.mouthPoints = faceSeen ? mouthPoints : nil
        self.faceObservation = faceObservation
    }

    /// Creates a compact `88 x 88`-only mouth picture cut (`7,744` bytes when seen,
    /// `0` bytes when unseen) for Eyes, reusing the existing camera stream with
    /// less than half the memory of legacy `96 x 96` dual crops.
    public init(
        timestampSeconds: Double,
        mouth88: [UInt8],
        faceSeen: Bool,
        mouthPoints: LipMouthPoints? = nil,
        faceObservation: EyesFaceObservation? = nil
    ) {
        self.timestampSeconds = timestampSeconds
        self.lip = []
        self.face = []
        self.mouth88 = faceSeen ? mouth88 : []
        self.faceSeen = faceSeen
        self.mouthPoints = faceSeen ? mouthPoints : nil
        self.faceObservation = faceObservation
    }

    public static func unseen(
        at timestampSeconds: Double,
        faceObservation: EyesFaceObservation? = nil
    ) -> LipCutFrame {
        LipCutFrame(
            timestampSeconds: timestampSeconds,
            lip: [],
            face: [],
            faceSeen: false,
            faceObservation: faceObservation
        )
    }

    public var byteCount: Int { lip.count + face.count + mouth88.count }

    /// Whether this frame carries full `96 x 96` lip and face crops for the legacy reader.
    public var hasReaderCrops: Bool {
        faceSeen && lip.count == Self.pixelsPerCrop && face.count == Self.pixelsPerCrop
    }

    /// Whether this frame can supply an `88 x 88` mouth picture for Eyes (either
    /// directly via `mouth88` or by center-cropping `[4..<92, 4..<92]` from `lip`).
    public var hasEyesPicture: Bool {
        guard faceSeen else { return false }
        return mouth88.count == Self.eyesPixelsPerCrop || lip.count == Self.pixelsPerCrop
    }

    public var isValid: Bool {
        guard timestampSeconds.isFinite else { return false }
        if !faceSeen {
            return lip.isEmpty && face.isEmpty && mouth88.isEmpty
        }
        let validLegacy = lip.count == Self.pixelsPerCrop
            && face.count == Self.pixelsPerCrop
            && (mouth88.isEmpty || mouth88.count == Self.eyesPixelsPerCrop)
        let validEyesOnly = lip.isEmpty && face.isEmpty && mouth88.count == Self.eyesPixelsPerCrop
        return validLegacy || validEyesOnly
    }

    /// Returns the `88 x 88` greyscale mouth picture (`7,744` bytes), or `nil`
    /// when no usable face was seen. Zero-copy when already stored in `mouth88`.
    public func eyesPixels() -> [UInt8]? {
        guard faceSeen else { return nil }
        if mouth88.count == Self.eyesPixelsPerCrop {
            return mouth88
        }
        guard lip.count == Self.pixelsPerCrop else { return nil }
        var out = [UInt8](repeating: 0, count: Self.eyesPixelsPerCrop)
        _ = copyEyesPixels(into: &out, at: 0)
        return out
    }

    /// Writes `7,744` bytes (`88 x 88`) into `destination[offset ..< offset + 7744]`
    /// without intermediate allocation. Returns `false` when unseen or invalid.
    @discardableResult
    public func copyEyesPixels(into destination: inout [UInt8], at offset: Int) -> Bool {
        guard faceSeen, offset >= 0, offset + Self.eyesPixelsPerCrop <= destination.count else {
            return false
        }
        if mouth88.count == Self.eyesPixelsPerCrop {
            destination.replaceSubrange(offset..<(offset + Self.eyesPixelsPerCrop), with: mouth88)
            return true
        }
        guard lip.count == Self.pixelsPerCrop else { return false }
        let margin = (Self.cropSize - Self.eyesCropSize) / 2  // 4
        let dstSize = Self.eyesCropSize
        let srcSize = Self.cropSize
        destination.withUnsafeMutableBufferPointer { dst in
            lip.withUnsafeBufferPointer { src in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                for row in 0..<dstSize {
                    let srcStart = (row + margin) * srcSize + margin
                    let dstStart = offset + row * dstSize
                    dstBase.advanced(by: dstStart).update(from: srcBase.advanced(by: srcStart), count: dstSize)
                }
            }
        }
        return true
    }
}

/// Compact cut snapshot returned when a push-to-talk take ends.
/// Contains only small `96 x 96` cuts (`< 0.5 MB/s`) and never raw pictures.
public struct LipCutTakeSnapshot: Sendable, Equatable {
    public let cameraUID: String?
    public let audioStartTimestamp: Double
    public let audioEndTimestamp: Double
    public let cuts: [LipCutFrame]

    public static let empty = LipCutTakeSnapshot(
        cameraUID: nil,
        audioStartTimestamp: 0,
        audioEndTimestamp: 0,
        cuts: []
    )

    public init(
        cameraUID: String?,
        audioStartTimestamp: Double,
        audioEndTimestamp: Double,
        cuts: [LipCutFrame]
    ) {
        self.cameraUID = cameraUID
        self.audioStartTimestamp = audioStartTimestamp
        self.audioEndTimestamp = audioEndTimestamp
        self.cuts = cuts
    }

    public var totalPixelBytes: Int {
        cuts.reduce(0) { $0 + $1.byteCount }
    }

    public var seenCount: Int {
        cuts.reduce(0) { $0 + ($1.faceSeen ? 1 : 0) }
    }
}

/// Active camera capture session for a single push-to-talk take.
///
/// The camera indicator light stays on ONLY while the dictation key is held:
/// `finish` and `cancel` stop the capture session immediately for `sessionID`
/// without ever stopping a later session. Raw pictures are cut as they arrive
/// and dropped immediately — never retained or returned from `finish`.
public protocol LipCameraTake: Sendable {
    /// Owning dictation session token so a late finish/cancel never stops the next take.
    var sessionID: DictationSessionID { get }

    /// In-memory stream of compact `96 x 96` cuts extracted while the key is held,
    /// enabling incremental front-end encoding before key release.
    var cuts: AsyncStream<LipCutFrame> { get }

    /// Stops capture immediately on key release (only if `sessionID` is still
    /// active) and returns the compact cuts already extracted, dropping internal
    /// buffers from memory. Raw pictures are never returned.
    func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot

    /// Stops capture immediately on cancellation (only if `sessionID` is still
    /// active) and discards buffered cuts from memory.
    func cancel() async
}

/// Boundary protocol for camera capture.
public protocol LipCameraCapturing: Sendable {
    /// Opens the camera for `session` when the dictation key goes down and
    /// returns an active take, or `nil` when permission is absent or no camera
    /// is available. Must never prompt for permission, block `@MainActor` on
    /// TCC IPC, or write pictures to disk.
    func startCapture(
        session: DictationSessionID,
        audioStartTimestamp: Double
    ) async -> (any LipCameraTake)?

    /// Immediately stops any active camera capture and drops buffered cuts
    /// (screen lock, Mac sleep, user switch, recording start, app quit).
    func cancelAll()

    /// Whether the next take looks through the Mac's own camera, and not an
    /// iPhone or one on a cable.
    var isTheMacsOwn: Bool { get }
}

public extension LipCameraCapturing {
    var isTheMacsOwn: Bool { false }
}

/// Cuts a single raw in-memory camera picture into compact `96 x 96` cuts so
/// the raw frame can be discarded immediately.
public protocol LipFrameCutting: Sendable {
    func cut(frame: LipCameraFrame) -> LipCutFrame
}

/// Aligned 25 fps, 96 x 96 grayscale lip and face crops ready for `ore_lips`.
///
/// Matches the offline `scripts/crops.py` / `macbook/face.py` layout:
/// - 25 frames per second (40 ms step) on the audio take's clock.
/// - `96 x 96` contiguous `UInt8` grayscale per frame (top-to-bottom,
///   left-to-right, `0...255`), upright via similarity warp to the canonical
///   reference anchors. `ore_lips` internally center-crops `[4..<92, 4..<92]`
///   (`88 x 88`) and normalizes `(px / 255.0 - 0.421) / 0.165`.
/// - Missing frames (such as opening frames before the camera warms up) have
///   `faceSeen[i] == false` and zeroed pixels — never a frozen face.
/// - Stays strictly in memory; never written to disk.
public struct LipCropSequence: Sendable, Equatable {
    public static let cropSize = 96
    public static let pixelsPerFrame = cropSize * cropSize
    public static let targetFPS = 25.0
    public static let maxFrames = 1_500

    public let frameCount: Int
    /// Contiguous `[frameCount][96][96]` mouth crops (`frameCount * 9216` bytes).
    public let lip: [UInt8]
    /// Contiguous `[frameCount][96][96]` face crops (`frameCount * 9216` bytes).
    public let face: [UInt8]
    /// Per-frame flag (`count == frameCount`): `true` only when a face was
    /// actually detected in that 25 Hz time slot.
    public let faceSeen: [Bool]
    /// Monotonic timestamp (seconds) corresponding to frame 0, aligned to the
    /// piece's audio start within ±40 ms.
    public let firstFrameTimestamp: Double
    /// Optional per-frame mouth landmark points (`count == frameCount`) from
    /// `ore_mouth_*` or Vision. `nil` when no mouth points were attached.
    public let mouthPoints: [LipMouthPoints?]?

    public init(
        frameCount: Int,
        lip: [UInt8],
        face: [UInt8],
        faceSeen: [Bool],
        firstFrameTimestamp: Double,
        mouthPoints: [LipMouthPoints?]? = nil
    ) {
        self.frameCount = frameCount
        self.lip = lip
        self.face = face
        self.faceSeen = faceSeen
        self.firstFrameTimestamp = firstFrameTimestamp
        if let pts = mouthPoints, pts.count == frameCount {
            self.mouthPoints = pts
        } else {
            self.mouthPoints = nil
        }
    }

    public var seenCount: Int {
        faceSeen.reduce(0) { $0 + ($1 ? 1 : 0) }
    }

    public var seenFraction: Double {
        guard frameCount > 0 else { return 0 }
        return Double(seenCount) / Double(frameCount)
    }

    public var byteCount: Int {
        lip.count + face.count
    }

    public var isValid: Bool {
        frameCount > 0
            && frameCount <= Self.maxFrames
            && lip.count == frameCount * Self.pixelsPerFrame
            && face.count == frameCount * Self.pixelsPerFrame
            && faceSeen.count == frameCount
            && seenCount > 0
            && firstFrameTimestamp.isFinite
    }

    /// Slices a contiguous sub-range of frames, preserving exact timestamps
    /// and `faceSeen` flags. Returns `nil` if the slice is empty or unseen.
    public func slice(frameRange: Range<Int>) -> LipCropSequence? {
        guard isValid,
              frameRange.lowerBound >= 0,
              frameRange.upperBound <= frameCount,
              !frameRange.isEmpty else {
            return nil
        }
        let subCount = frameRange.count
        let byteStart = frameRange.lowerBound * Self.pixelsPerFrame
        let byteEnd = frameRange.upperBound * Self.pixelsPerFrame
        let subSeen = Array(faceSeen[frameRange])
        guard subSeen.contains(true) else { return nil }
        let subPoints = mouthPoints.map { Array($0[frameRange]) }
        return LipCropSequence(
            frameCount: subCount,
            lip: Array(lip[byteStart..<byteEnd]),
            face: Array(face[byteStart..<byteEnd]),
            faceSeen: subSeen,
            firstFrameTimestamp: firstFrameTimestamp + Double(frameRange.lowerBound) / Self.targetFPS,
            mouthPoints: subPoints
        )
    }
}

/// Aligns compact in-memory cuts onto a 25 fps timeline for a piece of a take.
public protocol LipCropFinding: Sendable {
    /// Aligns compact cuts from `snapshot` onto the 25 fps timeline
    /// `[windowStart, windowEnd]`. Returns `nil` when no face is seen in the window.
    func alignCrops(
        from snapshot: LipCutTakeSnapshot,
        windowStart: Double,
        windowEnd: Double
    ) -> LipCropSequence?
}

/// Boundary protocol for Job 0's sound-only acoustic gate ("look" vs "don't look").
public protocol LipAcousticClassifying: Sendable {
    /// Classifies 16 kHz mono samples into `.quiet`, `.loudRoom`, `.whisper`,
    /// or `.unknown` without running any lip model.
    func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition
}

/// Candidate face tracked during a take for multi-face voice matching.
public struct LipFaceCandidate: Sendable, Equatable {
    public let id: String
    public let crops: LipCropSequence

    public init(id: String, crops: LipCropSequence) {
        self.id = id
        self.crops = crops
    }
}

/// Optional boundary protocol producing a mouth-movement + owner-voice match
/// signal (`LipVoiceMatchGate.Signal`) for a take before lip reading runs.
///
/// Backed in `LocalASR` by `OreLipVoiceMatcher` (`ore_sync`). Defaults to `nil`
/// (or `isAvailable == false` when no sync weights file is present), keeping
/// behavior letter-for-letter identical to today.
public protocol LipVoiceMatching: Sendable {
    /// Whether valid sync weights are loaded and matching should execute.
    /// When `false`, `LipReadingCoordinator` skips matching so behavior stays
    /// letter-for-letter identical to `voiceMatcher == nil`.
    var isAvailable: Bool { get }

    func match(
        samples: [Float],
        sampleRate: Int,
        crops: LipCropSequence,
        snapshot: LipCutTakeSnapshot
    ) async -> LipVoiceMatchGate.Signal?
}

extension LipVoiceMatching {
    public var isAvailable: Bool { true }

    /// Evaluates candidate faces against the take's audio and returns the face
    /// that best belongs to the voice (or `nil` when none passes `gate`).
    public func selectFace(
        samples: [Float],
        sampleRate: Int,
        candidates: [LipFaceCandidate],
        snapshot: LipCutTakeSnapshot,
        gate: LipVoiceMatchGate = .default,
        requireOwnerVoice: Bool = false
    ) async -> (candidate: LipFaceCandidate, signal: LipVoiceMatchGate.Signal, decision: LipVoiceMatchGate.Decision)? {
        guard isAvailable, !candidates.isEmpty else { return nil }
        var best: (candidate: LipFaceCandidate, signal: LipVoiceMatchGate.Signal, decision: LipVoiceMatchGate.Decision, score: Double)?
        for candidate in candidates {
            guard let signal = await match(
                samples: samples, sampleRate: sampleRate, crops: candidate.crops, snapshot: snapshot
            ) else { continue }
            let decision = gate.evaluate(signal, requireOwnerVoice: requireOwnerVoice)
            guard decision.allowsLips else { continue }
            let score = decision.combinedScore ?? decision.bestMouthMatch ?? -.infinity
            if best.map({ score > $0.score }) ?? true {
                best = (candidate, signal, decision, score)
            }
        }
        guard let winner = best else { return nil }
        return (winner.candidate, winner.signal, winner.decision)
    }
}

/// One stretch of a take whose words were both heard and seen.
///
/// It carries no sound: the ear's half comes from the very run of the engine
/// that today's text came from.
public struct LipPieceJoinRequest: Sendable, Equatable {
    /// The run of the engine that today's text came from (`ASRResult.engineRun`).
    public let engineRun: UInt64
    /// Where the stretch lies in that run's sound. Nil is all of it.
    public let seconds: Range<Double>?
    public let crops: LipCropSequence
    public let todayText: String
    public let lipWeight: Double
    public let wordBonus: Double
    /// Whether today's text was heard through Voice Lock. An ear that wasn't
    /// heard the same way is refused.
    public let useVoiceLock: Bool
    /// The take. A newer one supersedes it.
    public let sessionID: DictationSessionID
    /// What is left of the take's time.
    public let deadline: Duration

    public init(
        engineRun: UInt64,
        seconds: Range<Double>? = nil,
        crops: LipCropSequence,
        todayText: String,
        lipWeight: Double = LipReadingPolicy.lipWeight,
        wordBonus: Double = LipReadingPolicy.wordBonus,
        useVoiceLock: Bool,
        sessionID: DictationSessionID,
        deadline: Duration = LipReadingPolicy.defaultDeadline
    ) {
        self.engineRun = engineRun
        self.seconds = seconds
        self.crops = crops
        self.todayText = todayText
        self.lipWeight = lipWeight
        self.wordBonus = wordBonus
        self.useVoiceLock = useVoiceLock
        self.sessionID = sessionID
        self.deadline = deadline
    }
}

/// What joining one stretch gave.
public struct LipPieceJoinResult: Sendable, Equatable {
    public let joinedText: String
    public let lipsBest: String?

    public init(joinedText: String, lipsBest: String? = nil) {
        self.joinedText = joinedText
        self.lipsBest = lipsBest
    }
}

/// A whole take whose lips are read by themselves, without the ear.
public struct LipLookRequest: Sendable, Equatable {
    public let crops: LipCropSequence
    /// A film that is too long to be read at once is read in these. Empty for any other.
    public let stretches: [LipStretches.Stretch]
    /// The take. A newer one supersedes it.
    public let sessionID: DictationSessionID
    /// What is left of the take's time.
    public let deadline: Duration

    public init(
        crops: LipCropSequence, stretches: [LipStretches.Stretch] = [], sessionID: DictationSessionID, deadline: Duration
    ) {
        (self.crops, self.stretches, self.sessionID, self.deadline) = (crops, stretches, sessionID, deadline)
    }
}

/// Reads the lips of one take at a time and joins them with what was heard.
///
/// Every call names its take, and the newest take has the reader. What an older
/// or cancelled take still asks for is refused at once, so it can neither make
/// the newer one wait nor disturb it.
public protocol LipPieceJoining: Sendable {
    /// Whether the local lip-reader model and acoustic scorer are ready.
    var isReady: Bool { get async }

    /// A dictation begins with the camera. Returns at once.
    func wake() async

    /// The take is worth looking at: its pictures come from here on. `gridStart`
    /// is where its picture clock starts (`LipPictureGrid`).
    func beginTake(session: DictationSessionID, gridStart: Double) async

    /// One picture of the running take, in the order they were taken. Returns
    /// when the reader is done with it.
    func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async

    /// The take is over for the reader, for good: stops what it does for it and
    /// frees what it holds of it.
    func cancelTake(session: DictationSessionID) async

    /// Joins one stretch. Nil, or an error, keeps today's text.
    func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult?

    /// What the lips say by themselves. Nil when they couldn't be read in time.
    func look(_ request: LipLookRequest) async -> LipReading?

    /// Whether the reader's file is open. After a `look` that gave nothing it isn't where
    /// the reader could not be opened.
    var isOpen: Bool { get async }
}

extension LipPieceJoining {
    public func wake() async {}
    public func beginTake(session: DictationSessionID, gridStart: Double) async {}
    public func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {}
    public func cancelTake(session: DictationSessionID) async {}
    public func look(_ request: LipLookRequest) async -> LipReading? { nil }
    public var isOpen: Bool { true }
}

/// Read-only view over the ear's single-segment encoder projection and
/// transducer predictor/joint inner steps (`ore_session_joint_*`,
/// `ore_session_pred_step`, `ore_session_joint_eval`).
public protocol LipEarJointContext: LipJoin.AcousticScoring {
    /// Number of 80 ms encoder frames available in this pass.
    var frameCount: Int { get }
    /// `true` iff this encoder projection came from a pass with Voice Lock
    /// (Target-Speaker FastConformer conditioning) active.
    var usedVoiceLock: Bool { get }
    /// Precomputed vocabulary index (`LipJoin.AcousticIndex`) cached once per
    /// loaded acoustic model so `LipJoin.choose` never rescans pieces per take.
    var pieceIndex: LipJoin.AcousticIndex { get }
}
