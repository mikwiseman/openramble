import Foundation

/// What to do with recognized text if it was not possible to insert it.
public struct RecoveredDictation: Sendable, Equatable {
    public let text: String
}

private enum DictationOverlayCommand: Sendable {
    case present(DictationState, TimeInterval, DictationSessionID, UInt64)
    case notice(DictationNotice, DictationSessionID, UInt64)
    case dismiss(DictationSessionID, UInt64)

    var session: DictationSessionID {
        switch self {
        case let .present(_, _, session, _), let .notice(_, session, _), let .dismiss(session, _):
            return session
        }
    }

    var revision: UInt64 {
        switch self {
        case let .present(_, _, _, revision), let .notice(_, _, revision), let .dismiss(_, revision):
            return revision
        }
    }

    var isNotice: Bool {
        if case .notice = self { return true }
        return false
    }
}

/// One in-flight UI call plus at most one notice and one latest state command.
///
/// If the window server wedges, dictation keeps moving and repeated sessions
/// cannot accumulate an unbounded number of tasks. A newer session replaces
/// every queued command from an older one. Within a session a notice is kept
/// ahead of the later dismiss so failures remain visible.
private final class DictationOverlayDispatcher: @unchecked Sendable {
    private let overlay: any OverlayPresenting
    private let lock = NSLock()
    private var latestSession: DictationSessionID?
    private var pendingNotice: DictationOverlayCommand?
    private var pendingState: DictationOverlayCommand?
    private var isRunning = false

    init(overlay: any OverlayPresenting) {
        self.overlay = overlay
    }

    func submit(_ command: DictationOverlayCommand) {
        var shouldLaunch = false
        lock.lock()
        if let latestSession, command.session < latestSession {
            lock.unlock()
            return
        }
        if latestSession != command.session {
            latestSession = command.session
            pendingNotice = nil
            pendingState = nil
        }
        if command.isNotice {
            pendingNotice = command
        } else {
            pendingState = command
        }
        if !isRunning {
            isRunning = true
            shouldLaunch = true
        }
        lock.unlock()

        if shouldLaunch {
            Task { await self.drain() }
        }
    }

    private func takeNext() -> DictationOverlayCommand? {
        lock.lock()
        defer { lock.unlock() }

        let next: DictationOverlayCommand?
        switch (pendingNotice, pendingState) {
        case let (notice?, state?):
            if notice.revision <= state.revision {
                pendingNotice = nil
                next = notice
            } else {
                pendingState = nil
                next = state
            }
        case let (notice?, nil):
            pendingNotice = nil
            next = notice
        case let (nil, state?):
            pendingState = nil
            next = state
        case (nil, nil):
            isRunning = false
            next = nil
        }
        return next
    }

    private func drain() async {
        while let command = takeNext() {
            // This protocol edge is intentionally off the controller actor. A
            // broken UI fence can retain this one bounded feedback task, never
            // microphone start/stop or the session state machine.
            overlay.advance(to: command.session, revision: command.revision)
            switch command {
            case let .present(state, elapsed, session, revision):
                await overlay.present(
                    state,
                    elapsed: elapsed,
                    session: session,
                    revision: revision
                )
            case let .notice(notice, session, revision):
                await overlay.presentNotice(notice, session: session, revision: revision)
            case let .dismiss(session, revision):
                await overlay.dismiss(session: session, revision: revision)
            }
        }
    }
}

/// Sound feedback is also decoration: one stuck backend may retain one task,
/// never the controller and never one task per later failure.
private final class DictationSoundDispatcher: @unchecked Sendable {
    private let sounds: any Sounding
    private let lock = NSLock()
    private var latestSession: DictationSessionID?
    private var pendingSession: DictationSessionID?
    private var isRunning = false

    init(sounds: any Sounding) {
        self.sounds = sounds
    }

    func advance(to session: DictationSessionID) {
        lock.lock()
        if latestSession.map({ session >= $0 }) ?? true {
            latestSession = session
            if pendingSession.map({ $0 < session }) == true { pendingSession = nil }
        }
        lock.unlock()
    }

    func submit(session: DictationSessionID) {
        advance(to: session)
        var shouldLaunch = false
        lock.lock()
        guard latestSession == session else {
            lock.unlock()
            return
        }
        pendingSession = session
        if !isRunning {
            isRunning = true
            shouldLaunch = true
        }
        lock.unlock()
        if shouldLaunch { Task { await self.drain() } }
    }

    private func takeNext() -> DictationSessionID? {
        lock.lock()
        defer { lock.unlock() }
        guard let pendingSession else {
            isRunning = false
            return nil
        }
        self.pendingSession = nil
        return pendingSession
    }

    private func drain() async {
        while let session = takeNext() {
            sounds.advance(to: session)
            await sounds.playAttention(session: session)
        }
    }
}

private enum CaptureStartOutcome: Sendable {
    case started(URL)
    case failed(String)
}

/// A take that is said while the one before it is still being written.
///
/// Only its microphone runs, or ran. One take at a time is recognized and
/// pasted, and this one becomes that take when the one before it is over
/// (`runNextTake`).
private struct NextTake {
    enum Microphone {
        /// The take before still has it.
        case taken
        case opening
        case open(URL, since: Date)
    }

    /// Why its microphone fell silent before the key came up.
    enum Loss {
        case preserve(String)
        case interrupt(String)
    }

    let session: DictationSessionID
    let disposition: RecordingDisposition
    /// The key-down, and what was in front then.
    let beganAt: ContinuousClock.Instant
    /// The same press on the clock used for stopped.at, independent of deadlines.
    let pressedAt: ContinuousClock.Instant
    let target: TargetApplication?
    let turn = TakeTurn()
    var isHandsFree: Bool
    var microphone = Microphone.taken
    var stream: StreamedSegmentRecognizer?
    var live: LiveWords?
    /// When its key came up, on both clocks.
    var stopped: (at: ContinuousClock.Instant, date: Date)?
    /// What the microphone heard, from the moment the key came up.
    var recording: Task<CapturedRecording, any Error>?
    var loss: Loss?

    /// Somebody may still be speaking into it.
    var isOpen: Bool { stopped == nil && loss == nil }

    /// How long it was said, once it is.
    var length: TimeInterval {
        guard case let .open(_, since) = microphone, let stopped else { return 0 }
        return max(0, stopped.date.timeIntervalSince(since))
    }
}

/// Preparation exceeded the foreground stop-to-result budget. This is not an
/// inference stall: a separately owned model load may still be healthy and
/// must not be killed just as it is about to become ready.
private struct DictationPreparationTimeout: Error, Sendable {}

/// A delayed file belongs to the take that produced it, including its
/// timestamps and lock decision. The foreground may already have moved on.
public struct FinishedTake: Sendable {
    public let session: DictationSessionID
    public let text: String
    public let audio: URL
    public let target: TargetApplication?
    public let leftOutByLock: Bool
    public let lockCouldNotCheck: Bool
    public let microphone: String?
    public let words: [WordTimestamp]
    public let isLate: Bool
    /// A failed disk writer can still leave its name or a partial file.
    public internal(set) var hasWholeAudio = true
}

/// Dictation core.
///
/// Holds the state of the session and carries it through from keypress to text insertion.
/// Knows nothing about AppKit, nor about the microphone, nor about the model - all this
/// comes from outside via protocols, so it is tested here.
///
/// Invariants, without which the product breaks on the very first users,
/// collected in separate checks along the code: each of them came from
/// a real bug in the previous product.
@MainActor
public final class DictationController {
    // MARK: - Observable state

    public private(set) var state: DictationState = .idle {
        didSet {
            // We check equality intentionally: the interface is subscribed to changes,
            // and permissions are polled once per second. Without this check the window
            // settings would be redrawn every second.
            guard oldValue != state else { return }
            onStateChange?(state)
        }
    }

    public private(set) var pendingRecovery: RecoveredDictation?
    public private(set) var pendingRecoveryFile: RecordingDisposition?

    /// A paste receipt belongs to one take, even if two have identical text.
    public func retryLanded(_ file: RecordingDisposition) {
        guard let session = unfiled.first(where: { $0.value === file })?.key else { return }
        unfiled[session] = nil
        if pendingRecoveryFile === file {
            pendingRecoveryFile = nil
            pendingRecovery = nil
        }
        retire(file)
    }

    private func retire(_ file: RecordingDisposition) {
        guard let receipt = file.retire() else { return }
        finishInBackground {
            _ = await receipt.value()
            // Until the marker is durable the recovery scan still needs its owner.
            withExtendedLifetime(file) {}
        }
    }

    public var onStateChange: (@MainActor (DictationState) -> Void)?
    /// The microphone of the running take really hears now, a moment after
    /// `.listening`. For whoever shows a red dot beside the panel's.
    public var onMicrophoneAwake: (@MainActor () -> Void)?
    public var onNotice: (@MainActor (DictationNotice) -> Void)?
    /// Successful insertion is the only proof that the first sample
    /// actually passed and was not manually typed into the TextEditor.
    /// Successful insertion - with text that actually went into the application.
    /// The “correct the last dictation” window needs the text; it doesn't get to disk.
    public var onTextInserted: (@MainActor (String) -> Void)?
    /// The origin of the dictation just inserted: what the text was and what it has become.
    ///
    /// A separate callback, not an extension `onTextInserted`: that one is pulled by four
    /// a set of tests that know nothing about the origin, and change it
    /// the signature would have to be in everyone. The additive optional callback does not see them.
    public var onDictationCompleted: (@MainActor (PipelineProvenance) -> Void)?
    /// How long did it take “let go → text in place.” For successful inserts only:
    /// the unsuccessful one does not have an honest number.
    public var onSpeed: (@MainActor (DictationSpeedReport) -> Void)?
    /// Technical cause, before it is replaced by a short user-facing notice.
    public var onRecognitionFailure: (@MainActor (any Error) -> Void)?
    public var onStageFailure: (@MainActor (DictationFailureStage, Duration, Bool) -> Void)?
    public var onRecognitionFallback: (@MainActor (DictationFallbackReason, (any Error)?) -> Void)?
    /// Tells whether recording is going on without holding: this determines how
    /// interpret the next keystroke.
    public var onHandsFreeChange: (@MainActor (Bool) -> Void)?
    /// Recognition exceeded its deadline — the engine is presumed wedged on a
    /// dead system service. The owner should recycle it so the next dictation
    /// runs on a fresh session instead of the same stuck one.
    public var onTranscriptionStall: (@MainActor () -> Void)?
    /// A finished take, with the audio still on disk, and the app the words
    /// were shaped for.
    ///
    /// Called after insertion is attempted and before the recording is
    /// deleted, so an owner that keeps a history gets both halves of the take
    /// while both still exist. Whether the words actually landed is not the
    /// question here — a person who watched an insertion fail wants that
    /// transcript more than anyone, not less.
    ///
    /// Empty text is a take with sound in which the model found no words. It
    /// is handed over too, so it can be played and recognized again rather
    /// than lost; only a take of silence is not.
    ///
    /// The last value says Voice Lock left some or all of the take's words
    /// out. The recording still holds them, so whoever recognizes it again
    /// has to hold it to the same voice.
    ///
    /// The value after it is what `takeMicrophone` said while the take was the
    /// current one.
    ///
    /// Returns whether the take was kept, or was one the person asked not to
    /// keep. With no words, the notice tells the person where the take went,
    /// and only the owner knows.
    public var onTakeFinished: (@MainActor (String, URL, TargetApplication?, Bool, String?) -> Bool)?
    /// Session-aware History callback, preferred when supplied.
    public var onFinishedTake: (@MainActor (FinishedTake) -> Bool)?
    public var currentSessionID: DictationSessionID? { currentSession }
    /// Which microphone the current take was recorded on. Asked before the take
    /// lets go of the foreground: a slow file can reach `onTakeFinished` when
    /// the next take is already being recorded on another microphone.
    public var takeMicrophone: (@MainActor () -> String?)?
    /// Word timestamps captured for the take handed to `onTakeFinished`.
    public private(set) var lastTakeWords: [WordTimestamp] = []
    /// The name of the microphone the takes are recorded from, for the one
    /// message that needs it: a take that heard only silence.
    public var microphoneName: (@MainActor () -> String?)?
    /// Whether a take History holds now is let go when the app quits, which a
    /// person who is sent there has to know.
    public var historyEndsWithApp: (@MainActor () -> Bool)?
    /// The take is finished and the model is not resident yet, so the words are
    /// waiting for a load rather than for recognition.
    ///
    /// The panel is the only feedback channel during dictation, and until now
    /// it said "Transcribing…" through the whole wait — up to the preparation
    /// deadline. Calling a wait work is a small lie that becomes a large one on
    /// a short take, which has no speech for the load to hide under: the person
    /// watches a spinner claim to transcribe half a second of audio for fifteen
    /// seconds. `true` opens the wait, `false` closes it on every exit,
    /// including a throw.
    public var onEnginePreparationWait: (@MainActor (Bool) -> Void)?
    /// Live words recognized so far while a take is still running, or `nil`
    /// once the take ends or resets.
    public var onLivePreviewChange: (@MainActor (String?) -> Void)?
    /// Asked at every key press: how to show the words of this take while it is
    /// spoken, or `nil` to show none, which costs nothing.
    public var liveWordsSource: (@MainActor () -> LiveWords.Source?)?
    /// The words to show right now, and `nil` when the take is over.
    public var onLiveWordsChange: (@MainActor (String?) -> Void)?
    /// Optional one-shot transform applied to recognized text before insertion
    /// (used by on-device Edit Mode to rewrite selected text by spoken command).
    /// Cleared automatically when consumed or when the session ends.
    public var transformBeforeInsert: (@MainActor (_ recognizedText: String, _ target: TargetApplication?) async throws -> String)?
    /// Optional on-device pause-only Voice Lock gate evaluated after raw PCM
    /// has already been recognized and before text is inserted. When `nil` or
    /// disabled, dictation runs untouched with zero overhead.
    public var evaluateVoiceLock: (@MainActor (_ samples: @Sendable () async -> [Float]?) async -> VoiceLockDecision)?
    /// Optional per-word Viterbi Voice Lock filter evaluated on recognized word
    /// timestamps before text post-processing and insertion. Takes precedence
    /// over whole-take `evaluateVoiceLock` when set; `.passThrough` leaves raw
    /// recognition byte-identical.
    public var filterVoiceLockWords: (@MainActor (_ words: [ASRResult.Word], _ samples: @Sendable () async -> [Float]?) async -> VoiceLockWordFilterResult)?
    /// What a take that reached `onTakeFinished` says as it ends.
    ///
    /// Called right after `onTakeFinished`, with the notice the take is about
    /// to show, or nil when its words landed and it has nothing to say. The
    /// take shows what this returns, through the same ordered queue as
    /// everything else it showed. One notice per take: an owner that could
    /// not keep the take adds that here instead of posting a second notice
    /// that would hide the first, or be hidden by it.
    public var amendTakeNotice: (@MainActor (DictationNotice?) -> DictationNotice?)?

    /// Called when the recognizer goes over to a take that was said while the one
    /// before it was written: before its first piece, and once for each. Every
    /// other take has the recognizer from its beginning.
    public var onTakeReachesRecognizer: (@MainActor () -> Void)?

    /// Whether the running take was begun while the one before it was written.
    public private(set) var followedAnotherTake = false

    /// Where the running take's words go: what was in front when its key went
    /// down. A take that waited is not asked again.
    public var takeTarget: TargetApplication? { targetApplication }

    /// Whether a take waits until the running one is written.
    public var isTakeWaiting: Bool { !nextTakes.isEmpty }

    /// Whether the last of them is still being said.
    public var isNextTakeOpen: Bool { nextTakes.last?.isOpen == true }

    /// Whether recording occurs without holding down a key.
    public private(set) var isHandsFreeActive = false {
        didSet {
            guard oldValue != isHandsFreeActive else { return }
            onHandsFreeChange?(isHandsFreeActive)
        }
    }

    // MARK: - Dependencies

