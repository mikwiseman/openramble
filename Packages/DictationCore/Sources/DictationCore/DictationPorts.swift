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

    private let lock = NSLock()
    private var current: State = .active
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
            guard current == .deleteRequested else { return [] }
            var seen: Set<URL> = []
            return urls.filter { seen.insert($0).inserted }
        }
        if !lateDelete.isEmpty { dispose(lateDelete) }
    }

    /// Capture and a recovery scan can spell the parent folder differently
    /// (for example /var and /private/var). Only the parent needs to exist.
    public func owns(_ url: URL) -> Bool { !matchingPaths(url).isEmpty }

    private func matchingPaths(_ url: URL) -> [URL] {
        let candidates = lock.withLock { paths.filter { $0.lastPathComponent == url.lastPathComponent } }
        return candidates.filter { path in
            path == url || path.deletingLastPathComponent().resolvingSymlinksInPath().path
                == url.deletingLastPathComponent().resolvingSymlinksInPath().path
        }
    }

    func moved(from source: URL, to destination: URL) {
        let old = Set(matchingPaths(source))
        let deleted = lock.withLock {
            guard !pathSet.isDisjoint(with: old) else { return false }
            // A later take may use the old name. Transfer ownership, leaving
            // no interval in which a concurrent deletion can miss both names.
            pathSet.subtract(old)
            paths.removeAll(where: old.contains)
            if pathSet.insert(destination).inserted { paths.append(destination) }
            return current == .deleteRequested
        }
        if deleted { dispose([destination]) }
    }

    /// Read file sizes off the main actor, including a rebuild that only
    /// missed its rename. Never ask the filesystem while holding the lock.
    func hasRecoverableAudio() -> Bool {
        let files = lock.withLock { paths }
        return files.contains(where: TakeFile.holdsSpeech)
    }

    private func pathsToDelete() -> [URL]? {
        lock.withLock {
            guard current != .published else { return nil }
            current = .deleteRequested
            return paths
        }
    }

    /// Quit must wait for a retired recording's durable deletion intent.
    func retire() -> RecordingDeletionIntentReceipt? {
        guard let paths = pathsToDelete() else { return nil }
        return RecordingFileDisposer.shared.submitAcknowledged(paths)
    }

    /// User cancellation wins over active/background recovery, but never over
    /// an already published Retry item (that item has its own explicit Delete).
    @discardableResult
    public func requestDelete() -> Bool {
        guard let paths = pathsToDelete() else { return false }
        if !paths.isEmpty { dispose(paths) }
        return true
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
    /// Audio the device produced and the capture never received: cycles it
    /// skipped because the thread reading it was late. `nil` from a capture
    /// that cannot tell; zero is a measurement.
    public let lostAudio: Duration?
    /// Which kind of microphone recorded this take, and at what rate. `nil`
    /// from a capture that does not know its device.
    public let microphone: TakeMicrophone?
    public let disposition: RecordingDisposition

    private let readableTask: Task<URL, Error>
    // Quit follows this writer without retaining a take’s samples.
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

    /// When to offer `.look` events in the takes from here on. Nil, which is
    /// the default, offers none and copies nothing.
    func setLiveLooks(_ looks: LiveLooks.Parameters?) async

    /// Keep what is heard from now on out of the running take, or let it in
    /// again. Takes effect at once. `false` means this capture cannot pause, and
    /// nothing may then tell the person that it did.
    func setPaused(_ paused: Bool) -> Bool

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

    /// Admit the stream and its callbacks together. An earlier session
    /// can still be unwinding when this one asks for the microphone.
    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        liveSink: (@Sendable (LiveSegmentEvent) -> Void)?,
        looks: LiveLooks.Parameters?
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

    /// How long the microphone was raised before the first frame. `nil` - not measured.
    func startupLatency() async -> Duration?
}

extension AudioCapturing {
    public func setPaused(_ paused: Bool) -> Bool { false }

    /// Not segmenting is a complete implementation of this protocol.
    ///
    /// Every test double and every capture that predates streaming gets this,
    /// and gets exactly the behaviour it had: the controller receives no
    /// segments and recognizes the take whole.
    public func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) async {}

    public func setLiveLooks(_ looks: LiveLooks.Parameters?) async {}

    public func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
        await setSegmentSink(sink.map { eventSink in
            { @Sendable samples in eventSink(.commit(samples)) }
        })
    }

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

    /// Compatibility for captures with no overlapping streams.
    public func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        liveSink: (@Sendable (LiveSegmentEvent) -> Void)?,
        looks: LiveLooks.Parameters?
    ) async throws -> URL {
        await setLiveSegmentSink(liveSink)
        await setLiveLooks(looks)
        return try await startRecording(session: session, disposition: disposition)
    }

    /// False tacklers in tests give up frames immediately - they have nothing to wait for.
    /// The default implementation is needed both for this and for adding a wait
    /// did not require touching each implementation at once.
    public func waitForFirstFrame() async -> Bool { true }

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
    /// A late report can name a candidate without proving it owned the key.
    public var requiresExplicitPaste: (@Sendable () -> Bool)?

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

    public let kind: Kind
    public let message: String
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
    public let reason: DictationFailureReason?
    /// Why a paste did not land, when that is known. The interface reads it to
    /// offer the action that works now: copy while typing is protected, paste
    /// once focus is in a field. `nil` for every other notice.
    public let insertionFailure: TextInsertionError?

    public init(
        kind: Kind,
        message: String,
        recoverableText: String? = nil,
        recoveryAudio: URL? = nil,
        wordsDidNotLand: Bool? = nil,
        reason: DictationFailureReason? = nil,
        insertionFailure: TextInsertionError? = nil
    ) {
        self.kind = kind
        self.message = message
        self.recoverableText = recoverableText
        self.recoveryAudio = recoveryAudio
        // Failures lose the words by definition; anything else says so
        // explicitly at the site that knows.
        self.wordsDidNotLand = wordsDidNotLand ?? (kind == .failure)
        self.reason = reason
        self.insertionFailure = insertionFailure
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

extension DictationError {
    /// The journal's name for this failure.
    var failureReason: DictationFailureReason {
        switch self {
        case .capture: .captureFailed
        case .recognition: .recognitionFailed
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
