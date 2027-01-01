import Foundation

private final class DictationSessionIDAllocator: @unchecked Sendable {
    private let lock = NSLock()
    private var nextGeneration: UInt64 = 1

    func allocate() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        precondition(nextGeneration < UInt64.max, "dictation session generation exhausted")
        defer { nextGeneration += 1 }
        return nextGeneration
    }
}

private let dictationSessionIDAllocator = DictationSessionIDAllocator()

/// Process-unique identity for one dictation.
///
/// It carries both an opaque UUID and a process-wide monotonic generation.
/// UUID equality scopes capture ownership even if a controller is recreated;
/// generation orders delayed UI commands across controller lifetimes.
public struct DictationSessionID: Sendable, Hashable, Comparable {
    public let rawValue: UUID
    fileprivate let generation: UInt64

    public init() {
        rawValue = UUID()
        generation = dictationSessionIDAllocator.allocate()
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.generation < rhs.generation
    }
}

extension URL {
    /// One name for one file. A folder's listing resolves links on the way
    /// (`/var` becomes `/private/var`), so its URLs may differ from ours. The
    /// file itself may be gone or not there yet, so only its folder is resolved.
    var nameThroughLinks: String {
        deletingLastPathComponent().resolvingSymlinksInPath().appending(path: lastPathComponent).path
    }
}

final class RecordingDispositionSequence: @unchecked Sendable {
    private static let shared = RecordingDispositionSequence()
    private let lock = NSLock()
    private var nextValue: UInt64 = 1

    static func next() -> UInt64 {
        shared.lock.withLock {
            precondition(shared.nextValue < UInt64.max, "recording disposition sequence exhausted")
            defer { shared.nextValue += 1 }
            return shared.nextValue
        }
    }
}

/// History keeps these words for reuse, but they do not teach or count toward totals.
public enum UnconfirmedWords: String, Codable, Sendable {
    case guess
    case takenBack
}

/// Durable intent for every file that may be created by one dictation.
///
/// Task cancellation and controller identity are deliberately not used as the
/// source of truth: both disappear when the UI returns to idle while a storage
/// syscall may finish much later. Capture and recovery register paths before
/// starting I/O; an accepted Escape therefore also deletes paths registered by
/// a late materializer, while a technical failure explicitly keeps them.
public final class RecordingDisposition: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case active
        case deleteRequested
        case keepInBackground
        case published
    }

    let creationSequence: UInt64 = RecordingDispositionSequence.next()
    private let lock = NSLock()
    private var current: State = .active
    private var historyOff = false
    private var inWork = false
    private var deletedAfterWork = false
    private var unconfirmed: UnconfirmedWords?

    /// The microphones wait for the words before learning from a whisper.
    public var unconfirmedWords: UnconfirmedWords? { lock.withLock { unconfirmed } }
    func markWords(_ kind: UnconfirmedWords) { lock.withLock { unconfirmed = kind } }

    /// The controller still waits for this take's words. Until then recovery
    /// neither moves nor removes its files.
    public var isInWork: Bool { lock.withLock { inWork } }
    func beginWork() { lock.withLock { inWork = true } }
    func endWork() { lock.withLock { inWork = false } }

    /// Whether this take was cancelled or covered by Delete all.
    /// Leaving `.active` intact keeps the original file readable while its
    /// words finish, while forbidding any recovery copy from being published.
    public var isDeleted: Bool {
        lock.withLock { current == .deleteRequested || deletedAfterWork }
    }

    /// Marks a stopped take as deleted once its words finish and returns every
    /// path already registered. Later rebuild registrations are refused.
    @discardableResult
    public func markDeletedAfterWork() -> [URL] {
        lock.withLock {
            deletedAfterWork = true
            return paths
        }
    }

    /// With History off a failed rebuild must be discarded as before.
    public var mayKeepFailedCopy: Bool { lock.withLock { !historyOff } }
    func disableFailedCopies() { lock.withLock { historyOff = true } }
    private var paths: [URL] = []
    private var pathSet: Set<URL> = []
    private let dispose: @Sendable ([URL]) -> Void

    public init() {
        dispose = { RecordingFileDisposer.shared.submit($0) }
    }

    /// Deterministic fault-injection seam; production uses the public init.
    init(dispose: @escaping @Sendable ([URL]) -> Void) {
        self.dispose = dispose
    }

    public var state: State { lock.withLock { current } }

    var registeredPaths: [URL] { lock.withLock { paths } }

    public func owns(_ url: URL) -> Bool {
        let name = url.nameThroughLinks
        return registeredPaths.contains { $0 == url || $0.nameThroughLinks == name }
    }

    func moved(from source: URL, to destination: URL) {
        let name = source.nameThroughLinks
        let deleted: Bool = lock.withLock {
            let known = paths.filter { $0 == source || $0.nameThroughLinks == name }
            guard !known.isEmpty else { return false }
            pathSet.subtract(known)
            paths.removeAll(where: known.contains)
            if pathSet.insert(destination).inserted { paths.append(destination) }
            return current == .deleteRequested
        }
        if deleted { dispose([destination]) }
    }

    /// Whether any file of this take holds enough sound to come back.
    var isOnDisk: Bool { registeredPaths.contains(where: TakeFile.holdsSpeech) }

    /// Register before the corresponding create/open/move begins.
    public func register(_ urls: [URL]) {
        let lateDelete: [URL] = lock.withLock {
            for url in urls where pathSet.insert(url).inserted {
                paths.append(url)
            }
            // Re-registration is intentional: a creator registers before I/O,
            // Escape may attempt deletion while the path does not exist, and
            // the cancellation-deaf create may then return. Its post-create
            // registration must schedule deletion again.
            guard current == .deleteRequested || deletedAfterWork else { return [] }
            var seen: Set<URL> = []
            return urls.filter { seen.insert($0).inserted }
        }
        if !lateDelete.isEmpty { dispose(lateDelete) }
    }

    /// Register rebuild paths only while this take has not been deleted.
    /// Shares `lock` with `markDeletedAfterWork()`, so either Delete all marks
    /// these paths or the rebuild stops before touching disk.
    @discardableResult
    public func registerForRebuild(_ urls: [URL]) -> Bool {
        lock.withLock {
            guard current != .deleteRequested, !deletedAfterWork else { return false }
            for url in urls where pathSet.insert(url).inserted {
                paths.append(url)
            }
            return true
        }
    }

    /// User cancellation wins over active/background recovery, but never over
    /// an already published Retry item (that item has its own explicit Delete).
    @discardableResult
    public func requestDelete() -> Bool {
        let result: (Bool, [URL]) = lock.withLock {
            guard current != .published else { return (false, []) }
            current = .deleteRequested
            return (true, paths)
        }
        if !result.1.isEmpty { dispose(result.1) }
        return result.0
    }

    /// A technical failure transfers ownership from the foreground UI to the
    /// recovery transaction. It is idempotent and cannot undo an Escape.
    @discardableResult
    public func keepInBackground() -> Bool {
        lock.withLock {
            switch current {
            case .active:
                current = .keepInBackground
                return true
            case .keepInBackground, .published:
                return true
            case .deleteRequested:
                return false
            }
        }
    }

    /// Commit the recovery item as user-visible. Once published, ordinary
    /// session cleanup may no longer reinterpret it as a cancellation.
    @discardableResult
    public func markPublished() -> Bool {
        lock.withLock {
            guard current != .deleteRequested else { return false }
            current = .published
            return true
        }
    }
}

