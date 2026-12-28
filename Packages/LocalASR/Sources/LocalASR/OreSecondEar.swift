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
            .first { SecondEarFileStamp(of: $0.url)?.byteCount == $0.file.byteCount }?.url
        #else
        nil
        #endif
    }

    public static func folder(inModels models: URL) -> URL {
        models.appending(path: "SecondEar", directoryHint: .isDirectory)
    }

    /// Optional hook set by `OreLeadingEar` so Voice-Lock takes pre-run the
    /// taught model directly during Voice 5.1's CPU decode (or chain it right
    /// after the untaught cache hit in a quiet room).
    struct LeadingBridge: Sendable {
        let isReady: @Sendable () -> Bool
        let schedulePreRun: @Sendable ([Float], LeadingEarSource.Voice, OreAudioFingerprint) -> Void
        let cancelPreWork: @Sendable () -> Void
        let clearCacheOnQueue: @Sendable () -> Void
    }

    public let file: URL
    private let published: [ModelManifest.File]
    /// Everything below is touched on this queue only.
    let queue = DispatchQueue(label: "is.waiwai.dictation.second-ear", qos: .userInitiated)
    private var open: Open?
    private var vocabulary: [String] = []
    private var addonEnabled = false
    private var explicitAddonFile: URL?
    /// Pre-run transcript computed while Voice 5.1 ran its CPU TDT decoder.
    private var preRunCache: (fingerprint: OreAudioFingerprint, text: String)?
    /// In a quiet room with Voice Lock, `DictationController.lead` asks for
    /// untaught `OreSecondEar` first and taught `OreLeadingEar` second; once
    /// the untaught cache hit is served, we dispatch the taught run immediately
    /// so it overlaps with `TextPipeline` + `SecondEar.respell` on CPU.
    private var pendingQuietLeading: (samples: [Float], voice: LeadingEarSource.Voice, fingerprint: OreAudioFingerprint)?
    /// The file as it was when all of it was read and found right.
    private var checked: SecondEarFileStamp?
    /// The file as it was when it was found wrong. It isn't read again until it changes.
    private var refused: SecondEarFileStamp?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false
    /// Synchronizes cross-thread pre-run readiness and abort with `OreTeamBridge`.
    private let bridgeLock = NSLock()
    private var bridgeOpen = false
    private var activePreStop: Stop?
    private var leadingBridge: LeadingBridge?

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
        OreTeamBridge.shared.registerEar(
            id: ObjectIdentifier(self),
            entry: OreTeamBridge.EarEntry(
                isOpen: { [weak self] in self?.isBridgeOpen ?? false },
                preRun: { [weak self] samples, fp, cond in
                    self?.schedulePreRun(samples, fingerprint: fp, speakerConditioning: cond)
                },
                cancelPreWork: { [weak self] in self?.cancelAllPreWork() }
            )
        )
    }

    deinit {
        OreTeamBridge.shared.unregisterEar(id: ObjectIdentifier(self))
        cancelAllPreWork()
        pressure?.cancel()
    }

    func attachLeading(_ bridge: LeadingBridge?) {
        bridgeLock.withLock { leadingBridge = bridge }
    }

    private var isBridgeOpen: Bool { bridgeLock.withLock { bridgeOpen } }

    private func setBridgeOpen(_ flag: Bool) {
        bridgeLock.withLock { bridgeOpen = flag }
    }

    func cancelActivePreRun() {
        let stop = bridgeLock.withLock { () -> Stop? in
            let s = activePreStop
            activePreStop = nil
            return s
        }
        stop?.now()
    }

    private func cancelAllPreWork() {
        cancelActivePreRun()
        let leading = bridgeLock.withLock { leadingBridge }
        leading?.cancelPreWork()
    }

    private func schedulePreRun(
        _ samples: [Float],
        fingerprint: OreAudioFingerprint,
        speakerConditioning: SpeakerConditioning?
    ) {
        guard !samples.isEmpty, samples.count <= Int(Int32.max) else { return }
        let leading = bridgeLock.withLock { leadingBridge }
        if let cond = speakerConditioning,
           cond.ownerEmbedding.count == Int(ORE_SPEAKER_DIM),
           cond.fddt.count >= Int(ORE_SPEAKER_FDDT_DIM),
           let leading,
           leading.isReady() {
            let voice = LeadingEarSource.Voice(cond)
            if !LeadingEar.isQuiet(voice.lock) {
                // Noise / talkover: DictationController asks only for taught
                // LeadingEar, never untaught SecondEar — overlap taught run
                // directly with Voice 5.1's CPU decode.
                cancelActivePreRun()
                queue.async { [weak self] in
                    self?.preRunCache = nil
                    self?.pendingQuietLeading = nil
                }
                leading.schedulePreRun(samples, voice, fingerprint)
                return
            }
            // Quiet room: run untaught first so source.heard hits in 0 ms,
            // then immediately dispatch taught right as untaught is served.
            leading.cancelPreWork()
            scheduleUntaughtPreRun(samples, fingerprint: fingerprint, quietLeadingVoice: voice)
            return
        }
        leading?.cancelPreWork()
        scheduleUntaughtPreRun(samples, fingerprint: fingerprint, quietLeadingVoice: nil)
    }

    private func scheduleUntaughtPreRun(
        _ samples: [Float],
        fingerprint: OreAudioFingerprint,
        quietLeadingVoice: LeadingEarSource.Voice?
    ) {
        let stop = Stop()
        let prev = bridgeLock.withLock { () -> Stop? in
            let old = activePreStop
            activePreStop = stop
            return old
        }
        prev?.now()
        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.bridgeLock.withLock {
                    if self.activePreStop === stop { self.activePreStop = nil }
                }
            }
            self.preRunCache = nil
            self.pendingQuietLeading = nil
            guard !stop.isAsked, !self.isShortOfMemory, let reader = self.open else { return }
            if let heard = self.run(samples, on: reader, until: stop) {
                self.preRunCache = (fingerprint, heard)
                if let quietLeadingVoice {
                    self.pendingQuietLeading = (samples, quietLeadingVoice, fingerprint)
                }
            }
        }
    }

    /// Publish on the reader's queue, before any subsequent pre-run or read.
    /// The Voice Lock reader shares this session and has a separate cache.
    public func setVocabulary(_ terms: [String]) {
        queue.async { [self] in
            let words = terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.utf8.contains(0) }
            guard vocabulary != words else { return }
            vocabulary = words
            preRunCache = nil
            pendingQuietLeading = nil
            bridgeLock.withLock { leadingBridge }?.clearCacheOnQueue()
            // A failed native swap preserves the old list. Never use stale
            // words. The next open will try the new list again.
            if let open, !open.installVocabulary(words) { closeOpen() }
        }
    }

    /// Has everything in memory for a reading that is about to come: called
    /// when a dictation begins, so that nobody waits for the disk afterwards.
    /// `isWhole` hears whether the file is the published one, once it is known.
    public func prepare(isWhole: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            let reader = opened()
            if let reader {
                ore_ear_model_read_ahead(reader.model)
                OreTeamBridge.shared.notePreferred(.ear)
            }
            // That the right file can't be opened, for lack of memory, is not its fault.
            isWhole?(SecondEarFileStamp(of: file).map { $0 != refused } ?? false)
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
            self.cancelActivePreRun()
        }
    }

    /// Frees temporary CPU and shared Metal scratch buffers while keeping the
    /// mapped model open.
    public func trimMemory() {
        cancelAllPreWork()
        queue.async { [self] in
            preRunCache = nil
            pendingQuietLeading = nil
            bridgeLock.withLock { leadingBridge }?.clearCacheOnQueue()
            if let open { ore_ear_trim(open.ear) }
        }
    }

    /// Loads (or unloads when `file == nil`) an `ORLORA01` (`.orlora`) low-rank
    /// add-on without reloading the base model. Refuses wrong-base or damaged
    /// files and leaves the base model untouched.
    public func loadAddon(from file: URL?) async -> Bool {
        cancelAllPreWork()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                preRunCache = nil
                pendingQuietLeading = nil
                bridgeLock.withLock { leadingBridge }?.clearCacheOnQueue()
                guard let file else {
                    explicitAddonFile = nil
                    let ok = open?.loadAddon(from: nil) ?? true
                    continuation.resume(returning: ok)
                    return
                }
                guard let reader = opened() else {
                    continuation.resume(returning: false)
                    return
                }
                let ok = reader.loadAddon(from: file)
                if ok { explicitAddonFile = file }
                continuation.resume(returning: ok)
            }
        }
    }

    /// Whether an `ORLORA01` add-on is currently loaded on the open reader.
    public func hasAddon() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: open?.hasAddon ?? false)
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

    /// Switches the loaded `ORLORA01` add-on on or off for subsequent takes.
    /// Defaults to `false` (off), leaving outputs bit-for-bit identical to today.
    public func setAddonEnabled(_ enabled: Bool) async {
        cancelAllPreWork()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if addonEnabled != enabled {
                    addonEnabled = enabled
                    preRunCache = nil
                    pendingQuietLeading = nil
                    bridgeLock.withLock { leadingBridge }?.clearCacheOnQueue()
                    open?.setAddonEnabled(enabled)
                }
                continuation.resume()
            }
        }
    }

    /// Gives all memory back. The next `prepare` or `read` takes it again.
    public func rest() {
        cancelAllPreWork()
        queue.async { [self] in closeOpen() }
    }

    // MARK: - On the queue

    private func text(of samples: [Float], until stop: Stop) -> String? {
        let cached = preRunCache
        let pending = pendingQuietLeading
        preRunCache = nil
        pendingQuietLeading = nil
        guard !stop.isAsked, !samples.isEmpty, samples.count <= Int(Int32.max), let reader = opened() else { return nil }
        OreTeamBridge.shared.notePreferred(.ear)
        if let cached, cached.fingerprint.matches(samples) {
            if let pending, pending.fingerprint.matches(samples),
               let leading = bridgeLock.withLock({ leadingBridge }), leading.isReady() {
                leading.schedulePreRun(pending.samples, pending.voice, pending.fingerprint)
            }
            return cached.text
        }
        return run(samples, on: reader, until: stop)
    }

    private func run(_ samples: [Float], on reader: Open, until stop: Stop) -> String? {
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
            closeOpen()
            return nil
        default:
            return nil
        }
    }

    private func closeOpen() {
        preRunCache = nil
        pendingQuietLeading = nil
        bridgeLock.withLock { leadingBridge }?.clearCacheOnQueue()
        if let open { ore_ear_trim(open.ear) }
        open = nil
        setBridgeOpen(false)
    }

    func opened() -> Open? {
        guard !isShortOfMemory, let stamp = SecondEarFileStamp(of: file), stamp != refused else {
            closeOpen()
            return nil
        }
        if stamp != checked {
            closeOpen()
            guard published.contains(where: { (try? ModelVerifier().verify(file: $0, at: file)) != nil }) else {
                refused = stamp
                return nil
            }
            checked = stamp
        }
        if open == nil {
            guard let reader = Open(file), reader.installVocabulary(vocabulary) else { return nil }
            if let explicitAddonFile { _ = reader.loadAddon(from: explicitAddonFile) }
            reader.setAddonEnabled(addonEnabled)
            open = reader
            setBridgeOpen(true)
        }
        return open
    }

    /// The system asks for memory back. It gets all of this, and while it is
    /// at its limit a dictation does without a second hearing.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) {
            cancelAllPreWork()
            closeOpen()
        }
    }

    // MARK: -

    /// The open file and its reader.
    final class Open {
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

        func installVocabulary(_ words: [String]) -> Bool {
            if words.isEmpty { return ore_ear_set_vocabulary_weighted(ear, nil, 0) == ORE_OK }
            guard let count = Int32(exactly: words.count) else { return false }
            let copies = words.map { strdup($0) }
            defer { copies.forEach { free($0) } }
            guard !copies.contains(where: { $0 == nil }) else { return false }
            let entries = copies.map {
                ore_vocab_entry(term: UnsafePointer($0), tier: ORE_VOCAB_TIER_USER, weight: 0)
            }
            return ore_ear_set_vocabulary_weighted(ear, entries, count) == ORE_OK
        }

        var hasAddon: Bool { ore_ear_model_has_addon(model) != 0 }
        var isAddonEnabled: Bool { ore_ear_addon_enabled(ear) != 0 }

        func loadAddon(from file: URL?) -> Bool {
            ore_ear_model_load_addon(model, file?.path, nil) == ORE_OK
        }

        func setAddonEnabled(_ enabled: Bool) {
            ore_ear_set_addon(ear, enabled ? 1 : 0)
        }

        deinit {
            ore_ear_close(ear)
            ore_ear_model_close(model)
        }
    }

    /// The engine's abort callback reads only this.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        var isAsked: Bool { lock.withLock { asked } }
        func now() { lock.withLock { asked = true } }
    }
}
