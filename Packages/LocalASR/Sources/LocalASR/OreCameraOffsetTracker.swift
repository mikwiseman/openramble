import DictationCore
import Foundation
import ORE

/// On-device running per-(camera, microphone) clock offset estimator backed by
/// `ORE`'s zero-allocation `ore_sync_offset` C engine.
///
/// Guarantees:
/// - Single contiguous `ore_sync` arena reused across takes (zero heap alloc
///   inside the C estimator while running).
/// - Runs strictly post-landing off the main thread (`< 15 ms` for 10 s takes).
/// - Snapshots `applied_shift_ms` ONCE before a take starts; never changes
///   offset mid-take; steps by at most `maxStepMs` (40 ms) per confident take.
/// - Persists ONLY `{device_hash, shift_ms, spread_ms, count, recent_ring}` with
///   a CRC32 checksum (`camera_offsets.orso`, <= 1.2 KB) — never pictures,
///   sound, words, dates, or raw device names.
public final class OreCameraOffsetTracker: CameraOffsetTracking, @unchecked Sendable {
    public static let storeFilename = "camera_offsets.orso"

    private let lock = NSLock()
    private let model: OpaquePointer?
    private let session: OpaquePointer?
    private let storageDirectory: URL
    private let storeFileURL: URL
    private let config: ore_sync_offset_config
    private let now: @Sendable () -> Date
    private var store: ore_sync_offset_store
    private var lastUsageTouch: Date?
    private var forgetGeneration: UInt64 = 0

    public let isAvailable: Bool

    public init(
        syncWeightsPath: LipReadingPolicy.LocalModelPath?,
        storageDirectory: URL,
        policyConfig: CameraOffsetPolicy.Configuration = .default,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storageDirectory = storageDirectory
        self.storeFileURL = storageDirectory.appendingPathComponent(Self.storeFilename, isDirectory: false)
        self.now = now
        _ = Self.pruneIfExpired(in: storageDirectory, now: now())
        LocalFile.hardenPrivateDirectoryContents(at: storageDirectory)
        var cCfg = ore_sync_offset_default_config()
        cCfg.min_takes = UInt32(policyConfig.minTakes)
        cCfg.max_spread_ms = Float(policyConfig.maxSpreadMs)
        cCfg.max_step_ms = Float(policyConfig.maxStepMs)
        cCfg.min_certainty = Float(policyConfig.minCertainty)
        cCfg.min_peak_corr = Float(policyConfig.minPeakCorr)
        cCfg.min_peak_margin = Float(policyConfig.minPeakMargin)
        cCfg.min_seen_frames = Int32(policyConfig.minSeenFrames)
        cCfg.min_active_frames = Int32(policyConfig.minActiveFrames)
        self.config = cCfg

        var loadedStore = ore_sync_offset_store()
        ore_sync_offset_store_init(&loadedStore)
        var loadErr: UnsafePointer<CChar>?
        _ = storeFileURL.path.withCString { cPath in
            ore_sync_offset_store_load(&loadedStore, cPath, &loadErr)
        }
        self.store = loadedStore

        guard let syncWeightsPath else {
            self.model = nil
            self.session = nil
            self.isAvailable = false
            return
        }
        var errPtr: UnsafePointer<CChar>?
        let loadedModel = syncWeightsPath.path.withCString { cPath in
            ore_sync_model_open(cPath, &errPtr)
        }
        guard let loadedModel, let openedSession = ore_sync_open(loadedModel) else {
            if let loadedModel { ore_sync_model_close(loadedModel) }
            self.model = nil
            self.session = nil
            self.isAvailable = false
            return
        }
        self.model = loadedModel
        self.session = openedSession
        self.isAvailable = true
    }