    private let capture: any AudioCapturing
    private let transcribe: @Sendable (URL) async throws -> ASRResult
    /// Fast path for captures that already own recognizer-ready PCM. The file
    /// closure remains the compatibility and recovery path.
    private let transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)?
    /// Reopen file-backed PCM after capture releases its bounded memory copy.
    private let readSamples: (@Sendable (URL) async throws -> [Float])?
    /// Lightweight neural VAD check for verifying whether low-energy post-cut
    /// audio after a speculative snapshot contains a quiet trailing word.
    private let hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?
    /// Synchronous acoustic span scorer used by Stage 4.5/4.6 to verify
    /// proposed name replacements against the recognizer's cached encoder frames.
    private let scoreSpan: AcousticSpanScorer?
    /// Recognizes the take in pieces while it is still being spoken.
    ///
    /// Present only when there is a sample-path recognizer to give it to and a
    /// capture willing to segment. Absent means the old behaviour exactly: one
    /// decode of the whole take once the key comes up.
    private var streamedSegments: StreamedSegmentRecognizer?
    /// Shows the words of the running take, if anybody wants to see them.
    private var liveWords: LiveWords?
    /// Sample rate every part of this app agrees on. Named rather than spelled
    /// out at the three places below that need it.
    private nonisolated static let sampleRate = 16_000
    /// Below this a piece of audio is not handed to the engine on its own.
    ///
    /// Measured against the shipping model: under about two seconds its output
    /// is not merely worse but non-monotonic — the same start offset returned
    /// text at 0.8 s, nothing at 1.0 s, text again at 1.2 s. A tail shorter than
    /// this is recognized together with the segment before it instead.
    private nonisolated static let minimumTailSamples = 2 * sampleRate
    private let inserter: any TextInserting
    private let overlay: any OverlayPresenting
    private let sounds: any Sounding
    private let overlayDispatcher: DictationOverlayDispatcher
    private let soundDispatcher: DictationSoundDispatcher
    private let recordingRecovery: any RecordingRecoveryStoring
    /// Deletes the files of a take, and knows which of them Quit still has to wait for.
    private let disposer: CountedFileDisposer
    /// Built per take, for the app the words are going to: a terminal gets
    /// verbatim text and may honour "Send it.", a mail window gets paragraphs.
    private let pipeline: (TargetApplication?) -> any TextProcessing
    /// Session hours. A separate dependence for exactly the same reason as
    /// microphone.
    private let now: @Sendable () -> Date
    /// The monotonous clock is separate from the wall clock, and this is not duplication.
    ///
    /// `now` supplies wall time where a human-readable moment is needed.
    /// Wall clock speeds are not suitable at all: sleep, daylight saving time
    /// or NTF input in the middle of dictation would give “−400 ms”, that is, just
    /// lies. `MicrophoneCapture` and `TextInserter` already live on
    /// `ContinuousClock`, so all marks are comparable to each other.
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    /// How long recognition may run for a recording of a given duration.
    /// Injectable so tests do not wait twenty real seconds for a stall.
    private let transcriptionDeadline: @Sendable (TimeInterval) -> Duration
    /// Bring the engine into memory before recognition, when the owner
    /// manages residency. Separate from `transcribe` so a cold reload gets
    /// its own generous budget instead of eating the recognition deadline:
    /// a load that overlaps the person's speech must not count against the
    /// transcription of a two-second utterance.
    private let prepareForTranscription: (@Sendable () async throws -> Void)?
    /// The reload budget. Covers a cache-purged model compile; a breach means
    /// the engine is wedged and flows into the same stall recovery.
    private let prepareDeadline: Duration
    /// How long a stop-time model wait may stay silent before the panel says
    /// so. Injectable so suites can prove both the announcement and the
    /// silence without sleeping a production-scale interval.
    private let enginePreparationNoticeDelay: Duration
    /// Capture stop owns only the audio-engine handoff and PCM freeze. Disk
    /// drain and fsync are separate milestones and do not consume this budget.
    private let captureFreezeDeadline: Duration
    /// How long a tap or a queued take may wait for a pending start after release.
    private let preparingStopDeadline: Duration
    /// How long the microphone may take to open after the key-down before the
    /// take ends with a notice, whether or not the key is still held.
    ///
    /// Five seconds. The slowest successful start in a week of the journal
    /// reached listening two whole seconds after preparing (under 3 s), and
    /// that was beside a model load this change no longer overlaps with the
    /// start. Bluetooth headsets switching profile are unmeasured on this Mac,
    /// so the margin is generous: a late notice only delays news about a take
    /// that is already broken, while an early one would end a real take.
    /// Retune from `microphoneStartupMilliseconds` in the journal.
    private let microphoneStartDeadline: Duration
    /// Rare file-only recordings wait for a readable WAV, never for fsync.
    private let recordingReadableDeadline: Duration
    /// Moving a failed take into the support folder is also storage I/O and
    /// therefore cannot own the UI indefinitely.
    private let recordingPreserveDeadline: Duration
    /// Fast local moves usually finish in milliseconds. Recovery may keep
    /// running after this grace, but it never extends foreground failure UI.
    private let recoveryForegroundGrace: Duration
    /// Accessibility, WindowServer, and pasteboard calls are system edges.
    /// Cancellation-deaf implementations must not leave the controller in
    /// `.inserting` forever; an uncertain result is retained in memory.
    private let insertionDeadline: Duration
    /// Return is a separate irreversible system event after text already
    /// landed. It has its own shorter confirmation budget.
    private let returnDeadline: Duration
    /// Key-down destination supplied by a pre-populated system cache. This is
    /// deliberately a synchronous memory read: no AppKit/WindowServer call may
    /// sit between launching capture and publishing a cancellable session.
    private let targetApplicationSnapshot: @Sendable () -> TargetApplication?

    // MARK: - Session state

    /// Application into which we will insert the text.
    ///
    /// Removed at the moment the key is pressed, and not at the end: while it is running
    /// recognition, focus could go away, but the text must get to where it was dictated.
    private var targetApplication: TargetApplication?

    /// A key release that occurred before the recording began.
    ///
    /// Resets in exactly three places: at the start of the session, at its cancellation, and in
    /// final cleaning. A lost flag leaves recording enabled.
    private var deferredStopRequested = false

    /// Takes said while the running one is written, the oldest first. Only the
    /// last of them can still be open.
    private var nextTakes: [NextTake] = []
    /// The take that has the microphone. There is one, and it closes in no time,
    /// but the next take cannot open it before.
    private var microphoneOwner: DictationSessionID?
    /// The words of the running take, until the key of the next one is up.
    private var untilTheKeyIsUp: CheckedContinuation<Void, Never>?
    /// What the running take recorded, where its key came up before its turn.
    private var recordingAhead: Task<CapturedRecording, any Error>?
    private var recordingEndedAt: Date?
    private var queuedPress: ContinuousClock.Instant?
    /// How long the running take was said, for the panel.
    private var recordedLength: TimeInterval = 0

    private var cancellationRequested = false
    private var isHandsFree = false
    private var finalizationTask: Task<Void, Never>?
    /// One watchdog per take for a microphone that does not open: armed at
    /// the key-down, pulled in by a short press released before the
    /// microphone opened, disarmed once it is listening.
    private var microphoneStartWatchdog: Task<Void, Never>?
    private var microphoneStartWatchdogDeadline: ContinuousClock.Instant?
    /// The key-down, on the same clock as the deadlines.
    private var beganAt: ContinuousClock.Instant?
    private var activeRecoveryTickets: [DictationSessionID: RecordingRecoveryTicket] = [:]
    private var currentDisposition: RecordingDisposition?
    // Stopped takes that History does not own yet. Never includes the
    // separate recordings the recovery store has published for review.
    private var unfiled: [DictationSessionID: RecordingDisposition] = [:]

    /// The recovery scan can move a take while the original paste is still
    /// waiting for its answer. Only one of them may add it to History.
    public func isProcessingRecording(_ url: URL) -> Bool {
        currentDisposition?.owns(url) == true || nextTakes.contains { $0.disposition.owns(url) }
    }

    public var hasStoppedTakes: Bool {
        !unfiled.isEmpty || state == .transcribing || state == .inserting || deferredStopRequested
            || nextTakes.contains { !$0.isOpen }
    }
    private var recordingStartedAt: Date?
    /// The path returned at capture start remains the cancellation handle even
    /// while a stop operation is suspended before it can return its artifact.
    private var activeRecordingURL: URL?
    /// The moment the key is released is the start of the “stop → text” countdown.
    private var stopRequestedAt: ContinuousClock.Instant?
    /// Real monotonic anchor for the absolute foreground SLO. Kept separate
    /// from the injectable reporting clock so tests cannot accidentally mix
    /// clock domains in deadline arithmetic.
    private var stopSLORequestedAt: ContinuousClock.Instant?

    /// The number of the current session increases at each start.
    ///
    /// Cancellation does not interrupt an already started wait, but only marks it:
    /// recognition finishes reading its buffer and wakes up later - when the person
    /// managed to start the next dictation. Without a number, such a tail brought cleaning to a
    /// end and extinguished ANOTHER'S live session: the state showed “free”, and
    /// the microphone remained on, and there was nothing to get out of it.
    private var currentSession: DictationSessionID?
    /// The take the panel belongs to: the one said last. Its number goes with
    /// every command, and the panel ignores those of earlier takes.
    private var panel: (session: DictationSessionID, revision: UInt64, state: DictationState?)?

    /// Whether this session has already asked for the person's attention.
    private var hasSoundedThisSession = false

    public init(
        capture: any AudioCapturing,
        transcribe: @escaping @Sendable (URL) async throws -> ASRResult,
        transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)? = nil,
        readSamples: (@Sendable (URL) async throws -> [Float])? = nil,
        inserter: any TextInserting,
        targetApplicationSnapshot: (@Sendable () -> TargetApplication?)? = nil,
        overlay: any OverlayPresenting,
        sounds: any Sounding,
        recordingRecovery: any RecordingRecoveryStoring = DiscardingRecordingRecovery(),
        disposer: RecordingFileDisposer = .shared,
        pipeline: @escaping (TargetApplication?) -> any TextProcessing = { _ in TextPipeline() },
        now: @escaping @Sendable () -> Date = { Date() },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        transcriptionDeadline: @escaping @Sendable (TimeInterval) -> Duration = TranscriptionDeadline.deadline(forAudioDuration:),
        prepareForTranscription: (@Sendable () async throws -> Void)? = nil,
        // Worst measured cold reload is ~16 s of ANE respecialization plus the
        // warm-up; 25 s covers it with margin while a genuine wedge still
        // surfaces well before the worker's own watchdog escalates.
        prepareDeadline: Duration = .seconds(25),
        enginePreparationNoticeDelay: Duration = .milliseconds(250),
        captureFreezeDeadline: Duration = .seconds(10),
        preparingStopDeadline: Duration = .milliseconds(500),
        microphoneStartDeadline: Duration = .seconds(5),
        recordingReadableDeadline: Duration = .seconds(10),
        recordingPreserveDeadline: Duration = .seconds(2),
        recoveryForegroundGrace: Duration = .milliseconds(150),
        insertionDeadline: Duration = .seconds(2),
        returnDeadline: Duration = .seconds(1),
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)? = nil,
        scoreSpan: AcousticSpanScorer? = nil
    ) {
        self.capture = capture
        self.transcribe = transcribe
        self.transcribeSamples = transcribeSamples
        self.readSamples = readSamples
        self.hasSpeechAfter = hasSpeechAfter
        self.scoreSpan = scoreSpan
        self.inserter = inserter
        self.targetApplicationSnapshot = targetApplicationSnapshot
            ?? { inserter.frontmostApplication() }
        self.overlay = overlay
        self.sounds = sounds
        overlayDispatcher = DictationOverlayDispatcher(overlay: overlay)
        soundDispatcher = DictationSoundDispatcher(sounds: sounds)
        self.recordingRecovery = recordingRecovery
        self.disposer = CountedFileDisposer(disposer)
        self.pipeline = pipeline
        self.now = now
        self.monotonicNow = monotonicNow
        self.transcriptionDeadline = transcriptionDeadline
        self.prepareForTranscription = prepareForTranscription
        self.prepareDeadline = prepareDeadline
        self.enginePreparationNoticeDelay = enginePreparationNoticeDelay
        self.captureFreezeDeadline = captureFreezeDeadline
        self.preparingStopDeadline = preparingStopDeadline
        self.microphoneStartDeadline = microphoneStartDeadline
        self.recordingReadableDeadline = recordingReadableDeadline
        self.recordingPreserveDeadline = recordingPreserveDeadline
        self.recoveryForegroundGrace = recoveryForegroundGrace
        self.insertionDeadline = insertionDeadline
        self.returnDeadline = returnDeadline
    }

    /// Block begin even between queued takes. Drop only presses with no microphone yet.
    public var isQuitting = false {
        didSet {
            guard isQuitting, !oldValue else { return }
            for index in nextTakes.indices.reversed() {
                if case .taken = nextTakes[index].microphone { forgetNextTake(at: index) }
            }
            stopHandsFree()
            stop()
        }
    }

    public var hasUnfinishedTakes: Bool {
        currentSession != nil || isTakeWaiting || outstandingWrites > 0 || disposer.isWriting
    }

    /// The take that was begun last. A second Quit gives up only what the first one
    /// waited for, never something said since.
    public private(set) var lastTake: DictationSessionID?

    /// Only Quit waits for writes beyond the recovery deadline.
    private var outstandingWrites = 0
    private func finishInBackground(_ write: @escaping @MainActor () async -> Void) {
        outstandingWrites += 1
        Task { [weak self] in
            await write()
            self?.outstandingWrites -= 1
        }
    }

    // MARK: - Beginning

    /// Hotkey pressed.
    /// Deferred presses supply the destination seen at key-down, even when
    /// there was none. A later app must never inherit that take.
    public func begin(
        handsFree: Bool, isEnabled: Bool, isModelReady: Bool,
        destination: (() -> TargetApplication?)? = nil
    ) {
        guard !isQuitting else { return }
        let snapshot = destination ?? targetApplicationSnapshot
        if state == .inserting {
            // The paste may be waiting for its read: nothing has appeared, so
            // the person is trying again. End the wait, and a paste nobody read
            // is said out loud now instead of this press vanishing unheard.
            inserter.endTheReadWait()
        }
        if state == .inserting || (state == .transcribing && finalizationTask != nil && !cancellationRequested) {
            // The person goes on before the last take is done.
            guard isEnabled, isModelReady, !isNextTakeOpen else { return }
            beginNextTake(handsFree: handsFree, target: snapshot())
            return
        }
        // The first check is synchronous, before any waiting. Between her and
        // the asynchronous start is completed by pressing again.
        guard DictationStopPolicy.canStart(
            state: state,
            isEnabled: isEnabled,
            isModelReady: isModelReady
        ) else { return }

        let session = DictationSessionID()
        let disposition = RecordingDisposition(dispose: { [disposer] in disposer.submit($0) })
        lastTake = session
        currentSession = session
        currentDisposition = disposition
        microphoneOwner = session
        // Do not touch the previous Copy/Retry: the new entry can be canceled or
        // fail with an error. Saved text is deleted only by an explicit action
        // or after a successful Retry.
        isHandsFree = handsFree
        cancellationRequested = false
        deferredStopRequested = false

        // Production supplies a lock-only destination cache. Capture ownership
        // is launched before callbacks and HUD work so none can clip the first
        // word. Adoption still happens on this actor with the session token.
        (streamedSegments, liveWords) = launchCapture(session: session, disposition: disposition)
        onLivePreviewChange?(nil)
        onLiveWordsChange?(nil)
        let beganAt = ContinuousClock.now
        self.beganAt = beganAt
        armMicrophoneStartWatchdog(
            session: session,
            until: beganAt.advanced(by: microphoneStartDeadline)
        )
        // Snapshot the destination before publishing `.preparing`: an observer
        // may activate our own settings window and change focus.
        targetApplication = snapshot()
        state = .preparing

        guard isCurrent(session), state == .preparing, !cancellationRequested else { return }
        isHandsFreeActive = handsFree
        guard isCurrent(session), state == .preparing, !cancellationRequested else { return }
        guard isCurrent(session), state == .preparing, !cancellationRequested else { return }

        // The HUD is feedback, never a prerequisite for the microphone. A
        // wedged window server must not clip the first word or delay capture.
        presentOverlay(.preparing, elapsed: 0, session: session)
    }

    /// `turn` is when the take may use the recognizer, where that is not now.
    private func launchCapture(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        turn: TakeTurn? = nil
    ) -> (StreamedSegmentRecognizer?, LiveWords?) {
        let capture = capture
        recordingRecovery.follow(disposition)
        // One stream per take. Built here rather than lazily so the sink is in
        // place before the first frame: a segment cut before anybody was
        // listening would be audio nobody ever recognizes.
        var source = transcribeSamples == nil ? nil : liveWordsSource?()
        if let turn, let look = source?.look {
            source?.look = { samples in
                try await turn.wait()
                return try await look(samples)
            }
        }
        let looks = source?.looks
        let live = source.map { source in
            LiveWords(source: source) { [weak self] text in
                guard let self, self.isCurrent(session), self.state == .listening else { return }
                self.onLiveWordsChange?(text)
            }
        }
        let onHeard: (@Sendable (ASRResult, [Float], Int) -> Void)? = live.map { live in
            { @Sendable result, samples, baseOffset in live.heard(result, in: samples, baseOffset: baseOffset) }
        }
        let streamed = transcribeSamples.map { transcribe in
            let inTurn: @Sendable ([Float]) async throws -> ASRResult = { samples in
                try await turn?.wait()
                return try await transcribe(samples)
            }
            return StreamedSegmentRecognizer(transcribe: turn == nil ? transcribe : inTurn, onPartialText: { [weak self] partial in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent(session),
                          self.state == .listening || self.state == .transcribing,
                          !self.cancellationRequested
                    else { return }
                    self.onLivePreviewChange?(partial)
                }
            }, onHeard: onHeard)
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            // The sink hops nothing and holds nothing: `submit` is safe from
            // the capture's own queue and returns at once.
            let sink: (@Sendable (LiveSegmentEvent) -> Void)? = streamed.map { recognizer in
                { @Sendable event in
                    // First, so that a look in flight lets go of the engine.
                    live?.submit(event)
                    recognizer.submit(event)
                }
            }
            let outcome: CaptureStartOutcome
            do {
                outcome = .started(
                    try await capture.startRecording(
                        session: session,
                        disposition: disposition,
                        liveSink: sink,
                        looks: looks
                    )
                )
            } catch {
                outcome = .failed(String(describing: error))
            }
            guard let self else {
                disposition.requestDelete()
                if case let .started(url) = outcome {
                    await capture.abortRecording(session: session, expectedURL: url)
                }
                return
            }
            await self.captureDidStart(
                outcome,
                session: session,
                disposition: disposition
            )
        }
        return (streamed, live)
    }

    private func captureDidStart(
        _ outcome: CaptureStartOutcome,
        session: DictationSessionID,
        disposition: RecordingDisposition
    ) async {
        if let index = nextTakes.firstIndex(where: { $0.session == session }) {
            microphoneAnswered(outcome, nextTakeAt: index)
            return
        }
        guard case let .started(startedURL) = outcome else {
            if case let .failed(message) = outcome {
                await fail(session: session, with: .capture(message))
            }
            return
        }

        // After waiting, the status is checked again - the cancellation could have come
        // exactly at the moment the engine starts.
        guard isCurrent(session), state == .preparing, !cancellationRequested else {
            // The recording has started, but the session is no longer there. We turn off our microphone -
            // otherwise it will remain on, and there will be nothing to stop it, -
            // but we don’t do the cleaning: it belongs to the session that is going on now.
            let capture = capture
            Task.detached(priority: .userInitiated) {
                if disposition.state == .deleteRequested {
                    await capture.abortRecording(session: session, expectedURL: startedURL)
                } else {
                    // A start that outlives a technical timeout/interruption is
                    // still the user's recording. Fence the exact generation,
                    // but never reinterpret recovery ownership as Escape.
                    await capture.containRecording(session: session, expectedURL: startedURL)
                }
            }
            // An interrupt/preserve task may already own the terminal outcome
            // and required notice. Do not let the late start steal its cleanup.
            if isCurrent(session), finalizationTask == nil {
                await finishWithoutInsertion(session: session)
            }
            return
        }

        microphoneOpened(session: session, url: startedURL, at: now())
    }

    private func microphoneOpened(session: DictationSessionID, url: URL, at date: Date) {
        activeRecordingURL = url
        recordingStartedAt = date
        cancelMicrophoneStartWatchdog()
        state = .listening
        // `onStateChange` is an external reentrancy point: it may synchronously
        // stop or cancel. Never publish an obsolete Listening command or eat a
        // deferred stop belonging to that transition.
        guard isCurrent(session), state == .listening, !cancellationRequested else { return }
        // Nobody speaks into a take that was over before its turn came.
        if recordingEndedAt == nil { showListeningOnceAwake(session: session) }

        // The release that came while the engine was rising is processed here -
        // exactly once.
        //
        // The state above is deliberately not gated on sound, because a silent
        // device may never deliver a frame and the person must still be able to
        // stop the session. Only the panel's "listening" waits.
        if deferredStopRequested {
            deferredStopRequested = false
            finish()
        }
    }

    /// The panel's red dot asks the person to speak, so it waits until the
    /// microphone hears them. It stands beside the take: a stop or a cancel
    /// that comes first goes its way, and then there is nothing left to show.
    private func showListeningOnceAwake(session: DictationSessionID) {
        let capture = capture
        Task { [weak self] in
            guard await capture.waitUntilAwake(), let self,
                  self.isCurrent(session), self.state == .listening, !self.cancellationRequested
            else { return }
            self.presentOverlay(.listening, elapsed: self.elapsedSeconds(), session: session)
            self.onMicrophoneAwake?()
        }
    }

    // MARK: - Stop

    /// The hotkey is released (or pressed a second time in hands-free mode).
    public func stop() {
        if let index = nextTakes.indices.last {
            // The takes before it are over, so the key is about this one.
            if !nextTakes[index].isHandsFree { stopNextTake(at: index) }
            return
        }
        switch DictationStopPolicy.decideStop(state: state, isHandsFree: isHandsFree) {
        case .stopNow:
            markStopRequested()
            finish()
        case .deferUntilListening:
            markStopRequested()
            deferredStopRequested = true
            if let session = currentSession { stopArrivedBeforeTheMicrophoneOpened(session: session) }
        case .ignore, .noSession:
            break
        }
    }

    /// Stop in the mode without holding - by pressing the key a second time.
    public func stopHandsFree() {
        if let index = nextTakes.indices.last {
            if nextTakes[index].isHandsFree { stopNextTake(at: index) }
            return
        }
        guard isHandsFree else { return }

        switch state {
        case .listening:
            markStopRequested()
            finish()
        case .preparing:
            // Same as releasing the key, only pressing: second
            // the press arrived before the engine rose. Lose it
            // not allowed - in this mode the key is not held down and the recording is stopped
            // nothing more: the microphone would stay on with no one listening.
            markStopRequested()
            deferredStopRequested = true
            if let session = currentSession { stopArrivedBeforeTheMicrophoneOpened(session: session) }
        case .idle, .transcribing, .inserting:
            break
        }
    }

    /// Capture reached its bounded in-memory safety limit while disk spill was
    /// unavailable. Finish the complete retained take through the ordinary
    /// transcription path, independent of hotkey/hands-free gesture policy.
    /// This is a graceful capacity stop, not a capture failure.
    ///
    /// Scoped to one take because the capture limit arrives asynchronously: a
    /// late callback of one take can never stop the next.
    @discardableResult
    public func stopAtCaptureMemoryLimit(session: DictationSessionID) -> Bool {
        if let index = nextTakes.firstIndex(where: { $0.session == session }) {
            guard nextTakes[index].isOpen else { return false }
            stopNextTake(at: index)
            return true
        }
        guard isCurrent(session) else { return false }
        switch state {
        case .listening:
            markStopRequested()
            finish()
        case .preparing:
            markStopRequested()
            deferredStopRequested = true
            if let session = currentSession { stopArrivedBeforeTheMicrophoneOpened(session: session) }
        case .idle, .transcribing, .inserting:
            return false
        }
        return true
    }

    /// Switch the ongoing session to non-holding mode.
    ///
    /// The double click comes after the first one has launched the session, and
    /// the first release tried to finish it. Start new at this moment
    /// it is impossible - it would not pass the check for a free state, and the mode
    /// would remain unattainable. Therefore, we switch the current one.
    ///
    /// Delayed release is reset: it belonged to the previous gesture, and in
    /// in the new mode the key is supposed to be released.
    public func promoteToHandsFree() {
        guard !isQuitting else { return }
        if let index = nextTakes.indices.last {
            guard nextTakes[index].isOpen else { return }
            nextTakes[index].isHandsFree = true
            isHandsFreeActive = true
            letTheWordsLand()
            return
        }
        guard state == .preparing || state == .listening else { return }
        // Commit every internal mode transition before publishing the external
        // hands-free callback. That callback is reentrant and may immediately
        // stop the session; clearing its newly accepted stop afterwards would
        // leave the microphone recording forever.
        isHandsFree = true
        deferredStopRequested = false
        // A tap's release may have pulled the watchdog in. That bound belonged
        // to the tap; a hands-free take is ended only by a microphone that
        // misses the deadline from its key-down.
        cancelMicrophoneStartWatchdog()
        if state == .preparing, let session = currentSession, let beganAt {
            armMicrophoneStartWatchdog(
                session: session,
                until: beganAt.advanced(by: microphoneStartDeadline)
            )
        }
        stopRequestedAt = nil
        stopSLORequestedAt = nil
        isHandsFreeActive = true
    }

    private func finish() {
        // Finalization runs exactly once: otherwise the text will be inserted twice.
        guard finalizationTask == nil, state == .listening else { return }

        // One input for all four stop paths: stop, stopHandsFree,
        // and delayed release - everyone comes here.
        markStopRequested()
        liveWords?.stop()
        cancelMicrophoneStartWatchdog()
        guard let session = currentSession else { return }
        let task = Task { [weak self] in
            await self?.finalize(session: session)
            await MainActor.run { self?.forgetFinalization(session: session) }
        }
        finalizationTask = task
        state = .transcribing
        guard isCurrent(session), state == .transcribing, !cancellationRequested else { return }
        // The next press is the next take, not another stop of this one.
        isHandsFreeActive = false
        guard isCurrent(session), state == .transcribing, !cancellationRequested else { return }
        recordedLength = elapsedSeconds()
        presentOverlay(.transcribing, elapsed: recordedLength, session: session)
    }

    /// A release (or the second press of a hands-free take) arrived before the
    /// microphone opened.
    ///
    /// A queued start can answer after handover with audio it already heard.
    /// Give it the same bounded chance to finish as a tap. The frozen audio
    /// decides first, then the original hold. A first take still reports a
    /// long wait at release.
    ///
    /// The bar is not `DictationDurationPolicy.minimum`: the hotkey holds back
    /// every tap's release until its 0.35 s double-tap window has passed, so
    /// by that measure every tap would have been a hold.
    private func stopArrivedBeforeTheMicrophoneOpened(session: DictationSessionID) {
        guard state == .preparing, let stopSLORequestedAt else { return }
        if !followedAnotherTake, let beganAt,
           DictationDurationPolicy.outcomeForShortRecording(
               held: beganAt.duration(to: stopSLORequestedAt) / .seconds(1)
           ) == .reportSilentInput {
            microphoneStartTookTooLong(session: session)
        } else {
            armMicrophoneStartWatchdog(
                session: session,
                until: stopSLORequestedAt.advanced(by: preparingStopDeadline)
            )
        }
    }

    /// Keeps the earlier of the current deadline and the new one.
    private func armMicrophoneStartWatchdog(
        session: DictationSessionID,
        until deadline: ContinuousClock.Instant
    ) {
        if microphoneStartWatchdog != nil,
           let current = microphoneStartWatchdogDeadline,
           current <= deadline {
            return
        }
        microphoneStartWatchdog?.cancel()
        microphoneStartWatchdogDeadline = deadline
        microphoneStartWatchdog = Task { [weak self] in
            let remaining = ContinuousClock.now.duration(to: deadline)
            if remaining > .zero { try? await Task.sleep(for: remaining) }
            guard !Task.isCancelled else { return }
            self?.microphoneStartTookTooLong(session: session)
        }
    }

    private func cancelMicrophoneStartWatchdog() {
        microphoneStartWatchdog?.cancel()
        microphoneStartWatchdog = nil
        microphoneStartWatchdogDeadline = nil
    }

    /// The microphone did not open in time. The take is contained and kept
    /// for recovery, never deleted; the notice carries the attention sound.
    private func microphoneStartTookTooLong(session: DictationSessionID) {
        guard isCurrent(session), state == .preparing, finalizationTask == nil else { return }
        cancelMicrophoneStartWatchdog()
        cancellationRequested = true
        streamedSegments?.cancel()
        leaveFailedCaptureForRecovery(session)
        let capture = capture
        let task = Task { [weak self] in
            Task.detached(priority: .userInitiated) {
                await capture.containRecording(session: session, expectedURL: nil)
            }
            guard let self else { return }
            let notice = DictationNotice(
                kind: .failure,
                message: L10n.tr("Starting the microphone took too long. Dictation was stopped."),
                wordsDidNotLand: true,
                reason: .microphoneStartTimedOut
            )
            await self.report(notice, session: session, allowCancellation: true)
            await self.cleanup(session: session)
        }
        finalizationTask = task
        state = .transcribing
    }

    /// Whether the panel is currently telling someone that the model is still
    /// loading. Kept so the retraction is exactly as conditional as the
    /// announcement: a `false` nobody was told about would be a lie of its own.
    private var isAnnouncingEngineWait = false

    private func beginEngineWaitAnnouncement() {
        guard !isAnnouncingEngineWait else { return }
        isAnnouncingEngineWait = true
        onEnginePreparationWait?(true)
    }

    private func endEngineWaitAnnouncement() {
        guard isAnnouncingEngineWait else { return }
        isAnnouncingEngineWait = false
        onEnginePreparationWait?(false)
    }

    private func markStopRequested() {
        if stopRequestedAt == nil {
            stopRequestedAt = monotonicNow()
            stopSLORequestedAt = .now
        }
    }

    /// Forget the completed task - but only if it is still our session.
    private func forgetFinalization(session: DictationSessionID) {
        guard isCurrent(session) else { return }
        finalizationTask = nil
        cancelMicrophoneStartWatchdog()
    }

    private func freezeCapture(
        session: DictationSessionID,
        expectedURL: URL
    ) async throws -> CapturedRecording {
        do {
            let budget: Duration
            if let stopSLORequestedAt {
                budget = try remainingBudget(
                    until: stopSLORequestedAt.advanced(by: captureFreezeDeadline),
                    stageMaximum: captureFreezeDeadline
                )
            } else {
                budget = captureFreezeDeadline
            }
            let recording = try await withTranscriptionDeadline(budget) { [capture, recordingAhead] in
                if let recordingAhead { return try await recordingAhead.value }
                return try await capture.freezeRecording(session: session, expectedURL: expectedURL)
            }
            // A legacy capture can return a different owner at freeze.
            if isCurrent(session), currentDisposition !== recording.disposition {
                recordingRecovery.follow(recording.disposition)
                if currentDisposition?.state == .deleteRequested { recording.disposition.requestDelete() }
                currentDisposition = recording.disposition
            }
            finishInBackground { [writer = recording.durableTask] in _ = await writer.result }
            giveBackMicrophone(session)
            return recording
        } catch is TranscriptionTimeout {
            throw RecordingFinalizationTimeout(stage: .freeze)
        }
    }

    private func readableURL(for recording: CapturedRecording) async throws -> URL {
        do {
            return try await withTranscriptionDeadline(recordingReadableDeadline) {
                try await recording.readableURL()
            }
        } catch is TranscriptionTimeout {
            throw RecordingFinalizationTimeout(stage: .readableFile)
        }
    }

    private func recoverySourceURL(
        for recording: CapturedRecording
    ) async throws -> (url: URL, rebuiltFromPCM: Bool) {
        do {
            return (try await readableURL(for: recording), false)
        } catch let readableFailure {
            try Task.checkCancellation()
            let copy = Task {
                let url = try await recording.materializedRecoveryURL()
                if let url { recording.disposition.register([url]) }
                return url
            }
            finishInBackground { _ = await copy.result }
            let rebuilt = try await withTranscriptionDeadline(recordingPreserveDeadline) { try await copy.value }
            guard let rebuilt else { throw readableFailure }
            return (rebuilt, true)
        }
    }

    /// Whether a dictation that could not be finished ends up in the list of
    /// dictations. With History off there is no list for it, and its sound
    /// waits outside for a few days.
    private var isUnfinishedListed: Bool { historyEndsWithApp?() == false }

    /// An interrupted writer can create a file after the controller goes idle.
    /// Keep its owner available to Delete All under the usual History policy.
    private func leaveFailedCaptureForRecovery(_ session: DictationSessionID) {
        guard isCurrent(session), let file = currentDisposition, file.keepInBackground() else { return }
        if isUnfinishedListed { unfiled[session] = file }
    }

    /// Where the person finds a dictation whose sound could not be filed yet.
    private var audioIsSaved: String {
        isUnfinishedListed
            ? L10n.tr(" Your audio is saved. The next time Ramble opens, you find it in your list.")
            : L10n.tr(" Your audio is saved. The next time Ramble opens, you find it in the menu under Recovered Recordings.")
    }

    private func confirmedAudio(_ disposition: RecordingDisposition?) async -> Bool {
        guard let disposition else { return false }
        return (try? await withTranscriptionDeadline(recoveryForegroundGrace) {
            disposition.hasRecoverableAudio()
        }) == true
    }

    private func recordingFailure(_ disposition: RecordingDisposition?) async -> String {
        guard await confirmedAudio(disposition) else { return L10n.tr("Couldn't transcribe speech.") }
        return isUnfinishedListed
            ? L10n.tr("That dictation failed. Your audio is saved. The next time Ramble opens, you find it in your list.")
            : L10n.tr("That dictation failed. Your audio is saved. The next time Ramble opens, you find it in the menu under Recovered Recordings.")
    }

    /// Move a proven-readable take into safekeeping and word the outcome.
    /// A zero-header or still-draining file is left in Takes for launch-time
    /// repair instead of being advertised as a usable recovery recording.
    private func preserveForRetry(
        _ recording: CapturedRecording,
        session: DictationSessionID
    ) async -> (saved: URL?, suffix: String) {
        defer {
            if !isCurrent(session) { activeRecoveryTickets[session] = nil }
            // Published items have their own Delete command. A failed or
            // overdue save can still be writing into the take's original paths.
            if recording.disposition.state == .published || recording.disposition.state == .deleteRequested {
                unfiled[session] = nil
            }
        }
        do {
            let source = try await recoverySourceURL(for: recording)
            let ticket = recordingRecovery.beginPreserve(source.url)
            finishInBackground { _ = await ticket.value() }
            if recording.disposition.state == .deleteRequested {
                ticket.requestDelete()
            }
            activeRecoveryTickets[session] = ticket
            let outcome = try await withTranscriptionDeadline(recordingPreserveDeadline) {
                await ticket.value()
            }
            let saved: URL?
            switch outcome {
            case let .committed(url):
                if recording.disposition.markPublished() {
                    saved = url
                    // No await follows before the notice is queued and cleanup
                    // commits, so Escape cannot race this publication point.
                    ticket.markPublished()
                } else {
                    ticket.requestDelete()
                    saved = nil
                }
            case .busy:
                saved = nil
            case .deleted:
                saved = nil
            case let .notCommitted(_, reason):
                return (nil, L10n.tr(" The recording couldn't be kept: %@", String(describing: reason)))
            }
            if source.rebuiltFromPCM, saved != nil {
                // The complete rebuilt WAV is now in Recovery. The original
                // file belongs to a failed/possibly wedged writer and may be
                // truncated; unlinking its path is safe even while its old FD
                // is still being released.
                disposer.submit(recording.url)
            }
            return (
                saved,
                saved == nil
                    ? L10n.tr(" The recording couldn’t be kept.")
                    : isUnfinishedListed
                        ? L10n.tr(" Its sound is in your list, where you can transcribe it again.")
                        : L10n.tr(" The recording is kept on this Mac for a few days")
                            + L10n.tr(" (Settings → General → Show support folder).")
            )
        } catch is TranscriptionTimeout {
            // Only a started move proves that the source became readable.
            let saved = activeRecoveryTickets[session] != nil
            if saved || recording.disposition.state == .published { return (nil, audioIsSaved) }
            return (nil, await confirmedAudio(recording.disposition) ? audioIsSaved : "")
        } catch {
            // A failed writer can still have left a usable prefix. Never
            // send someone looking for a recording that did not reach disk.
            let hasSound = await confirmedAudio(recording.disposition)
            return (nil, hasSound ? audioIsSaved : L10n.tr(" The recording couldn’t be kept."))
        }
    }

    private func preserveWithinForegroundGrace(
        _ recording: CapturedRecording,
        session: DictationSessionID
    ) async -> (saved: URL?, suffix: String) {
        if isUnfinishedListed { unfiled[session] = recording.disposition }
        let background = Task { [weak self] in
            guard let self else {
                return (saved: URL?.none, suffix: L10n.tr(" The recording couldn’t be kept."))
            }
            return await self.preserveForRetry(recording, session: session)
        }
        finishInBackground { _ = await background.value }
        do {
            return try await withTranscriptionDeadline(recoveryForegroundGrace) {
                await background.value
            }
        } catch {
            let ready = activeRecoveryTickets[session] != nil || recording.disposition.state == .published
            return (nil, ready ? audioIsSaved : "")
        }
    }

    /// A late start can leave just the last word, below the recognition
    /// minimum. Keep it under the usual History and Voice Lock rules.
    private func keepShortSound(
        _ recording: CapturedRecording, session: DictationSessionID, interruption: String? = nil
    ) async -> Bool {
        guard recording.duration > 0 else { return false }
        var samples = recording.samples
        if samples?.isEmpty != false, let readSamples, let file = try? await readableURL(for: recording) {
            samples = try? await withTranscriptionDeadline(recordingReadableDeadline) {
                try await readSamples(file)
            }
        }
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return true
        }
        // Legacy file-only captures may report a momentary start with
        // neither frames nor a reader. Preserve the existing tap behaviour.
        if samples?.isEmpty != false, readSamples == nil, recording.duration < 0.25 { return false }
        guard !SilentTakePolicy.heardOnlySilence(samples) else { return false }
        await endWordlessTake(
            recording, samples: samples, target: targetApplication, session: session,
            hadWords: true, interruption: interruption
        )
        return true
    }

    /// End a take that came out without a word: silence is thrown away with a
    /// warning, and sound is kept for History.
    ///
    /// `leftOutByLock` is a take Voice Lock left empty. Its sound is kept the
    /// same way and nothing is said, unless History could not take it.
    /// `hadWords` says the recognizer wrote words before the lock took them
    /// out: that take was speech, however quiet, and is never called silence.
    private func endWordlessTake(
        _ recording: CapturedRecording,
        samples: [Float]?,
        target: TargetApplication?,
        session: DictationSessionID,
        leftOutByLock: Bool = false,
        hadWords: Bool = false,
        lockCouldNotCheck: Bool = false,
        interruption: String? = nil
    ) async {
        let microphone = takeMicrophone?()
        // An empty result is not an error: the person could remain silent, speak
        // too quiet or using the wrong microphone. But one cannot remain silent in response:
        // a blank panel without text is indistinguishable from “inserted in the wrong place”, and
        // a person goes to look for the missing phrase in someone else's window. Too
        // short press does not go here - it is filtered out above and explanations
        // not required.
        //
        // Silence is not kept, and it is a warning: a muted, dead or wrong
        // input needs the person. The microphone's name, when there is
        // one, says where to look. Sound in which the model found nothing
        // is kept for History: it may hold words the person still wants,
        // and recognizing it again is one click.
        //
        // A take too long to hold in memory was recognized from its file,
        // which is therefore whole and answers the same question.
        var heard = samples
        if !hadWords, heard == nil, let readSamples, let file = try? await readableURL(for: recording) {
            heard = try? await withTranscriptionDeadline(recordingReadableDeadline) {
                try await readSamples(file)
            }
        }
        let notice: DictationNotice
        if !hadWords, SilentTakePolicy.heardOnlySilence(heard) {
            await discard(recording.url, session: session)
            notice = DictationNotice(
                kind: .warning,
                message: microphoneName?().map { L10n.tr("Heard only silence from %@.", $0) }
                    ?? L10n.tr("Nothing was recognized, so nothing was inserted."),
                wordsDidNotLand: true
            )
        } else {
            // History needs the take's file, which may still be on its
            // way, and the person who was just told nothing was
            // recognized is about to try again, so the foreground waits
            // only the grace for it. A file that arrives later goes to
            // History on its own. The notice says where the take went
            // only once that is known.
            let started = ContinuousClock.now
            // Even with History off, Ramble keeps wordless sound
            // until quit. A late handover must respect Delete All too.
            if onFinishedTake != nil || onTakeFinished != nil { unfiled[session] = recording.disposition }
            let file = Task { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.recoverySourceURL(for: recording)
            }
            let arrived = try? await withTranscriptionDeadline(recoveryForegroundGrace) {
                await file.result
            }
            if !shouldContinue(session) {
                // Escape: the take is thrown away, wherever its file is.
                recording.disposition.requestDelete()
            }
            // Handed over here, and nothing suspends between this and the
            // notice, so an Escape cannot slip between History taking the
            // take and the person being told.
            let kept: Bool?
            if let arrived {
                kept = keepWordlessTake(
                    arrived, of: recording, leftOutByLock: leftOutByLock, lockCouldNotCheck: lockCouldNotCheck,
                    microphone: microphone,
                    target: target, session: session, since: started
                )
            } else {
                kept = nil
                finishInBackground { [weak self] in
                    let late = await file.result
                    _ = self?.keepWordlessTake(
                        late, of: recording, leftOutByLock: leftOutByLock, lockCouldNotCheck: lockCouldNotCheck,
                        microphone: microphone, target: target, session: session, since: started
                    )
                }
            }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            // Most often the lock was right, and another voice is not news.
            // A lock that could not check anybody is: without a word about it
            // the person would talk into nothing, one take after another.
            if leftOutByLock, !lockCouldNotCheck, kept != false {
                await finishWithoutInsertion(session: session)
                return
            }
            let why = lockCouldNotCheck
                ? L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings.")
                : L10n.tr("Nothing was recognized, so nothing was inserted.")
            let message: String
            switch kept {
            case true? where !lockCouldNotCheck:
                message = historyEndsWithApp?() == true
                    ? L10n.tr("Nothing was recognized. The recording stays only until you quit Ramble.")
                    : L10n.tr("Nothing was recognized. The recording is in Ramble.")
            case false?:
                if case .success? = arrived {
                    message = why + audioIsSaved
                } else if await confirmedAudio(recording.disposition) {
                    message = why + audioIsSaved
                } else {
                    message = why + L10n.tr(" The recording couldn’t be kept.")
                }
            case true?, nil:
                message = why
            }
            notice = DictationNotice(
                kind: lockCouldNotCheck ? .warning : .info, message: message, wordsDidNotLand: true
            )
        }
        let outcome = interruption.map {
            DictationNotice(kind: .failure, message: $0, reason: .recordingInterrupted)
        } ?? notice
        await report(outcome, session: session)
        await cleanup(session: session)
    }

    private func handOverFinishedTake(_ finished: FinishedTake) -> Bool? {
        if !finished.isLate {
            lastTakeWords = finished.words
        }
        if let onFinishedTake {
            return onFinishedTake(finished)
        }
        return onTakeFinished?(
            finished.text,
            finished.audio,
            finished.target,
            finished.leftOutByLock,
            finished.microphone
        )
    }

    /// Hand a take with no words to History, and say whether History kept it.
    ///
    /// With no words the file is all there is, so History must get it whole:
    /// from the take's own writer, which may be slow but holds the disk while
    /// it writes, or else rebuilt from the samples. A take History never got
    /// is not deleted here, whether History refused it or the file never
    /// arrived; it stays where automatic recovery looks, and a file that never
    /// arrived is journaled. After Escape the take was thrown away, not lost.
    ///
    /// Synchronous on purpose: nothing can land between the check for Escape
    /// and History taking its copy.
    private func keepWordlessTake(
        _ file: Result<(url: URL, rebuiltFromPCM: Bool), any Error>,
        of recording: CapturedRecording,
        leftOutByLock: Bool,
        lockCouldNotCheck: Bool,
        microphone: String?,
        target: TargetApplication?,
        session: DictationSessionID,
        since started: ContinuousClock.Instant
    ) -> Bool {
        let thrownAway = recording.disposition.state == .deleteRequested
            || (isCurrent(session) && !shouldContinue(session))
        if thrownAway { unfiled[session] = nil }
        let source: (url: URL, rebuiltFromPCM: Bool)
        switch file {
        case let .success(found):
            source = found
        case let .failure(error):
            if !thrownAway {
                onStageFailure?(.readableFile, started.duration(to: .now), error is TranscriptionTimeout)
            }
            return false
        }
        guard !thrownAway else {
            if source.rebuiltFromPCM { disposer.submit(source.url) }
            return false
        }
        let finished = FinishedTake(
            session: session,
            text: "",
            audio: source.url,
            target: target,
            leftOutByLock: leftOutByLock,
            lockCouldNotCheck: lockCouldNotCheck,
            microphone: microphone,
            words: [],
            isLate: !isCurrent(session)
        )
        guard handOverFinishedTake(finished) == true else {
            // Left where automatic recovery looks. A copy rebuilt from the
            // samples is the whole take, and the writer's partial file beside
            // it would come back as a second, shorter one.
            if source.rebuiltFromPCM { disposer.submit(recording.url) }
            return false
        }
        unfiled[session] = nil
        // History made its own copy; the take and any rebuilt one are needed by nobody after.
        disposer.submit(source.rebuiltFromPCM ? [source.url, recording.url] : [recording.url])
        return true
    }

    private nonisolated static func validatedSpeculative(
        _ speculative: StreamedSegmentRecognizer.SpeculativeResult?,
        samples: [Float],
        consumedSamples: Int,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?
    ) async -> StreamedSegmentRecognizer.SpeculativeResult? {
        guard let speculative,
              SpeechSegmenter.canReuseSpeculative(
                  samples: samples,
                  consumedSamples: consumedSamples,
                  speculativeBaseOffset: speculative.baseOffset,
                  speculativeSampleCount: speculative.sampleCount,
                  minimumSubmissionSamples: minimumTailSamples
              ) else {
            return nil
        }
        let speculativeEnd = speculative.baseOffset + speculative.sampleCount
        guard await verifiedQuietRemainder(
            samples: samples, after: speculativeEnd, contextFloor: consumedSamples,
            hasSpeechAfter: hasSpeechAfter
        ) else { return nil }
        return speculative
    }

    private nonisolated static func tailIsVerifiedSilent(
        samples: [Float],
        consumedSamples: Int,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?
    ) async -> Bool {
        guard SpeechSegmenter.canSkipSilentTail(
            samples: samples,
            consumedSamples: consumedSamples
        ) else {
            return false
        }
        return await verifiedQuietRemainder(
            samples: samples, after: consumedSamples, contextFloor: 0,
            hasSpeechAfter: hasSpeechAfter
        )
    }

    // Both fast paths already rejected peaks at speech level. A quieter
    // ending can still contain words. Nothing may stand out from the room,
    // because the VAD head misses most soft last words, and only its explicit
    // negative result permits dropping audible samples.
    private nonisolated static func verifiedQuietRemainder(
        samples: [Float],
        after cut: Int,
        contextFloor: Int,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?
    ) async -> Bool {
        guard SpeechSegmenter.postCutPeak(in: samples, after: cut)
                >= SpeechSegmenter.Parameters.defaultNeuralVADFloor else { return true }
        guard let hasSpeechAfter else { return false }
        let start = max(contextFloor, cut - 2 * sampleRate)
        let heard = Array(samples[start...])
        guard !SpeechSegmenter.standsOut(in: heard, after: cut - start) else { return false }
        return (try? await hasSpeechAfter(cut - start, heard)) == false
    }

    private enum StreamedEdit: Sendable, Equatable {
        case speakerCut, revision
    }

    // A retry can add a command after the original words. Allow a routine
    // stop at the cut, but preserve questions and internal boundaries
    // (“please send it” and “please. Send it.” have different effects).
    private nonisolated static func keptStreamedWords(_ piece: String, in retry: String) -> Bool {
        let before = piece.lowercased().split(whereSeparator: \.isWhitespace)
        guard let last = before.last else { return true }
        let after = retry.lowercased().split(whereSeparator: \.isWhitespace).prefix(before.count)
        guard let end = after.last, before.dropLast().elementsEqual(after.dropLast()) else { return false }
        func word(_ token: Substring) -> Substring {
            guard let mark = token.last, ".,!".contains(mark) else { return token }
            return token.dropLast()
        }
        return word(last) == word(end)
    }

    /// Put a streamed take together: the pieces already recognized, plus the
    /// tail nobody has looked at yet (or a verified speculative tail already
    /// decoded before key-up).
    ///
    /// The tail is the only decode the person actually waits for, which is the
    /// whole point of the exercise. It is also the one piece that can be too
    /// short to trust on its own — when the key comes up just after a cut —
    /// and in that case the segment before it is taken back and the two are
    /// recognized together rather than shipping a fragment.
    private nonisolated static func joinStreamed(
        texts: [String],
        segmentWords: [[ASRResult.Word]] = [],
        segmentConditioned: [Bool] = [],
        segmentSampleCounts: [Int],
        consumedSamples: Int,
        samples: [Float],
        decodingDuration: TimeInterval = 0,
        speculativeTail: StreamedSegmentRecognizer.SpeculativeResult? = nil,
        skipSilentTail: Bool = false,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?,
        transcribe: @Sendable ([Float]) async throws -> ASRResult,
        verifyPiece: @Sendable ([ASRResult.Word], [Float]) async -> VoiceLockWordFilterResult,
        edit: MeasurementBox<StreamedEdit>
    ) async throws -> ASRResult {
        guard consumedSamples >= 0, consumedSamples <= samples.count,
              texts.count == segmentSampleCounts.count,
              segmentSampleCounts.allSatisfy({ $0 > 0 }),
              segmentSampleCounts.reduce(0, +) == consumedSamples else {
            throw ASREngineError.unsupportedAudioFormat("incomplete streamed recording")
        }
        var pieces = texts
        var tailStart = min(max(0, consumedSamples), samples.count)

        if speculativeTail == nil,
           !skipSilentTail,
           samples.count - tailStart < minimumTailSamples,
           pieces.count == segmentSampleCounts.count,
           let last = segmentSampleCounts.last {
            pieces.removeLast()
            tailStart = max(0, tailStart - last)
        }

        // Bring the final decode into the same timeline as the committed
        // segments. If a short tail replaced the last piece, its old timing
        // and speaker information must go away with it.
        var timings = pieces.indices.map { $0 < segmentWords.count ? segmentWords[$0] : [] }
        var conditioned = pieces.indices.map { $0 < segmentConditioned.count && segmentConditioned[$0] }
        var counts = Array(segmentSampleCounts.prefix(pieces.count))
        let tail: ASRResult?
        if let speculativeTail {
            tail = speculativeTail.result
        } else if !skipSilentTail, tailStart < samples.count {
            tail = try await transcribe(Array(samples[tailStart...]))
        } else {
            tail = nil
        }
        if let tail {
            // A short ending can make the combined decode blank. For a
            // locked take only the original piece can prove whose words
            // these were. A blank retry is never permission to bypass it.
            let index = pieces.count
            var text = tail.text
            var words = tail.words
            if index < texts.count, index < segmentConditioned.count,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !texts[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let previous = index < segmentWords.count ? segmentWords[index] : []
                if !segmentConditioned[index], !tail.usedSpeakerConditioning {
                    text = texts[index]
                    words = previous
                } else if segmentConditioned[index], tail.usedSpeakerConditioning, !previous.isEmpty {
                    let decision = await verifyPiece(previous, Array(samples[tailStart..<consumedSamples]))
                    try Task.checkCancellation()
                    switch decision {
                    case .passThrough(.speakerMatched):
                        text = texts[index]
                        words = previous
                    case let .keepSubset(indices):
                        let allowed = Set(indices)
                        words = previous.indices.filter(allowed.contains).map { previous[$0] }
                        text = words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
                    default: break
                    }
                }
                // A partial or rejected piece can expose an earlier “Send it.”
                // A conditioned take won't go through the later word filter.
                if text != texts[index] || words.count != previous.count {
                    edit.set(.speakerCut)
                } else if consumedSamples < samples.count, let hasSpeechAfter {
                    // Verifying the restored words says nothing about a later
                    // change of mind. Check only the extra audio for speech.
                    let context = min(consumedSamples, 2 * sampleRate)
                    let window = Array(samples[(consumedSamples - context)...])
                    if (try? await hasSpeechAfter(context, window)) != false { edit.set(.revision) }
                }
            } else if index < texts.count, !keptStreamedWords(texts[index], in: text) {
                // Keep the retry's words and timing. Never restore rejected words.
                edit.set(.revision)
            }
            pieces.append(text)
            timings.append(words)
            conditioned.append(tail.usedSpeakerConditioning)
            counts.append(samples.count - tailStart)
        }

        // Work completed before key-up costs no tail wait.
        var processing = speculativeTail == nil ? tail?.processingDuration ?? 0 : 0
        var dispatch = speculativeTail == nil ? tail?.engineDispatchDuration ?? 0 : 0
        var words: [ASRResult.Word]? = []
        var offset = 0
        for index in pieces.indices {
            let end = offset + counts[index]
            // A short phrase can decode to nothing in isolation. Retry only
            // when the detector actually heard speech and no voice profile
            // deliberately excluded it. Keep the original neighbouring text.
            if offset > 0,
               pieces[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let hasSpeechAfter {
                let context = min(offset, 2 * sampleRate)
                let window = Array(samples[(offset - context)..<end])
                let speech = try? await hasSpeechAfter(context, window)
                // Only confirmed silence leaves Return intact. The retry can
                // lose a “don't” across the cut or miss a retraction entirely.
                if speech != false, edit.get() == nil { edit.set(.revision) }
                // Speech after an apparent command can veto it even under
                // Voice Lock. Never retry audio the speaker filter excluded.
                if speech == true, !conditioned[index] {
                    try Task.checkCancellation()
                    let retry = try await transcribe(window)
                    processing += retry.processingDuration
                    dispatch += retry.engineDispatchDuration
                    let boundary = Double(context) / Double(sampleRate)
                    let recovered = retry.words.filter { $0.start >= boundary }
                    timings[index] = shift(recovered, by: -context)
                    pieces[index] = recovered.map(\.text).joined(separator: " ")
                    conditioned[index] = retry.usedSpeakerConditioning
                }
            }
            // Timings only make sense when every nonempty piece supplied them.
            if !pieces[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               timings[index].isEmpty {
                words = nil
            }
            words?.append(contentsOf: shift(timings[index], by: offset))
            offset = end
        }

        let text = pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        // The durations describe the tail, and that is deliberate: they are what
        // the person waited for after letting go of the key. Reporting the sum
        // of every segment would be arithmetically true and describe a wait
        // nobody had. The segments' own engine time is reported beside it, as
        // `engineProcessingTotal`: one still running at key-up is waited for.
        return ASRResult(
            text: text,
            words: words ?? [],
            audioDuration: Double(samples.count) / Double(sampleRate),
            processingDuration: processing,
            engineDispatchDuration: dispatch,
            decodingDuration: decodingDuration,
            melDuration: tail?.melDuration,
            encodeDuration: tail?.encodeDuration,
            decodeDuration: tail?.decodeDuration,
            usedSpeakerConditioning: !conditioned.isEmpty && conditioned.allSatisfy { $0 }
        )
    }

    /// Move a piece's word timings onto the take's clock.
    private nonisolated static func shift(_ words: [ASRResult.Word], by samples: Int) -> [ASRResult.Word] {
        let seconds = Double(samples) / Double(sampleRate)
        return words.map {
            ASRResult.Word(text: $0.text, start: $0.start + seconds, end: $0.end + seconds, confidence: $0.confidence)
        }
    }

    private func finalize(session: DictationSessionID) async {
        let recording: CapturedRecording
        let freezeStarted = ContinuousClock.now
        do {
            guard shouldContinue(session), let expectedURL = activeRecordingURL else {
                await finishWithoutInsertion(session: session)
                return
            }
            recording = try await freezeCapture(session: session, expectedURL: expectedURL)
        } catch let timeout as RecordingFinalizationTimeout where timeout.stage == .freeze {
            guard shouldContinue(session) else {
                await finishWithoutInsertion(session: session)
                return
            }
            onStageFailure?(.captureFreeze, freezeStarted.duration(to: .now), true)
            if let expectedURL = activeRecordingURL {
                let capture = capture
                Task.detached(priority: .userInitiated) {
                    await capture.containRecording(session: session, expectedURL: expectedURL)
                }
            }
            leaveFailedCaptureForRecovery(session)
            let notice = DictationNotice(
                kind: .failure,
                message: await recordingFailure(currentDisposition),
                wordsDidNotLand: true,
                reason: .stopTimedOut
            )
            await report(notice, session: session)
            await cleanup(session: session)
            return
        } catch {
            guard shouldContinue(session) else {
                await finishWithoutInsertion(session: session)
                return
            }
            onStageFailure?(.captureFreeze, freezeStarted.duration(to: .now), false)
            if currentDisposition?.state == .keepInBackground { leaveFailedCaptureForRecovery(session) }
            await fail(session: session, with: .capture(String(describing: error)))
            return
        }
        // The capture is behind us. Marking it here, before any branch below,
        // keeps the stage boundary at the causal event rather than at whatever
        // check happens to run next.
        let freezeCompletedAt = monotonicNow()
        let bufferedSamples = recording.samples

        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }

        // Pressed and immediately released - nothing to recognize. The engine on such
        // records refuse to work, but show an error because of this
        // incorrect: the person simply changed his mind.
        //
        // The recorded audio alone does not tell these two stories apart. The key,
        // held for a dozen seconds against a muted, dead or occupied microphone,
        // gives exactly the same empty recording - and being silent about it means
        // eating up an entire dictated paragraph without a single word of
        // explanation. Therefore, the hold is asked here, and this is the only
        // place where the session needs it.
        guard DictationDurationPolicy.isWorthTranscribing(duration: recording.duration) else {
            // A queued take may open after release or wait for another take
            // to finish. Neither instant measures how long its key was down.
            let held: TimeInterval
            var keyDown: TimeInterval
            if let queuedPress, let stopRequestedAt {
                held = queuedPress.duration(to: stopRequestedAt) / .seconds(1)
                keyDown = held
            } else {
                held = elapsedSeconds()
                keyDown = held
                if let beganAt, let stopSLORequestedAt {
                    keyDown = max(held, beganAt.duration(to: stopSLORequestedAt) / .seconds(1))
                }
            }
            // A touched key has nothing to keep, whatever the room sounds like. After a
            // real hold, a microphone that opened late can still have caught the last word.
            if DictationDurationPolicy.outcomeForShortRecording(held: keyDown) == .reportSilentInput,
               await keepShortSound(recording, session: session) { return }
            let outcome = DictationDurationPolicy.outcomeForShortRecording(held: held)
            await discard(recording.url, session: session)
            switch outcome {
            case .dropSilently:
                await finishWithoutInsertion(session: session)
            case .reportSilentInput:
                let notice = DictationNotice(
                    kind: .failure,
                    message: L10n.tr("The microphone recorded nothing. Check that the right input device is selected and not muted."),
                    reason: .silentInput
                )
                await report(notice, session: session)
                await cleanup(session: session)
            }
            return
        }

        let recognized: ASRResult
        // Stage boundaries for the speed report. Both are plain clock reads on
        // the path that already runs; neither adds a suspension point, a lock,
        // or a reordered call.
        var preparationCompletedAt: ContinuousClock.Instant?
        // The wait for the recording to be written and closed. Local to the
        // take, because it describes this take and nothing else.
        let readableWaitBox = DurationBox()
        // The instant the recognition call is dispatched. Take-scoped because
        // the report is built outside the block that stamps it.
        let dispatchBox = DurationBox()
        let pickedUpBox = DurationBox()
        let workDoneBox = DurationBox()
        let returnedBox = DurationBox()
        let returnFrameBox = MeasurementBox<Bool>()
        let streamedEdit = MeasurementBox<StreamedEdit>()
        let speculativeEngineBox = MeasurementBox<TimeInterval>()
        let stageBox = MeasurementBox<(stage: DictationFailureStage, started: ContinuousClock.Instant)>()
        let fallbackBox = MeasurementBox<(reason: DictationFallbackReason, error: (any Error)?)>()
        let recordStageFailure: (Bool) -> Void = { [self] timedOut in
            if let progress = stageBox.get() {
                onStageFailure?(progress.stage, progress.started.duration(to: .now), timedOut)
            }
        }
        do {
            defer {
                if shouldContinue(session), let fallback = fallbackBox.get() {
                    onRecognitionFallback?(fallback.reason, fallback.error)
                }
            }
            var foregroundEnd = (stopSLORequestedAt ?? .now).advanced(
                by: captureFreezeDeadline + transcriptionDeadline(recording.duration)
            )
            // A residency-managed engine may be cold here; the reload has
            // been running under the person's voice since the keypress.
            // Waiting it out and inserting the words beats abandoning them,
            // so the stop→text promise excludes the reload: the foreground
            // deadline is re-anchored by however long preparation actually
            // took, and only then does the recognition deadline count.
            // `prepareDeadline` stays under the worker's 30 s per-phase
            // watchdog, so a genuinely wedged load surfaces here first and
            // recovery stays with the worker.
            if let prepareForTranscription {
                stageBox.set((.modelPreparation, .now))
                let prepareStarted = ContinuousClock.now
                // A resident engine answers this in microseconds, and flipping
                // the panel to a loading message for every take would be a
                // flicker on the overwhelmingly common path. The wait is
                // announced only once it is long enough for someone to be
                // looking at it, and retracted on every exit.
                let announcement = Task { [weak self, enginePreparationNoticeDelay] in
                    try? await Task.sleep(for: enginePreparationNoticeDelay)
                    guard !Task.isCancelled else { return }
                    self?.beginEngineWaitAnnouncement()
                }
                defer {
                    announcement.cancel()
                    endEngineWaitAnnouncement()
                }
                do {
                    try await withTranscriptionDeadline(prepareDeadline) {
                        try await prepareForTranscription()
                    }
                } catch is TranscriptionTimeout {
                    throw DictationPreparationTimeout()
                }
                foregroundEnd = foregroundEnd.advanced(
                    by: prepareStarted.duration(to: .now)
                )
                preparationCompletedAt = monotonicNow()
            }
            // The deadline stands between the person and a wedged engine: a
            // CoreML prediction stuck on a dead system service ignores
            // cancellation and would hold "Transcribing…" forever.
            let inferenceBudget = try remainingBudget(
                until: foregroundEnd,
                stageMaximum: transcriptionDeadline(recording.duration)
            )
            // Stamped on this side of the deadline wrapper. Everything between
            // here and the engine's own clock is transport: hopping executors,
            // entering an actor, waiting for a thread. That span held the whole
            // of every slow take and had no number, because every previous
            // stamp sat past it.
            let dispatchedAt = monotonicNow()
            stageBox.set((.recognition, .now))
            let clockNow = monotonicNow
            // The explicit type is load-bearing. If this closure inherited
            // MainActor isolation, the return hop would become a plausible zero.
            let streamed = streamedSegments
            let consumedSamples = recording.consumedSampleCount
            let hasSpeechAfter = self.hasSpeechAfter
            // Runs under the same deadline as the combined recognition.
            let verifyPiece: @Sendable ([ASRResult.Word], [Float]) async -> VoiceLockWordFilterResult = {
                [filterVoiceLockWords] words, samples in
                guard let filterVoiceLockWords else { return .unavailable }
                return await filterVoiceLockWords(words) { samples }
            }
            let framedRecognition: @Sendable () async throws -> ASRResult = {
                [transcribe, transcribeSamples, readSamples, streamed, consumedSamples, hasSpeechAfter] in
                pickedUpBox.set(dispatchedAt.duration(to: clockNow()))
                defer {
                    returnFrameBox.set(pthread_main_np() != 0)
                    returnedBox.set(dispatchedAt.duration(to: clockNow()))
                }
                return try await withTranscriptionDeadline(inferenceBudget) {
                    // The moment the pool actually picked this up. Everything
                    // before it is the hop off the main actor; everything after is
                    // reaching the engine. `transport` covered both as one number,
                    // and the two need different remedies — so they are separated
                    // before either is attempted.
                    // Covers memory, file and error exits. Catch paths return
                    // without reading this because timed-out work may finish later.
                    defer { workDoneBox.set(dispatchedAt.duration(to: clockNow())) }
                    if let transcribeSamples, let bufferedSamples, !bufferedSamples.isEmpty {
                        // If new speech arrived after the speculative cut right
                        // before freeze, cancel the stale speculative run now so
                        // `ore_session_set_abort` stops it in 10–15 ms instead of
                        // waiting for it to finish.
                        streamed?.cancelSpeculativeIfInvalid(
                            for: bufferedSamples,
                            consumedSamples: consumedSamples,
                            minimumSubmissionSamples: Self.minimumTailSamples
                        )
                        // Whatever was recognized while the person was still
                        // talking. `finish` waits for committed segments and any
                        // still-valid speculative decode already in flight.
                        let outcome = await streamed?.finish()
                        if case let .recognized(texts) = outcome {
                            let speculative = await Self.validatedSpeculative(
                                streamed?.finishedSpeculativeResult,
                                samples: bufferedSamples,
                                consumedSamples: consumedSamples,
                                hasSpeechAfter: hasSpeechAfter
                            )
                            if let speculative {
                                speculativeEngineBox.set(speculative.result.processingDuration)
                                return try await Self.joinStreamed(
                                    texts: texts,
                                    segmentWords: streamed?.recognizedWords ?? [],
                                    segmentConditioned: streamed?.recognizedConditioned ?? [],
                                    segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                                    consumedSamples: consumedSamples,
                                    samples: bufferedSamples,
                                    speculativeTail: speculative,
                                    hasSpeechAfter: hasSpeechAfter,
                                    transcribe: transcribeSamples,
                                    verifyPiece: verifyPiece,
                                    edit: streamedEdit
                                )
                            }
                            if !texts.isEmpty {
                                let silentTail = await Self.tailIsVerifiedSilent(
                                    samples: bufferedSamples,
                                    consumedSamples: consumedSamples,
                                    hasSpeechAfter: hasSpeechAfter
                                )
                                return try await Self.joinStreamed(
                                    texts: texts,
                                    segmentWords: streamed?.recognizedWords ?? [],
                                    segmentConditioned: streamed?.recognizedConditioned ?? [],
                                    segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                                    consumedSamples: consumedSamples,
                                    samples: bufferedSamples,
                                    skipSilentTail: silentTail,
                                    hasSpeechAfter: hasSpeechAfter,
                                    transcribe: transcribeSamples,
                                    verifyPiece: verifyPiece,
                                    edit: streamedEdit
                                )
                            }
                        }
                        // A take with no cuts is the ordinary path, not a
                        // fallback; only a failed segment is worth reporting.
                        if case let .failed(error) = outcome {
                            fallbackBox.set((.segmentFailed, error))
                        }
                        // No cuts were made, or a segment failed. Either way the
                        // whole take is recognized here exactly as it always
                        // was — a stream that could not finish costs latency,
                        // never words.
                        return try await transcribeSamples(bufferedSamples)
                    }
                    let readableStart = clockNow()
                    stageBox.set((.readableFile, .now))
                    let url = try await self.readableURL(for: recording)
                    readableWaitBox.set(readableStart.duration(to: clockNow()))
                    stageBox.set((.recognition, .now))
                    // The five-minute PCM cap changes where audio lives, not
                    // which words have already been recognized. Reopen the
                    // complete local WAV and reuse the same prefix/tail join.
                    let outcome = await streamed?.finish()
                    if let transcribeSamples, let readSamples,
                       case let .recognized(texts) = outcome, !texts.isEmpty {
                        let decodingStarted = clockNow()
                        let samples = try await readSamples(url)
                        let decodingDuration = decodingStarted.duration(to: clockNow())
                        try Task.checkCancellation()
                        guard abs(Double(samples.count) - recording.duration * Double(Self.sampleRate)) < 1 else {
                            throw ASREngineError.unsupportedAudioFormat("incomplete file-backed recording")
                        }
                        let speculative = await Self.validatedSpeculative(
                            streamed?.finishedSpeculativeResult,
                            samples: samples,
                            consumedSamples: consumedSamples,
                            hasSpeechAfter: hasSpeechAfter
                        )
                        if let speculative {
                            speculativeEngineBox.set(speculative.result.processingDuration)
                        }
                        let silentTail = speculative == nil
                            ? await Self.tailIsVerifiedSilent(
                                samples: samples,
                                consumedSamples: consumedSamples,
                                hasSpeechAfter: hasSpeechAfter
                            )
                            : false
                        return try await Self.joinStreamed(
                            texts: texts,
                            segmentWords: streamed?.recognizedWords ?? [],
                            segmentConditioned: streamed?.recognizedConditioned ?? [],
                            segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                            consumedSamples: consumedSamples,
                            samples: samples,
                            decodingDuration: Double(decodingDuration.components.seconds)
                                + Double(decodingDuration.components.attoseconds) / 1e18,
                            speculativeTail: speculative,
                            skipSilentTail: silentTail,
                            hasSpeechAfter: hasSpeechAfter,
                            transcribe: transcribeSamples,
                            verifyPiece: verifyPiece,
                            edit: streamedEdit
                        )
                    }
                    if case let .failed(error) = outcome {
                        fallbackBox.set((.segmentFailed, error))
                    }
                    return try await transcribe(url)
                }
            }
            recognized = try await framedRecognition()
            dispatchBox.set(dispatchedAt.duration(to: monotonicNow()))
        } catch let timeout as RecordingFinalizationTimeout where timeout.stage == .readableFile {
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            recordStageFailure(true)
            leaveFailedCaptureForRecovery(session)
            let notice = DictationNotice(
                kind: .failure,
                message: await recordingFailure(recording.disposition),
                wordsDidNotLand: true,
                reason: .recordingFinishTimedOut
            )
            await report(notice, session: session)
            await cleanup(session: session)
            return
        } catch is DictationPreparationTimeout {
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            recordStageFailure(true)
            // A cold generation may still be loading normally. Free the
            // foreground session and keep the take, but do not signal the
            // inference-stall hook: the worker's preparation watchdog owns
            // kill, fencing, and recovery if that load is genuinely wedged.
            recording.disposition.keepInBackground()
            currentDisposition?.keepInBackground()
            let (saved, suffix) = await preserveWithinForegroundGrace(recording, session: session)
            guard shouldContinue(session) else {
                await discard(saved ?? recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            let notice = DictationNotice(
                kind: .failure,
                message: (saved != nil
                    ? L10n.tr("The speech model is still getting ready. This dictation was kept.")
                    : L10n.tr("The speech model isn't ready yet.")) + suffix,
                recoveryAudio: saved,
                reason: .modelNotReady
            )
            await report(notice, session: session)
            await cleanup(session: session)
            return
        } catch is TranscriptionTimeout {
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            recordStageFailure(true)
            // Signal containment at the moment the deadline is known. Recovery
            // file I/O and user feedback must never postpone worker fencing.
            onTranscriptionStall?()
            recording.disposition.keepInBackground()
            currentDisposition?.keepInBackground()
            let (saved, suffix) = await preserveWithinForegroundGrace(recording, session: session)
            guard shouldContinue(session) else {
                await discard(saved ?? recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            let notice = DictationNotice(
                kind: .failure,
                message: L10n.tr("Transcribing took too long and was stopped.") + suffix,
                recoveryAudio: saved,
                reason: .transcriptionStalled
            )
            await report(notice, session: session)
            await cleanup(session: session)
            return
        } catch {
            // A cancellation that came while the engine was running is more important than its failure. Otherwise
            // Escape would leave exactly the trace it gets rid of:
            // the voice and failure message saved for Retry are already on top of that one
            // the session that the person started next.
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            onRecognitionFailure?(error)
            recordStageFailure(false)
            recording.disposition.keepInBackground()
            currentDisposition?.keepInBackground()
            let (saved, suffix) = await preserveWithinForegroundGrace(recording, session: session)
            guard shouldContinue(session) else {
                await discard(saved ?? recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            let notice = DictationNotice(
                kind: .failure,
                message: DictationError.recognition(String(describing: error)).userMessage + suffix,
                recoveryAudio: saved,
                reason: .recognitionFailed
            )
            await report(notice, session: session)
            await cleanup(session: session)
            return
        }

        // Check after each wait: while recognition was in progress, the user
        //could press cancel.
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }

        // t1: the engine returned the text. Removed before all checks below, so that
        // the number did not hit our own branch.
        let recognizedAt = monotonicNow()
        // Diagnostic timing is frozen with this exact take. Reading mutable
        // capture state here used to add an actor wait after ASR and let an old
        // session resume inside the next one.
        let microphoneStartup = recording.startupLatency
        let microphone = recording.microphone
        if let place = targetApplication?.reportedLate?() { targetApplication = place }
        let insertionTarget = targetApplication
        // Recognition owns everything after preparation; without a preparation
        // hook it owns everything after the freeze. `stopRequestedAt` is set on
        // every path that reaches here, so the freeze stage is never guessed.
        let recognitionStartedAt = preparationCompletedAt ?? freezeCompletedAt
        // Zero unless the take was actually cut, which is what the log needs to
        // distinguish "fast because it was short" from "fast because most of it
        // was already done".
        let streamedSegmentCount = streamedSegments?.recognizedCount ?? 0
        let engineTotal = recognized.processingDuration
            + (streamedSegments?.recognizedProcessingDuration ?? 0)
            + (speculativeEngineBox.get() ?? 0)
        let phases = stopRequestedAt.map { stopMark in
            DictationPhaseBreakdown(
                captureFreeze: stopMark.duration(to: freezeCompletedAt),
                enginePreparation: preparationCompletedAt.map {
                    freezeCompletedAt.duration(to: $0)
                },
                recognition: recognitionStartedAt.duration(to: recognizedAt),
                engineProcessing: recognized.processingDuration > 0
                    ? .seconds(recognized.processingDuration)
                    : nil,
                engineProcessingTotal: engineTotal > 0 ? .seconds(engineTotal) : nil,
                engineMel: recognized.melDuration.map { .seconds($0) },
                engineEncode: recognized.encodeDuration.map { .seconds($0) },
                engineDecode: recognized.decodeDuration.map { .seconds($0) },
                engineQueueing: recognized.queueingDuration > 0
                    ? .seconds(recognized.queueingDuration)
                    : nil,
                audioDecoding: recognized.decodingDuration > 0
                    ? .seconds(recognized.decodingDuration)
                    : nil,
                recordingReadable: readableWaitBox.get(),

                // What it cost to reach the engine at all, engine time removed.
                // A large number here means the work was waiting, not working.
                // How long the hop off the main actor took on its own.
                executorHandover: pickedUpBox.get(),
                poolReturn: Self.positiveDifference(
                    later: returnedBox.get(),
                    earlier: workDoneBox.get()
                ),
                mainActorReturn: Self.positiveDifference(
                    later: dispatchBox.get(),
                    earlier: returnedBox.get()
                ),
                engineDispatch: recognized.engineDispatchDuration > 0
                    ? .seconds(recognized.engineDispatchDuration)
                    : nil,
                returnFrameWasMainThread: returnFrameBox.get(),
                engineTransport: {
                    guard let whole = dispatchBox.get() else { return nil }
                    let inside = recognized.processingDuration
                    let outside = (Double(whole.components.seconds)
                        + Double(whole.components.attoseconds) / 1e18) - inside
                    return outside > 0 ? .seconds(outside) : nil
                }(),
                lostAudio: recording.lostAudio,
                audioDuration: .seconds(recognized.audioDuration),
                streamedSegments: streamedSegmentCount
            )
        }

        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }

        var effectiveText = recognized.text
        var effectiveWords = recognized.words
        var suppressedByVoiceLock = false
        var lockCouldNotCheck = false
        // Heard through the person's own voice, the take may be missing words
        // nobody counted.
        let edit = streamedEdit.get()
        var speakerCut = edit == .speakerCut
        var wordsLeftOut = recognized.usedSpeakerConditioning || speakerCut
        let voiceLockFiltered: Bool
        // When native TS-FastConformer in-encoder conditioning already ran on
        // this take, bypass post-hoc Viterbi word deletion so real-room owner
        // speech is preserved intact. Legacy v3/v4 models (and unenrolled v5
        // takes) keep post-hoc Voice Lock / background enrollment verbatim.
        if let filterVoiceLockWords,
           !recognized.usedSpeakerConditioning,
           !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            voiceLockFiltered = true
            let capturedSamples = bufferedSamples
            let readSamples = self.readSamples
            let readableDeadline = recordingReadableDeadline
            let provide: @Sendable () async -> [Float]? = {
                if let capturedSamples, !capturedSamples.isEmpty {
                    return capturedSamples
                }
                guard let readSamples,
                      let file = try? await withTranscriptionDeadline(readableDeadline, operation: {
                          try await recording.readableURL()
                      }) else {
                    return nil
                }
                return try? await withTranscriptionDeadline(readableDeadline) {
                    try await readSamples(file)
                }
            }
            let filterResult = (try? await withTranscriptionDeadline(transcriptionDeadline(recording.duration)) {
                await filterVoiceLockWords(recognized.words, provide)
            }) ?? .unavailable
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            switch filterResult {
            case .passThrough:
                break
            case .suppressAll:
                suppressedByVoiceLock = true
            case .unavailable:
                suppressedByVoiceLock = true
                lockCouldNotCheck = true
            case let .keepSubset(keptIndices):
                let keptWords = keptIndices.compactMap { idx in
                    idx >= 0 && idx < recognized.words.count ? recognized.words[idx] : nil
                }
                let keptText = keptWords
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if keptText.isEmpty {
                    suppressedByVoiceLock = true
                } else {
                    effectiveText = keptText
                    effectiveWords = keptWords
                    wordsLeftOut = wordsLeftOut || keptWords.count < recognized.words.count
                    speakerCut = speakerCut || wordsLeftOut || keptText != recognized.text
                }
            }
        } else {
            voiceLockFiltered = false
        }

        // A locked take is final. Never retry it with the speaker filter off
        // or route rejected words through cleanup, History or paste recovery.
        // The lock can miss its own person (a whisper, a cold, a microphone
        // that changed halfway), so the sound itself stays in History.
        if suppressedByVoiceLock || (recognized.usedSpeakerConditioning &&
            recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            await endWordlessTake(
                recording, samples: bufferedSamples, target: insertionTarget, session: session,
                leftOutByLock: true, hadWords: suppressedByVoiceLock, lockCouldNotCheck: lockCouldNotCheck
            )
            return
        }

        // A long pause after a sentence marks a paragraph; the pipeline decides
        // whether the app the words are going to wants one.
        let marked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
        // A speaker cut, a revised ending or a known microphone gap can
        // remove “don't” or the end of a question. Keep “Send it” in the draft.
        // Conditioning by itself and devices without a gap counter are unchanged.
        let destination = pipeline(insertionTarget)
        let missingAudio = (recording.lostAudio ?? .zero) > .zero
        let activePipeline = speakerCut || edit == .revision || missingAudio ? destination.withoutReturn : destination
        var run: TextPipeline.Run
        if let scoreSpan, streamedSegmentCount == 0, !effectiveWords.isEmpty, recognized.audioDuration <= 30.0 {
            let timedWords = effectiveWords.map {
                TimedWordSpan(
                    text: $0.text,
                    startMs: Int64(($0.start * 1000.0).rounded()),
                    endMs: Int64(($0.end * 1000.0).rounded())
                )
            }
            run = await Task.detached(priority: .userInitiated) {
                activePipeline.run(marked, timedWords: timedWords, scoreSpan: scoreSpan)
            }.value
        } else if marked.utf8.count > Self.longText {
            // The longer the take the longer this is, and meanwhile the window
            // and the capsule have to answer.
            run = await Task.detached(priority: .userInitiated) { activePipeline.run(marked) }.value
        } else {
            run = activePipeline.run(marked)
        }
        // Meanwhile the take may have been cancelled, and what waits to change
        // the text may belong to the next one.
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        let processed = run.output
        if processed.text.isEmpty, !effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Words were heard and cleanup left nothing: a take that was only a
            // correction or only hesitation. That is not a failure, so no alarm
            // — and the take stays in History with what was heard, so a
            // take-back the person did not mean can be undone.
            await archiveTake(
                effectiveText, recording: recording, session: session, target: insertionTarget,
                words: effectiveWords, leftOutByLock: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck
            )
            let notice = DictationNotice(
                kind: .info,
                message: L10n.tr("Nothing left to insert after cleanup."),
                wordsDidNotLand: false
            )
            await end(session, saying: notice)
            return
        }
        guard !processed.text.isEmpty else {
            await endWordlessTake(recording, samples: bufferedSamples, target: insertionTarget, session: session)
            return
        }

        if !voiceLockFiltered, let evaluateVoiceLock {
            let capturedSamples = bufferedSamples
            let readSamples = self.readSamples
            let readableDeadline = recordingReadableDeadline
            let decision = await evaluateVoiceLock {
                if let capturedSamples, !capturedSamples.isEmpty {
                    return capturedSamples
                }
                guard let readSamples,
                      let file = try? await withTranscriptionDeadline(readableDeadline, operation: {
                          try await recording.readableURL()
                      }) else {
                    return nil
                }
                return try? await withTranscriptionDeadline(readableDeadline) {
                    try await readSamples(file)
                }
            }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            if case .suppressStranger = decision {
                await endWordlessTake(
                    recording, samples: bufferedSamples, target: insertionTarget, session: session,
                    leftOutByLock: true, hadWords: true
                )
                return
            }
        }

        var finalOutput = processed
        if let transform = transformBeforeInsert {
            transformBeforeInsert = nil
            do {
                let rewritten = try await transform(processed.text, insertionTarget)
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return
                }
                let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
                let revision = rewritten.trimmingCharacters(in: edges)
                guard !revision.isEmpty,
                      revision.caseInsensitiveCompare(processed.text.trimmingCharacters(in: edges)) != .orderedSame
                else { throw OnDeviceIntelligenceError.emptyOutput }
                finalOutput = TextPipeline.Output(text: rewritten, command: nil)
                // Copy Last must use what replaced the selection, never the instruction.
                run = TextPipeline.Run(output: finalOutput, provenance: PipelineProvenance(
                    afterDictionary: rewritten, finalText: rewritten, spans: ProtectedSpanDetector.detect(in: rewritten)
                ))
            } catch {
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return
                }
                await archiveTake(
                    processed.text, recording: recording, session: session, target: insertionTarget,
                    words: effectiveWords, leftOutByLock: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck,
                    failedEdit: true
                )
                let notice = DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn't edit the selection: %@", error.localizedDescription),
                    wordsDidNotLand: true
                )
                await end(session, saying: notice)
                return
            }
        }

        // While that wait lasts, a press begins the next take as in recognition,
        // and these words then wait for its key to come up.
        await inserter.waitOutAClick()
        await handOverToTheNextTake()
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        let outcome = await insert(
            finalOutput,
            provenance: run.provenance,
            recognizedAt: recognizedAt,
            microphoneStartup: microphoneStartup,
            microphone: microphone,
            phases: phases,
            target: insertionTarget,
            session: session
        )
        guard case let .ended(notice) = outcome else {
            await discard(recording.url, session: session)
            return
        }
        await archiveTake(
            finalOutput.text, recording: recording, session: session, target: insertionTarget,
            words: effectiveWords, leftOutByLock: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck
        )
        if notice?.recoverableText != nil, shouldContinue(session) {
            pendingRecoveryFile = unfiled[session]
        }
        // A press that only ended the wait for a paste nobody read is no take.
        if notice?.insertionFailure == .pasteNotRead, let last = nextTakes.last, case .taken = last.microphone {
            forgetNextTake(at: nextTakes.count - 1)
        }
        await end(session, saying: notice)
    }

    /// Paste can use the in-memory samples immediately. History needs
    /// a closed, readable file and must confirm the copy before disposal.
    private func archiveTake(
        _ text: String, recording: CapturedRecording, session: DictationSessionID,
        target: TargetApplication?, words: [ASRResult.Word], leftOutByLock: Bool, lockCouldNotCheck: Bool,
        failedEdit: Bool = false
    ) async {
        let wantsAudio = (onFinishedTake != nil || onTakeFinished != nil)
            && (failedEdit || historyEndsWithApp?() != true)
        let microphone = takeMicrophone?()
        let source = wantsAudio ? try? await recoverySourceURL(for: recording) : nil
        guard shouldContinue(session), recording.disposition.state != .deleteRequested else {
            recording.disposition.requestDelete()
            return
        }
        // A failed edit left no words in the field. With History off the
        // host keeps just the sound until quit, as for an unrecognized take.
        let temporary = failedEdit && historyEndsWithApp?() == true
        let kept = handOverFinishedTake(FinishedTake(
            session: session, text: temporary ? "" : text, audio: source?.url ?? recording.url, target: target,
            leftOutByLock: leftOutByLock, lockCouldNotCheck: lockCouldNotCheck, microphone: microphone,
            words: temporary ? [] : words.map { WordTimestamp(text: $0.text, start: $0.start, end: $0.end) },
            isLate: false, hasWholeAudio: source != nil
        ))
        if wantsAudio && historyEndsWithApp?() != true && kept != true {
            // Keep the best available file for the existing recovery scan.
            unfiled[session] = recording.disposition
            recording.disposition.keepInBackground()
            if source?.rebuiltFromPCM == true { disposer.submit(recording.url) }
        } else if wantsAudio, source == nil, kept == true {
            // History has the text. A late rebuild can still register a new path.
            retire(recording.disposition)
        } else if let source, source.rebuiltFromPCM {
            disposer.submit([source.url, recording.url])
        } else {
            await discard(recording.url, session: session)
        }
    }

    /// The end of a take that produced text, once its owner has kept it: one
    /// notice, with whatever the owner adds to it, then cleanup.
    private func end(_ session: DictationSessionID, saying notice: DictationNotice?) async {
        if let said = amendTakeNotice.map({ $0(notice) }) ?? notice {
            await report(said, session: session)
        }
        await cleanup(session: session)
    }

    /// How an insertion attempt left its take.
    private enum InsertionOutcome {
        /// The take is over. It says this, or nothing when the words landed.
        case ended(DictationNotice?)
        /// The session was cancelled or replaced; whoever did that ends it.
        case abandoned
    }

    /// Collect a speed report and send it outside.
    ///
    /// Without the release mark, there is no report at all: counting “stop → text” is not from
    /// what, but to show a number calculated from something else is to lie.
    private func reportSpeed(
        recognizedAt: ContinuousClock.Instant,
        marks: InsertionMarks,
        microphoneStartup: Duration?,
        microphone: TakeMicrophone?,
        phases: DictationPhaseBreakdown?
    ) {
        guard let onSpeed, let stopRequestedAt else { return }
        onSpeed(
            DictationSpeedReport(
                toRecognizedText: stopRequestedAt.duration(to: recognizedAt),
                toPasteDispatched: marks.pasteDispatchedAt.map { stopRequestedAt.duration(to: $0) },
                toClipboardRestored: marks.clipboardRestoredAt.map { stopRequestedAt.duration(to: $0) },
                toFirstRead: marks.firstReadAt.map { stopRequestedAt.duration(to: $0) },
                microphoneStartup: microphoneStartup,
                microphone: microphone,
                phases: phases
            )
        )
    }

    private func insert(
        _ output: TextPipeline.Output,
        provenance: PipelineProvenance,
        recognizedAt: ContinuousClock.Instant,
        microphoneStartup: Duration?,
        microphone: TakeMicrophone?,
        phases: DictationPhaseBreakdown?,
        target: TargetApplication?,
        session: DictationSessionID
    ) async -> InsertionOutcome {
        guard shouldContinue(session) else { return .abandoned }
        state = .inserting
        // Cmd+V is the meaningful completion feedback. Do not leave a redundant
        // “Inserting” panel over the destination application while the inserter
        // waits for it to read the paste and puts the clipboard back.
        dismissOverlay(session: session)

        // Last point where cancellation is still possible. Then the event goes into
        // someone else's application and does not respond.
        guard shouldContinue(session) else {
            await finishWithoutInsertion(session: session)
            return .abandoned
        }

        let marks: InsertionMarks
        do {
            let inserter = inserter
            let deadline = insertionDeadline + inserter.extraTime(for: output.text, into: target)
            marks = try await withTranscriptionDeadline(deadline) {
                try await inserter.insertReportingMarks(output.text, into: target)
            }
        } catch is TranscriptionTimeout {
            guard shouldContinue(session) else { return .abandoned }
            return .ended(insertionTimeoutNotice(text: output.text))
        } catch {
            guard shouldContinue(session) else { return .abandoned }
            return .ended(insertionFailureNotice(error, text: output.text))
        }

        // Paste may already be irreversible, but a late completion from an old
        // session must not mutate callbacks, history, UI, or the next session.
        guard shouldContinue(session) else { return .abandoned }
        onTextInserted?(output.text)
        // Origin - only after a successful insertion: unsuccessful insertion does not
        // “what the person saw” and “copy verbatim” she has nothing to give.
        onDictationCompleted?(provenance)
        reportSpeed(
            recognizedAt: recognizedAt,
            marks: marks,
            microphoneStartup: microphoneStartup,
            microphone: microphone,
            phases: phases
        )

        // The click is parsed separately from the insertion intentionally. These are different
        // system calls, and the second one fails when the first one is alive - for example,
        // when the user never released the modifier.
        if output.command == .pressReturn {
            do {
                let inserter = inserter
                try await withTranscriptionDeadline(returnDeadline) {
                    try await inserter.pressReturn(into: target)
                }
            } catch {
                await goBack(marks, from: target)
                guard shouldContinue(session) else { return .abandoned }
                return .ended(returnFailureNotice())
            }
        }
        await goBack(marks, from: target)
        guard shouldContinue(session) else { return .abandoned }
        return .ended(nil)
    }

    /// The words went to the window they were started in, and the person was
    /// looking at another one: give it back. A system call that hangs must not
    /// hold the next dictation.
    private func goBack(_ marks: InsertionMarks, from target: TargetApplication?) async {
        guard let lookedAt = marks.lookedAt else { return }
        let inserter = inserter
        try? await withTranscriptionDeadline(returnDeadline) {
            await inserter.goBack(to: lookedAt, from: target)
        }
    }

    /// The system edge did not return, so we cannot truthfully claim either
    /// success or failure: a synchronous event post may have crossed its
    /// irreversible boundary before the watchdog fired. Keep a copy and tell
    /// the person exactly that, while freeing the next dictation immediately.
    private func insertionTimeoutNotice(text: String) -> DictationNotice {
        pendingRecoveryFile = nil
        pendingRecovery = RecoveredDictation(text: text)
        return DictationNotice(
            kind: .warning,
            message: L10n.tr("The paste couldn't be confirmed in time. Your words are waiting and may already be in place."),
            recoverableText: text,
            wordsDidNotLand: true
        )
    }

    /// The text was inserted, but pressing Return failed.
    ///
    /// The general denial thread would lie twice here: it would say “the text is not
    /// inserted" when it is in place, and would save a second copy of the dictated
    /// to disk. The private tool does not add up what is said without reason.
    private func returnFailureNotice() -> DictationNotice {
        DictationNotice(
            kind: .warning,
            message: L10n.tr("The text was inserted, but pressing Return failed.")
        )
    }

    /// The text was recognized, but it was not possible to insert it - we save it so that it does not disappear.
    private func insertionFailureNotice(_ error: Error, text: String) -> DictationNotice {
        pendingRecoveryFile = nil
        pendingRecovery = RecoveredDictation(text: text)

        let message: String
        if let insertion = error as? TextInsertionError {
            switch insertion {
            case .secureInputActive:
                // Sent and read by nobody while typing is protected. The
                // words wait, and a tap copies them for the person's own ⌘V.
                message = L10n.tr("Didn't paste while typing is protected. Your words are waiting.")
            case .insertionInProgress:
                message = L10n.tr("A previous paste is still finishing. Your words are waiting.")
            case .clipboardRestoreFailed:
                // Nothing was pasted and what the person had copied is gone:
                // both are theirs to know.
                message = L10n.tr("The words couldn't be pasted, and the previous clipboard couldn't be restored. Your words are waiting.")
            default:
                message = L10n.tr("The words couldn't be pasted. They are waiting.")
            }
        } else {
            message = L10n.tr("The words couldn't be pasted. They are waiting.")
        }

        return DictationNotice(
            kind: .warning,
            message: message,
            recoverableText: text,
            wordsDidNotLand: true,
            reason: (error as? TextInsertionError)?.failureReason ?? .pasteFailed,
            insertionFailure: error as? TextInsertionError
        )
    }

    // MARK: - Pause

    /// Keep what is said from now on out of the take, or let it in again.
    /// `false` when nothing is being recorded or the microphone cannot pause.
    public func setPaused(_ paused: Bool) -> Bool {
        guard state == .listening else { return false }
        return capture.setPaused(paused)
    }

    // MARK: - Cancel

    private func endLiveWords() {
        liveWords?.stop()
        liveWords = nil
        onLiveWordsChange?(nil)
    }

    /// Cancel dictation.
    public func cancel() {
        // What was said last is taken back first. The take before it goes on.
        if let index = nextTakes.indices.last {
            cancelNextTake(at: index)
            return
        }
        guard DictationStopPolicy.canCancel(state: state) else { return }
        cancelCurrentTake()
    }

    /// Delete All reaches a key-up even if the writer, recognizer or paste
    /// has not answered. It leaves an open microphone and published items alone.
    public func deleteStoppedTakes() {
        pendingRecovery = nil
        pendingRecoveryFile = nil
        for file in unfiled.values { retire(file) }
        unfiled.removeAll()
        for index in nextTakes.indices.reversed() where !nextTakes[index].isOpen {
            cancelNextTake(at: index)
        }
        if state == .transcribing || state == .inserting || deferredStopRequested {
            cancelCurrentTake()
        }
    }

    private func cancelCurrentTake() {
        streamedSegments?.cancel()
        endLiveWords()
        onLivePreviewChange?(nil)

        // The order is important: first the flag, then cancel the task. Canceling a task does not
        // interrupts an already ongoing wait, and the flag is checked after each of them.
        cancellationRequested = true
        currentDisposition?.requestDelete()
        if let session = currentSession { activeRecoveryTickets[session]?.requestDelete() }
        finalizationTask?.cancel()

        guard let session = currentSession else { return }
        let recordingURL = activeRecordingURL
        let capture = capture
        Task.detached(priority: .userInitiated) {
            await capture.abortRecording(session: session, expectedURL: recordingURL)
        }
        // Filesystem/AVAudio containment is session-scoped and continues in
        // the background. It must never own the controller's return to idle.
        Task { [weak self] in
            await self?.finishWithoutInsertion(session: session)
        }
    }

    /// The recording failed on its own - for example, the disk ran out of space.
    ///
    /// This is not a cancellation: the user did not click anything and continues to talk.
    /// Therefore, we stop immediately and explain the reason, and do not wait until he
    /// finishes a phrase that there is nowhere to write down.
    public func interrupt(reason message: String) {
        guard let session = currentSession else { return }
        interrupt(session: session, reason: message)
    }

    /// Token-scoped live failure delivery. Validation happens at the final
    /// MainActor mutation point, after every observer/queue hop.
    public func interrupt(session: DictationSessionID, reason message: String) {
        if loseNextTake(session, to: .interrupt(message)) { return }
        guard isCurrent(session) else { return }
        guard state == .preparing || state == .listening else { return }
        guard finalizationTask == nil else { return }

        cancellationRequested = true
        leaveFailedCaptureForRecovery(session)
        markStopRequested()
        let notice = DictationNotice(kind: .failure, message: message, reason: .captureInterrupted)
        let recordingURL = activeRecordingURL
        let task = Task { [weak self] in
            guard let self else { return }
            let capture = self.capture
            Task.detached(priority: .userInitiated) {
                await capture.containRecording(session: session, expectedURL: recordingURL)
            }
            guard !Task.isCancelled, self.isCurrent(session) else {
                await self.finishWithoutInsertion(session: session)
                return
            }
            // Through `report`: the interruption loses the words, and the
            // person mid-sentence learns of it by ear like any other loss.
            // Capture is already detached; feedback cannot keep the mic on.
            await self.report(notice, session: session, allowCancellation: true)
            await self.finishWithoutInsertion(session: session)
        }
        finalizationTask = task
        state = .transcribing
    }

    /// The microphone of one take disappeared. Token-scoped like `interrupt`:
    /// the report hops threads, and a late one must not end the next take.
    public func preserveActiveRecording(session: DictationSessionID, reason message: String) {
        if loseNextTake(session, to: .preserve(message)) { return }
        guard isCurrent(session) else { return }
        preserveActiveRecording(reason: message)
    }

    /// System permission or device disappeared while recording.
    /// Close the WAV and save it for an explicit Retry/Delete without trying
    /// recognize or insert into an already untrusted system state.
    public func preserveActiveRecording(reason message: String) {
        guard state == .preparing || state == .listening else { return }
        if state == .preparing {
            guard finalizationTask == nil, let session = currentSession else { return }
            cancellationRequested = true
            leaveFailedCaptureForRecovery(session)
            markStopRequested()
            let notice = DictationNotice(kind: .failure, message: message, reason: .recordingInterrupted)
            let recordingURL = activeRecordingURL
            let task = Task { [weak self] in
                guard let self else { return }
                let capture = self.capture
                Task.detached(priority: .userInitiated) {
                    await capture.containRecording(session: session, expectedURL: recordingURL)
                }
                guard !Task.isCancelled, self.isCurrent(session) else {
                    await self.finishWithoutInsertion(session: session)
                    return
                }
                // Through `report`, not around it: the notice must carry the
                // attention sound like every other surfaced failure.
                await self.report(notice, session: session, allowCancellation: true)
                await self.finishWithoutInsertion(session: session)
            }
            finalizationTask = task
            state = .transcribing
            return
        }
        guard finalizationTask == nil else { return }

        guard let session = currentSession else { return }
        currentDisposition?.keepInBackground()
        markStopRequested()
        let task = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else {
                await self.cleanup(session: session)
                return
            }
            let recording: CapturedRecording?
            do {
                guard let expectedURL = self.activeRecordingURL else {
                    throw AudioCaptureError.notRecording
                }
                recording = try await self.freezeCapture(
                    session: session,
                    expectedURL: expectedURL
                )
            } catch {
                recording = nil
                self.leaveFailedCaptureForRecovery(session)
                let capture = self.capture
                let expectedURL = self.activeRecordingURL
                Task.detached(priority: .userInitiated) {
                    await capture.containRecording(
                        session: session,
                        expectedURL: expectedURL
                    )
                }
            }

            // While the file was closing, the person could press Escape. From now on
            // dictation has one outcome - cancellation, and it is more important than salvation: closed
            // WAV will no longer delete the recording interruption, and the saved one would go into the folder
            // repeat contrary to the promise “the canceled dictation is deleted.” At the same time
            // keep quiet: the failure message would fall on top of the session that
            // the man started next.
            guard !Task.isCancelled else {
                if let recording { await self.discard(recording.url, session: session) }
                await self.cleanup(session: session)
                return
            }

            let notice: DictationNotice
            if let recording,
               !DictationDurationPolicy.isWorthTranscribing(duration: recording.duration) {
                if await self.keepShortSound(recording, session: session, interruption: message) { return }
                await self.discard(recording.url, session: session)
                notice = DictationNotice(kind: .failure, message: message, reason: .recordingInterrupted)
            } else {
                var saved: URL?
                var suffix = L10n.tr(" The recording couldn't be kept.")
                if let recording {
                    let outcome = await self.preserveWithinForegroundGrace(
                        recording,
                        session: session
                    )
                    saved = outcome.saved
                    suffix = outcome.suffix
                    guard !Task.isCancelled else {
                        await self.discard(saved ?? recording.url, session: session)
                        await self.cleanup(session: session)
                        return
                    }
                }
                notice = DictationNotice(
                    kind: .failure,
                    message: message + suffix,
                    recoveryAudio: saved,
                    reason: .recordingInterrupted
                )
            }
            await self.report(notice, session: session)
            await self.cleanup(session: session)
        }
        finalizationTask = task
        state = .transcribing
    }

    // MARK: - Completion

    /// Is the session for which the wait began still ongoing?
    private func isCurrent(_ session: DictationSessionID) -> Bool { session == currentSession }

    /// Bytes of a text that is cleaned beside the main thread: about two minutes
    /// of talk.
    private static let longText = 2_000

    private func shouldContinue(_ session: DictationSessionID) -> Bool {
        guard isCurrent(session) else { return false }
        return DictationFinalizationPolicy.shouldContinue(
            state: state,
            cancellationRequested: cancellationRequested,
            taskCancelled: Task.isCancelled
        )
    }

    private func fail(session: DictationSessionID, with error: DictationError) async {
        // There is no reason to show the failure of a canceled session: the person has already closed it, but
        // the message would fall on top of the one that is going now.
        guard isCurrent(session), !cancellationRequested else { return }

        let notice = DictationNotice(kind: .failure, message: error.userMessage, reason: error.failureReason)
        await report(notice, session: session)
        await cleanup(session: session)
    }

    private func finishWithoutInsertion(session: DictationSessionID) async {
        await cleanup(session: session)
    }

    /// Cleaning after the session is in strict order.
    ///
    /// The microphone is muted here and only here: the promise “the recording indicator is not
    /// lit while we are not listening" relies on the fact that this method is called
    /// on each completion path, including errors and cancellation.
    ///
    /// You can only clean up your own session: the tail of the previous one,
    /// woke up after cancellation, otherwise he would have extinguished the new one already in progress.
    private func cleanup(session: DictationSessionID) async {
        guard isCurrent(session) else { return }
        streamedSegments?.cancel()
        streamedSegments = nil
        endLiveWords()
        onLivePreviewChange?(nil)
        transformBeforeInsert = nil

        // Issue the terminal HUD command while N is still current, then make
        // its identity terminal before publishing any externally observable
        // idle state. An idle observer is allowed to start N+1 synchronously.
        dismissOverlay(session: session)
        // User cancellation already changed both dispositions synchronously in
        // `cancel()`. Technical containment also sets `cancellationRequested`
        // to stop recognition, but it must keep the raw take; never infer file
        // deletion from this transient control-flow flag.
        activeRecoveryTickets[session] = nil
        cancelMicrophoneStartWatchdog()
        beganAt = nil
        currentSession = nil
        currentDisposition = nil
        finalizationTask = nil
        deferredStopRequested = false
        cancellationRequested = false
        isHandsFree = false
        isHandsFreeActive = false
        targetApplication = nil
        recordingStartedAt = nil
        activeRecordingURL = nil
        // The release mark is reset along with the rest of the session state.
        // Otherwise, t0 of the canceled dictation would flow into the next one, and it would report
        // would be about time, including someone else's waiting.
        stopRequestedAt = nil
        stopSLORequestedAt = nil
        recordingAhead = nil
        recordingEndedAt = nil
        queuedPress = nil
        followedAnotherTake = false
        // The next session starts able to sound again.
        hasSoundedThisSession = false
        state = .idle
        giveBackMicrophone(session)
        runNextTake()
    }

    private func elapsedSeconds() -> TimeInterval {
        guard let recordingStartedAt else { return 0 }
        return max(0, (recordingEndedAt ?? now()).timeIntervalSince(recordingStartedAt))
    }

    // MARK: - The next take

    /// The key went down while the last take is still written. The microphone
    /// opens now, and everything else waits until that take is over.
    private func beginNextTake(handsFree: Bool, target: TargetApplication?) {
        let take = NextTake(
            session: DictationSessionID(),
            disposition: RecordingDisposition(dispose: { [disposer] in disposer.submit($0) }),
            beganAt: .now,
            pressedAt: monotonicNow(),
            target: target,
            isHandsFree: handsFree
        )
        lastTake = take.session
        nextTakes.append(take)
        if handsFree { isHandsFreeActive = true }
        guard state == .inserting else {
            openNextMicrophone()
            tellPanel(.preparing, elapsed: 0, session: take.session)
            return
        }
        // The press may have been about the paste: then its wait ends now, and
        // no microphone opens for it. Otherwise the words are in place.
        Task { [weak self] in
            try? await Task.sleep(for: Self.endOfAReadWait)
            guard let self, self.nextTakes.contains(where: { $0.session == take.session }) else { return }
            self.openNextMicrophone()
            self.tellPanel(.preparing, elapsed: 0, session: take.session)
        }
    }

    /// How soon a paste that waits for its read is over once it is told to be.
    private static let endOfAReadWait = Duration.milliseconds(20)

    private func giveBackMicrophone(_ session: DictationSessionID) {
        guard microphoneOwner == session else { return }
        microphoneOwner = nil
        openNextMicrophone()
    }

    private func openNextMicrophone() {
        guard microphoneOwner == nil, let index = nextTakes.firstIndex(where: {
            if case .taken = $0.microphone { true } else { false }
        }) else { return }
        let take = nextTakes[index]
        microphoneOwner = take.session
        nextTakes[index].microphone = .opening
        let heard = launchCapture(session: take.session, disposition: take.disposition, turn: take.turn)
        (nextTakes[index].stream, nextTakes[index].live) = heard
    }

    private func microphoneAnswered(_ outcome: CaptureStartOutcome, nextTakeAt index: Int) {
        let session = nextTakes[index].session
        switch outcome {
        case let .started(url):
            nextTakes[index].microphone = .open(url, since: now())
            if nextTakes[index].stopped != nil {
                closeMicrophone(ofNextTakeAt: index)
            } else {
                showNextTakeOnceAwake(session)
            }
        case let .failed(message):
            // They are speaking into nothing, and hear of it now.
            forgetNextTake(at: index)
            let error = DictationError.capture(message)
            let notice = DictationNotice(kind: .failure, message: error.userMessage, reason: error.failureReason)
            onNotice?(notice)
            if notice.wordsDidNotLand { soundDispatcher.submit(session: session) }
            presentNotice(notice, session: session)
        }
    }

    /// The red dot of a take that waits for its turn keeps the same promise.
    /// When its turn comes first, the running take shows it.
    private func showNextTakeOnceAwake(_ session: DictationSessionID) {
        let capture = capture
        Task { [weak self] in
            guard await capture.waitUntilAwake(), let self,
                  let take = self.nextTakes.first(where: { $0.session == session }), take.isOpen,
                  case let .open(_, since) = take.microphone
            else { return }
            self.tellPanel(.listening, elapsed: self.now().timeIntervalSince(since), session: session)
        }
    }

    /// The key of the next take is up. The microphone closes now, not when its
    /// turn comes.
    private func stopNextTake(at index: Int) {
        guard nextTakes[index].isOpen else { return }
        nextTakes[index].stopped = (monotonicNow(), now())
        nextTakes[index].live?.stop()
        isHandsFreeActive = false
        closeMicrophone(ofNextTakeAt: index)
        tellPanel(.transcribing, elapsed: nextTakes[index].length, session: nextTakes[index].session)
        letTheWordsLand()
    }

    private func closeMicrophone(ofNextTakeAt index: Int) {
        guard case let .open(url, _) = nextTakes[index].microphone else { return }
        let session = nextTakes[index].session
        let recording = Task.detached(priority: .userInitiated) { [capture] in
            try await capture.freezeRecording(session: session, expectedURL: url)
        }
        nextTakes[index].recording = recording
        Task { [weak self] in
            guard case .success = await recording.result else { return }
            self?.giveBackMicrophone(session)
        }
    }

    /// Its microphone is gone. What it heard stays where it is until its turn
    /// comes, and then the take ends like any other that lost its microphone.
    private func loseNextTake(_ session: DictationSessionID, to loss: NextTake.Loss) -> Bool {
        guard let index = nextTakes.firstIndex(where: { $0.session == session }) else { return false }
        if nextTakes[index].isOpen {
            nextTakes[index].loss = loss
            letTheWordsLand()
        }
        return true
    }

    /// The press was part of a shortcut: drop the take that it began. `false`
    /// when it began none that waits. Takes that were said stay.
    @discardableResult
    public func dropNextTake() -> Bool {
        guard let index = nextTakes.indices.last, nextTakes[index].isOpen else { return false }
        cancelNextTake(at: index)
        return true
    }

    private func cancelNextTake(at index: Int) {
        let take = nextTakes[index]
        take.disposition.requestDelete()
        forgetNextTake(at: index)
        let url: URL? = if case let .open(url, _) = take.microphone { url } else { nil }
        Task.detached(priority: .userInitiated) { [capture, disposer] in
            await capture.abortRecording(session: take.session, expectedURL: url)
            if let recording = try? await take.recording?.value {
                disposer.submit(recording.url)
            }
        }
        // The one before it may still be written, and then the panel says so.
        if state == .transcribing, let current = currentSession {
            let last = nextTakes.last
            tellPanel(.transcribing, elapsed: last?.length ?? recordedLength, session: last?.session ?? current)
        } else {
            tellPanel(nil, elapsed: 0, session: take.session)
        }
    }

    private func forgetNextTake(at index: Int) {
        let take = nextTakes.remove(at: index)
        take.turn.neverComes()
        take.stream?.cancel()
        take.live?.stop()
        isHandsFreeActive = nextTakes.last.map { $0.isOpen && $0.isHandsFree } ?? false
        giveBackMicrophone(take.session)
        letTheWordsLand()
    }

    /// The running take has its words. The recognizer is free for the next one,
    /// also while that one is still said. The words are not pasted while its key
    /// is down: a held key would make another shortcut of the paste. They wait
    /// for the release, and then land first.
    private func handOverToTheNextTake() async {
        if let next = nextTakes.first { reachRecognizer(next) }
        while let last = nextTakes.last, last.isOpen, !last.isHandsFree, !cancellationRequested {
            await withCheckedContinuation { untilTheKeyIsUp = $0 }
        }
    }

    private func letTheWordsLand() {
        untilTheKeyIsUp?.resume()
        untilTheKeyIsUp = nil
    }

    private func reachRecognizer(_ take: NextTake) {
        guard !take.turn.hasCome else { return }
        onTakeReachesRecognizer?()
        take.turn.come()
    }

    /// The take before is over, however it ended. The next one is now a take
    /// like any other, somewhere between its key-down and its words.
    private func runNextTake() {
        guard state == .idle, currentSession == nil, !nextTakes.isEmpty else { return }
        openNextMicrophone()
        let take = nextTakes.removeFirst()
        reachRecognizer(take)
        currentSession = take.session
        currentDisposition = take.disposition
        followedAnotherTake = true
        isHandsFree = take.isHandsFree
        streamedSegments = take.stream
        liveWords = take.live
        beganAt = take.beganAt
        queuedPress = take.pressedAt
        targetApplication = take.target
        recordingAhead = take.recording
        if let stopped = take.stopped {
            deferredStopRequested = true
            recordingEndedAt = stopped.date
            stopRequestedAt = stopped.at
            // The time a stop may take begins with its turn.
            stopSLORequestedAt = .now
        }
        state = .preparing
        guard isCurrent(take.session), state == .preparing, !cancellationRequested else { return }
        isHandsFreeActive = take.isHandsFree && take.stopped == nil
        guard isCurrent(take.session), state == .preparing, !cancellationRequested else { return }

        if case let .open(url, since) = take.microphone {
            microphoneOpened(session: take.session, url: url, at: since)
        } else {
            armMicrophoneStartWatchdog(
                session: take.session,
                until: take.beganAt.advanced(by: microphoneStartDeadline)
            )
            if take.stopped != nil { stopArrivedBeforeTheMicrophoneOpened(session: take.session) }
        }
        switch take.loss {
        case let .preserve(message): preserveActiveRecording(session: take.session, reason: message)
        case let .interrupt(message): interrupt(session: take.session, reason: message)
        case nil: break
        }
    }

    private func remainingBudget(
        until deadline: ContinuousClock.Instant,
        stageMaximum: Duration
    ) throws -> Duration {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw TranscriptionTimeout(deadline: .zero) }
        return min(remaining, stageMaximum)
    }

    /// Show the message: both to the subscriber and on the panel.
    ///
    /// The only way messages exit from the kernel — the attention sound
    /// rides on it, so a path around `report` is a path around the ear.
    @discardableResult
    private func report(
        _ notice: DictationNotice,
        session: DictationSessionID,
        allowCancellation: Bool = false
    ) async -> Bool {
        guard isCurrent(session), allowCancellation || !cancellationRequested else { return false }
        onNotice?(notice)
        guard isCurrent(session), allowCancellation || !cancellationRequested else { return false }
        playAttentionOnce(for: notice, session: session, allowCancellation: allowCancellation)
        presentNotice(notice, session: session)
        return true
    }

    /// One sound per session, and only for words that never landed.
    ///
    /// "The text was inserted, but Return failed" is shown, not sounded:
    /// the words are in the field, the person is looking at them. The ear is
    /// reserved for the loss they would otherwise miss.
    private func playAttentionOnce(
        for notice: DictationNotice,
        session: DictationSessionID,
        allowCancellation: Bool
    ) {
        guard isCurrent(session), allowCancellation || !cancellationRequested else { return }
        guard notice.wordsDidNotLand, !hasSoundedThisSession else { return }
        hasSoundedThisSession = true
        soundDispatcher.submit(session: session)
    }

    /// UI work never owns capture, recognition, or cleanup latency. Production
    /// overlay methods apply the session token at the MainActor mutation point,
    /// so a cancellation-deaf old command cannot overwrite a newer session.
    private func presentOverlay(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID
    ) {
        guard isCurrent(session) else { return }
        tellPanel(state, elapsed: elapsed, session: session)
    }

    private func dismissOverlay(session: DictationSessionID) {
        guard isCurrent(session) else { return }
        tellPanel(nil, elapsed: 0, session: session)
    }

    /// Show how far a take is, or with nil that it is over. The panel belongs to
    /// the take that was said last, so an earlier one changes nothing on it.
    private func tellPanel(_ state: DictationState?, elapsed: TimeInterval, session: DictationSessionID) {
        guard !nextTakes.contains(where: { $0.session > session }) else { return }
        guard panel == nil || panel?.state != state || session > panel!.session else { return }
        let (owner, revision) = nextPanelCommand(session)
        panel?.state = state
        overlayDispatcher.submit(
            state.map { .present($0, elapsed, owner, revision) } ?? .dismiss(owner, revision)
        )
    }

    /// What became of a take is said, also when a later one has the panel.
    private func presentNotice(_ notice: DictationNotice, session: DictationSessionID) {
        let (owner, revision) = nextPanelCommand(session)
        overlayDispatcher.submit(.notice(notice, owner, revision))
    }

    private func nextPanelCommand(_ session: DictationSessionID) -> (DictationSessionID, UInt64) {
        if let panel, panel.session >= session {
            precondition(panel.revision < UInt64.max, "overlay revision exhausted")
            self.panel?.revision += 1
        } else {
            panel = (session, 1, nil)
        }
        return (panel!.session, panel!.revision)
    }

    /// Remove a record from disk.
    ///
    /// A separate method so that deletion cannot be accidentally missed on
    /// one of the completion branches: the user's voice should not remain in
    /// files after the text is recognized.
    private func discard(_ url: URL, session _: DictationSessionID? = nil) async {
        disposer.submit(url)
    }

    private static func positiveDifference(
        later: Duration?,
        earlier: Duration?
    ) -> Duration? {
        guard let later, let earlier else { return nil }
        let difference = later - earlier
        return difference >= .zero ? difference : nil
    }

}

