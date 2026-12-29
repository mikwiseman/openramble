import AVFoundation
import DictationCore
import Foundation
import ORE

/// One direction prior in memory, 50 KB, always on the heap and handed on by
/// reference. A background task has a stack of half a megabyte, and a few
/// copies of the plain C value, one per call, went past its end.
/// Nobody changes it after it is made.
public final class OreThreeMicPrior: @unchecked Sendable {
    fileprivate let raw: UnsafeMutablePointer<ore_mics_rtf_prior>
    static let byteCount = MemoryLayout<ore_mics_rtf_prior>.size

    /// One that has heard no take yet.
    init(empty channels: Int) {
        raw = Self.room()
        ore_mics_rtf_prior_init(raw, Int32(channels))
    }

    /// A copy to go on from.
    init(copyOf other: OreThreeMicPrior) {
        raw = Self.room()
        raw.update(from: other.raw, count: 1)
    }

    init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        raw = Self.room()
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: raw, count: Self.byteCount))
    }

    deinit { raw.deallocate() }

    public var takes: Float { raw.pointee.takes }
    public var pointer: UnsafePointer<ore_mics_rtf_prior> { UnsafePointer(raw) }
    var data: Data { Data(bytes: raw, count: Self.byteCount) }

    func isValid(channels: Int) -> Bool {
        ore_mics_rtf_prior_is_valid(raw, Int32(channels)) == 1
    }

    private static func room() -> UnsafeMutablePointer<ore_mics_rtf_prior> {
        let bytes = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: MemoryLayout<ore_mics_rtf_prior>.alignment
        )
        memset(bytes, 0, byteCount)
        return bytes.bindMemory(to: ore_mics_rtf_prior.self, capacity: 1)
    }
}

/// Thread-safe persistent store for the 1,025-bin quiet-learned owner
/// Relative Transfer Function direction prior (`ore_mics_rtf_prior`, ~51 KB POD).
///
/// Guarantees:
/// - Holds strictly zero audio and zero voiceprint — only relative transfer
///   functions across built-in microphones and online inter-take variance.
/// - Persists atomically as mode `0600`, excluded from backups via
///   `LocalFile.writeOutOfBackup(_:to:)`.
/// - Never creates an empty file before the first verified quiet solo take enrolls.
/// - `invalidateInMemory` / `clear` bump a generation counter so an in-flight
///   background enroll can never write back after "Delete my voice" or "Delete all".
public final class OreThreeMicDirectionStore: @unchecked Sendable {
    public static let fileName = ThreeMicSettings.directionPriorFileName

    public let fileURL: URL
    private let lock = NSLock()
    private var cached: OreThreeMicPrior?
    private var loadedFromDisk = false
    private var blockedByPendingDeletion = false
    private var generation: UInt64 = 0

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// True if a valid prior is cached in memory or present on disk (and not blocked
    /// by an unfinished pending deletion).
    public var hasStoredPrior: Bool {
        lock.withLock {
            if blockedByPendingDeletion { return false }
            if cached != nil { return true }
            return FileManager.default.fileExists(atPath: fileURL.path)
        }
    }

    /// Enforces mode `0600` and backup exclusion on an existing prior file without
    /// creating one when absent.
    public func hardenIfPresent() {
        LocalFile.hardenPrivateFile(at: fileURL)
    }

    /// Loads and validates the stored 1,025-bin RTF prior for `channels` microphones,
    /// returning `nil` if absent, blocked by pending deletion, or invalid.
    public func load(channels: Int = ThreeMicSettings.expectedChannelCount) -> OreThreeMicPrior? {
        lock.withLock {
            loadLocked(channels: channels)
        }
    }

    /// Returns a snapshot of the stored prior for `channels`, or `nil` when none is valid.
    public func snapshot(channels: Int) -> OreThreeMicPrior? {
        load(channels: channels)
    }

    /// Current invalidation generation. Callers handing enrollment to a
    /// background task capture this at handoff and require it at enrollment
    /// and commit.
    public var currentGeneration: UInt64 {
        lock.withLock { generation }
    }

    /// Updates the stored 1,025-bin RTF prior from one verified solo quiet built-in
    /// multi-channel take (`planar[ch][0..<frames]` at 16 kHz or 48 kHz) and persists
    /// the POD float vector atomically (`0600`, out of backup). Strictly zero audio is saved.
    /// Returns `true` if the prior was updated and saved.
    @discardableResult
    public func enroll(
        planar: [[Float]],
        sampleRate: Int,
        expectedGeneration: UInt64? = nil
    ) -> Bool {
        let channels = planar.count
        guard ThreeMicSettings.supportedSampleRates.contains(sampleRate),
              channels >= 2, channels <= Int(ORE_MICS_MAX_CHANNELS),
              let frames = planar.first?.count, frames > 0,
              planar.allSatisfy({ $0.count == frames }) else {
            return false
        }

        let start: (gen: UInt64, prior: OreThreeMicPrior)? = lock.withLock {
            guard !blockedByPendingDeletion else { return nil }
            if let expectedGeneration, generation != expectedGeneration { return nil }
            let base = loadLocked(channels: channels) ?? OreThreeMicPrior(empty: channels)
            return (generation, base)
        }
        guard let start else { return false }

        let working = OreThreeMicPrior(copyOf: start.prior)
        let updated: Int32 = OreThreeMicSession.withPlanarPointers(planar, channels: channels) { ptrs in
            ore_mics_rtf_prior_enroll(working.raw, Int32(sampleRate), Int32(channels), ptrs, Int32(frames))
        }
        guard updated == 1, working.isValid(channels: channels) else {
            return false
        }

        let bytes = working.data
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

    /// Clears the in-memory prior and invalidates any in-flight background enroll.
    /// When `blockReload` is `true`, subsequent loads refuse to read a stuck on-disk file
    /// until `allowReloadAfterDeletionCleared()` is called.
    public func invalidateInMemory(blockReload: Bool = false) {
        lock.withLock {
            generation &+= 1
            cached = nil
            loadedFromDisk = true
            blockedByPendingDeletion = blockReload
        }
    }

    /// Re-enables disk loading/enrollment once a stuck pending deletion completes.
    public func allowReloadAfterDeletionCleared() {
        lock.withLock {
            blockedByPendingDeletion = false
            loadedFromDisk = false
            cached = nil
        }
    }

    /// Invalidates in-memory state and removes the file (and any temp leftovers) from disk.
    public func clear() throws {
        lock.withLock {
            generation &+= 1
            cached = nil
            loadedFromDisk = true
            blockedByPendingDeletion = false
        }
        try LocalFile.removeWithLeftovers(at: fileURL)
    }

    // MARK: - POD Serialization (LocalFile only, zero network surface)

    public static func readPrior(from url: URL, channels: Int) -> OreThreeMicPrior? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        LocalFile.hardenPrivateFile(at: url)
        guard let data = try? LocalFile.read(url), let prior = OreThreeMicPrior(data: data),
              prior.isValid(channels: channels) else {
            return nil
        }
        return prior
    }

