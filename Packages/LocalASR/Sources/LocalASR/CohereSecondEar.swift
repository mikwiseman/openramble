#if os(macOS)
import CohereEar
import DictationCore
import Foundation

/// The second recognizer for English: Cohere Transcribe 2.0, which reads a take
/// again and writes nothing by itself. Which of its words are taken is decided
/// elsewhere. From outside it is used like the second recognizer for Russian.
///
/// Its file is neither shipped nor downloaded. Whoever tries it puts one of
/// `readable` into `Models/SecondEar`; on a Mac without one nothing of this
/// is shown, opened or computed.
///
/// Two programs can read the same file and hear the same: transcribe.cpp in an
/// app that was built with it (`isBuilt`), and Ramble's own engine in every
/// other one.
///
/// `read` gives nothing when anything is wrong: no file, another file, no
/// memory, a cancelled take. The caller has the first recognizer's words.
///
/// It looks at the sound in one go, which nothing interrupts: a cancelled `read`
/// can keep the next one waiting for as long as that takes.
public final class CohereSecondEar: @unchecked Sendable {
    /// Cohere Transcribe 2.0 (Apache 2.0) in 3 and in 8 bits.
    public static let published = [
        ModelManifest.File(
            path: "second-ear-en-Q3_K_S.gguf", byteCount: 971_461_408,
            sha256: "9274849f28f7bd3bf2bdef9e1ff19f15118e5f428c128052cabe6071c383a4f6"
        ),
        ModelManifest.File(
            path: "second-ear-en-Q8_0.gguf", byteCount: 2_352_361_856,
            sha256: "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca"
        ),
    ]

    /// Whether this app has transcribe.cpp in it. scripts/build-cohere-ear.sh
    /// puts it there, for Apple silicon.
    public static var isBuilt: Bool { cohere_ear_is_built() }

    /// The ones this app reads: those its program was measured with. An Intel
    /// Mac would need longer than anybody waits.
    public static var readable: [ModelManifest.File] {
        #if arch(arm64)
        isBuilt ? published : [published[0]]
        #else
        []
        #endif
    }

    /// Where second recognizers lie.
    static func folder(inModels models: URL) -> URL {
        models.appending(path: "SecondEar", directoryHint: .isDirectory)
    }

    /// The first of `readable` that lies on this Mac. Only its size is looked
    /// at: what is inside is checked before the first reading.
    public static func file(inModels models: URL) -> URL? { file(inModels: models, published: readable) }

    static func file(inModels models: URL, published: [ModelManifest.File]) -> URL? {
        let folder = folder(inModels: models)
        return published.lazy.map { (file: $0, url: folder.appending(path: $0.path, directoryHint: .notDirectory)) }
            .first { Stamp(of: $0.url)?.byteCount == $0.file.byteCount }?.url
    }

