import DictationCore
import Foundation
import ORE

/// Native Swift wrapper around `engine/src/ore_cleaner.c`.
///
/// The 31 MB quantized file (`wesep-cleaner-8bit.bin`) comes from
/// `VoicePackStore` when the person asks for it, or is placed by hand in the
/// models folder. There is no network code here. Callers only construct this when the hidden setting is enabled, so
/// turning the setting off performs no file reads, allocates no memory, and
/// creates no threads.
public final class OreVoiceCleaner: @unchecked Sendable {
    public static let fileName = "wesep-cleaner-8bit.bin"
    public static let ownerDimension = Int(ORE_CLEANER_OWNER_DIM)
    public static let minimumOwnerSamples = Int(ORE_CLEANER_MIN_OWNER)
    public static let maximumOwnerSamples = Int(ORE_CLEANER_MAX_OWNER)
    public static let minimumTakeSamples = Int(ORE_CLEANER_MIN_SAMPLES)

    /// Locates the verified `wesep-cleaner-8bit.bin` file in `models`: checks
    /// the installed manifest directory first, then falls back to manually placed
    /// `models/wesep-cleaner-8bit.bin` and `models/VoiceCleaner/wesep-cleaner-8bit.bin`.
    /// Only inspects file metadata; never reads weights.
    public static func file(inModels models: URL) -> URL? {
        if let manifest = try? ModelManifest.bundledVoiceCleaner(),
           let readyDir = ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: models) {
            let managed = readyDir.appending(path: fileName, directoryHint: .notDirectory)
            if let stamp = Stamp(of: managed), stamp.byteCount > 0 {
                return managed
            }
        }
        let candidates = [
            models.appending(path: fileName, directoryHint: .notDirectory),
            models.appending(path: "VoiceCleaner", directoryHint: .isDirectory)
                .appending(path: fileName, directoryHint: .notDirectory),
        ]
        for candidate in candidates {
            if let stamp = Stamp(of: candidate), stamp.byteCount > 0 {
                return candidate
            }
        }
        return nil
    }

    public let file: URL
    /// Serializes opening/closing/owner extraction on a utility queue (lower
    /// priority than audio recording and interactive recognition).
    private let queue = DispatchQueue(label: "is.waiwai.dictation.voice-cleaner", qos: .utility)
    private var open: CleanerBox?
    private var openedStamp: Stamp?
    private var refusedStamp: Stamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false

    public init(file: URL) {
        self.file = file
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let self, let event = pressure?.data else { return }
            memoryPressure(event)
        }
        pressure.activate()
        self.pressure = pressure
    }

    deinit {
        pressure?.cancel()
    }

    /// Computes the 192-float owner vector from up to the first ten seconds of
    /// `samples` (`ore_cleaner_owner`). Returns `nil` when the file is missing
    /// or broken, when memory is short, or when `samples` is under 0.5 s.
    public func owner(from samples: [Float]) async -> [Float]? {
        guard samples.count >= Self.minimumOwnerSamples else { return nil }
        let slice = samples.count > Self.maximumOwnerSamples
            ? Array(samples.prefix(Self.maximumOwnerSamples))
            : samples
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let box = opened() else {
                    continuation.resume(returning: nil)
                    return
                }
                var out = [Float](repeating: 0, count: Self.ownerDimension)
                let rc: ore_status = slice.withUnsafeBufferPointer { src in
                    guard let srcBase = src.baseAddress else { return ORE_ERR_INVALID }
                    return out.withUnsafeMutableBufferPointer { dst in
                        guard let dstBase = dst.baseAddress else { return ORE_ERR_INVALID }
                        return ore_cleaner_owner(box.pointer, srcBase, Int32(slice.count), dstBase)
                    }
                }
                if rc == ORE_OK, out.allSatisfy(\.isFinite) {
                    continuation.resume(returning: out)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Starts one streaming take (`ore_cleaner_begin`) on its own serial
    /// `.utility` queue so concurrent takes never contend on one another and
    /// live cleaning always runs below recording priority.
    ///
    /// Returns immediately without blocking the caller; `ore_cleaner_open` and
    /// `ore_cleaner_begin` execute on the take's utility queue.
    public func beginTake(
        owner: [Float],
        pieceSeconds: Float = 2,
        afterSeconds: Float = 1,
        threads: Int = 2
    ) -> OreVoiceCleanerTake? {
        guard owner.count == Self.ownerDimension,
              owner.allSatisfy(\.isFinite) else {
            return nil
        }
        return OreVoiceCleanerTake(
            cleaner: self,
            owner: owner,
            pieceSeconds: pieceSeconds,
            afterSeconds: afterSeconds,
            threads: threads
        )
    }

    /// Releases the loaded weights. Active takes keep their own reference to
    /// `CleanerBox` until they call `ore_cleaner_forget`.
    public func rest() {
        queue.async { [self] in
            open = nil
            openedStamp = nil
        }
    }

    // MARK: - Internal helpers

    fileprivate func acquireBoxSynchronously() -> CleanerBox? {
        queue.sync { opened() }
    }

    private func opened() -> CleanerBox? {
        guard !isShortOfMemory, let stamp = Stamp(of: file), stamp != refusedStamp else {
            open = nil
            openedStamp = nil
            return nil
        }
        if stamp != openedStamp {
            open = nil
            openedStamp = nil
        }
        if open == nil {
            guard let box = CleanerBox(file: file) else {
                refusedStamp = stamp
                return nil
            }
            open = box
            openedStamp = stamp
        }
        return open
    }

    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) {
            open = nil
            openedStamp = nil
        }
    }

    /// Owns one `ore_cleaner *` handle and closes it once every take sharing it
    /// has finished and dropped its reference.
    fileprivate final class CleanerBox: @unchecked Sendable {
        let pointer: OpaquePointer

        init?(file: URL) {
            guard let ptr = file.path.withCString({ ore_cleaner_open($0) }) else {
                return nil
            }
            pointer = ptr
        }

        deinit {
            ore_cleaner_close(pointer)
        }
    }

    private struct Stamp: Equatable {
        let byteCount: Int64
        let modifiedAt: Date?

        init?(of url: URL) {
            var copy = url
            copy.removeAllCachedResourceValues()
            guard let values = try? copy.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
            ]), values.isRegularFile == true, let size = values.fileSize else {
                return nil
            }
            byteCount = Int64(size)
            modifiedAt = values.contentModificationDate
        }
    }
}