/// The boundaries between pure dictation logic and the system.
///
/// Anything that requires AppKit, a microphone or other people's applications lives behind these
/// protocols. Thanks to them, the controller is tested with the usual `swift test`
/// in milliseconds and does not touch either the sound engine or other people's windows.

// MARK: - Audio capture

/// How a take's microphone is attached to the Mac.
///
/// The one fact about the device that explains a slow start: a Bluetooth
/// headset has to leave its music profile for its call profile before it
/// hears anything. Four cases and never a name, because a device's name is
/// often a person's ("Anna's AirPods").
public enum MicrophoneKind: String, Codable, Sendable {
    case builtIn
    case bluetooth
    case usb
    /// Anything else, and a device that would not say.
    case other
}

/// The microphone one take recorded through, as far as its timing cares.
public struct TakeMicrophone: Sendable, Equatable {
    public let kind: MicrophoneKind
    /// The rate the device itself delivered, in Hz, before the conversion to
    /// 16 kHz. A Bluetooth headset names its call profile here: 8, 16 or
    /// 24 kHz, where the built-in microphone gives 44.1 or 48.
    public let sampleRate: Double

    public init(kind: MicrophoneKind, sampleRate: Double) {
        self.kind = kind
        self.sampleRate = sampleRate
    }
}

/// One stopped recording, frozen at the microphone boundary.
///
/// The recognizer-ready PCM and both file milestones belong to this exact
/// recording. Keeping them together prevents a late completion from one
/// session from taking the buffer or closing the writer of the next one.
public struct CapturedRecording: Sendable {
    public let url: URL
    public let duration: TimeInterval
    public let samples: [Float]?
    /// How much of `samples` was already recognized while the take was running.
    ///
    /// Everything before this offset has left in a segment and has a transcript
    /// already; everything after it is the tail nobody has looked at yet. Zero
    /// means the take was not segmented and must be recognized whole, which is
    /// what every capture that does not segment reports.
    public let consumedSampleCount: Int
    /// Capture-start latency frozen with this exact recording.
    ///
    /// This is diagnostic data only. Keeping it in the artifact prevents a
    /// post-ASR actor hop from delaying insertion or accidentally reading the
    /// next session's metric.
    public let startupLatency: Duration?
    /// Total audio lost to skipped cycles and gaps while reopening the input.
    /// A capture that cannot measure this reports `nil`.
    public let lostAudio: Duration?
    /// Shorter gaps hold no word. The three microphones leave one of some 13 ms where they
    /// take over from the first.
    public static let shortestGapWithAWord: Duration = .milliseconds(50)
    /// Whether a word can be missing. Not where nothing was measured.
    public var mayMissAWord: Bool { lostAudio.map { $0 >= Self.shortestGapWithAWord } ?? false }
    /// Which kind of microphone recorded this take, and at what rate. `nil`
    /// from a capture that does not know its device.
    public let microphone: TakeMicrophone?
    public let disposition: RecordingDisposition
    /// Whether `samples` were joined from several microphones at key release, or
    /// joined better than while the take ran (`ThreeMicLookBack`). Their pauses
    /// are more silent than those of the sound that was followed meanwhile.
    public var isJoinedAtRelease = false
    /// Whether several microphones make up its sound, or a part of it. That is softer
    /// than one of them, so its loudness can't be held against what one of them heard.
    public var holdsSeveralMicrophones = false
    /// What the small network said of the whole take, where it aimed it (`OreKeeper`).
    public var aimSigns: AimSigns?
    /// The same of a take aimed piece by piece (`AimedPieces`), for each piece and where
    /// it lies. `aimSigns` has nothing then: no sign is true of all of it.
    public var pieceSigns: [(range: Range<Int>, signs: AimSigns)] = []
    /// What the first of all signs speaks for. The next piece may be somebody else's, and so may the one
    /// before it, which has none.
    public var firstPiece: [Float]? {
        guard let samples, let first = pieceSigns.first else { return samples }
        let range = first.range.clamped(to: samples.indices)
        return range.isEmpty ? nil : Array(samples[range])
    }
    /// One-shot in-memory enroller attached only to an unbroken, unpaused, quiet,
    /// non-whispered built-in three-microphone take so verified solo owner speech
    /// can update the stored numeric direction prior (~51 KB POD, zero audio saved).
    public var quietThreeMicDirection: ThreeMicQuietDirectionEnroller? = nil
    /// Raw 48 kHz three-microphone audio kept only in memory up to 30 s when
    /// the whisper owner rule is on. Never on disk; freed right after judging,
    /// on cancel, on "Delete all", or on "Delete my voice".
    public var rawThreeMic48k: WhisperOwnerRawAudio? = nil

