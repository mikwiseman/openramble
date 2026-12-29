import DictationCore
import Foundation
import ORE

/// Learned mouth place for this MacBook's three built-in microphones (`ore_place *`).
/// Holds only fixed-size numbers (`ORE_PLACE_BYTES`): no sound and no voiceprint.
public final class OreWhisperOwnerPlace: @unchecked Sendable {
    public static let byteCount = Int(ORE_PLACE_BYTES)
    fileprivate let handle: OpaquePointer

    public init?() {
        guard let opened = ore_place_open() else { return nil }
        handle = opened
    }

    public init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        let opened: OpaquePointer? = data.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return nil }
            return ore_place_read(base, buf.count)
        }
        guard let opened else { return nil }
        handle = opened
    }

    deinit {
        ore_place_close(handle)
    }

    /// Number of quiet spoken takes learned so far (0 to 8; the first is enough to start).
    public var takes: Int {
        Int(ore_place_takes(handle))
    }

    public var hasLearnedPlace: Bool {
        takes > 0
    }

    public func serializedData() -> Data? {
        var data = Data(count: Self.byteCount)
        let rc: ore_status = data.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return ORE_ERR_INVALID }
            return ore_place_write(handle, base)
        }
        guard rc == ORE_OK else { return nil }
        return data
    }

    func copy() -> OreWhisperOwnerPlace? {
        serializedData().flatMap(OreWhisperOwnerPlace.init(data:))
    }
}

/// Thread-safe persistent store for `ore_place` (`whisper-owner-place.orr1`, 64 KB POD).
///
/// Mirrors `OreThreeMicDirectionStore`:
/// - Mode `0600`, excluded from backups via `LocalFile.writeOutOfBackup(_:to:)`.
/// - Zero sound and zero voiceprint; never creates an empty file before the first take.
/// - Generation-checked so an in-flight background write cannot commit after
///   "Delete my voice" or "Delete all".
public final class OreWhisperOwnerPlaceStore: @unchecked Sendable {
    public static let fileName = ThreeMicSettings.whisperOwnerPlaceFileName

    public let fileURL: URL
    private let lock = NSLock()
    // Serialize the entire read/learn/write sequence without blocking readers or deletion during C work.
    private let adding = NSLock()
    private var cached: OreWhisperOwnerPlace?
    private var loadedFromDisk = false
    private var blockedByPendingDeletion = false
    private var generation: UInt64 = 0

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// True if a place is cached or a file exists on disk (and not blocked by deletion).
    public var hasStoredPlace: Bool {
        lock.withLock {
            if blockedByPendingDeletion { return false }
            if cached != nil { return true }
            return FileManager.default.fileExists(atPath: fileURL.path)
        }
    }

    /// True when at least one valid quiet spoken take has been learned.
    public var hasLearnedPlace: Bool {
        load()?.hasLearnedPlace == true
    }

    /// Current invalidation generation for generation-checked background writes.
    public var currentGeneration: UInt64 {
        lock.withLock { generation }
    }

    /// Enforces mode `0600` and backup exclusion on an existing file without creating one.
    public func hardenIfPresent() {
        LocalFile.hardenPrivateFile(at: fileURL)
    }

    /// Loads and validates the stored place, or `nil` when absent, blocked, or damaged.
    public func load() -> OreWhisperOwnerPlace? {
        lock.withLock { loadLocked() }
    }

    /// Adds one verified solo quiet spoken take (`raw48[3]`, 48 kHz) and saves atomically.
    /// Returns `true` when the place was updated and written.
    @discardableResult
    public func add(
        raw48: [[Float]],
        expectedGeneration: UInt64? = nil
    ) -> Bool {
        guard raw48.count == WhisperOwnerRawAudio.channelCount,
              let frames = raw48.first?.count,
              frames > 0,
              frames <= WhisperOwnerRawAudio.maxFrames,
              raw48.allSatisfy({ $0.count == frames }) else {
            return false
        }

        let requestedGeneration = expectedGeneration ?? currentGeneration
        adding.lock()
        defer { adding.unlock() }
        let start: (gen: UInt64, base: OreWhisperOwnerPlace?)? = lock.withLock {
            guard !blockedByPendingDeletion else { return nil }
            guard generation == requestedGeneration else { return nil }
            return (generation, loadLocked())
        }
        guard let start else { return false }

        guard let working = start.base?.copy() ?? OreWhisperOwnerPlace() else {
            return false
        }
        let status: ore_status = OreThreeMicSession.withPlanarPointers(
            raw48,
            channels: WhisperOwnerRawAudio.channelCount
        ) { ptrs in
            ore_place_add(working.handle, ptrs, Int32(frames))
        }
        guard status == ORE_OK, working.hasLearnedPlace, let bytes = working.serializedData() else {
            return false
        }

        return lock.withLock {
            guard generation == start.gen, !blockedByPendingDeletion else { return false }
            let folder = fileURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try LocalFile.writeOutOfBackup(bytes, to: fileURL)
                cached = working
                loadedFromDisk = true
                return true
            } catch {
                return false
            }
        }
    }

    /// Clears in-memory state and invalidates any in-flight background write.
    public func invalidateInMemory(blockReload: Bool = false) {
        lock.withLock {
            generation &+= 1
            cached = nil
            loadedFromDisk = true
            blockedByPendingDeletion = blockReload
        }
    }

    /// Re-enables disk loading once a stuck pending deletion finishes.
    public func allowReloadAfterDeletionCleared() {
        lock.withLock {
            blockedByPendingDeletion = false
            loadedFromDisk = false
            cached = nil
        }
    }

    /// Invalidates memory and removes the file (and temp leftovers) from disk.
    public func clear() throws {
        lock.withLock {
            generation &+= 1
            cached = nil
            loadedFromDisk = true
            blockedByPendingDeletion = false
        }
        try LocalFile.removeWithLeftovers(at: fileURL)
    }

    private func loadLocked() -> OreWhisperOwnerPlace? {
        guard !blockedByPendingDeletion else { return nil }
        if !loadedFromDisk {
            cached = Self.readPlace(from: fileURL)
            loadedFromDisk = true
        }
        guard let cached, cached.hasLearnedPlace else { return nil }
        return cached
    }

    public static func readPlace(from url: URL) -> OreWhisperOwnerPlace? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        LocalFile.hardenPrivateFile(at: url)
        guard let data = try? LocalFile.read(url) else { return nil }
        return OreWhisperOwnerPlace(data: data)
    }
}

