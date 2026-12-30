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
/// Ramble's own engine reads it. An app that was built with transcribe.cpp
/// (`isBuilt`) has that for `TheWhisperEar`, and here only to compare the two.
///
/// `read` gives nothing when anything is wrong: no file, another file, no
/// memory, a cancelled take. The caller has the first recognizer's words.
///
/// It looks at the sound in one go, which nothing interrupts: a cancelled `read`
/// can keep the next one waiting for as long as that takes.
public final class CohereSecondEar: @unchecked Sendable {
    /// Cohere Transcribe 2.0 (Apache 2.0): in 3 bits with our lesson for whispers,
    /// as it came in 3 and in 8 bits. Where the first lies it reads everything.
    public static let published = [
        ModelManifest.File(
            path: "second-ear-en-whisper-Q3_K_S.gguf", byteCount: 971_461_408,
            sha256: "57e6be6c3e037439ce16f7c141b15e0a9033f03d23dd12dd6d4f56ba9fb073a1"
        ),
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

    /// The ones Ramble's own engine was measured with. An Intel
    /// Mac would need longer than anybody waits.
    public static var readable: [ModelManifest.File] {
        #if arch(arm64)
        Array(published.prefix(2))
        #else
        []
        #endif
    }

    /// Where second recognizers lie.
    static func folder(inModels models: URL) -> URL {
        models.appending(path: "SecondEar", directoryHint: .isDirectory)
    }

    /// Optional café `ORLORA01` sidecar paths probed beside `file`.
    public static func sidecarAddonURLs(beside file: URL) -> [URL] {
        ScribeCafeAddon.candidateURLs(beside: file)
    }

    /// The first of `readable` that lies on this Mac. Only its size is looked
    /// at: what is inside is checked before the first reading.
    public static func file(inModels models: URL) -> URL? { file(inModels: models, published: readable) }

    static func file(inModels models: URL, published: [ModelManifest.File]) -> URL? {
        let folder = folder(inModels: models)
        return published.lazy.map { (file: $0, url: folder.appending(path: $0.path, directoryHint: .notDirectory)) }
            .first { SecondEarFileStamp(of: $0.url)?.byteCount == $0.file.byteCount }?.url
    }

    public let file: URL
    /// The lesson that taught it to hear one person among others: a small file
    /// under the same name, which is neither shipped nor downloaded either.
    private let lesson: URL
    private let published: [ModelManifest.File]
    private let open: @Sendable (URL) -> (any CohereReader)?
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "is.waiwai.dictation.second-ear-en", qos: .userInitiated)
    private var reader: (any CohereReader)?
    private var eyes: (files: EnglishEyesFiles, judge: (any EnglishMouthGuard)?)?
    /// The layers of `readSeeing` that were tried last. The reader holds these or those of `eyes`.
    private var sight: (file: URL, stamp: SecondEarFileStamp, lips: UInt64, isOpen: Bool)?
    /// When the graphics processor last had to do with it.
    private var usedAt: ContinuousClock.Instant?
    /// The file as it was when all of it was read and found right.
    private var checked: SecondEarFileStamp?
    /// The file as it was when it was found wrong. It isn't read again until it changes.
    private var refused: SecondEarFileStamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false
    /// The lesson as it was when `reader` took it.
    private var taken: SecondEarFileStamp?
    /// Synchronizes cross-thread pre-encode readiness and abort with `OreTeamBridge`.
    private let bridgeLock = NSLock()
    private var bridgeOpen = false
    /// The lesson as it was when it was found damaged, or made for another file.
    private var refusedLesson: SecondEarFileStamp?
    private var missingEyes: EnglishEyesFiles?
    private var activePreStop: Stop?
    /// Whether that work comes from Voice 5.1's own sound (`schedulePreEncode`) and not
    /// from somebody who waits for it (`hearAhead`).
    private var isActivePreShared = false
    /// Desired ORLORA01 add-on state for subsequent readings (touched on `queue` only).
    private var addonEnabled = false
    /// When an optional café `.orlora` sidecar is enabled per take (touched on `queue` only).
    private var cafeAddonMode: ScribeCafeAddonMode = .noisyNonWhisper
    private var explicitAddonFile: URL?
    private var sidecarAddon: (url: URL, stamp: SecondEarFileStamp)?
    private var refusedSidecarAddon: (url: URL, stamp: SecondEarFileStamp)?

    public convenience init(file: URL) {
        self.init(file: file, published: Self.readable) { OreScribeReader($0) }
    }

