import Foundation

/// Pure policy governing when and how a learned per-(camera, microphone) clock
/// offset is applied across Eyes, seeing Lock, and lip lessons.
///
/// Sign convention (matches `ore_sync_offset.h`):
/// - `shiftMs > 0` means the camera lags behind the microphone (camera pictures
///   arrive/are stamped later than the sound).
/// - `EyesTakeTimeline` maps camera time onto the microphone clock via
///   `t_mic = t_cam + cameraClockOffset`.
/// - Therefore `cameraClockOffsetSeconds = -shiftMs / 1000.0`.
public enum CameraOffsetPolicy {
    public struct Configuration: Sendable, Equatable {
        /// Minimum confident takes before trusting and applying the offset.
        public let minTakes: Int
        /// Maximum MAD spread (ms) across recent takes to count as steady.
        public let maxSpreadMs: Double
        /// Maximum offset step applied per take (ms, 1 grid frame = 40 ms).
        public let maxStepMs: Double
        /// Minimum single-take PSR certainty to accept into the running store.
        public let minCertainty: Double
        /// Minimum combined correlation peak height.
        public let minPeakCorr: Double
        /// Minimum margin over the strongest off-peak sidelobe.
        public let minPeakMargin: Double
        /// Minimum seen 40 ms frames in a take.
        public let minSeenFrames: Int
        /// Minimum active speech+seen 40 ms frames in a take.
        public let minActiveFrames: Int

        public static let `default` = Configuration()

        public init(
            minTakes: Int = 3,
            maxSpreadMs: Double = 35.0,
            maxStepMs: Double = 40.0,
            minCertainty: Double = 3.5,
            minPeakCorr: Double = 0.14,
            minPeakMargin: Double = 0.05,
            minSeenFrames: Int = 35,
            minActiveFrames: Int = 25
        ) {
            self.minTakes = max(1, minTakes)
            self.maxSpreadMs = max(0, maxSpreadMs)
            self.maxStepMs = max(1.0, maxStepMs)
            self.minCertainty = max(0, minCertainty)
            self.minPeakCorr = max(0, minPeakCorr)
            self.minPeakMargin = max(0, minPeakMargin)
            self.minSeenFrames = max(1, minSeenFrames)
            self.minActiveFrames = max(1, minActiveFrames)
        }
    }

    /// Number of unused days after which `camera_offsets.orso` expires and is removed.
    public static let maxUnusedDays: Int = 90
    public static let maxUnusedAgeSeconds: TimeInterval = TimeInterval(maxUnusedDays) * 86_400

    /// Returns `true` when `camera_offsets.orso` has gone at least 90 days without use.
    public static func isExpired(lastUsed: Date, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(lastUsed)
        guard age.isFinite else { return false }
        return age >= maxUnusedAgeSeconds
    }

    /// Converts an `ore_sync_offset` delay (`+` = camera late behind sound) into
    /// `EyesTakeTimeline.cameraClockOffset` (`t_mic = t_cam + cameraClockOffset`).
    public static func cameraClockOffsetSeconds(forShiftMs shiftMs: Double) -> Double {
        guard shiftMs.isFinite, abs(shiftMs) <= 480.0 else { return 0 }
        return -shiftMs / 1000.0
    }

    /// Pure gating rule: returns a non-zero clock offset ONLY when the hidden
    /// camera switch is on, the platform supports it, and the stored pair is
    /// sure and steady. Always returns `0` otherwise so switch-off calls differ
    /// by zero bytes.
    public static func appliedClockOffsetSeconds(
        isSwitchOn: Bool,
        isPlatformSupported: Bool,
        snapshot: CameraOffsetSnapshot
    ) -> Double {
        guard isSwitchOn, isPlatformSupported, snapshot.isActive else { return 0 }
        return cameraClockOffsetSeconds(forShiftMs: snapshot.appliedShiftMs)
    }
}

/// Immutable per-take snapshot of the trusted offset for one `(camera, mic)`
/// pair. Taken ONCE before a take begins so the offset never changes mid-take.
public struct CameraOffsetSnapshot: Sendable, Equatable {
    public let isActive: Bool
    public let appliedShiftMs: Double
    public let spreadMs: Double
    public let count: Int
    public let cameraClockOffsetSeconds: Double

    public static let inactive = CameraOffsetSnapshot(
        isActive: false,
        appliedShiftMs: 0,
        spreadMs: 0,
        count: 0
    )

    public init(
        isActive: Bool,
        appliedShiftMs: Double,
        spreadMs: Double,
        count: Int
    ) {
        let valid = isActive && appliedShiftMs.isFinite && abs(appliedShiftMs) <= 480.0
        self.isActive = valid
        self.appliedShiftMs = valid ? appliedShiftMs : 0
        self.spreadMs = spreadMs.isFinite && spreadMs >= 0 ? spreadMs : 0
        self.count = max(0, count)
        self.cameraClockOffsetSeconds = valid
            ? CameraOffsetPolicy.cameraClockOffsetSeconds(forShiftMs: appliedShiftMs)
            : 0
    }
}

/// Result of running the post-take offset estimator on one completed take.
public struct CameraOffsetObservation: Sendable, Equatable {
    public let shiftMs: Double
    public let certainty: Double
    public let isSure: Bool
    public let peakCorr: Double
    public let zeroCorr: Double
    public let computeCostMs: Double
    public let updatedSnapshot: CameraOffsetSnapshot

    public init(
        shiftMs: Double,
        certainty: Double,
        isSure: Bool,
        peakCorr: Double,
        zeroCorr: Double,
        computeCostMs: Double,
        updatedSnapshot: CameraOffsetSnapshot
    ) {
        self.shiftMs = shiftMs
        self.certainty = certainty
        self.isSure = isSure
        self.peakCorr = peakCorr
        self.zeroCorr = zeroCorr
        self.computeCostMs = computeCostMs
        self.updatedSnapshot = updatedSnapshot
    }
}

/// Port for querying and updating per-(camera, microphone) clock offsets.
/// Implemented in `LocalASR` (`OreCameraOffsetTracker`) on top of `ore_sync_offset`.
public protocol CameraOffsetTracking: Sendable {
    var isAvailable: Bool { get }

    /// Snapshots the currently trusted offset for `(cameraUID, microphoneUID)`.
    /// Call ONCE before a take begins; never mutate mid-take.
    func snapshot(cameraUID: String?, microphoneUID: String?) -> CameraOffsetSnapshot

    /// Estimates the absolute camera/mic shift from a landed take's unshifted
    /// sync frames and 16 kHz audio, updates the running robust store when sure,
    /// and saves atomically (`ORSO01`, hash/shift/spread/count only) only while
    /// `allowPersist()` returns `true` (i.e. while the camera row is still on).
    func observeAndPersist(
        samples: [Float],
        sampleRate: Int,
        capture: EyesLearningCapture,
        microphoneUID: String?,
        allowPersist: @escaping @Sendable () -> Bool
    ) -> CameraOffsetObservation?

    /// Deletes all saved per-pair offsets from memory and disk.
    func forgetAll() throws
}

public extension CameraOffsetTracking {
    func observeAndPersist(
        samples: [Float],
        sampleRate: Int,
        capture: EyesLearningCapture,
        microphoneUID: String?
    ) -> CameraOffsetObservation? {
        observeAndPersist(
            samples: samples,
            sampleRate: sampleRate,
            capture: capture,
            microphoneUID: microphoneUID,
            allowPersist: { true }
        )
    }
}