    private let readableTask: Task<URL, Error>
    // Quit can follow the writer without retaining the samples or their recovery closure.
    let durableTask: Task<URL, Error>
    private let materializeRecovery: (@Sendable () async throws -> URL)?

    /// A capture whose file is already closed and durable. This is the
    /// compatibility path for file-only captures and test doubles.
    public init(
        url: URL,
        duration: TimeInterval,
        samples: [Float]? = nil,
        startupLatency: Duration? = nil,
        lostAudio: Duration? = nil,
        microphone: TakeMicrophone? = nil,
        disposition: RecordingDisposition = RecordingDisposition(),
        consumedSampleCount: Int = 0
    ) {
        disposition.register([url])
        let ready = Task<URL, Error> { url }
        self.init(
            url: url,
            duration: duration,
            samples: samples,
            startupLatency: startupLatency,
            lostAudio: lostAudio,
            microphone: microphone,
            disposition: disposition,
            readableTask: ready,
            durableTask: ready,
            materializeRecovery: nil,
            consumedSampleCount: consumedSampleCount
        )
    }

    /// A capture that can expose PCM before its recovery WAV reaches disk.
    ///
    /// `readableTask` completes after the payload and final WAV header can be
    /// opened by a decoder. `durableTask` additionally fsyncs and closes the
    /// file; it must never gate the ordinary in-memory dictation path.
    public init(
        url: URL,
        duration: TimeInterval,
        samples: [Float]?,
        startupLatency: Duration? = nil,
        lostAudio: Duration? = nil,
        microphone: TakeMicrophone? = nil,
        disposition: RecordingDisposition = RecordingDisposition(),
        readableTask: Task<URL, Error>,
        durableTask: Task<URL, Error>,
        materializeRecovery: (@Sendable () async throws -> URL)? = nil,
        consumedSampleCount: Int = 0
    ) {
        self.url = url
        self.duration = duration
        self.samples = samples
        self.consumedSampleCount = consumedSampleCount
        self.startupLatency = startupLatency
        self.lostAudio = lostAudio
        self.microphone = microphone
        self.disposition = disposition
        disposition.register([url])
        self.readableTask = readableTask
        self.durableTask = durableTask
        self.materializeRecovery = materializeRecovery
    }

    public func readableURL() async throws -> URL {
        try await readableTask.value
    }

    public func durableURL() async throws -> URL {
        try await durableTask.value
    }

    /// Rebuild a complete recovery WAV from the bounded in-memory PCM.
    ///
    /// This is lazy: successful dictations never write a second audio file.
    /// The capture implementation single-flights the work and bounds stuck
    /// storage globally, so retries cannot create an FD/task leak.
    public func materializedRecoveryURL() async throws -> URL? {
        guard let materializeRecovery else { return nil }
        return try await materializeRecovery()
    }
}

/// Events emitted by a live segmenter while a take is still recording.
public enum LiveSegmentEvent: Sendable {
    /// A permanent pause-bounded segment cut; advances `consumedSampleCount`.
    case commit([Float])
    /// A speculative end-of-speech snapshot covering
    /// `[baseOffset ..< baseOffset + samples.count]` while the key is still
    /// held. Does not advance `consumedSampleCount`; cancelled if speech resumes.
    case startSpeculative(samples: [Float], baseOffset: Int)
    /// Speech resumed while a speculative decode was active; abort it immediately.
    case cancelSpeculative
    /// The last seconds of speech that has not paused, for whoever shows the
    /// words of a running take (`LiveWords`). It says nothing about the take.
    case look(samples: [Float], baseOffset: Int)
    /// Speech went on so long without a pause that a stretch of it ended for
    /// the second recognizer alone (`EarlyReadings`). It says nothing about the
    /// take either, and does not advance `consumedSampleCount`.
    case unbroken(samples: [Float], baseOffset: Int)
    /// The microphones of the take are joined on its way (`AimedPieces`), and a long
    /// take will end as this sound and not as the one that comes in. Every stretch
    /// follows the one before. For whoever reads ahead (`EarlyEnglish`).
    case joined(samples: [Float], baseOffset: Int)
    /// A permanent overlapped piece committed when unbroken-speech streaming is
    /// enabled (`OverlappedStreamPolicy`). `samples` holds `overlap + coreCount`
    /// floats covering `[baseOffset - overlap ..< baseOffset + coreCount)`;
    /// advances `consumedSampleCount` by `coreCount`. `endedUnbroken` is `true`
    /// when the right edge landed at a loudness valley rather than true silence.
    /// Never emitted when the overlapped-streaming switch is off.
    case commitOverlapped(samples: [Float], baseOffset: Int, coreCount: Int, overlap: Int, endedUnbroken: Bool)
}