/// Thread-safe cancellation flag shared between `OreVoiceCleanerTake` and the
/// C engine's `ore_cleaner_set_abort` callback.
private final class OreVoiceCleanerCancelState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func markCancelled() -> Bool {
        lock.withLock {
            if cancelled { return false }
            cancelled = true
            return true
        }
    }
}

private func oreCleanerAbortCheck(_ raw: UnsafeMutableRawPointer?) -> Int32 {
    guard let raw else { return 0 }
    let state = Unmanaged<OreVoiceCleanerCancelState>.fromOpaque(raw).takeUnretainedValue()
    return state.isCancelled ? 1 : 0
}

/// One streaming `ore_cleaner_take *` running on its own serial `.utility` queue.
///
/// Safe to cancel at any point (while `begin` is still initializing, while `hear`
/// is cleaning a piece, or inside `finish` via `ore_cleaner_set_abort`); memory
/// is always released through `ore_cleaner_forget`.
public final class OreVoiceCleanerTake: @unchecked Sendable {
    private let takeQueue = DispatchQueue(label: "is.waiwai.dictation.voice-cleaner-take", qos: .utility)
    private let cancelState = OreVoiceCleanerCancelState()

    // Touched strictly on `takeQueue` (and freed in `deinit` as a last resort).
    private var box: OreVoiceCleaner.CleanerBox?
    private var handle: OpaquePointer?
    private var failed = false

