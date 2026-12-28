import DictationCore
import Foundation
import ORE

/// On-device adapter wrapping `ORE`'s C11 `ore_mine_*` engine for personal
/// lip adaptation ("Ramble learns your lips", `in/FORM.md`).
///
/// Responsibilities:
/// - Loads and validates one `ORMINE01` form file (`D = 512` -> `D+1 = 513`,
///   `K <= 256`, 1 or 2 encoder taps + fixed projection tables, `mean`, `lambda`,
///   `min_steps`, `max_age_days`, `judge_margin`, `half_life_seconds`, `holdout_every`).
/// - Keeps per-camera, per-speech-mode (`normal` / `whisper`) second-order sums
///   (`S = sum x'x` upper tri in double, `T = sum x'z`, `tr_Szz`, counts, integer
///   UTC calendar days) in atomic checksummed `ORMSUM01` files named only by a
///   digest of the camera key (~1.58 MB per bucket at D=512, K=256).
/// - Solves a personal `"half"` linear layer pulled toward the untouched shipped
///   `mouth.eyes` via double-precision Cholesky, judges on held-out sums, and
///   atomically writes a personal copy of `mouth.eyes` with identical format,
///   sizes, and speed (or removes the personal copy immediately if rejected or
///   forgotten, bringing back the untouched shipped file).
public final class OreLipLearner: LipMapAdapting, @unchecked Sendable {
    public static let formFileNames: [String] = ["mouth.ormine"]

    public struct TapPackSpec: Sendable {
        public let layer: Int
        public let srcDim: Int
        public let outDim: Int
        public let weights: [Float]?
        public let bias: [Float]?

        public init(
            layer: Int,
            srcDim: Int,
            outDim: Int,
            weights: [Float]? = nil,
            bias: [Float]? = nil
        ) {
            self.layer = layer
            self.srcDim = srcDim
            self.outDim = outDim
            self.weights = weights
            self.bias = bias
        }
    }

    private struct BucketKey: Hashable {
        let cameraHash: String
        let mode: LearnLipsPolicy.SpeechMode
    }

    private final class BucketEntry {
        var train: OpaquePointer  // ore_mine_sums *
        var val: OpaquePointer    // ore_mine_sums *
        var map: OpaquePointer?   // ore_mine_map *
        var takeCount: UInt64 = 0
        var isPersonalMapInUse: Bool = false
        var learnedSeconds: Double = 0
        var effectiveSeconds: Double = 0
        var lastDateDays: Int32 = 0

        init(train: OpaquePointer, val: OpaquePointer) {
            self.train = train
            self.val = val
        }

        deinit {
            if let map { ore_mine_map_close(map) }
            ore_mine_sums_free(train)
            ore_mine_sums_free(val)
        }
    }

    private let form: OpaquePointer  // ore_mine_form *
    private let shippedEyesPath: LipReadingPolicy.LocalModelPath?
    private let storageDirectory: URL
    private let lock = NSLock()
    private var buckets: [BucketKey: BucketEntry] = [:]

    public let isFormLoaded: Bool = true
    public let halfInputDimension: Int
    public let targetDimension: Int
    public let tapLayers: [Int]
    public let tapSourceDimensions: [Int]
    public let tapOutputDimensions: [Int]
    public let minSteps: UInt32
    public let maxAgeDays: UInt32
    public let holdoutEvery: Int
    public let halfLifeSeconds: Double
    public let stepSeconds: Double
    public let formCRC32: UInt32

    public init?(
        formPath: LipReadingPolicy.LocalModelPath,
        shippedEyesPath: LipReadingPolicy.LocalModelPath? = nil,
        storageDirectory: URL
    ) {
        var err: UnsafePointer<CChar>?
        guard let opened = formPath.path.withCString({ ore_mine_form_open($0, &err) }) else {
            return nil
        }
        guard shippedEyesPath != nil || ore_mine_form_has_prior(opened) != 0 else {
            ore_mine_form_close(opened)
            return nil
        }
        self.form = opened
        self.shippedEyesPath = shippedEyesPath
        self.storageDirectory = storageDirectory
        self.halfInputDimension = Int(ore_mine_form_dim(opened))
        self.targetDimension = Int(ore_mine_form_target_dim(opened))
        let nTaps = Int(ore_mine_form_tap_count(opened))
        self.tapLayers = (0..<nTaps).map { Int(ore_mine_form_tap_layer(opened, Int32($0))) }
        self.tapSourceDimensions = (0..<nTaps).map { Int(ore_mine_form_tap_src_dim(opened, Int32($0))) }
        self.tapOutputDimensions = (0..<nTaps).map { Int(ore_mine_form_tap_out_dim(opened, Int32($0))) }
        self.minSteps = ore_mine_form_min_steps(opened)
        self.maxAgeDays = ore_mine_form_max_age_days(opened)
        self.holdoutEvery = max(2, Int(ore_mine_form_holdout_every(opened)))
        self.halfLifeSeconds = Double(ore_mine_form_half_life_seconds(opened))
        self.stepSeconds = Double(ore_mine_form_step_ms(opened)) / 1000.0
        self.formCRC32 = ore_mine_form_crc32(opened)
        LocalFile.hardenPrivateDirectoryContents(at: storageDirectory)
    }