/// Callbacks and segmentation options bound to one dictation at capture
/// admission. Passing them together with `startRecording` ensures a new take
/// never mutates an older active take's callbacks, and every event carries the
/// session ID that emitted it so foreign events are refused.
public struct CaptureCallbacks: Sendable {
    public let liveSegmentSink: (@Sendable (DictationSessionID, LiveSegmentEvent) -> Void)?
    public let liveAudioSink: (@Sendable (DictationSessionID, [Float]) -> Void)?
    public let liveLooks: LiveLooks.Parameters?
    public let endsUnbrokenSpeech: Bool
    public let streamsUnbrokenSpeech: Bool
    /// How long a take is before its unbroken speech is cut, in samples.
    public let streamsFrom: Int

    public init(
        liveSegmentSink: (@Sendable (DictationSessionID, LiveSegmentEvent) -> Void)? = nil,
        liveAudioSink: (@Sendable (DictationSessionID, [Float]) -> Void)? = nil,
        liveLooks: LiveLooks.Parameters? = nil,
        endsUnbrokenSpeech: Bool = false,
        streamsUnbrokenSpeech: Bool = false,
        streamsFrom: Int = OverlappedStreamPolicy.begins
    ) {
        self.liveSegmentSink = liveSegmentSink
        self.liveAudioSink = liveAudioSink
        self.liveLooks = liveLooks
        self.endsUnbrokenSpeech = endsUnbrokenSpeech
        self.streamsUnbrokenSpeech = streamsUnbrokenSpeech
        self.streamsFrom = streamsFrom
    }
}

/// Outcome of waiting for one dictation's first committed hardware audio frame.
public enum FirstFrameArrival: Sendable, Equatable {
    /// The first frame arrived, with its monotonic host-clock timestamp in
    /// `LipMonotonicClock` seconds (or `nil` for synthetic test captures).
    case arrived(hostTimeSeconds: Double?)
    /// The session ended, failed, or was superseded before any frame arrived.
    case ended
}

/// Record from a microphone to a file.
public protocol AudioCapturing: Sendable {
    /// Ask for finished pieces of the take as it runs, so the engine can start
    /// before the person stops talking.
    ///
    /// Optional, and its default is the behaviour every existing capture
    /// already has: no sink, no segments, the take recognized whole at the end.
    /// A capture that cannot segment does not have to pretend it can.
    func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) async

    /// Ask for both permanent segment cuts and speculative end-of-speech
    /// snapshots while recording runs. Optional; defaults to forwarding only
    /// `.commit` events through `setSegmentSink(_:)`.
    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async

    /// Ask for each ordered, lossless 16 kHz mono PCM frame as it is committed
    /// while the key is held (for incremental mel feature extraction).
    func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) async

    /// When to offer `.look` events in the takes from here on. Nil, which is
    /// the default, offers none and copies nothing.
    func setLiveLooks(_ looks: LiveLooks.Parameters?) async

    /// Change `.look` delivery for one already-running session (for
    /// peek-on-hover live words). Takes effect in call order without hopping
    /// across an actor.
    func setLiveLooks(_ looks: LiveLooks.Parameters?, for session: DictationSessionID)

    /// Whether to offer `.unbroken` events in the takes from here on. Off by
    /// default: a capture that offers none leaves the second recognizer the
    /// pieces between pauses.
    func setEndsUnbrokenSpeech(_ ends: Bool) async

    /// Whether to cut unbroken noisy speech in overlapped valley pieces for the
    /// primary recognizer (`OverlappedStreamPolicy`). Off by default.
    func setStreamsUnbrokenSpeech(_ enabled: Bool) async

    /// Keep what is heard from now on out of the running take, or let it in
    /// again. Takes effect at once. `false` means this capture cannot pause, and
    /// nothing may then tell the person that it did.
    func setPaused(_ paused: Bool) -> Bool

    /// Approximate committed sample count so far in the running take (for
    /// aligning camera pictures across omitted hands-free pauses). Defaults to 0.
    var recordedSampleCount: Int { get }

    /// Synthetic silence seam samples inserted when pausing (`6_400` = 400 ms).
    var pauseSeamSamples: Int { get }

    /// The key of a take is up, or the take is over in another way. `true`: its microphone
    /// hasn't begun to listen, and now never will, so nothing of what is said after the key
    /// can get into the take. Answers at once, whatever the microphone waits for.
    func callOffStart(of session: DictationSessionID) -> Bool

    /// Start recording. Returns the address of the file it goes to.
    ///
    /// The implementation must begin device startup promptly without blocking
    /// the controller's executor. Any delay before startup can clip the first
    /// word; a native startup that stalls must remain independently containable.
    func startRecording() async throws -> URL

    /// Start a recording owned by the controller session.
    ///
    /// Unlike a URL, the identity exists before the asynchronous device start
    /// begins, so cancellation during `.preparing` can never become an
    /// unscoped abort of a later recording.
    func startRecording(session: DictationSessionID) async throws -> URL

    /// Start with the session's file disposition already installed. Production
    /// capture registers raw/partial/final paths on it before any storage I/O.
    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition
    ) async throws -> URL

    /// Start with the session's file disposition and live callbacks bound
    /// atomically at admission so a new take can never rebind a previous take's
    /// still-draining segment or audio attachments.
    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks
    ) async throws -> URL

    /// Wait for the first actually recorded frame of sound.
    ///
    /// `startRecording` is returned at engine startup, not at first
    /// heard sound: between these moments about a tenth passes
    /// seconds (0.13–0.14 s on M4 Pro, `docs/benchmarks.md`). Man,
    /// a person who begins to speak at the sound signal loses the first word in it -
    /// so the signal waits for this method.
    ///
    /// `true` - the frame has arrived. `false` - there is no more recording: the device is silent and
    /// the session is already closed. Promise “speak” where nothing is written,
    /// this is not possible, so there will be no signal for `false`.
    func waitForFirstFrame() async -> Bool

    /// Host-clock monotonic timestamp (in `LipMonotonicClock` seconds) of audio
    /// sample 0 from the first captured hardware buffer (`AVAudioTime.hostTime`),
    /// or `nil` when unavailable (e.g. synthetic audio test doubles).
    func firstFrameHostTimeSeconds() async -> Double?

    /// Wait for the first actually recorded frame belonging to `session` and
    /// return its host-clock timestamp atomically. Queries for `session` never
    /// observe a prior take's stale clock, and an early query before `session`
    /// enters capture waits for `session` rather than returning `.ended`.
    func firstFrame(for session: DictationSessionID) async -> FirstFrameArrival

    /// Wait until the microphone really hears the room (`MicrophoneWake`).
    ///
    /// A microphone that has just started may give near silence for a fifth of
    /// a second. Only what the person sees waits for this: the recording, its
    /// stop and its cancellation never do.
    ///
    /// `true` - it hears. `false` - the recording ended first.
    func waitUntilAwake() async -> Bool

    /// Stop recording and append the file to disk.
    ///
    /// Returns the address of the finished file and the duration of the recorded file.
    func stopRecording() async throws -> (url: URL, duration: TimeInterval)

    /// Stop input and atomically move this recording's recognizer-ready PCM
    /// and file finalization milestones to the caller.
    ///
    /// Production capture overrides this so recognition can begin before WAV
    /// fsync. File-only implementations inherit the closed-file adapter below.
    func freezeRecording() async throws -> CapturedRecording

    /// Stop only the recording that returned `expectedURL`.
    ///
    /// A stale controller continuation can resume after Escape and after a new
    /// microphone session has started. Production capture must reject that old
    /// request rather than freezing the new session.
    func freezeRecording(expectedURL: URL) async throws -> CapturedRecording

    /// Session- and URL-scoped stop used by the live controller.
    func freezeRecording(
        session: DictationSessionID,
        expectedURL: URL
    ) async throws -> CapturedRecording

    /// Move the just-finished 16 kHz mono Float32 recording out of capture memory.
    ///
    /// A capture that can provide this lets recognition begin from the exact PCM
    /// that was written instead of opening the finished Int16 WAV and converting
    /// the whole recording back to Float32. The WAV remains the durable recovery
    /// copy. Returning `nil` keeps file-only captures and test doubles compatible.
    func takeBufferedSamples() async -> [Float]?

    /// Abort recording and delete file - the user canceled the dictation.
    func abortRecording() async

    /// Abort only the recording that returned `expectedURL` from
    /// `startRecording()`.
    ///
    /// A timed-out finalizer may finish after the next session has already
    /// begun. Session-aware capture implementations use this identity to make
    /// a stale cancellation harmless instead of stopping the new microphone.
    func abortRecording(expectedURL: URL?) async

    /// Abort only work owned by this controller session. `expectedURL == nil`
    /// means that this session has not returned its path yet; it is never a
    /// wildcard for the currently active microphone.
    func abortRecording(session: DictationSessionID, expectedURL: URL?) async

    /// Fence microphone/device work for a failed or timed-out session while
    /// preserving any raw take for technical recovery. Unlike `abort`, this
    /// operation must never unlink `expectedURL` when no active context exists.
    func containRecording(session: DictationSessionID, expectedURL: URL?) async

    /// A detached capture may still own the only samples after containment returns.
    var hasPendingPreservation: Bool { get }

    /// How long the microphone was raised before the first frame. `nil` - not measured.
    func startupLatency() async -> Duration?
}