    init(file: URL, published: [ModelManifest.File], open: @escaping @Sendable (URL) -> (any CohereReader)?) {
        self.file = file
        lesson = file.deletingPathExtension().appendingPathExtension("orearlk")
        self.published = published
        self.open = open
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let self, let event = pressure?.data else { return }
            memoryPressure(event)
        }
        pressure.activate()
        self.pressure = pressure
        OreTeamBridge.shared.registerScribe(
            id: ObjectIdentifier(self),
            entry: OreTeamBridge.ScribeEntry(
                isOpen: { [weak self] in self?.isBridgeOpen ?? false },
                preEncode: { [weak self] mel, nMels, nFrames, sampleCount, fp, cond in
                    self?.schedulePreEncode(
                        mel: mel, nMels: nMels, nFrames: nFrames, sampleCount: sampleCount,
                        fingerprint: fp, speakerConditioning: cond
                    )
                },
                cancelPreWork: { [weak self] in self?.cancelActivePreEncode() }
            )
        )
    }

    deinit {
        OreTeamBridge.shared.unregisterScribe(id: ObjectIdentifier(self))
        cancelActivePreEncode()
        pressure?.cancel()
    }

    /// Whether a reading can listen for one person (`read(_:knowing:clean:speakerConditioning:)`).
    public var hearsVoices: Bool {
        guard let stamp = SecondEarFileStamp(of: lesson) else { return false }
        return bridgeLock.withLock { refusedLesson != stamp }
    }

    private var isBridgeOpen: Bool { bridgeLock.withLock { bridgeOpen } }

    private func setBridgeOpen(_ flag: Bool) {
        bridgeLock.withLock { bridgeOpen = flag }
    }

    private func cancelActivePreEncode(onlyShared: Bool = false) {
        let stop = bridgeLock.withLock { () -> Stop? in
            guard !onlyShared || isActivePreShared else { return nil }
            let s = activePreStop
            activePreStop = nil
            return s
        }
        stop?.now()
    }

    private func schedulePreEncode(
        mel: [Float], nMels: Int32, nFrames: Int32, sampleCount: Int, fingerprint: OreAudioFingerprint,
        speakerConditioning: SpeakerConditioning?
    ) {
        schedule(isShared: true) { [weak self] reader, stop in
            guard let self else { return .nothing }
            if self.explicitAddonFile == nil {
                self.syncSidecarAddon(on: reader, isFreshOpen: false)
            }
            let takeAddonOn = self.effectiveAddonEnabled(
                for: [],
                reader: reader,
                speakerConditioning: speakerConditioning,
                mouthConditioning: nil,
                isWhispered: false
            )
            reader.setAddonEnabled(takeAddonOn)
            defer { reader.setAddonEnabled(self.addonEnabled) }
            return reader.preEncode(
                mel: mel, nMels: nMels, nFrames: nFrames, sampleCount: sampleCount,
                fingerprint: fingerprint, speakerConditioning: speakerConditioning, until: stop
            )
        }
    }

    /// The part of `read` that needs nobody's words, for whoever has the sound
    /// earlier than those: a `read` of the same samples goes on from there. It
    /// opens no file. The answer is there once it is through or was cancelled.
    public func hearAhead(
        _ samples: [Float],
        speakerConditioning: SpeakerConditioning? = nil,
        isWhispered: Bool = false
    ) async {
        guard !samples.isEmpty, samples.count <= Self.longestAtOnce else { return }
        let stop = Stop()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                schedule(stop) { [weak self] reader, stop in
                    guard let self else { return .nothing }
                    if self.explicitAddonFile == nil {
                        self.syncSidecarAddon(on: reader, isFreshOpen: false)
                    }
                    let takeAddonOn = self.effectiveAddonEnabled(
                        for: samples,
                        reader: reader,
                        speakerConditioning: speakerConditioning,
                        mouthConditioning: nil,
                        isWhispered: isWhispered
                    )
                    reader.setAddonEnabled(takeAddonOn)
                    defer { reader.setAddonEnabled(self.addonEnabled) }
                    return reader.hearAhead(samples, speakerConditioning: speakerConditioning, until: stop)
                } done: { continuation.resume() }
            }
        } onCancel: { stop.now() }
    }

    /// The engine's limit.
    private static let longestAtOnce = 35 * 16_000

    /// One at a time: a new one gives the last one up.
    private func schedule(
        _ stop: Stop = Stop(), isShared: Bool = false, _ encoded: @escaping @Sendable (any CohereReader, Stop) -> CohereReading,
        done: (@Sendable () -> Void)? = nil
    ) {
        let prev = bridgeLock.withLock { () -> Stop? in
            let old = activePreStop
            (activePreStop, isActivePreShared) = (stop, isShared)
            return old
        }
        prev?.now()
        queue.async { [weak self] in
            defer { done?() }
            guard let self else { return }
            defer {
                self.bridgeLock.withLock {
                    if self.activePreStop === stop { self.activePreStop = nil }
                }
            }
            guard !stop.isAsked, !self.isShortOfMemory, let reader = self.reader,
                  reader.supportsSharedMelPreEncode else { return }
            let reading = encoded(reader, stop)
            if reading == .broken {
                self.close()
            } else if reading != .nothing {
                self.usedAt = .now
            }
        }
    }

    /// Has everything in memory for a reading that is about to come: called
    /// when a dictation begins, so that nobody waits for the disk afterwards.
    /// `isWhole` hears whether the file is the published one, once it is known.
    public func prepare(isWhole: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            let reader = opened()
            if reader?.supportsSharedMelPreEncode == true {
                OreTeamBridge.shared.notePreferred(.scribe)
            }
            // That the right file can't be opened, for lack of memory, is not its fault.
            isWhole?(SecondEarFileStamp(of: file).map { $0 != refused } ?? false)
            // The library keeps the weights where the graphics processor finds
            // them for three minutes after its last work.
            guard let reader else { return }
            guard usedAt.map({ $0.duration(to: .now) > .seconds(150) }) ?? true else {
                // The system drops the pages of an open file sooner, when memory is short:
                // a whisper 14 s after the last one waited for all of it from the disk.
                return reader.readAhead()
            }
            took(reader.warmUp())
        }
    }

    /// What it hears in 16 kHz samples. It stops soon after its task is cancelled.
    ///
    /// Told what the first recognizer wrote for the same samples, Ramble's own
    /// engine checks those words together instead of writing one after another.
    /// It hears the same with them, without them and with wrong ones.
    public func read(_ samples: [Float], knowing first: String = "") async -> String? {
        await read(samples, knowing: first, speakerConditioning: nil)
    }

    /// Reads 16 kHz samples with optional Voice Lock conditioning when an
    /// English `.orearlk` lesson is loaded on the underlying engine; without one
    /// it hears nothing, since the caller takes its words for the person's.
    /// The optional mouth needs the same lesson and a believed face.
    ///
    /// `clean` has it write for a reader, without "um" and what was said twice;
    /// nothing where the file or the program knows one way only.
    ///
    /// It is told that everybody speaks English, or another `language` it knows, such as
    /// "it". Told nothing, it writes in the language it hears (`WhisperTongue`).
    public func read(
        _ samples: [Float], knowing first: String = "", clean: Bool = false,
        speakerConditioning: SpeakerConditioning? = nil,
        mouthConditioning: MouthConditioning? = nil,
        isWhispered: Bool = false, language: String? = "en"
    ) async -> String? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(
                        returning: text(
                            of: samples, knowing: first, clean: clean,
                            speakerConditioning: speakerConditioning,
                            mouthConditioning: mouthConditioning,
                            isWhispered: isWhispered, language: language,
                            until: stop
                        )
                    )
                }
            }
        } onCancel: {
            stop.now()
            // What somebody else listens to is his to stop: a part of a take that
            // nobody needs any more must not cost the sound of all of it.
            self.cancelActivePreEncode(onlyShared: true)
        }
    }

    /// Attaches (or detaches when `file == nil`) an English Voice Lock `.orearlk`
    /// sidecar to the open reader.
    public func loadLock(from file: URL?) async -> Bool {
        cancelActivePreEncode()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let reader = opened() else {
                    continuation.resume(returning: false)
                    return
                }
                (eyes, sight) = (nil, nil)
                continuation.resume(returning: reader.loadLock(from: file))
            }
        }
    }

    /// Loads (or unloads when `file == nil`) an `ORLORA01` (`.orlora`) low-rank
    /// add-on without reloading the base model. Refuses wrong-base or damaged
    /// files and leaves the base model untouched.
    public func loadAddon(from file: URL?) async -> Bool {
        cancelActivePreEncode()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let file else {
                    explicitAddonFile = nil
                    sidecarAddon = nil
                    refusedSidecarAddon = nil
                    let ok = reader?.loadAddon(from: nil) ?? true
                    continuation.resume(returning: ok)
                    return
                }
                guard let reader = opened() else {
                    continuation.resume(returning: false)
                    return
                }
                let ok = reader.loadAddon(from: file)
                if ok {
                    explicitAddonFile = file
                    sidecarAddon = nil
                    refusedSidecarAddon = nil
                }
                continuation.resume(returning: ok)
            }
        }
    }

    /// Whether an `ORLORA01` add-on is currently loaded on the open reader.
    public func hasAddon() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: reader?.hasAddon ?? false)
            }
        }
    }

    /// Whether the `ORLORA01` add-on switch is currently on for subsequent takes.
    public func isAddonEnabled() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: addonEnabled)
            }
        }
    }

    /// Detaches any loaded `ORLORA01` add-on without reloading the base model.
    public func unloadAddon() async {
        _ = await loadAddon(from: nil)
    }

    /// Returns the 32-byte `ORBASEH1` base model fingerprint of the open reader.
    public func baseHash() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: opened()?.baseHash)
            }
        }
    }

    /// Configures when a valid café `.orlora` sidecar is enabled per take.
    public func setCafeAddonMode(_ mode: ScribeCafeAddonMode) {
        cancelActivePreEncode()
        queue.async { [self] in
            cafeAddonMode = mode
        }
    }

    /// Returns the current café `.orlora` activation mode.
    public func currentCafeAddonMode() async -> ScribeCafeAddonMode {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: cafeAddonMode)
            }
        }
    }

    /// Switches the loaded `ORLORA01` add-on on or off for subsequent takes.
    /// Defaults to `false` (off), leaving outputs bit-for-bit identical to today.
    public func setAddonEnabled(_ enabled: Bool) async {
        cancelActivePreEncode()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                addonEnabled = enabled
                reader?.setAddonEnabled(enabled)
                continuation.resume()
            }
        }
    }

    /// Attaches (or detaches when `file == nil`) an `ORMOUTH1` `.ormouth`
    /// mouth-adapter sidecar to the open reader. Stays off when the file is
    /// absent or any SHA-256 binding (`model_table`, `lock`, optional `eyes`)
    /// mismatches.
    public func loadMouth(from file: URL?, eyesSHA256: Data? = nil) async -> Bool {
        cancelActivePreEncode()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let reader = opened() else {
                    continuation.resume(returning: false)
                    return
                }
                (eyes, sight) = (nil, nil)
                continuation.resume(returning: reader.loadMouth(from: file, eyesSHA256: eyesSHA256))
            }
        }
    }

    /// No extra taps, buffers or scheduling when either neighbour is absent.
    /// Only stat here. The serial reader queue checks the contents and bindings.
    /// Whether both files of its camera lie beside `file`, whole or not.
    public static func hasEyesFiles(beside file: URL) -> Bool { EnglishEyesFiles(beside: file, digest: Data()).hasBoth }

    public func hasEyesFiles(unavailable: () -> Void) -> Bool {
        let files = EnglishEyesFiles(beside: file, digest: Data())
        let report = bridgeLock.withLock {
            let report = !files.hasBoth && files != missingEyes
            missingEyes = files.hasBoth ? nil : files
            return report
        }
        if report { unavailable() }
        return files.hasBoth
    }

    public typealias GuardLoader = @Sendable (_ file: URL, _ eyesSHA256: Data) -> (any EnglishMouthGuard)?

    /// Checks each version once, including a refusal. The guard must be ready
    /// before any locked reading can count as one made with the camera.
    public func openEyes(
        digest: Data, lesson: EnglishPictureLesson? = nil,
        load: @escaping GuardLoader, unavailable: @escaping @Sendable () -> Void
    ) async -> (any EnglishMouthGuard)? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let reader = opened(), reader.hearsVoices else {
                    continuation.resume(returning: nil)
                    return
                }
                let files = EnglishEyesFiles(beside: file, digest: digest, lesson: lesson)
                if let eyes, files == eyes.files {
                    continuation.resume(returning: eyes.judge)
                    return
                }
                sight = nil
                guard files.verified(), let judge = load(files.guardURL, digest),
                      reader.loadMouth(from: files.mouthURL, eyesSHA256: files.pictureDigest),
                      files == EnglishEyesFiles(beside: file, digest: digest, lesson: lesson) else {
                    _ = reader.loadMouth(from: nil, eyesSHA256: nil)
                    eyes = (files, nil)
                    unavailable()
                    continuation.resume(returning: nil)
                    return
                }
                eyes = (files, judge)
                continuation.resume(returning: judge)
            }
        }
    }

    public func readWithEyes(
        _ samples: [Float], knowing first: String, voice: LeadingEarSource.Voice,
        pictures: EnglishMouth, sampleOffset: Int
    ) async -> String? {
        guard let owner = SpeakerConditioning(voice), samples.count <= Self.longestAtOnce,
              let mouth = MouthConditioning(
                  pictures: pictures.pictures, seen: pictures.seen,
                  pictureCount: pictures.seen.count, sampleOffset: sampleOffset
              ) else { return nil }
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard !stop.isAsked, let reader = opened(), reader.hearsVoices, reader.writesClean,
                          let eyes, eyes.judge != nil,
                          eyes.files.pictureDigest == pictures.pictureSHA256,
                          eyes.files == EnglishEyesFiles(
                              beside: file, digest: pictures.eyesSHA256, lesson: eyes.files.lesson
                          ) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    reader.setClean(true)
                    let reading = reader.read(
                        samples, knowing: first, speakerConditioning: owner, mouthConditioning: mouth, until: stop
                    )
                    took(reading)
                    if case .text(let text) = reading, !stop.isAsked { continuation.resume(returning: text) }
                    else { continuation.resume(returning: nil) }
                }
            }
        } onCancel: { stop.now() }
    }

    /// Hears a whisper while it follows the person's voice and sees their lips at once (`LipListeners.seeing`). It needs
    /// small layers of its own for that, 12 MB in `layers`. They belong to one English model and one lip reader, and
    /// the engine refuses them beside any other. Nil without them.
    public func readSeeing(
        _ samples: [Float], knowing first: String, speakerConditioning: SpeakerConditioning, sight: LipSight, layers: URL
    ) async -> String? {
        guard let mouth = MouthConditioning(pictures: sight.rows, seen: sight.seen, pictureCount: sight.seen.count),
              sight.seen.contains(1) else { return nil }
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard !stop.isAsked, let reader = opened(), sees(with: layers, theLipsOf: sight.reader, reader) else {
                        return continuation.resume(returning: nil)
                    }
                    continuation.resume(returning: text(
                        of: samples, knowing: first, clean: false, speakerConditioning: speakerConditioning,
                        mouthConditioning: mouth, isWhispered: true, language: "en", until: stop
                    ))
                }
            }
        } onCancel: {
            stop.now()
            self.cancelActivePreEncode(onlyShared: true)
        }
    }

    /// Opens the layers once for each version of the file, also where they are refused.
    private func sees(with file: URL, theLipsOf lips: UInt64, _ reader: any CohereReader) -> Bool {
        guard let stamp = SecondEarFileStamp(of: file) else { return false }
        if let sight, sight.file == file, sight.stamp == stamp, sight.lips == lips { return sight.isOpen }
        eyes = nil
        let mark = Data((0..<8).map { UInt8(truncatingIfNeeded: lips >> (8 * $0)) }) + Data(count: 24)
        let isOpen = reader.loadMouth(from: file, eyesSHA256: mark)
        sight = (file, stamp, lips, isOpen)
        return isOpen
    }

    /// Frees temporary CPU and shared Metal scratch buffers while keeping the
    /// mapped model open.
    public func trimMemory() {
        cancelActivePreEncode()
        queue.async { [self] in reader?.trim() }
    }

    /// Gives all memory back. The next `prepare` or `read` takes it again.
    public func rest() {
        cancelActivePreEncode()
        queue.async { [self] in close() }
    }

    // MARK: - On the queue

    private func effectiveAddonEnabled(
        for samples: [Float],
        reader: any CohereReader,
        speakerConditioning: SpeakerConditioning?,
        mouthConditioning: MouthConditioning?,
        isWhispered: Bool
    ) -> Bool {
        if addonEnabled { return true }
        guard reader.hasAddon, (mouthConditioning?.pictureCount ?? 0) == 0 else { return false }
        let whispered = isWhispered
            || speakerConditioning?.usedWhisperedMark == true
            || (speakerConditioning.map {
                !$0.whisperSteps.isEmpty && WhisperMode.assess(hasWhisperedMark: true, steps: $0.whisperSteps).isActive
            } ?? false)
        let noisy = ScribeCafeAddonPolicy.isNoisy(samples, lock: speakerConditioning?.fddt ?? [])
        return ScribeCafeAddonPolicy.shouldEnable(
            mode: cafeAddonMode,
            hasAddon: reader.hasAddon,
            isWhispered: whispered,
            isNoisy: noisy
        )
    }

    private func text(
        of samples: [Float], knowing first: String, clean: Bool, speakerConditioning: SpeakerConditioning?,
        mouthConditioning: MouthConditioning?,
        isWhispered: Bool, language: String?,
        until stop: Stop
    ) -> String? {
        guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened(),
              !clean || reader.writesClean, speakerConditioning == nil || reader.hearsVoices,
              reader.setLanguage(language) else { return nil }
        defer { _ = reader.setLanguage("en") }
        reader.setClean(clean)
        let takeAddonOn = effectiveAddonEnabled(
            for: samples,
            reader: reader,
            speakerConditioning: speakerConditioning,
            mouthConditioning: mouthConditioning,
            isWhispered: isWhispered
        )
        reader.setAddonEnabled(takeAddonOn)
        defer { reader.setAddonEnabled(addonEnabled) }
        if reader.supportsSharedMelPreEncode { OreTeamBridge.shared.notePreferred(.scribe) }
        let reading = reader.read(
            samples, knowing: first, speakerConditioning: speakerConditioning,
            mouthConditioning: mouthConditioning, until: stop
        )
        took(reading)
        guard !stop.isAsked, case .text(let text) = reading else { return nil }
        return text
    }

    /// What it hears word for word in 16 kHz samples, with the certainty of each word and
    /// without any lesson: the way `TwoReaders` was measured. Nil when it failed.
    public func readWithCertainty(_ samples: [Float]) async -> [TwoReaders.Word]? {
        await withoutLessons(samples) { [self] reader, stop in
            let (reading, words) = reader.readWithCertainty(samples, until: stop)
            took(reading)
            guard case .text = reading else { return nil }
            return words
        }
    }

    /// What it thinks of each of these sentences for the samples, word by word
    /// (`LipTeam`). Quick after it has read them. Nil when it failed.
    public func judge(_ sentences: [String], in samples: [Float]) async -> [LipListeners.Judged]? {
        await withoutLessons(samples) { [self] reader, stop in
            let (reading, judged) = reader.judge(sentences, in: samples, until: stop)
            took(reading)
            return judged
        }
    }

    /// Asks the model as it came, on its queue. Nil when it failed or was stopped.
    private func withoutLessons<Answer: Sendable>(
        _ samples: [Float], _ ask: @escaping @Sendable (any CohereReader, Stop) -> Answer?
    ) async -> Answer? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened() else {
                        continuation.resume(returning: nil)
                        return
                    }
                    reader.setClean(false)
                    reader.setAddonEnabled(false)
                    defer { reader.setAddonEnabled(addonEnabled) }
                    let answer = ask(reader, stop)
                    continuation.resume(returning: stop.isAsked ? nil : answer)
                }
            }
        } onCancel: {
            stop.now()
            self.cancelActivePreEncode(onlyShared: true)
        }
    }

    private func took(_ reading: CohereReading) {
        if reading == .broken { close() } else { usedAt = .now }
    }

    private func close() {
        (eyes, sight) = (nil, nil)
        sidecarAddon = nil
        refusedSidecarAddon = nil
        reader?.trim()
        reader = nil
        usedAt = nil
        setBridgeOpen(false)
    }

    private func currentSidecarOnDisk() -> (url: URL, stamp: SecondEarFileStamp)? {
        for url in Self.sidecarAddonURLs(beside: file) {
            if let stamp = SecondEarFileStamp(of: url) {
                return (url, stamp)
            }
        }
        return nil
    }

    private func syncSidecarAddon(on reader: any CohereReader, isFreshOpen: Bool) {
        guard let found = currentSidecarOnDisk() else {
            if sidecarAddon != nil || reader.hasAddon {
                _ = reader.loadAddon(from: nil)
            }
            sidecarAddon = nil
            refusedSidecarAddon = nil
            return
        }
        if let loaded = sidecarAddon, loaded.url == found.url, loaded.stamp == found.stamp { return }
        if let bad = refusedSidecarAddon, bad.url == found.url, bad.stamp == found.stamp { return }
        // `ore_scribe_model_open` already probed `<file>.orlora` / `<stem>.orlora` on fresh open.
        if isFreshOpen, found.url != ScribeCafeAddon.sidecarURL(beside: file), reader.hasAddon {
            sidecarAddon = found
            refusedSidecarAddon = nil
            return
        }
        if reader.loadAddon(from: found.url) {
            sidecarAddon = found
            refusedSidecarAddon = nil
        } else {
            // A failed native load leaves any prior add-on attached; detach if a sidecar broke in place.
            if sidecarAddon != nil || reader.hasAddon {
                _ = reader.loadAddon(from: nil)
            }
            sidecarAddon = nil
            refusedSidecarAddon = found
        }
    }

    private func opened() -> (any CohereReader)? {
        guard !isShortOfMemory, let stamp = SecondEarFileStamp(of: file), stamp != refused else {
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
        if reader == nil {
            reader = open(file)
            if let reader {
                if let explicitAddonFile {
                    _ = reader.loadAddon(from: explicitAddonFile)
                } else {
                    syncSidecarAddon(on: reader, isFreshOpen: true)
                }
                reader.setAddonEnabled(addonEnabled)
            }
            setBridgeOpen(reader?.supportsSharedMelPreEncode == true)
            // The engine has taken the lesson beside the file, if it is a good one.
            taken = SecondEarFileStamp(of: lesson)
            learned(reader?.hearsVoices == true)
        } else {
            if case let stamp = SecondEarFileStamp(of: lesson), stamp != taken {
                taken = stamp
                (eyes, sight) = (nil, nil)
                let loaded = reader?.loadLock(from: stamp == nil ? nil : lesson) == true
                // A failed native load leaves the previous lesson attached.
                if stamp != nil, !loaded { _ = reader?.loadLock(from: nil) }
                learned(loaded)
            }
            if let reader, explicitAddonFile == nil {
                syncSidecarAddon(on: reader, isFreshOpen: false)
            }
        }
        return reader
    }

    private func learned(_ isRight: Bool) {
        bridgeLock.withLock { refusedLesson = isRight ? nil : taken }
    }

    /// The system asks for memory back. It gets all of this, and while it is
    /// at its limit a dictation does without a second hearing.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) {
            cancelActivePreEncode()
            close()
        }
    }

    // MARK: -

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
    var supportsSharedMelPreEncode: Bool { get }
    /// Whether it can write for a reader as well as word for word.
    var writesClean: Bool { get }
    /// Whether it has the lesson for `speakerConditioning`.
    var hearsVoices: Bool { get }
    /// Whether an `ORLORA01` add-on is loaded.
    var hasAddon: Bool { get }
    /// Whether the `ORLORA01` add-on switch is currently on.
    var isAddonEnabled: Bool { get }
    /// Base model `"ORBASEH1"` SHA-256 fingerprint for matching `.orlora` add-ons.
    var baseHash: Data? { get }
    /// Which of the two the next readings are.
    func setClean(_ clean: Bool)
    /// What the next readings are in, such as "en", or nothing where it is to find out.
    /// False where it can't: then they stay in the one before.
    func setLanguage(_ language: String?) -> Bool
    /// `first` is what the first recognizer wrote for the same samples.
    func read(_ samples: [Float], knowing first: String, until stop: CohereSecondEar.Stop) -> CohereReading
    func read(
        _ samples: [Float], knowing first: String, speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading
    func read(
        _ samples: [Float], knowing first: String, speakerConditioning: SpeakerConditioning?,
        mouthConditioning: MouthConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading
    /// The words with their certainty, where the engine tells it.
    func readWithCertainty(_ samples: [Float], until stop: CohereSecondEar.Stop) -> (CohereReading, [TwoReaders.Word])
    /// What it thinks of each of these sentences for the samples, nil when it
    /// couldn't be asked, and what became of hearing them.
    func judge(
        _ sentences: [String], in samples: [Float], until stop: CohereSecondEar.Stop
    ) -> (CohereReading, [LipListeners.Judged]?)
    /// Optional overlapped GPU encode from Voice 5.1's normalized mel.
    func preEncode(
        mel: [Float], nMels: Int32, nFrames: Int32, sampleCount: Int,
        fingerprint: OreAudioFingerprint, speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading
    /// The same from the sound itself.
    func hearAhead(
        _ samples: [Float], speakerConditioning: SpeakerConditioning?, until stop: CohereSecondEar.Stop
    ) -> CohereReading
    func loadLock(from file: URL?) -> Bool
    func loadMouth(from file: URL?, eyesSHA256: Data?) -> Bool
    func loadAddon(from file: URL?) -> Bool
    func setAddonEnabled(_ enabled: Bool)
    /// Releases temporary CPU/GPU scratch while keeping the model mapped.
    func trim()
    /// The file is brought back from the disk where the system dropped it. Quick where it didn't.
    func readAhead()
    /// From here on it takes a quicker way, where it has one.
    func hurry()
    /// Has the graphics processor touch everything a reading needs.
    func warmUp() -> CohereReading
}

extension CohereReader {
    var supportsSharedMelPreEncode: Bool { false }
    func read(
        _ samples: [Float], knowing first: String, speakerConditioning _: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        read(samples, knowing: first, until: stop)
    }
    func read(
        _ samples: [Float], knowing first: String, speakerConditioning: SpeakerConditioning?,
        mouthConditioning: MouthConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        guard (mouthConditioning?.pictureCount ?? 0) == 0 else { return .nothing }
        return read(samples, knowing: first, speakerConditioning: speakerConditioning, until: stop)
    }
    func readWithCertainty(_: [Float], until _: CohereSecondEar.Stop) -> (CohereReading, [TwoReaders.Word]) { (.nothing, []) }
    func judge(_: [String], in _: [Float], until _: CohereSecondEar.Stop) -> (CohereReading, [LipListeners.Judged]?) { (.nothing, nil) }
    var writesClean: Bool { false }
    var hearsVoices: Bool { false }
    var hasAddon: Bool { false }
    var isAddonEnabled: Bool { false }
    var baseHash: Data? { nil }
    func setClean(_: Bool) {}
    func setLanguage(_ language: String?) -> Bool { language == "en" }
    func preEncode(
        mel _: [Float], nMels _: Int32, nFrames _: Int32, sampleCount _: Int,
        fingerprint _: OreAudioFingerprint, speakerConditioning _: SpeakerConditioning?,
        until _: CohereSecondEar.Stop
    ) -> CohereReading { .nothing }
    func hearAhead(
        _: [Float], speakerConditioning _: SpeakerConditioning?, until _: CohereSecondEar.Stop
    ) -> CohereReading { .nothing }
    func loadLock(from _: URL?) -> Bool { false }
    func loadMouth(from _: URL?, eyesSHA256 _: Data?) -> Bool { false }
    func loadAddon(from _: URL?) -> Bool { false }
    func setAddonEnabled(_: Bool) {}
    func trim() {}
    func readAhead() {}
    func hurry() {}
}

/// Pre-temporal `[pictureCount * width]` mouth picture rows (`ore_eyes_pictures`)
/// and per-frame `seen` flags (`0`/`1`) for one take, plus an optional starting
/// sample offset (`s0`) when a long take is read in pieces. Pass `pictureCount == 0`
/// (or `nil`) when Eyes are off, no face was seen, or the mouth guard rejected the take.
public struct MouthConditioning: Sendable, Equatable {
    public let pictures: [Float]
    public let seen: [UInt8]
    public let pictureCount: Int
    public let sampleOffset: Int

    public init?(
        pictures: [Float],
        seen: [UInt8],
        pictureCount: Int,
        sampleOffset: Int = 0
    ) {
        guard pictureCount >= 0, sampleOffset >= 0 else { return nil }
        if pictureCount == 0 {
            self.pictures = []
            self.seen = []
            self.pictureCount = 0
            self.sampleOffset = 0
            return
        }
        guard seen.count == pictureCount,
              !pictures.isEmpty,
              pictures.count.isMultiple(of: pictureCount),
              pictures.allSatisfy(\.isFinite) else {
            return nil
        }
        self.pictures = pictures
        self.seen = seen
        self.pictureCount = pictureCount
        self.sampleOffset = sampleOffset
    }

    public func atSampleOffset(_ sampleOffset: Int) -> MouthConditioning? {
        MouthConditioning(
            pictures: pictures, seen: seen, pictureCount: pictureCount, sampleOffset: sampleOffset
        )
    }
}

/// transcribe.cpp; see cohere_ear.h.
final class CohereEarReader: CohereReader {
    private let ear: OpaquePointer
    private var hurries = false

    init?(_ file: URL) {
        guard let ear = cohere_ear_open(file.path) else { return nil }
        self.ear = ear
    }

    deinit { cohere_ear_close(ear) }

    func hurry() { hurries = true }

    func read(_ samples: [Float], knowing _: String, until stop: CohereSecondEar.Stop) -> CohereReading {
        withExtendedLifetime(stop) {
            let result = cohere_ear_run(ear, samples, Int32(samples.count), hurries, { stop in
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
        let result = cohere_ear_run(ear, [Float](repeating: 0, count: 8000), 8000, hurries, { asked in
            guard let asked = asked?.assumingMemoryBound(to: Int32.self) else { return true }
            asked.pointee += 1
            return asked.pointee > 5
        }, &asked)
        return result == COHERE_EAR_BROKEN ? .broken : .nothing
    }
}
#endif