    public let file: URL
    private let published: [ModelManifest.File]
    private let open: @Sendable (URL) -> (any CohereReader)?
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "is.waiwai.dictation.second-ear-en", qos: .userInitiated)
    private var reader: (any CohereReader)?
    /// When the graphics processor last had to do with it.
    private var usedAt: ContinuousClock.Instant?
    /// The file as it was when all of it was read and found right.
    private var checked: Stamp?
    /// The file as it was when it was found wrong. It isn't read again until it changes.
    private var refused: Stamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false

    public convenience init(file: URL) {
        self.init(file: file, published: Self.readable) { file in
            if Self.isBuilt { CohereEarReader(file) } else { OreScribeReader(file) }
        }
    }

    init(file: URL, published: [ModelManifest.File], open: @escaping @Sendable (URL) -> (any CohereReader)?) {
        self.file = file
        self.published = published
        self.open = open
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
            // That the right file can't be opened, for lack of memory, is not its fault.
            isWhole?(Stamp(of: file).map { $0 != refused } ?? false)
            // The library keeps the weights where the graphics processor finds
            // them for three minutes after its last work.
            guard let reader, usedAt.map({ $0.duration(to: .now) > .seconds(150) }) ?? true else { return }
            took(reader.warmUp())
        }
    }

    /// What it hears in 16 kHz samples. It stops soon after its task is cancelled.
    ///
    /// Told what the first recognizer wrote for the same samples, Ramble's own
    /// engine checks those words together instead of writing one after another.
    /// It hears the same with them, without them and with wrong ones.
    public func read(_ samples: [Float], knowing first: String = "") async -> String? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in continuation.resume(returning: text(of: samples, knowing: first, until: stop)) }
            }
        } onCancel: {
            stop.now()
        }
    }

    /// Gives all memory back. The next `prepare` or `read` takes it again.
    public func rest() {
        queue.async { [self] in close() }
    }

    // MARK: - On the queue

    private func text(of samples: [Float], knowing first: String, until stop: Stop) -> String? {
        guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened() else { return nil }
        let reading = reader.read(samples, knowing: first, until: stop)
        took(reading)
        guard case .text(let text) = reading else { return nil }
        return text
    }

    private func took(_ reading: CohereReading) {
        if reading == .broken { close() } else { usedAt = .now }
    }

    private func close() {
        reader = nil
        usedAt = nil
    }

    private func opened() -> (any CohereReader)? {
        guard !isShortOfMemory, let stamp = Stamp(of: file), stamp != refused else {
            close()
            return nil
        }
        if stamp != checked {
            close()
            guard published.contains(where: { (try? ModelVerifier().verify(file: $0, at: file)) != nil }) else {
                refused = stamp
                return nil
            }
            checked = stamp
        }
        if reader == nil { reader = open(file) }
        return reader
    }

    /// The system asks for memory back. It gets all of this, and while it is
    /// at its limit a dictation does without a second hearing.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) { close() }
    }

    // MARK: -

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

    /// The recognizer asks only this while it reads.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        var isAsked: Bool { lock.withLock { asked } }
        func now() { lock.withLock { asked = true } }
    }
}

enum CohereReading: Equatable {
    case text(String)
    /// It was stopped, or wrote more than anybody can say in that time.
    case nothing
    /// Another one has to be opened: no memory, or the graphics processor failed.
    case broken
}

/// An open file. The tests put their own in its place.
protocol CohereReader: AnyObject {
    /// `first` is what the first recognizer wrote for the same samples.
    func read(_ samples: [Float], knowing first: String, until stop: CohereSecondEar.Stop) -> CohereReading
    /// Has the graphics processor touch everything a reading needs.
    func warmUp() -> CohereReading
}

/// transcribe.cpp; see cohere_ear.h.
final class CohereEarReader: CohereReader {
    private let ear: OpaquePointer

    init?(_ file: URL) {
        guard let ear = cohere_ear_open(file.path) else { return nil }
        self.ear = ear
    }

    deinit { cohere_ear_close(ear) }

    func read(_ samples: [Float], knowing _: String, until stop: CohereSecondEar.Stop) -> CohereReading {
        withExtendedLifetime(stop) {
            let result = cohere_ear_run(ear, samples, Int32(samples.count), { stop in
                guard let stop else { return false }
                return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked
            }, Unmanaged.passUnretained(stop).toOpaque())
            return switch result {
            case COHERE_EAR_READ: .text(String(cString: cohere_ear_text(ear)))
            case COHERE_EAR_NOTHING: .nothing
            default: .broken
            }
        }
    }

    func warmUp() -> CohereReading {
        // Half a second without speech, and it is enough to begin.
        var asked: Int32 = 0
        let result = cohere_ear_run(ear, [Float](repeating: 0, count: 8000), 8000, { asked in
            guard let asked = asked?.assumingMemoryBound(to: Int32.self) else { return true }
            asked.pointee += 1
            return asked.pointee > 5
        }, &asked)
        return result == COHERE_EAR_BROKEN ? .broken : .nothing
    }
}
#endif