    private func loadLocked(channels: Int) -> OreThreeMicPrior? {
        guard !blockedByPendingDeletion else { return nil }
        if !loadedFromDisk {
            cached = Self.readPrior(from: fileURL, channels: channels)
            loadedFromDisk = true
        }
        guard let cached, cached.isValid(channels: channels) else { return nil }
        return cached
    }
}

/// Joins the raw channels of a finished take, or of its start, with `ore_mics.c`.
public struct OreThreeMicSession: ThreeMicSession {
    let sampleRate: Int
    let channels: Int
    let rtfPrior: OreThreeMicPrior?
    private let onEnroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)?

    public init?(
        sampleRate: Int,
        channels: Int,
        rtfPrior: OreThreeMicPrior? = nil,
        onEnroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)? = nil
    ) {
        guard ThreeMicSettings.supportedSampleRates.contains(sampleRate),
              channels >= 2, channels <= Int(ORE_MICS_MAX_CHANNELS) else { return nil }
        self.sampleRate = sampleRate
        self.channels = channels
        self.rtfPrior = rtfPrior.flatMap { $0.isValid(channels: channels) ? $0 : nil }
        self.onEnroll = onEnroll
    }

    public func joinOffline(planar: [[Float]], fddt: [Float]?) -> [Float]? {
        guard planar.count == channels, let frames = planar.first?.count,
              planar.allSatisfy({ $0.count == frames }) else { return nil }
        let count = sampleRate == 48_000 ? frames / 3 : frames
        guard count > 0 else { return nil }
        let rows = fddt.flatMap { $0.count.isMultiple(of: 4) && $0.allSatisfy(\.isFinite) ? $0 : nil } ?? []
        var joined = [Float](repeating: 0, count: count)
        var wrote: Int32 = 0
        let status: ore_status = Self.withPlanarPointers(planar, channels: channels) { channelsPtr in
            joined.withUnsafeMutableBufferPointer { out in
                rows.withUnsafeBufferPointer { rowsBuf in
                    let fddtPtr = rows.isEmpty ? nil : rowsBuf.baseAddress
                    let nFddt = Int32(rows.count / 4)
                    return withExtendedLifetime(rtfPrior) {
                        var config = ore_mics_offline_ex_config(
                            sample_rate: Int32(sampleRate),
                            channels: Int32(channels),
                            cacgmm_rounds: 0,
                            enable_head_track: 1,
                            prior: nil,
                            rtf_prior: rtfPrior?.pointer
                        )
                        return ore_mics_join_offline_ex(
                            &config, channelsPtr, Int32(frames),
                            fddtPtr, nFddt, nil, 0,
                            out.baseAddress, &wrote, nil, nil
                        )
                    }
                }
            }
        }
        guard status == ORE_OK, Int(wrote) == count else { return nil }
        return joined
    }

    @discardableResult
    public func enrollQuietOwnerDirection(planar: [[Float]]) -> Bool {
        enrollQuietOwnerDirection(planar: planar, expectedGeneration: nil)
    }

    @discardableResult
    public func enrollQuietOwnerDirection(planar: [[Float]], expectedGeneration: UInt64?) -> Bool {
        onEnroll?(planar, sampleRate, expectedGeneration) ?? false
    }

    // MARK: - C interop helpers

    static func withPlanarPointers<R>(
        _ planar: [[Float]],
        channels: Int,
        _ body: (UnsafePointer<UnsafePointer<Float>?>) -> R
    ) -> R {
        func recurse(
            _ index: Int,
            _ accum: inout [UnsafePointer<Float>?]
        ) -> R {
            if index == channels {
                return accum.withUnsafeBufferPointer { buf in
                    body(buf.baseAddress!)
                }
            }
            return planar[index].withUnsafeBufferPointer { chBuf in
                accum.append(chBuf.baseAddress)
                defer { accum.removeLast() }
                return recurse(index + 1, &accum)
            }
        }
        var accum: [UnsafePointer<Float>?] = []
        accum.reserveCapacity(channels)
        return recurse(0, &accum)
    }
}