extension AudioCapturing {
    public var hasPendingPreservation: Bool { false }
    public func setPaused(_ paused: Bool) -> Bool { false }
    public func callOffStart(of session: DictationSessionID) -> Bool { false }
    public var recordedSampleCount: Int { 0 }
    public var pauseSeamSamples: Int { 6_400 }

    /// Not segmenting is a complete implementation of this protocol.
    ///
    /// Every test double and every capture that predates streaming gets this,
    /// and gets exactly the behaviour it had: the controller receives no
    /// segments and recognizes the take whole.
    public func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) async {}

    public func setLiveLooks(_ looks: LiveLooks.Parameters?) async {}

    public func setLiveLooks(_ looks: LiveLooks.Parameters?, for session: DictationSessionID) {}

    public func setEndsUnbrokenSpeech(_ ends: Bool) async {}

    public func setStreamsUnbrokenSpeech(_ enabled: Bool) async {}

    public func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
        await setSegmentSink(sink.map { eventSink in
            { @Sendable samples in eventSink(.commit(samples)) }
        })
    }

    public func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) async {}

    /// Compatibility for capture doubles whose calls cannot overlap sessions.
    public func startRecording(session: DictationSessionID) async throws -> URL {
        try await startRecording()
    }

    public func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition
    ) async throws -> URL {
        let url = try await startRecording(session: session)
        disposition.register([url])
        return url
    }

    /// Compatibility fallback for capture doubles that do not override atomic
    /// callback admission. Production `MicrophoneCapture` binds callbacks inside
    /// `startRecording` without touching any prior recording context.
    public func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks
    ) async throws -> URL {
        await setLiveSegmentSink(callbacks.liveSegmentSink.map { sink in
            { @Sendable event in sink(session, event) }
        })
        await setLiveAudioSink(callbacks.liveAudioSink.map { sink in
            { @Sendable samples in sink(session, samples) }
        })
        await setLiveLooks(callbacks.liveLooks)
        await setEndsUnbrokenSpeech(callbacks.endsUnbrokenSpeech)
        await setStreamsUnbrokenSpeech(callbacks.streamsUnbrokenSpeech)
        return try await startRecording(session: session, disposition: disposition)
    }

    /// False tacklers in tests give up frames immediately - they have nothing to wait for.
    /// The default implementation is needed both for this and for adding a wait
    /// did not require touching each implementation at once.
    public func waitForFirstFrame() async -> Bool { true }

    public func firstFrameHostTimeSeconds() async -> Double? { nil }

    public func firstFrame(for session: DictationSessionID) async -> FirstFrameArrival {
        guard await waitForFirstFrame() else { return .ended }
        return .arrived(hostTimeSeconds: await firstFrameHostTimeSeconds())
    }

    /// A capture that does not measure its microphone takes it at its word.
    public func waitUntilAwake() async -> Bool { true }

    /// `nil`, not zero: an edge that cannot measure heating has no
    /// the right to look instant.
    public func startupLatency() async -> Duration? { nil }

    /// File-only captures remain valid; the controller falls back to the WAV.
    public func takeBufferedSamples() async -> [Float]? { nil }

    /// Compatibility for captures without per-session cancellation. The
    /// production microphone overrides this method.
    public func abortRecording(expectedURL: URL?) async {
        await abortRecording()
    }

    /// Compatibility for captures that only know how to return a closed WAV.
    public func freezeRecording() async throws -> CapturedRecording {
        let recording = try await stopRecording()
        return CapturedRecording(
            url: recording.url,
            duration: recording.duration,
            samples: await takeBufferedSamples(),
            startupLatency: await startupLatency()
        )
    }

    /// Compatibility for capture doubles that cannot overlap sessions. The
    /// production microphone validates the URL before detaching its context.
    public func freezeRecording(expectedURL: URL) async throws -> CapturedRecording {
        try await freezeRecording()
    }

    /// Compatibility for capture doubles whose calls cannot overlap sessions.
    public func freezeRecording(
        session: DictationSessionID,
        expectedURL: URL
    ) async throws -> CapturedRecording {
        try await freezeRecording(expectedURL: expectedURL)
    }

    /// Compatibility for capture doubles whose calls cannot overlap sessions.
    public func abortRecording(session: DictationSessionID, expectedURL: URL?) async {
        await abortRecording(expectedURL: expectedURL)
    }

    /// Compatibility captures stop through their ordinary non-destructive
    /// freeze. Production overrides this with a generation-fenced fast path.
    public func containRecording(session: DictationSessionID, expectedURL: URL?) async {
        if let expectedURL {
            _ = try? await freezeRecording(session: session, expectedURL: expectedURL)
        } else {
            _ = try? await freezeRecording()
        }
    }
}