    public init?(
        formData: Data,
        shippedEyesPath: LipReadingPolicy.LocalModelPath? = nil,
        storageDirectory: URL
    ) {
        var err: UnsafePointer<CChar>?
        let opened: OpaquePointer? = formData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return ore_mine_form_open_memory(base, raw.count, &err)
        }
        guard let opened else { return nil }
        guard shippedEyesPath != nil || ore_mine_form_has_prior(opened) != 0 else {
            ore_mine_form_close(opened)
            return nil
        }
        self.form = opened
        self.shippedEyesPath = shippedEyesPath
        self.storageDirectory = storageDirectory
        self.halfInputDimension = Int(ore_mine_form_dim(opened))
        self.targetDimension = Int(ore_mine_form_target_dim(opened))
        let nTaps = Int(ore_mine_form_tap_count(opened))
        self.tapLayers = (0..<nTaps).map { Int(ore_mine_form_tap_layer(opened, Int32($0))) }
        self.tapSourceDimensions = (0..<nTaps).map { Int(ore_mine_form_tap_src_dim(opened, Int32($0))) }
        self.tapOutputDimensions = (0..<nTaps).map { Int(ore_mine_form_tap_out_dim(opened, Int32($0))) }
        self.minSteps = ore_mine_form_min_steps(opened)
        self.maxAgeDays = ore_mine_form_max_age_days(opened)
        self.holdoutEvery = max(2, Int(ore_mine_form_holdout_every(opened)))
        self.halfLifeSeconds = Double(ore_mine_form_half_life_seconds(opened))
        self.stepSeconds = Double(ore_mine_form_step_ms(opened)) / 1000.0
        self.formCRC32 = ore_mine_form_crc32(opened)
        LocalFile.hardenPrivateDirectoryContents(at: storageDirectory)
    }

    deinit {
        lock.withLock {
            buckets.removeAll()
        }
        ore_mine_form_close(form)
    }

    /// Probes standard local folders beside the `.eyes` file and active voice
    /// model for an `ORMINE01` form file. Returns `nil` quietly when absent.
    public static func existingFormPath(
        beside eyesPath: LipReadingPolicy.LocalModelPath?,
        modelDirectory: URL?,
        modelsRoot: URL?
    ) -> LipReadingPolicy.LocalModelPath? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let eyesPath {
            candidates.append(eyesPath.path + ".ormine")
            let eyesURL = URL(fileURLWithPath: eyesPath.path)
            let stem = eyesURL.deletingPathExtension().path
            if stem != eyesPath.path {
                candidates.append(stem + ".ormine")
            }
            let eyesDir = eyesURL.deletingLastPathComponent()
            for name in formFileNames {
                candidates.append(eyesDir.appending(path: name, directoryHint: .notDirectory).path)
            }
        }
        var dirs: [URL] = []
        if let modelDirectory { dirs.append(modelDirectory) }
        if let modelsRoot {
            if let lipsManifest = try? ModelManifest.bundledLips(),
               let managedDir = ModelInstallLayout.readyEngineDirectory(manifests: [lipsManifest], root: modelsRoot) {
                dirs.append(managedDir)
            }
            dirs.append(modelsRoot.appending(path: "Eyes", directoryHint: .isDirectory))
            dirs.append(modelsRoot)
        }
        for dir in dirs {
            for name in formFileNames {
                candidates.append(dir.appending(path: name, directoryHint: .notDirectory).path)
            }
        }
        for raw in candidates {
            guard let valid = LipReadingPolicy.LocalModelPath(raw),
                  fm.fileExists(atPath: valid.path) else {
                continue
            }
            var err: UnsafePointer<CChar>?
            if let probed = valid.path.withCString({ ore_mine_form_open($0, &err) }) {
                ore_mine_form_close(probed)
                return valid
            }
        }
        return nil
    }

    /// Deterministic 16-hex-character filename stem from a camera key so no raw
    /// hardware identifier or user-visible string is ever written to filenames.
    public static func cameraDigest(for cameraKey: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in cameraKey.utf8 {
            h ^= UInt64(byte)
            h &*= 0x100000001b3
        }
        h ^= h >> 33
        h &*= 0xff51afd7ed558ccd
        h ^= h >> 33
        h &*= 0xc4ceb9fe1a85ec53
        h ^= h >> 33
        return String(format: "%016llx", h)
    }

    public func storeFileURL(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> URL {
        let digest = Self.cameraDigest(for: cameraKey)
        let suffix = mode == .whisper ? "whisper" : "normal"
        return storageDirectory.appending(path: "cam-\(digest)-\(suffix).ormsum", directoryHint: .notDirectory)
    }

    public func personalEyesFileURL(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> URL {
        let digest = Self.cameraDigest(for: cameraKey)
        let suffix = mode == .whisper ? "whisper" : "normal"
        return storageDirectory.appending(path: "cam-\(digest)-\(suffix).eyes", directoryHint: .notDirectory)
    }

    // MARK: - LipMapAdapting

    public func personalEyesModelPath(
        cameraKey: String,
        mode: LearnLipsPolicy.SpeechMode
    ) -> LipReadingPolicy.LocalModelPath? {
        guard mode == .normal else { return nil }
        let today = LearnLipsPolicy.utcCalendarDay()
        return lock.withLock {
            guard let entry = loadEntryLocked(cameraKey: cameraKey, mode: mode, createIfMissing: false, todayDateDays: today),
                  entry.isPersonalMapInUse else {
                return nil
            }
            if ore_mine_sums_is_expired(form, entry.train, today) != 0
                || ore_mine_sums_is_expired(form, entry.val, today) != 0 {
                entry.isPersonalMapInUse = false
                removePersonalEyesFiles(cameraKey: cameraKey, mode: mode)
                return nil
            }
            let url = personalEyesFileURL(cameraKey: cameraKey, mode: mode)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }
            LocalFile.hardenPrivateFile(at: url)
            LocalFile.hardenPrivateFile(at: URL(fileURLWithPath: url.path + ".e1"))
            return LipReadingPolicy.LocalModelPath(url.path)
        }
    }

    /// Evaluates the solved personal `"half"` layer directly in memory (`W_new * h + b_new`)
    /// when a personal map is active for `(cameraKey, mode)`. Useful for tests and diagnostics.
    public func predict(
        halfInputs: [Float],
        stepCount: Int,
        cameraKey: String,
        mode: LearnLipsPolicy.SpeechMode
    ) -> [Float]? {
        guard stepCount > 0, halfInputs.count == stepCount * halfInputDimension else { return nil }
        return lock.withLock {
            guard let entry = loadEntryLocked(
                cameraKey: cameraKey, mode: mode, createIfMissing: false,
                todayDateDays: LearnLipsPolicy.utcCalendarDay()
            ),
                  entry.isPersonalMapInUse,
                  let map = entry.map else {
                return nil
            }
            var out = [Float](repeating: 0, count: stepCount * targetDimension)
            let rc: ore_status = halfInputs.withUnsafeBufferPointer { hBuf in
                out.withUnsafeMutableBufferPointer { zBuf in
                    guard let hb = hBuf.baseAddress, let zb = zBuf.baseAddress else { return ORE_ERR_INVALID }
                    return ore_mine_map_predict(
                        map, hb, Int32(stepCount), Int32(halfInputDimension), zb, Int32(targetDimension)
                    )
                }
            }
            return rc == ORE_OK ? out : nil
        }
    }

    public func runLesson(
        _ input: LearnLipsLessonInput,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> LearnLipsLessonOutcome {
        if isCancelled() { return .interrupted }
        guard input.mode == .normal else { return .skipped(.whisperNotLearned) }

        guard input.halfInputDimension == halfInputDimension,
              input.encoderTaps.count == tapLayers.count else {
            return .failed
        }
        let minTapFrames = input.encoderTaps.map(\.frameCount).min() ?? 0
        let n = min(input.stepCount, minTapFrames)
        guard n > 0, input.halfInputs.count >= n * halfInputDimension else {
            return .failed
        }
        for (i, tap) in input.encoderTaps.enumerated() {
            guard tap.dim == tapSourceDimensions[i], tap.frames.count >= n * tap.dim else {
                return .failed
            }
        }
        if let mask = input.seenMask, mask.count < n {
            return .failed
        }

        // 1. Project 1 or 2 encoder taps into teacher target z(t) ([n][K]) off-lock.
        var projectedZ = [Float](repeating: 0, count: n * targetDimension)
        let projStatus = projectTaps(input.encoderTaps, steps: n, into: &projectedZ)
        guard projStatus == ORE_OK else { return .failed }
        if isCancelled() { return .interrupted }

        // 2. Accumulate this take's delta sums off-lock with x = [h - mean, 1].
        guard let delta = ore_mine_sums_new(Int32(halfInputDimension), Int32(targetDimension)) else {
            return .failed
        }
        defer { ore_mine_sums_free(delta) }

        let meanPtr = ore_mine_form_mean(form)
        let addStatus: ore_status = input.halfInputs.withUnsafeBufferPointer { hBuf in
            projectedZ.withUnsafeBufferPointer { zBuf in
                guard let hBase = hBuf.baseAddress, let zBase = zBuf.baseAddress else { return ORE_ERR_INVALID }
                if let mask = input.seenMask {
                    return mask.withUnsafeBufferPointer { mBuf in
                        ore_mine_sums_add(delta, meanPtr, hBase, zBase, Int32(n), mBuf.baseAddress, input.dateDays)
                    }
                } else {
                    return ore_mine_sums_add(delta, meanPtr, hBase, zBase, Int32(n), nil, input.dateDays)
                }
            }
        }
        guard addStatus == ORE_OK else { return .failed }
        let addedSteps = ore_mine_sums_total_steps(delta)
        guard addedSteps > 0 else { return .skipped(.mouthNotSeenEnough) }
        if isCancelled() { return .interrupted }

        // 3. Clone current (train, val) under lock so work & cancellation stay atomic.
        let snapshot: (train: OpaquePointer, val: OpaquePointer, takeCount: UInt64)? = lock.withLock {
            guard let entry = loadEntryLocked(
                cameraKey: input.cameraKey, mode: input.mode, createIfMissing: true, todayDateDays: input.dateDays
            ),
                  let trClone = ore_mine_sums_clone(entry.train),
                  let vlClone = ore_mine_sums_clone(entry.val) else {
                return nil
            }
            return (trClone, vlClone, entry.takeCount)
        }
        guard let snapshot else { return .failed }
        var trainClone: OpaquePointer? = snapshot.train
        var valClone: OpaquePointer? = snapshot.val
        var solvedMap: OpaquePointer?
        defer {
            if let trainClone { ore_mine_sums_free(trainClone) }
            if let valClone { ore_mine_sums_free(valClone) }
            if let solvedMap { ore_mine_map_close(solvedMap) }
        }

        if isCancelled() { return .interrupted }

        // 4. Reset stale sums if older than form's max_age_days, then fade & merge delta.
        var baseTakeCount = snapshot.takeCount
        if ore_mine_sums_is_expired(form, trainClone, input.dateDays) != 0
            || ore_mine_sums_is_expired(form, valClone, input.dateDays) != 0 {
            ore_mine_sums_reset(trainClone)
            ore_mine_sums_reset(valClone)
            baseTakeCount = 0
        }

        let elapsedSpeech = Double(addedSteps) * stepSeconds
        if halfLifeSeconds > 0 {
            guard ore_mine_sums_fade(trainClone, halfLifeSeconds, elapsedSpeech) == ORE_OK,
                  ore_mine_sums_fade(valClone, halfLifeSeconds, elapsedSpeech) == ORE_OK else {
                return .failed
            }
        }
        let nextTakeCount = baseTakeCount &+ 1
        let wentToHoldout = (nextTakeCount % UInt64(holdoutEvery) == 0)
        let targetSums = wentToHoldout ? valClone : trainClone
        guard ore_mine_sums_merge(targetSums, delta) == ORE_OK else { return .failed }
        if isCancelled() { return .interrupted }

        // 5. Solve personal "half" layer via double-precision Cholesky toward shipped layer.
        guard let candidate = solveCandidate(train: trainClone!) else {
            return .failed
        }
        solvedMap = candidate

        var judge = ore_mine_judge_result()
        guard ore_mine_judge(form, trainClone, valClone, candidate, input.dateDays, &judge) == ORE_OK else {
            return .failed
        }
        if isCancelled() { return .interrupted }

        // 6. Save sums atomically to disk with CRC32 checksum, owner-only rights, and backup exclusion.
        do {
            try LocalFile.ensurePrivateDirectory(at: storageDirectory)
        } catch {
            return .failed
        }
        let fileURL = storeFileURL(cameraKey: input.cameraKey, mode: input.mode)
        let saveRC = fileURL.path.withCString { cPath in
            ore_mine_store_save(
                cPath,
                formCRC32,
                input.mode == .whisper ? 1 : 0,
                nextTakeCount,
                trainClone,
                valClone
            )
        }
        guard saveRC == ORE_OK else { return .failed }
        LocalFile.hardenPrivateFile(at: fileURL)

        // 7. Materialize personal copy of mouth.eyes when judged better, or remove it immediately on rejection/reversion.
        var active = judge.use_personal != 0
        if active, let shipped = shippedEyesPath {
            let personalURL = personalEyesFileURL(cameraKey: input.cameraKey, mode: input.mode)
            var writeErr: UnsafePointer<CChar>?
            let wrc = shipped.path.withCString { sPath in
                personalURL.path.withCString { pPath in
                    ore_mine_eyes_write_personal(sPath, pPath, candidate, &writeErr)
                }
            }
            if wrc != ORE_OK {
                active = false
                removePersonalEyesFiles(cameraKey: input.cameraKey, mode: input.mode)
            } else {
                LocalFile.hardenPrivateFile(at: personalURL)
                LocalFile.hardenPrivateFile(at: URL(fileURLWithPath: personalURL.path + ".e1"))
            }
        } else if !active {
            removePersonalEyesFiles(cameraKey: input.cameraKey, mode: input.mode)
        }

        // 8. Commit updated sums & judged map into live cache unless cancelled mid-flight.
        let totalSteps = ore_mine_sums_total_steps(trainClone) + ore_mine_sums_total_steps(valClone)
        let learnedSec = Double(totalSteps) * stepSeconds
        let effectiveSec = judge.learned_seconds
        let lastDate = max(ore_mine_sums_date_days(trainClone), ore_mine_sums_date_days(valClone))

        let committed: Bool = lock.withLock {
            if isCancelled() { return false }
            let key = BucketKey(cameraHash: Self.cameraDigest(for: input.cameraKey), mode: input.mode)
            let newEntry = BucketEntry(train: trainClone!, val: valClone!)
            newEntry.map = solvedMap
            newEntry.takeCount = nextTakeCount
            newEntry.isPersonalMapInUse = active
            newEntry.learnedSeconds = learnedSec
            newEntry.effectiveSeconds = effectiveSec
            newEntry.lastDateDays = lastDate
            buckets[key] = newEntry
            trainClone = nil
            valClone = nil
            solvedMap = nil
            return true
        }
        guard committed else { return .interrupted }

        let status = LearnLipsStatus(
            learnedSeconds: learnedSec,
            effectiveSeconds: effectiveSec,
            isPersonalMapInUse: active,
            takeCount: nextTakeCount,
            lastDateDays: lastDate,
            cameraKey: input.cameraKey,
            mode: input.mode
        )
        return .learned(status: status, wentToHoldout: wentToHoldout)
    }

    public func status(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> LearnLipsStatus {
        let today = LearnLipsPolicy.utcCalendarDay()
        return lock.withLock {
            guard let entry = loadEntryLocked(
                cameraKey: cameraKey, mode: mode, createIfMissing: false, todayDateDays: today
            ) else {
                return LearnLipsStatus(
                    learnedSeconds: 0, effectiveSeconds: 0, isPersonalMapInUse: false,
                    takeCount: 0, lastDateDays: 0, cameraKey: cameraKey, mode: mode
                )
            }
            return LearnLipsStatus(
                learnedSeconds: entry.learnedSeconds,
                effectiveSeconds: entry.effectiveSeconds,
                isPersonalMapInUse: entry.isPersonalMapInUse,
                takeCount: entry.takeCount,
                lastDateDays: entry.lastDateDays,
                cameraKey: cameraKey,
                mode: mode
            )
        }
    }

    public func summary(forCameraKey cameraKey: String?) -> LearnLipsSummary {
        let today = LearnLipsPolicy.utcCalendarDay()
        return lock.withLock {
            if let cameraKey = LearnLipsPolicy.cameraKey(for: cameraKey) {
                let normal = loadEntryLocked(cameraKey: cameraKey, mode: .normal, createIfMissing: false, todayDateDays: today)
                let whisper = loadEntryLocked(cameraKey: cameraKey, mode: .whisper, createIfMissing: false, todayDateDays: today)
                let secs = (normal?.learnedSeconds ?? 0) + (whisper?.learnedSeconds ?? 0)
                let active = (normal?.isPersonalMapInUse ?? false) || (whisper?.isPersonalMapInUse ?? false)
                let anyDisk = hasAnySumFilesOnDisk()
                return LearnLipsSummary(
                    learnedSeconds: secs,
                    isPersonalMapInUse: active,
                    hasAnyStoredSums: secs > 0 || anyDisk
                )
            }
            var totalSec: Double = 0
            var anyActive = false
            var anyStored = Self.hasAnyStoredFile(in: storageDirectory)
            if let files = try? FileManager.default.contentsOfDirectory(
                at: storageDirectory, includingPropertiesForKeys: nil
            ) {
                for url in files where url.pathExtension == "ormsum" {
                    anyStored = true
                    if let parsed = inspectDiskStoreLocked(at: url, todayDateDays: today) {
                        totalSec += parsed.learnedSeconds
                        if parsed.isPersonalMapInUse { anyActive = true }
                    }
                }
            }
            return LearnLipsSummary(
                learnedSeconds: totalSec,
                isPersonalMapInUse: anyActive,
                hasAnyStoredSums: anyStored || totalSec > 0
            )
        }
    }

    public func forgetAll() throws {
        lock.withLock {
            buckets.removeAll()
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageDirectory.path) else { return }
        let items = try fm.contentsOfDirectory(at: storageDirectory, includingPropertiesForKeys: nil)
        for item in items {
            let ext = item.pathExtension
            let name = item.lastPathComponent
            if ext == "ormsum" || ext == "eyes" || ext == "e1"
                || name.contains(".ormsum.tmp.") || name.contains(".eyes.tmp.") {
                try fm.removeItem(at: item)
            }
        }
        if (try? fm.contentsOfDirectory(atPath: storageDirectory.path).isEmpty) == true {
            try? fm.removeItem(at: storageDirectory)
        }
    }

    /// Helper for tests and tooling: packs an `ORMINE01` form file in memory (1 or 2 taps).
    public static func packForm(
        dimension D: Int,
        targetDimension K: Int,
        taps: [TapPackSpec],
        useFloat16: Bool = false,
        lambda: Float = 5.0,
        minSteps: UInt32 = 2250,
        maxAgeDays: UInt32 = 0,
        judgeMargin: Float = 0.02,
        halfLifeSeconds: Float = 3600.0,
        stepMs: Float = 80.0,
        holdoutEvery: Int = 5,
        minValSteps: UInt32 = 1,
        mean: [Float]? = nil,
        w0: [Float]? = nil,
        b0: [Float]? = nil
    ) -> Data? {
        guard taps.count == 1 || taps.count == 2 else { return nil }
        if let mean, mean.count != D { return nil }
        if let w0, w0.count != K * D { return nil }
        if let b0, b0.count != K { return nil }

        func withOptionalBuffer<R>(_ arr: [Float]?, _ body: (UnsafePointer<Float>?) -> R) -> R {
            guard let arr else { return body(nil) }
            return arr.withUnsafeBufferPointer { body($0.baseAddress) }
        }

        let t0 = taps[0]
        let t1 = taps.count == 2 ? taps[1] : nil
        return withOptionalBuffer(mean) { meanPtr in
            withOptionalBuffer(w0) { w0Ptr in
                withOptionalBuffer(b0) { b0Ptr in
                    withOptionalBuffer(t0.weights) { wTap0 in
                        withOptionalBuffer(t0.bias) { bTap0 in
                            withOptionalBuffer(t1?.weights) { wTap1 in
                                withOptionalBuffer(t1?.bias) { bTap1 in
                                    var spec = ore_mine_form_spec()
                                    spec.D = Int32(D)
                                    spec.K = Int32(K)
                                    spec.n_taps = Int32(taps.count)
                                    spec.taps.0 = ore_mine_tap_spec(
                                        layer: Int32(t0.layer),
                                        src_dim: Int32(t0.srcDim),
                                        out_dim: Int32(t0.outDim),
                                        W: wTap0,
                                        b: bTap0
                                    )
                                    if let t1 {
                                        spec.taps.1 = ore_mine_tap_spec(
                                            layer: Int32(t1.layer),
                                            src_dim: Int32(t1.srcDim),
                                            out_dim: Int32(t1.outDim),
                                            W: wTap1,
                                            b: bTap1
                                        )
                                    }
                                    spec.dtype = Int32(useFloat16 ? ORE_MINE_F16 : ORE_MINE_F32)
                                    spec.lambda = lambda
                                    spec.min_steps = minSteps
                                    spec.max_age_days = maxAgeDays
                                    spec.judge_margin = judgeMargin
                                    spec.half_life_seconds = halfLifeSeconds
                                    spec.step_ms = stepMs
                                    spec.holdout_every = Int32(holdoutEvery)
                                    spec.min_val_steps = minValSteps
                                    spec.with_crc = 1
                                    spec.mean = meanPtr
                                    spec.W0 = w0Ptr
                                    spec.b0 = b0Ptr

                                    let size = ore_mine_form_pack_size(&spec)
                                    guard size > 0 else { return nil }
                                    var data = Data(count: size)
                                    var written: Int = 0
                                    let rc = data.withUnsafeMutableBytes { raw -> ore_status in
                                        guard let base = raw.baseAddress else { return ORE_ERR_INVALID }
                                        return ore_mine_form_pack(&spec, base, size, &written)
                                    }
                                    return (rc == ORE_OK && written == size) ? data : nil
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Private helpers

    private func projectTaps(_ taps: [EncoderTapFrames], steps: Int, into outZ: inout [Float]) -> ore_status {
        if taps.count == 1 {
            return taps[0].frames.withUnsafeBufferPointer { b0 in
                outZ.withUnsafeMutableBufferPointer { zOut in
                    let ptrs: [UnsafePointer<Float>?] = [b0.baseAddress]
                    let dims: [Int32] = [Int32(taps[0].dim)]
                    return ptrs.withUnsafeBufferPointer { pBuf in
                        dims.withUnsafeBufferPointer { dBuf in
                            ore_mine_form_project_taps(
                                form, pBuf.baseAddress, dBuf.baseAddress, 1, Int32(steps), zOut.baseAddress
                            )
                        }
                    }
                }
            }
        } else if taps.count == 2 {
            return taps[0].frames.withUnsafeBufferPointer { b0 in
                taps[1].frames.withUnsafeBufferPointer { b1 in
                    outZ.withUnsafeMutableBufferPointer { zOut in
                        let ptrs: [UnsafePointer<Float>?] = [b0.baseAddress, b1.baseAddress]
                        let dims: [Int32] = [Int32(taps[0].dim), Int32(taps[1].dim)]
                        return ptrs.withUnsafeBufferPointer { pBuf in
                            dims.withUnsafeBufferPointer { dBuf in
                                ore_mine_form_project_taps(
                                    form, pBuf.baseAddress, dBuf.baseAddress, 2, Int32(steps), zOut.baseAddress
                                )
                            }
                        }
                    }
                }
            }
        }
        return ORE_ERR_INVALID
    }

    private func solveCandidate(train: OpaquePointer) -> OpaquePointer? {
        var solveErr: UnsafePointer<CChar>?
        if let shipped = shippedEyesPath {
            return shipped.path.withCString { cPath in
                ore_mine_solve_for_eyes(form, train, cPath, &solveErr)
            }
        }
        return ore_mine_solve(form, train, &solveErr)
    }

    private func removePersonalEyesFiles(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) {
        let personalURL = personalEyesFileURL(cameraKey: cameraKey, mode: mode)
        let e1URL = URL(fileURLWithPath: personalURL.path + ".e1")
        try? FileManager.default.removeItem(at: personalURL)
        try? FileManager.default.removeItem(at: e1URL)
    }

    /// Returns `true` whenever any non-hidden regular file exists inside
    /// `LipSums/` (including `.ormsum`, personal `.eyes`/`.e1`, or
    /// `camera_offsets.orso`) without creating the directory.
    public static func hasAnyStoredFile(in directory: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let items = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return false
        }
        return items.contains { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private func hasAnySumFilesOnDisk() -> Bool {
        Self.hasAnyStoredFile(in: storageDirectory)
    }

    private func loadEntryLocked(
        cameraKey: String,
        mode: LearnLipsPolicy.SpeechMode,
        createIfMissing: Bool,
        todayDateDays: Int32
    ) -> BucketEntry? {
        let key = BucketKey(cameraHash: Self.cameraDigest(for: cameraKey), mode: mode)
        if let existing = buckets[key] { return existing }

        let url = storeFileURL(cameraKey: cameraKey, mode: mode)
        if FileManager.default.fileExists(atPath: url.path),
           let loaded = loadFromDiskLocked(url: url, expectedMode: mode, todayDateDays: todayDateDays) {
            buckets[key] = loaded
            return loaded
        }

        guard createIfMissing else { return nil }
        guard let tr = ore_mine_sums_new(Int32(halfInputDimension), Int32(targetDimension)),
              let vl = ore_mine_sums_new(Int32(halfInputDimension), Int32(targetDimension)) else {
            return nil
        }
        let fresh = BucketEntry(train: tr, val: vl)
        buckets[key] = fresh
        return fresh
    }

    private func loadFromDiskLocked(
        url: URL,
        expectedMode: LearnLipsPolicy.SpeechMode?,
        todayDateDays: Int32
    ) -> BucketEntry? {
        var isWhisper: Int32 = 0
        var takeCount: UInt64 = 0
        var trPtr: OpaquePointer?
        var vlPtr: OpaquePointer?
        var err: UnsafePointer<CChar>?
        let rc = url.path.withCString { cPath in
            ore_mine_store_load(cPath, formCRC32, &isWhisper, &takeCount, &trPtr, &vlPtr, &err)
        }
        guard rc == ORE_OK, let tr = trPtr else {
            if let trPtr { ore_mine_sums_free(trPtr) }
            if let vlPtr { ore_mine_sums_free(vlPtr) }
            return nil
        }
        if let expectedMode {
            let fileIsWhisper = (isWhisper != 0)
            if fileIsWhisper != (expectedMode == .whisper) {
                ore_mine_sums_free(tr)
                if let vlPtr { ore_mine_sums_free(vlPtr) }
                return nil
            }
        }
        let vl: OpaquePointer
        if let vlPtr {
            vl = vlPtr
        } else if let emptyVl = ore_mine_sums_new(Int32(halfInputDimension), Int32(targetDimension)) {
            vl = emptyVl
        } else {
            ore_mine_sums_free(tr)
            return nil
        }

        let entry = BucketEntry(train: tr, val: vl)
        entry.takeCount = takeCount
        let totalSteps = ore_mine_sums_total_steps(tr) + ore_mine_sums_total_steps(vl)
        entry.learnedSeconds = Double(totalSteps) * stepSeconds
        entry.effectiveSeconds = (ore_mine_sums_eff_steps(tr) + ore_mine_sums_eff_steps(vl)) * stepSeconds
        entry.lastDateDays = max(ore_mine_sums_date_days(tr), ore_mine_sums_date_days(vl))

        if let map = solveCandidate(train: tr) {
            var jr = ore_mine_judge_result()
            if ore_mine_judge(form, tr, vl, map, todayDateDays, &jr) == ORE_OK {
                entry.map = map
                entry.isPersonalMapInUse = (jr.use_personal != 0)
                entry.effectiveSeconds = jr.learned_seconds
            } else {
                ore_mine_map_close(map)
            }
        }
        return entry
    }

    private func inspectDiskStoreLocked(
        at url: URL,
        todayDateDays: Int32
    ) -> (learnedSeconds: Double, isPersonalMapInUse: Bool)? {
        guard let entry = loadFromDiskLocked(url: url, expectedMode: nil, todayDateDays: todayDateDays) else {
            return nil
        }
        return (entry.learnedSeconds, entry.isPersonalMapInUse)
    }
}

/// Evaluates `ore_sync` directly on `(samples, EyesLearningCapture.SyncFrame)`
/// to confirm that the visible mouth moved in time with the take's sound and
/// to detect whispered vs silent mouthing takes, with zero disk writes.
public final class OreLipSyncScorer: @unchecked Sendable {
    public struct Result: Sendable, Equatable {
        public let mouthMatchScore: Double
        public let acousticCondition: LipReadingPolicy.AcousticCondition?
    }

    private let lock = NSLock()
    private let model: OpaquePointer?
    private let session: OpaquePointer?
    private let thrWord: Float
    private let thrVad: Float
    public let isAvailable: Bool

    public init(weightsPath: LipReadingPolicy.LocalModelPath?) {
        guard let weightsPath else {
            self.model = nil
            self.session = nil
            self.thrWord = 0
            self.thrVad = 0.5
            self.isAvailable = false
            return
        }
        var err: UnsafePointer<CChar>?
        let loaded = weightsPath.path.withCString { ore_sync_model_open($0, &err) }
        guard let loaded, let sess = ore_sync_open(loaded) else {
            if let loaded { ore_sync_model_close(loaded) }
            self.model = nil
            self.session = nil
            self.thrWord = 0
            self.thrVad = 0.5
            self.isAvailable = false
            return
        }
        var thrs = [Float](repeating: 0, count: 4)
        ore_sync_model_thresholds(loaded, &thrs)
        self.model = loaded
        self.session = sess
        self.thrWord = thrs[0]
        self.thrVad = thrs[1]
        self.isAvailable = true
    }

    deinit {
        if let session { ore_sync_close(session) }
        if let model { ore_sync_model_close(model) }
    }

    public func score(
        samples: [Float],
        sampleRate: Int,
        capture: EyesLearningCapture
    ) -> Result? {
        guard isAvailable, let session, sampleRate > 0, !samples.isEmpty, !capture.syncFrames.isEmpty else {
            return nil
        }
        let sr = Int(ORE_SYNC_SAMPLE_RATE)
        let hop = Int(ORE_SYNC_HOP_SAMPLES)
        let pcm16k: [Float]
        if sampleRate == sr {
            pcm16k = samples
        } else {
            let ratio = Double(sampleRate) / Double(sr)
            let outN = max(1, Int((Double(samples.count) / ratio).rounded()))
            var res = [Float](repeating: 0, count: outN)
            let last = samples.count - 1
            for i in 0..<outN {
                let pos = Double(i) * ratio
                let i0 = min(Int(pos), last)
                let i1 = min(i0 + 1, last)
                let frac = Float(pos - Double(i0))
                res[i] = samples[i0] * (1 - frac) + samples[i1] * frac
            }
            pcm16k = res
        }

        let nFrames = max(1, (pcm16k.count + hop - 1) / hop)
        var alignedFrames = [EyesLearningCapture.SyncFrame?](repeating: nil, count: nFrames)
        var bestDist = [Double](repeating: .infinity, count: nFrames)
        let grid = LipPictureGrid(start: capture.audioStartTime, fps: 25.0)
        let offset = capture.cameraClockOffset.isFinite ? capture.cameraClockOffset : 0
        var prevMouth: [UInt8]?
        for f in capture.syncFrames {
            guard f.timestampSeconds.isFinite else { continue }
            if f.seen, f.mouth18x14.count == LipMouthPoints.mouthPixels {
                if let prev = prevMouth, EyesFreshnessGuard.meanAbsDiff(f.mouth18x14, prev) <= CameraCheck.repeatFrameMaxMAE {
                    continue
                }
                prevMouth = f.mouth18x14
            } else {
                prevMouth = nil
            }
            let alignedTime = f.timestampSeconds + offset
            guard let slot = grid.slot(at: alignedTime), slot >= 0, slot < nFrames else { continue }
            let dist = grid.distance(of: alignedTime, from: slot)
            guard dist < bestDist[slot] else { continue }
            bestDist[slot] = dist
            alignedFrames[slot] = f
        }

        var framePCM = [Float](repeating: 0, count: hop)
        var scores: [Double] = []
        var seenCount = 0
        var whispSilentCount = 0
        var voicedActiveCount = 0
        var energySum = 0.0
        var audVadSum = 0.0

        lock.withLock {
            ore_sync_reset(session)
            for t in 0..<nFrames {
                let s0 = t * hop
                let avail = max(0, min(hop, pcm16k.count - s0))
                var sq = 0.0
                if avail > 0 {
                    for i in 0..<avail {
                        let v = pcm16k[s0 + i]
                        framePCM[i] = v
                        sq += Double(v) * Double(v)
                    }
                }
                if avail < hop {
                    for i in avail..<hop { framePCM[i] = 0 }
                }

                var out = ore_sync_frame()
                let rc: ore_status
                if let f = alignedFrames[t], f.seen, f.mouth18x14.count == LipMouthPoints.mouthPixels {
                    rc = f.mouth18x14.withUnsafeBufferPointer { buf in
                        ore_sync_step_raw_f32(session, framePCM, 1, f.opening, f.width, buf.baseAddress, &out)
                    }
                    if rc == ORE_OK {
                        seenCount += 1
                        scores.append(Double(out.owner_logit - thrWord))
                        energySum += sq / Double(hop)
                        audVadSum += Double(out.aud_vad_prob)
                        if out.is_whisper_silent != 0 { whispSilentCount += 1 }
                        if out.voiced_audio_prob >= 0.50 || (out.vad_prob >= thrVad && out.aud_vad_prob >= 0.45) {
                            voicedActiveCount += 1
                        }
                    }
                } else {
                    _ = ore_sync_step_raw_f32(session, framePCM, 0, 0, 0, nil, &out)
                }
            }
        }

        guard seenCount > 0, let score75 = Self.upperQuarter(of: scores) else { return nil }
        let meanRMS = Float(sqrt(energySum / Double(seenCount)))
        let meanAudVad = Float(audVadSum / Double(seenCount))
        let whispFloor = max(3, seenCount / 6)
        let condition: LipReadingPolicy.AcousticCondition?
        if whispSilentCount >= whispFloor {
            condition = (meanRMS < 0.004 || (meanRMS < 0.012 && meanAudVad < 0.25)) ? .silentMouthing : .whisper
        } else if voicedActiveCount >= min(3, seenCount) {
            condition = .speech
        } else {
            condition = nil
        }
        return Result(mouthMatchScore: score75, acousticCondition: condition)
    }

    /// Creates a per-take live streaming `ore_sync` runner sharing this scorer's
    /// immutable weights (`ore_sync_model`), or `nil` if `bt_sync.bin` is unavailable.
    public func makeLiveTake(
        cameraClockOffset: Double = 0,
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate
    ) -> LiveTake? {
        guard isAvailable, let model, let liveSession = ore_sync_open(model) else { return nil }
        return LiveTake(
            scorer: self,
            session: liveSession,
            thrWord: thrWord,
            thrVad: thrVad,
            cameraClockOffset: cameraClockOffset,
            sampleRate: sampleRate
        )
    }

    /// Per-take live 25 Hz streaming `ore_sync` runner fed during key-hold.
    /// Steps every settled 40 ms `(audio, mouth)` slot on a `.utility` queue so
    /// key-up flushes only the trailing 1–2 slots at `.userInitiated` QoS in < 1 ms,
    /// with bit-identical output to `OreLipSyncScorer.score`.
    public final class LiveTake: LiveMouthSyncRunning, @unchecked Sendable {
        public struct FinishDetails: Sendable, Equatable {
            public let result: OreLipSyncScorer.Result?
            public let usedLiveFastPath: Bool
            public let liveSlotsStepped: Int
            public let tailSlotsStepped: Int
        }

        private let scorer: OreLipSyncScorer
        private let thrWord: Float
        private let thrVad: Float
        private let effectiveClockOffset: Double
        private let sampleRate: Int
        private let syncQueue = DispatchQueue(label: "is.waiwai.localasr.ore-sync-live", qos: .utility)

        // Lightweight atomic lifecycle gate so cancel()/finish() never contend with streaming steps.
        private let gateLock = NSLock()
        private var cancelled = false
        private var finished = false

        // All fields below are strictly owned by `syncQueue`.
        private var session: OpaquePointer?
        private var hasAnchoredAudioStart = false
        private var anchoredAudioStart: Double = 0
        private var grid: LipPictureGrid?
        private var preAnchorFrames: [EyesLearningCapture.SyncFrame] = []
        private var prevMouth: [UInt8]?
        private var lastAlignedTime: Double = -.infinity
        private var sawOutOfOrderFrame = false
        private var stepFailed = false
        private var syncFramesReceived = 0
        private var highestObservedSlot = -1
        private var pendingFrames: [Int: (dist: Double, frame: EyesLearningCapture.SyncFrame)] = [:]

        private var pendingAudio: [Float] = []
        private var audioBufferBaseSample = 0
        private var liveAudioTotalSamples = 0
        private var liveHash1: UInt64 = 0xcbf29ce484222325
        private var liveHash2: UInt64 = 0x9e3779b97f4a7c15

        private var nextSlot = 0
        private var liveSlotsStepped = 0
        private var framePCM = [Float](repeating: 0, count: Int(ORE_SYNC_HOP_SAMPLES))
        private var scores: [Double] = []
        private var seenCount = 0
        private var whispSilentCount = 0
        private var voicedActiveCount = 0
        private var energySum = 0.0
        private var audVadSum = 0.0

        init(
            scorer: OreLipSyncScorer,
            session: OpaquePointer,
            thrWord: Float,
            thrVad: Float,
            cameraClockOffset: Double,
            sampleRate: Int
        ) {
            self.scorer = scorer
            self.session = session
            self.thrWord = thrWord
            self.thrVad = thrVad
            self.effectiveClockOffset = cameraClockOffset.isFinite ? cameraClockOffset : 0
            self.sampleRate = sampleRate
        }

        deinit {
            if let session { ore_sync_close(session) }
        }

        public func noteAudioStart(at monotonicSeconds: Double) {
            guard monotonicSeconds.isFinite, !isStopped else { return }
            syncQueue.async { [weak self] in
                guard let self, !self.isCancelled, !self.hasAnchoredAudioStart else { return }
                self.hasAnchoredAudioStart = true
                self.anchoredAudioStart = monotonicSeconds
                self.grid = LipPictureGrid(start: monotonicSeconds, fps: 25.0)
                if !self.preAnchorFrames.isEmpty {
                    let buffered = self.preAnchorFrames
                    self.preAnchorFrames.removeAll(keepingCapacity: false)
                    for frame in buffered {
                        self.applyFrameOnQueue(frame)
                    }
                }
                self.drainSettledSlotsOnQueue()
            }
        }

        public func hearAudio(_ samples: [Float]) {
            guard !samples.isEmpty, !isStopped else { return }
            syncQueue.async { [weak self] in
                guard let self, !self.isCancelled else { return }
                samples.withUnsafeBufferPointer { buf in
                    Self.mixSamples(buf, h1: &self.liveHash1, h2: &self.liveHash2)
                }
                self.liveAudioTotalSamples += samples.count
                if self.sampleRate == Int(ORE_SYNC_SAMPLE_RATE), !self.sawOutOfOrderFrame, !self.stepFailed {
                    self.pendingAudio.append(contentsOf: samples)
                    self.drainSettledSlotsOnQueue()
                }
            }
        }

        public func hearSyncFrame(_ frame: EyesLearningCapture.SyncFrame) {
            guard !isStopped else { return }
            syncQueue.async { [weak self] in
                guard let self, !self.isCancelled else { return }
                self.syncFramesReceived += 1
                if !self.hasAnchoredAudioStart {
                    self.preAnchorFrames.append(frame)
                    return
                }
                self.applyFrameOnQueue(frame)
                self.drainSettledSlotsOnQueue()
            }
        }

        public func finish(samples: [Float], capture: EyesLearningCapture) async -> Double? {
            await finishDetailed(samples: samples, capture: capture).result?.mouthMatchScore
        }

        public func finishDetailed(samples: [Float], capture: EyesLearningCapture) async -> FinishDetails {
            let canRun: Bool = gateLock.withLock {
                guard !cancelled, !finished else { return false }
                finished = true
                return true
            }
            guard canRun else {
                return FinishDetails(result: nil, usedLiveFastPath: false, liveSlotsStepped: 0, tailSlotsStepped: 0)
            }
            return await withCheckedContinuation { continuation in
                // Promote any queued `.utility` work via GCD QoS override so key-up never stalls on E-cores.
                let work = DispatchWorkItem(qos: .userInitiated, flags: .enforceQoS) { [weak self] in
                    guard let self else {
                        continuation.resume(returning: FinishDetails(result: nil, usedLiveFastPath: false, liveSlotsStepped: 0, tailSlotsStepped: 0))
                        return
                    }
                    let details = self.finishOnQueue(samples: samples, capture: capture)
                    self.releaseResourcesOnQueue()
                    continuation.resume(returning: details)
                }
                syncQueue.async(execute: work)
            }
        }

        public func cancel() {
            let shouldCleanup: Bool = gateLock.withLock {
                guard !cancelled else { return false }
                cancelled = true
                return true
            }
            guard shouldCleanup else { return }
            syncQueue.async { [weak self] in
                self?.releaseResourcesOnQueue()
            }
        }

        private var isCancelled: Bool { gateLock.withLock { cancelled } }
        private var isStopped: Bool { gateLock.withLock { cancelled || finished } }

        private func releaseResourcesOnQueue() {
            if let s = session {
                ore_sync_close(s)
                session = nil
            }
            pendingAudio.removeAll(keepingCapacity: false)
            pendingFrames.removeAll(keepingCapacity: false)
            preAnchorFrames.removeAll(keepingCapacity: false)
            scores.removeAll(keepingCapacity: false)
            prevMouth = nil
        }

        private func applyFrameOnQueue(_ frame: EyesLearningCapture.SyncFrame) {
            guard !sawOutOfOrderFrame, frame.timestampSeconds.isFinite else { return }
            if frame.seen, frame.mouth18x14.count == LipMouthPoints.mouthPixels {
                if let prev = prevMouth,
                   EyesFreshnessGuard.meanAbsDiff(frame.mouth18x14, prev) <= CameraCheck.repeatFrameMaxMAE {
                    return
                }
                prevMouth = frame.mouth18x14
            } else {
                prevMouth = nil
            }
            let alignedTime = frame.timestampSeconds + effectiveClockOffset
            if alignedTime < lastAlignedTime {
                sawOutOfOrderFrame = true
                return
            }
            lastAlignedTime = alignedTime
            guard let grid, let slot = grid.slot(at: alignedTime) else { return }
            if slot > highestObservedSlot { highestObservedSlot = slot }
            guard slot >= 0 else { return }
            if slot < nextSlot {
                sawOutOfOrderFrame = true
                return
            }
            let dist = grid.distance(of: alignedTime, from: slot)
            if let existing = pendingFrames[slot], dist >= existing.dist {
                return
            }
            pendingFrames[slot] = (dist: dist, frame: frame)
        }

        private func drainSettledSlotsOnQueue() {
            guard !sawOutOfOrderFrame, !stepFailed, hasAnchoredAudioStart,
                  sampleRate == Int(ORE_SYNC_SAMPLE_RATE), session != nil else { return }
            let hop = Int(ORE_SYNC_HOP_SAMPLES)
            let framesComplete = syncFramesReceived >= 750
            while true {
                let requiredSamples = (nextSlot + 1) * hop
                guard liveAudioTotalSamples >= requiredSamples else { break }
                if !framesComplete && nextSlot >= highestObservedSlot { break }
                let localStart = nextSlot * hop - audioBufferBaseSample
                guard localStart >= 0, localStart + hop <= pendingAudio.count else { break }
                guard stepSlotOnQueue(slot: nextSlot, pcmStart: localStart, avail: hop, from: pendingAudio) else {
                    stepFailed = true
                    break
                }
                nextSlot += 1
                liveSlotsStepped += 1
            }
            let consumedOffset = nextSlot * hop - audioBufferBaseSample
            if consumedOffset >= 16_000, consumedOffset <= pendingAudio.count {
                pendingAudio.removeFirst(consumedOffset)
                audioBufferBaseSample += consumedOffset
            }
        }

        private func stepSlotOnQueue(slot: Int, pcmStart: Int, avail: Int, from pcm: [Float]) -> Bool {
            guard let session else { return false }
            let hop = Int(ORE_SYNC_HOP_SAMPLES)
            var sq = 0.0
            if avail > 0 {
                for i in 0..<avail {
                    let v = pcm[pcmStart + i]
                    framePCM[i] = v
                    sq += Double(v) * Double(v)
                }
            }
            if avail < hop {
                for i in avail..<hop { framePCM[i] = 0 }
            }
            var out = ore_sync_frame()
            if let entry = pendingFrames.removeValue(forKey: slot),
               entry.frame.seen,
               entry.frame.mouth18x14.count == LipMouthPoints.mouthPixels {
                let f = entry.frame
                let rc = f.mouth18x14.withUnsafeBufferPointer { buf in
                    ore_sync_step_raw_f32(session, framePCM, 1, f.opening, f.width, buf.baseAddress, &out)
                }
                if rc == ORE_OK {
                    seenCount += 1
                    scores.append(Double(out.owner_logit - thrWord))
                    energySum += sq / Double(hop)
                    audVadSum += Double(out.aud_vad_prob)
                    if out.is_whisper_silent != 0 { whispSilentCount += 1 }
                    if out.voiced_audio_prob >= 0.50 || (out.vad_prob >= thrVad && out.aud_vad_prob >= 0.45) {
                        voicedActiveCount += 1
                    }
                }
            } else {
                _ = ore_sync_step_raw_f32(session, framePCM, 0, 0, 0, nil, &out)
            }
            return true
        }

        private func finishOnQueue(samples: [Float], capture: EyesLearningCapture) -> FinishDetails {
            let cancelledNow = gateLock.withLock { cancelled }
            guard !cancelledNow else {
                return FinishDetails(result: nil, usedLiveFastPath: false, liveSlotsStepped: liveSlotsStepped, tailSlotsStepped: 0)
            }
            guard !samples.isEmpty, !capture.syncFrames.isEmpty else {
                return FinishDetails(result: nil, usedLiveFastPath: false, liveSlotsStepped: liveSlotsStepped, tailSlotsStepped: 0)
            }

            let captureOffset = capture.cameraClockOffset.isFinite ? capture.cameraClockOffset : 0
            let canUseFastPath: Bool = {
                guard session != nil,
                      !sawOutOfOrderFrame,
                      !stepFailed,
                      sampleRate == Int(ORE_SYNC_SAMPLE_RATE),
                      hasAnchoredAudioStart,
                      capture.audioStartTime == anchoredAudioStart,
                      captureOffset == effectiveClockOffset,
                      capture.syncFrames.count == syncFramesReceived,
                      samples.count >= liveAudioTotalSamples else {
                    return false
                }
                var h1: UInt64 = 0xcbf29ce484222325
                var h2: UInt64 = 0x9e3779b97f4a7c15
                if liveAudioTotalSamples > 0 {
                    samples.withUnsafeBufferPointer { buf in
                        let prefix = UnsafeBufferPointer(start: buf.baseAddress, count: liveAudioTotalSamples)
                        Self.mixSamples(prefix, h1: &h1, h2: &h2)
                    }
                }
                return h1 == liveHash1 && h2 == liveHash2
            }()

            guard canUseFastPath else {
                let fallback = scorer.score(samples: samples, sampleRate: sampleRate, capture: capture)
                return FinishDetails(
                    result: fallback,
                    usedLiveFastPath: false,
                    liveSlotsStepped: liveSlotsStepped,
                    tailSlotsStepped: 0
                )
            }

            let hop = Int(ORE_SYNC_HOP_SAMPLES)
            let nFrames = max(1, (samples.count + hop - 1) / hop)
            var tailStepped = 0
            while nextSlot < nFrames {
                let s0 = nextSlot * hop
                let avail = max(0, min(hop, samples.count - s0))
                _ = stepSlotOnQueue(slot: nextSlot, pcmStart: s0, avail: avail, from: samples)
                nextSlot += 1
                tailStepped += 1
            }

            guard seenCount > 0, let score75 = OreLipSyncScorer.upperQuarter(of: scores) else {
                return FinishDetails(
                    result: nil,
                    usedLiveFastPath: true,
                    liveSlotsStepped: liveSlotsStepped,
                    tailSlotsStepped: tailStepped
                )
            }
            let meanRMS = Float(sqrt(energySum / Double(seenCount)))
            let meanAudVad = Float(audVadSum / Double(seenCount))
            let whispFloor = max(3, seenCount / 6)
            let condition: LipReadingPolicy.AcousticCondition?
            if whispSilentCount >= whispFloor {
                condition = (meanRMS < 0.004 || (meanRMS < 0.012 && meanAudVad < 0.25)) ? .silentMouthing : .whisper
            } else if voicedActiveCount >= min(3, seenCount) {
                condition = .speech
            } else {
                condition = nil
            }
            return FinishDetails(
                result: OreLipSyncScorer.Result(mouthMatchScore: score75, acousticCondition: condition),
                usedLiveFastPath: true,
                liveSlotsStepped: liveSlotsStepped,
                tailSlotsStepped: tailStepped
            )
        }

        private static func mixSamples(_ samples: UnsafeBufferPointer<Float>, h1: inout UInt64, h2: inout UInt64) {
            var a = h1
            var b = h2
            for v in samples {
                let bits = UInt64(v.bitPattern)
                a = (a ^ bits) &* 0x100000001b3
                b = (b &+ bits &+ 0x9e3779b97f4a7c15) ^ (b >> 27)
                b = b &* 0xbf58476d1ce4e5b9
            }
            h1 = a
            h2 = b
        }
    }

    /// The number three quarters of them stay under, on the line between its two neighbours.
    static func upperQuarter(of numbers: [Double]) -> Double? {
        let sorted = numbers.sorted()
        guard let last = sorted.last else { return nil }
        let place = 0.75 * Double(sorted.count - 1)
        let below = Int(place)
        let next = below + 1 < sorted.count ? sorted[below + 1] : last
        return sorted[below] + (next - sorted[below]) * (place - Double(below))
    }
}