/// Joins raw multi-channel audio causally while the person speaks using
/// `ore_mics_live` (fixed single allocation, 96 ms delay, zero allocations
/// inside the C engine after open).
public final class OreThreeMicLiveSession: ThreeMicLiveSession, @unchecked Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let latencySamples16k: Int

    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var decPhase = 0
    private var inputSamples16k = 0
    private var skippedLatency = 0
    private var emittedSamples16k = 0
    private var flushed = false
    private var scratch16k: [Float]
    /// The start of the take as the microphones gave it, a channel each, and Voice
    /// Lock's rows over it: what `joinedAgain` goes by.
    private var raw: [[Float]]
    private let mostRaw: Int
    private var rows: [Float] = []
    private var again: (samples: Int, rows: [Float], sound: [Float])?
    private let rtfPrior: OreThreeMicPrior?
    private let onEnroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)?

    public init?(
        sampleRate: Int,
        channels: Int,
        aimIntervalMs: Int = 0,
        rounds: Int = 0,
        rtfPrior: OreThreeMicPrior? = nil,
        onEnroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)? = nil
    ) {
        guard ThreeMicSettings.supportedSampleRates.contains(sampleRate),
              channels >= 2, channels <= Int(ORE_MICS_MAX_CHANNELS),
              aimIntervalMs >= 0, rounds >= 0 else {
            return nil
        }
        var cfg = ore_mics_live_config(
            sample_rate: Int32(sampleRate),
            channels: Int32(channels),
            want_48k_out: 0,
            aim_interval_ms: Int32(aimIntervalMs),
            cacgmm_rounds: Int32(rounds),
            prior: nil
        )
        guard let opened = ore_mics_live_open(&cfg) else { return nil }
        if let rtfPrior, rtfPrior.isValid(channels: channels) {
            ore_mics_live_set_rtf_prior(opened, rtfPrior.pointer)
            self.rtfPrior = rtfPrior
        } else {
            self.rtfPrior = nil
        }
        self.onEnroll = onEnroll
        self.sampleRate = sampleRate
        self.channels = channels
        self.latencySamples16k = Int(ore_mics_live_latency_samples_16k(opened))
        self.handle = opened
        self.scratch16k = [Float](repeating: 0, count: Int(ORE_MICS_FFT_SIZE) * 2)
        self.raw = [[Float]](repeating: [], count: channels)
        self.mostRaw = ThreeMicLookBack.most * (sampleRate / 16_000)
    }

    deinit {
        if let handle {
            ore_mics_live_close(handle)
        }
    }

    public func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
        lock.withLock {
            guard let handle, !flushed, frames >= 0 else { return nil }
            if frames == 0 { return [] }
            guard samples.count >= frames * channels, let base = samples.baseAddress else { return nil }

            let added16k: Int
            let nextPhase: Int
            if sampleRate == 48_000 {
                let total = decPhase + frames
                added16k = total / 3
                nextPhase = total % 3
            } else {
                added16k = frames
                nextPhase = decPhase
            }

            let needed = max(added16k + Int(ORE_MICS_HOP_SIZE) * 2, Int(ORE_MICS_FFT_SIZE))
            if scratch16k.count < needed {
                scratch16k = [Float](repeating: 0, count: needed)
            }
            var got16: Int32 = 0
            let rc = scratch16k.withUnsafeMutableBufferPointer { dst in
                ore_mics_live_process_interleaved(
                    handle,
                    base,
                    Int32(frames),
                    dst.baseAddress,
                    Int32(dst.count),
                    &got16,
                    nil,
                    0,
                    nil
                )
            }
            guard rc == ORE_OK else { return nil }
            decPhase = nextPhase
            inputSamples16k += added16k
            let kept = newRaw(frames)
            for channel in 0..<channels { raw[channel] += (0..<kept).lazy.map { base[$0 * self.channels + channel] } }
            return alignedSliceLocked(rawCount: Int(got16))
        }
    }

    public func processPlanar(_ planar: [[Float]]) -> [Float]? {
        lock.withLock {
            guard let handle, !flushed,
                  planar.count == channels,
                  let frames = planar.first?.count,
                  planar.allSatisfy({ $0.count == frames }) else {
                return nil
            }
            if frames == 0 { return [] }

            let added16k: Int
            let nextPhase: Int
            if sampleRate == 48_000 {
                let total = decPhase + frames
                added16k = total / 3
                nextPhase = total % 3
            } else {
                added16k = frames
                nextPhase = decPhase
            }

            let needed = max(added16k + Int(ORE_MICS_HOP_SIZE) * 2, Int(ORE_MICS_FFT_SIZE))
            if scratch16k.count < needed {
                scratch16k = [Float](repeating: 0, count: needed)
            }
            var got16: Int32 = 0
            let rc = OreThreeMicSession.withPlanarPointers(planar, channels: channels) { ptrs in
                scratch16k.withUnsafeMutableBufferPointer { dst in
                    ore_mics_live_process_planar(
                        handle,
                        ptrs,
                        Int32(frames),
                        dst.baseAddress,
                        Int32(dst.count),
                        &got16,
                        nil,
                        0,
                        nil
                    )
                }
            }
            guard rc == ORE_OK else { return nil }
            decPhase = nextPhase
            inputSamples16k += added16k
            let kept = newRaw(frames)
            for channel in 0..<channels { raw[channel] += planar[channel][..<kept] }
            return alignedSliceLocked(rawCount: Int(got16))
        }
    }

    public func flush() -> [Float]? {
        lock.withLock {
            guard let handle, !flushed else { return [] }
            flushed = true
            let needed = Int(ORE_MICS_FFT_SIZE) * 2
            if scratch16k.count < needed {
                scratch16k = [Float](repeating: 0, count: needed)
            }
            var got16: Int32 = 0
            let rc = scratch16k.withUnsafeMutableBufferPointer { dst in
                ore_mics_live_flush(
                    handle,
                    dst.baseAddress,
                    Int32(dst.count),
                    &got16,
                    nil,
                    0,
                    nil
                )
            }
            guard rc == ORE_OK else { return nil }
            let count = Int(got16)
            let drop = min(latencySamples16k - skippedLatency, count)
            skippedLatency += drop
            let available = max(0, count - drop)
            let remaining = max(0, inputSamples16k - emittedSamples16k)
            let keep = min(available, remaining)
            emittedSamples16k += keep
            return keep > 0 ? Array(scratch16k[drop..<(drop + keep)]) : []
        }
    }

    public func joinedAgain(first samples: Int) -> [Float]? {
        let step = sampleRate / 16_000
        let held = lock.withLock { () -> (raw: [[Float]], rows: [Float], again: [Float]?)? in
            guard handle != nil, samples > 0, samples <= inputSamples16k, raw[0].count >= samples * step else { return nil }
            let rows = Array(rows.prefix(4 * (samples / ThreeMicLiveStream.MarkWindow.stepSamples)))
            return (raw, rows, again?.samples == samples && again?.rows == rows ? again?.sound : nil)
        }
        guard let held else { return nil }
        if let again = held.again { return again }
        // Beside the running join, which may go on meanwhile.
        guard let sound = OreThreeMicSession(sampleRate: sampleRate, channels: channels, rtfPrior: rtfPrior)?.joinOffline(
            planar: held.raw.map { $0.count == samples * step ? $0 : Array($0[..<(samples * step)]) }, fddt: held.rows
        ) else { return nil }
        lock.withLock { again = (samples, held.rows, sound) }
        return sound
    }

    @discardableResult
    public func enrollQuietOwnerDirection() -> Bool {
        enrollQuietOwnerDirection(expectedGeneration: nil)
    }

    @discardableResult
    public func enrollQuietOwnerDirection(expectedGeneration: UInt64?) -> Bool {
        let snapshot: [[Float]] = lock.withLock {
            let captured = raw
            raw = [[Float]](repeating: [], count: channels)
            return captured
        }
        guard snapshot.count == channels,
              let frames = snapshot.first?.count,
              frames >= sampleRate,
              snapshot.allSatisfy({ $0.count == frames }) else {
            return false
        }
        return onEnroll?(snapshot, sampleRate, expectedGeneration) ?? false
    }

    private func newRaw(_ frames: Int) -> Int { min(frames, mostRaw - raw[0].count) }

    @discardableResult
    public func pushMark(startSample16k: Int64, endSample16k: Int64, ownerProbability: Float) -> Bool {
        lock.withLock {
            guard let handle, !flushed, endSample16k > startSample16k, ownerProbability.isFinite else {
                return false
            }
            return ore_mics_live_push_mark(handle, startSample16k, endSample16k, ownerProbability) == ORE_OK
        }
    }

    @discardableResult
    public func pushFDDT(firstStep: Int, fddt: [Float]) -> Bool {
        lock.withLock {
            guard let handle, !flushed, firstStep >= 0,
                  fddt.count.isMultiple(of: 4),
                  fddt.allSatisfy(\.isFinite) else {
                return false
            }
            let steps = fddt.count / 4
            guard steps > 0 else { return true }
            let rc = fddt.withUnsafeBufferPointer { ptr in
                ore_mics_live_push_fddt(handle, Int32(firstStep), ptr.baseAddress, Int32(steps))
            }
            guard rc == ORE_OK else { return false }
            let end = min(firstStep + steps, ThreeMicLookBack.most / ThreeMicLiveStream.MarkWindow.stepSamples)
            if firstStep < end {
                if rows.count < 4 * end { rows += [Float](repeating: 0, count: 4 * end - rows.count) }
                rows.replaceSubrange((4 * firstStep)..<(4 * end), with: fddt[..<(4 * (end - firstStep))])
            }
            return true
        }
    }

    public func stats() -> ThreeMicLiveStats {
        lock.withLock {
            guard let handle else { return ThreeMicLiveStats() }
            var raw = ore_mics_live_stats()
            ore_mics_live_get_stats(handle, &raw)
            let dead: [Bool] = withUnsafeBytes(of: raw.channel_dead) { buf in
                let ints = buf.bindMemory(to: Int32.self)
                return (0..<channels).map { ints[$0] != 0 }
            }
            let clipped: [Bool] = withUnsafeBytes(of: raw.channel_clipped) { buf in
                let ints = buf.bindMemory(to: Int32.self)
                return (0..<channels).map { ints[$0] != 0 }
            }
            return ThreeMicLiveStats(
                activeChannelsMask: Int(raw.active_channels_mask),
                refChannel: Int(raw.ref_channel),
                usedVoiceLock: raw.used_voice_lock != 0,
                framesProcessed: Int(raw.frames_processed),
                aimUpdates: Int(raw.aim_updates),
                channelDead: dead,
                channelClipped: clipped,
                memoryBytes: Int(ore_mics_live_memory_bytes(handle))
            )
        }
    }

    private func alignedSliceLocked(rawCount: Int) -> [Float] {
        guard rawCount > 0 else { return [] }
        let drop = min(latencySamples16k - skippedLatency, rawCount)
        skippedLatency += drop
        let emitCount = rawCount - drop
        guard emitCount > 0 else { return [] }
        emittedSamples16k += emitCount
        return Array(scratch16k[drop..<(drop + emitCount)])
    }
}