public enum AudioCaptureError: Error, Sendable, Equatable {
    case microphonePermissionDenied
    case engineUnavailable(String)
    case unsupportedAudioFormat(String)
    case diskFull
    case writeFailed(String)
    case notRecording
    /// The microphone disappeared or changed its format under a running take.
    /// Carries no detail on purpose: the application shows its own localized
    /// sentence and keeps the take, exactly as for an engine route change.
    case deviceDisconnected
    /// The Mac was too busy to take in every piece of the sound, so the take has
    /// a hole. The microphone is still there. What was heard is kept.
    case soundLost
    /// The microphone stopped delivering audio (callbacks stalled or delivered
    /// only digital zeros continuously, e.g. a Bluetooth headset whose call
    /// link dropped or stayed attached to another device).
    case noAudioArriving
}

// MARK: - Insert text

/// Where to insert and how.
public protocol TextInserting: Sendable {
    /// Insert text where the cursor was when dictation began.
    func insert(_ text: String, into target: TargetApplication?) async throws

    /// Press Return - if the user finished the phrase with the command “send”.
    func pressReturn() async throws

    /// Send Return to the same application captured for this dictation. The
    /// default keeps old/test inserters source-compatible; production presses
    /// it where the paste went, and only while that application is in front.
    func pressReturn(into target: TargetApplication?) async throws

    /// The words are in their window, and Return with them if it was asked
    /// for. A person who was looking at another window gets it back.
    func goBack(to lookedAt: TargetApplication, from target: TargetApplication?) async

    /// Take back what was just put in: the target's own Undo, in the same field, and only as
    /// long as nothing has been typed there since `writtenAt`.
    func takeBack(from target: TargetApplication?, writtenAt: ContinuousClock.Instant) async throws

    /// Whether somebody has typed since, and Undo would take that instead.
    func hasTyped(since writtenAt: ContinuousClock.Instant) -> Bool

    /// The application that was active at the time the hotkey was pressed.
    ///
    /// Filmed at the beginning of the session, and not at the end: while recognition is in progress, focus
    /// could leave, and the text should go where it was dictated.
    func frontmostApplication() -> TargetApplication?

    /// Insert and tell when exactly the text went into someone else’s window.
    ///
    /// A separate method is needed because `insert` returns only after the
    /// target has read the paste and the clipboard is back: from the outside the
    /// moment of insertion cannot be caught, from the inside - trivial.
    func insertReportingMarks(
        _ text: String,
        into target: TargetApplication?
    ) async throws -> InsertionMarks

    /// The person pressed the dictation key while the insertion waits for the
    /// target to read the paste. Nothing has appeared, so they are trying
    /// again: stop waiting as soon as a real application would have read. A
    /// paste nobody read by then throws `pasteNotRead`, so it is said out loud.
    func endTheReadWait()

    /// Somebody who has just clicked may be in another window than the system
    /// says. Wait until it has caught up: nothing at all without a click.
    func waitOutAClick() async