    fileprivate init(
        cleaner: OreVoiceCleaner,
        owner: [Float],
        pieceSeconds: Float,
        afterSeconds: Float,
        threads: Int
    ) {
        takeQueue.async { [self] in
            guard !isCancelled else { return }
            guard let loaded = cleaner.acquireBoxSynchronously() else {
                failed = true
                return
            }
            guard !isCancelled else { return }
            let raw: OpaquePointer? = owner.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return ore_cleaner_begin(loaded.pointer, base, pieceSeconds, afterSeconds, Int32(threads))
            }
            guard let raw else {
                failed = true
                return
            }
            ore_cleaner_set_abort(
                raw,
                oreCleanerAbortCheck,
                Unmanaged.passUnretained(cancelState).toOpaque()
            )
            if isCancelled {
                ore_cleaner_set_abort(raw, nil, nil)
                ore_cleaner_forget(raw)
                return
            }
            box = loaded
            handle = raw
        }
    }

    deinit {
        if let handle {
            ore_cleaner_set_abort(handle, nil, nil)
            ore_cleaner_forget(handle)
        }
    }

    private var isCancelled: Bool {
        cancelState.isCancelled
    }

    /// Feeds more 16 kHz mono samples into the streaming take in exact arrival order.
    public func hear(_ samples: [Float]) {
        guard !samples.isEmpty, samples.count <= Int(Int32.max), !isCancelled else { return }
        takeQueue.async { [self] in
            if isCancelled {
                releaseOnQueue()
                return
            }
            guard !failed, let handle else { return }
            if feed(samples, to: handle) != ORE_OK {
                failed = true
                releaseOnQueue()
            }
        }
    }

    /// What is cleaned of the take already, from its first sample on. It stays
    /// as it is, and `finish` gives the same. Waits for the piece that is being
    /// cleaned and for no more speech.
    public func cleanedSoFar() async -> [Float] {
        await withCheckedContinuation { continuation in
            takeQueue.async(execute: DispatchWorkItem(qos: .userInitiated) { [self] in
                guard !isCancelled, !failed, let handle else { return continuation.resume(returning: []) }
                let count = ore_cleaner_so_far(handle, 0, nil, .max)
                continuation.resume(returning: [Float](unsafeUninitializedCapacity: Int(count)) { sound, filled in
                    filled = Int(ore_cleaner_so_far(handle, 0, sound.baseAddress, count))
                })
            })
        }
    }

    /// Feeds any remaining `tail` samples not yet passed to `hear(_:)`, finishes
    /// the take, and returns the cleaned audio (or `nil` on cancellation, error,
    /// or clips under 512 samples). Always frees the underlying C take.
    public func finish(tail: [Float] = []) async -> [Float]? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Submitting a `.userInitiated` work item on the serial `.utility`
                // queue elevates the queue via GCD QoS override while key-up waits.
                let item = DispatchWorkItem(qos: .userInitiated) { [self] in
                    let result = finishOnQueue(tail: tail)
                    continuation.resume(returning: result)
                }
                takeQueue.async(execute: item)
            }
        } onCancel: { [self] in
            cancel()
        }
    }

    /// Cancels the take without blocking, signals any in-flight engine call via
    /// `ore_cleaner_set_abort`, and schedules `ore_cleaner_forget`.
    public func cancel() {
        guard cancelState.markCancelled() else { return }
        takeQueue.async { [self] in
            releaseOnQueue()
        }
    }

    private func finishOnQueue(tail: [Float]) -> [Float]? {
        defer { releaseOnQueue() }
        guard !isCancelled, !failed, let handle else { return nil }
        if !tail.isEmpty {
            guard tail.count <= Int(Int32.max) else { return nil }
            guard feed(tail, to: handle) == ORE_OK, !isCancelled else { return nil }
        }
        let total = Int(ore_cleaner_heard(handle))
        guard total >= OreVoiceCleaner.minimumTakeSamples else { return nil }
        var output = [Float](repeating: 0, count: total)
        let rc: ore_status = output.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return ORE_ERR_INVALID }
            return ore_cleaner_finish(handle, base)
        }
        guard rc == ORE_OK, !isCancelled, output.allSatisfy(\.isFinite) else { return nil }
        return output
    }

    /// Feeds sound in 1 s chunks while `ore_cleaner_set_abort` also lets the
    /// engine stop mid-call inside `ore_cleaner_hear` and `ore_cleaner_finish`.
    private func feed(_ samples: [Float], to handle: OpaquePointer) -> ore_status {
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return ORE_ERR_INVALID }
            var fed = 0
            while fed < buf.count, !isCancelled {
                let count = min(16_000, buf.count - fed)
                let status = ore_cleaner_hear(handle, base + fed, Int32(count))
                guard status == ORE_OK else { return status }
                fed += count
            }
            return isCancelled ? ORE_ERR_ABORTED : ORE_OK
        }
    }

    private func releaseOnQueue() {
        if let handle {
            ore_cleaner_set_abort(handle, nil, nil)
            ore_cleaner_forget(handle)
            self.handle = nil
        }
        box = nil
    }
}