/// App-facing `ThreeMicCaptureProvider` backed by `ore_mics`. Voice Lock is
/// asked through a closure, which `AppState` sets once its profiles are there.
public final class OreThreeMicProvider: ThreeMicCaptureProvider, @unchecked Sendable {
    public typealias VoiceLockMarksProvider = @Sendable ([Float], String?) async -> ThreeMicMarks?
    public typealias LiveMarkConsumer = @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void

    private let enabledCheck: @Sendable () -> Bool
    private let modeCheck: @Sendable () -> ThreeMicJoinMode
    private let whisperOwnerCheck: @Sendable () -> Bool
    private let aimCheck: @Sendable () -> Bool
    private let keepers: OreKeeperLoader
    private let lock = NSLock()
    private var marksProvider: VoiceLockMarksProvider?
    private var directionStore: OreThreeMicDirectionStore?
    private var voiceIsKnown = false
    private var whisperIsKnown = false
    private var lipsAreRead = false
    private var isOneEnough = false
    private var habit: WhisperHabit
    private let onHabit: @Sendable (Bool) -> Void
    private var onAimedWhisper: (@Sendable ([Float]) -> Void)?
    private var activeRawDiscard: (session: DictationSessionID, discard: @Sendable () -> Void)?
    private let liveMarkRouter = ThreeMicLiveMarkRouter()

    public init(
        isEnabled: @escaping @Sendable () -> Bool,
        joinMode: @escaping @Sendable () -> ThreeMicJoinMode = { .live },
        directionStore: OreThreeMicDirectionStore? = nil,
        isWhisperOwnerEnabled: @escaping @Sendable () -> Bool = { false },
        aimsAtMe: @escaping @Sendable () -> Bool = { false },
        keepers: OreKeeperLoader = OreKeeperLoader(),
        whispersLately: Bool = false,
        onHabit: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        habit = WhisperHabit(isWhispering: whispersLately)
        self.onHabit = onHabit
        enabledCheck = isEnabled
        aimCheck = aimsAtMe
        self.keepers = keepers
        modeCheck = joinMode
        whisperOwnerCheck = isWhisperOwnerEnabled
        self.directionStore = directionStore
    }

    public func setVoiceLockMarksProvider(_ provider: VoiceLockMarksProvider?) {
        lock.withLock { marksProvider = provider }
    }

    public func setDirectionStore(_ store: OreThreeMicDirectionStore?) {
        lock.withLock { directionStore = store }
    }

    public var currentDirectionStore: OreThreeMicDirectionStore? {
        lock.withLock { directionStore }
    }

    /// Without a voice to go by the joiner would have to guess who the person is. The
    /// person whose voice isn't taught, or who has Voice Lock off, keeps one microphone.
    public var knowsVoice: Bool {
        get { lock.withLock { voiceIsKnown } }
        set { lock.withLock { voiceIsKnown = newValue } }
    }

    /// True only when Voice Lock is on, a whispered mark is taught, and `whisper-owner.bin` loaded.
    public var knowsWhisper: Bool {
        get { lock.withLock { whisperIsKnown } }
        set { lock.withLock { whisperIsKnown = newValue } }
    }

    /// The camera reads lips in the next dictation. They are asked only about a whisper that the
    /// three heard, so nobody waits for a habit: already the first one counts.
    public var readsLips: Bool {
        get { lock.withLock { lipsAreRead } }
        set { lock.withLock { lipsAreRead = newValue } }
    }

    /// A lesson hears one microphone, whatever was whispered before it, and says nothing about
    /// how they speak otherwise.
    public var hearsOneMicrophone: Bool {
        get { lock.withLock { isOneEnough } }
        set { lock.withLock { isOneEnough = newValue } }
    }

    public func isEnabled() -> Bool { aims() || (enabledCheck() && knowsVoice) }

    /// Whether the small network aims the next take. It hears by itself who speaks to
    /// the laptop, so it needs no taught voice.
    public func aims() -> Bool { aimCheck() && keepers.loaded != nil }

    /// The network aims whispers, and voices beside others. Nobody else needs it, and with
    /// everybody else other programs would hear the MacBook quietly for nothing.
    public func wantsThreeMicrophones() -> Bool {
        let aims = aims()
        return lock.withLock { !isOneEnough && (!aims || lipsAreRead || habit.isWorthAiming) }
    }

    /// Beside others the voice comes through better with them, and a lost first word is worse.
    public func wantsThemAtOnce() -> Bool {
        let aims = aims()
        return lock.withLock { !isOneEnough && (!aims || lipsAreRead || habit.isWhispering) }
    }

    /// So much of a take tells whether it is whispered and who else speaks. More would only cost power.
    static let telling = 10 * 16_000

    public func heard(_ samples: [Float], signs: [AimSigns]) {
        guard aimCheck(), !hearsOneMicrophone, WhisperHabit.learns(from: Double(samples.count) / 16_000),
              let keeper = keepers.loaded else { return }
        if !signs.isEmpty {
            change { $0.heard(signs) }
            // Of a take in pieces the first one speaks for its own seconds only.
            if LastWhisper.mayLearn(from: signs[0]), let onWhisper = lock.withLock({ onAimedWhisper }) {
                onWhisper(Array(samples.prefix(Int(LastWhisper.longest) * 16_000)))
            }
            return
        }
        let one = Array(samples.prefix(Self.telling))
        guard let signs = keeper.aim([one, one, one])?.signs else { return }
        change { $0.heard([signs], fromOneMicrophone: true) }
    }