    /// How much longer than a paste this insertion may take. A paste is one
    /// press whatever its length; where a text has to be typed, every letter
    /// takes its time, and a long one must not be cut off as stuck.
    func extraTime(for text: String, into target: TargetApplication?) -> Duration
}

extension TextInserting {
    public func extraTime(for text: String, into target: TargetApplication?) -> Duration { .zero }

    public func pressReturn(into target: TargetApplication?) async throws {
        try await pressReturn()
    }

    public func goBack(to lookedAt: TargetApplication, from target: TargetApplication?) async {}

    public func waitOutAClick() async {}

    public func takeBack(from target: TargetApplication?, writtenAt: ContinuousClock.Instant) async throws {
        throw TextInsertionError.targetUnavailable
    }

    public func hasTyped(since writtenAt: ContinuousClock.Instant) -> Bool { false }

    /// Inserters that do not wait for a read have nothing to end.
    public func endTheReadWait() {}

    /// The default is a normal insert without marks. False inserters in
    /// tests do not measure anything and should not pretend to measure anything.
    public func insertReportingMarks(
        _ text: String,
        into target: TargetApplication?
    ) async throws -> InsertionMarks {
        try await insert(text, into: target)
        return InsertionMarks()
    }
}

/// Recipient application.
public struct TargetApplication: Sendable, Equatable {
    public let bundleIdentifier: String?
    public let processIdentifier: Int32
    public let localizedName: String?

    /// Optional live check for destinations with a more precise identity.
    /// This callback is per take. It does not change application equality.
    public var hasOriginalFocus: (@Sendable () async -> Bool)?
    /// Brings the window of that place forward, in an application that is in
    /// front with another one. `hasOriginalFocus` says whether the keyboard
    /// came back with it.
    public var raiseWindow: (@Sendable () async -> Void)?
    /// The place the person really was in at the press, if the system said so
    /// only after it. The press reads what the system has told so far, and
    /// that is a moment behind somebody who has just changed applications.
    public var reportedLate: (@Sendable () -> TargetApplication?)?
    /// Not a window but somebody who asked, and takes the words themselves. Nothing is pasted then.
    public var takesWords: (@Sendable (String) async throws -> Void)?

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.processIdentifier == rhs.processIdentifier &&
            lhs.bundleIdentifier == rhs.bundleIdentifier &&
            lhs.localizedName == rhs.localizedName
    }

    public init(bundleIdentifier: String?, processIdentifier: Int32, localizedName: String?) {
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
        self.localizedName = localizedName
    }
}

public enum TextInsertionError: Error, Sendable, Equatable {
    case accessibilityPermissionDenied
    /// ⌘V was sent, nobody read the clipboard within the limit, and typing is
    /// protected: a password field, a terminal with keyboard protection, or
    /// an app that left secure input on. The paste is always tried first;
    /// this is what an unread one is called while protection is on, so that
    /// the app can offer a copy for the person's own ⌘V.
    case secureInputActive
    case clipboardWriteFailed
    /// Before Paste the clipboard could not be returned; no text inserted.
    case clipboardRestoreFailed
    /// ⌘V was sent, but no application read the clipboard within the limit,
    /// so nothing was pasted.
    case pasteNotRead
    /// The user did not release the modifiers, and the press would turn into someone else's combination.
    case modifiersStillHeld
    case targetUnavailable
    /// The active application has changed since the dictation target was captured.
    case targetChanged
    /// A prior system event is still inside a cancellation-deaf paste edge.
    /// Starting another clipboard transaction could make that late event paste
    /// the new dictation or the user's restored clipboard into the old target.
    case insertionInProgress
}

// MARK: - Feedback

/// Dictation status indicator.
public protocol OverlayPresenting: Sendable {
    /// Show status. Called on every transition.
    func present(_ state: DictationState, elapsed: TimeInterval) async

    /// Remove the indicator.
    func dismiss() async

    /// Show a message that cannot be skipped - for example, that text
    /// failed to insert and it remained available in memory via Copy/Retry.
    func presentNotice(_ notice: DictationNotice) async

    /// Session-scoped variants reject stale UI commands after a later
    /// dictation has begun. Implementations with real mutable UI should
    /// override these; simple test doubles may use the compatibility defaults.
    func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID
    ) async
    func dismiss(session: DictationSessionID) async
    func presentNotice(_ notice: DictationNotice, session: DictationSessionID) async

    /// Publish the newest command before it is queued. Real UI uses this
    /// synchronous fence to reject an older in-flight command at its eventual
    /// mutation point, including commands from a previous controller instance.
    func advance(to session: DictationSessionID, revision: UInt64)
    func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID,
        revision: UInt64
    ) async
    func dismiss(session: DictationSessionID, revision: UInt64) async
    func presentNotice(
        _ notice: DictationNotice,
        session: DictationSessionID,
        revision: UInt64
    ) async
}

extension OverlayPresenting {
    public func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID
    ) async {
        await present(state, elapsed: elapsed)
    }

    public func dismiss(session: DictationSessionID) async {
        await dismiss()
    }

    public func presentNotice(_ notice: DictationNotice, session: DictationSessionID) async {
        await presentNotice(notice)
    }

    public func advance(to session: DictationSessionID, revision: UInt64) {}

    public func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID,
        revision: UInt64
    ) async {
        await present(state, elapsed: elapsed, session: session)
    }

    public func dismiss(session: DictationSessionID, revision: UInt64) async {
        await dismiss(session: session)
    }

    public func presentNotice(
        _ notice: DictationNotice,
        session: DictationSessionID,
        revision: UInt64
    ) async {
        await presentNotice(notice, session: session)
    }
}

