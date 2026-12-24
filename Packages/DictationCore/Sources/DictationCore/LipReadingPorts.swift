import Foundation

/// Process-wide monotonic clock in seconds backed by `ContinuousClock`.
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

/// Compact in-memory `96 x 96` lip and face cuts extracted from one camera picture.
///
/// At 25 fps, two `96 x 96` 8-bit grayscale cuts cost `460,800` bytes/s
/// (`< 0.5 MB/s`), compared to ~1.7 GB/min for raw frames. Frames where no face
/// was detected keep empty pixel arrays (0 bytes) and `faceSeen == false`, never
/// a frozen copy of an earlier picture.
public struct LipCutFrame: Sendable, Equatable {
    public static let cropSize = LipCropSequence.cropSize
    public static let pixelsPerCrop = LipCropSequence.pixelsPerFrame
    /// Bytes stored per seen frame: two 96 x 96 8-bit cuts (18,432 bytes).
    public static let bytesPerSeenFrame = pixelsPerCrop * 2
    /// Steady-state memory rate at 25 fps: 460,800 bytes/s (< 0.5 MB/s).
    public static let maxBytesPerSecond = Int(LipCropSequence.targetFPS) * bytesPerSeenFrame

    public let timestampSeconds: Double
    /// `96 x 96` grayscale mouth crop when `faceSeen == true`, empty otherwise.
    public let lip: [UInt8]
    /// `96 x 96` grayscale face crop when `faceSeen == true`, empty otherwise.
    public let face: [UInt8]
    /// `true` only when a face was actually detected in this camera picture.
    public let faceSeen: Bool

    public init(
        timestampSeconds: Double,
        lip: [UInt8],
        face: [UInt8],
        faceSeen: Bool
    ) {
        self.timestampSeconds = timestampSeconds
        self.lip = faceSeen ? lip : []
        self.face = faceSeen ? face : []
        self.faceSeen = faceSeen
    }

    public static func unseen(at timestampSeconds: Double) -> LipCutFrame {
        LipCutFrame(timestampSeconds: timestampSeconds, lip: [], face: [], faceSeen: false)
    }

    public var byteCount: Int { lip.count + face.count }

    public var isValid: Bool {
        guard timestampSeconds.isFinite else { return false }
        if faceSeen {
            return lip.count == Self.pixelsPerCrop && face.count == Self.pixelsPerCrop
        }
        return lip.isEmpty && face.isEmpty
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

    public init(
        frameCount: Int,
        lip: [UInt8],
        face: [UInt8],
        faceSeen: [Bool],
        firstFrameTimestamp: Double
    ) {
        self.frameCount = frameCount
        self.lip = lip
        self.face = face
        self.faceSeen = faceSeen
        self.firstFrameTimestamp = firstFrameTimestamp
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
        return LipCropSequence(
            frameCount: subCount,
            lip: Array(lip[byteStart..<byteEnd]),
            face: Array(face[byteStart..<byteEnd]),
            faceSeen: subSeen,
            firstFrameTimestamp: firstFrameTimestamp + Double(frameRange.lowerBound) / Self.targetFPS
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

/// Reads the lips of one take at a time and joins them with what was heard.
///
/// Every call names its take, and the newest take has the reader. What an older
/// or cancelled take still asks for is refused at once, so it can neither make
/// the newer one wait nor disturb it.
public protocol LipPieceJoining: Sendable {
    /// Whether the local lip-reader model and acoustic scorer are ready.
    var isReady: Bool { get async }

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
}

extension LipPieceJoining {
    public func beginTake(session: DictationSessionID, gridStart: Double) async {}
    public func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {}
    public func cancelTake(session: DictationSessionID) async {}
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