    /// What the network says of a take that one microphone heard, for the lips. Nil where it is
    /// switched off or isn't loaded.
    public func signs(ofOneMicrophone samples: [Float]) -> AimSigns? {
        guard aimCheck() else { return nil }
        return keepers.loaded?.aim([samples, samples, samples])?.signs
    }

    /// Who wants to hear the beginning of every whisper that teaches whose it is (`LastWhisper`).
    public func setWhisperListener(_ listener: (@Sendable ([Float]) -> Void)?) {
        lock.withLock { onAimedWhisper = listener }
    }

    /// Ramble has just asked the person to whisper.
    public func expectWhisper() { change { $0.expect() } }

    private func change(_ note: (inout WhisperHabit) -> Void) {
        let new = lock.withLock { () -> Bool? in
            let old = habit.isWhispering
            note(&habit)
            return habit.isWhispering == old ? nil : habit.isWhispering
        }
        if let new { onHabit(new) }
    }

    /// Has the network ready before the first take that wants it.
    public func prepareToAim(then isReady: @escaping @Sendable () -> Void = {}) {
        guard aimCheck() else { return }
        guard keepers.loaded == nil else { return isReady() }
        let keepers = keepers
        Task.detached(priority: .utility) {
            keepers.load()
            isReady()
        }
    }

    public func isWhisperOwnerEnabled() -> Bool { whisperOwnerCheck() && knowsWhisper }

    public func registerRawAudioDiscard(
        for session: DictationSessionID,
        _ discard: @escaping @Sendable () -> Void
    ) {
        lock.withLock { activeRawDiscard = (session, discard) }
    }

    public func unregisterRawAudioDiscard(for session: DictationSessionID) {
        lock.withLock {
            if activeRawDiscard?.session == session { activeRawDiscard = nil }
        }
    }

    /// Immediately frees any raw 48 kHz three-microphone audio held by an active capture
    /// (called on "Delete all" and "Delete my voice").
    public func discardActiveRawAudio() {
        let work: (@Sendable () -> Void)? = lock.withLock {
            defer { activeRawDiscard = nil }
            return activeRawDiscard?.discard
        }
        work?()
    }

    /// The network hears a take as a whole, when it is finished or pauses.
    public func joinMode() -> ThreeMicJoinMode { aims() ? .offline : modeCheck() }

    public func openSession(sampleRate: Int, channels: Int) -> (any ThreeMicSession)? {
        if aimCheck(), let keeper = keepers.loaded {
            return OreKeeperSession(keeper: keeper, sampleRate: sampleRate, channels: channels)
        }
        let store = lock.withLock { directionStore }
        let prior = store?.snapshot(channels: channels)
        var enroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)?
        if let store {
            enroll = { planar, rate, expectedGeneration in
                store.enroll(planar: planar, sampleRate: rate, expectedGeneration: expectedGeneration)
            }
        }
        return OreThreeMicSession(sampleRate: sampleRate, channels: channels, rtfPrior: prior, onEnroll: enroll)
    }

    public func openLiveSession(sampleRate: Int, channels: Int) -> (any ThreeMicLiveSession)? {
        let store = lock.withLock { directionStore }
        let prior = store?.snapshot(channels: channels)
        var enroll: (@Sendable ([[Float]], Int, UInt64?) -> Bool)?
        if let store {
            enroll = { planar, rate, expectedGeneration in
                store.enroll(planar: planar, sampleRate: rate, expectedGeneration: expectedGeneration)
            }
        }
        return OreThreeMicLiveSession(sampleRate: sampleRate, channels: channels, rtfPrior: prior, onEnroll: enroll)
    }

    public func voiceLockMarks(samples16k: [Float], deviceUID: String?) async -> ThreeMicMarks? {
        guard let provider = lock.withLock({ marksProvider }), !samples16k.isEmpty else { return nil }
        return await provider(samples16k, deviceUID)
    }

    public func registerLiveMarkConsumer(
        for session: DictationSessionID,
        _ consumer: @escaping LiveMarkConsumer
    ) {
        liveMarkRouter.register(take: session, consumer: consumer)
    }

    public func unregisterLiveMarkConsumer(for session: DictationSessionID) {
        liveMarkRouter.unregister(take: session)
    }

    /// Forwards Voice Lock FDDT rows computed elsewhere during `session`
    /// (for example by the voice cleaner) straight into that take's live joiner,
    /// dropping anything that arrives late after another take has registered.
    @discardableResult
    public func pushLiveVoiceLockFDDT(
        for session: DictationSessionID,
        firstStep: Int = 0,
        fddt: [Float]
    ) -> Bool {
        liveMarkRouter.deliver(for: session, firstStep: firstStep, fddt: fddt)
    }
}

/// Standalone multi-channel WAV joiner used by `asr-bench join-mics` and tests
/// (reads/writes via `AVAudioFile` without `Data(contentsOf:)`).
public enum OreThreeMicJoiner {
    public enum Mode: String, Sendable {
        case offline
        case streaming
        case live
    }

    public struct Result: Sendable, Equatable {
        public let inputSampleRate: Int
        public let inputChannels: Int
        public let inputFrames: Int
        public let outputSampleRate: Int
        public let outputFrames: Int
        public let usedVoiceLock: Bool
        public let elapsedMilliseconds: Double
    }