/// Native C wrapper around `ore_whisper_owner` (`whisper-owner.bin`).
/// One judge is used by one thread at a time via an internal lock.
public final class OreWhisperOwner: @unchecked Sendable {
    private final class StopBox: Sendable {
        let shouldStop: @Sendable () -> Bool
        init(_ shouldStop: @escaping @Sendable () -> Bool) { self.shouldStop = shouldStop }
    }

    private let lock = NSLock()
    private let handle: OpaquePointer

    /// Locates `whisper-owner.bin` in `LocalASR`'s package resources.
    /// A missing file returns `nil` and behaves as switch off.
    public static func bundledModelURL() -> URL? {
        Bundle.module.url(forResource: "whisper-owner", withExtension: "bin")
    }

    /// Opens the bundled `whisper-owner.bin` via `LocalFile.read` (no network).
    public static func openBundled() -> OreWhisperOwner? {
        guard let url = bundledModelURL(),
              let data = try? LocalFile.read(url) else {
            return nil
        }
        return OreWhisperOwner(modelData: data)
    }

    public init?(modelData: Data) {
        guard !modelData.isEmpty else { return nil }
        var error: UnsafePointer<CChar>?
        let opened: OpaquePointer? = modelData.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return nil }
            return ore_whisper_owner_open(base, buf.count, &error)
        }
        guard let opened else { return nil }
        handle = opened
    }

    deinit {
        ore_whisper_owner_close(handle)
    }

    func judge(
        speaker: OreSpeakerEngine.Handle,
        raw48: [[Float]],
        spokenMark: [Float],
        whisperedMark: [Float],
        place: OreWhisperOwnerPlace,
        shouldStop: @escaping @Sendable () -> Bool
    ) -> WhisperOwnerAnswer? {
        guard !shouldStop(),
              place.hasLearnedPlace,
              raw48.count == WhisperOwnerRawAudio.channelCount,
              let n48 = raw48.first?.count,
              n48 >= 3,
              n48 <= WhisperOwnerRawAudio.maxFrames,
              raw48.allSatisfy({ $0.count == n48 }),
              spokenMark.count == Int(ORE_SPEAKER_DIM),
              whisperedMark.count == Int(ORE_SPEAKER_DIM),
              let normSpoken = SpeakerClustering.l2Normalize(spokenMark),
              let normWhispered = SpeakerClustering.l2Normalize(whisperedMark) else {
            return nil
        }

        let outCount = n48 / 3
        var clearest = [Float](repeating: 0, count: outCount)
        var rawAnswer = ore_whisper_owner_answer()
        let stopBox = StopBox(shouldStop)
        let stopCallback: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { user in
            guard let user else { return 1 }
            return Unmanaged<StopBox>.fromOpaque(user).takeUnretainedValue().shouldStop() ? 1 : 0
        }

        lock.lock()
        defer { lock.unlock() }
        guard !shouldStop() else { return nil }

        let judgeHandle = handle
        let placeHandle = place.handle
        let rc: ore_status = withExtendedLifetime(stopBox) {
            withExtendedLifetime(place) {
                let stopUser = Unmanaged.passUnretained(stopBox).toOpaque()
                return speaker.use { speakerPtr in
                    OreThreeMicSession.withPlanarPointers(
                        raw48,
                        channels: WhisperOwnerRawAudio.channelCount
                    ) { rawPtrs in
                        clearest.withUnsafeMutableBufferPointer { outBuf in
                            guard let outBase = outBuf.baseAddress else { return ORE_ERR_INVALID }
                            return Self.withMarksPointer(
                                spoken: normSpoken,
                                whispered: normWhispered
                            ) { marksPtr in
                                ore_whisper_owner_judge(
                                    judgeHandle,
                                    speakerPtr,
                                    rawPtrs,
                                    Int32(n48),
                                    marksPtr,
                                    placeHandle,
                                    outBase,
                                    &rawAnswer,
                                    stopCallback,
                                    stopUser
                                )
                            }
                        }
                    }
                }
            }
        }

        guard rc == ORE_OK,
              !shouldStop(),
              rawAnswer.score.isFinite,
              rawAnswer.spoken_score.isFinite else {
            return nil
        }

        let validClearest = clearest.allSatisfy(\.isFinite) ? clearest : []
        return WhisperOwnerAnswer(
            lands: rawAnswer.lands != 0,
            score: rawAnswer.score,
            spoken: rawAnswer.spoken != 0,
            spokenScore: rawAnswer.spoken_score,
            clearestKind: Int(rawAnswer.clearest),
            clearest: validClearest
        )
    }

    /// Passes `[spoken, whispered]` as C's `const float marks[2][256]` (imported
    /// by Swift as a pointer to a 256-Float tuple) without spelling out the tuple.
    private static func withMarksPointer<Row, Result>(
        spoken: [Float],
        whispered: [Float],
        _ body: (UnsafePointer<Row>?) -> Result
    ) -> Result {
        let rowBytes = Int(ORE_SPEAKER_DIM) * MemoryLayout<Float>.stride
        precondition(spoken.count == Int(ORE_SPEAKER_DIM) && whispered.count == Int(ORE_SPEAKER_DIM))
        precondition(MemoryLayout<Row>.size == rowBytes)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: 2 * rowBytes,
            alignment: max(MemoryLayout<Row>.alignment, MemoryLayout<Float>.alignment)
        )
        defer { raw.deallocate() }
        spoken.withUnsafeBytes { buf in
            if let base = buf.baseAddress { raw.copyMemory(from: base, byteCount: rowBytes) }
        }
        whispered.withUnsafeBytes { buf in
            if let base = buf.baseAddress {
                raw.advanced(by: rowBytes).copyMemory(from: base, byteCount: rowBytes)
            }
        }
        let typed = raw.bindMemory(to: Row.self, capacity: 2)
        return body(UnsafePointer(typed))
    }
}

