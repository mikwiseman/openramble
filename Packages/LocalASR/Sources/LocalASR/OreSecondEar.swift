import DictationCore
import Foundation
import ORE

/// The second recognizer of `SecondEar`: a stronger one for Russian, which
/// writes nothing by itself. This is a trial, on Apple silicon Macs only.
///
/// Its file is neither shipped nor downloaded. Whoever tries it puts one of
/// `published` into `Models/SecondEar`; on a Mac without one nothing of this
/// is shown, opened or computed.
///
/// `read` gives nothing when anything is wrong: no file, another file, no
/// memory, a cancelled take. The caller has the first recognizer's words.
public final class OreSecondEar: @unchecked Sendable {
    /// GigaAM Multilingual v2 (MIT) in 8 and in 4 bits.
    public static let published = [
        ModelManifest.File(
            path: "second-ear-Q8_0.gguf", byteCount: 854_955_648,
            sha256: "50c27e144f7e4b5e8911da9f1a6f7c281ffab7be9f8a5969d5cef380a0853092"
        ),
        ModelManifest.File(
            path: "second-ear-Q4_K.gguf", byteCount: 471_307_904,
            sha256: "3b61bd280664e5bbb7f4e8cc14b042b89cf1c3b6cbaf6b487fac32fa404cdfd1"
        ),
    ]

    /// The first of `published` that lies on this Mac. Only its size is looked
    /// at: what is inside is checked before the first reading.
    public static func file(inModels models: URL, published: [ModelManifest.File] = published) -> URL? {
        #if arch(arm64)
        published.lazy.map { (file: $0, url: folder(inModels: models).appending(path: $0.path, directoryHint: .notDirectory)) }
            .first { Stamp(of: $0.url)?.byteCount == $0.file.byteCount }?.url
        #else
        nil
        #endif
    }

    public static func folder(inModels models: URL) -> URL {
        models.appending(path: "SecondEar", directoryHint: .isDirectory)
    }

    public let file: URL
    private let published: [ModelManifest.File]
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "is.waiwai.dictation.second-ear", qos: .userInitiated)
    private var open: Open?
    /// The file as it was when all of it was read and found right.
    private var checked: Stamp?
    /// The file as it was when it was found wrong. It isn't read again until it changes.
    private var refused: Stamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false

    public init(file: URL, published: [ModelManifest.File] = published) {
        self.file = file
        self.published = published
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let self, let event = pressure?.data else { return }
            memoryPressure(event)
        }
        pressure.activate()
        self.pressure = pressure
    }

    deinit { pressure?.cancel() }

    /// Has everything in memory for a reading that is about to come: called
    /// when a dictation begins, so that nobody waits for the disk afterwards.
    /// `isWhole` hears whether the file is the published one, once it is known.
    public func prepare(isWhole: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            let reader = opened()
            if let reader { ore_ear_model_read_ahead(reader.model) }
            // That the right file can't be opened, for lack of memory, is not its fault.
            isWhole?(Stamp(of: file).map { $0 != refused } ?? false)
        }
    }

    /// What it hears in 16 kHz samples. It stops soon after its task is cancelled.
    public func read(_ samples: [Float]) async -> String? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in continuation.resume(returning: text(of: samples, until: stop)) }
            }
        } onCancel: {
            stop.now()
        }
    }

    /// Gives all memory back. The next `prepare` or `read` takes it again.
    public func rest() {
        queue.async { [self] in open = nil }
    }

    // MARK: - On the queue

    private func text(of samples: [Float], until stop: Stop) -> String? {
        guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened() else { return nil }
        ore_ear_set_abort(reader.ear, { stop in
            guard let stop else { return 0 }
            return Unmanaged<Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            ore_ear_set_abort(reader.ear, nil, nil)
            withExtendedLifetime(stop) {}
        }
        switch ore_ear_run(reader.ear, samples, Int32(samples.count)) {
        case ORE_OK:
            return ore_ear_text(reader.ear).map { String(cString: $0) }
        case ORE_ERR_MEMORY:
            open = nil
            return nil
        default:
            return nil
        }
    }

    private func opened() -> Open? {
        guard !isShortOfMemory, let stamp = Stamp(of: file), stamp != refused else {
            open = nil
            return nil
        }
        if stamp != checked {
            open = nil
            guard published.contains(where: { (try? ModelVerifier().verify(file: $0, at: file)) != nil }) else {
                refused = stamp
                return nil
            }
            checked = stamp
        }
        if open == nil { open = Open(file) }
        return open
    }

    /// The system asks for memory back. It gets all of this, and while it is
    /// at its limit a dictation does without a second hearing.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) { open = nil }
    }

    // MARK: -

    /// The open file and its reader.
    private final class Open {
        let model: OpaquePointer
        let ear: OpaquePointer

        init?(_ file: URL) {
            guard let model = ore_ear_model_open(file.path, nil) else { return nil }
            guard let ear = ore_ear_open(model, 0) else {
                ore_ear_model_close(model)
                return nil
            }
            self.model = model
            self.ear = ear
        }

        deinit {
            ore_ear_close(ear)
            ore_ear_model_close(model)
        }
    }

    /// Which file it is, as far as that can be told without reading it.
    private struct Stamp: Equatable {
        let byteCount: Int64
        let modifiedAt: Date?

        init?(of url: URL) {
            // A URL remembers what it was asked before.
            var url = url
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
            ]), values.isRegularFile == true, let size = values.fileSize else { return nil }
            byteCount = Int64(size)
            modifiedAt = values.contentModificationDate
        }
    }

    /// The engine's abort callback reads only this.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        var isAsked: Bool { lock.withLock { asked } }
        func now() { lock.withLock { asked = true } }
    }
}