    /// Memory-backed initializer for deterministic tests without writing weight files.
    public init(
        syncWeightsData: Data,
        storageDirectory: URL,
        policyConfig: CameraOffsetPolicy.Configuration = .default,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storageDirectory = storageDirectory
        self.storeFileURL = storageDirectory.appendingPathComponent(Self.storeFilename, isDirectory: false)
        self.now = now
        _ = Self.pruneIfExpired(in: storageDirectory, now: now())
        LocalFile.hardenPrivateDirectoryContents(at: storageDirectory)
        var cCfg = ore_sync_offset_default_config()
        cCfg.min_takes = UInt32(policyConfig.minTakes)
        cCfg.max_spread_ms = Float(policyConfig.maxSpreadMs)
        cCfg.max_step_ms = Float(policyConfig.maxStepMs)
        cCfg.min_certainty = Float(policyConfig.minCertainty)
        cCfg.min_peak_corr = Float(policyConfig.minPeakCorr)
        cCfg.min_peak_margin = Float(policyConfig.minPeakMargin)
        cCfg.min_seen_frames = Int32(policyConfig.minSeenFrames)
        cCfg.min_active_frames = Int32(policyConfig.minActiveFrames)
        self.config = cCfg

        var loadedStore = ore_sync_offset_store()
        ore_sync_offset_store_init(&loadedStore)
        var loadErr: UnsafePointer<CChar>?
        _ = storeFileURL.path.withCString { cPath in
            ore_sync_offset_store_load(&loadedStore, cPath, &loadErr)
        }
        self.store = loadedStore

        var errPtr: UnsafePointer<CChar>?
        let loadedModel: OpaquePointer? = syncWeightsData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return ore_sync_model_open_memory(base, raw.count, &errPtr)
        }
        guard let loadedModel, let openedSession = ore_sync_open(loadedModel) else {
            if let loadedModel { ore_sync_model_close(loadedModel) }
            self.model = nil
            self.session = nil
            self.isAvailable = false
            return
        }
        self.model = loadedModel
        self.session = openedSession
        self.isAvailable = true
    }

    deinit {
        if let session { ore_sync_close(session) }
        if let model { ore_sync_model_close(model) }
    }

    public var storePath: String { storeFileURL.path }

    /// Removes `camera_offsets.orso` (and the directory if now empty) whenever
    /// it has gone at least 90 days without use. Safe when the folder or file
    /// does not exist; never creates `storageDirectory`.
    @discardableResult
    public static func pruneIfExpired(in storageDirectory: URL, now: Date = Date()) -> Bool {
        let fm = FileManager.default
        let fileURL = storageDirectory.appendingPathComponent(Self.storeFilename, isDirectory: false)
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let modified = attrs[.modificationDate] as? Date,
              CameraOffsetPolicy.isExpired(lastUsed: modified, now: now) else {
            return false
        }
        try? fm.removeItem(at: fileURL)
        if let items = try? fm.contentsOfDirectory(at: storageDirectory, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.contains(".orso.tmp.") {
                try? fm.removeItem(at: item)
            }
        }
        if (try? fm.contentsOfDirectory(atPath: storageDirectory.path).isEmpty) == true {
            try? fm.removeItem(at: storageDirectory)
        }
        return true
    }

    public func snapshot(cameraUID: String?, microphoneUID: String?) -> CameraOffsetSnapshot {
        let currentTime = now()
        let hash = Self.pairHash(cameraUID: cameraUID, microphoneUID: microphoneUID)
        return lock.withLock {
            if Self.pruneIfExpired(in: storageDirectory, now: currentTime) {
                ore_sync_offset_store_clear(&store)
                lastUsageTouch = nil
                return .inactive
            }
            guard isAvailable else { return .inactive }
            let snap = Self.queryLocked(store: &store, hash: hash)
            if snap.isActive {
                touchUsageLocked(at: currentTime)
            }
            return snap
        }
    }

    public func observeAndPersist(
        samples: [Float],
        sampleRate: Int,
        capture: EyesLearningCapture,
        microphoneUID: String?,
        allowPersist: @escaping @Sendable () -> Bool = { true }
    ) -> CameraOffsetObservation? {
        guard isAvailable, let session, allowPersist(),
              sampleRate > 0, !samples.isEmpty, !capture.syncFrames.isEmpty else {
            return nil
        }

        let started = ContinuousClock.now
        let pcm16k = sampleRate == Int(ORE_SYNC_SAMPLE_RATE)
            ? samples
            : Self.resampleLinear(samples, from: sampleRate, to: Int(ORE_SYNC_SAMPLE_RATE))

        // Resample RAW (unshifted) sync frames strictly by timestamp onto the
        // 25 Hz (40 ms) timeline anchored at `capture.audioStartTime`, skipping
        // repeated identical frames so we always measure the true hardware lag.
        let hop = Int(ORE_SYNC_HOP_SAMPLES)
        let nFrames = min(max(1, (pcm16k.count + hop - 1) / hop), 7_500)
        let mouthPx = Int(ORE_SYNC_MOUTH_PIXELS)
        var mouths = [UInt8](repeating: 0, count: nFrames * mouthPx)
        var seen = [UInt8](repeating: 0, count: nFrames)
        var points = [ore_sync_mouth_points](repeating: ore_sync_mouth_points(opening: 0, width: 0.25), count: nFrames)
        var bestDist = [Double](repeating: .infinity, count: nFrames)

        let grid = LipPictureGrid(start: capture.audioStartTime, fps: 25.0)
        var prevMouth: [UInt8]?
        for f in capture.syncFrames {
            guard f.timestampSeconds.isFinite else { continue }
            if f.seen, f.mouth18x14.count == mouthPx {
                if let prev = prevMouth, EyesFreshnessGuard.meanAbsDiff(f.mouth18x14, prev) <= CameraCheck.repeatFrameMaxMAE {
                    continue
                }
                prevMouth = f.mouth18x14
            } else {
                prevMouth = nil
            }
            guard let slot = grid.slot(at: f.timestampSeconds), slot >= 0, slot < nFrames else { continue }
            let dist = grid.distance(of: f.timestampSeconds, from: slot)
            guard dist < bestDist[slot] else { continue }
            bestDist[slot] = dist
            let dst = slot * mouthPx
            if f.seen, f.mouth18x14.count == mouthPx {
                mouths.replaceSubrange(dst..<(dst + mouthPx), with: f.mouth18x14)
                seen[slot] = 1
                points[slot] = ore_sync_mouth_points(opening: f.opening, width: f.width)
            } else {
                mouths.replaceSubrange(dst..<(dst + mouthPx), with: repeatElement(UInt8(0), count: mouthPx))
                seen[slot] = 0
                points[slot] = ore_sync_mouth_points(opening: 0, width: 0.25)
            }
        }

        let hash = Self.pairHash(cameraUID: capture.cameraUID, microphoneUID: microphoneUID)
        var cRes = ore_sync_offset_result()
        var cCfg = config
        var shouldSave = false

        let currentTime = now()
        let startGeneration: UInt64 = lock.withLock { forgetGeneration }
        let (ok, updated): (Bool, CameraOffsetSnapshot) = lock.withLock {
            if Self.pruneIfExpired(in: storageDirectory, now: currentTime) {
                ore_sync_offset_store_clear(&store)
                lastUsageTouch = nil
            }
            let status: ore_status = pcm16k.withUnsafeBufferPointer { pcmBuf in
                mouths.withUnsafeBufferPointer { mBuf in
                    seen.withUnsafeBufferPointer { sBuf in
                        points.withUnsafeBufferPointer { pBuf in
                            ore_sync_offset_estimate_raw_f32(
                                session,
                                pcmBuf.baseAddress,
                                Int32(pcmBuf.count),
                                mBuf.baseAddress,
                                sBuf.baseAddress,
                                pBuf.baseAddress,
                                Int32(nFrames),
                                &cCfg,
                                &cRes
                            )
                        }
                    }
                }
            }
            guard status == ORE_OK else {
                return (false, Self.queryLocked(store: &store, hash: hash))
            }
            if cRes.is_sure != 0, allowPersist(), forgetGeneration == startGeneration {
                let accepted = ore_sync_offset_store_observe(&store, hash, &cRes, &cCfg, nil)
                shouldSave = (accepted != 0)
            }
            let snap = Self.queryLocked(store: &store, hash: hash)
            return (true, snap)
        }

        guard ok else { return nil }
        if shouldSave, allowPersist() {
            saveStoreBestEffort(at: currentTime, expectedGeneration: startGeneration)
        }

        let elapsed = started.duration(to: ContinuousClock.now)
        let costMs = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
        return CameraOffsetObservation(
            shiftMs: Double(cRes.shift_ms),
            certainty: Double(cRes.certainty),
            isSure: cRes.is_sure != 0,
            peakCorr: Double(cRes.peak_corr),
            zeroCorr: Double(cRes.zero_corr),
            computeCostMs: costMs,
            updatedSnapshot: updated
        )
    }

    public func forgetAll() throws {
        lock.withLock {
            forgetGeneration &+= 1
            ore_sync_offset_store_clear(&store)
            lastUsageTouch = nil
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: storeFileURL.path) {
            try fm.removeItem(at: storeFileURL)
        }
        if let items = try? fm.contentsOfDirectory(at: storageDirectory, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.contains(".orso.tmp.") {
                try? fm.removeItem(at: item)
            }
        }
        if (try? fm.contentsOfDirectory(atPath: storageDirectory.path).isEmpty) == true {
            try? fm.removeItem(at: storageDirectory)
        }
    }

    private func touchUsageLocked(at timestamp: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storeFileURL.path) else { return }
        if let lastUsageTouch, abs(timestamp.timeIntervalSince(lastUsageTouch)) < 86_400 {
            return
        }
        try? fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: storeFileURL.path)
        lastUsageTouch = timestamp
    }

    private func saveStoreBestEffort(at timestamp: Date, expectedGeneration: UInt64) {
        let dir = storeFileURL.deletingLastPathComponent()
        let saved: Bool = lock.withLock {
            guard forgetGeneration == expectedGeneration else { return false }
            _ = try? LocalFile.ensurePrivateDirectory(at: dir)
            var errPtr: UnsafePointer<CChar>?
            let rc = storeFileURL.path.withCString { cPath in
                ore_sync_offset_store_save(&store, cPath, &errPtr)
            }
            guard rc == ORE_OK else { return false }
            try? FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: storeFileURL.path)
            lastUsageTouch = timestamp
            return true
        }
        if saved {
            LocalFile.hardenPrivateFile(at: storeFileURL)
        }
    }

    private static func pairHash(cameraUID: String?, microphoneUID: String?) -> UInt64 {
        let cam = cameraUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "default-camera"
        let mic = microphoneUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "default-microphone"
        return cam.withCString { cCam in
            mic.withCString { cMic in
                ore_sync_offset_pair_hash(cCam, cMic)
            }
        }
    }

    private static func queryLocked(store: inout ore_sync_offset_store, hash: UInt64) -> CameraOffsetSnapshot {
        var shift: Float = 0
        var spread: Float = 0
        var count: UInt32 = 0
        let active = ore_sync_offset_store_query(&store, hash, &shift, &spread, &count)
        return CameraOffsetSnapshot(
            isActive: active != 0,
            appliedShiftMs: Double(shift),
            spreadMs: Double(spread),
            count: Int(count)
        )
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