/// Loads `whisper-owner.bin` at most once when the hidden switch is on.
/// Missing or unreadable files leave `engine` nil, matching switch off.
public final class OreWhisperOwnerLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var attempted = false
    private var engine: OreWhisperOwner?

    public init() {}

    public func engineIfAvailable() -> OreWhisperOwner? {
        lock.withLock {
            if !attempted {
                attempted = true
                engine = OreWhisperOwner.openBundled()
            }
            return engine
        }
    }
}

/// `WhisperOwnerJudging` implementation bound to one take's speaker model,
/// owner voice marks, and place store.
public final class OreWhisperOwnerJudge: WhisperOwnerJudging, @unchecked Sendable {
    private let engine: OreWhisperOwner
    private let diarizer: CoreMLSpeakerDiarizer
    private let modelDirectory: URL
    private let spokenMark: [Float]
    private let whisperedMark: [Float]
    private let placeStore: OreWhisperOwnerPlaceStore

    public init?(
        engine: OreWhisperOwner,
        diarizer: CoreMLSpeakerDiarizer,
        modelDirectory: URL,
        spokenMark: [Float],
        whisperedMark: [Float],
        placeStore: OreWhisperOwnerPlaceStore
    ) {
        guard spokenMark.count == Int(ORE_SPEAKER_DIM),
              whisperedMark.count == Int(ORE_SPEAKER_DIM),
              spokenMark.allSatisfy(\.isFinite),
              whisperedMark.allSatisfy(\.isFinite) else {
            return nil
        }
        self.engine = engine
        self.diarizer = diarizer
        self.modelDirectory = modelDirectory
        self.spokenMark = spokenMark
        self.whisperedMark = whisperedMark
        self.placeStore = placeStore
    }

    public var isReady: Bool {
        placeStore.hasLearnedPlace
    }

    public func judge(
        raw48: [[Float]],
        shouldStop: @escaping @Sendable () -> Bool
    ) async -> WhisperOwnerAnswer? {
        guard !shouldStop(),
              let place = placeStore.load(),
              place.hasLearnedPlace,
              let speaker = await diarizer.speakerHandle(modelDirectory: modelDirectory),
              !shouldStop() else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) { [engine, speaker, spokenMark, whisperedMark, place] in
            engine.judge(
                speaker: speaker,
                raw48: raw48,
                spokenMark: spokenMark,
                whisperedMark: whisperedMark,
                place: place,
                shouldStop: shouldStop
            )
        }.value
    }
}