/// Errors that the user sees.
///
/// Insertion failure is not included here intentionally: the text at this moment is already recognized and
/// remains in memory, and the person should be told not “failed”, but how to get
/// it via Copy/Retry. This does `insertionFailureNotice`.
public enum DictationError: Error, Sendable, Equatable {
    case capture(String)
    case recognition(String)

    public var userMessage: String {
        switch self {
        case .capture:
            return L10n.tr("Couldn't record audio.")
        case .recognition:
            return L10n.tr("Couldn't transcribe speech.")
        }
    }
}

public enum DictationFailureStage: String, Codable, Sendable {
    case captureFreeze, readableFile, modelPreparation, recognition
}

public enum DictationFallbackReason: String, Codable, Sendable {
    /// No longer reported: a take with no cuts is the ordinary path. Kept so
    /// journal lines written before that still decode.
    case noSegments
    case segmentFailed
}

private enum RecordingFinalizationStage: Sendable, Equatable {
    case freeze
    case readableFile
}

private struct RecordingFinalizationTimeout: Error, Sendable, Equatable {
    let stage: RecordingFinalizationStage
}

/// Carries one measured duration out of an escaping closure.
///
/// The readable wait is taken inside the deadline wrapper, and the report is
/// built outside it. A reference is the smallest way across that boundary.
final class MeasurementBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ value: Value) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

typealias DurationBox = MeasurementBox<Duration>
