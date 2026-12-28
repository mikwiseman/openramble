#if os(macOS)
import DictationCore
import Foundation

/// Another second recognizer for Russian, in the place of `OreSecondEar`:
/// TheWhisper large-v3-turbo by TheStage AI (CC BY 4.0). An experiment
/// (`Experiment.otherRussian`), on Apple silicon.
///
/// Beside the first recognizer, which decides by ear, it brings nearly what
/// `OreSecondEar` brings, and less in a loud room. By itself it writes down
/// strangers and noise, so nobody asks it for words of its own.
///
/// It looks at half a minute of sound, however short the take. A weaker Mac may not be
/// done in time. After `patience` such takes it hurries: it looks at the shortest of 10,
/// 15, 20 and 30 s that holds the take, as its makers taught it, which they call slightly
/// less accurate. After as many more nobody waits for it.
///
/// It runs on transcribe.cpp, which scripts/build-cohere-ear.sh puts into the app.
/// Without that, `published` is empty and nothing of this is shown or opened.
public final class TheWhisperEar: @unchecked Sendable {
    /// In 8 bits, packed with transcribe.cpp's own program from the file of 1 December 2026.
    public static let file = ModelManifest.File(
        path: "second-ear-ru-thewhisper-Q8_0.gguf", byteCount: 886_385_216,
        sha256: "d0e2ee6068e846106e324320b5755a9d33c15cb9d439b689cb71a2120e4d9cae"
    )

    /// So many readings in a row that weren't done in time, and it hurries. As many
    /// more, and it is closed until the app starts again.
    static let patience = 3

    /// What this app can read of it.
    public static var published: [ModelManifest.File] {
        #if arch(arm64)
        CohereSecondEar.isBuilt ? [file] : []
        #else
        []
        #endif
    }

    public let file: URL
    private let published: [ModelManifest.File]
    private let open: @Sendable (URL) -> (any CohereReader)?
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "is.waiwai.dictation.second-ear-ru-thewhisper", qos: .userInitiated)
    private var reader: (any CohereReader)? {
        didSet { if reader == nil { usedAt = nil } }
    }
    private var usedAt: ContinuousClock.Instant?
    /// How many readings in a row weren't done in time.
    private var late = 0
    private var hurries = false
    private var isTooSlow = false
    /// The file as it was when all of it was read and found right.
    private var checked: SecondEarFileStamp?
    /// The file as it was when it was found wrong. It isn't read again until it changes.
    private var refused: SecondEarFileStamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false

    public convenience init(file: URL) {
        self.init(file: file, published: Self.published) { CohereEarReader($0) }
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

    /// Has it in memory for a reading that is about to come. `isWhole` hears whether
    /// the file is the published one, once it is known.
    public func prepare(isWhole: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            let reader = opened()
            // That the right file can't be opened, for lack of memory, is not its fault.
            isWhole?(SecondEarFileStamp(of: file).map { $0 != refused } ?? false)
            // The library keeps the weights where the graphics processor finds
            // them for three minutes after its last work.
            guard let reader, usedAt.map({ $0.duration(to: .now) > .seconds(150) }) ?? true else { return }
            took(reader.warmUp())
        }
    }

    /// What it hears in 16 kHz samples. It stops soon after its task is cancelled.
    public func read(_ samples: [Float]) async -> String? {
        let stop = CohereSecondEar.Stop(), asked = ContinuousClock.now
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let text = text(of: samples, until: stop)
                    // Stopped sooner, it was only not needed any more.
                    if stop.isAsked, asked.duration(to: .now) >= SecondEarSource.limit(forSamples: samples.count) {
                        wasLate()
                    } else if text != nil {
                        late = 0
                    }
                    continuation.resume(returning: text)
                }
            }
        } onCancel: {
            stop.now()
        }
    }

    /// Gives all memory back. The next `prepare` or `read` takes it again.
    public func rest() {
        queue.async { [self] in reader = nil }
    }

    // MARK: - On the queue

    private func wasLate() {
        late += 1
        guard late == Self.patience else { return }
        late = 0
        isTooSlow = hurries
        hurries = true
        if isTooSlow { reader = nil } else { reader?.hurry() }
    }

    private func text(of samples: [Float], until stop: CohereSecondEar.Stop) -> String? {
        guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened() else { return nil }
        let reading = reader.read(samples, knowing: "", until: stop)
        took(reading)
        return if case .text(let text) = reading { text } else { nil }
    }

    /// One that failed is opened again for the next reading.
    private func took(_ reading: CohereReading) {
        if reading == .broken { reader = nil } else { usedAt = .now }
    }

    private func opened() -> (any CohereReader)? {
        guard !isShortOfMemory, !isTooSlow, let stamp = SecondEarFileStamp(of: file), stamp != refused else {
            reader = nil
            return nil
        }
        if stamp != checked {
            reader = nil
            guard published.contains(where: { (try? ModelVerifier().verify(file: $0, at: file)) != nil }) else {
                refused = stamp
                return nil
            }
            checked = stamp
        }
        if reader == nil {
            reader = open(file)
            if hurries { reader?.hurry() }
        }
        return reader
    }

    /// The system asks for memory back. It gets all of this, and while it is
    /// at its limit a dictation does without a second hearing.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) { reader = nil }
    }
}
#endif