    public enum Failure: Error, LocalizedError, Sendable {
        case unreadableInput(String)
        case unsupportedFormat(String)
        case joinFailed(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case let .unreadableInput(msg): return msg
            case let .unsupportedFormat(msg): return msg
            case let .joinFailed(msg): return msg
            case let .writeFailed(msg): return msg
            }
        }
    }

    /// Enrolls one quiet multi-channel WAV into a stored 1,025-bin owner RTF prior file
    /// (`0600`, out of backup, zero audio saved). Returns `true` if updated.
    @discardableResult
    public static func enrollRTFPrior(
        inputURL: URL,
        priorURL: URL
    ) throws -> Bool {
        let (planar, inRate) = try readPlanarWAV(url: inputURL)
        guard ThreeMicSettings.supportedSampleRates.contains(inRate) else {
            throw Failure.unsupportedFormat("input rate \(inRate) Hz unsupported (need 16000 or 48000 Hz)")
        }
        guard planar.count >= 2, planar.count <= Int(ORE_MICS_MAX_CHANNELS) else {
            throw Failure.unsupportedFormat("prior enrollment requires 2..\(ORE_MICS_MAX_CHANNELS) channels")
        }
        let store = OreThreeMicDirectionStore(fileURL: priorURL)
        return store.enroll(planar: planar, sampleRate: inRate)
    }

    public static func joinWAV(
        inputURL: URL,
        outputURL: URL,
        mode: Mode = .offline,
        outputSampleRate: Int = 16_000,
        speakerWeightsURL: URL? = nil,
        ownerWAVURL: URL? = nil,
        rtfPriorURL: URL? = nil,
        rounds: Int = 0,
        headTrack: Bool = true
    ) throws -> Result {
        guard ThreeMicSettings.supportedSampleRates.contains(outputSampleRate) else {
            throw Failure.unsupportedFormat("output sample rate must be 16000 or 48000 Hz")
        }

        let (planar, inRate) = try readPlanarWAV(url: inputURL)
        let ch = planar.count
        let frames = planar[0].count
        guard ThreeMicSettings.supportedSampleRates.contains(inRate) else {
            throw Failure.unsupportedFormat("input rate \(inRate) Hz unsupported (need 16000 or 48000 Hz)")
        }
        if outputSampleRate == 48_000, inRate != 48_000 {
            throw Failure.unsupportedFormat("48000 Hz output requires 48000 Hz input")
        }

        // Honest passthrough for 1-channel inputs
        if ch == 1 {
            let outSamples: [Float]
            if inRate == 48_000, outputSampleRate == 16_000 {
                outSamples = decimate3x(planar[0])
            } else {
                outSamples = planar[0]
            }
            try writeMonoWAV(samples: outSamples, sampleRate: outputSampleRate, to: outputURL)
            return Result(
                inputSampleRate: inRate,
                inputChannels: 1,
                inputFrames: frames,
                outputSampleRate: outputSampleRate,
                outputFrames: outSamples.count,
                usedVoiceLock: false,
                elapsedMilliseconds: 0
            )
        }

        // Optional Voice Lock FDDT marks computed on mic 0 using native ore_speaker
        let fddt: [Float]? = try computeOptionalVoiceLockFDDT(
            mic0: planar[0],
            inRate: inRate,
            speakerWeightsURL: speakerWeightsURL,
            ownerWAVURL: ownerWAVURL
        )

        let rtfPrior: OreThreeMicPrior? = rtfPriorURL.flatMap {
            OreThreeMicDirectionStore.readPrior(from: $0, channels: ch)
        }

        let n16Expected = inRate == 48_000 ? (frames / 3) : frames
        var out16 = [Float](repeating: 0, count: n16Expected + Int(ORE_MICS_FFT_SIZE) * 2)
        var out48 = outputSampleRate == 48_000
            ? [Float](repeating: 0, count: frames + Int(ORE_MICS_FFT_SIZE) * 6)
            : []

        let started = ContinuousClock.now
        let finalSamples: [Float]

        switch mode {
        case .offline:
            var wrote16: Int32 = 0
            let nFddt = (fddt?.count ?? 0) / 4
            let rc: ore_status = OreThreeMicSession.withPlanarPointers(planar, channels: ch) { ptrs in
                out16.withUnsafeMutableBufferPointer { dst16 in
                    let dst16Base = dst16.baseAddress
                    func invoke(
                        _ cfgPtr: UnsafePointer<ore_mics_offline_ex_config>,
                        _ dst48Base: UnsafeMutablePointer<Float>?
                    ) -> ore_status {
                        if let fddt, nFddt > 0 {
                            return fddt.withUnsafeBufferPointer { fPtr in
                                ore_mics_join_offline_ex(
                                    cfgPtr, ptrs, Int32(frames),
                                    fPtr.baseAddress, Int32(nFddt), nil, 0,
                                    dst16Base, &wrote16, dst48Base, nil
                                )
                            }
                        } else {
                            return ore_mics_join_offline_ex(
                                cfgPtr, ptrs, Int32(frames),
                                nil, 0, nil, 0,
                                dst16Base, &wrote16, dst48Base, nil
                            )
                        }
                    }
                    func invokeWithPrior(_ priorPtr: UnsafePointer<ore_mics_rtf_prior>?) -> ore_status {
                        var cfg = ore_mics_offline_ex_config(
                            sample_rate: Int32(inRate),
                            channels: Int32(ch),
                            cacgmm_rounds: Int32(rounds),
                            enable_head_track: headTrack ? 1 : 0,
                            prior: nil,
                            rtf_prior: priorPtr
                        )
                        if outputSampleRate == 48_000 {
                            return out48.withUnsafeMutableBufferPointer { dst48 in
                                invoke(&cfg, dst48.baseAddress)
                            }
                        } else {
                            return invoke(&cfg, nil)
                        }
                    }
                    return withExtendedLifetime(rtfPrior) { invokeWithPrior(rtfPrior?.pointer) }
                }
            }
            guard rc == ORE_OK, wrote16 > 0 else {
                throw Failure.joinFailed("ore_mics_join_offline_ex failed (\(rc.rawValue))")
            }
            finalSamples = outputSampleRate == 48_000
                ? Array(out48.prefix(frames))
                : Array(out16.prefix(Int(wrote16)))

        case .streaming:
            var cfg = ore_mics_config(
                sample_rate: Int32(inRate),
                channels: Int32(ch),
                want_48k_out: outputSampleRate == 48_000 ? 1 : 0,
                prior: nil
            )
            guard let m = ore_mics_open(&cfg) else {
                throw Failure.joinFailed("ore_mics_open failed")
            }
            defer { ore_mics_close(m) }
            if let rtfPrior {
                ore_mics_set_rtf_prior(m, rtfPrior.pointer)
            }

            let chunk = inRate == 48_000 ? 512 : 256
            let lagSamples16k = 8_000 // 0.5 s simulated Voice Lock lag
            var nextStep = 0
            let totalSteps = (fddt?.count ?? 0) / 4
            var w16 = 0
            var w48 = 0
            var pos = 0

            while pos < frames {
                let len = min(chunk, frames - pos)
                let slice = planar.map { Array($0[pos..<(pos + len)]) }
                var got16: Int32 = 0
                var got48: Int32 = 0
                let rc: ore_status = OreThreeMicSession.withPlanarPointers(slice, channels: ch) { ptrs in
                    out16.withUnsafeMutableBufferPointer { d16 in
                        if outputSampleRate == 48_000 {
                            return out48.withUnsafeMutableBufferPointer { d48 in
                                ore_mics_process_planar(
                                    m, ptrs, Int32(len),
                                    d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &got16,
                                    d48.baseAddress!.advanced(by: w48), Int32(d48.count - w48), &got48
                                )
                            }
                        } else {
                            return ore_mics_process_planar(
                                m, ptrs, Int32(len),
                                d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &got16,
                                nil, 0, nil
                            )
                        }
                    }
                }
                guard rc == ORE_OK else {
                    throw Failure.joinFailed("ore_mics_process_planar failed (\(rc.rawValue))")
                }
                w16 += Int(got16)
                w48 += Int(got48)
                pos += len

                if let fddt, totalSteps > 0 {
                    let cur16 = inRate == 48_000 ? (pos / 3) : pos
                    let avail = (cur16 - lagSamples16k) / Int(ORE_SPEAKER_STEP_SAMPLES)
                    if avail > nextStep {
                        let count = min(avail - nextStep, totalSteps - nextStep)
                        if count > 0 {
                            let rows = Array(fddt[(nextStep * 4)..<((nextStep + count) * 4)])
                            rows.withUnsafeBufferPointer { rPtr in
                                _ = ore_mics_push_fddt(m, Int32(nextStep), rPtr.baseAddress, Int32(count))
                            }
                            nextStep += count
                        }
                    }
                }
            }

            var f16: Int32 = 0
            var f48: Int32 = 0
            _ = out16.withUnsafeMutableBufferPointer { d16 in
                if outputSampleRate == 48_000 {
                    return out48.withUnsafeMutableBufferPointer { d48 in
                        ore_mics_flush(
                            m,
                            d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &f16,
                            d48.baseAddress!.advanced(by: w48), Int32(d48.count - w48), &f48
                        )
                    }
                } else {
                    return ore_mics_flush(
                        m,
                        d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &f16,
                        nil, 0, nil
                    )
                }
            }
            w16 += Int(f16)
            w48 += Int(f48)

            let lat16 = Int(ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE)
            if outputSampleRate == 48_000 {
                let lat48 = lat16 * 3
                let keep = max(0, min(frames, w48 - lat48))
                finalSamples = keep > 0 ? Array(out48[lat48..<(lat48 + keep)]) : Array(out48.prefix(w48))
            } else {
                let keep = max(0, min(n16Expected, w16 - lat16))
                finalSamples = keep > 0 ? Array(out16[lat16..<(lat16 + keep)]) : Array(out16.prefix(w16))
            }

        case .live:
            var cfg = ore_mics_live_config(
                sample_rate: Int32(inRate),
                channels: Int32(ch),
                want_48k_out: outputSampleRate == 48_000 ? 1 : 0,
                aim_interval_ms: 0,
                cacgmm_rounds: Int32(rounds),
                prior: nil
            )
            guard let m = ore_mics_live_open(&cfg) else {
                throw Failure.joinFailed("ore_mics_live_open failed")
            }
            defer { ore_mics_live_close(m) }
            if let rtfPrior {
                ore_mics_live_set_rtf_prior(m, rtfPrior.pointer)
            }

            let chunk = inRate == 48_000 ? 512 : 256
            let lagSamples16k = 8_000 // 0.5 s simulated Voice Lock lag
            var nextStep = 0
            let totalSteps = (fddt?.count ?? 0) / 4
            var w16 = 0
            var w48 = 0
            var pos = 0

            while pos < frames {
                let len = min(chunk, frames - pos)
                let slice = planar.map { Array($0[pos..<(pos + len)]) }
                var got16: Int32 = 0
                var got48: Int32 = 0
                let rc: ore_status = OreThreeMicSession.withPlanarPointers(slice, channels: ch) { ptrs in
                    out16.withUnsafeMutableBufferPointer { d16 in
                        if outputSampleRate == 48_000 {
                            return out48.withUnsafeMutableBufferPointer { d48 in
                                ore_mics_live_process_planar(
                                    m, ptrs, Int32(len),
                                    d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &got16,
                                    d48.baseAddress!.advanced(by: w48), Int32(d48.count - w48), &got48
                                )
                            }
                        } else {
                            return ore_mics_live_process_planar(
                                m, ptrs, Int32(len),
                                d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &got16,
                                nil, 0, nil
                            )
                        }
                    }
                }
                guard rc == ORE_OK else {
                    throw Failure.joinFailed("ore_mics_live_process_planar failed (\(rc.rawValue))")
                }
                w16 += Int(got16)
                w48 += Int(got48)
                pos += len

                if let fddt, totalSteps > 0 {
                    let cur16 = inRate == 48_000 ? (pos / 3) : pos
                    let avail = (cur16 - lagSamples16k) / Int(ORE_SPEAKER_STEP_SAMPLES)
                    if avail > nextStep {
                        let count = min(avail - nextStep, totalSteps - nextStep)
                        if count > 0 {
                            let rows = Array(fddt[(nextStep * 4)..<((nextStep + count) * 4)])
                            rows.withUnsafeBufferPointer { rPtr in
                                _ = ore_mics_live_push_fddt(m, Int32(nextStep), rPtr.baseAddress, Int32(count))
                            }
                            nextStep += count
                        }
                    }
                }
            }

            var f16: Int32 = 0
            var f48: Int32 = 0
            let frc: ore_status = out16.withUnsafeMutableBufferPointer { d16 in
                if outputSampleRate == 48_000 {
                    return out48.withUnsafeMutableBufferPointer { d48 in
                        ore_mics_live_flush(
                            m,
                            d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &f16,
                            d48.baseAddress!.advanced(by: w48), Int32(d48.count - w48), &f48
                        )
                    }
                } else {
                    return ore_mics_live_flush(
                        m,
                        d16.baseAddress!.advanced(by: w16), Int32(d16.count - w16), &f16,
                        nil, 0, nil
                    )
                }
            }
            guard frc == ORE_OK else {
                throw Failure.joinFailed("ore_mics_live_flush failed (\(frc.rawValue))")
            }
            w16 += Int(f16)
            w48 += Int(f48)

            let lat16 = Int(ore_mics_live_latency_samples_16k(m))
            if outputSampleRate == 48_000 {
                let lat48 = lat16 * 3
                let keep = max(0, min(frames, w48 - lat48))
                finalSamples = keep > 0 ? Array(out48[lat48..<(lat48 + keep)]) : Array(out48.prefix(w48))
            } else {
                let keep = max(0, min(n16Expected, w16 - lat16))
                finalSamples = keep > 0 ? Array(out16[lat16..<(lat16 + keep)]) : Array(out16.prefix(w16))
            }
        }

        let elapsed = started.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15

        try writeMonoWAV(samples: finalSamples, sampleRate: outputSampleRate, to: outputURL)
        return Result(
            inputSampleRate: inRate,
            inputChannels: ch,
            inputFrames: frames,
            outputSampleRate: outputSampleRate,
            outputFrames: finalSamples.count,
            usedVoiceLock: fddt != nil,
            elapsedMilliseconds: ms
        )
    }

    // MARK: - AVAudioFile WAV I/O (zero network surface)

    private static func readPlanarWAV(url: URL) throws -> ([[Float]], Int) {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(
                forReading: url,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw Failure.unreadableInput("cannot open \(url.path): \(error.localizedDescription)")
        }
        let format = file.processingFormat
        let ch = Int(format.channelCount)
        let rate = Int(format.sampleRate.rounded())
        let total = Int(file.length)
        guard ch >= 1, ch <= Int(ORE_MICS_MAX_CHANNELS), total > 0 else {
            throw Failure.unsupportedFormat("unsupported channel count \(ch) or empty file")
        }
        var planar = Array(repeating: [Float](), count: ch)
        for c in 0..<ch { planar[c].reserveCapacity(total) }

        let chunkCapacity: AVAudioFrameCount = 16_384
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCapacity) else {
            throw Failure.unreadableInput("could not allocate PCM read buffer")
        }
        while file.framePosition < file.length {
            let remaining = file.length - file.framePosition
            let toRead = AVAudioFrameCount(min(Int64(chunkCapacity), remaining))
            if toRead == 0 { break }
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: toRead)
            } catch {
                throw Failure.unreadableInput("failed reading \(url.path): \(error.localizedDescription)")
            }
            let got = Int(buffer.frameLength)
            if got == 0 { break }
            guard let ptrs = buffer.floatChannelData else {
                throw Failure.unreadableInput("missing float channel data")
            }
            for c in 0..<ch {
                planar[c].append(contentsOf: UnsafeBufferPointer(start: ptrs[c], count: got))
            }
        }
        guard !planar[0].isEmpty else {
            throw Failure.unreadableInput("audio file contained zero frames")
        }
        return (planar, rate)
    }

    private static func writeMonoWAV(samples: [Float], sampleRate: Int, to url: URL) throws {
        // Write a canonical 44-byte RIFF/WAVE IEEE Float32 file (no CoreAudio FLLR padding)
        // so both AVAudioFile and minimal RIFF readers (tools.h, scipy.io.wavfile) read it cleanly.
        let dataBytes = UInt32(samples.count * MemoryLayout<Float>.size)
        let riffBytes = UInt32(36) &+ dataBytes
        let sr = UInt32(sampleRate)
        let byteRate = sr &* 4

        var header = Data(capacity: 44)
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var v32 = riffBytes.littleEndian
        withUnsafeBytes(of: &v32) { header.append(contentsOf: $0) }
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        v32 = UInt32(16).littleEndian
        withUnsafeBytes(of: &v32) { header.append(contentsOf: $0) }
        var v16 = UInt16(3).littleEndian // IEEE Float
        withUnsafeBytes(of: &v16) { header.append(contentsOf: $0) }
        v16 = UInt16(1).littleEndian // mono
        withUnsafeBytes(of: &v16) { header.append(contentsOf: $0) }
        v32 = sr.littleEndian
        withUnsafeBytes(of: &v32) { header.append(contentsOf: $0) }
        v32 = byteRate.littleEndian
        withUnsafeBytes(of: &v32) { header.append(contentsOf: $0) }
        v16 = UInt16(4).littleEndian // blockAlign
        withUnsafeBytes(of: &v16) { header.append(contentsOf: $0) }
        v16 = UInt16(32).littleEndian // bitsPerSample
        withUnsafeBytes(of: &v16) { header.append(contentsOf: $0) }
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        v32 = dataBytes.littleEndian
        withUnsafeBytes(of: &v32) { header.append(contentsOf: $0) }

        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw Failure.writeFailed("cannot create \(url.path)")
        }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: header)
            let payload = samples.withUnsafeBytes { Data($0) }
            try handle.write(contentsOf: payload)
        } catch {
            throw Failure.writeFailed("write failed for \(url.path): \(error.localizedDescription)")
        }
    }

    private static func computeOptionalVoiceLockFDDT(
        mic0: [Float],
        inRate: Int,
        speakerWeightsURL: URL?,
        ownerWAVURL: URL?
    ) throws -> [Float]? {
        guard let weightsURL = speakerWeightsURL, let ownerURL = ownerWAVURL else { return nil }
        var errPtr: UnsafePointer<CChar>?
        guard let spk = ore_speaker_open(weightsURL.path, 2, &errPtr) else {
            let msg = errPtr.map { String(cString: $0) } ?? "unknown"
            throw Failure.joinFailed("ore_speaker_open failed: \(msg)")
        }
        defer { ore_speaker_close(spk) }

        let (ownerPlanar, ownerRate) = try readPlanarWAV(url: ownerURL)
        var owner16 = ownerRate == 48_000 ? decimate3x(ownerPlanar[0]) : ownerPlanar[0]
        guard owner16.count >= Int(ORE_SPEAKER_MIN_SAMPLES) else {
            throw Failure.joinFailed("owner sample too short for Voice Lock")
        }
        normalizeForLock(&owner16)
        var emb = [Float](repeating: 0, count: Int(ORE_SPEAKER_DIM))
        let embRC = owner16.withUnsafeBufferPointer { src in
            emb.withUnsafeMutableBufferPointer { dst in
                ore_speaker_embed(spk, src.baseAddress, Int32(owner16.count), 0, dst.baseAddress)
            }
        }
        guard embRC == ORE_OK else {
            throw Failure.joinFailed("ore_speaker_embed failed (\(embRC.rawValue))")
        }

        var ref16 = inRate == 48_000 ? decimate3x(mic0) : mic0
        normalizeForLock(&ref16)
        let maxSteps = ref16.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 16
        var fddt = [Float](repeating: 0, count: maxSteps * Int(ORE_SPEAKER_FDDT_DIM))
        var gotSteps: Int32 = 0
        let fddtRC = ref16.withUnsafeBufferPointer { pcm in
            emb.withUnsafeBufferPointer { owner in
                fddt.withUnsafeMutableBufferPointer { dst in
                    ore_speaker_build_fddt(
                        spk, pcm.baseAddress, Int32(ref16.count),
                        owner.baseAddress, dst.baseAddress, Int32(maxSteps), &gotSteps
                    )
                }
            }
        }
        guard fddtRC == ORE_OK, gotSteps > 0 else { return nil }
        return Array(fddt.prefix(Int(gotSteps) * Int(ORE_SPEAKER_FDDT_DIM)))
    }

    static func decimate3x(_ x: [Float]) -> [Float] {
        let n16 = x.count / 3
        guard n16 > 0 else { return [] }
        // 45-tap Blackman-windowed 7.2 kHz LPF matching mics_join.c
        var h = [Float](repeating: 0, count: 45)
        var sum = 0.0
        let fc = 7200.0 / 48000.0
        for k in 0..<45 {
            let m = Double(k - 22)
            let s = m == 0 ? (2.0 * fc) : (sin(2.0 * .pi * fc * m) / (.pi * m))
            let w = 0.42 - 0.50 * cos(2.0 * .pi * Double(k) / 44.0) + 0.08 * cos(4.0 * .pi * Double(k) / 44.0)
            h[k] = Float(s * w)
            sum += Double(h[k])
        }
        let invSum = Float(1.0 / sum)
        for k in 0..<45 { h[k] *= invSum }
        var out = [Float](repeating: 0, count: n16)
        for i in 0..<n16 {
            var acc: Float = 0
            let base = i * 3 - 22
            for k in 0..<45 {
                let idx = base + k
                if idx >= 0 && idx < x.count {
                    acc += h[k] * x[idx]
                }
            }
            out[i] = acc
        }
        return out
    }

    private static func normalizeForLock(_ x: inout [Float]) {
        var sq = 0.0
        for v in x { sq += Double(v) * Double(v) }
        let rms = Float(sqrt(sq / Double(max(x.count, 1)) + 1e-20))
        let sc = 0.05 / rms
        var top: Float = 0
        for i in x.indices {
            x[i] *= sc
            top = max(top, abs(x[i]))
        }
        if top > 0.99 {
            let lim = 0.99 / top
            for i in x.indices { x[i] *= lim }
        }
    }
}