/// Message to the user.
public struct DictationNotice: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case info
        case warning
        case failure
    }

    public var kind: Kind
    /// What it is about. It decides whether and how the small window shows it.
    public var topic: NoticeTopic
    /// Empty where nobody reads it.
    public var message: String
    /// Recognized text that could not be inserted. Process memory only.
    public let recoverableText: String?
    /// Local WAV saved after a technical failure.
    public let recoveryAudio: URL?
    /// Whether the words failed to land where the person expected them.
    ///
    /// This — not the kind — decides the attention sound. "The text was
    /// inserted, but pressing Return failed" is a warning whose words DID
    /// land; "nothing was recognized" is mere info whose words did NOT.
    /// A person watching their editor needs the ear only for the second.
    public let wordsDidNotLand: Bool
    /// Why a failure happened, for the local journal. The message is for the
    /// person and never reaches the journal; this case name is all it keeps.
    public var reason: DictationFailureReason?
    /// Why a paste did not land, when that is known. The interface reads it to
    /// offer the action that works now: copy while typing is protected, paste
    /// once focus is in a field. `nil` for every other notice.
    public let insertionFailure: TextInsertionError?
    /// The words weren't typed on purpose: `OtherVoice` / `DraftHoldRule`. They are in History.
    public let isOtherVoice: Bool
    /// Why they were left out, when known.
    public let holdReason: DraftHoldReason?
    /// A later take was being said already when this one ended.
    public var isOfEarlierTake = false

    /// The microphone stood so low that nobody could be heard.
    public var offersLouderMicrophone: Bool { topic == .tooQuiet }

    public init(
        kind: Kind,
        topic: NoticeTopic = .other,
        message: String = "",
        recoverableText: String? = nil,
        recoveryAudio: URL? = nil,
        wordsDidNotLand: Bool? = nil,
        reason: DictationFailureReason? = nil,
        insertionFailure: TextInsertionError? = nil,
        isOtherVoice: Bool = false,
        holdReason: DraftHoldReason? = nil
    ) {
        self.kind = kind
        self.topic = topic
        self.message = message
        self.recoverableText = recoverableText
        self.recoveryAudio = recoveryAudio
        // Failures lose the words by definition; anything else says so
        // explicitly at the site that knows.
        self.wordsDidNotLand = wordsDidNotLand ?? (kind == .failure)
        self.reason = reason
        self.insertionFailure = insertionFailure
        self.isOtherVoice = isOtherVoice || holdReason != nil
        self.holdReason = holdReason
    }

    static func microphoneGap(_ lostAudio: Duration?) -> DictationNotice? {
        guard let lostAudio else { return nil }
        let seconds = (lostAudio + .milliseconds(500)).components.seconds
        guard seconds > 0 else { return nil }
        return DictationNotice(
            kind: .info,
            topic: .cutOut,
            message: L10n.tr("The microphone cut out for %@ s. Check the text.", String(seconds)),
            wordsDidNotLand: false
        )
    }
}

/// Why a failure notice was shown.
///
/// An allowlist: the journal stores the case name, never the message, which
/// can carry an error description, a path or dictated words. The first group
/// are takes the controller gave up on; the rest are everything else the app
/// reports as a failure.
public enum DictationFailureReason: String, Codable, Sendable {
    case microphoneStartTimedOut, silentInput, captureFailed, captureInterrupted, recordingInterrupted
    case stopTimedOut, recordingFinishTimedOut, modelNotReady, transcriptionStalled, recognitionFailed

    case modelLoad
    case accessibilityRevoked, microphoneRevoked, accessibilityRepair, relaunch
    case recordingStart, recordingPause, recordingResume, recordingFiling, recordingFailed
    case retranscription, clipboard, export, fileOperation, storage, dictionary
    case recordingImport

    /// A paste that did not land, by kind. "It did not paste" is the report
    /// people send, and the journal could not say which of these it was.
    case pasteUnread, pasteUnreadWhileTypingProtected, pasteTargetChanged, pasteTargetGone
    case pasteBehindAnotherPaste, pasteModifiersHeld, pasteWithoutAccessibility
    case pasteClipboardFailed, pasteFailed
}

extension TextInsertionError {
    /// The journal's name for this failure.
    public var failureReason: DictationFailureReason {
        switch self {
        case .pasteNotRead: .pasteUnread
        case .secureInputActive: .pasteUnreadWhileTypingProtected
        case .targetChanged: .pasteTargetChanged
        case .targetUnavailable: .pasteTargetGone
        case .insertionInProgress: .pasteBehindAnotherPaste
        case .modifiersStillHeld: .pasteModifiersHeld
        case .accessibilityPermissionDenied: .pasteWithoutAccessibility
        case .clipboardWriteFailed, .clipboardRestoreFailed: .pasteClipboardFailed
        }
    }
}

/// The one sound the product has: "look at the panel".
///
/// Not a start chime and not a stop chime. A working dictation already shows
/// itself — the panel while recording, the text at the cursor when it lands —
/// and a sound on every session teaches the ear to ignore sounds. This one
/// plays only when the app has something to say: the words did not reach the
/// field, nothing was recognized, something failed. Silence means it worked.
///
/// One exception, and it is not a second sound for anyone who sees the
/// screen: with VoiceOver on, the microphone opening plays a short tone
/// (`AccessibilityAnnouncing.playCue` in the app). It replaces the spoken
/// "Recording." those users used to hear, which the microphone then
/// transcribed into every dictation.
public protocol Sounding: Sendable {
    func playAttention() async
    /// Fence delayed sound work to the newest dictation generation.
    func advance(to session: DictationSessionID)
    func playAttention(session: DictationSessionID) async
}

extension Sounding {
    public func advance(to session: DictationSessionID) {}

    public func playAttention(session: DictationSessionID) async {
        await playAttention()
    }
}
