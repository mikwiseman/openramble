import Foundation

/// What to do with recognized text if it was not possible to insert it.
public struct RecoveredDictation: Sendable, Equatable {
    public let text: String
}

private typealias TakeBackOffer = @MainActor @Sendable () -> Void

private enum DictationOverlayCommand: Sendable {
    case present(DictationState, TimeInterval, DictationSessionID, UInt64)
    case notice(DictationNotice, DictationSessionID, UInt64)
    case dismiss(DictationSessionID, UInt64, TakeBackOffer?)

    var session: DictationSessionID {
        switch self {
        case let .present(_, _, session, _), let .notice(_, session, _), let .dismiss(session, _, _):
            return session
        }
    }

    var revision: UInt64 {
        switch self {
        case let .present(_, _, _, revision), let .notice(_, _, revision), let .dismiss(_, revision, _):
            return revision
        }
    }

    var isLoss: Bool {
        guard case let .notice(notice, _, _) = self else { return false }
        return notice.topic.isPermanentLoss
    }

    var asEarlierLoss: Self? {
        guard isLoss, case let .notice(original, session, revision) = self else { return nil }
        var notice = original
        notice.isOfEarlierTake = true
        return .notice(notice, session, revision)
    }

    enum Slot { case state, notice, earlier, takeBack }

    var slot: Slot {
        // Keep the last insertion update ahead of Undo. A busy window
        // could otherwise still be listening when the offer arrives.
        if case .dismiss(_, _, .some) = self { return .takeBack }
        guard case let .notice(notice, _, _) = self else { return .state }
        return notice.isOfEarlierTake && notice.topic.outlastsTheNextTake ? .earlier : .notice
    }
}

/// One in-flight UI call, the latest state, two notices and at most one Undo offer.
///
/// If the window server wedges, dictation keeps moving and repeated sessions
/// cannot accumulate an unbounded number of tasks. Only a permanent loss
/// can follow them into another session, as in SmallWindowRule. Keep the
/// notice ahead of the later dismiss so failures remain visible.
private final class DictationOverlayDispatcher: @unchecked Sendable {
    private let overlay: any OverlayPresenting
    private let lock = NSLock()
    private var latestSession: DictationSessionID?
    private var pending: [DictationOverlayCommand] = []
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
            // The loss may still be queued as the current take's notice.
            // It becomes an earlier loss when the next session starts.
            let loss = pending.last(where: \.isLoss)?.asEarlierLoss
            pending.removeAll(keepingCapacity: true)
            if let loss { pending.append(loss) }
        }
        // An older paste may report words waiting for a click while the
        // new microphone's loss is still waiting in the current slot.
        if !command.isLoss, pending.contains(where: { $0.slot == command.slot && $0.isLoss }) {
            lock.unlock()
            return
        }
        // The controller submits in revision order. A newer notice about this
        // take must not evict the earlier one waiting for it to finish.
        pending.removeAll { $0.slot == command.slot }
        pending.append(command)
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

        guard !pending.isEmpty else {
            isRunning = false
            return nil
        }
        return pending.removeFirst()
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
            case let .dismiss(session, revision, offer):
                // Progress can clear an offer, and dismiss can release a
                // message from the previous take. Undo belongs in between.
                if let offer { await offer() }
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

/// What is known about a take in which nobody was heard.
public enum Unheard: Sendable {
    /// The microphone gave no sound at all, which only a muted one explains.
    case deadSilent
    /// Only the room, and the camera saw the person's face: the lips may have moved without a sound.
    case onlyLips
    /// The camera saw them, but gave too few pictures a second to read their lips well.
    case tooFewPictures
    /// Nothing in the take was as loud as speech: a microphone that is turned down may be why.
    case tooQuiet
    /// Something was said, and Voice Lock or the lips turned it down. No microphone helps there.
    case refused
    case other
}

/// The camera of one take, from its key-down until its text is settled.
private struct LipTake {
    let session: DictationSessionID
    let source: LipReadingSource
    let coordinator: LipTakeCoordinator
    let number: UInt64
    private let handle: LipTakeCaptureHandle
    /// What it saw, from the moment the key came up.
    private(set) var pictures: Task<LipCutTakeSnapshot, Never>?
    private(set) var released: ContinuousClock.Instant?
    /// What the lips say, where it was begun before the first recognizer had answered.
    var reading: Task<LipReading?, Never>?
    /// What became of them. Nil while they may still be asked.
    var outcome: LipsReport.Outcome?
    /// Nobody but the Russian reader may ask them any more.
    var isLate = false
    var sight: LipsReport.Sight { handle.sight }
    /// What Voice 5.1 makes of the sound, for a reader that hears as well (`RussianLips`).
    let hears: EnglishLockTrack?
    /// The mouth for that reader, cut while the recognizer still listens, and its first look at it.
    private var russianFilm: Task<Result<LipCropSequence, LipsReport.Outcome>, Never>?
    private var russianLook: Task<Void, Never>?

    init(
        session: DictationSessionID, source: LipReadingSource, sound: LipLiveSound, hears: EnglishLockTrack?,
        by coordinator: LipTakeCoordinator
    ) {
        self.session = session
        self.source = source
        self.coordinator = coordinator
        self.hears = hears
        number = coordinator.beginTake(sessionID: session)
        handle = LipTakeCaptureHandle(sessionID: session, takeNumber: number, source: source, sound: sound)
    }

    /// The camera goes off now, whatever else the take still waits for.
    mutating func keyIsUp() {
        guard pictures == nil else { return }
        released = source.deadlineClock.now
        let end = source.nowSeconds()
        pictures = Task { [handle] in await handle.finish(audioEndTimestamp: end) }
    }

    /// When nobody waits for the lips any more. A long whisper has more time, once it is known that
    /// this Mac needs it (`LipPace`).
    func end(of samples: [Float]) -> ContinuousClock.Instant? {
        let seconds = Double(samples.count) / 16_000
        return released.map {
            $0 + LipPatience.longest(for: coordinator.pace.perSecond == nil ? min(seconds, LipReadingPolicy.longestTakeSeconds) : seconds)
        }
    }

    /// Reads the lips of a whisper that is heard with Voice Lock. Nil without a camera.
    func look(at samples: [Float], for patience: Duration? = nil) -> (@Sendable () async -> LipReading?)? {
        guard let pictures, let released, let usual = end(of: samples) else { return nil }
        let end = patience.map { released + $0 } ?? usual
        return { [source, session, handle, coordinator] in
            guard handle.filmMayBeRead() else { return nil }
            let read = await LipReadingCoordinator.look(
                at: { await pictures.value }, whispered: samples, usedVoiceLock: true, source: source, sessionID: session, until: end,
                by: coordinator
            )
            if case let .failure(why) = read { handle.lipsGaveNothing(why) }
            return try? read.get()
        }
    }

    /// Reads the lips of a take in which nobody was heard (`OnlyLips`).
    func readAlone(lasting seconds: Double, until end: ContinuousClock.Instant) async -> LipReading? {
        guard seconds <= LipReadingPolicy.longestTakeSeconds else {
            // Nothing says where such a film could be cut.
            handle.lipsGaveNothing(.tooLong)
            return nil
        }
        if let reading {
            let said = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            // Beside a whisper half of a face was enough for it.
            if said != nil, let pictures {
                if LipReadingCoordinator.isSeen(in: await pictures.value, lasting: seconds, for: OnlyLips.mostlySeen, fromOpening: true) { return said }
                handle.lipsGaveNothing(.noFace)
                return nil
            }
            // It was asked beside a whisper, whether this mouth made that sound, too. It didn't,
            // and in a take without a sound nobody asks that. Or the camera opened late: then half of the take has no
            // face, which was too little beside a whisper.
            guard said == nil, [.noSay, .noFace].contains(handle.sight.problem), !Task.isCancelled else { return said }
        }
        guard let pictures, handle.filmMayBeRead() else { return nil }
        let read = await LipReadingCoordinator.look(
            at: { await pictures.value }, lasting: seconds, seen: OnlyLips.mostlySeen, fromOpening: true, source: source, sessionID: session, until: end
        )
        if case let .failure(why) = read { handle.lipsGaveNothing(why) }
        return try? read.get()
    }

    /// The key is up: whoever waits for the first recognizer's words loses the time it takes.
    /// `orAlone`: where nobody is heard they are asked alone (`readAlone`), and may take longer.
    mutating func readAhead(_ samples: [Float], orAlone: Bool) {
        guard reading == nil,
              let look = look(at: samples, for: orAlone ? OnlyLips.patience : nil) else { return }
        reading = Task(priority: .userInitiated) { await look() }
    }

    /// The key is up, and nobody knows the words yet. Whatever the Russian reader can do without them, it does now.
    mutating func lookAheadInRussian(_ samples: [Float]) {
        guard russianFilm == nil, let russian = source.russian, let released, let pictures, RussianLipsSource.isShortEnough(samples.count) else { return }
        let film = Task(priority: .userInitiated) { [source, count = samples.count] in
            await RussianLipsSource.film(for: count, pictures: { await pictures.value }, finder: source.cropFinder)
        }
        russianFilm = film
        russianLook = Task(priority: .userInitiated) {
            guard case let .success(mouth) = await film.value, !Task.isCancelled else { return }
            await russian.reader.lookAhead(at: mouth, until: released + russian.patience)
        }
    }

    /// When nobody waits any more for the Russian reader. Nil without one. It has more time than the
    /// voice cleaner leaves to everybody else, so this is not the end of the other helpers.
    var russianEnd: ContinuousClock.Instant? {
        guard let russian = source.russian, let released else { return nil }
        return released + russian.patience
    }

    /// The same for this text, and nil where the reader has nothing to do with it.
    func russianEnd(of text: String) -> ContinuousClock.Instant? {
        RussianLips.words(of: text) == nil ? nil : russianEnd
    }

    /// The sentence that a reader who hears and sees may put in the place of this Russian one.
    func readRussian(_ text: String, samples: [Float], in scope: TakeScope, until end: ContinuousClock.Instant) async -> String? {
        guard let russian = source.russian, let pictures else { return nil }
        let clock = source.deadlineClock
        let film = russianFilm(pictures, for: samples.count)
        let read = await scope.inItsOwnTime(until: end) { [session, hears] in
            await russian.sentence(
                for: text, samples: samples.count, hearing: hears?.sound(for: samples), film: film,
                session: session, clock: clock, until: end
            )
        }
        switch read {
        case let .success(sentence): return sentence
        case let .failure(why): handle.lipsGaveNothing(why)
        case nil: handle.lipsGaveNothing(.tooLate)
        }
        return nil
    }

    /// What that reader makes of a take in which Ramble wrote nothing.
    func readRussianAlone(_ samples: [Float], until end: ContinuousClock.Instant) async -> String? {
        guard let russian = source.russian, let pictures else { return nil }
        let read = await russian.sentenceAlone(
            samples: samples.count, hearing: hears?.sound(for: samples), film: russianFilm(pictures, for: samples.count),
            session: session, clock: source.deadlineClock, until: end
        )
        if case let .failure(why) = read { handle.lipsGaveNothing(why) }
        return try? read.get()
    }

    /// The film that was cut at the key-up, or cut now.
    private func russianFilm(
        _ pictures: Task<LipCutTakeSnapshot, Never>, for samples: Int
    ) -> @Sendable () async -> Result<LipCropSequence, LipsReport.Outcome> {
        { [source, russianFilm, russianLook] in
            if let russianFilm {
                // The question comes after the first look, never before it.
                await russianLook?.value
                return await russianFilm.value
            }
            return await RussianLipsSource.film(for: samples, pictures: { await pictures.value }, finder: source.cropFinder)
        }
    }

    /// The camera and the reader are done with this take, for good.
    func end() {
        hears?.end()
        coordinator.cancelTake(takeNumber: number)
        handle.cancel()
        pictures?.cancel()
        reading?.cancel()
        russianFilm?.cancel()
        russianLook?.cancel()
    }
}

/// The eyes hints camera + encoder handle of one take, from key-down until cleanup.
private struct EyesTake {
    let session: DictationSessionID
    let source: EyesTakeSource
    let provider: any TakeEncoderHintsProviding
    /// The same camera for the second recognizer.
    let english: EnglishEyesTake?
    var pausedAt: (sample: Int, seconds: Double)?
    private var didKeyUp = false

    @MainActor init(_ take: TakeScope, source: EyesTakeSource) {
        let session = take.id
        self.session = session
        self.source = source
        let provider = source.startTake(session: session)
        self.provider = provider
        english = source.englishHelper.map {
            EnglishEyesTake(session: session, provider: provider, source: $0, expectsEnglish: take.expectsEnglish)
        }
        take.camera = english?.reads ?? EnglishHelperReads()
    }

    /// Eyes can follow the same pause across the handover to the recognizer.
    mutating func notePause(_ paused: Bool, at sample: Int, seam: Int) {
        let now = source.nowSeconds()
        if paused {
            if pausedAt == nil { pausedAt = (sample, now) }
        } else if let pause = pausedAt {
            pausedAt = nil
            provider.noteHandsFreePause(
                atSample: pause.sample, seamSamples: seam, pauseStartSeconds: pause.seconds, resumeSeconds: now
            )
        }
    }

    /// Stops the camera immediately (green light off) and starts flushing final hints.
    mutating func keyIsUp() {
        guard !didKeyUp else { return }
        didKeyUp = true
        provider.keyUp(at: source.nowSeconds())
    }

    /// Turns off the camera and frees all pictures and hint vectors for this take.
    func end() {
        english?.end()
        provider.end()
    }
}

/// The voice cleaner handle of one take, tagged with its owning session.
private struct CleanerTake {
    let session: DictationSessionID
    let runner: any VoiceCleanerTakeRunning

    func cancel() { runner.cancel() }
}

/// What the lips made of a finished take. It waits beside today's text, which
/// goes its own way as if there were no camera, until one of the two is pasted.
private struct LipsVersion: Sendable {
    let words: [ASRResult.Word]
    let run: TextPipeline.Run
    let due: ContinuousClock.Instant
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
        case preserve(String, NoticeTopic)
        case interrupt(String, NoticeTopic)
    }

    let take: TakeScope
    var session: DictationSessionID { take.id }
    let disposition: RecordingDisposition
    /// The key-down, and what was in front then.
    let beganAt: ContinuousClock.Instant
    /// The same press on the clock used for stopped.at, independent of deadlines.
    let pressedAt: ContinuousClock.Instant
    let target: TargetApplication?
    let turn = TakeTurn()
    var isHandsFree: Bool
    var microphone = Microphone.taken
    var startWatchdog: Task<Void, Never>?
    var stream: StreamedSegmentRecognizer?
    /// What the recognizer made of it so far.
    var words: String?
    var live: LiveWords?
    var early: EarlyReadings<String>?
    var lips: LipTake?
    var eyes: EyesTake?
    var cleaner: CleanerTake?
    var keyHold: Duration?
    /// When its key came up, on both clocks.
    var stopped: (at: ContinuousClock.Instant, date: Date, released: ContinuousClock.Instant)?
    /// What the microphone heard, from the moment the key came up or it was lost.
    var recording: Task<CapturedRecording, any Error>?
    var loss: (reason: Loss, date: Date)?

    /// Somebody may still be speaking into it.
    var isOpen: Bool { stopped == nil && loss == nil }

    @MainActor mutating func endCamera() {
        lips?.end()
        lips = nil
        take.camera?.revoke()
        eyes?.end()
        eyes = nil
    }

    /// How long it was said, once it is.
    var length: TimeInterval {
        guard case let .open(_, since) = microphone, let end = stopped?.date ?? loss?.date else { return 0 }
        return max(0, end.timeIntervalSince(since))
    }
}

/// Preparation exceeded the foreground stop-to-result budget. This is not an
/// inference stall: a separately owned model load may still be healthy and
/// must not be killed just as it is about to become ready.
private struct DictationPreparationTimeout: Error, Sendable {}

/// One finished dictation handed over for History archiving, carrying its own
/// session identity, word timings, lock state, and whether it arrived late
/// (after the take already left the foreground).
public struct FinishedTake: Sendable {
    public let session: DictationSessionID
    public let text: String
    public let audio: URL
    /// `false` only when neither the file nor the samples gave the whole take:
    /// then the text is kept without a sound.
    public let hasWholeAudio: Bool
    public let target: TargetApplication?
    public let leftOutByLock: Bool
    /// Voice Lock took words out of the text. `leftOutByLock` is already so where it only listened along.
    public let lockTookWords: Bool
    public let lockCouldNotCheck: Bool
    /// Voice Lock compared a voice in this take, and it wasn't the person's. Everything else
    /// that leaves no word (noise, breath, lips without a sound) is only not recognized.
    public let voiceWasRefused: Bool
    /// No word was found, and the sound was hardly louder than the room.
    public let wasTooQuiet: Bool
    public let microphone: String?
    public let words: [WordTimestamp]
    /// How long the sound is, in which the words have their times. Nil where that isn't told.
    public let duration: TimeInterval?
    public let isLate: Bool
    /// `true` when `OtherVoice` / `DraftHoldRule` left this take out: it is kept and wasn't pasted.
    public let isOtherVoice: Bool
    /// Why `DraftHoldRule` left it out, when known.
    public let holdReason: DraftHoldReason?
    /// The take's sound at 16 kHz, for a take that is read from the screen (`OneReading`). Nil for
    /// every other one.
    public let sound: [Float]?

    public init(
        session: DictationSessionID,
        text: String,
        audio: URL,
        hasWholeAudio: Bool = true,
        target: TargetApplication?,
        leftOutByLock: Bool,
        lockTookWords: Bool? = nil,
        lockCouldNotCheck: Bool = false,
        voiceWasRefused: Bool = false,
        wasTooQuiet: Bool = false,
        microphone: String?,
        words: [WordTimestamp],
        duration: TimeInterval? = nil,
        isLate: Bool,
        isOtherVoice: Bool = false,
        holdReason: DraftHoldReason? = nil,
        sound: [Float]? = nil
    ) {
        self.session = session
        self.text = text
        self.audio = audio
        self.hasWholeAudio = hasWholeAudio
        self.target = target
        self.leftOutByLock = leftOutByLock
        self.lockTookWords = lockTookWords ?? leftOutByLock
        self.lockCouldNotCheck = lockCouldNotCheck
        self.voiceWasRefused = voiceWasRefused
        self.wasTooQuiet = wasTooQuiet
        self.microphone = microphone
        self.words = words
        self.duration = duration
        self.isLate = isLate
        self.isOtherVoice = isOtherVoice || holdReason != nil
        self.holdReason = holdReason
        self.sound = sound
    }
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
            if state == .transcribing, let currentSession, awakeSession == currentSession {
                // Also covers an interrupted take while its recording is rescued.
                tellPanel(.transcribing, elapsed: elapsedSeconds(), session: currentSession)
                stopHearing(currentSession)
            }
            onStateChange?(state)
        }
    }

    public private(set) var pendingRecovery: RecoveredDictation?
    /// An instruction can retry a rewrite, never a paste.
    public private(set) var pendingEditInstruction: String?
    /// The identity of the waiting sound goes with its words. Two takes
    /// can have exactly the same text.
    public private(set) var pendingRecoveryFile: RecordingDisposition?

    public func retryLanded(_ file: RecordingDisposition) {
        guard let index = leftForRecovery.firstIndex(where: { $0 === file }) else { return }
        leftForRecovery.remove(at: index).requestDelete()
        if pendingRecoveryFile === file {
            pendingRecoveryFile = nil
            pendingRecovery = nil
        }
    }

    /// The host now owns retry and word times, including their deletion.
    public func releaseDeliveredWords() {
        pendingRecovery = nil
        pendingEditInstruction = nil
        pendingRecoveryFile = nil
        lastTakeWords = []
    }

    public var onStateChange: (@MainActor (DictationState) -> Void)?
    /// Paired with the panel's red dot, including while a previous take
    /// is still being written. Handover alone changes neither.
    public var onMicrophoneAwake: (@MainActor () -> Void)?
    public var onMicrophoneStopped: (@MainActor () -> Void)?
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
    /// keep. `false` keeps the recording on disk when the words did not land
    /// either. With no words, the notice tells the person where the take went,
    /// and only the owner knows.
    public var onTakeFinished: (@MainActor (String, URL, TargetApplication?, Bool, String?) -> Bool)?
    /// Session-scoped take archive callback. Preferred over `onTakeFinished`
    /// when set so a host can distinguish a late background file handover from
    /// the currently active foreground session.
    public var onFinishedTake: (@MainActor (FinishedTake) -> Bool)?
    /// Whether a take is a line that the person reads from the screen, to teach Ramble their voice
    /// (`OneReading`). `onFinishedTake` gets its sound, too, and its words are never left out:
    /// whose they are the lesson finds out.
    public var isReadFromTheScreen: (@MainActor (DictationSessionID) -> Bool)?
    /// A finished take whose words were written, for the numbers about whispers
    /// and lips. Called after `onFinishedTake`, so its row in the library is
    /// there. The words and the sound are only lent for counting.
    public var onTakeSigns: (@MainActor (TakeSigns) -> Void)?
    /// Called when a take's recording stays on disk for recovery after
    /// `onFinishedTake` declined it, so the host can tie it to a saved
    /// text-only History entry and retire it if that entry is deleted.
    public var onTakeLeftForRecovery: (@MainActor (DictationSessionID, RecordingDisposition) -> Void)?
    /// A nonempty native Voice Lock take, independent of History's retry flag.
    public var onConditionedTake: (@MainActor (UsualVoice.Reading) -> Void)?
    /// A verified solo quiet built-in three-microphone take eligible to update
    /// the stored numeric owner direction prior (~51 KB POD, zero audio saved).
    public var onQuietBuiltInThreeMicTake: (@MainActor (ThreeMicQuietDirectionEnroller) -> Void)?
    /// A verified solo quiet built-in spoken take eligible to update the stored
    /// whisper-owner mouth place (`ore_place_add`, zero audio saved).
    public var onQuietBuiltInWhisperOwnerPlace: (@MainActor (WhisperOwnerRawAudio) -> Void)?
    /// Hidden three-microphone whisper owner source (`WhisperOwnerRule`).
    /// `nil` (default) leaves every take byte-for-byte unchanged.
    public var whisperOwner: (@MainActor (_ microphone: String?) -> WhisperOwnerSource?)?
    var activeWhisperOwnerRaw: [DictationSessionID: WhisperOwnerRawAudio] = [:]
    var activeWhisperOwnerStops: [DictationSessionID: WhisperOwnerStopFlag] = [:]
    public var voiceSampleDate: (@MainActor (String) -> Date?)?
    /// Identity of the currently active foreground dictation, if any.
    public var currentSessionID: DictationSessionID? { currentSession }
    /// Asked when each microphone opens, and to validate English suppression.
    public var takeMicrophone: (@MainActor () -> String?)?
    /// Word timestamps captured for the take handed to `onTakeFinished`.
    public private(set) var lastTakeWords: [WordTimestamp] = []
    /// Whether the URL handed to `onTakeFinished` holds a proven-readable whole
    /// recording. `false` only when both the live writer and the in-memory
    /// rebuild failed, so History keeps the text without copying an absent or
    /// partial file.
    public private(set) var lastTakeHasWholeAudio = true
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
    /// Who may respell the words the recognizer was unsure of, asked for every
    /// take. `nil`, or returning it, leaves a take exactly as it was.
    public var secondEar: (@MainActor () -> SecondEarSource?)?
    public var onSecondEar: (@MainActor (SecondEarReport) -> Void)?
    /// Whether the lips of a whisper had their say, or the Mac had no time for them.
    public var onLips: (@MainActor (_ inTime: Bool) -> Void)?
    /// Once for every take with the camera, when the camera and the reader are done with it, and
    /// once more where the lips are asked about a take in which nobody was heard.
    public var onLipsReport: (@MainActor (LipsReport) -> Void)?
    /// Whether a take in which nobody was heard may be read from the lips alone (`OnlyLips`).
    public var readsLipsWithoutASound: (@MainActor () -> Bool)?
    /// What the small network says of a take that only one microphone heard, whether or not it aims the three.
    public var signsOfOneMicrophone: (@Sendable (_ samples: [Float]) async -> AimSigns?)?
    /// What the English model hears in a whisper that would stay out, with how certain it is of each word.
    public var certainEnglish: (@Sendable (_ samples: [Float]) async -> [TwoReaders.Word]?)?
    /// How far the input of the microphone that just opened is turned up, in dB. The
    /// system may be slow to answer, so it is asked early, and no take waits for it.
    public var inputLevel: (@MainActor () async -> Double?)?
    /// How loud the person speaks on this microphone, turned up so far, in dBFS, or
    /// nothing where that isn't known for certain (`VoiceLockProfile.lessonLoudness`, `UsualVoice.loudness`).
    public var ownLoudness: (@MainActor (_ microphone: String, _ inputLevel: Double) -> Double?)?
    /// A take so long was left out: others talked, the person didn't (`OthersOnly`).
    public var onOthersOnly: (@MainActor (Duration) -> Void)?
    /// Whether the words of a take that doesn't sound like the person wait for a
    /// click instead of being typed (`OtherVoice`). `nil`, or `false`, asks nothing.
    public var otherVoiceWaits: (@MainActor () -> Bool)?
    /// Unified calibrated hold-for-review evidence source (`DraftHoldRule`).
    /// When non-nil, supersedes legacy English-only `OtherVoice` and routes
    /// uncertain, short, whispered, changed-mic, very-quiet, and `OthersOnly`
    /// takes into `.holdForReview(reason)` instead of auto-pasting or erasing.
    public var draftHoldSource: (@MainActor (_ microphone: String?, _ inputLevel: Double?) -> DraftHoldSource?)?
    /// Whether a text in Latin letters is English, independent of whether an
    /// optional English spelling helper is installed (`OtherVoice`).
    public var isEnglish: (@Sendable (String) -> Bool)?
    /// Optional whisper-voice listener used when a whispered mark is active even
    /// if no second-ear helper is installed. Falls back from `secondEar?.whisperVoice`.
    public var whisperVoice: LeadingEarSource.Listener?
    /// The Mac installs its fallback even without a lesson. If no time was left to
    /// ask it, a missing lesson must not be mistaken for a missed comparison.
    public var hasWhisperedVoiceMark: (@MainActor () -> Bool)?
    /// Optional ordinary spoken-mark recognition used when whisper mode wrote
    /// nothing and `EmptyTakeFallback` confirms the take fits the owner by the
    /// ordinary spoken measure. Must still run with spoken Voice Lock on.
    public var transcribeOrdinarySamples: (@Sendable ([Float]) async throws -> ASRResult)?
    /// Optional hidden lip-reading source asked at key-down. `nil` (the default
    /// and every Release / switch-off take) runs nothing and allocates nothing.
    public var lipReading: (@MainActor () -> LipReadingSource?)?
    /// Optional hidden Eyes encoder-hints source asked at key-down. `nil` (the
    /// default and every Release / switch-off / no-hints-model take) runs
    /// nothing, opens no camera, and allocates nothing.
    public var encoderHints: (@MainActor () -> EyesTakeSource?)?
    /// Optional callback invoked ONLY after a take's text has landed and the
    /// controller has returned to `.idle`, for off-main-thread lip learning.
    /// `nil` (default / switch off / no form file): zero work, zero allocations.
    public var onTakeLandedForLearning: (@MainActor (TakeLearningPayload) -> Void)?

    /// A result made before the switch lacks the word certainties needed at release.
    public func secondEarEnabled() {
        if state == .preparing || state == .listening { streamedSegments?.cancelSpeculative() }
        for take in nextTakes where take.isOpen { take.stream?.cancelSpeculative() }
    }

    /// Set only by hosts that can clean a take. A nil source keeps the usual capture.
    public var voiceCleaner: (@MainActor () -> VoiceCleanerSource?)?
    /// Who hears a take while it is spoken, to work ahead. Asked once for every
    /// take that has the recognizer to itself.
    public var soundFollower: (@MainActor () -> (any TakeSoundFollowing)?)?
    /// The line under words that were whispered, for the apps the person picked.
    /// Without it nobody listens for a whisper.
    public var whisperNotes: WhisperNoteSource?
    public var onVoiceCleaner: (@MainActor (VoiceCleanerReport) -> Void)?

    /// What a take that reached `onTakeFinished` says as it ends.
    ///
    /// Called right after `onTakeFinished`, with the notice the take is about
    /// to show, or nil when its words landed and it has nothing to say. The
    /// take shows what this returns, through the same ordered queue as
    /// everything else it showed. One notice per take: an owner that could
    /// not keep the take adds that here instead of posting a second notice
    /// that would hide the first, or be hidden by it. Only a take left with
    /// no notice can mention a microphone gap.
    public var amendTakeNotice: (@MainActor (DictationNotice?) -> DictationNotice?)?

    /// Nobody was heard in a take. Its owner is given what would be said about it, `nil`
    /// for nothing, and whether the microphone gave no sound at all, and may know better
    /// why. Never asked about a touched key, nor where the message already says what to do.
    public var explainSilence: (@MainActor (_ usual: DictationNotice?, _ unheard: Unheard) -> DictationNotice?)?

    /// Words were put in that Ramble isn't sure of. Nobody was asked, so the app
    /// offers to take them back. Called once they have landed.
    public var onUnsureWordsWritten: (@MainActor (DictationSessionID, TargetApplication?) -> Void)?
    /// Known before the insertion and archive callbacks, even where Undo cannot be offered.
    public var unconfirmedWords: UnconfirmedWords? { currentDisposition?.unconfirmedWords }
    /// When the last words went into somebody's window. Whatever is typed there since is the person's.
    public private(set) var lastWordsWentInAt = ContinuousClock.now

    /// Whether a take is only tried out, on a page of the app that says by itself how it
    /// went. Nothing of it is in History, so no message about it may say so.
    public var isOnlyTried: (@MainActor (DictationSessionID) -> Bool)?

    /// Whether the app asked for an English sentence in this take. After a dictation in another
    /// language the English of a whisper is only a guess otherwise, and one that isn't sure
    /// enough is left out before anybody asks the lips.
    public var isAskedForEnglish: (@MainActor (DictationSessionID) -> Bool)?

    /// Asked with the words of a whole take before they are written: what to do where the
    /// person spoke to Ramble itself ("Ramble, only me."), or nil where it is a dictation.
    public var isForRamble: (@MainActor (_ text: String, _ session: DictationSessionID) -> ForRamble?)?

    /// Called when the recognizer goes over to a take that was said while the one
    /// before it was written: before its first piece, and once for each. Every
    /// other take has the recognizer from its beginning.
    public var onTakeReachesRecognizer: (@MainActor () -> Void)?

    /// Optional sink receiving ordered 16 kHz mono PCM frames as they are
    /// committed while speaking (for incremental mel extraction before key-up).
    public var onLiveAudioSamples: (@Sendable ([Float]) -> Void)?

    /// Finished take's buffered 16 kHz mono samples, delivered once after the
    /// take returns to idle (never before insertion), for lightweight post-take
    /// checks such as offering Voice Lock or whisper teaching.
    public var onTakeFinishedAudio: (@MainActor (DictationSessionID, [Float], DictationNotice?) -> Void)?

    /// Whether an empty take on `microphone` whose sound went to History was a whisper
    /// that Ramble was never taught (`UntaughtWhisperTake`). The next take ends the
    /// question, and then the notice of today stands.
    public var isUntaughtWhisper: (
        @MainActor (_ samples: [Float], _ microphone: String?, _ inputLevel: Double?) async -> Bool
    )?
    /// Such a take is over and nobody dictates: the app may offer the whisper lesson, in its own window.
    public var offerWhisperLesson: (@MainActor (DictationSessionID) -> Void)?
    /// Whether Voice Lock is on and knows the person. Where it doesn't, the aimed microphones
    /// alone say who speaks to this Mac: the second one still reads an English whisper there,
    /// and words that surely nobody said to it stay out. Nil changes nothing.
    public var knowsVoice: (@MainActor () -> Bool)?
    /// Reads a take without Voice Lock. Asked for a whisper that the Lock left blank
    /// (`BlankWhisper`), which then goes in or stays out. `besidePeople` where only the
    /// aimed microphones heard the whisper (`LoudEmptyTake.whisper`).
    public var readWithoutVoiceLock: (@Sendable (_ samples: [Float], _ besidePeople: Bool) async -> String?)?
    /// Why a take stayed blank under Voice Lock, for the local journal.
    public var onBlankTake: (@MainActor (WhisperNumbers) -> Void)?
    /// What `readTwice` made of the running take.
    private var readTwiceRoute: (session: DictationSessionID, route: WhisperNumbers.Route)?

    /// Whether the running take was begun while the one before it was written.
    public private(set) var followedAnotherTake = false

    /// Where the running take's words go: what was in front when its key went
    /// down. A take that waited is not asked again.
    public var takeTarget: TargetApplication? { targetApplication }

    /// Whether a take waits until the running one is written.
    public var isTakeWaiting: Bool { !nextTakes.isEmpty }

    /// The words so far of the take that Escape takes back while another one is
    /// written. Nil without any, and where they were deleted.
    public var waitingTakeDraft: CrashRecoveryDraft? {
        guard let take = nextTakes.last, !take.disposition.isDeleted,
              let words = take.words, case let .open(_, since) = take.microphone else { return nil }
        let date = now()
        return CrashRecoveryDraft(
            id: take.session.rawValue,
            startedAt: since,
            lastCheckpointAt: date,
            activeSpeechDuration: take.isOpen ? date.timeIntervalSince(since) : take.length,
            partialTranscript: words,
            targetBundleIdentifier: take.target?.bundleIdentifier,
            status: .canceledRecoverable
        )
    }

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
    /// What the second recognizer has heard of the running take, if it follows it.
    private var earlyReadings: EarlyReadings<String>?
    /// Whether the last take was English for the second recognizer, as the next one
    /// most likely is.
    public var expectsEnglish = false
    /// Only a finished text in a recognized language can change the next prediction.
    public var onConfirmedLanguage: (@MainActor (SecondEar.Language) -> Void)?
    /// Told whenever `expectsEnglish` was found anew, for the next start (`LastLanguage`).
    public var onLastLanguage: (@MainActor (LastLanguage) -> Void)?
    /// When `true`, cuts unbroken noisy speech into overlapped valley pieces
    /// (`OverlappedStreamPolicy`) so Voice 5.1 (with Voice Lock) and leading
    /// helpers decode during speech and leave only a bounded tail after key-up.
    /// Only where a second recognizer that leads follows the take.
    /// Off by default: when `false`, dictation runs identically to today.
    public var streamsUnbrokenTakes = false
    /// The same for a take that is expected to be English. Those words have a count of
    /// their own.
    public var streamsUnbrokenEnglishTakes = false
    /// When `true`, looks for stretches of >= 0.8 s where the owner most likely
    /// spoke and nothing was written (or missing leading words after a change
    /// of language), asking at most one extra reading per take (`LostWords`).
    /// Off by default: when `false`, every take runs letter for letter the same.
    public var findsLostWords = false
    /// Who fills the gaps that `findsLostWords` finds. Only tests change it.
    var lostWordsFilling = LostWords.Filling.russianHelperBetweenLanguages
    /// Optional Voice Lock marks lookup for `LostWords` when no helper or
    /// cleaner already supplies them. `isOneWhisper` asks it as well.
    public var voiceMarksForLostWords: LeadingEarSource.Listener?
    /// Language confirmed on the previous take (Russian or English), used by
    /// `LostWords` to spot missing opening words after a change of language.
    public var previousTakeLanguage: SecondEar.Language?
    /// The camera of the running take. Nil while the hidden switch is off.
    private var lips: LipTake?
    private var lastSight: (session: DictationSessionID, report: LipsReport)?
    /// The film of the take that is being written, where the lips may be asked once more at
    /// its end. It is gone with the take, like every other one.
    private var filmOfNoWords: LipTake?
    /// Eyes encoder-hints session of the running take. Nil when off or model has no hints.
    private var eyes: EyesTake?
    /// Lazily created only when hidden lip reading is enabled and the caller did
    /// not pass a shared `LipTakeCoordinator` (zero allocation when switch is off).
    private var lipTakeCoordinatorStorage: LipTakeCoordinator?
    /// Active live voice cleaner for the running take, if enabled and ready.
    private var voiceCleanerTake: CleanerTake?
    /// Works ahead on the sound of the running take (`soundFollower`).
    private var takeFollower: (any TakeSoundFollowing)?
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
    /// Deletes the files of a take. Injectable so tests see what is given up.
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
    /// The clock of a take's shared end time, for the takes that begin from now on.
    var takeClock: any LipDeadlineClock = ContinuousClock()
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
    private var nextTakes: [NextTake] = [] {
        didSet { if !nextTakes.isEmpty { stopAskingOnlyTheLips?() } }
    }
    private var stopAskingOnlyTheLips: (@Sendable () -> Void)?
    /// The take that has the microphone. There is one, and it closes in no time,
    /// but the next take cannot open it before.
    private var microphoneOwner: DictationSessionID?
    /// The owner can still be opening or closing when nobody is listening.
    private var awakeSession: DictationSessionID?
    /// The words of the running take, until the key of the next one is up.
    private var untilTheKeyIsUp: CheckedContinuation<Void, Never>?
    /// What the running take recorded, where its key came up before its turn.
    private var recordingAhead: Task<CapturedRecording, any Error>?
    private var recordingEndedAt: Date?
    private var queuedPress: ContinuousClock.Instant?
    private var keyHold: Duration?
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
    // A late file can still be handed to History after the UI returns to idle.
    private var pendingFiles: [DictationSessionID: RecordingDisposition] = [:]
    private var activeRecoveryTickets: [DictationSessionID: RecordingRecoveryTicket] = [:]
    private var currentDisposition: RecordingDisposition? {
        didSet {
            guard oldValue !== currentDisposition else { return }
            oldValue?.endWork()
            currentDisposition?.beginWork()
        }
    }
    /// The files of takes this run left for automatic recovery.
    private var leftForRecovery: [RecordingDisposition] = []
    private var deletedThrough: DictationSessionID?

    /// A stopped take may reach the front of the queue after Delete All.
    public var isRunningTakeDeleted: Bool {
        guard let currentSession else { return false }
        return wasDeleted(currentSession)
    }

    /// The finished take no longer has a currentSession when Home hears about it.
    private func wasDeleted(_ session: DictationSessionID) -> Bool {
        deletedThrough.map { session <= $0 } ?? false
    }
    /// The take that is being said now. "Delete all" is about what was said before it.
    public var takeBeingSaid: DictationSessionID? {
        guard state == .preparing || state == .listening, !deferredStopRequested,
              !nextTakes.contains(where: { !$0.isOpen }) else { return nil }
        return currentSession
    }

    /// The recovery scan can move a take while the original paste is still
    /// waiting for its answer. Only one of them may add it to History.
    public func isProcessingRecording(_ url: URL) -> Bool {
        currentDisposition?.owns(url) == true || nextTakes.contains { $0.disposition.owns(url) }
    }

    /// Whether a take that is said still has words or sound to delete.
    public var hasStoppedTakes: Bool {
        !leftForRecovery.isEmpty || !pendingFiles.isEmpty || state == .transcribing || state == .inserting
            || deferredStopRequested || nextTakes.contains { !$0.isOpen }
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
    /// The same, but for a take that waited its turn it stays the moment its
    /// own key came up. A voice cleaner's time counts from here.
    private var releasedAt: ContinuousClock.Instant?

    /// The number of the current session increases at each start.
    ///
    /// Cancellation does not interrupt an already started wait, but only marks it:
    /// recognition finishes reading its buffer and wakes up later - when the person
    /// managed to start the next dictation. Without a number, such a tail brought cleaning to a
    /// end and extinguished ANOTHER'S live session: the state showed “free”, and
    /// the microphone remained on, and there was nothing to get out of it.
    /// The running take's scope (identity, shared optional deadline, and cancellation).
    private var currentTake: TakeScope?
    private var whisperStreak = WhisperStreak()
    /// What the sound of the running take says about whispering, once that is known.
    var whispers: ReadyLatch<WhisperedParts?>? { currentTake?.whispers }
    private var currentSession: DictationSessionID? {
        get { currentTake?.id }
    }
    /// The take the panel belongs to: the one said last. Its number goes with
    /// every command, and the panel ignores those of earlier takes.
    private var panel: (session: DictationSessionID, revision: UInt64, state: DictationState?)?
    /// The take the panel shows. It falls behind the number above when the last take is dropped: then the one
    /// before it has the panel again.
    private var shownTake: DictationSessionID?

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

    /// Admission closes on the same actor as begin, including during the
    /// idle transition between queued takes. Only an unopened press can go.
    public var isQuitting = false {
        didSet {
            guard isQuitting, !oldValue else { return }
            finishOpenTakes()
        }
    }

    public var hasUnfinishedTakes: Bool {
        currentSession != nil || isTakeWaiting || !pendingFiles.isEmpty || outstandingWrites > 0
            || capture.hasPendingPreservation || firstRecoverySweep != nil || disposer.isWriting
    }

    // A queued take is already new work. Promoting it, or finishing only part
    // of the queue, must not change the identity seen by a second Quit.
    public private(set) var lastAdmission: DictationSessionID?

    private var heldThrough: DictationSessionID?
    private var insertionTasks: DeadlineTasks?

    /// A lock also covers takes queued behind the one being recognized.
    /// Unlocking before their words are ready must never send them on.
    public func stopForSessionLock() {
        heldThrough = lastAdmission
        // A paste may still be waiting for a modifier. Leave recognition
        // and the handover to History running.
        insertionTasks?.cancelWork()
        finishOpenTakes()
    }

    private func finishOpenTakes() {
        // A press still waiting for the microphone has heard nothing.
        // Never open it after a lock or quit.
        for index in nextTakes.indices.reversed() {
            if case .taken = nextTakes[index].microphone { forgetNextTake(at: index) }
        }
        stopHandsFree()
        stop()
    }

    private func holdsInsertion(for session: DictationSessionID) -> Bool {
        guard let heldThrough else { return false }
        return session <= heldThrough
    }

    @MainActor
    public struct DeclinedQuit {
        private let admission: DictationSessionID?
        private let sweep: UUID?
        private let time: ContinuousClock.Instant

        public init(controller: DictationController?, at time: ContinuousClock.Instant = .now) {
            admission = controller?.lastAdmission
            sweep = controller?.firstRecoverySweep
            self.time = time
        }

        public func allowsRepeat(
            controller: DictationController?, meetingPending: Bool, at request: ContinuousClock.Instant = .now
        ) -> Bool {
            (meetingPending || controller?.hasUnfinishedTakes == true)
                && admission == controller?.lastAdmission
                && (controller?.firstRecoverySweep == nil || sweep == controller?.firstRecoverySweep)
                && time.duration(to: request) < .seconds(60)
        }
    }

    /// File work can outlive both the foreground grace and the recovery
    /// deadline. Only Quit waits for it, never the next press.
    private var outstandingWrites = 0
    private func finishInBackground(_ write: @escaping @MainActor () async -> Void) {
        outstandingWrites += 1
        Task { [weak self] in
            await write()
            self?.outstandingWrites -= 1
        }
    }

    @discardableResult
    private func containRecording(_ session: DictationSessionID, url: URL?) -> Task<Void, Never> {
        _ = capture.callOffStart(of: session)
        let work = Task.detached(priority: .userInitiated) { [capture] in
            await capture.containRecording(session: session, expectedURL: url)
        }
        finishInBackground { await work.value }
        return work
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
        if state == .inserting || (state == .transcribing && finalizationTask != nil && !cancellationRequested)
            || (state == .preparing && deferredStopRequested) {
            // The person goes on before the last take is done, or before it has begun.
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

        let take = TakeScope(expectsEnglish: expectsEnglish, clock: takeClock)
        let session = take.id
        let disposition = RecordingDisposition(dispose: { [disposer] in disposer.submit($0) })
        lastAdmission = session
        currentTake = take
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
        let eyesTake = eyesSource().map { EyesTake(take, source: $0) }
        eyes = eyesTake
        let camera = eyesTake == nil ? lipCamera() : nil
        (streamedSegments, liveWords, earlyReadings, voiceCleanerTake) = launchCapture(
            take: take, disposition: disposition, lipSound: camera?.sound, lipHears: camera?.hears,
            eyesTake: eyesTake
        )
        lips = camera.map {
            LipTake(session: session, source: $0.source, sound: $0.sound, hears: $0.hears, by: coordinator(of: $0.source))
        }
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
    /// `lipSound` is there when the camera may help this take, and `lipHears` where its reader hears, too.
    private func launchCapture(
        take: TakeScope,
        disposition: RecordingDisposition,
        turn: TakeTurn? = nil,
        lipSound: LipLiveSound? = nil,
        lipHears: EnglishLockTrack? = nil,
        eyesTake: EyesTake? = nil
    ) -> (
        stream: StreamedSegmentRecognizer?,
        live: LiveWords?,
        early: EarlyReadings<String>?,
        cleaner: CleanerTake?
    ) {
        let session = take.id
        let capture = capture
        disposition.beginWork()
        recordingRecovery.followRetry(disposition)
        if historyEndsWithApp?() == true { disposition.disableFailedCopies() }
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
        let displayLooks = source?.looks
        let initialLooks = source?.alwaysShows == true ? displayLooks : nil
        let hasLipSound = lipSound != nil
        let live = source.map { source in
            LiveWords(
                source: source,
                clock: takeClock,
                onLooksChange: { [capture] allowed in
                    guard let displayLooks else { return }
                    if allowed {
                        capture.setLiveLooks(displayLooks, for: session)
                    } else if !hasLipSound {
                        capture.setLiveLooks(nil, for: session)
                    }
                },
                show: { [weak self] text in
                    guard let self, self.isCurrent(session), self.state == .listening else { return }
                    self.onLiveWordsChange?(text)
                }
            )
        }
        let cleaner = voiceCleaner?()?.startTake(session: session)
        let cleanerTake = cleaner.map { CleanerTake(session: session, runner: $0) }
        // Follow long takes as usual. A cleaned win discards these plain readings.
        let hearing = transcribeSamples == nil ? nil : secondEar?()
        let early = hearing?.limitingEnglish(eyesTake?.english?.reads).follow(expectsEnglish: take.expectsEnglish)
        early?.turn = turn
        early?.leading?.turn = turn
        early?.english?.turn = turn
        take.addOptionalWait { [weak take] in
            guard take?.isCancelled == false else { return } // Full cleanup already stops them.
            early?.cancel()
            cleaner?.cancel()
            eyesTake?.end()
        }
        let onHeard: (@Sendable (ASRResult, [Float], Int) -> Void)? = live == nil && early == nil ? nil : {
            @Sendable result, samples, baseOffset in
            guard take.isAlive else { return }
            live?.heard(result, in: samples, baseOffset: baseOffset)
            early?.heard(result, in: samples, baseOffset: baseOffset)
        }
        let streamed = transcribeSamples.map { transcribe in
            let english = early?.english
            let recorded = eyesTake?.english?.track ?? lipHears
            let inTurn: @Sendable ([Float]) async throws -> ASRResult = { samples in
                try await turn?.wait()
                // The second one has begun already, and not with this very stretch.
                let listen: FirstListen? = english?.hasLookedAhead == true ? .alone : nil
                guard let listen = recorded?.listen(
                    to: samples, from: RecognitionCut.current.sampleOffset, beside: listen ?? .unasked
                ) ?? listen else { return try await transcribe(samples) }
                return try await FirstListen.$current.withValue(listen) { try await transcribe(samples) }
            }
            return StreamedSegmentRecognizer(
                session: session,
                transcribe: turn == nil && english == nil && recorded == nil ? transcribe : inTurn,
                onPartialText: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, take.isAlive else { return }
                        if let index = self.nextTakes.firstIndex(where: { $0.session == session }) {
                            self.nextTakes[index].words = partial
                            return
                        }
                        guard self.isCurrent(session),
                              self.state == .listening || self.state == .transcribing,
                              !self.cancellationRequested
                        else { return }
                        self.onLivePreviewChange?(partial)
                    }
                },
                onHeard: onHeard
            )
        }
        let follower = turn == nil && transcribeSamples != nil ? soundFollower?() : nil
        if turn == nil {
            takeFollower?.forget()
            takeFollower = follower
        }
        if let cleaner { early?.english?.clean { [weak cleaner] in await cleaner?.mixSoFar($0) } }
        let audioSink = Self.liveAudioSink(
            turn == nil ? onLiveAudioSamples : nil, cleaner: cleaner, follower: follower,
            english: early?.english, eyes: eyesTake?.provider
        )
        let streamUnbroken = streamsUnbroken(take, followedBy: early) && streamed != nil, streamsFrom = Self.streamsFrom(take)
        let opening = Task.detached(priority: .userInitiated) { [weak self] in
            guard take.isAlive else { return }
            // The sink hops nothing and holds nothing: `submit` is safe from
            // the capture's own queue and returns at once. Both callbacks are
            // bound to `take` at admission and refuse any foreign or cancelled take.
            let segmentSink: (@Sendable (DictationSessionID, LiveSegmentEvent) -> Void)? =
                streamed == nil && lipSound == nil ? nil : { @Sendable eventSession, event in
                    guard eventSession == session, take.isAlive else { return }
                    lipSound?.submit(event)
                    // A look that only the camera asked for is nobody else's.
                    if displayLooks == nil, case .look = event { return }
                    // First, so that a look in flight lets go of the engine.
                    live?.submit(event)
                    early?.submit(event)
                    streamed?.submit(event, session: eventSession)
                    switch event {
                    case let .commit(samples):
                        follower?.stretchEnded(samples.count)
                    case let .commitOverlapped(_, _, coreCount, _, endedUnbroken):
                        follower?.stretchEnded(
                            coreCount, keepOverlap: endedUnbroken ? OverlappedStreamPolicy.overlap : 0
                        )
                    case .startSpeculative, .cancelSpeculative, .look, .unbroken, .joined:
                        break
                    }
                }
            let boundAudioSink: (@Sendable (DictationSessionID, [Float]) -> Void)? =
                audioSink.map { sink in
                    { @Sendable eventSession, samples in
                        guard eventSession == session, take.isAlive else { return }
                        sink(samples)
                    }
                }
            let callbacks = CaptureCallbacks(
                liveSegmentSink: segmentSink,
                liveAudioSink: boundAudioSink,
                liveLooks: initialLooks ?? (lipSound == nil ? nil : .betweenPauses),
                endsUnbrokenSpeech: early?.wantsUnbrokenSpeech == true,
                streamsUnbrokenSpeech: streamUnbroken,
                streamsFrom: streamsFrom
            )
            let outcome: CaptureStartOutcome
            do {
                outcome = .started(
                    try await capture.startRecording(
                        session: session,
                        disposition: disposition,
                        callbacks: callbacks
                    )
                )
            } catch {
                outcome = .failed(String(describing: error))
            }
            if case .started = outcome, let eyesTake, take.isAlive {
                let provider = eyesTake.provider
                let clock = eyesTake.source.nowSeconds
                let frame = Task.detached(priority: .userInitiated) {
                    guard take.isAlive else { return }
                    if case let .arrived(hostSeconds) = await capture.firstFrame(for: session), take.isAlive {
                        provider.noteAudioStart(at: hostSeconds ?? clock())
                    }
                }
                take.addCancelHandler { frame.cancel() }
            }
            guard let self else {
                disposition.requestDelete()
                cleaner?.cancel()
                follower?.forget()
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
        take.addCancelHandler { opening.cancel() }
        return (streamed, live, early, cleanerTake)
    }

    /// Where every committed frame of the take goes. The cleaner and the
    /// follower hear on a queue of their own, never on the microphone's, and the
    /// microphone keeps this after the take, but not the take.
    private static func liveAudioSink(
        _ features: (@Sendable ([Float]) -> Void)?, cleaner: (any VoiceCleanerTakeRunning)?,
        follower: (any TakeSoundFollowing)?, english: EarlyEnglish?,
        eyes: (any TakeEncoderHintsProviding)? = nil
    ) -> (@Sendable ([Float]) -> Void)? {
        guard cleaner != nil || follower != nil || english != nil || eyes != nil else { return features }
        let queue = DispatchQueue(label: "is.waiwai.dictation.cleaner-sound", qos: .utility)
        return { [weak cleaner, weak follower, weak english, weak eyes] samples in
            features?(samples)
            queue.async { [cleaner, follower, english, eyes] in
                follower?.hear(samples)
                cleaner?.hear(samples)
                english?.hear(samples)
                eyes?.hearAudio(samples)
            }
        }
    }

    private func captureDidStart(
        _ outcome: CaptureStartOutcome,
        session: DictationSessionID,
        disposition: RecordingDisposition
    ) async {
        if case .started = outcome,
           let take = isCurrent(session) ? currentTake : nextTakes.first(where: { $0.session == session })?.take,
           let key = takeMicrophone?() {
            take.microphone = key
            if let date = voiceSampleDate?(key) {
                let reading = UsualVoice.Reading(microphone: key, sample: date)
                take.voiceReading = reading
                if let inputLevel {
                    Task {
                        if let level = await inputLevel() { reading.inputLevel.set(level) }
                    }
                }
            }
        }
        if let index = nextTakes.firstIndex(where: { $0.session == session }) {
            microphoneAnswered(outcome, nextTakeAt: index)
            return
        }
        guard case let .started(startedURL) = outcome else {
            await fail(session: session)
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
        if isCurrent(session), state == .listening, !cancellationRequested {
            showListeningOnceAwake(session: session)
        }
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

        // The release that came while the engine was rising is processed here -
        // exactly once.
        //
        // The state above is deliberately not gated on sound, because a silent
        // device may never deliver a frame and the person must still be able to
        // stop the session. Only the red dots and quieter sound wait.
        if deferredStopRequested {
            deferredStopRequested = false
            finish()
        }
    }

    /// Wait once per microphone, even if the take becomes current while
    /// waiting. The owner alone cannot tell us whether the key is still down.
    private func showListeningOnceAwake(session: DictationSessionID) {
        let capture = capture
        Task { [weak self] in
            guard await capture.waitUntilAwake(), let self, self.microphoneOwner == session else { return }
            let elapsed: TimeInterval
            if self.isCurrent(session) {
                guard self.state == .listening, !self.cancellationRequested else { return }
                elapsed = self.elapsedSeconds()
            } else {
                guard let take = self.nextTakes.last, take.session == session, take.isOpen,
                      case let .open(_, since) = take.microphone else { return }
                elapsed = self.now().timeIntervalSince(since)
            }
            self.awakeSession = session
            self.tellPanel(.listening, elapsed: elapsed, session: session)
            self.onMicrophoneAwake?()
        }
    }

    private func stopHearing(_ session: DictationSessionID) {
        guard awakeSession == session else { return }
        awakeSession = nil
        onMicrophoneStopped?()
    }

    // MARK: - Stop

    /// The hotkey is released (or pressed a second time in hands-free mode).
    public func stop() { stop(releasedAt: .now) }

    /// The keyboard can also tell a tap from a hold before the double-tap wait.
    public func stop(releasedAt: ContinuousClock.Instant, pressedAt: ContinuousClock.Instant? = nil) {
        let hold = pressedAt?.duration(to: releasedAt)
        if let index = nextTakes.indices.last {
            // The takes before it are over, so the key is about this one.
            if nextTakes[index].isOpen, !nextTakes[index].isHandsFree {
                nextTakes[index].keyHold = hold
                stopNextTake(at: index, releasedAt: releasedAt)
            }
            return
        }
        if currentSession != nil, !isHandsFree, stopRequestedAt == nil { keyHold = hold }
        switch DictationStopPolicy.decideStop(state: state, isHandsFree: isHandsFree) {
        case .stopNow:
            markStopRequested(releasedAt: releasedAt)
            finish()
        case .deferUntilListening:
            markStopRequested(releasedAt: releasedAt)
            lips?.keyIsUp()
            eyes?.keyIsUp()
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
            lips?.keyIsUp()
            eyes?.keyIsUp()
            deferredStopRequested = true
            if let session = currentSession { stopArrivedBeforeTheMicrophoneOpened(session: session) }
        case .idle, .transcribing, .inserting:
            break
        }
    }

    /// Sleep stops the open microphone. A full buffer also names its
    /// session, so a late callback cannot stop a later dictation.
    @discardableResult
    public func stopEarly(session: DictationSessionID? = nil, saying notice: DictationNotice) -> Bool {
        guard let take = nextTakes.last?.take ?? currentTake,
              session == nil || session == take.id,
              isNextTakeOpen || takeBeingSaid == take.id,
              stopAtCaptureMemoryLimit(session: take.id) else { return false }
        take.earlyStopNotice = notice
        return true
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
            lips?.keyIsUp()
            eyes?.keyIsUp()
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
        releasedAt = nil
        currentTake?.withdrawRelease()
        keyHold = nil
        isHandsFreeActive = true
    }

    /// The press was a tap, and it answers `asker`. The microphone has been open since then, so no word is
    /// clipped, and it stays open until the next press. `false` where no take is open.
    public func answer(_ asker: TargetApplication) -> Bool {
        guard state == .preparing || state == .listening, nextTakes.isEmpty, !cancellationRequested else { return false }
        targetApplication = asker
        promoteToHandsFree()
        return true
    }

    private func finish() {
        // Finalization runs exactly once: otherwise the text will be inserted twice.
        guard finalizationTask == nil, state == .listening else { return }

        // One input for all four stop paths: stop, stopHandsFree,
        // and delayed release - everyone comes here.
        markStopRequested()
        lips?.keyIsUp()
        eyes?.keyIsUp()
        streamedSegments?.keyUp()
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
        // A later take may already be recording hands-free when this one gets its turn.
        if !isNextTakeOpen { isHandsFreeActive = false }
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
        if capture.callOffStart(of: session) {
            // Nothing was heard, and what comes now isn't meant for Ramble.
            if wasTapped(keyHold ?? beganAt?.duration(to: stopSLORequestedAt)) {
                cancelCurrentSession(session)
            } else {
                microphoneStartTookTooLong(session: session)
            }
            return
        }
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

    /// Too short for a word.
    private func wasTapped(_ hold: Duration?) -> Bool {
        hold.map { $0 >= .zero && $0 / .seconds(1) < DictationDurationPolicy.minimum } ?? false
    }

    private static var microphoneCameTooLate: DictationNotice {
        microphoneStopped(.lost, reason: .microphoneStartTimedOut)
    }

    /// Where the sound of a dictation is that nobody wrote down.
    private enum SoundPlace {
        case inRamble(URL)
        /// Left where the next start of the app finds it.
        case nextStart
        /// Nobody knows it, and it didn't become known in time.
        case perhaps
        case lost
        /// The person deleted it.
        case deleted

        var url: URL? { if case let .inRamble(url) = self { url } else { nil } }
    }

    /// The one message about a dictation that failed: what happened, and where its sound is.
    private static func notice(
        _ topic: NoticeTopic, _ whatHappened: String, _ sound: SoundPlace, reason: DictationFailureReason?
    ) -> DictationNotice {
        // "Open Ramble" leads there.
        let isShown = topic.button == .openRamble
        let whereItIs = switch sound {
        case .inRamble where isShown: ""
        case .inRamble where topic == .notWrittenDown: L10n.tr(" The recording is in Ramble.")
        case .inRamble: L10n.tr(" What you said until then is in Ramble.")
        case .nextStart: L10n.tr(" Your recording is saved. You’ll find it in Ramble the next time you open it.")
        case .perhaps: " " + L10n.tr("If Ramble can bring this recording back, you’ll find it in Ramble.")
        case .lost: L10n.tr(" The recording couldn’t be kept.")
        case .deleted: ""
        }
        let isLost = if case .lost = sound { !isShown } else { false }
        return DictationNotice(
            kind: .failure, topic: isLost ? .speechIsLost : topic, message: whatHappened + whereItIs,
            recoveryAudio: sound.url, reason: reason
        )
    }

    private static func microphoneStopped(_ sound: SoundPlace, reason: DictationFailureReason) -> DictationNotice {
        notice(.microphoneStopped, L10n.tr("The microphone stopped."), sound, reason: reason)
    }

    private static func notWrittenDown(_ sound: SoundPlace, reason: DictationFailureReason) -> DictationNotice {
        notice(.notWrittenDown, L10n.tr("Couldn’t write this down."), sound, reason: reason)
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
        earlyReadings?.cancel()
        endLips(for: session)
        endEyes(for: session)
        endCleaner(for: session)
        leaveFailedCaptureForRecovery(session)
        containRecording(session, url: nil)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.report(Self.microphoneCameTooLate, session: session, allowCancellation: true)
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

    private func markStopRequested(releasedAt event: ContinuousClock.Instant = .now) {
        if stopRequestedAt == nil {
            stopRequestedAt = monotonicNow()
            stopSLORequestedAt = .now
            releasedAt = event
            if let take = currentTake { limitOptionalWork(take, from: event, hasCleaner: voiceCleanerTake != nil) }
        }
    }

    /// Work started alongside the first reader must stop even if that reader is still busy.
    private func limitOptionalWork(_ take: TakeScope, from release: ContinuousClock.Instant, hasCleaner: Bool) {
        let end = release + (hasCleaner
            ? VoiceCleanerSource.postKeyUpLimit - VoiceCleanerSource.timeToInsert
            : max(
                Self.whisperPatience, Self.fromTheKey(secondEar?()?.limit(SecondEarSource.longestTake) ?? .zero),
                russianPatience(for: take.id)
            ))
        take.cap(at: end)
        endOptionalWork(of: take, at: end)
    }

    /// Nothing, unless the file of one person's own trial lies there (`RussianLips`).
    private func russianPatience(for session: DictationSessionID) -> Duration {
        let lips = self.lips(for: session) ?? nextTakes.first { $0.session == session }?.lips
        return lips?.source.russian?.patience ?? .zero
    }

    private func endOptionalWork(of take: TakeScope, at end: ContinuousClock.Instant) {
        let timer = Task { [weak self, weak take, clock = take.clock] in
            try? await clock.sleep(until: end, tolerance: nil)
            guard let take, take.isAlive, take.end == end else { return }
            take.endSharedWaits()
            // Of the lips only the Russian reader goes on, where it may.
            if let russianEnd = self?.lips(for: take.id)?.russianEnd, russianEnd > end {
                self?.lips?.isLate = true
                try? await clock.sleep(until: russianEnd, tolerance: nil)
                guard take.isAlive else { return }
            }
            self?.endLips(for: take.id, unasked: .tooLate)
        }
        take.addCancelHandler { timer.cancel() }
    }

    /// The cleaner's end was the end of all. Where it has nothing to do, the helper has
    /// its own again, unless the next take needs the recognizer already.
    private func leaveTheCleanersEnd(of take: TakeScope, releasedAt: ContinuousClock.Instant) {
        guard nextTakes.first?.stopped == nil else { return }
        take.withdrawRelease()
        limitOptionalWork(take, from: releasedAt, hasCleaner: false)
    }

    /// The longest a person waits after the key for a helper that may take `own`.
    private nonisolated static func fromTheKey(_ own: Duration) -> Duration { own * 1.5 }

    /// Re-read the switch when asking. The helper's time is its own and begins when it
    /// is asked, however long the first one took. `fromTheKey` ends it all the same.
    private var helper: SecondEarSource? {
        guard var source = secondEar?(), let take = currentTake, let releasedAt else { return nil }
        source.scope = take
        source.limit = { [limit = source.limit] count in
            let own = limit(count)
            return take.remaining(upTo: min(own, ContinuousClock.now.duration(to: releasedAt + Self.fromTheKey(own))))
        }
        return source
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
                if currentDisposition?.mayKeepFailedCopy == false { recording.disposition.disableFailedCopies() }
                if currentDisposition?.state == .deleteRequested {
                    recording.disposition.requestDelete()
                } else {
                    if currentDisposition?.isDeleted == true {
                        _ = recording.disposition.markDeletedAfterWork()
                    }
                    if currentDisposition?.state == .keepInBackground {
                        recording.disposition.keepInBackground()
                    }
                }
                recordingRecovery.followRetry(recording.disposition)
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
        for recording: CapturedRecording, untilQuit: Bool = false
    ) async throws -> (url: URL, rebuiltFromPCM: Bool) {
        do {
            return (try await readableURL(for: recording), false)
        } catch let readableFailure {
            if historyEndsWithApp?() == true { recording.disposition.disableFailedCopies() }
            if untilQuit {
                // This handover already runs behind the foreground grace. A late
                // success must still reach the temporary list that Quit clears.
                if let copy = try? await rebuildForRecovery(recording) { return (copy, true) }
                return (try await recording.readableURL(), false)
            }
            let rebuilt = try await withTranscriptionDeadline(recordingPreserveDeadline) { [self] in
                try await rebuildForRecovery(recording)
            }
            guard let rebuilt else { throw readableFailure }
            return (rebuilt, true)
        }
    }

    /// The deadline can stop waiting while the only copy is still being written.
    /// Count inside the worker so only its return releases Quit.
    private func rebuildForRecovery(_ recording: CapturedRecording) async throws -> URL? {
        try Task.checkCancellation()
        outstandingWrites += 1
        defer { outstandingWrites -= 1 }
        let url = try await recording.materializedRecoveryURL()
        if let url {
            recording.disposition.register([url])
            if recording.disposition.isDeleted { throw CancellationError() }
            if Task.isCancelled { await leaveOneFile(recording.url, or: url) }
        }
        return url
    }

    /// Nobody waits for the copy any more, so automatic recovery brings the take back. Its own
    /// file may have been written meanwhile, and then it would come back twice.
    private func leaveOneFile(_ own: URL, or copy: URL) async {
        guard own != copy else { return }
        let duplicate = await Task.detached(priority: .utility) { () -> URL? in
            // The rebuild has the complete samples. Even a failed write can leave a file of that size.
            guard FileManager.default.isReadableFile(atPath: copy.path) else { return nil }
            return FileManager.default.contentsEqual(atPath: own.path, andPath: copy.path) ? copy : own
        }.value
        if let duplicate { disposer.submit(duplicate) }
    }

    /// Asks `isUntaughtWhisper`. What Voice Lock found is known already, so this takes a
    /// moment; whoever goes on dictating never waits for it.
    private func wasUntaughtWhisper(
        _ samples: [Float], microphone: String?, session: DictationSessionID
    ) async -> Bool {
        guard let isUntaughtWhisper, !samples.isEmpty, nextTakes.isEmpty, shouldContinue(session) else { return false }
        let take = currentTake, inputLevel = take?.voiceReading?.level
        let question = Task {
            (try? await withTranscriptionDeadline(.milliseconds(250)) {
                await isUntaughtWhisper(samples, microphone, inputLevel)
            }) == true
        }
        let cancel = take?.addCancelHandler { question.cancel() }
        let wait = (take?.remaining() ?? .zero) > .zero ? take?.addOptionalWait { question.cancel() } : nil
        defer {
            if let cancel { take?.removeCancelHandler(cancel) }
            if let wait { take?.removeOptionalWait(wait) }
        }
        return await question.value
    }

    /// The words of a whisper that Voice Lock left blank, written as every dictation is, or
    /// nothing. Bounded by `whisperPatience`, and never dropped for a stray tap or queued take.
    private func wordsOfABlankWhisper(
        _ samples: [Float], signs: VoiceLockWhisperSigns, aim: AimSigns?, isSoftVoice: Bool, target: TargetApplication?,
        session: DictationSessionID
    ) async -> TextPipeline.Run? {
        let route = readTwiceRoute.flatMap { $0.session == session ? $0.route : nil }
        var words: TextPipeline.Run?
        let isAlone = BlankWhisper.isOne(signs)
        if canGoOn(session), isAlone || isSoftVoice || aim?.isWhisper == true {
            words = await readBlankWhisper(samples, besidePeople: !isAlone && !isSoftVoice, target: target, session: session)
        }
        if canGoOn(session) {
            onBlankTake?(WhisperNumbers(wasOffered: words != nil, route: route, aim: aim, signs: signs))
        }
        return words
    }

    /// Whether a whisper that Voice Lock left blank goes in, or stays in History. Three microphones and the voice know
    /// that by themselves (`BlankWhisper.isProbablyThePerson`). Who has "Aim the microphones at me" off, or a Mac with
    /// one, has no answer yet. There the English model is asked, which has just read it: it writes words for an empty
    /// room, too, but it doubts them. Of a colleague's words it is as sure as of the person's, so it isn't asked where
    /// there may be a voice. Otherwise, for other languages, and without that model, the network listens to the one
    /// microphone: it takes no voice for a whisper, but misses the softest whispers. Neither knows whose whisper it is,
    /// so one that is nothing like the person stays out.
    /// All of them are asked only here, where the words would stay out.
    private func isOneWhisper(
        _ samples: [Float], signs: VoiceLockWhisperSigns, in recording: CapturedRecording
    ) async -> Bool {
        if let aim = recording.aimSigns {
            return await BlankWhisper.isProbablyThePerson(signs, aim: aim, voice: voiceMarksForLostWords?(samples))
        }
        guard recording.pieceSigns.isEmpty, BlankWhisper.isOne(signs),
              await !BlankWhisper.isSomebodyElses(voiceMarksForLostWords?(samples)) else { return false }
        if let certainEnglish, !BlankWhisper.mayHoldAVoice(signs), samples.count <= SecondEarSource.longestTake {
            let words = try? await withTranscriptionDeadline(Self.whisperPatience) { await certainEnglish(samples) }
            if let words = words ?? nil, TwoReaders.isSureOfEnglish(words) { return true }
        }
        return BlankWhisper.isTheOnlyOne(signs, aim: await signsOfOneMicrophone?(samples)?.ofOneMicrophone)
    }

    private func readBlankWhisper(
        _ samples: [Float], besidePeople: Bool, target: TargetApplication?, session: DictationSessionID
    ) async -> TextPipeline.Run? {
        guard let readWithoutVoiceLock, canGoOn(session) else { return nil }
        let take = currentTake
        let question = Task { () -> String? in
            let read = try? await withTranscriptionDeadline(Self.whisperPatience) {
                await readWithoutVoiceLock(samples, besidePeople)
            }
            return read ?? nil
        }
        let cancel = take?.addCancelHandler { question.cancel() }
        defer { if let cancel { take?.removeCancelHandler(cancel) } }
        guard let text = await question.value, EmptyTakeFallback.hasSpokenContent(text),
              EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000), canGoOn(session) else { return nil }
        let written = await Self.processed(
            ParagraphBreaks.mark(text, words: []), words: [], by: pipeline(target).withoutReturn, scorer: nil, displaced: false
        )
        return EmptyTakeFallback.hasSpokenContent(written.output.text) && canGoOn(session) ? written : nil
    }

    /// What the lips said in a take of `seconds` in which nobody was heard, or nothing.
    /// Whoever goes on dictating at once never waits for it.
    /// - Parameters:
    ///   - samples: the English model listens to them once more.
    ///   - ear: what is known already of what was heard in it.
    private func wordsWithoutASound(
        lasting seconds: Double, in samples: [Float]?, besides ear: OnlyLips.Ear, target: TargetApplication?, session: DictationSessionID
    ) async -> TextPipeline.Run? {
        guard readsLipsWithoutASound?() == true, nextTakes.isEmpty, canGoOn(session) else { return nil }
        endLips(for: session)
        guard let film = filmOfNoWords, film.session == session else { return nil }
        if !ear.expectsEnglish, let samples, let run = await russianWithoutRamblesWords(film, samples, target: target, session: session) { return run }
        guard canGoOn(session), nextTakes.isEmpty, filmOfNoWords?.session == session else { return nil }
        let end = ContinuousClock.now + OnlyLips.patience, take = currentTake
        let question = Task { () -> LipReading? in
            let read = try? await withTranscriptionDeadline(OnlyLips.patience) { await film.readAlone(lasting: seconds, until: end) }
            return read ?? nil
        }
        let listener = helper?.sureEnglish
        let listening = Task { () -> [TwoReaders.Word]? in
            guard let listener, let samples, !samples.isEmpty, samples.count <= SecondEarSource.longestTake else { return nil }
            let words = try? await withTranscriptionDeadline(OnlyLips.patience) { await listener(samples) }
            return words ?? nil
        }
        let stop = { @Sendable in
            question.cancel()
            listening.cancel()
        }
        stopAskingOnlyTheLips = stop
        let cancel = take?.addCancelHandler(stop)
        defer {
            stopAskingOnlyTheLips = nil
            listening.cancel()
            if let cancel { take?.removeCancelHandler(cancel) }
        }
        let said = await question.value
        var ear = ear
        if said != nil {
            let heardWords = await listening.value ?? []
            let heardEnglish = heardWords.map(\.text).joined(separator: " ")
            if !ear.refusedAVoice
                && (EnglishEyesRule.runaway(heardEnglish, seconds: seconds) || EnglishEyesRule.loops(heardEnglish)) {
                ear.words = []
            } else {
                ear.words = heardWords
            }
            let mayBeShort = ear.expectsEnglish && SecondEar.mayBeShortEnglish(ear.english)
            ear.isEnglish = mayBeShort || helper?.language(of: ear.english) == .english
            if let samples, !samples.isEmpty {
                let signs = await Task.detached(priority: .userInitiated) { BlankWhisper.signs(of: samples) }.value
                // A colleague who talks softly has little pitch, too, and only the network knows them by their voice.
                ear.heardOneWhisper = BlankWhisper.isTheOnlyOne(signs, aim: ear.signs)
                    || BlankWhisper.isOne(signs) && ear.signs?.soundsSpoken != true
            }
        }
        // Somebody who locked the screen meanwhile wants nothing from it any more.
        guard canGoOn(session), nextTakes.isEmpty, filmOfNoWords?.session == session else { return nil }
        var written: TextPipeline.Run?
        if let said, let sentence = OnlyLips.sentence(said, besides: ear) {
            // A guess may be wrong. It never sends a message off.
            written = await Self.processed(
                ParagraphBreaks.mark(sentence, words: []), words: [], by: pipeline(target).withoutReturn, scorer: nil, displaced: false
            )
            guard canGoOn(session) else { return nil }
        }
        let isWritten = written.map { EmptyTakeFallback.hasSpokenContent($0.output.text) } == true
        let report = LipsReport(
            film.sight, isWritten ? .onlyLips : said == nil ? film.sight.problem ?? .noAnswer : .notSure,
            alone: said.map { .init($0, expectsEnglish: ear.expectsEnglish) }
        )
        lastSight = (session, report)
        onLipsReport?(report)
        return isWritten ? written : nil
    }

    /// A Russian take that "Only me" left empty, read by the model that hears and sees. Nil without its trial file.
    private func russianWithoutRamblesWords(
        _ film: LipTake, _ samples: [Float], target: TargetApplication?, session: DictationSessionID
    ) async -> TextPipeline.Run? {
        guard let russian = film.source.russian, !samples.isEmpty else { return nil }
        let end = ContinuousClock.now + russian.patience, take = currentTake
        let question = Task { () -> String? in
            let said = try? await withTranscriptionDeadline(russian.patience) { await film.readRussianAlone(samples, until: end) }
            return said ?? nil
        }
        let stop = { @Sendable in question.cancel() }
        stopAskingOnlyTheLips = stop
        let cancel = take?.addCancelHandler(stop)
        defer {
            stopAskingOnlyTheLips = nil
            if let cancel { take?.removeCancelHandler(cancel) }
        }
        guard let sentence = await question.value, canGoOn(session), nextTakes.isEmpty, filmOfNoWords?.session == session else { return nil }
        // It may be wrong, and then it never sends a message off.
        let written = await Self.processed(
            ParagraphBreaks.mark(sentence, words: []), words: [], by: pipeline(target).withoutReturn, scorer: nil, displaced: false
        )
        guard canGoOn(session), EmptyTakeFallback.hasSpokenContent(written.output.text) else { return nil }
        let report = LipsReport(film.sight, .onlyLips)
        lastSight = (session, report)
        onLipsReport?(report)
        return written
    }

    /// Puts in what the lips said where nobody was heard, like every other dictation: at once, with the same
    /// way back. Nothing learns from it.
    private func write(
        _ run: TextPipeline.Run, unheardIn recording: CapturedRecording, target: TargetApplication?, session: DictationSessionID
    ) async {
        await handOverToTheNextTake(beforeWritingTo: target, session: session)
        guard canGoOn(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        // Publishing the state can end the take. `insert` asks again.
        state = .inserting
        presentOverlay(.inserting, elapsed: 0, session: session)
        recording.disposition.markWords(.guess)
        let run = Self.asAGuess(run, for: target)
        let outcome = await insert(
            run.output, provenance: run.provenance, recognizedAt: .now, microphoneStartup: nil,
            microphone: recording.microphone, phases: nil, target: target, session: session
        )
        var notice: DictationNotice?
        if case let .ended(said) = outcome { notice = said }
        let wordsDidNotLand = notice?.wordsDidNotLand == true
        guard let archive = await archiveTake(
            text: run.output.text, recording: recording, words: [], target: target, wordsLeftOut: true, lockCouldNotCheck: false,
            keepForRecoveryOnLoss: wordsDidNotLand, trackRetryFile: true, session: session
        ), case .ended = outcome else { return }
        if let text = notice?.recoverableText { pendingRecovery = RecoveredDictation(text: text) }
        // A press that only ended the wait for a paste nobody read is no take.
        if notice?.insertionFailure == .pasteNotRead, !holdsInsertion(for: session), let last = nextTakes.last,
           case .taken = last.microphone { forgetNextTake(at: nextTakes.count - 1) }
        await end(
            session, saying: notice, audioNotSaved: archive == .textOnly, lostAudio: notice == nil ? recording.lostAudio : nil,
            offer: takeBackOffer(session, from: target)
        )
    }

    /// What goes in although Ramble isn't sure of it. Words can be taken back, a sent message can't. In a terminal a
    /// line break can run what stands before it, and Ramble doesn't know every terminal: only prose keeps its lines.
    private static func asAGuess(_ run: TextPipeline.Run, for target: TargetApplication?) -> TextPipeline.Run {
        let isProse = PromptModePolicy().mode(for: target) == .prose, said = run.output.text
        let text = isProse ? said : said.split(whereSeparator: \.isNewline).joined(separator: " ")
        return TextPipeline.Run(
            output: TextPipeline.Output(text: text, command: nil),
            provenance: text == said ? run.provenance : PipelineProvenance(
                afterDictionary: run.provenance.afterDictionary, finalText: text, spans: ProtectedSpanDetector.detect(in: text)
            )
        )
    }

    /// A later press can take the window even while this ending waits for it.
    private func takeBackOffer(_ session: DictationSessionID, from target: TargetApplication?) -> TakeBackOffer? {
        guard target?.takesWords == nil, nextTakes.isEmpty, onUnsureWordsWritten != nil else { return nil }
        return { [weak self, lastAdmission] in
            guard let self, self.lastAdmission == lastAdmission, self.state == .idle, self.nextTakes.isEmpty else { return }
            self.onUnsureWordsWritten?(session, target)
        }
    }

    /// Not surely the person's, so nothing goes in and nobody is asked. The take is in History with its words, and one
    /// short line says so. With Rewrite they are an instruction, and a guess changes no text.
    private func stayOut(
        _ text: String, words: [ASRResult.Word] = [], because reason: DraftHoldReason,
        leftOutByLock: Bool = false, lockCouldNotCheck: Bool = false,
        recording: CapturedRecording, target: TargetApplication?, session: DictationSessionID
    ) async {
        guard let archive = await archiveTake(
            text: text, recording: recording, words: words, target: target, wordsLeftOut: leftOutByLock,
            lockCouldNotCheck: lockCouldNotCheck, keepForRecoveryOnLoss: true, trackRetryFile: true,
            session: session, isOtherVoice: true, holdReason: reason
        ) else { return }
        await end(
            session, saying: Self.leftOut(because: reason, isKept: archive != .notKept), audioNotSaved: archive == .textOnly
        )
    }

    private func canGoOn(_ session: DictationSessionID) -> Bool { shouldContinue(session) && !isRunningTakeDeleted }

    /// The only message about a take that ended without one, because nobody knew yet where its sound is.
    private func reportLate(_ notice: DictationNotice, for session: DictationSessionID, file: RecordingDisposition) {
        guard file.state != .deleteRequested, deletedThrough.map({ session > $0 }) ?? true else { return }
        // A later dictation has the window by now, and the ear.
        let isNews = state == .idle && currentSession == nil && nextTakes.isEmpty && shownTake == session
        if isNews || notice.kind == .failure { onNotice?(notice) }
        guard isNews else {
            if notice.topic.outlastsTheNextTake { presentNotice(notice, session: session) }
            return
        }
        guard currentSession == nil else { return }
        if notice.wordsDidNotLand { soundDispatcher.submit(session: session) }
        presentNotice(notice, session: session)
    }

    /// The sweep skipped this file while the microphone or reader still needed it.
    private func leaveFailedCaptureForRecovery(_ session: DictationSessionID, file: RecordingDisposition? = nil) {
        guard isCurrent(session), let file = file ?? currentDisposition else { return }
        keepForRecovery(file, session: session)
    }

    private func keepForRecovery(_ file: RecordingDisposition, session: DictationSessionID) {
        if wasDeleted(session) {
            file.requestDelete()
        } else if file.keepInBackground() {
            leftForRecovery.append(file)
        }
    }

    private func startHandover(_ recording: CapturedRecording, session: DictationSessionID) -> Bool {
        let deleted = deletedThrough.map { session <= $0 } ?? false
        guard !deleted, recording.disposition.state != .deleteRequested else {
            recording.disposition.requestDelete()
            return false
        }
        pendingFiles[session] = recording.disposition
        return true
    }

    /// Move a proven-readable take into safekeeping, and say where it is.
    /// A zero-header or still-draining file is left in Takes for launch-time
    /// repair instead of being advertised as a usable recovery recording.
    private func preserveForRetry(
        _ recording: CapturedRecording,
        session: DictationSessionID
    ) async -> SoundPlace {
        defer {
            pendingFiles[session] = nil
            if !isCurrent(session) { activeRecoveryTickets[session] = nil }
        }
        do {
            let source = try await recoverySourceURL(for: recording)
            let ticket = recordingRecovery.beginPreserve(source.url)
            if recording.disposition.state == .deleteRequested {
                ticket.requestDelete()
            }
            activeRecoveryTickets[session] = ticket
            // The foreground has its own deadline. Keep the actual transaction
            // and its delete handle together until the store answers.
            let saved: URL?
            switch await ticket.value() {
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
                if recording.disposition.state != .deleteRequested {
                    leftForRecovery.append(recording.disposition)
                }
                saved = nil
            case .deleted:
                saved = nil
            case .notCommitted:
                return .lost
            }
            if source.rebuiltFromPCM, saved != nil {
                // The complete rebuilt WAV is now in Recovery. The original
                // file belongs to a failed/possibly wedged writer and may be
                // truncated; unlinking its path is safe even while its old FD
                // is still being released.
                disposer.submit(recording.url)
            }
            return saved.map(SoundPlace.inRamble) ?? .lost
        } catch {
            let disposition = recording.disposition
            let onDisk = (try? await withTranscriptionDeadline(recoveryForegroundGrace) {
                await Task.detached { disposition.isOnDisk }.value
            }) == true
            let timedOut = error is RecordingFinalizationTimeout || error is TranscriptionTimeout
            if (onDisk || timedOut), disposition.state != .deleteRequested {
                leftForRecovery.append(disposition)
            }
            return timedOut ? .perhaps : onDisk ? .nextStart : .lost
        }
    }

    /// The foreground waits only a moment for the disk. `nil` where that wasn't enough: then nothing is
    /// said now, and `say` words the one message once it is known where the sound is, or can't be.
    private func preserveWithinForegroundGrace(
        _ recording: CapturedRecording,
        session: DictationSessionID,
        say: @escaping @MainActor (SoundPlace) -> DictationNotice
    ) async -> SoundPlace? {
        guard startHandover(recording, session: session) else { return .deleted }
        let background = Task { [weak self] in
            guard let self else { return SoundPlace.lost }
            return await self.preserveForRetry(recording, session: session)
        }
        do {
            return try await withTranscriptionDeadline(min(recoveryForegroundGrace, recordingPreserveDeadline)) {
                await background.value
            }
        } catch {
            Task { [weak self, foreground = finalizationTask, recordingPreserveDeadline] in
                let sound = (try? await withTranscriptionDeadline(recordingPreserveDeadline) {
                    await background.value
                }) ?? .perhaps
                await foreground?.value
                self?.reportLate(say(sound), for: session, file: recording.disposition)
            }
            return nil
        }
    }

    /// End a take without words. Keep sound for History unless a brief press
    /// left too little to recognize.
    ///
    /// `leftOutByLock` is a take Voice Lock left empty. Its sound is kept the
    /// same way, and only where it heard a voice and refused it is that the reason
    /// the person is given (`BlankWhisper.isAVoice`).
    /// `hadWords` says the recognizer wrote words before the lock took them
    /// out: that take was speech, however quiet, and is never called silence.
    /// `keptOut` are those words. Where the lips say them, too, they were the person's.
    private func endWordlessTake(
        _ recording: CapturedRecording,
        samples: [Float]?,
        target: TargetApplication?,
        session: DictationSessionID,
        leftOutByLock: Bool = false,
        hadWords: Bool = false,
        strangerAlone: Bool = false,
        keptOut: String? = nil,
        lockCouldNotCheck: Bool = false,
        isDoubted: Bool = false,
        interruption: DictationNotice? = nil,
        cleaner: (any VoiceCleanerTakeRunning)? = nil
    ) async {
        defer { cleaner?.cancel() }
        let microphone = currentTake?.microphone
        // A short recording can hold a word even when the engine cannot
        // read it. Ask the same question of the file and the live samples.
        let short = !DictationDurationPolicy.isWorthTranscribing(duration: recording.duration)
        var heard = samples
        if !hadWords, heard?.isEmpty != false, let readSamples, let file = try? await readableURL(for: recording) {
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            heard = try? await withTranscriptionDeadline(recordingReadableDeadline) {
                try await readSamples(file)
            }
        }
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        let notice: DictationNotice
        let empty = short && heard?.isEmpty != false && (recording.duration == 0
            || (readSamples == nil && recording.duration < SilentTakePolicy.tap))
        let silent = SilentTakePolicy.heardOnlySilence(heard)
        // A real microphone always hears the room, so a touched key has sound in it,
        // too. What the Lock left out may still be the person's own whisper.
        let isTouch = interruption == nil && !wasDown(recording, for: DictationDurationPolicy.minimumHoldForSilentInput)
        // A short word said softly is no room, and it is kept as every longer take is.
        let isQuiet = SilentTakePolicy.isQuiet(heard)
        let isRoom = isTouch && !leftOutByLock && isQuiet && !SilentTakePolicy.standsOut(heard)
        let isRead = isReadFromTheScreen?(session) == true, sound = silent ? nil : heard
        let isEnglishExpected = currentTake?.expectsEnglish ?? expectsEnglish
        /// The person moved their lips and nobody was heard, or nobody knew whose words `heard` were.
        func wasReadFromTheLips(
            besides heard: String? = nil, refusedAVoice: Bool = false, besideAVoice: Bool = false, isTheirSoftVoice: Bool = false
        ) async -> Bool {
            guard interruption == nil, !short, !isTouch, !isRead, let run = await wordsWithoutASound(
                lasting: recording.duration, in: sound, besides: OnlyLips.Ear(
                    text: heard, signs: recording.aimSigns, expectsEnglish: isEnglishExpected, isTheirSoftVoice: isTheirSoftVoice,
                    refusedAVoice: refusedAVoice, isBesideAVoice: besideAVoice
                ),
                target: target, session: session
            ) else { return false }
            // Neither a rewrite nor a reply can offer Undo for a guess.
            if transformBeforeInsert != nil || target?.takesWords != nil {
                await stayOut(run.output.text, because: .onlyLips, recording: recording, target: target, session: session)
            } else {
                await write(run, unheardIn: recording, target: target, session: session)
            }
            return true
        }
        if !hadWords, empty || silent || isRoom || (isTouch && short) {
            if await wasReadFromTheLips() { return }
            await discard(recording.url, session: session)
            if interruption == nil, isEmptyTap(recording) {
                return await finishWithoutInsertion(session: session)
            }
            if short && !empty && !silent {
                // A late microphone can leave less sound than the length of the press.
                if !isHandsFree, recording.duration >= SilentTakePolicy.tap, heard?.isEmpty == false {
                    let hint = DictationNotice(
                        kind: .info,
                        topic: .tooShort,
                        message: L10n.tr("Too short. Hold the key a little longer."),
                        wordsDidNotLand: true
                    )
                    await report(hint, session: session)
                }
                return await finishWithoutInsertion(session: session)
            }
            let silence = DictationNotice(
                kind: short ? .failure : .warning, topic: .noSound,
                message: microphoneName?().map { L10n.tr("No sound from %@.", $0) } ?? L10n.tr("The microphone recorded nothing."),
                wordsDidNotLand: true, reason: short ? .silentInput : nil
            )
            let why = lipsWereUnclear(in: session) ? Unheard.refused : empty || silent ? .deadSilent : .tooQuiet
            notice = explainSilence?(silence, why) ?? silence
        } else {
            let isTap = isEmptyTap(recording)
            var voiceWasRefused = leftOutByLock && !lockCouldNotCheck && hadWords, isOnlyTheRoom = false
            // In a room that hums a soft whisper looks like a voice, too.
            let isSoft = isQuiet || SilentTakePolicy.isSoft(heard)
            var isBesideAVoice = lockCouldNotCheck && hadWords && !isSoft
            // A clear refusal is already a decision about the whole recording.
            // An unlocked whisper retry here would put the other voice back into History.
            if !strangerAlone, leftOutByLock, !lockCouldNotCheck, let heard, !heard.isEmpty {
                let signs = await Task.detached(priority: .userInitiated) { BlankWhisper.signs(of: heard) }.value
                isBesideAVoice = !isSoft && (BlankWhisper.isAVoice(signs) || BlankWhisper.isACrowd(signs, aim: recording.aimSigns))
                let isWhisper = BlankWhisper.isOne(signs) || recording.aimSigns?.isWhisper == true
                let isSoftVoice = !isWhisper && BlankWhisper.mayBeASoftVoice(aim: recording.aimSigns, isSoft: isSoft)
                let whisperEnd = ContinuousClock.now + Self.whisperPatience
                if !isTap, !isRead, interruption == nil, let run = await wordsOfABlankWhisper(
                    heard, signs: signs, aim: recording.aimSigns, isSoftVoice: isSoftVoice, target: target, session: session
                ) {
                    let softVoice = isSoftVoice ? await voiceMarksForLostWords?(heard) : nil
                    if await wasReadFromTheLips(
                        besides: run.output.text, besideAVoice: isBesideAVoice,
                        isTheirSoftVoice: BlankWhisper.isLikeThePerson(softVoice)
                    ) { return }
                    // The person wants their words, also where Ramble isn't sure of them. One click takes them back.
                    // Where it was compared with their whisper and is unlike it, somebody else whispered.
                    if transformBeforeInsert == nil, target?.takesWords == nil, !isDoubted,
                       await isOneWhisper(heard, signs: signs, in: recording),
                       await !isSomebodyElsesWhisper(
                           heard, by: helper?.whisperVoice ?? whisperVoice, in: currentTake ?? TakeScope(), refused: .none,
                           retryUntil: whisperEnd
                       ), canGoOn(session) {
                        return await write(run, unheardIn: recording, target: target, session: session)
                    }
                    return await stayOut(
                        run.output.text, because: isSoftVoice ? .veryQuietAmbiguous : .unverifiedWhisper,
                        leftOutByLock: true, recording: recording, target: target, session: session
                    )
                }
                isOnlyTheRoom = BlankWhisper.isOnlyTheRoom(signs)
                voiceWasRefused = !isOnlyTheRoom && (hadWords || BlankWhisper.isAVoice(signs))
            }
            // Also where Voice Lock refused a voice: a colleague's words don't take the person's from their lips.
            let wasWhispered = recording.aimSigns?.soundsWhispered == true
            // An ear that found words says that the microphone isn't why nothing was written.
            let foundWords = strangerAlone || keptOut != nil
            // A voice that nobody could check is kept out like one that was refused.
            let wasKeptOut = voiceWasRefused || lockCouldNotCheck && hadWords
            if await wasReadFromTheLips(
                besides: isSoft ? keptOut : nil, refusedAVoice: wasKeptOut && !isSoft && !wasWhispered, besideAVoice: isBesideAVoice
            ) { return }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            // History needs the take's file, which may still be on its
            // way, and the person who was just told nothing was
            // recognized is about to try again, so the foreground waits
            // only the grace for it. A file that arrives later goes to
            // History on its own. The notice says where the take went
            // only once that is known.
            let started = ContinuousClock.now
            guard startHandover(recording, session: session) else {
                await finishWithoutInsertion(session: session)
                return
            }
            let historyOff = historyEndsWithApp?() == true
            let untilQuit = historyOff && interruption == nil && !lockCouldNotCheck
            let file = Task { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.recoverySourceURL(for: recording, untilQuit: untilQuit)
            }
            let mixVoiceTask: Task<LeadingEarSource.Voice?, Never>?
            if !strangerAlone, leftOutByLock, !lockCouldNotCheck, !isTap, !historyOff, !isOnlyTheRoom, nextTakes.isEmpty,
               let cleaner, cleaner.isOwnerValid, let mixSamples = samples, !mixSamples.isEmpty {
                let limit = max(
                    currentTake?.remaining(upTo: VoiceCleanerSource.postKeyUpLimit) ?? .zero,
                    .milliseconds(250)
                )
                let clock: any LipDeadlineClock = currentTake?.clock ?? ContinuousClock(), cutoff = clock.now + limit
                mixVoiceTask = Task {
                    await withTaskCancellationHandler {
                        try? await withTranscriptionDeadline(limit, sleep: {
                            try await clock.sleep(until: cutoff, tolerance: nil)
                        }) {
                            await cleaner.mixVoice(of: mixSamples)
                        }
                    } onCancel: {
                        cleaner.cancel()
                    }
                }
            } else {
                mixVoiceTask = nil
            }
            let arrived = try? await withTranscriptionDeadline(recoveryForegroundGrace) {
                await file.result
            }
            let mixVoice: LeadingEarSource.Voice?
            if let mixVoiceTask {
                // The next take, once said, ends it like every other wait. While that one is
                // still being said the question stays, also where its key went down before
                // the file was there.
                if shouldContinue(session), nextTakes.first?.stopped == nil {
                    let take = currentTake
                    let token = take?.addCancelHandler { mixVoiceTask.cancel() }
                    // After the shared end it has only its short limit.
                    let wait = (take?.remaining() ?? .zero) > .zero
                        ? take?.addOptionalWait { mixVoiceTask.cancel() } : nil
                    mixVoice = await mixVoiceTask.value
                    if let token { take?.removeCancelHandler(token) }
                    if let wait { take?.removeOptionalWait(wait) }
                } else {
                    mixVoiceTask.cancel()
                    mixVoice = nil
                }
            } else {
                mixVoice = nil
            }
            if !shouldContinue(session) {
                // Escape: the take is thrown away, wherever its file is.
                recording.disposition.requestDelete()
            }
            // Of words that were turned down nobody is told that they were too quiet, also not where an ear
            // found them in a soft take: louder ones would have been turned down as well. And in a loud room
            // nothing is gained by a microphone that hears all of it louder.
            let wasAStranger = voiceWasRefused && (foundWords || !isSoft), wasNotChecked = lockCouldNotCheck && hadWords
            let wasTurnedDown = wasAStranger || wasNotChecked || lipsWereUnclear(in: session)
            let unheard = wasTurnedDown ? Unheard.refused : isSoft ? .tooQuiet : .other
            func noticeFor(
                _ source: Result<(url: URL, rebuiltFromPCM: Bool), any Error>,
                kept: Bool
            ) -> DictationNotice? {
                if kept, !lockCouldNotCheck, interruption == nil, isOnlyTried?(session) == true {
                    return isTap ? nil : explainSilence?(nil, unheard)
                }
                let usual = usualNotice(source, kept: kept)
                // It may have been theirs, and then a microphone doesn't help. Except where only the Lock heard anything.
                guard kept, !isTap, !lockCouldNotCheck, usual?.topic != .notYou || voiceWasRefused && !wasAStranger else { return usual }
                let sawTooLittle = voiceWasRefused ? false : sawTooFewPictures(in: session)
                let onlyLips = !wasTurnedDown && isOnlyTheRoom && sawTheFace(in: session)
                return explainSilence?(usual, sawTooLittle ? .tooFewPictures : onlyLips ? .onlyLips : unheard) ?? usual
            }
            func usualNotice(
                _ source: Result<(url: URL, rebuiltFromPCM: Bool), any Error>,
                kept: Bool
            ) -> DictationNotice? {
                let isBarredByLock = leftOutByLock && !lockCouldNotCheck
                if kept, isBarredByLock, isTap { return nil }
                let wasSomebodyElse = voiceWasRefused || LoudEmptyTake.shouldShowCard(
                    kept: kept,
                    leftOutByLock: leftOutByLock,
                    lockCouldNotCheck: lockCouldNotCheck,
                    isTap: isTap,
                    historyEndsWithApp: historyOff,
                    isOnlyTheRoom: isOnlyTheRoom,
                    cleanedMixVoice: mixVoice
                )
                // Often it was somebody else, so this is said without a sound. Now and then Voice Lock
                // doesn't know its own person, and History reads it again without the Lock.
                if kept, wasSomebodyElse { return Self.notYou() }
                let whereItIs = switch source {
                case let .failure(error):
                    error is RecordingFinalizationTimeout || error is TranscriptionTimeout
                        ? " " + L10n.tr("If Ramble can bring this recording back, you’ll find it in Ramble.")
                        : L10n.tr(" The recording couldn’t be kept.")
                case .success where !kept:
                    L10n.tr(" Your recording is saved. You’ll find it in Ramble the next time you open it.")
                case .success:
                    historyOff ? L10n.tr(" The recording stays only until you quit Ramble.") : L10n.tr(" The recording is in Ramble.")
                }
                // That goes on with every take, and only the person can end it.
                if wasNotChecked {
                    let why = L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings.")
                    return DictationNotice(
                        kind: .warning, topic: .voiceNotChecked, message: kept ? why : why + whereItIs, wordsDidNotLand: true
                    )
                }
                return DictationNotice(
                    kind: lockCouldNotCheck ? .warning : .info, topic: wasSomebodyElse ? .notYou : .nothingRecognized,
                    message: (wasSomebodyElse ? Self.notYouSentence : L10n.tr("Nothing recognized.")) + whereItIs,
                    wordsDidNotLand: true
                )
            }
            if let arrived {
                let kept = keepWordlessTake(
                    arrived, of: recording, leftOutByLock: leftOutByLock, lockCouldNotCheck: lockCouldNotCheck,
                    voiceWasRefused: voiceWasRefused, wasTooQuiet: !foundWords && isQuiet || isOnlyTheRoom,
                    microphone: microphone, target: target, session: session, since: started, isLate: false
                )
                // The card says that the recording is in History, so it has to stay there.
                if kept, !strangerAlone, !lockCouldNotCheck, !isTap, !historyOff, interruption == nil, let heard,
                   await wasUntaughtWhisper(heard, microphone: microphone, session: session),
                   shouldContinue(session), nextTakes.isEmpty {
                    let said = isOnlyTried?(session) == true ? noticeFor(arrived, kept: kept) : Self.notYou()
                    await finishWithoutInsertion(session: session)
                    guard state == .idle, currentSession == nil, nextTakes.isEmpty, !wasDeleted(session) else { return }
                    offerWhisperLesson?(session)
                    if let said { reportLate(said, for: session, file: recording.disposition) }
                    return
                }
                guard let answer = noticeFor(arrived, kept: kept) else {
                    await finishWithoutInsertion(session: session)
                    if state == .idle, nextTakes.isEmpty, !wasDeleted(session),
                       let heard, !heard.isEmpty {
                        onTakeFinishedAudio?(session, heard, nil)
                    }
                    return
                }
                notice = answer
            } else {
                Task { [foreground = finalizationTask] in
                    let late = await file.result
                    await foreground?.value
                    let kept = keepWordlessTake(
                        late, of: recording, leftOutByLock: leftOutByLock, lockCouldNotCheck: lockCouldNotCheck,
                        voiceWasRefused: voiceWasRefused, wasTooQuiet: !foundWords && isQuiet || isOnlyTheRoom,
                        microphone: microphone, target: target, session: session, since: started, isLate: true
                    )
                    // One take, one message: where it was interrupted, that was said already.
                    if interruption == nil, let answer = noticeFor(late, kept: kept) {
                        reportLate(answer, for: session, file: recording.disposition)
                    }
                }
                guard let interruption else {
                    await finishWithoutInsertion(session: session)
                    if leftOutByLock, !lockCouldNotCheck, state == .idle, nextTakes.isEmpty, !wasDeleted(session),
                       let heard, !heard.isEmpty {
                        onTakeFinishedAudio?(session, heard, nil)
                    }
                    return
                }
                notice = interruption
            }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
        }
        let outcome = interruption ?? notice
        await report(outcome, session: session)
        await cleanup(session: session)
        // Whatever the person was told: the lessons learn from what the Lock left out.
        if leftOutByLock, !lockCouldNotCheck, interruption == nil,
           state == .idle, nextTakes.isEmpty, !wasDeleted(session), let heard, !heard.isEmpty {
            onTakeFinishedAudio?(session, heard, outcome)
        }
    }

    private static var notYouSentence: String { L10n.tr("That didn’t sound like you.") }

    /// Voice Lock left the take out. Its sound is in Ramble, where it can be read again without the Lock.
    public static func notYou() -> DictationNotice {
        DictationNotice(kind: .info, topic: .notYou, message: notYouSentence, wordsDidNotLand: false)
    }

    /// What is said of words that Ramble has and doesn't write. Often they were somebody else's, so it makes no sound.
    private static func leftOut(because reason: DraftHoldReason, isKept: Bool) -> DictationNotice {
        let isAGuess = reason == .onlyLips
        let why = isAGuess ? DraftHoldRule.noticeMessage(for: reason) : notYouSentence
        return DictationNotice(
            kind: isKept ? .info : .warning, topic: isAGuess ? .nothingRecognized : .notYou,
            message: why + (isKept ? "" : L10n.tr(" Your recording is saved. You’ll find it in Ramble the next time you open it.")),
            wordsDidNotLand: false, reason: isKept ? nil : .storage, isOtherVoice: true, holdReason: reason
        )
    }

    private func isEmptyTap(_ recording: CapturedRecording) -> Bool {
        !wasDown(recording, for: SilentTakePolicy.tap)
    }

    /// Whether the key was down at least this long, as far as anybody knows.
    private func wasDown(_ recording: CapturedRecording, for least: TimeInterval) -> Bool {
        if let keyHold { return keyHold < .zero || keyHold >= .seconds(least) }
        // Without physical timestamps, use the captured interval. A queued
        // start can answer after its release, even for a broken microphone.
        if let queuedPress, let stopRequestedAt {
            if DictationDurationPolicy.outcomeForShortRecording(
                held: queuedPress.duration(to: stopRequestedAt) / .seconds(1)
            ) == .reportSilentInput { return true }
        } else if let beganAt, let stopSLORequestedAt,
                  DictationDurationPolicy.outcomeForShortRecording(
                      held: beganAt.duration(to: stopSLORequestedAt) / .seconds(1)
                  ) == .reportSilentInput {
            return true
        }
        return max(recording.duration, recordedLength) >= least
    }

    private func sound(of recording: CapturedRecording, for session: DictationSessionID) -> [Float]? {
        isReadFromTheScreen?(session) == true && !isRunningTakeDeleted ? recording.samples : nil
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
    private func handOverFinishedTake(_ finished: FinishedTake) -> Bool? {
        if !finished.isLate {
            lastTakeWords = finished.words
        }
        lastTakeHasWholeAudio = finished.hasWholeAudio
        defer { lastTakeHasWholeAudio = true }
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

    private func keepWordlessTake(
        _ file: Result<(url: URL, rebuiltFromPCM: Bool), any Error>,
        of recording: CapturedRecording,
        leftOutByLock: Bool,
        lockCouldNotCheck: Bool,
        voiceWasRefused: Bool,
        wasTooQuiet: Bool,
        microphone: String?,
        target: TargetApplication?,
        session: DictationSessionID,
        since started: ContinuousClock.Instant,
        isLate: Bool
    ) -> Bool {
        pendingFiles[session] = nil
        let thrownAway = recording.disposition.state == .deleteRequested
            || (isCurrent(session) && !shouldContinue(session))
        let source: (url: URL, rebuiltFromPCM: Bool)
        switch file {
        case let .success(found):
            source = found
        case let .failure(error):
            if !thrownAway {
                onStageFailure?(.readableFile, started.duration(to: .now), error is TranscriptionTimeout)
                leftForRecovery.append(recording.disposition)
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
            voiceWasRefused: voiceWasRefused,
            wasTooQuiet: wasTooQuiet,
            microphone: microphone,
            words: [],
            duration: recording.duration,
            isLate: isLate,
            sound: sound(of: recording, for: session)
        )
        guard handOverFinishedTake(finished) == true else {
            // Left where automatic recovery looks. A copy rebuilt from the
            // samples is the whole take, and the writer's partial file beside
            // it would come back as a second, shorter one.
            if source.rebuiltFromPCM { disposer.submit(recording.url) }
            leftForRecovery.append(recording.disposition)
            return false
        }
        // History made its own copy; the take and any rebuilt one are needed by nobody after.
        disposer.submit(source.rebuiltFromPCM ? [source.url, recording.url] : [recording.url])
        return true
    }

    private nonisolated static func validatedSpeculative(
        _ speculative: StreamedSegmentRecognizer.SpeculativeResult?,
        samples: [Float],
        consumedSamples: Int,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?,
        session: DictationSessionID? = nil
    ) async -> StreamedSegmentRecognizer.SpeculativeResult? {
        guard let speculative,
              session == nil || speculative.session == nil || speculative.session == session,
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
        segmentOverlaps: [Int] = [],
        segmentEndedUnbroken: [Bool] = [],
        consumedSamples: Int,
        samples: [Float],
        decodingDuration: TimeInterval = 0,
        speculativeTail: StreamedSegmentRecognizer.SpeculativeResult? = nil,
        skipSilentTail: Bool = false,
        skipTailListenAgain: Bool = false,
        hasSpeechAfter: (@Sendable (_ cutSample: Int, _ samples: [Float]) async throws -> Bool?)?,
        transcribe: @Sendable ([Float]) async throws -> ASRResult,
        verifyPiece: (@Sendable ([ASRResult.Word], [Float]) async -> EmptyTakeFallback.OwnerEvidence)? = nil,
        refusedPiece: MeasurementBox<Range<Int>>? = nil,
        streamedReturnVeto: MeasurementBox<Bool>,
        readAs: MeasurementBox<[TakeStretch]>? = nil,
        recorded: EnglishLockTrack? = nil,
        readsInOneGo: (@Sendable () -> Void)? = nil
    ) async throws -> ASRResult? {
        guard consumedSamples >= 0, consumedSamples <= samples.count,
              texts.count == segmentSampleCounts.count,
              segmentSampleCounts.allSatisfy({ $0 > 0 }),
              segmentSampleCounts.reduce(0, +) == consumedSamples else {
            throw ASREngineError.unsupportedAudioFormat("incomplete streamed recording")
        }
        // What was said since the last pause and is read in pieces. Where a cut could have
        // torn a number and its two sides were not read together, it is read in one go, as
        // if it had never been cut. Nothing comes back where that is the whole take: it is
        // then read as any other.
        let first = (segmentEndedUnbroken.lastIndex(of: false) ?? -1) + 1
        let isCut = first < texts.count && segmentEndedUnbroken.count == texts.count
        func inOneGo() async throws -> ASRResult? {
            readsInOneGo?()
            guard first > 0 else { return nil }
            return try await joinStreamed(
                texts: Array(texts[..<first]), segmentWords: Array(segmentWords.prefix(first)),
                segmentConditioned: Array(segmentConditioned.prefix(first)),
                segmentSampleCounts: Array(segmentSampleCounts[..<first]),
                segmentOverlaps: Array(segmentOverlaps.prefix(first)),
                segmentEndedUnbroken: Array(segmentEndedUnbroken[..<first]),
                consumedSamples: segmentSampleCounts[..<first].reduce(0, +), samples: samples,
                decodingDuration: decodingDuration, hasSpeechAfter: hasSpeechAfter, transcribe: transcribe,
                verifyPiece: verifyPiece, refusedPiece: refusedPiece,
                streamedReturnVeto: streamedReturnVeto, readAs: readAs, recorded: recorded
            )
        }
        let readings = isCut ? OverlappedStreamPolicy.standing(
            segmentWords, overlaps: segmentOverlaps, counts: segmentSampleCounts, from: first
        ) : []
        if OverlappedStreamPolicy.isTorn(readings) { return try await inOneGo() }

        var pieces = texts
        var tailStart = min(max(0, consumedSamples), samples.count)
        let hasOverlappedFlow = segmentOverlaps.contains { $0 > 0 } || segmentEndedUnbroken.contains { $0 }
        let initialTailOverlap = (segmentEndedUnbroken.last == true && !skipSilentTail && speculativeTail == nil)
            ? min(OverlappedStreamPolicy.before(last: samples.count - tailStart), consumedSamples)
            : 0

        if speculativeTail == nil,
           !skipSilentTail,
           initialTailOverlap + (samples.count - tailStart) < minimumTailSamples,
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
        var overlaps = pieces.indices.map { $0 < segmentOverlaps.count ? segmentOverlaps[$0] : 0 }
        var unbroken = pieces.indices.map { $0 < segmentEndedUnbroken.count && segmentEndedUnbroken[$0] }
        let effectiveTailOverlap: Int
        if pieces.count < segmentSampleCounts.count {
            effectiveTailOverlap = (unbroken.last == true && !skipSilentTail && speculativeTail == nil)
                ? min(OverlappedStreamPolicy.before(last: samples.count - tailStart), tailStart)
                : 0
        } else {
            effectiveTailOverlap = initialTailOverlap
        }
        var tailDecodeStart = max(0, tailStart - effectiveTailOverlap)
        // The last piece, and the end together with it where a number lies at that cut.
        let before = pieces.count == texts.count ? readings.last : nil
        let isAgainAllowed = before.map { samples.count - $0.sound.lowerBound <= OverlappedStreamPolicy.longestAgain } == true
        func readEnd() async throws -> ASRResult {
            let tailSamples = Array(samples[tailDecodeStart...])
            let cut = RecognitionCut.piece(before: tailDecodeStart > 0, after: false, from: tailDecodeStart)
            let once = skipTailListenAgain
                ? FirstListen(isSameSound: false, heard: { _ in }, isEnough: { true }) : nil
            let listen = recorded?.listen(
                to: tailSamples, from: tailDecodeStart, beside: once ?? FirstListen.current ?? .unasked
            ) ?? once
            return try await RecognitionCut.$current.withValue(cut) {
                guard let listen else { return try await transcribe(tailSamples) }
                return try await FirstListen.$current.withValue(listen) { try await transcribe(tailSamples) }
            }
        }

        let tail: ASRResult?
        if let speculativeTail {
            tail = speculativeTail.result
        } else if !skipSilentTail, tailStart < samples.count {
            let own = before?.tearsBehind == true ? nil : try await readEnd()
            if let before, own.map({
                OverlappedStreamPolicy.Reading(
                    words: $0.words, sound: tailDecodeStart..<samples.count, overlap: tailStart - tailDecodeStart
                ).tearsBefore
            }) ?? true {
                guard isAgainAllowed else { return try await inOneGo() }
                readsInOneGo?()
                tailDecodeStart = before.sound.lowerBound
                let both = try await readEnd()
                guard OverlappedStreamPolicy.mayStand(both.words, for: [before.words, own?.words ?? []]) else {
                    return try await inOneGo()
                }
                tail = both
            } else {
                tail = own
            }
        } else {
            tail = nil
        }
        let actualTailOverlap = tailStart - tailDecodeStart
        if let tail {
            // A short ending can make the combined decode blank. Ask the single
            // empty-take rule whether the committed segment may stand (unlocked
            // takes restore; locked takes stay empty without positive owner proof).
            let index = pieces.count
            if index < texts.count, index < segmentConditioned.count {
                let lockedTail = segmentConditioned[index] || tail.usedSpeakerConditioning
                let committedWords = index < segmentWords.count ? segmentWords[index] : []
                var evidence: EmptyTakeFallback.OwnerEvidence = lockedTail ? .unavailable : .unlocked
                if segmentConditioned[index], tail.usedSpeakerConditioning,
                   !EmptyTakeFallback.hasSpokenContent(tail.text),
                   EmptyTakeFallback.hasSpokenContent(texts[index]), let verifyPiece {
                    // Only the original piece has these words at these times.
                    evidence = await verifyPiece(committedWords, Array(samples[tailDecodeStart..<consumedSamples]))
                    try Task.checkCancellation()
                }
                let tailDecision = EmptyTakeFallback.decide(
                    finalText: tail.text,
                    cause: .streamedTail,
                    isVoiceLockOn: lockedTail,
                    candidates: [
                        .init(
                            kind: .committedStreamed,
                            text: texts[index],
                            words: committedWords,
                            usedSpeakerConditioning: segmentConditioned[index],
                            ownerEvidence: evidence
                        ),
                    ]
                )
                if tailDecision.action == .useCandidate {
                    pieces.append(tailDecision.text)
                    timings.append(tailDecision.words)
                    conditioned.append(segmentConditioned[index])
                    if tailDecision.text != texts[index] || tailDecision.words.count != committedWords.count {
                        streamedReturnVeto.set(true)
                    } else if consumedSamples < samples.count, let hasSpeechAfter {
                        // Verifying the restored words says nothing about a later
                        // change of mind. Check only the extra audio for speech.
                        let context = min(consumedSamples, 2 * sampleRate)
                        let window = Array(samples[(consumedSamples - context)...])
                        if (try? await hasSpeechAfter(context, window)) != false {
                            streamedReturnVeto.set(true)
                        }
                    }
                } else {
                    if !keptStreamedWords(texts[index], in: tail.text) {
                        // Keep the retry's words and timing. Never restore rejected words.
                        streamedReturnVeto.set(true)
                    }
                    if tail.usedSpeakerConditioning, tailStart < consumedSamples,
                       !EmptyTakeFallback.hasSpokenContent(tail.text),
                       EmptyTakeFallback.hasSpokenContent(texts[index]) {
                        refusedPiece?.set(tailStart..<consumedSamples)
                    }
                    pieces.append(tail.text)
                    timings.append(tail.words)
                    conditioned.append(tail.usedSpeakerConditioning)
                }
            } else {
                if index < texts.count, !keptStreamedWords(texts[index], in: tail.text) {
                    streamedReturnVeto.set(true)
                }
                pieces.append(tail.text)
                timings.append(tail.words)
                conditioned.append(tail.usedSpeakerConditioning)
            }
            counts.append(samples.count - tailStart)
            overlaps.append(actualTailOverlap)
            unbroken.append(false)
        }

        // Work completed before key-up costs no tail wait.
        var processing = speculativeTail == nil ? tail?.processingDuration ?? 0 : 0
        var dispatch = speculativeTail == nil ? tail?.engineDispatchDuration ?? 0 : 0

        if hasOverlappedFlow || actualTailOverlap > 0 {
            var joinPieces: [OverlappedTranscriptJoiner.Piece] = []
            joinPieces.reserveCapacity(pieces.count)
            var offset = 0
            for index in pieces.indices {
                let end = offset + counts[index]
                let pieceOverlap = overlaps[index]
                // An apparently nonempty piece can repeat a command entirely
                // from the shared sound, with nothing heard after the cut.
                let onlyOverlap = pieceOverlap > 0 && !timings[index].isEmpty
                    && timings[index].allSatisfy { $0.end <= Double(pieceOverlap) / Double(sampleRate) }
                if offset > 0,
                   onlyOverlap || pieces[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let hasSpeechAfter {
                    let context = min(offset, 2 * sampleRate)
                    let window = Array(samples[(offset - context)..<end])
                    let speech = try? await hasSpeechAfter(context, window)
                    // Measure only the new sound. Only confirmed silence leaves Return intact.
                    if speech != false { streamedReturnVeto.set(true) }
                    // Never retry the overlap or bring back words that Voice Lock left out.
                    if speech == true, pieceOverlap == 0, !conditioned[index] {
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
                let effectiveCount = (index == pieces.count - 1 ? speculativeTail?.sampleCount : nil) ?? counts[index]
                joinPieces.append(OverlappedTranscriptJoiner.Piece(
                    coreStart: offset,
                    coreCount: effectiveCount,
                    overlap: pieceOverlap,
                    text: pieces[index],
                    words: timings[index],
                    endedUnbroken: unbroken[index]
                ))
                offset = end
            }
            let joined = OverlappedTranscriptJoiner.join(joinPieces, totalSamples: samples.count)
            if OverlappedTranscriptJoiner.ambiguousReturn(joined, across: joinPieces) {
                streamedReturnVeto.set(true)
            }
            readAs?.set(joined.stretches)
            return ASRResult(
                text: joined.text,
                words: joined.words,
                audioDuration: Double(samples.count) / Double(sampleRate),
                processingDuration: processing,
                engineDispatchDuration: dispatch,
                decodingDuration: decodingDuration,
                melDuration: tail?.melDuration,
                encodeDuration: tail?.encodeDuration,
                decodeDuration: tail?.decodeDuration,
                usedSpeakerConditioning: !conditioned.isEmpty && conditioned.allSatisfy { $0 },
                engineRun: texts.isEmpty ? tail?.engineRun : nil
            )
        }

        var words: [ASRResult.Word]? = []
        var stretches: [TakeStretch] = []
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
                if speech != false { streamedReturnVeto.set(true) }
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
            // An ending read in the pause stops where the pause was cut.
            let read = index == pieces.count - 1 ? speculativeTail?.sampleCount : nil
            stretches.append(TakeStretch(range: offset..<(read.map { offset + $0 } ?? end), text: pieces[index]))
            offset = end
        }
        readAs?.set(stretches)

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
            usedSpeakerConditioning: !conditioned.isEmpty && conditioned.allSatisfy { $0 },
            // A speculative reading from the beginning can be the whole take.
            strangerAlone: texts.isEmpty && tail?.strangerAlone == true,
            engineRun: texts.isEmpty ? tail?.engineRun : nil
        )
    }

    /// Move a piece's word timings onto the take's clock.
    private nonisolated static func shift(_ words: [ASRResult.Word], by samples: Int) -> [ASRResult.Word] {
        let seconds = Double(samples) / Double(sampleRate)
        return words.map {
            ASRResult.Word(text: $0.text, start: $0.start + seconds, end: $0.end + seconds, confidence: $0.confidence)
        }
    }

    /// A recovered reading may only submit when the accepted primary did too.
    /// Pass the matching input only for a run that already requested Return.
    static func primaryConfirmsReturn(
        _ text: String, words: [ASRResult.Word], matching submitted: String?, by pipeline: any TextProcessing
    ) async -> Bool {
        guard EmptyTakeFallback.hasSpokenContent(text) else { return false }
        let first = ParagraphBreaks.mark(text, words: words)
        if first == submitted { return true }
        let run = await processed(first, words: words, by: pipeline, scorer: nil, displaced: true)
        return run.output.command == .pressReturn
    }

    /// The text pipeline, off the main thread wherever it may take a while:
    /// where names are compared with the sound, and in a long take, while the
    /// window and the capsule have to answer. `displaced` is a take that could
    /// have been compared with its sound, had another reading not replaced it.
    static func processed(
        _ text: String, words: [ASRResult.Word], by pipeline: any TextProcessing,
        scorer: AcousticSpanScorer?, displaced: Bool
    ) async -> TextPipeline.Run {
        if text.utf8.count <= longText, words.isEmpty || (scorer == nil && !displaced) { return pipeline.run(text) }
        return await Task.detached(priority: .userInitiated) {
            runPipeline(text, words: words, by: pipeline, scorer: scorer, displaced: displaced)
        }.value
    }

    /// The word times of a displaced take go along with no scorer, so that no
    /// guess by sound replaces a name nobody can check.
    nonisolated static func runPipeline(
        _ text: String, words: [ASRResult.Word], by pipeline: any TextProcessing,
        scorer: AcousticSpanScorer?, displaced: Bool
    ) -> TextPipeline.Run {
        guard scorer != nil || displaced, !words.isEmpty else { return pipeline.run(text) }
        var timed: [TimedWordSpan] = []
        timed.reserveCapacity(words.count)
        for word in words {
            guard let start = Int64(exactly: (word.start * 1000).rounded()),
                  let end = Int64(exactly: (word.end * 1000).rounded()) else { return pipeline.run(text) }
            timed.append(TimedWordSpan(text: word.text, startMs: start, endMs: end))
        }
        return pipeline.run(text, timedWords: timed, scoreSpan: scorer)
    }

    /// The second recognizer's text of an English take, where it may write it.
    private func startWriting(
        _ samples: [Float]?, source: SecondEarSource?, session: DictationSessionID
    ) -> TakeWriting? {
        guard let samples, !samples.isEmpty, let source, source.leadingEnglish != nil,
              let scope = source.scope, scope.remaining() > .zero,
              !pipeline(targetApplication).isWordForWord else { return nil }
        let writing = TakeWriting(
            source.limitingEnglish(eyes(for: session)?.english?.reads), samples: samples,
            early: earlyReadings?.english, cleaner: cleaner(for: session), eyes: eyes(for: session)?.english
        )
        scope.camera?.writing = writing
        scope.addOptionalWait { if !writing.reading.isAccepted { writing.cancel() } }
        return writing
    }

    /// The live take and asr-bench check-cleaner both reach this point after
    /// plain recognition. Its time has already come out of the same allowance.
    /// Keep the recognizer text for comparison and the prepared run for paste.
    /// `unlessWritten` answers whether somebody else has written the take, once
    /// that is settled: then this reading is given up. He still reads what the
    /// cleaner made, so the caller ends that himself.
    public static func finishCleaner(
        _ cleaner: any VoiceCleanerTakeRunning, after release: ContinuousClock.Instant,
        plainSamples: [Float], plainResult: ASRResult, pipeline: any TextProcessing,
        unlessWritten: (@Sendable () async -> Bool)? = nil, controller: DictationController? = nil,
        refused: RefusedSound = .none
    ) async -> (
        cleaned: (reading: CleanedTakeReading, run: TextPipeline.Run)?,
        deadline: ContinuousClock.Instant, timedOut: Bool
    ) {
        let end = controller?.currentTake?.end
            ?? release.advanced(by: VoiceCleanerSource.postKeyUpLimit - VoiceCleanerSource.timeToInsert)
        let scope = controller?.currentTake ?? TakeScope(end: end)
        let isEmpty = plainResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard controller?.nextTakes.first?.stopped == nil, !plainSamples.isEmpty,
              !isEmpty || RecognitionHints.current != nil || cleaner.readsWordlessTakes else {
            if unlessWritten == nil { cleaner.cancel() }
            return (nil, end, false)
        }
        // As soon as the second one's text is accepted, nobody waits for this one.
        // Detached and left alone: whoever stops waiting for it would stop it.
        if let unlessWritten { Task.detached { if await unlessWritten() { cleaner.cancel() } } }
        // This run is pasted as it is when the sound is asked too late, so a
        // name nobody checked stays as it was heard.
        let asksTheSound = controller?.scoreSpan != nil
            && plainSamples.count <= SecondEarSource.longestTake && plainResult.audioDuration <= 30.0
        let camera = scope.camera.flatMap { RecognitionHints.current == nil ? nil : $0 }
        let door = SecondReadingDoor(refused)
        @Sendable func read() async -> (CleanedTakeReading, TextPipeline.Run)? {
            guard camera?.isRevoked != true,
                  var cleaned = await cleaner.finish(plainSamples: plainSamples, plainResult: plainResult),
                  !Task.isCancelled else { return nil }
            var heard = plainSamples.indices
            var allowed = door.admit(cleaned.result, heard: heard)
            // An untimed cleaner reply over sound with a later refusal cannot be
            // trusted whole, so reread only the allowed prefix within the deadline.
            if allowed == nil, cleaned.lips == nil, cleaned.result.words.isEmpty,
               let prefix = door.untimedInput(of: plainSamples), prefix.heard != heard,
               let retry = await cleaner.finish(plainSamples: prefix.samples, plainResult: plainResult),
               !Task.isCancelled {
                cleaned = retry
                heard = prefix.heard
                allowed = door.admit(cleaned.result, heard: heard)
            }
            guard let allowed,
                  // It was long enough with the refused words. The lips may say less.
                  allowed == cleaned.result || cleaned.lips != nil
                      || VoiceCleaning.keepsEnough(cleanedText: allowed.text, plainText: plainResult.text)
            else { return nil }
            let filtered = allowed == cleaned.result
                ? cleaned
                : CleanedTakeReading(result: allowed, cleanedSamples: cleaned.cleanedSamples, lips: cleaned.lips)
            let words = filtered.result.words
            let marked = ParagraphBreaks.mark(filtered.result.text, words: words)
            let run = runPipeline(marked, words: words, by: pipeline, scorer: nil, displaced: asksTheSound)
            // The lips may well say that the person said nothing.
            return filtered.lips != nil || CleanedTakeReading.hasContent(in: run, from: filtered.result.text)
                ? (filtered, run) : nil
        }
        let candidate: (CleanedTakeReading, TextPipeline.Run)?
        if let camera {
            // The cleaner can still be waiting for the mix. Cancel the hinted
            // task so it cannot start a decode with hints it already received.
            let task = Task { await scope.inTime(read) }
            camera.cancelCleaner = { task.cancel() }
            defer { camera.cancelCleaner = nil }
            candidate = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        } else {
            candidate = await scope.inTime(read)
        }
        let timedOut = scope.clock.now >= end
        // The second one may still be reading what this one cleaned.
        if unlessWritten == nil, controller?.findsLostWords != true { cleaner.cancel() }
        return (!timedOut && cleaner.isOwnerValid ? candidate : nil, end, timedOut)
    }

    /// In parts, each a function in here. The compiler copies an async function
    /// whole once for every `await` in it: in one piece this one took over 13 GB
    /// and minutes to compile, and what comes new belongs into a part, too.
    private func finalize(session: DictationSessionID) async {
        guard let scope = currentTake, scope.id == session, let releasedAt, let optionalEnd = scope.end else { return }
        /// The finished recording, or nothing when the take has ended here.
        func freeze() async -> CapturedRecording? {
            let recording: CapturedRecording
            let freezeStarted = ContinuousClock.now
            do {
                guard shouldContinue(session), let expectedURL = activeRecordingURL else {
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                recording = try await freezeCapture(session: session, expectedURL: expectedURL)
                if recording.holdsSeveralMicrophones { currentTake?.voiceReading?.isJoined.set(true) }
            } catch let timeout as RecordingFinalizationTimeout where timeout.stage == .freeze {
                guard shouldContinue(session) else {
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                onStageFailure?(.captureFreeze, freezeStarted.duration(to: .now), true)
                leaveFailedCaptureForRecovery(session)
                if let expectedURL = activeRecordingURL {
                    containRecording(session, url: expectedURL)
                }
                let notice = Self.microphoneStopped(.perhaps, reason: .stopTimedOut)
                await report(notice, session: session)
                await cleanup(session: session)
                return nil
            } catch {
                guard shouldContinue(session) else {
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                onStageFailure?(.captureFreeze, freezeStarted.duration(to: .now), false)
                let isLeft = currentDisposition?.state == .keepInBackground
                if isLeft { leaveFailedCaptureForRecovery(session) }
                await fail(session: session, isLeft ? .perhaps : .lost)
                return nil
            }
            return await withTheSigns(of: recording, in: session)
        }
        guard let recording = await freeze() else { return }
        var handedOffQuietDirection = false
        var handedOffWhisperOwnerPlace = false
        // The capture is behind us. Marking it here, before any branch below,
        // keeps the stage boundary at the causal event rather than at whatever
        // check happens to run next.
        trackWhisperOwnerRawAudio(recording.rawThreeMic48k, for: session, in: scope)
        defer {
            if !handedOffQuietDirection {
                recording.quietThreeMicDirection?.discard()
            }
            if !handedOffWhisperOwnerPlace {
                recording.rawThreeMic48k?.discard()
            }
            clearWhisperOwnerTracking(for: session)
        }
        let freezeCompletedAt = monotonicNow()
        let bufferedSamples = recording.samples
        let streamUnbroken = streamsUnbroken(scope, followedBy: earlyReadings)
            && (bufferedSamples?.count ?? .max) >= Self.streamsFrom(scope)
        let postKeyUpBudgetEnd: ContinuousClock.Instant? = streamUnbroken
            ? min(optionalEnd, releasedAt.advanced(by: OverlappedStreamPolicy.postKeyUpBudget))
            : nil
        takeFollower?.takeIsOver()
        if transformBeforeInsert == nil { whisperNotes?.listen(to: bufferedSamples, of: scope, for: targetApplication) }
        earlyReadings?.english?.takeIsOver(count: bufferedSamples?.count)
        // Short takes go to the helpers whole. File-only takes and helpers
        // switched off during capture no longer need the early work.
        let readers = bufferedSamples == nil ? nil : helper
        // Only the microphone and sample that opened this take may silence it.
        func maySuppressEnglish(_ source: SecondEarSource?) -> Bool {
            guard takeMicrophone != nil || voiceSampleDate != nil else { return true }
            guard source?.leadingEnglish?.voice != nil, let proof = scope.voiceReading else { return false }
            return takeMicrophone?() == proof.microphone && voiceSampleDate?(proof.microphone) == proof.sample
        }
        let provenAtFreeze = maySuppressEnglish(readers)
        if let bufferedSamples {
            let short = bufferedSamples.count <= SecondEarSource.longestTake
            if short || readers?.hearsLongTakes != true { earlyReadings?.close(keeping: []) }
            // Like leadParts, keep the committed prefix when streaming has
            // already split a take shorter than the whole-take limit.
            let leadsInParts = streamUnbroken && earlyReadings?.leading?.hasBegun == true
            if (short && !leadsInParts) || readers?.leading == nil { earlyReadings?.leading?.cancel() }
        } else {
            earlyReadings?.cancel()
            if recording.consumedSampleCount == 0 || readSamples == nil { streamedSegments?.cancelSpeculative() }
        }
        // Beside the first one only what is needed: what the second one leads in
        // parts it reads as it was recorded. When unbroken streaming is active,
        // skip eager cleaner look-ahead unless English wants the half-cleaned mix.
        if let bufferedSamples, shouldContinue(session),
           earlyReadings?.leading?.takeIsOver(bufferedSamples, startRestIfBegun: streamUnbroken) != true,
           !(streamUnbroken && recording.consumedSampleCount > 0 && earlyReadings?.english == nil) {
            cleaner(for: session)?.takeIsOver(bufferedSamples, isReadWhole: recording.consumedSampleCount == 0)
        } else {
            cleaner(for: session)?.stopLiveChecks()
        }
        if let eyes = eyes(for: session), let bufferedSamples, !bufferedSamples.isEmpty,
           shouldContinue(session), scope.remaining() > .zero {
            eyes.provider.prepareAfterFreeze(samples: bufferedSamples)
        }

        func isWorthReading() async -> Bool {
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return false
            }

            guard DictationDurationPolicy.isWorthTranscribing(duration: recording.duration) else {
                await endWordlessTake(recording, samples: bufferedSamples, target: targetApplication, session: session)
                return false
            }
            return true
        }
        guard await isWorthReading() else { return }
        if isAskedForEnglish?(session) == true { scope.expectEnglish() }
        note(
            LipsReport.reason(
                recording.aimSigns, isInPieces: !recording.pieceSigns.isEmpty, hasEnglishModel: readers?.sureEnglish != nil
            ),
            aboutLipsOf: session
        )
        let looksAhead = lookAhead(at: recording, by: readers, in: scope, releasedAt: releasedAt)
        if let bufferedSamples, !scope.expectsEnglish, lips(for: session) != nil { lips?.lookAheadInRussian(bufferedSamples) }

        // An English take is written by the second recognizer, which begins as
        // soon as the first one has heard it once.
        let writing = startWriting(bufferedSamples, source: readers, session: session)
        if let writing {
            currentTake?.addCancelHandler { [weak writing] in writing?.cancel() }
        } else {
            earlyReadings?.english?.cancel()
        }
        defer { writing?.cancel() }
        let voiceReading = currentTake?.voiceReading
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
        let speculativeEngineBox = MeasurementBox<TimeInterval>()
        // How the take was read, for whoever reads it again. Empty: in one go.
        let stretchBox = MeasurementBox<[TakeStretch]>()
        let trimmedPiece = MeasurementBox<Bool>()
        let streamedReturnVeto = MeasurementBox<Bool>()
        // Where Voice Lock let nothing through of words that were heard before.
        let refusedPiece = MeasurementBox<Range<Int>>()
        // The pieces of an unbroken take left speech out: it was read as if there were none.
        let isReadAgain = MeasurementBox<Bool>()
        let verifyPiece: @Sendable ([ASRResult.Word], [Float]) async -> EmptyTakeFallback.OwnerEvidence = {
            [filterVoiceLockWords] words, audio in
            guard let filterVoiceLockWords else { return .unavailable }
            let decision = await filterVoiceLockWords(words) { audio }
            if case .keepSubset = decision { trimmedPiece.set(true) }
            return .wordFilter(decision)
        }
        let stageBox = MeasurementBox<(stage: DictationFailureStage, started: ContinuousClock.Instant)>()
        let fallbackBox = MeasurementBox<(reason: DictationFallbackReason, error: (any Error)?)>()
        let recordStageFailure: (Bool) -> Void = { [self] timedOut in
            if let progress = stageBox.get() {
                onStageFailure?(progress.stage, progress.started.duration(to: .now), timedOut)
            }
        }
        var eyesLearningCapture: EyesLearningCapture?
        let camera = scope.camera
        var cameraOff: Bool { camera?.isRevoked == true }
        func pictures(from eyes: EyesTake) async -> EyesLearningCapture? {
            await scope.inTime(upTo: eyes.source.config.keyUpWaitLimit + .milliseconds(25)) {
                guard camera?.isOff == false else { return nil }
                return await eyes.provider.learningCapture()
            }
        }
        /// What the recognizer heard, or nothing when the take has ended here.
        func recognize() async -> ASRResult? {
            let recognized: ASRResult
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
                let skipTailListenAgain = streamUnbroken
                    && (earlyReadings?.leading?.hasBegun == true || earlyReadings?.english?.hasBegun == true)
                let beginsAgain: @Sendable () -> Void = {
                    stretchBox.clear()
                    trimmedPiece.clear()
                    streamedReturnVeto.clear()
                    refusedPiece.clear()
                    speculativeEngineBox.clear()
                    isReadAgain.set(true)
                }
                // Whether the pieces of a take nobody paused in may stand.
                let leading = earlyReadings?.leading, ears = secondEar?()
                let lock = ears?.leading?.voice ?? ears?.leadingEnglish?.voice ?? ears?.whisperVoice ?? whisperVoice
                let stands: @Sendable ([Float], ASRResult) async -> Bool = { samples, joined in
                    guard streamed?.submittedEndedUnbroken.contains(true) == true else { return true }
                    // Another language than expected, or the second one is gone since.
                    guard joined.text.isEmpty || ears?.leads(joined.text) == true else {
                        beginsAgain()
                        return false
                    }
                    guard let postKeyUpBudgetEnd, !UnheardSpeech.stretches(in: samples, words: joined.words).isEmpty else { return true }
                    let others = await leading?.heard(until: postKeyUpBudgetEnd).flatMap { piece, heard in
                        Array(heard.pieces.joined()).shifted(by: piece.lowerBound)
                    } ?? []
                    let words = joined.words + others, unheard = UnheardSpeech.stretches(in: samples, words: words)
                    guard !unheard.isEmpty else { return true }
                    // The reading of the whole take needs the Lock's look at it, too.
                    if let lock, let voice = await Self.inTime(postKeyUpBudgetEnd, { await lock(samples) }),
                       voice.lock.count >= 4, !LeadingEar.isPerson(in: unheard, beside: words, voice.lock) { return true }
                    beginsAgain()
                    return false
                }
                // The pauses are looked at last, when the words are safe.
                // A pause that only the joined sound shows is not listened to: with
                // one microphone it wouldn't be, and the person has let go of the key.
                let isJoined = recording.isJoinedAtRelease
                let settled: @Sendable ([Float], ASRResult) async -> ASRResult = { samples, result in
                    let bound = isJoined ? .now
                        : streamUnbroken && consumedSamples > 0 && !scope.expectsEnglish && isReadAgain.get() != true
                            ? postKeyUpBudgetEnd : nil
                    return await streamed?.settled(result, samples: samples, until: bound) ?? result
                }
                let recorded = self.eyes?.english?.track ?? self.lips(for: session)?.hears
                let framedRecognition: @Sendable () async throws -> ASRResult = {
                    [transcribe, transcribeSamples, readSamples, streamed, consumedSamples, hasSpeechAfter, writing] in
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
                                    hasSpeechAfter: hasSpeechAfter,
                                    session: session
                                )
                                if let speculative {
                                    speculativeEngineBox.set(speculative.result.processingDuration)
                                    let joined = try await Self.joinStreamed(
                                        texts: texts,
                                        segmentWords: streamed?.recognizedWords ?? [],
                                        segmentConditioned: streamed?.recognizedConditioned ?? [],
                                        segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                                        segmentOverlaps: streamed?.submittedOverlaps ?? [],
                                        segmentEndedUnbroken: streamed?.submittedEndedUnbroken ?? [],
                                        consumedSamples: consumedSamples,
                                        samples: bufferedSamples,
                                        speculativeTail: speculative,
                                        skipTailListenAgain: skipTailListenAgain,
                                        hasSpeechAfter: hasSpeechAfter,
                                        transcribe: transcribeSamples,
                                        streamedReturnVeto: streamedReturnVeto, readAs: stretchBox,
                                        recorded: recorded, readsInOneGo: beginsAgain
                                    )
                                    if let joined, await stands(bufferedSamples, joined) {
                                        return await settled(bufferedSamples, joined)
                                    }
                                } else if !texts.isEmpty {
                                    let silentTail = await Self.tailIsVerifiedSilent(
                                        samples: bufferedSamples,
                                        consumedSamples: consumedSamples,
                                        hasSpeechAfter: hasSpeechAfter
                                    )
                                    let joined = try await Self.joinStreamed(
                                        texts: texts,
                                        segmentWords: streamed?.recognizedWords ?? [],
                                        segmentConditioned: streamed?.recognizedConditioned ?? [],
                                        segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                                        segmentOverlaps: streamed?.submittedOverlaps ?? [],
                                        segmentEndedUnbroken: streamed?.submittedEndedUnbroken ?? [],
                                        consumedSamples: consumedSamples,
                                        samples: bufferedSamples,
                                        skipSilentTail: silentTail,
                                        skipTailListenAgain: skipTailListenAgain,
                                        hasSpeechAfter: hasSpeechAfter,
                                        transcribe: transcribeSamples,
                                        verifyPiece: verifyPiece, refusedPiece: refusedPiece,
                                        streamedReturnVeto: streamedReturnVeto, readAs: stretchBox,
                                        recorded: recorded, readsInOneGo: beginsAgain
                                    )
                                    if let joined, await stands(bufferedSamples, joined) {
                                        return await settled(bufferedSamples, joined)
                                    }
                                }
                            }
                            // A take with no cuts is the ordinary path, not a
                            // fallback; only a failed segment is worth reporting.
                            if case let .failed(error) = outcome {
                                fallbackBox.set((.segmentFailed, error))
                            }
                            // No cuts were made, a segment failed, or the pieces left
                            // speech out. Either way the
                            // whole take is recognized here exactly as it always
                            // was — a stream that could not finish costs latency,
                            // never words.
                            return try await settled(
                                bufferedSamples,
                                UsualVoice.Reading.$current.withValue(voiceReading) {
                                    let first = writing?.firstListen
                                    let listen = recorded?.listen(to: bufferedSamples, from: 0, beside: first ?? .unasked) ?? first
                                    return try await FirstListen.$current.withValue(listen) {
                                        try await transcribeSamples(bufferedSamples)
                                    }
                                }
                            )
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
                                hasSpeechAfter: hasSpeechAfter,
                                session: session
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
                            let joined = try await Self.joinStreamed(
                                texts: texts,
                                segmentWords: streamed?.recognizedWords ?? [],
                                segmentConditioned: streamed?.recognizedConditioned ?? [],
                                segmentSampleCounts: streamed?.submittedSampleCounts ?? [],
                                segmentOverlaps: streamed?.submittedOverlaps ?? [],
                                segmentEndedUnbroken: streamed?.submittedEndedUnbroken ?? [],
                                consumedSamples: consumedSamples,
                                samples: samples,
                                decodingDuration: Double(decodingDuration.components.seconds)
                                    + Double(decodingDuration.components.attoseconds) / 1e18,
                                speculativeTail: speculative,
                                skipSilentTail: silentTail,
                                skipTailListenAgain: skipTailListenAgain,
                                hasSpeechAfter: hasSpeechAfter,
                                transcribe: transcribeSamples,
                                verifyPiece: verifyPiece, refusedPiece: refusedPiece,
                                streamedReturnVeto: streamedReturnVeto, readsInOneGo: beginsAgain
                            )
                            if let joined { return await settled(samples, joined) }
                        }
                        if case let .failed(error) = outcome {
                            fallbackBox.set((.segmentFailed, error))
                        }
                        // File-backed fallback never runs with Eyes hints.
                        return try await transcribe(url)
                    }
                }
                recognized = try await framedRecognition()
                // A first-pass callback may have started the helper before a name
                // appeared. The final primary decides for both readers.
                if let camera, !camera.allows(recognized.text) { camera.ruleOut() }
                // Capture raw Eyes vectors BEFORE releasing Eyes buffers ONLY when
                // lip learning is active (nil when off -> zero work).
                if onTakeLandedForLearning != nil, camera?.isOff != true, let eyes = self.eyes(for: session) {
                    eyesLearningCapture = await pictures(from: eyes)
                }
                dispatchBox.set(dispatchedAt.duration(to: monotonicNow()))
            } catch let timeout as RecordingFinalizationTimeout where timeout.stage == .readableFile {
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                recordStageFailure(true)
                leaveFailedCaptureForRecovery(session, file: recording.disposition)
                let notice = Self.microphoneStopped(.perhaps, reason: .recordingFinishTimedOut)
                await report(notice, session: session)
                await cleanup(session: session)
                return nil
            } catch is DictationPreparationTimeout {
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                recordStageFailure(true)
                // A cold generation may still be loading normally. Free the
                // foreground session and keep the take, but do not signal the
                // inference-stall hook: the worker's preparation watchdog owns
                // kill, fencing, and recovery if that load is genuinely wedged.
                recording.disposition.keepInBackground()
                currentDisposition?.keepInBackground()
                let say = { @MainActor in Self.notWrittenDown($0, reason: .modelNotReady) }
                let sound = await preserveWithinForegroundGrace(recording, session: session, say: say)
                guard shouldContinue(session) else {
                    await discard(sound?.url ?? recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                if let sound { await report(say(sound), session: session) }
                await cleanup(session: session)
                return nil
            } catch is TranscriptionTimeout {
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                recordStageFailure(true)
                // Signal containment at the moment the deadline is known. Recovery
                // file I/O and user feedback must never postpone worker fencing.
                onTranscriptionStall?()
                recording.disposition.keepInBackground()
                currentDisposition?.keepInBackground()
                let say = { @MainActor in Self.notWrittenDown($0, reason: .transcriptionStalled) }
                let sound = await preserveWithinForegroundGrace(recording, session: session, say: say)
                guard shouldContinue(session) else {
                    await discard(sound?.url ?? recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                if let sound { await report(say(sound), session: session) }
                await cleanup(session: session)
                return nil
            } catch {
                // A cancellation that came while the engine was running is more important than its failure. Otherwise
                // Escape would leave exactly the trace it gets rid of:
                // the voice and failure message saved for Retry are already on top of that one
                // the session that the person started next.
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                onRecognitionFailure?(error)
                recordStageFailure(false)
                recording.disposition.keepInBackground()
                currentDisposition?.keepInBackground()
                let say = { @MainActor in Self.notWrittenDown($0, reason: .recognitionFailed) }
                let sound = await preserveWithinForegroundGrace(recording, session: session, say: say)
                guard shouldContinue(session) else {
                    await discard(sound?.url ?? recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                if let sound { await report(say(sound), session: session) }
                await cleanup(session: session)
                return nil
            }
            return recognized
        }
        guard let recognized = await recognize() else { return }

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
                streamedSegments: streamedSegmentCount,
                severalMicrophones: recording.holdsSeveralMicrophones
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
        /// Ramble compared what Voice Lock let through, and only others spoke (`OthersOnly`).
        var wereOthers = false
        var lockCouldNotCheck = false
        var filteredOutRanges: [Range<Int>] = []
        // Heard through the person's own voice, the take may be missing words
        // nobody counted.
        // Words the filter took out must not come back through a second hearing.
        var filterTookWords = trimmedPiece.get() == true
        var wordsLeftOut = recognized.usedSpeakerConditioning || filterTookWords
        var voiceLockFiltered = false
        // The words were held against the sample, and it was heard in them.
        var filterHeardOwner = false
        /// False when the take has ended here, as in every part below.
        func filterWords() async -> Bool {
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
                let filterResult = (try? await withTranscriptionDeadline(transcriptionDeadline(recording.duration)) {
                    await filterVoiceLockWords(recognized.words) {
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
                }) ?? .unavailable
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                switch filterResult {
                case let .passThrough(reason):
                    filterHeardOwner = reason == .speakerMatched
                case .suppressAll:
                    suppressedByVoiceLock = true
                case .unavailable:
                    suppressedByVoiceLock = true
                    lockCouldNotCheck = true
                case let .keepSubset(keptIndices):
                    filterHeardOwner = true
                    let keptSet = Set(keptIndices)
                    let keptWords = keptIndices.compactMap { idx in
                        idx >= 0 && idx < recognized.words.count ? recognized.words[idx] : nil
                    }
                    for (idx, word) in recognized.words.enumerated() where !keptSet.contains(idx) {
                        if word.start.isFinite, word.end.isFinite, word.end > word.start {
                            let lo = max(0, Int((word.start * Double(Self.sampleRate)).rounded()))
                            let hi = max(lo, Int((word.end * Double(Self.sampleRate)).rounded()))
                            if hi > lo { filteredOutRanges.append(lo..<hi) }
                        }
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
                        let dropped = keptWords.count < recognized.words.count
                        wordsLeftOut = wordsLeftOut || dropped
                        filterTookWords = filterTookWords || dropped || keptText != recognized.text
                    }
                }
            } else {
                voiceLockFiltered = false
            }
            return true
        }
        guard await filterWords() else { return }

        let refused = RefusedSound(refusedPiece.get())
        let door = SecondReadingDoor(refused)
        let lostWordsRefused = filteredOutRanges.reduce(refused) { $0.adding($1) }
        var usedLostWordsExtraReading = false
        if filterTookWords || suppressedByVoiceLock
            || (bufferedSamples.map { !door.allowsAll(of: $0.indices) } ?? !door.isOpen) {
            writing?.cancel()
            earlyReadings?.cancelUntimed()
        }

        // Use only words accepted by the speaker filter, before any recovery.
        var primary = (text: effectiveText, words: effectiveWords)
        // A speaker cut, a revised ending or a known microphone gap can
        // remove “don't” or the end of a question. Keep “Send it” in the draft.
        // Conditioning by itself and devices without a gap counter are unchanged.
        let primaryIntact = !filterTookWords && trimmedPiece.get() != true && refused.isEmpty
            && streamedReturnVeto.get() != true && !recording.mayMissAWord

        // This evidence belongs to the first, ordinary reading. Neither a cut
        // nor an audio-only comparison can decide for a take read with lips.
        let strangerAlone = recognized.strangerAlone && recognized.usedSpeakerConditioning
            && !effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && streamedSegmentCount == 0 && recording.consumedSampleCount == 0 && primaryIntact
            && camera == nil && lips(for: session) == nil && eyes(for: session) == nil
            && recording.aimSigns?.soundsWhispered != true && isReadFromTheScreen?(session) != true
        var whisperOwnerState = makeWhisperOwnerState(microphone: currentTake?.microphone ?? voiceReading?.microphone)
        // An aimed whisper also needs the owner check before a slow English
        // reading can spend the judge's deadline.
        if whisperOwnerState != nil, !suppressedByVoiceLock, recognized.usedSpeakerConditioning,
           !EmptyTakeFallback.hasSpokenContent(effectiveText) || recording.aimSigns?.isWhisper == true {
            await askWhisperOwnerJudgeIfNeeded(
                &whisperOwnerState, recording: recording, session: session, releasedAt: releasedAt,
                scope: scope, isVoiceLockActive: true, acceptedFromCamera: false,
                cleanerOwnerValid: cleaner(for: session)?.isOwnerValid != false,
                draftHold: nil, mayBeWhisper: true
            )
            guard shouldContinue(session) else {
                endEyes(for: session)
                endLips(for: session)
                endCleaner(for: session)
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            if primaryIntact, eyes(for: session) == nil,
               whisperOwnerOutcome(
                   whisperOwnerState, acceptedFromCamera: false, isVoiceLockActive: true,
                   cleanerOwnerValid: cleaner(for: session)?.isOwnerValid != false, draftHold: nil, scope: scope
               ) == .pasteFromClearest {
                whisperOwnerState?.skippedSilenceRecoveryForClearest = true
            }
        }

        // A locked take is final. Never retry it with the speaker filter off
        // or route rejected words through cleanup, History or paste recovery.
        // Exception: when the user has a whispered mark and Whisper Mode is
        // active, the second model may speak when loud-half whispered likeness
        // >= 0.25; otherwise, if the take fits the owner by the ordinary spoken
        // measure (`EmptyTakeFallback`), the ordinary spoken-mark reading stands.
        var recoveredText: String?
        var recoveredWhisper: EnglishEyesTake.Recovery?
        func recoverFromSilence() async -> Bool {
            if whisperOwnerState?.skippedSilenceRecoveryForClearest != true,
               !suppressedByVoiceLock, recognized.usedSpeakerConditioning,
               !EmptyTakeFallback.hasSpokenContent(recognized.text),
               let samples = bufferedSamples {
                let helper = self.helper?.limitingEnglish(self.eyes?.english?.reads)
                if helper?.whisperVoice != nil || whisperVoice != nil {
                    let recovered = await Self.whisperFromSilenceOrOrdinary(
                        samples: samples,
                        source: helper,
                        whisperVoice: whisperVoice,
                        scope: scope,
                        transcribeOrdinary: transcribeOrdinarySamples,
                        refused: refused
                    )
                    guard shouldContinue(session) else {
                        endEyes(for: session)
                        endLips(for: session)
                        endCleaner(for: session)
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                    if let recovered {
                        switch recovered {
                        case let .helper(text, language, waited):
                            recoveredText = text
                            if !filterTookWords, !lockCouldNotCheck, refused.isEmpty,
                               trimmedPiece.get() != true, maySuppressEnglish(helper) {
                                recoveredWhisper = self.eyes(for: session)?.english?.recovery(
                                    text, language: language, first: recognized, by: helper
                                )
                            }
                            effectiveText = text
                            effectiveWords = []
                            onSecondEar?(SecondEarReport(
                                language: language,
                                audio: .seconds(Double(samples.count) / 16_000),
                                waited: waited,
                                answered: true,
                                changes: 1,
                                whisper: .second
                            ))
                        case let .ordinary(text, words):
                            recoveredText = text
                            effectiveText = text
                            effectiveWords = words
                        }
                    }
                }
            }
            // Where others speak too, the first one gives the person up sooner than
            // the second one does.
            if !suppressedByVoiceLock, recoveredText == nil, recognized.usedSpeakerConditioning,
               !EmptyTakeFallback.hasSpokenContent(effectiveText), let secondEar = helper,
               let samples = bufferedSamples,
               let cleaner = self.cleaner(for: session), cleaner.isOwnerValid,
               let recovered = await Self.leadFromSilence(
                   samples, by: secondEar, cleaner: cleaner, refused: refused
               ),
               cleaner.isOwnerValid {
                recoveredText = recovered.text
                (effectiveText, effectiveWords) = (recovered.text, recovered.words)
                onSecondEar?(recovered.report)
            }
            return true
        }
        // An English whisper aimed by the small network is read by the second one, too.
        var isReadTwice = false, heardNobody = false, staysBlank = false, byMouth = false
        /// They are sure of that sentence. Where it would stay out, it goes in.
        var lipsAreSure = false, isInUnasked = false
        /// The sentence that the lips had a say in, and the one without them.
        var lipSentence: (with: String, without: String?)?
        /// What the English model heard in that take.
        var englishEars: [String] = []
        /// What may show whose mouth it is, and whether the judge knew the voice.
        var aboutMouth: (mouth: KnownMouth, evidence: KnownMouth.Evidence, isJudged: Bool, clearsMissesOnly: Bool)?
        // The microphones are aimed at whoever sits at this Mac, taught voice or not.
        let isUntaught = knowsVoice?() == false && !recognized.usedSpeakerConditioning
        if let signs = recording.aimSigns, !suppressedByVoiceLock, recognized.usedSpeakerConditioning || isUntaught,
           effectiveText == recognized.text, eyes(for: session) == nil,
           let samples = bufferedSamples, let source = self.helper {
            // Without a taught voice the lips have nothing to add to a whisper that nobody disturbs.
            let mayLook = !isUntaught || signs.isWhisper && LipListeners.mayHelpSomebodyNew(signs, in: samples)
            var look = primaryIntact && mayLook ? lookAtLips(of: samples, for: session) : nil
            let lipsAreLate = ReadyLatch<Bool>(), lipsWereAsked = ReadyLatch<Bool>()
            if !isUntaught, look?.mouth.isDoubted == true { look?.settledMatch = ReadyLatch() }
            look?.cameTooLate = { lipsAreLate.resolve(true) }
            look?.isAsked = { lipsWereAsked.resolve(true) }
            let isGuess = signs.isWhisper && source.sureEnglish != nil
                && TwoReaders.isGuess(recognized.text, expectsEnglish: scope.expectsEnglish)
            // Nobody looked ahead, because nobody expected English.
            if isGuess, cleaner(for: session) != nil { leaveTheCleanersEnd(of: scope, releasedAt: releasedAt) }
            let voiceSays = whisperOwnerOutcome(
                whisperOwnerState, acceptedFromCamera: false, isVoiceLockActive: !isUntaught,
                cleanerOwnerValid: cleaner(for: session)?.isOwnerValid != false, draftHold: nil, scope: scope
            )
            let read = await Self.readTwice(
                signs, recognized: recognized, samples: samples, by: source,
                mayRead: primaryIntact, expectsEnglish: scope.expectsEnglish, scope: scope,
                look: look, isProven: voiceSays != .holdUnverifiedWhisper, isUntaught: isUntaught
            ) { [writing, earlyReadings] in
                writing?.cancel()
                earlyReadings?.cancel()
            }
            guard shouldContinue(session) else {
                endLips(for: session)
                endCleaner(for: session)
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            // The camera had no say over these words. Only a successful paste can clear old misses.
            if let look, let match = look.settledMatch?.currentValue {
                aboutMouth = (look.mouth, match, false, true)
            }
            isReadTwice = read != .notAsked
            readTwiceRoute = (session, read.route)
            if isGuess, !isReadTwice { limitOptionalWork(scope, from: releasedAt, hasCleaner: cleaner(for: session) != nil) }
            if look != nil {
                note(LipsReport.outcome(
                    of: read, wereAsked: lipsWereAsked.currentValue == true, areLate: lipsAreLate.currentValue == true,
                    isAnotherLanguage: isGuess || !TwoReaders.isUnclear(recognized.text)
                        && source.language(of: recognized.text) != .english
                ), aboutLipsOf: session)
            }
            if lipsAreLate.currentValue == true, isReadTwice || !isGuess { onLips?(false) }
            switch read {
            case .notAsked, .first: break
            case .nobody: heardNobody = true
            case .blank: staysBlank = true
            case let .text(text, waited, mouth, lips):
                // Whatever the lips had to say is said. Neither the next press of the key nor
                // a camera switched off before the words go in takes it back: what was heard
                // without them would need the same questions all over again.
                byMouth = mouth
                lipsAreSure = lips?.areSure == true
                if let look, let seen = lips?.evidence {
                    aboutMouth = (look.mouth, seen, voiceSays == .pasteFromClearest, false)
                }
                lipSentence = lips.map { (with: text, without: $0.without) }
                englishEars = lips?.english ?? []
                if lips != nil { onLips?(true) }
                (recoveredText, effectiveText, effectiveWords) = (text, text, [])
                onSecondEar?(SecondEarReport(
                    language: .english, audio: .seconds(Double(samples.count) / 16_000),
                    waited: waited, answered: true, changes: 1, whisper: .second
                ))
            }
        } else if !suppressedByVoiceLock, effectiveText == recognized.text, eyes(for: session) == nil,
                  Self.isNobodys(recording, recognized: recognized, by: helper, expectsEnglish: scope.expectsEnglish) {
            (isReadTwice, heardNobody) = (true, true)
        }
        whisperOwnerState?.heardNobody = heardNobody
        // Read ahead for nothing: the reader is busy with it, nobody else can ask it now.
        if !isReadTwice, lips(for: session)?.reading != nil { endLips(for: session) }
        if isReadTwice {
            // The lips had their say beside the second one. Asked again, for words spoken
            // aloud, they would also open the door to a whisper that stays out.
            endLips(for: session)
            // A punctuation-only first reading is blank here as well as in readTwice.
            if !EmptyTakeFallback.hasSpokenContent(effectiveText) { (effectiveText, effectiveWords) = ("", []) }
            // Where nobody looks for words again, the judge's sound opens no way back either.
            whisperOwnerState?.skippedSilenceRecoveryForClearest = false
        } else {
            guard await recoverFromSilence() else { return }
        }

        func isEmpty(_ text: String) -> Bool { text.allSatisfy { $0.isWhitespace || $0.isNewline } }
        // Nobody was heard, but the person may have been too quiet beside others.
        var mayBeQuiet = !suppressedByVoiceLock && !staysBlank && refused.isEmpty && recognized.usedSpeakerConditioning && isEmpty(effectiveText)
            && bufferedSamples?.isEmpty == false && cleaner(for: session)?.readsWordlessTakes == true
            && cleaner(for: session)?.isOwnerValid == true

        // Heard for certain at once, or in pieces: only now the second one begins.
        let heard = recoveredText == nil && !filterTookWords && !suppressedByVoiceLock ? recognized : nil
        var last = mayBeQuiet ? nil : heard
        if let last {
            writing?.begin(last)
        } else if let heard, scope.expectsEnglish {
            writing?.look(heard)
        }

        // What the camera saw of the mouth, for a take the lips may read: `EyesDoor`
        // decides that with the cleaned sound, and without one they read nothing.
        var seen: EncoderHints?
        let eyes = eyes(for: session)
        func lookAtTheMouth() async {
            if let eyes, !cameraOff, let samples = bufferedSamples, !samples.isEmpty,
               self.cleaner(for: session)?.isKnownNotToClean != true,
               recognized.usedSpeakerConditioning, recoveredText == nil, self.cleaner(for: session)?.isOwnerValid == true,
               isEmpty(effectiveText) || eyes.source.reads(effectiveText) {
                let limit = eyes.source.config.keyUpWaitLimit + .milliseconds(25)
                let stretch = TakeHintsStretch(
                    map: .contiguous(0..<samples.count), waitLimit: eyes.source.config.keyUpWaitLimit, samples: samples
                )
                seen = await scope.inTime(upTo: limit) {
                    guard camera?.isRevoked == false else { return nil }
                    return await eyes.provider.hints(for: stretch)
                }
                if cameraOff || seen?.hasNonZeroValues != true { seen = nil }
                if seen != nil, eyesLearningCapture == nil, shouldContinue(session) {
                    eyesLearningCapture = await pictures(from: eyes)
                }
            }
        }
        await lookAtTheMouth()
        // The second one with the camera, for a take in which somebody else is heard.
        let cameraAnswer = cleaner(for: session)?.isOwnerValid == false ? nil : await writing?.seen()
        let choice = cameraAnswer?.choice
        var looked: EnglishEyesAnswer? { cameraOff ? nil : cameraAnswer }
        // Without a camera, where it can't say whose words these are.
        var answer: EnglishEyesAnswer? { choice == .today ? nil : looked }
        // Whatever is decided by now, the lips have nothing to add.
        if looked != nil, choice != nil { seen = nil }
        if looked != nil, choice != .eyes, eyesLearningCapture == nil, let eyes, shouldContinue(session) {
            eyesLearningCapture = await pictures(from: eyes)
        }
        // The English camera normally abstains on a whisper. In the private trial
        // retain a matched snapshot only. The audio helper must succeed on its own.
        var whisperOffer: EnglishWhisperOffer?
        let recovery = recoveredWhisper
        let firstForWhisper = recovery == nil ? heard : recognized
        func offerTheWhisper() async {
            if let english = eyes?.english, english.assistsWhispers, !cameraOff, cameraAnswer == nil,
               let samples = bufferedSamples, let readers, let firstForWhisper, provenAtFreeze,
               readers.whisperVoice != nil, door.allowsAll(of: samples.indices),
               !lockCouldNotCheck, writing != nil, transformBeforeInsert == nil,
               let whisperCleaner = self.cleaner(for: session), whisperCleaner.isOwnerValid, shouldContinue(session) {
                whisperOffer = await scope.inTime(upTo: .milliseconds(25)) {
                    await english.whisperOffer(
                        samples, first: firstForWhisper, by: readers, cleaner: whisperCleaner, recovery: recovery
                    )
                }
            }
        }
        await offerTheWhisper()
        if cameraOff { seen = nil }
        // Detach only for this take, before the provider clears its camera buffers.
        let liveMouthSync = eyesLearningCapture != nil && (seen != nil || looked != nil)
            ? eyes?.provider.takeLiveMouthSync() : nil
        defer { liveMouthSync?.cancel() }
        endEyes(for: session)

        @Sendable func mouthSpoke(_ pictures: EyesLearningCapture, upTo limit: Duration? = nil) async -> Bool {
            guard let eyes, let samples = bufferedSamples else { return false }
            let match: Double? = await scope.inTime(upTo: limit) {
                guard camera?.isRevoked == false else { return nil }
                if let liveMouthSync { return await liveMouthSync.finish(samples: samples, capture: pictures) }
                return await eyes.source.mouthMatch(samples, pictures)
            }
            return EyesDoor.mouthSpoke(match, in: pictures)
        }

        guard shouldContinue(session) else {
            endLips(for: session)
            endCleaner(for: session)
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        if answer == nil, seen == nil, let last { writing?.settle(last) }
        // The lips, or the helper with them, read such a take themselves.
        if seen != nil || answer != nil { mayBeQuiet = false }

        // Snapshot the unified hold-for-review source once for this take so
        // OthersOnly and end-of-take review share one consistent decision path.
        let draftHold = draftHoldSource?(currentTake?.microphone ?? voiceReading?.microphone, voiceReading?.level)
        // Voice Lock heard none of the person's words. What the English model heard there while it
        // followed their voice, or a mouth that is only known, stays out, unless the
        // judge knows the whisper and its sound has words: in 9 of 19 such whispers more than half
        // of the words were wrong, and it also follows a colleague while the person is silent.
        // The same after a dictation in another language, where English was only a guess.
        // Whoever taught no voice asked nobody to tell theirs from others.
        let onlySecondHeard = isReadTwice && recoveredText != nil
            && (!isUntaught && !EmptyTakeFallback.hasSpokenContent(recognized.text)
                || TwoReaders.isGuess(recognized.text, expectsEnglish: scope.expectsEnglish))
        // The network says "a whisper", not whose. A colleague's beside a silent person waits, too.
        func isSomebodyElses() async -> Bool {
            guard recording.aimSigns?.isWhisper == true, !byMouth, !suppressedByVoiceLock, !isEmpty(effectiveText),
                  recognized.usedSpeakerConditioning, seen == nil, answer == nil,
                  let samples = bufferedSamples else { return false }
            return await isSomebodyElsesWhisper(
                samples, by: self.helper?.whisperVoice ?? whisperVoice, in: scope, refused: refused
            )
        }
        let isUnlikeThePerson = onlySecondHeard ? false : await isSomebodyElses()
        let isNobodys = isUntaught && Self.isSurelyNobodys(recording)
        var othersOnlyDetected = (onlySecondHeard || isUnlikeThePerson) && !byMouth || isNobodys
        var whisperModeDetected = recovery != nil || recording.aimSigns?.isWhisper == true
        let allowedSamplesForHold: [Float]? = bufferedSamples.flatMap { samples in
            let allowed = lostWordsRefused.door.allowedAudio(in: samples)
            return allowed.isEmpty ? nil : allowed
        }
        // Voice Lock has listened, inside the recognizer or to its words.
        let voiceLockActiveForHold = recognized.usedSpeakerConditioning || filterHeardOwner
            || draftHold?.microphoneChanged == true
        var whisperOwnerAudioSummary: DraftHoldAudioSummary?
        var hearingSamples = bufferedSamples
        if whisperOwnerState != nil, !suppressedByVoiceLock, seen == nil, answer == nil, !byMouth {
            // Where nobody was heard, the text is somebody else's. It can't stand in for
            // the judge's sound, not even as what is left after cleanup.
            let ownText = heardNobody ? "" : effectiveText
            guard let resolved = await resolveWhisperOwnerBeforeHold(
                &whisperOwnerState, recording: recording, session: session, releasedAt: releasedAt,
                scope: scope, bufferedSamples: bufferedSamples, allowedSamples: allowedSamplesForHold,
                // Read twice, the text stands. The judge only says whose it is, unless Voice Lock
                // heard nobody: the sound the judge knows as theirs says more then than a text
                // that may be somebody else's.
                primaryIntact: primaryIntact && (!isReadTwice || ownText.isEmpty || ((onlySecondHeard || isUnlikeThePerson) && lipSentence == nil)),
                isReadTwice: isReadTwice, effectiveText: ownText, effectiveWords: heardNobody ? [] : effectiveWords,
                isVoiceLockActive: voiceLockActiveForHold,
                cleanerOwnerValid: cleaner(for: session)?.isOwnerValid != false,
                draftHold: draftHold, helper: helper,
                limitedHelper: self.helper?.limitingEnglish(self.eyes?.english?.reads),
                refused: refused, whisperModeDetected: whisperModeDetected,
                transcribeSamples: transcribeSamples, shouldContinue: { [self] in shouldContinue(session) }
            ) else {
                endLips(for: session)
                endCleaner(for: session)
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            whisperModeDetected = resolved.whisperModeDetected
            whisperOwnerAudioSummary = resolved.audioSummary
            if let clearRead = resolved.reading, let clearest = resolved.clearestSamples {
                writing?.cancel()
                earlyReadings?.cancel()
                hearingSamples = clearest
                whisperOwnerState?.usedClearest = true
                switch clearRead {
                case let .primary(text, words, conditioned, _):
                    (effectiveText, effectiveWords, primary, recoveredText, filterTookWords) = (text, words, (text, words), nil, false)
                    whisperOwnerState?.clearUsedSpeakerConditioning = conditioned
                case let .recovered(text, words, report):
                    (effectiveText, effectiveWords, recoveredText) = (text, words, text)
                    if let report { onSecondEar?(report) }
                case .empty:
                    break
                }
            } else if let recovered = resolved.fallbackRecovery, let samples = bufferedSamples {
                switch recovered {
                case let .helper(text, language, waited):
                    (recoveredText, effectiveText, effectiveWords) = (text, text, [])
                    onSecondEar?(SecondEarReport(
                        language: language, audio: .seconds(Double(samples.count) / 16_000),
                        waited: waited, answered: true, changes: 1, whisper: .second
                    ))
                case let .ordinary(text, words):
                    (recoveredText, effectiveText, effectiveWords) = (text, text, words)
                }
            }
        }
        let whisperOutcomeAtHold = whisperOwnerOutcome(
            whisperOwnerState, acceptedFromCamera: seen != nil || answer != nil || byMouth,
            isVoiceLockActive: voiceLockActiveForHold,
            cleanerOwnerValid: cleaner(for: session)?.isOwnerValid != false,
            draftHold: draftHold, scope: scope
        )

        /// The take, where it holds words of others only.
        func wordsOfOthers() async -> [Float]? {
            if heardNobody, whisperOwnerState?.usedClearest != true { return bufferedSamples }
            // The Lock lets quiet voices through. Whoever they are, it wasn't the person,
            // unless a camera had something to say about their mouth.
            if whisperOutcomeAtHold != .pasteFromClearest, !byMouth,
               !suppressedByVoiceLock, recognized.usedSpeakerConditioning, seen == nil, looked == nil,
               let samples = bufferedSamples, let voiceReading, let level = voiceReading.level,
               let own = ownLoudness?(voiceReading.microphone, level),
               await Self.holdsOnlyOthers(
                   samples, heard: effectiveText, own: own, by: helper, refused: refused
               ) {
                return samples
            }
            return nil
        }
        func listenForOthers() async -> Bool {
            if let samples = await wordsOfOthers() {
                guard shouldContinue(session) else {
                    endLips(for: session)
                    endCleaner(for: session)
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                writing?.cancel()
                earlyReadings?.cancelUntimed()
                if draftHold != nil || whisperOutcomeAtHold != .today || (othersOnlyDetected && !isUnlikeThePerson),
                   !isEmpty(effectiveText) {
                    // Unified DraftHoldRule / WhisperOwnerRule: never silently erase
                    // non-empty words; keep them in History instead.
                    // What stays out already goes on doing so.
                    othersOnlyDetected = true
                } else {
                    (suppressedByVoiceLock, wereOthers) = (true, true)
                }
                onOthersOnly?(.seconds(Double(samples.count) / 16_000))
            }

            if findsLostWords, recoveredText == nil, !suppressedByVoiceLock, !lockCouldNotCheck, !heardNobody, !staysBlank,
               recognized.usedSpeakerConditioning, isEmpty(effectiveText),
               seen == nil, looked == nil, !mayBeQuiet,
               let samples = bufferedSamples, !samples.isEmpty {
                usedLostWordsExtraReading = true
                let lostHelper = self.helper?.limitingEnglish(self.eyes?.english?.reads)
                let recovered = await Self.recoverLostWords(LostWordsContext(
                    words: [],
                    samples: samples,
                    lockJudgement: .lockedOwnerAllowed,
                    refused: lostWordsRefused,
                    previousLanguage: previousTakeLanguage ?? (expectsEnglish ? .english : nil),
                    scope: scope,
                    deadlineCap: postKeyUpBudgetEnd,
                    helper: lostHelper,
                    cleaner: self.cleaner(for: session),
                    voiceMarks: voiceMarksForLostWords,
                    whisperVoice: whisperVoice,
                    transcribeSamples: transcribeSamples,
                    filling: lostWordsFilling
                ))
                guard shouldContinue(session) else {
                    endLips(for: session)
                    endCleaner(for: session)
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                if let recovered {
                    recoveredText = recovered.text
                    (effectiveText, effectiveWords) = (recovered.text, recovered.words)
                }
            }
            return true
        }
        guard await listenForOthers() else { return }

        /// The last look at a take in which nobody was heard: the person's words
        /// beside somebody louder, or nothing.
        func fromSilence(_ cleaner: (any VoiceCleanerTakeRunning)?) async -> String? {
            guard !suppressedByVoiceLock, !staysBlank, recognized.usedSpeakerConditioning, recoveredText == nil,
                  isEmpty(effectiveText), seen == nil, looked == nil,
                  let samples = bufferedSamples, let helper, cleaner?.isOwnerValid != false,
                  let found = await Self.englishFromSilence(samples, by: helper, cleaner: cleaner, refused: refused)
            else { return nil }
            onSecondEar?(found.report)
            return found.text
        }
        if !mayBeQuiet, let text = await fromSilence(cleaner(for: session)) {
            (recoveredText, effectiveText, effectiveWords) = (text, text, [])
        }
        // Not `spoken` and not `lands`: if today's text is empty, read `clearest`
        // so its words can be kept instead of being thrown away.
        if primaryIntact, whisperOutcomeAtHold == .holdUnverifiedWhisper, !suppressedByVoiceLock,
           isEmpty(effectiveText), seen == nil, looked == nil, !mayBeQuiet,
           let clearest = whisperOwnerState?.answer?.usableClearest {
            let clearHelper = self.helper?.limitingEnglish(self.eyes?.english?.reads)
            let clearRead = await readClearestWhisper(
                clearest, helper: clearHelper, scope: scope, transcribeSamples: transcribeSamples
            )
            guard shouldContinue(session) else {
                endLips(for: session)
                endCleaner(for: session)
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            switch clearRead {
            case let .primary(text, words, conditioned, _):
                effectiveText = text
                effectiveWords = words
                hearingSamples = clearest
                whisperOwnerState?.usedClearest = true
                whisperOwnerState?.clearUsedSpeakerConditioning = conditioned
            case let .recovered(text, words, report):
                effectiveText = text
                effectiveWords = words
                recoveredText = text
                hearingSamples = clearest
                whisperOwnerState?.usedClearest = true
                if let report { onSecondEar?(report) }
            case .empty:
                break
            }
        }
        // A look at an empty take that found something was the one extra reading.
        if recoveredText != nil { usedLostWordsExtraReading = true }
        // OthersOnly and the helper can refuse the same voice before the final
        // review. Do not put its words back through blank-whisper recovery.
        var firstIsStranger: Bool {
            strangerAlone && recoveredText == nil && !whisperModeDetected
                && whisperOwnerState?.asked != true && whisperOwnerAudioSummary?.isWhisperAudio != true
        }
        if suppressedByVoiceLock
            || (recognized.usedSpeakerConditioning && isEmpty(effectiveText)
                && seen == nil && looked == nil && !mayBeQuiet) {
            let cleaner = takeCleaner(for: session)
            await endWordlessTake(
                recording, samples: bufferedSamples, target: insertionTarget, session: session,
                leftOutByLock: true, hadWords: suppressedByVoiceLock || !refused.isEmpty,
                strangerAlone: firstIsStranger,
                keptOut: suppressedByVoiceLock && !lockCouldNotCheck && !isEmpty(effectiveText) ? effectiveText : nil, lockCouldNotCheck: lockCouldNotCheck,
                // What the small network made of it is weighed there once more, together with the voice.
                isDoubted: isUnlikeThePerson || wereOthers && !heardNobody
                    || whisperOwnerState?.answer.map { !$0.spoken && !$0.lands } == true, cleaner: cleaner
            )
            return
        }

        let activePipeline = pipeline(insertionTarget)
        // A take heard in pieces or too long to score uses text alone.
        // Only a whole, scorable take can lose its sound to a second listen.
        let canScoreTake = streamedSegmentCount == 0 && recognized.audioDuration <= 30.0
        let afterPause = canScoreTake && streamedSegments?.hasListenedToPauses == true

        // A long pause after a sentence marks a paragraph; the pipeline decides
        // whether the app the words are going to wants one.
        var marked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)

        // The cleaner leaves 200 ms of its key-up allowance for insertion.
        var cleaning: CleanedHearing?
        var usedCleanedReading = false
        var cleanerTouchedRecognizer = false
        // The run of the engine the text came from, as long as it is the last.
        var engineRun = recognized.engineRun
        let plain = (text: effectiveText, words: effectiveWords, leftOut: wordsLeftOut, filtered: filterTookWords)
        var plainRun: Task<TextPipeline.Run, Never>?
        var cleanerTiming: (audio: Duration, waited: Duration, timedOut: Bool)?
        var isWrittenFromMix = false
        var lipsText: String?
        let cleaner = takeCleaner(for: session)
        var whose: OtherVoice.Question?
        if (otherVoiceWaits?() == true || draftHold != nil), let cleaner, let allowedSamples = allowedSamplesForHold,
           recognized.usedSpeakerConditioning, recoveredText == nil {
            whose = OtherVoice.Question { await cleaner.likeness(of: allowedSamples) }
        }
        var draftRecordedQuestion: OtherVoice.Question?
        if let draftHold, whose == nil, let allowedSamples = allowedSamplesForHold,
           voiceLockActiveForHold, let askRecorded = draftHold.recordedLikeness {
            draftRecordedQuestion = OtherVoice.Question { await askRecorded(allowedSamples) }
        }
        // Whose half cleaned take the second one reads.
        var halfCleaner: (any VoiceCleanerTakeRunning)?
        defer { halfCleaner?.cancel() }
        var lostWordsCleaner: (any VoiceCleanerTakeRunning)? = findsLostWords ? cleaner : nil
        defer { lostWordsCleaner?.cancel() }
        func readCleaned() async -> Bool {
            if let cleaner {
                var isForCleaner = !looksAhead && trimmedPiece.get() != true
                    && whisperOwnerState?.usedClearest != true
                    && (!isEmpty(effectiveText) || seen != nil || mayBeQuiet)
                    && recoveredText == nil && cleaner.isOwnerValid && (answer == nil || seen != nil)
                if isForCleaner, streamUnbroken, streamedSegmentCount > 0 {
                    // Streamed multi-piece takes cannot be re-decoded whole inside
                    // the bounded post-key-up budget.
                    isForCleaner = false
                }
                if isForCleaner, recognized.usedSpeakerConditioning, let samples = bufferedSamples, let helper {
                    // Where the second recognizer leads, only that one may read anything
                    // cleaned, and where the person whispers, nobody does: that was
                    // measured on recorded sound.
                    isForCleaner = !Self.mayLead(
                        helper, text: marked, words: effectiveWords, samples: samples.count, isLocked: true,
                        early: earlyReadings
                    )
                    if isForCleaner {
                        let isWhisperedTake = await Self.isWhispered(samples, by: helper, refused: refused)
                        if isWhisperedTake { whisperModeDetected = true }
                        isForCleaner = !isWhisperedTake
                    } else { halfCleaner = cleaner }
                }
                if let writing {
                    halfCleaner = cleaner
                    if (bufferedSamples?.count ?? 0) > SecondEarSource.longestTake,
                       secondEar?()?.language(of: effectiveText) == .english {
                        // The first one isn't through with a long take a second time
                        // while a person waits, and the second one is late beside it.
                        // Most of the text is written already.
                        isForCleaner = false
                    } else if isForCleaner, seen == nil {
                        // Written already: nothing the first one could still hear counts.
                        isForCleaner = await !writing.isWrittenSoon()
                    }
                }
                guard shouldContinue(session) else {
                    cleaner.cancel()
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                if isForCleaner, cleaner.isOwnerValid, let plainSamples = bufferedSamples, !plainSamples.isEmpty {
                    let asked = monotonicNow()
                    let plainForCleaner = ASRResult(
                        text: effectiveText,
                        words: effectiveWords,
                        audioDuration: recognized.audioDuration,
                        processingDuration: recognized.processingDuration,
                        engineDispatchDuration: recognized.engineDispatchDuration,
                        queueingDuration: recognized.queueingDuration,
                        decodingDuration: recognized.decodingDuration,
                        melDuration: recognized.melDuration,
                        encodeDuration: recognized.encodeDuration,
                        decodeDuration: recognized.decodeDuration,
                        usedSpeakerConditioning: recognized.usedSpeakerConditioning
                    )
                    // Keep an insertable fallback ready even if the second reading
                    // stalls or changes which sound the recognizer can score.
                    let preserveTimings = afterPause || (canScoreTake && scoreSpan != nil)
                    let fallback = Task.detached(priority: .userInitiated) { [marked] in
                        Self.runPipeline(
                            marked, words: plain.words, by: activePipeline, scorer: nil, displaced: preserveTimings
                        )
                    }
                    plainRun = fallback
                    // The cleaned sound is as long as the recorded one, so what the
                    // camera saw stands in the same places. Nobody gives up what the
                    // lips read: the second one's text is held against it.
                    var isWritten: (@Sendable () async -> Bool)?
                    let isForLips = seen != nil && !cameraOff
                    if let writing { isWritten = { isForLips ? false : await writing.isWritten() } }
                    let choice = await RecognitionHints.$current.withValue(isForLips ? seen : nil) {
                        await Self.finishCleaner(
                            cleaner, after: releasedAt, plainSamples: plainSamples, plainResult: plainForCleaner,
                            pipeline: activePipeline, unlessWritten: isWritten, controller: self, refused: refused
                        )
                    }
                    cleanerTouchedRecognizer = cleaner.touchedRecognizer
                    guard shouldContinue(session) else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                    let prepared: TextPipeline.Run
                    // Where nobody heard a word, only English ones are the person's. And
                    // where the lips leave out every one, the mouth may have made this
                    // very sound: then the first one's words stand.
                    var stands = true
                    if mayBeQuiet {
                        stands = choice.cleaned.map { secondEar?()?.language(of: $0.reading.result.text) == .english } ?? false
                    } else if let (cleaned, run) = choice.cleaned, let eyes {
                        if cleaned.lips != nil { lipsText = cleaned.result.text }
                        if isEmpty(plain.text) {
                            stands = eyes.source.reads(cleaned.result.text)
                        } else if answer == nil, cleaned.lips != nil, let eyesLearningCapture,
                                  !CleanedTakeReading.hasContent(in: run, from: cleaned.result.text) {
                            let spoke = await mouthSpoke(eyesLearningCapture)
                            guard shouldContinue(session) else {
                                await discard(recording.url, session: session)
                                await finishWithoutInsertion(session: session)
                                return false
                            }
                            let decision = EmptyTakeFallback.decide(
                                finalText: "",
                                cause: .eyesLips,
                                isVoiceLockOn: true,
                                candidates: [
                                    .init(
                                        kind: .plainVoice51,
                                        text: plain.text,
                                        words: plain.words,
                                        usedSpeakerConditioning: recognized.usedSpeakerConditioning,
                                        ownerEvidence: .mouthProvedOwner(spoke)
                                    ),
                                ]
                            )
                            stands = scope.remaining() > .zero && decision.action != .useCandidate
                        }
                    }
                    if let (cleaned, run) = choice.cleaned, stands, !cameraOff || cleaned.lips == nil {
                        earlyReadings?.cancel()
                        prepared = run
                        effectiveText = CleanedTakeReading.hasContent(in: run, from: cleaned.result.text) ? cleaned.result.text : ""
                        effectiveWords = cleaned.result.words
                        marked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
                        wordsLeftOut = wordsLeftOut || cleaned.result.usedSpeakerConditioning
                        filterTookWords = false
                        hearingSamples = cleaned.cleanedSamples
                        engineRun = cleaned.result.engineRun
                        usedCleanedReading = true
                        if cleaned.lips != nil || mayBeQuiet { last = cleaned.result }
                    } else {
                        prepared = await fallback.value
                        guard shouldContinue(session) else {
                            await discard(recording.url, session: session)
                            await finishWithoutInsertion(session: session)
                            return false
                        }
                        if cleanerTouchedRecognizer { engineRun = nil }
                    }
                    cleaning = CleanedHearing(
                        scope: scope, prepared: prepared, isUsed: usedCleanedReading,
                        lips: usedCleanedReading ? choice.cleaned?.reading.lips : nil
                    )
                    cleanerTiming = (
                        .seconds(Double(plainSamples.count) / Double(Self.sampleRate)),
                        asked.duration(to: monotonicNow()), choice.timedOut
                    )
                } else if halfCleaner == nil, !findsLostWords {
                    cleaner.cancel()
                }
            }
            return true
        }
        guard await readCleaned() else { return }
        // What the lips have read is the first one's last word.
        if answer == nil, let last { writing?.settle(last, isFromLips: cleaning?.lips != nil) }
        var helperRun: TextPipeline.Run?
        // The helper can also return a Voice Lock reading with no mouth at all.
        var helperReadLips = false
        var withoutCamera: TextPipeline.Run?
        var audioFallback: TextPipeline.Run? { cameraOff ? withoutCamera : nil }
        // The take as the second one wrote it with the camera. The key at its end is
        // only pressed where the first one heard that, too.
        func write(_ text: String, readLips: Bool = false) async {
            guard let samples = bufferedSamples,
                  let text = door.admit(untimed: text, heard: samples.indices) else { return }
            let run = await Self.processed(text, words: [], by: activePipeline, scorer: nil, displaced: false)
            let first = await Self.processed(plain.text, words: [], by: activePipeline, scorer: nil, displaced: false)
            guard !cameraOff, cleaner?.isOwnerValid != false,
                  run.output.command == first.output.command, !run.output.text.isEmpty else { return }
            withoutCamera = first
            helperRun = run
            helperReadLips = readLips
            (effectiveText, effectiveWords, marked) = (text, [], text)
            (engineRun, cleaning, usedCleanedReading, wordsLeftOut) = (nil, nil, false, true)
        }
        func writeWhatTheCameraRead() async {
            if let answer, cleaner?.isOwnerValid != false,
               bufferedSamples.map({ door.allowsAll(of: $0.indices) }) ?? door.isOpen {
                let text = await scope.inTime { [lipsText] in await answer.text(lips: lipsText) }
                (effectiveText, effectiveWords, wordsLeftOut, filterTookWords) = plain
                marked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
                (engineRun, cleaning, usedCleanedReading) = (nil, nil, false)
                if let text, !cameraOff, cleaner?.isOwnerValid != false {
                    if text.isEmpty {
                        if answer.decided(with: lipsText) == .silent || (provenAtFreeze && maySuppressEnglish(readers)) {
                            (effectiveText, effectiveWords) = ("", [])
                        }
                    } else {
                        let choice = answer.decided(with: lipsText)
                        await write(text, readLips: choice == .eyes || choice == .lips)
                    }
                }
            }
        }
        await writeWhatTheCameraRead()
        // Something for a take of which nothing is left.
        func rescue() async {
            guard let looked, cleaner?.isOwnerValid != false,
                  let samples = bufferedSamples, door.allowsAll(of: samples.indices) else { return }
            let text = await scope.inTime { [pictures = eyesLearningCapture] in
                await looked.rescue {
                    guard let eyes, let pictures else { return false }
                    return await mouthSpoke(pictures, upTo: eyes.source.config.keyUpWaitLimit + .milliseconds(25))
                }
            }
            if let text { await write(text) }
        }
        func endIfNobodySpoke() async -> Bool {
            if isEmpty(effectiveText) { await rescue() }
            if mayBeQuiet, let text = await fromSilence(cleaner) { await write(text) }
            // Rescue can wait for mouth sync. Only two actual silent readings
            // still count if the microphone or the enrolled sample changed.
            if let cameraAnswer, choice != .today, isEmpty(effectiveText),
               cameraOff || (cameraAnswer.decided(with: lipsText) != .silent && !maySuppressEnglish(readers)) {
                (effectiveText, effectiveWords, wordsLeftOut, filterTookWords) = plain
                marked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
            }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return false
            }
            // These were the last to ask, and the person said nothing.
            if seen != nil || looked != nil || mayBeQuiet, isEmpty(effectiveText) {
                halfCleaner = nil
                lostWordsCleaner = nil
                await endWordlessTake(
                    recording, samples: bufferedSamples, target: insertionTarget, session: session,
                    leftOutByLock: true, hadWords: answer != nil || !isEmpty(plain.text),
                    strangerAlone: firstIsStranger && !usedCleanedReading, cleaner: cleaner
                )
                return false
            }
            return true
        }
        guard await endIfNobodySpoke() else { return }

        // A complete cleaned decode owns the engine even after a plain pause.
        // A rejected decode can only displace a scorable plain take.
        let displaced = !usedCleanedReading && canScoreTake && (afterPause || cleanerTouchedRecognizer)
        let isEngineOnTake = usedCleanedReading
            ? (hearingSamples?.count ?? 0) <= SecondEarSource.longestTake && recognized.audioDuration <= 30.0
            : canScoreTake && !displaced
        let scorer = isEngineOnTake ? scoreSpan : nil

        // A late join must not reopen an aimed refusal or learn a mouth from
        // rejected or incomplete sound. Nor should it ask the lips twice.
        if heardNobody || isNobodys || (recording.aimSigns != nil && !primaryIntact) || cleaning?.lips != nil || helperRun != nil {
            endLips(for: session)
        }
        let lips = self.lips(for: session)
        let lipsDue = lips.map { min(optionalEnd, min($0.released ?? releasedAt, releasedAt) + $0.source.config.deadline) }

        var baseMarked = marked
        var whispered: (audio: TextPipeline.Run, withMouth: TextPipeline.Run)?

        // Overlap text-independent lip preparation (camera snapshot drain,
        // acoustics gate, 25 Hz crop alignment, optional mouth-voice match)
        // with the second ear. This never touches the lip reader.
        var preFlightTask: Task<LipReadingCoordinator.PreparedTake, Never>?
        defer { preFlightTask?.cancel() }

        if cleaner != nil, cleaning == nil { leaveTheCleanersEnd(of: scope, releasedAt: releasedAt) }
        let finalHelper = recoveredText == nil && !isReadTwice ? helper?.limitingEnglish(eyes?.english?.reads) : nil
        var secondWrote = false
        func hearAgain() async -> TextPipeline.Run? {
            var run: TextPipeline.Run
            if let helperRun {
                run = helperRun
            } else if answer == nil, var secondEar = finalHelper,
                      let samples = hearingSamples, !filterTookWords {
                let usedClearest = whisperOwnerState?.usedClearest == true
                if usedClearest { secondEar.scope = Self.makeClearestScope(from: scope) }
                let whole = [TakeStretch(range: 0..<samples.count, text: effectiveText)]
                // A long take keeps the cuts of the plain reading.
                let stretches = (usedCleanedReading && samples.count <= SecondEarSource.longestTake) || usedClearest
                    ? whole : stretchBox.get() ?? whole
                if let lips, let lipsDue, lips.source.deadlineClock.now < lipsDue,
                   let pictures = lips.pictures, transformBeforeInsert == nil, let recorded = bufferedSamples,
                   door.allowsAll(of: recorded.indices),
                   LipReadingPolicy.shouldCapture(lips.source.config) == .capture,
                   secondEar.language(
                       of: marked, stretches: stretches, samples: samples, early: earlyReadings, cleaned: usedCleanedReading
                   ) != nil,
                   Double(samples.count) <= LipReadingPolicy.longestTakeSeconds * Double(Self.sampleRate),
                   engineRun != nil,
                   recognized.usedSpeakerConditioning || !lips.source.isVoiceLockOn(),
                   LipReadingPolicy.isEnglishSupported(
                       todayText: effectiveText,
                       keyboardLanguage: lips.source.keyboardLanguage,
                       isEnglishDetector: lips.source.isEnglishDetector
                   ) {
                    let source = lips.source
                    let usedVoiceLock = recognized.usedSpeakerConditioning
                    let preparation = Task.detached(priority: .userInitiated) {
                        await LipReadingCoordinator.prepare(
                            samples: recorded,
                            sampleRate: Self.sampleRate,
                            usedVoiceLock: usedVoiceLock,
                            pictures: { await pictures.value },
                            source: source
                        )
                    }
                    preFlightTask = preparation
                    scope.addOptionalWait { preparation.cancel() }
                }

                var halfCleaned: (@Sendable () async -> HalfCleanedTake?)?
                if let halfCleaner { halfCleaned = { await halfCleaner.halfCleaned(samples) } }
                let waiting = ContinuousClock.now
                await writing?.hasBegun()
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                // Where the helper hasn't begun it has the whole take to read, as ever.
                let helperBudgetEnd: ContinuousClock.Instant? = streamUnbroken && isReadAgain.get() != true
                    && (earlyReadings?.leading?.hasBegun == true || earlyReadings?.english?.hasBegun == true)
                    ? postKeyUpBudgetEnd
                    : nil
                var hearing = await Self.hearAgain(
                    SecondHearing(
                        text: marked, words: effectiveWords, samples: samples,
                        stretches: stretches,
                        early: usedClearest ? nil : earlyReadings,
                        source: secondEar,
                        isLocked: usedClearest
                            ? (whisperOwnerState?.clearUsedSpeakerConditioning ?? recognized.usedSpeakerConditioning)
                            : recognized.usedSpeakerConditioning,
                        pipeline: activePipeline,
                        scorer: usedClearest ? nil : scorer,
                        displaced: usedClearest || displaced,
                        cleaning: usedClearest ? nil : cleaning,
                        halfCleaned: usedClearest ? nil : halfCleaned,
                        writing: usedClearest ? nil : writing?.reading,
                        since: samples.count > SecondEarSource.longestTake ? waiting : nil,
                        postKeyUpDeadline: usedClearest ? nil : helperBudgetEnd,
                        refused: usedClearest ? .none : refused
                    )
                )
                guard shouldContinue(session) else {
                    halfCleaner?.cancel()
                    halfCleaner = nil
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
                // The owner may have changed during either the reading or text
                // processing. Discard the whole decision, including suppression.
                if let original = hearing.beforeMix, cleaner?.isOwnerValid != true {
                    hearing = .init(run: original)
                }
                if hearing.shouldWithhold, hearing.report?.language == .english,
                   !provenAtFreeze || !maySuppressEnglish(secondEar) {
                    hearing = .init(run: hearing.run)
                }
                run = hearing.run
                if let written = hearing.written {
                    secondWrote = !hearing.shouldWithhold
                    if let offer = whisperOffer, !cameraOff, hearing.report?.language == .english,
                       hearing.report?.whisper == .second, secondEar.leadingEnglish?.followsVoices == true,
                       !activePipeline.isWordForWord, !usedCleanedReading, samples == offer.samples, cleaner?.isOwnerValid == true,
                       // A short answer must not grow into a longer one that skipped speaker review.
                       whose == nil || OtherVoice.mayHold(spoken: written.text, isEnglish: isEnglish ?? secondEar.isEnglish),
                       maySuppressEnglish(secondEar), transformBeforeInsert == nil,
                       secondEar.tongue?.isOne(written.text) != true,
                       let proposal = await offer.improve(
                           hearing.run, audio: written.text, hint: marked, door: door,
                           pipeline: activePipeline, scope: scope
                       ) {
                        whispered = (hearing.run, proposal)
                    }
                    (effectiveText, effectiveWords) = written
                    baseMarked = written.text
                }
                if let report = hearing.report {
                    if report.whisper != nil { whisperModeDetected = true }
                    onSecondEar?(report)
                }
                isWrittenFromMix = hearing.beforeMix != nil && hearing.report?.language == .english
                if let use = hearing.halfCleaned {
                    onVoiceCleaner?(VoiceCleanerReport(
                        audio: .seconds(Double(samples.count) / Double(Self.sampleRate)),
                        waited: use.waited, usedCleaned: use.isUsed, timedOut: use.isLate
                    ))
                }
                // Even an ordinary Lock decision can be followed by camera rescue.
                if hearing.shouldWithhold { await rescue() }
                if hearing.shouldWithhold, let helperRun {
                    halfCleaner?.cancel()
                    halfCleaner = nil
                    run = helperRun
                    baseMarked = effectiveText
                } else if hearing.shouldWithhold,
                          cameraAnswer == nil || hearing.report?.language != .english || maySuppressEnglish(secondEar) {
                    halfCleaner?.cancel()
                    halfCleaner = nil
                    let outcomeHere = whisperOwnerOutcome(
                        whisperOwnerState, acceptedFromCamera: false, isVoiceLockActive: voiceLockActiveForHold,
                        cleanerOwnerValid: cleaner?.isOwnerValid != false, draftHold: draftHold, scope: scope
                    )
                    if outcomeHere == .pasteFromClearest, hearing.isSomebodyElse {
                        // An "others only" finding of today does not beat `lands`.
                    } else if (draftHold != nil || outcomeHere == .holdUnverifiedWhisper),
                              hearing.isSomebodyElse, !hearing.isSteadyRoom, !isEmpty(effectiveText) {
                        // Unified DraftHoldRule / WhisperOwnerRule: keep recognized words
                        // reviewable instead of silently erasing.
                        othersOnlyDetected = true
                    } else {
                        lostWordsCleaner = nil
                        let refusedFirst = firstIsStranger && !usedCleanedReading
                        await endWordlessTake(
                            recording, samples: bufferedSamples ?? samples, target: insertionTarget, session: session,
                            leftOutByLock: hearing.isSomebodyElse || refusedFirst, hadWords: true,
                            strangerAlone: refusedFirst, cleaner: cleaner
                        )
                        return nil
                    }
                } else {
                    halfCleaner?.cancel()
                    halfCleaner = nil
                }
            } else {
                run = await Self.processed(
                    marked, words: effectiveWords, by: activePipeline, scorer: scorer, displaced: displaced, cleaning: cleaning
                )
                // The audio helper already answered once. A camera may only refine
                // that unchanged answer. Keep the original for the final speaker
                // review and the last possible permission or microphone change.
                if let recovery, let offer = whisperOffer, !cameraOff, offer.allowed(),
                   !usedCleanedReading, !suppressedByVoiceLock, !filterTookWords, !activePipeline.isWordForWord,
                   transformBeforeInsert == nil, marked == recovery.audio, effectiveText == recovery.audio,
                   let samples = bufferedSamples, samples == offer.samples, let cleaner, cleaner.isOwnerValid,
                   let current = helper, current.whisperVoice != nil, current.leadingEnglish?.followsVoices == true,
                   OtherVoice.mayHold(spoken: marked, isEnglish: isEnglish ?? current.isEnglish),
                   maySuppressEnglish(current), shouldContinue(session), !isRunningTakeDeleted {
                    let due = ContinuousClock.now + .milliseconds(350)
                    let check = otherVoiceWaits?() == true ? OtherVoice.Question { await cleaner.likeness(of: samples) } : nil
                    if let proposal = await offer.improve(
                        run, audio: recovery.audio, hint: recognized.text, door: door,
                        pipeline: activePipeline, scope: scope
                    ) {
                        // Ordinary recoveries have no speaker question. If the user
                        // asks for one, do not promote a camera answer without a
                        // finite score. A refusal holds the original, never the edit.
                        if let check {
                            let left = max(.zero, min(.milliseconds(10), ContinuousClock.now.duration(to: due)))
                            if let score = await check.answer(in: scope, upTo: scope.remaining(upTo: left)), score.isFinite {
                                whose = check
                                if score >= OtherVoice.leastLikeness, ContinuousClock.now < due { whispered = (run, proposal) }
                            }
                        } else if ContinuousClock.now < due {
                            whispered = (run, proposal)
                        }
                    }
                }
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return nil
                }
            }
            return run
        }
        guard var run = await hearAgain() else { return }
        func dropWhatMayNotStay() async -> Bool {
            if usedCleanedReading, let cleaner, let plainRun,
               !cleaner.isOwnerValid
                   || (cleaning?.lips == nil && !CleanedTakeReading.hasContent(in: run, from: effectiveText)) {
                (effectiveText, effectiveWords, wordsLeftOut, filterTookWords) = plain
                baseMarked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
                engineRun = nil
                run = await plainRun.value
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                usedCleanedReading = false
                secondWrote = false
            }
            if eyes?.english != nil, !cameraOff, let samples = bufferedSamples,
               secondEar?()?.language(of: effectiveText) == .english,
               EnglishEyesRule.runaway(effectiveText, seconds: Double(samples.count) / 16_000) {
                if !TaughtEnglish.hasWords(plain.text) || EnglishEyesRule.runaway(plain.text, seconds: Double(samples.count) / 16_000) {
                    halfCleaner = nil
                    lostWordsCleaner = nil
                    await endWordlessTake(
                        recording, samples: samples, target: insertionTarget, session: session,
                        leftOutByLock: true, hadWords: true, cleaner: cleaner
                    )
                    return false
                }
                (effectiveText, effectiveWords, wordsLeftOut, filterTookWords) = plain
                baseMarked = ParagraphBreaks.mark(plain.text, words: plain.words)
                run = await Self.processed(baseMarked, words: plain.words, by: activePipeline, scorer: nil, displaced: true)
                usedCleanedReading = false
            }
            return true
        }
        guard await dropWhatMayNotStay() else { return }
        // Decide before a lost-word retry, cleanup, a rewrite or DraftHoldRule
        // can publish the first reader's words. A replacement has its own checks.
        if firstIsStranger, !secondWrote, helperRun == nil, !usedCleanedReading {
            await endWordlessTake(
                recording, samples: bufferedSamples, target: insertionTarget, session: session,
                leftOutByLock: true, hadWords: true, strangerAlone: true, cleaner: cleaner
            )
            return
        }
        // Unlike a first-pass camera choice, a recheck never cancels the
        // ordinary reading. Keep the original through speaker review.
        var rechecked: (original: TextPipeline.Run, improved: TextPipeline.Run, review: Bool)?
        func checkWithTheCamera() async {
            if let offer = looked?.offer, whisperOffer == nil, !cameraOff,
               !lockCouldNotCheck, !suppressedByVoiceLock, !filterTookWords,
               !activePipeline.isWordForWord, transformBeforeInsert == nil,
               let samples = bufferedSamples, samples == offer.samples, let cleaner, cleaner.isOwnerValid,
               provenAtFreeze, maySuppressEnglish(readers), readers?.language(of: effectiveText) == .english,
               shouldContinue(session), !isRunningTakeDeleted {
                let review = otherVoiceWaits?() == true
                if let improved = await offer.improve(
                    run, spoken: effectiveText, door: door, pipeline: activePipeline, cleaner: cleaner,
                    review: review, scope: scope
                ) {
                    rechecked = (run, improved, review)
                }
            }
        }
        await checkWithTheCamera()
        if let report = cleanerTiming {
            onVoiceCleaner?(VoiceCleanerReport(
                audio: report.audio, waited: report.waited, usedCleaned: usedCleanedReading || isWrittenFromMix,
                timedOut: report.timedOut
            ))
        } else if isWrittenFromMix, let samples = bufferedSamples {
            onVoiceCleaner?(VoiceCleanerReport(
                audio: .seconds(Double(samples.count) / Double(Self.sampleRate)), waited: .zero,
                usedCleaned: true, timedOut: false
            ))
        }
        // A helper can build on the cleaner's hinted reading. Keep the original
        // run, including its commands and provenance, through the last callback.
        if usedCleanedReading, cleaning?.lips != nil, let plainRun {
            withoutCamera = await plainRun.value
        }
        // Meanwhile the take may have been cancelled, and what waits to change
        // the text may belong to the next one.
        guard shouldContinue(session) else {
            await discard(recording.url, session: session)
            await finishWithoutInsertion(session: session)
            return
        }
        func findLostWords() async -> Bool {
            if findsLostWords, !usedLostWordsExtraReading, !suppressedByVoiceLock, !lockCouldNotCheck,
               let samples = bufferedSamples, !samples.isEmpty,
               (isEmpty(effectiveText) || !effectiveWords.isEmpty) {
                usedLostWordsExtraReading = true
                let lockJudgement: LostWords.LockJudgement = recognized.usedSpeakerConditioning
                    ? .lockedOwnerAllowed
                    : (voiceLockFiltered ? .filteredWords(removedAny: filterTookWords) : .unlocked)
                let recovered = await Self.recoverLostWords(LostWordsContext(
                    words: effectiveWords,
                    samples: samples,
                    lockJudgement: lockJudgement,
                    refused: lostWordsRefused,
                    previousLanguage: previousTakeLanguage ?? (expectsEnglish ? .english : nil),
                    scope: scope,
                    deadlineCap: postKeyUpBudgetEnd,
                    helper: finalHelper ?? helper,
                    cleaner: lostWordsCleaner,
                    voiceMarks: voiceMarksForLostWords,
                    whisperVoice: whisperVoice,
                    transcribeSamples: transcribeSamples,
                    filling: lostWordsFilling
                ))
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
                if let recovered {
                    (effectiveText, effectiveWords) = (recovered.text, recovered.words)
                    baseMarked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
                    run = await Self.processed(
                        baseMarked, words: effectiveWords, by: activePipeline, scorer: nil, displaced: true
                    )
                    guard shouldContinue(session) else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                }
            }
            return true
        }
        guard await findLostWords() else { return }
        lostWordsCleaner?.cancel()
        lostWordsCleaner = nil
        // The second one's sentence stands in only where it neither adds nor drops a command,
        // a take-back or a word from the dictionary, like every other text of a helper.
        if isReadTwice, recoveredText != nil, whisperOwnerState?.usedClearest != true,
           EmptyTakeFallback.hasSpokenContent(primary.text) {
            let original = ParagraphBreaks.mark(primary.text, words: primary.words)
            let first = await Self.processed(
                original, words: primary.words, by: activePipeline, scorer: scorer, displaced: displaced
            )
            if !SecondEarSource.mayReplace(first, of: original, by: run) {
                (run, effectiveText, effectiveWords, baseMarked) = (first, primary.text, primary.words, original)
                // These aren't the words the mouth said, and the judge wasn't asked.
                if byMouth { (byMouth, othersOnlyDetected) = (false, true) }
                if lipSentence != nil { (lipSentence, lipsAreSure) = ((primary.text, nil), false) }
            }
        }
        func confirmReturn() async -> Bool {
            // Compare complete candidates before removing a Return. Otherwise a
            // helper that invented a command could pass a command-mismatch veto.
            // A camera revocation can still restore the alternate audio result.
            if run.output.command == .pressReturn || withoutCamera?.output.command == .pressReturn {
                let submitted = run.output.command == .pressReturn ? baseMarked : nil
                let confirmed = primaryIntact
                    ? await Self.primaryConfirmsReturn(primary.text, words: primary.words, matching: submitted, by: activePipeline)
                    : false
                if !confirmed {
                    let wordsOnly = activePipeline.withoutReturn
                    if submitted != nil {
                        run = await Self.processed(baseMarked, words: effectiveWords, by: wordsOnly, scorer: nil, displaced: true)
                    }
                    if withoutCamera?.output.command == .pressReturn {
                        let audio = ParagraphBreaks.mark(plain.text, words: plain.words)
                        withoutCamera = await Self.processed(audio, words: plain.words, by: wordsOnly, scorer: nil, displaced: true)
                    }
                }
                guard shouldContinue(session) else {
                    await discard(recording.url, session: session)
                    await finishWithoutInsertion(session: session)
                    return false
                }
            }
            return true
        }
        guard await confirmReturn() else { return }
        var processed = run.output
        // Whoever took their words back gets no sentence in their place that Voice Lock didn't hear.
        if processed.text.isEmpty, whisperOwnerState?.usedClearest == true, !othersOnlyDetected,
           let fallbackText = whisperOwnerState?.fallbackText,
           EmptyTakeFallback.hasSpokenContent(fallbackText) {
            effectiveText = fallbackText
            effectiveWords = whisperOwnerState?.fallbackWords ?? []
            baseMarked = ParagraphBreaks.mark(effectiveText, words: effectiveWords)
            run = await Self.processed(baseMarked, words: effectiveWords, by: activePipeline, scorer: nil, displaced: true)
            processed = run.output
            whisperOwnerState?.usedClearest = false
        }
        func endIfNothingIsLeft() async -> Bool {
            if processed.text.isEmpty, !effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Words were heard and cleanup left nothing: a take that was only a
                // correction or only hesitation. That is not a failure, so no alarm
                // — and the take stays in History with what was heard, so a
                // take-back the person did not mean can be undone. When History
                // could not keep it, only the sound still has those words.
                recording.disposition.markWords(.takenBack)
                endLips(for: session)
                guard let archive = await archiveTake(
                    text: effectiveText, recording: recording, words: effectiveWords,
                    target: insertionTarget, wordsLeftOut: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck,
                    keepForRecoveryOnLoss: true, trackRetryFile: false, session: session
                ) else { return false }
                await end(session, saying: nil, audioNotSaved: archive == .textOnly)
                return false
            }
            guard !processed.text.isEmpty else {
                await endWordlessTake(recording, samples: bufferedSamples, target: insertionTarget, session: session)
                return false
            }
            return true
        }
        guard await endIfNothingIsLeft() else { return }

        // The lips, where the hidden switch is on, check the text that came out
        // of the second ear (or Voice 5.1 if the second ear was late or absent)
        // in the time that is left before `due`. Words that the voice filter
        // left out stay out, and a spoken instruction for a selection is the
        // ear's alone.
        var byLips: LipsVersion?
        var readerAgreed = false
        func askTheLips() async -> Bool {
            if let lips, let usualDue = lipsDue {
                let clock = lips.source.deadlineClock
                let russianEnd = lips.russianEnd(of: effectiveText)
                let asksRussian = !filterTookWords && !usedCleanedReading
                    && bufferedSamples.map { door.allowsAll(of: $0.indices) } == true
                    && transformBeforeInsert == nil && recoveredText == nil
                let due = russianEnd.map { asksRussian ? $0 : min(optionalEnd, $0) } ?? usualDue
                var joined: String?
                if asksRussian, let russianEnd, let bufferedSamples {
                    let said = await lips.readRussian(
                        effectiveText.replacingOccurrences(of: String(ParagraphBreaks.marker), with: " "),
                        samples: bufferedSamples, in: scope, until: russianEnd
                    )
                    guard shouldContinue(session) else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                    // They were asked after all, whatever the key-up said about words spoken aloud.
                    if self.lips?.session == session { self.lips?.outcome = .noSay }
                    joined = said.flatMap { door.admit(untimed: $0, heard: bufferedSamples.indices) }
                // Words that only the whispered mark let through stay as they are.
                } else if let pictures = lips.pictures, let bufferedSamples, !filterTookWords,
                   door.allowsAll(of: bufferedSamples.indices),
                   transformBeforeInsert == nil,
                   recoveredText == nil, clock.now < due {
                    let lipInputText = effectiveText.replacingOccurrences(
                        of: String(ParagraphBreaks.marker), with: " "
                    )
                    let preparedClosure: (@Sendable () async -> LipReadingCoordinator.PreparedTake)?
                    if let preFlightTask {
                        preparedClosure = { await preFlightTask.value }
                    } else {
                        preparedClosure = nil
                    }
                    let resolution = await LipReadingCoordinator.resolveTake(
                        todayText: lipInputText,
                        todayWords: effectiveWords,
                        samples: bufferedSamples,
                        sampleRate: Self.sampleRate,
                        engineRun: engineRun,
                        usedVoiceLock: recognized.usedSpeakerConditioning,
                        needsVoiceLock: lips.source.isVoiceLockOn(),
                        pictures: { await pictures.value },
                        prepared: preparedClosure,
                        source: lips.source,
                        sessionID: session,
                        takeNumber: lips.number,
                        coordinator: lips.coordinator,
                        until: due
                    )
                    preFlightTask?.cancel()
                    guard shouldContinue(session) else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                    readerAgreed = resolution.skipReason == .sameWords
                    if resolution.source != .today {
                        joined = door.admit(untimed: resolution.text, heard: bufferedSamples.indices)
                    }
                }
                let remaining = clock.now.duration(to: due)
                if let joined, remaining > .zero {
                    let heard = effectiveWords
                    byLips = try? await withTranscriptionDeadline(remaining, sleep: {
                        try await clock.sleep(until: due, tolerance: nil)
                    }) {
                        try Task.checkCancellation()
                        let words = LipReadingCoordinator.realignWords(heard, to: joined)
                        let marked = ParagraphBreaks.mark(joined, words: words)
                        let run = Self.runPipeline(marked, words: words, by: activePipeline, scorer: scorer, displaced: displaced)
                        return LipsVersion(words: words, run: run, due: due)
                    }
                    guard shouldContinue(session) else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                }
                if byLips == nil { endLips(for: session) }
            }
            return true
        }
        guard await askTheLips() else { return }

        func checkVoiceLock() async -> Bool {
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
                    return false
                }
                if case .suppressStranger = decision {
                    halfCleaner = nil
                    await endWordlessTake(
                        recording, samples: bufferedSamples, target: insertionTarget, session: session,
                        leftOutByLock: true, hadWords: true, cleaner: cleaner
                    )
                    return false
                }
            }
            return true
        }
        guard await checkVoiceLock() else { return }

        func failedEdit(_ error: Error) async {
            guard shouldContinue(session), startHandover(recording, session: session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            let source = try? await recoverySourceURL(for: recording)
            pendingFiles[session] = nil
            guard shouldContinue(session), recording.disposition.state != .deleteRequested else {
                recording.disposition.requestDelete()
                await finishWithoutInsertion(session: session)
                return
            }
            let instruction = audioFallback?.output.text ?? processed.text
            if audioFallback != nil { (effectiveWords, wordsLeftOut) = (plain.words, plain.leftOut) }
            pendingEditInstruction = instruction
            // With History off only the sound stays until quit, like a wordless take.
            let kept = handOverFinishedTake(FinishedTake(
                session: session,
                text: historyEndsWithApp?() == true ? "" : instruction,
                audio: source?.url ?? recording.url,
                hasWholeAudio: source != nil,
                target: insertionTarget,
                leftOutByLock: wordsLeftOut,
                lockCouldNotCheck: lockCouldNotCheck,
                microphone: currentTake?.microphone,
                words: historyEndsWithApp?() == true
                    ? []
                    : effectiveWords.map { WordTimestamp(text: $0.text, start: $0.start, end: $0.end) },
                isLate: false
            ))
            if source?.rebuiltFromPCM == true { disposer.submit(recording.url) }
            if kept == true, let source { disposer.submit(source.url) }
            else {
                leftForRecovery.append(recording.disposition)
                recordingRecovery.followRetry(recording.disposition)
                onTakeLeftForRecovery?(session, recording.disposition)
            }
            let notice = DictationNotice(
                kind: .failure,
                topic: .editFailed,
                message: L10n.tr("Couldn't edit the selection: %@", error.localizedDescription),
                wordsDidNotLand: true
            )
            await end(session, saying: notice)
        }

        var finalOutput = processed
        let transformed = transformBeforeInsert != nil
        /// Whether the mouth that vouched for this take was forgotten since. "Forget"
        /// counts until the words go in: from then on only the voice can vouch for it.
        func mouthWasForgotten() -> Bool {
            guard byMouth, aboutMouth?.mouth.isThePersons() == false else { return false }
            (byMouth, othersOnlyDetected) = (false, true)
            return true
        }
        /// Whether the instruction is left out, because it may be somebody else's.
        func leavesOutTheInstruction() async -> Bool {
            let editAcceptedFromCamera = !cameraOff && ((usedCleanedReading && cleaning?.lips != nil) || helperRun != nil || byMouth)
            let editSpoken = audioFallback != nil ? plain.text : effectiveText
            let editInstruction = audioFallback?.output.text ?? processed.text
            if let holdReason = await evaluateHoldReason(
                spoken: editSpoken,
                acceptedFromCamera: editAcceptedFromCamera,
                helper: finalHelper ?? helper,
                whose: whose,
                draftHold: draftHold,
                draftRecorded: draftRecordedQuestion,
                samples: allowedSamplesForHold,
                rawSamples: bufferedSamples,
                isVoiceLockActive: voiceLockActiveForHold,
                isWhisperModeActive: whisperModeDetected,
                othersOnlyDetected: othersOnlyDetected,
                refused: lostWordsRefused,
                whisperOwnerState: whisperOwnerState,
                cleanerOwnerValid: cleaner?.isOwnerValid != false,
                cachedAudioSummary: whisperOwnerAudioSummary,
                in: scope
            ) {
                endLips(for: session)
                if audioFallback != nil { (effectiveWords, wordsLeftOut) = (plain.words, plain.leftOut) }
                await stayOut(
                    editInstruction, words: effectiveWords, because: holdReason, leftOutByLock: wordsLeftOut,
                    lockCouldNotCheck: lockCouldNotCheck, recording: recording, target: insertionTarget, session: session
                )
                return true
            }
            return false
        }
        func editTheSelection() async -> Bool {
            if let transform = transformBeforeInsert {
                transformBeforeInsert = nil
                _ = mouthWasForgotten()
                if await leavesOutTheInstruction() { return false }
                do {
                    guard audioFallback == nil else { throw CancellationError() }
                    // A system rewrite can stop answering just like the recognizer.
                    // Give it the same backstop, then keep the instruction for retry.
                    let limit = transcriptionDeadline(recording.duration)
                    let clock = scope.clock, end = clock.now + limit
                    let rewritten = try await withTranscriptionDeadline(limit, sleep: {
                        try await clock.sleep(until: end, tolerance: .zero)
                    }) { [instruction = processed.text] in
                        try await transform(instruction, insertionTarget)
                    }
                    guard shouldContinue(session), !isRunningTakeDeleted else {
                        await discard(recording.url, session: session)
                        await finishWithoutInsertion(session: session)
                        return false
                    }
                    guard Self.isRevision(rewritten, of: processed.text) else { throw OnDeviceIntelligenceError.emptyOutput }
                    finalOutput = TextPipeline.Output(text: rewritten, command: nil)
                    run = TextPipeline.Run(output: finalOutput, provenance: PipelineProvenance(
                        afterDictionary: rewritten, finalText: rewritten, spans: ProtectedSpanDetector.detect(in: rewritten)
                    ))
                    byLips = nil
                } catch {
                    await failedEdit(error)
                    return false
                }
            }
            return true
        }
        guard await editTheSelection() else { return }

        func leaveOut(_ reason: DraftHoldReason) async {
            endLips(for: session)
            await stayOut(
                finalOutput.text, words: effectiveWords, because: reason, leftOutByLock: wordsLeftOut,
                lockCouldNotCheck: lockCouldNotCheck, recording: recording, target: insertionTarget, session: session
            )
        }

        var fromEyes: Bool { (usedCleanedReading && cleaning?.lips != nil) || helperRun != nil || byMouth }
        /// Whether what would be left out is still the sentence that the lips are sure of.
        func isSaidByTheLips(_ spoken: String) -> Bool {
            guard lipsAreSure, !cameraOff else { return false }
            return lipSentence?.with == spoken
        }
        /// Whether it goes in all the same, with a way back: the lips are sure of it, or it is probably the person's.
        /// Not where something says that it was somebody else. Without "Only me" everybody's words are welcome.
        func goesInUnasked(_ spoken: String, despite reason: DraftHoldReason) async -> Bool {
            guard insertionTarget?.takesWords == nil else { return false }
            if isSaidByTheLips(spoken) || knowsVoice?() == false { return true }
            guard reason == .unverifiedWhisper, whisperOwnerState?.answer == nil, !isUnlikeThePerson, let aim = recording.aimSigns,
                  let samples = bufferedSamples, !samples.isEmpty else { return false }
            let signs = await Task.detached(priority: .userInitiated) { BlankWhisper.signs(of: samples) }.value
            guard await BlankWhisper.isProbablyThePerson(signs, aim: aim, voice: voiceMarksForLostWords?(samples)) else { return false }
            // What was in doubt anyway was not compared with the person's whisper yet.
            return onlySecondHeard ? await !isSomebodyElses() : true
        }
        var checkedOtherVoice = false
        func holdAnotherVoice() async -> Bool {
            if (whose != nil || draftHold != nil || whisperOwnerState?.answer != nil || othersOnlyDetected),
               transformed == false, byLips == nil, !fromEyes {
                checkedOtherVoice = true
                if let holdReason = await evaluateHoldReason(
                    spoken: effectiveText,
                    acceptedFromCamera: false,
                    helper: finalHelper ?? helper,
                    whose: whose,
                    draftHold: draftHold,
                    draftRecorded: draftRecordedQuestion,
                    samples: allowedSamplesForHold,
                    rawSamples: bufferedSamples,
                    isVoiceLockActive: voiceLockActiveForHold,
                    isWhisperModeActive: whisperModeDetected,
                    othersOnlyDetected: othersOnlyDetected,
                    refused: lostWordsRefused,
                    whisperOwnerState: whisperOwnerState,
                    cleanerOwnerValid: cleaner?.isOwnerValid != false,
                    cachedAudioSummary: whisperOwnerAudioSummary,
                    in: scope
                ) {
                    isInUnasked = await goesInUnasked(effectiveText, despite: holdReason)
                    if isInUnasked { return true }
                    await leaveOut(holdReason)
                    return false
                }
            }
            return true
        }
        guard await holdAnotherVoice() else { return }

        /// Said to Ramble, but by whom isn't sure: it is written, and once it is, they hear why.
        var notSurelyForRamble: ForRamble?
        /// Whether the person spoke to Ramble itself, and the take has ended here. Asked once,
        /// when everybody has said who spoke. In any doubt it is a dictation like every other:
        /// where a part of the sentence may be missing, where only a camera vouches for the
        /// words, and where it isn't surely the person's voice.
        func wasForRamble() async -> Bool {
            // Where the lips had a say, one of the ears has to have heard the same request.
            let ears = lipSentence.map { englishEars + [$0.without ?? "", primary.text] } ?? [effectiveText]
            // Asked beforehand: Swift 6.1 allows no local variable in the right half of && and ||.
            // A mouth that said what an ear heard, too, takes nothing away from it.
            let byEyes = (usedCleanedReading && cleaning?.lips != nil) || helperRun != nil || byMouth && onlySecondHeard
            let isInDoubt = suppressedByVoiceLock || lockCouldNotCheck || othersOnlyDetected || heardNobody || byEyes
            guard primaryIntact, !isInDoubt, !isInUnasked, !transformed, byLips == nil, isOnlyTried?(session) != true,
                  let forRamble = isForRamble?(effectiveText, session),
                  ears.contains(where: { $0 == effectiveText || isForRamble?($0, session)?.what == forRamble.what }),
                  // The first reading heard more, or something else.
                  OtherVoice.wordCount(primary.text) <= OtherVoice.wordCount(effectiveText)
                      || isForRamble?(primary.text, session)?.what == forRamble.what else { return false }
            let samples = bufferedSamples ?? []
            let isTheirs = try? await withTranscriptionDeadline(.seconds(2)) { await forRamble.isByThePerson(samples) }
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return true
            }
            guard isTheirs == true else {
                notSurelyForRamble = forRamble
                return false
            }
            writing?.cancel()
            endEyes(for: session)
            endLips(for: session)
            endCleaner(for: session)
            // What the take was read with may change now: nobody reads it again.
            if !forRamble.carryOut() {
                // Something has to come first, like the lesson. The sentence stays in History.
                guard let archive = await archiveTake(
                    text: finalOutput.text, recording: recording, words: effectiveWords,
                    target: insertionTarget, wordsLeftOut: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck,
                    keepForRecoveryOnLoss: true, trackRetryFile: true, session: session
                ) else { return true }
                await end(session, saying: nil, audioNotSaved: archive == .textOnly)
            } else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
            }
            forRamble.whenOver()
            return true
        }
        // An answer can itself describe a spoken command.
        if insertionTarget?.takesWords == nil, await wasForRamble() { return }

        func insertTheWords() async {
            // While that wait lasts, a press begins the next take as in recognition,
            // and these words then wait for its key to come up.
            await handOverToTheNextTake(beforeWritingTo: insertionTarget, session: session)
            guard shouldContinue(session) else {
                await discard(recording.url, session: session)
                await finishWithoutInsertion(session: session)
                return
            }
            // Publishing the state can synchronously change the lock or end the take.
            state = .inserting
            presentOverlay(.inserting, elapsed: 0, session: session)

            var acceptedFromCamera = fromEyes
            var finalSpoken = effectiveText
            // Only to count what the camera changed, never to write it.
            let usedLips = helperRun == nil ? fromEyes : helperReadLips
            var withoutLips = usedLips ? withoutCamera?.output.text : nil
            // Decide after the last wait. A new take, a cancelled camera, a
            // change to Voice Lock, dictionary/command rules, the half-word guard,
            // or the deadline can still veto a ready answer.
            if let byLips, let lips = self.lips(for: session),
               !byLips.run.output.text.isEmpty,
               byLips.run.output.command == finalOutput.command,
               SecondEarSource.mayReplace(run, of: baseMarked, by: byLips.run),
               LipWordCountGuard.default.allows(
                   lipsText: byLips.run.output.text,
                   withoutLipsText: finalOutput.text
               ),
               recognized.usedSpeakerConditioning || !lips.source.isVoiceLockOn(),
               lips.coordinator.isCurrent(takeNumber: lips.number),
               lips.source.deadlineClock.now < byLips.due {
                withoutLips = withoutLips ?? finalOutput.text
                run = byLips.run
                finalOutput = run.output
                effectiveWords = byLips.words
                acceptedFromCamera = true
                note(.hadASay, aboutLipsOf: session)
            }
            endLips(for: session)
            // Asked beforehand: Swift 6.1 allows no local property in the right half of ||.
            let isWithoutFallback = audioFallback == nil
            var nextLanguage: LastLanguage?, spokenLanguage: SecondEar.Language?
            if !isInUnasked, shouldContinue(session), !isRunningTakeDeleted, !transformed || isWithoutFallback {
                let confirmedText = audioFallback?.output.text ?? finalOutput.text
                // Reading twice or recovering words rules out another reading, not
                // confirmation of the language for the next blank take.
                let confirming = isReadTwice || recoveredText != nil ? helper : finalHelper
                if let language = confirming?.language(of: confirmedText) {
                    spokenLanguage = language
                    nextLanguage = LastLanguage(language)
                    onConfirmedLanguage?(language)
                } else {
                    // A long non-English reply or another script is evidence
                    // even when that language has no installed reader.
                    if confirming?.readers[.english] != nil, !SecondEar.mayBeShortEnglish(confirmedText) {
                        nextLanguage = .another
                    }
                    if findsLostWords, let language = LostWords.dominantLanguage(of: effectiveWords) {
                        spokenLanguage = language
                    }
                }
            }
            // Even the language callback can turn the camera off or forget the mouth.
            if mouthWasForgotten() {
                acceptedFromCamera = false
                if transformed, await leavesOutTheInstruction() { return }
            }
            if let fallback = audioFallback {
                // Never paste the raw instruction in place of an edit.
                if transformed { return await failedEdit(CancellationError()) }
                guard !fallback.output.text.isEmpty else {
                    halfCleaner = nil
                    await endWordlessTake(
                        recording, samples: bufferedSamples, target: insertionTarget, session: session,
                        leftOutByLock: true, cleaner: cleaner
                    )
                    return
                }
                (run, finalOutput, effectiveWords, wordsLeftOut) = (fallback, fallback.output, plain.words, plain.leftOut)
                finalSpoken = plain.text
                acceptedFromCamera = false
                withoutLips = nil
                checkedOtherVoice = false
            }
            if (whose != nil || draftHold != nil || whisperOwnerState?.answer != nil || othersOnlyDetected),
               !checkedOtherVoice, transformed == false,
               let holdReason = await evaluateHoldReason(
                   spoken: finalSpoken,
                   acceptedFromCamera: acceptedFromCamera,
                   helper: finalHelper ?? helper,
                   whose: whose,
                   draftHold: draftHold,
                   draftRecorded: draftRecordedQuestion,
                   samples: allowedSamplesForHold,
                   rawSamples: bufferedSamples,
                   isVoiceLockActive: voiceLockActiveForHold,
                   isWhisperModeActive: whisperModeDetected,
                   othersOnlyDetected: othersOnlyDetected,
                   refused: lostWordsRefused,
                   whisperOwnerState: whisperOwnerState,
                   cleanerOwnerValid: cleaner?.isOwnerValid != false,
                   cachedAudioSummary: whisperOwnerAudioSummary,
                   in: scope
               ) {
                isInUnasked = await goesInUnasked(finalSpoken, despite: holdReason)
                if !isInUnasked {
                    await leaveOut(holdReason)
                    return
                }
            }
            // A silent paired reader is a reason to check, never a reason to drop text.
            // If the speaker check already held the sentence we never spend this wait.
            if let check = looked?.checkSilence, whose != nil, !transformed, finalOutput.command == nil,
               whisperOwnerOutcome(
                   whisperOwnerState, acceptedFromCamera: acceptedFromCamera,
                   isVoiceLockActive: voiceLockActiveForHold, cleanerOwnerValid: cleaner?.isOwnerValid != false,
                   draftHold: draftHold, scope: scope
               ) != .pasteFromClearest,
               !lockCouldNotCheck, provenAtFreeze, maySuppressEnglish(readers),
               cleaner?.isOwnerValid == true, otherVoiceWaits?() == true,
               let samples = bufferedSamples, door.allowsAll(of: samples.indices),
               let predicate = isEnglish ?? (finalHelper ?? helper)?.isEnglish,
               OtherVoice.mayHold(spoken: finalSpoken, isEnglish: predicate),
               OtherVoice.wordCount(finalSpoken) >= 8, OtherVoice.wordCount(finalOutput.text) >= 8,
               canHold(recording, session: session),
               await scope.inTime(upTo: .milliseconds(150), { await check() }) == true,
               !cameraOff, cleaner?.isOwnerValid == true, let current = secondEar?(), maySuppressEnglish(current),
               otherVoiceWaits?() == true, scope.remaining() > .zero, !Task.isCancelled {
                await leaveOut(.bystanderSuspect)
                return
            }
            // A camera cannot defeat another-speaker review. Choose only after the
            // last callback that can revoke consent or change the enrolled voice.
            if let rechecked, let check = looked?.offer?.check, !transformed, byLips == nil, !cameraOff,
               check.isCurrent(), check.allowed(), run == rechecked.original, finalOutput == rechecked.original.output,
               rechecked.review == (otherVoiceWaits?() == true), cleaner?.isOwnerValid == true,
               let current = secondEar?(), current.leadingEnglish?.followsVoices == true, maySuppressEnglish(current),
               shouldContinue(session), !isRunningTakeDeleted, scope.remaining() > .zero {
                withoutLips = withoutLips ?? finalOutput.text
                run = rechecked.improved
                finalOutput = run.output
                effectiveWords = []
                wordsLeftOut = true
            }
            if let whispered, !transformed, !acceptedFromCamera, byLips == nil, !cameraOff,
               whisperOffer?.allowed() == true,
               recovery == nil || otherVoiceWaits?() != true || whose != nil,
               run == whispered.audio, finalOutput == whispered.audio.output,
               cleaner?.isOwnerValid == true, let current = helper, current.whisperVoice != nil,
               current.leadingEnglish?.followsVoices == true, maySuppressEnglish(current),
               shouldContinue(session), !isRunningTakeDeleted, scope.remaining() > .zero {
                withoutLips = withoutLips ?? finalOutput.text
                run = whispered.withMouth
                finalOutput = run.output
            }
            // And so can the wait for the voice above.
            if acceptedFromCamera, mouthWasForgotten() {
                if transformed { if await leavesOutTheInstruction() { return } } else if !(await holdAnotherVoice()) { return }
            }
            // The last voice check can still turn the words into a guess.
            if isInUnasked {
                recording.disposition.markWords(.guess)
                run = Self.asAGuess(TextPipeline.Run(output: finalOutput, provenance: run.provenance), for: insertionTarget)
                finalOutput = run.output
            } else if shouldContinue(session), !isRunningTakeDeleted {
                if let spokenLanguage { previousTakeLanguage = spokenLanguage }
                if let nextLanguage {
                    expectsEnglish = nextLanguage == .english
                    onLastLanguage?(nextLanguage)
                }
            }
            let whispered = transformed ? nil : whisperLine(
                under: finalOutput.text, words: effectiveWords, of: scope, from: microphone, for: insertionTarget
            )
            let outcome = await insert(
                finalOutput,
                note: whispered?.line,
                provenance: run.provenance,
                recognizedAt: recognizedAt,
                microphoneStartup: microphoneStartup,
                microphone: microphone,
                phases: phases,
                target: insertionTarget,
                session: session
            )
            // Wait for a proven-readable whole WAV (or rebuild from owned RAM
            // samples) before handing over to History; discard only after History confirms.
            let wordsDidNotLand: Bool
            if case let .ended(notice?) = outcome {
                wordsDidNotLand = notice.wordsDidNotLand
            } else {
                wordsDidNotLand = false
            }
            if let whispered, !wordsDidNotLand, case .ended = outcome {
                whisperStreak.landed(isWhole: whispered.isWhole, at: monotonicNow(), on: microphone)
            }
            if !isInUnasked, recognized.usedSpeakerConditioning, !finalOutput.text.isEmpty,
               isCurrent(session), !isRunningTakeDeleted, let voiceReading {
                onConditionedTake?(voiceReading)
                // Whether anything was really left out. `wordsLeftOut` only says that
                // the recognizer may have, and is true for every such take.
                if primaryIntact, !suppressedByVoiceLock, !usedCleanedReading,
                   recording.microphone?.kind == .builtIn,
                   voiceReading.isVerifiedSoloOwner {
                    if let enroller = recording.quietThreeMicDirection,
                       let onQuietBuiltInThreeMicTake {
                        handedOffQuietDirection = true
                        onQuietBuiltInThreeMicTake(enroller)
                    }
                    if await handOffQuietWhisperOwnerPlaceIfEligible(
                        recording: recording,
                        bufferedSamples: bufferedSamples,
                        usedSpeakerConditioning: recognized.usedSpeakerConditioning,
                        hasText: !finalOutput.text.isEmpty,
                        primaryIntact: primaryIntact,
                        suppressedByVoiceLock: suppressedByVoiceLock,
                        usedCleanedReading: usedCleanedReading,
                        isVerifiedSoloOwner: voiceReading.isVerifiedSoloOwner,
                        whisperModeDetected: whisperModeDetected,
                        cachedAudioSummary: whisperOwnerAudioSummary,
                        whisperOwnerState: whisperOwnerState,
                        helper: finalHelper ?? helper,
                        scope: scope,
                        refused: refused
                    ) {
                        handedOffWhisperOwnerPlace = true
                    }
                }
            }
            guard let archive = await archiveTake(
                text: finalOutput.text, recording: recording, words: effectiveWords,
                target: insertionTarget, wordsLeftOut: wordsLeftOut, lockCouldNotCheck: lockCouldNotCheck,
                keepForRecoveryOnLoss: wordsDidNotLand, trackRetryFile: true, session: session,
                // What only the lips vouched for teaches nobody's lips.
                lockTookWords: isInUnasked || filterTookWords || wordsLeftOut && !recognized.usedSpeakerConditioning
            ) else { return }
            // An instruction that changed a text is no dictation.
            if !transformed, !finalOutput.text.isEmpty, !isRunningTakeDeleted,
               !isInUnasked || isOnlyTried?(session) == true {
                onTakeSigns?(TakeSigns(
                    session: session, text: finalOutput.text, withLips: lipSentence?.with,
                    withoutLips: lipSentence.map(\.without) ?? withoutLips,
                    sawLips: !cameraOff && (readerAgreed || lipsText != nil || cameraAnswer?.eyes != nil || withoutLips != nil || lipSentence != nil),
                    isWhispered: whisperModeDetected,
                    samples: bufferedSamples ?? []
                ))
            }
            guard case let .ended(notice) = outcome else { return }
            // The only place where a mouth is learned. The words are in for the voice alone, so
            // the lips that said just these are the person's. Where only the mouth spared the
            // click, it can't vouch for itself.
            if let aboutMouth, aboutMouth.isJudged || !acceptedFromCamera, !isInUnasked, !transformed, !cameraOff,
               !wordsDidNotLand, shouldContinue(session), !isRunningTakeDeleted,
               let proof = aboutMouth.evidence.proof(typed: finalOutput.text) {
                if aboutMouth.clearsMissesOnly { aboutMouth.mouth.clearMisses() }
                else { aboutMouth.mouth.accept(proof) }
            }
            // Publish waiting words right before the final notice so a Delete all
            // crossing the archive wait cannot suppress the memory-only block.
            if let text = notice?.recoverableText {
                pendingRecovery = RecoveredDictation(text: text)
            }
            // A press that only ended the wait for a paste nobody read is no take.
            if notice?.insertionFailure == .pasteNotRead, !holdsInsertion(for: session),
               let last = nextTakes.last, case .taken = last.microphone {
                forgetNextTake(at: nextTakes.count - 1)
            }
            let finalNotice = await end(
                session, saying: notice, audioNotSaved: archive == .textOnly,
                lostAudio: notice == nil && !transformed ? recording.lostAudio : nil,
                offer: isInUnasked ? takeBackOffer(session, from: insertionTarget) : nil
            )
            if !isInUnasked, state == .idle, nextTakes.isEmpty, !wasDeleted(session),
               let bufferedSamples, !bufferedSamples.isEmpty {
                onTakeFinishedAudio?(session, bufferedSamples, finalNotice)
            }
            if state == .idle, finalNotice == nil { notSurelyForRamble?.whenNotSure() }
            let textLanded = notice?.wordsDidNotLand != true
            if textLanded, !isInUnasked,
               state == .idle,
               nextTakes.isEmpty,
               // The engine's last run would be of another sound, and the words may
               // be the lips' own.
               camera?.isOff != true, !cleanerTouchedRecognizer, helperRun == nil,
               let onTakeLandedForLearning,
               mayLearnLips(from: session),
               let eyesLearningCapture,
               let bufferedSamples, !bufferedSamples.isEmpty {
                onTakeLandedForLearning(TakeLearningPayload(
                    sessionID: session,
                    engineRun: recognized.engineRun,
                    isSingleSegment: streamedSegmentCount == 0,
                    usedSpeakerConditioning: recognized.usedSpeakerConditioning,
                    samples: bufferedSamples,
                    sampleRate: Self.sampleRate,
                    words: recognized.words,
                    eyesCapture: eyesLearningCapture
                ))
            }
        }
        await insertTheWords()
    }

    public static func isRevision(_ text: String, of instruction: String) -> Bool {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.trimmingCharacters(in: edges).caseInsensitiveCompare(instruction.trimmingCharacters(in: edges)) != .orderedSame
    }

    /// Deleting a stopped take can retire a hold, never turn it into a paste.
    private func canHold(_ recording: CapturedRecording, session: DictationSessionID) -> Bool {
        shouldContinue(session) && !isRunningTakeDeleted && recording.disposition.state != .deleteRequested
    }

    private func evaluateHoldReason(
        spoken: String,
        acceptedFromCamera: Bool,
        helper: SecondEarSource?,
        whose: OtherVoice.Question?,
        draftHold: DraftHoldSource?,
        draftRecorded: OtherVoice.Question?,
        samples: [Float]?,
        rawSamples: [Float]?,
        isVoiceLockActive: Bool,
        isWhisperModeActive: Bool,
        othersOnlyDetected: Bool,
        refused: RefusedSound,
        whisperOwnerState: WhisperOwnerTakeState? = nil,
        cleanerOwnerValid: Bool = true,
        cachedAudioSummary: DraftHoldAudioSummary? = nil,
        in scope: TakeScope
    ) async -> DraftHoldReason? {
        guard isReadFromTheScreen?(scope.id) != true else { return nil }
        switch whisperOwnerOutcome(
            whisperOwnerState,
            acceptedFromCamera: acceptedFromCamera,
            isVoiceLockActive: isVoiceLockActive,
            cleanerOwnerValid: cleanerOwnerValid,
            draftHold: draftHold,
            scope: scope
        ) {
        case .pasteFromClearest:
            // The judge can be wrong. A sentence that stays out goes in for its yes only
            // where words were heard in the sound it calls the person's, and those are the text then.
            return whisperOwnerState?.heardNobody == true
                || (othersOnlyDetected && whisperOwnerState?.usedClearest != true) ? .unverifiedWhisper : nil
        case .holdUnverifiedWhisper:
            return .unverifiedWhisper
        case .today:
            // Forgetting the voice meanwhile releases neither the words of the judge's
            // sound nor those that already stay out.
            if whisperOwnerState?.usedClearest == true || (othersOnlyDetected && draftHold == nil),
               !acceptedFromCamera { return .unverifiedWhisper }
        }
        if let draftHold {
            guard isVoiceLockActive else { return nil }
            let audioSummary = cachedAudioSummary ?? Self.audioSummaryForWhisper(samples: samples, draftHold: draftHold)
            var whisperActive = isWhisperModeActive
            if !whisperActive, let rawSamples, !rawSamples.isEmpty, let helper, helper.whisperVoice != nil {
                whisperActive = await Self.isWhispered(rawSamples, by: helper, refused: refused, forReview: true)
            }
            let isWhisper = whisperActive || (audioSummary?.isWhisperAudio == true)
            let recordedLikeness: Float?
            if let whose {
                recordedLikeness = await whose.answer(in: scope)
            } else if let draftRecorded {
                recordedLikeness = await draftRecorded.answer(in: scope)
            } else {
                recordedLikeness = nil
            }
            let spokenLikeness: Float?
            if isWhisper, !acceptedFromCamera {
                if let askSpoken = draftHold.spokenLikeness, let samples, !samples.isEmpty {
                    let question = OtherVoice.Question { await askSpoken(samples) }
                    spokenLikeness = await question.answer(in: scope)
                } else if !whisperActive {
                    spokenLikeness = recordedLikeness
                } else {
                    spokenLikeness = nil
                }
            } else {
                spokenLikeness = nil
            }
            let takeLoudness = audioSummary?.rmsDBFS ?? samples.flatMap(DraftHoldRule.rmsDBFS(of:))
            let decision = DraftHoldRule.decide(
                DraftHoldInput(
                    spokenText: spoken,
                    isConfirmedSilence: false,
                    isVoiceLockActive: isVoiceLockActive,
                    acceptedFromCamera: acceptedFromCamera,
                    isWhisperModeActive: whisperActive,
                    isWhisperAudio: audioSummary?.isWhisperAudio == true,
                    othersOnlyDetected: othersOnlyDetected,
                    recordedLikeness: recordedLikeness,
                    cleanedLikeness: nil,
                    spokenLikeness: spokenLikeness,
                    voicedSeconds: audioSummary?.voicedSeconds,
                    microphoneChanged: draftHold.microphoneChanged,
                    usualVoiceProvenOnActiveMic: draftHold.usualVoiceProvenOnActiveMic,
                    ownLoudnessDBFS: draftHold.ownLoudnessDBFS,
                    takeLoudnessDBFS: takeLoudness
                ),
                config: draftHold.config
            )
            return decision.holdReason
        }
        guard let whose,
              let predicate = isEnglish ?? helper?.isEnglish,
              OtherVoice.mayHold(spoken: spoken, acceptedFromCamera: acceptedFromCamera, isEnglish: predicate)
        else { return nil }
        let likeness = await whose.answer(in: scope)
        return OtherVoice.decide(
            spoken: spoken,
            likeness: likeness,
            acceptedFromCamera: acceptedFromCamera,
            isEnglish: predicate
        ) == .hold ? .bystanderSuspect : nil
    }

    private enum ArchiveResult { case notKept, textOnly, complete }

    /// Resolve whole audio while `recording` (and its samples) stay owned,
    /// hand over to History, then dispose. Returns nil on cancellation.
    private func archiveTake(
        text: String, recording: CapturedRecording, words: [ASRResult.Word],
        target: TargetApplication?, wordsLeftOut: Bool, lockCouldNotCheck: Bool,
        keepForRecoveryOnLoss: Bool, trackRetryFile: Bool, session: DictationSessionID,
        isOtherVoice: Bool = false, holdReason: DraftHoldReason? = nil, lockTookWords: Bool? = nil
    ) async -> ArchiveResult? {
        let microphone = currentTake?.microphone
        // With History off, what was left out stays like every take without words: its sound, until Ramble quits.
        let historyOff = historyEndsWithApp?() == true, onlySound = isOtherVoice && historyOff
        let wantsHistory = (onFinishedTake != nil || onTakeFinished != nil) && !isRunningTakeDeleted && (!historyOff || onlySound)
        let source: (url: URL, rebuiltFromPCM: Bool)? = wantsHistory
            ? (try? await recoverySourceURL(for: recording))
            : nil
        guard shouldContinue(session), recording.disposition.state != .deleteRequested,
              !isOtherVoice || canHold(recording, session: session) else {
            recording.disposition.requestDelete()
            await finishWithoutInsertion(session: session)
            return nil
        }
        let kept = withExtendedLifetime(recording) {
            handOverFinishedTake(FinishedTake(
                session: session,
                text: onlySound ? "" : text,
                audio: isRunningTakeDeleted ? recording.url : (source?.url ?? recording.url),
                hasWholeAudio: !wantsHistory || isRunningTakeDeleted || source != nil,
                target: target,
                leftOutByLock: wordsLeftOut,
                lockTookWords: lockTookWords,
                lockCouldNotCheck: lockCouldNotCheck,
                voiceWasRefused: onlySound && holdReason != .onlyLips,
                microphone: microphone,
                words: onlySound ? [] : words.map { WordTimestamp(text: $0.text, start: $0.start, end: $0.end) },
                duration: recording.duration,
                isLate: false,
                isOtherVoice: isOtherVoice,
                holdReason: holdReason,
                sound: sound(of: recording, for: session)
            ))
        }
        let deletedBeforeCleanup = recording.disposition.state == .deleteRequested
        let cleanedUpMissingAudio: Bool
        pendingRecoveryFile = nil
        if keepForRecoveryOnLoss, historyLost(kept) || onlySound && kept != true && !isRunningTakeDeleted {
            if trackRetryFile { pendingRecoveryFile = recording.disposition }
            leaveForRecovery(recording, rebuiltFromPCM: source?.rebuiltFromPCM == true, session: session)
            cleanedUpMissingAudio = false
        } else if wantsHistory, source == nil {
            // A rebuild can publish under a new name after the deadline.
            recording.disposition.requestDelete()
            cleanedUpMissingAudio = !deletedBeforeCleanup
        } else if let source, source.rebuiltFromPCM {
            disposer.submit([source.url, recording.url])
            cleanedUpMissingAudio = false
        } else {
            await discard(recording.url, session: session)
            cleanedUpMissingAudio = false
        }
        if isOtherVoice,
           !(shouldContinue(session) && !isRunningTakeDeleted
             && (cleanedUpMissingAudio || recording.disposition.state != .deleteRequested)) {
            recording.disposition.requestDelete()
            await finishWithoutInsertion(session: session)
            return nil
        }
        guard wantsHistory, !isRunningTakeDeleted, kept == true else { return .notKept }
        return source == nil ? .textOnly : .complete
    }

    /// Whether History should have kept a take and could not, as on a full
    /// disk. With History off the person asked for nothing to stay.
    private func historyLost(_ kept: Bool?) -> Bool {
        kept == false && !isRunningTakeDeleted && historyEndsWithApp?() != true
    }

    /// The words reached nobody, so the sound is all there is: it stays where
    /// automatic recovery looks. When a complete copy was already rebuilt from
    /// memory, the shorter original file goes once retry tracking settles.
    private func leaveForRecovery(
        _ recording: CapturedRecording, rebuiltFromPCM: Bool, session: DictationSessionID
    ) {
        leftForRecovery.append(recording.disposition)
        recordingRecovery.followRetry(recording.disposition)
        onTakeLeftForRecovery?(session, recording.disposition)
        if rebuiltFromPCM { disposer.submit(recording.url) }
    }

    // The capture ID still identifies the take after cleanup has made us idle.
    // The offset worker also checks this cutoff before writing, off the main actor.
    private let lipLearningErasedThrough = MeasurementBox<DictationSessionID>()

    public func invalidateLipLearning() {
        if let lastAdmission { lipLearningErasedThrough.set(lastAdmission) }
    }

    public nonisolated func mayLearnLips(from session: DictationSessionID) -> Bool {
        lipLearningErasedThrough.get().map { session > $0 } ?? true
    }

    /// Everything said so far was deleted, and that means the sound that waits
    /// for automatic recovery too: it must not come back.
    public func deleteTakesLeftForRecovery(onSweep: @escaping @MainActor (Bool) -> Void = { _ in }) {
        discardWhisperOwnerAudio()
        invalidateLipLearning()
        pendingEditInstruction = nil
        pendingRecovery = nil
        pendingRecoveryFile = nil
        if let last = nextTakes.last(where: { !$0.isOpen }) {
            deletedThrough = last.session
        } else if state == .transcribing || state == .inserting || deferredStopRequested {
            deletedThrough = currentSession
        }
        if historyEndsWithApp?() == true {
            currentDisposition?.disableFailedCopies()
            for take in nextTakes { take.disposition.disableFailedCopies() }
        }
        let pendingForSweep = Array(pendingFiles.values)
        for (session, file) in pendingFiles {
            file.requestDelete()
            activeRecoveryTickets[session]?.requestDelete()
        }
        for take in leftForRecovery { take.requestDelete() }
        leftForRecovery = []

        // A previous process has no disposition here. Let the store finish
        // any move in progress before looking in both folders. The controller
        // still needs its own stopped takes until recognition finishes.
        let before = Date()
        let active = [currentDisposition].compactMap { $0 } + nextTakes.map(\.disposition)
        let stopped = (isRunningTakeDeleted ? [currentDisposition].compactMap { $0 } : [])
            + nextTakes.filter { !$0.isOpen }.map(\.disposition)
        for take in stopped { _ = take.markDeletedAfterWork() }
        let toMark = stopped + pendingForSweep
        recoveryErase?.cancel()
        firstRecoverySweep = UUID()
        recoveryErase = Task { [weak self, recordingRecovery] in
            var marked: Set<URL> = []
            // Retrying must never broaden the original deletion to a newer take.
            while !Task.isCancelled {
                // The words of a stopped take still land, so its sound stays until
                // then. Without a mark on the disk a crash would bring it back.
                let waiting = toMark.flatMap(\.registeredPaths).filter { !marked.contains($0) }
                let isMarked = await recordingRecovery.markDeleted(waiting)
                if isMarked { marked.formUnion(waiting) }
                let excluded = Set(active.filter { $0.state != .deleteRequested }.flatMap(\.registeredPaths))
                let isSwept = await recordingRecovery.deleteWaiting(before: before, excluding: excluded)
                let empty = isMarked && isSwept
                guard !Task.isCancelled, self != nil else { return }
                self?.firstRecoverySweep = nil
                if empty { self?.recoveryErase = nil }
                onSweep(empty)
                if empty { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var firstRecoverySweep: UUID?
    private var recoveryErase: Task<Void, Never>?
    public var isDeletingRecovery: Bool { recoveryErase != nil }
    public var hasTakesLeftForRecovery: Bool { !leftForRecovery.isEmpty }

    /// The end of a take that produced text, once its owner has kept it: one
    /// notice, with whatever the owner adds to it, then cleanup.
    @discardableResult
    private func end(
        _ session: DictationSessionID, saying notice: DictationNotice?, audioNotSaved: Bool = false,
        lostAudio: Duration? = nil, offer: TakeBackOffer? = nil
    ) async -> DictationNotice? {
        let notice = notice ?? currentTake?.earlyStopNotice
        currentTake?.earlyStopNotice = nil
        let amended: DictationNotice?
        if let amendTakeNotice {
            amended = amendTakeNotice(notice)
        } else if audioNotSaved {
            amended = Self.withAudioNotSaved(notice)
        } else {
            amended = notice
        }
        let said = amended ?? DictationNotice.microphoneGap(lostAudio)
        if let said { await report(said, session: session) }
        await cleanup(session: session, offer: said == nil ? offer : nil)
        return said
    }

    /// The words are what somebody wanted, so a missing sound is nothing to tell them. The journal hears of it.
    private static func withAudioNotSaved(_ notice: DictationNotice?) -> DictationNotice? {
        guard var notice, notice.recoverableText == nil, notice.reason == nil else { return notice }
        notice.reason = .storage
        return notice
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

    private func withInsertionDeadline<T: Sendable>(
        _ deadline: Duration, for session: DictationSessionID,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard !holdsInsertion(for: session) else { throw TextInsertionError.pasteNotRead }
        let tasks = DeadlineTasks()
        insertionTasks = tasks
        defer { if insertionTasks === tasks { insertionTasks = nil } }
        do {
            return try await withTranscriptionDeadline(deadline, tasks: tasks, sleep: {
                try await Task.sleep(for: deadline)
            }, operation: operation)
        } catch is CancellationError where holdsInsertion(for: session) {
            throw TextInsertionError.pasteNotRead
        }
    }

    /// The line for the words that go in now, and whether the whole take was whispered.
    /// Nil where the app gets none, or where nobody knows yet how the take was said.
    private func whisperLine(
        under text: String, words: [ASRResult.Word], of take: TakeScope, from microphone: TakeMicrophone?,
        for target: TargetApplication?
    ) -> (line: String?, isWhole: Bool)? {
        guard let whisperNotes, whisperNotes.isWanted(target), let sound = take.whispers?.currentValue ?? nil else { return nil }
        let note = WhisperNote(text: text, words: words, sound: sound)
        let isWhole = note?.isWhole ?? sound.isWhole
        guard let note, !isWhole || !whisperStreak.isInOne(at: monotonicNow(), on: microphone) else { return (nil, isWhole) }
        return (whisperNotes.line(note, text), isWhole)
    }

    /// `note` goes in under the words, and nowhere else: not into what waits for the
    /// person, not into what is counted, kept or learned from.
    private func insert(
        _ output: TextPipeline.Output,
        note: String? = nil,
        provenance: PipelineProvenance,
        recognizedAt: ContinuousClock.Instant,
        microphoneStartup: Duration?,
        microphone: TakeMicrophone?,
        phases: DictationPhaseBreakdown?,
        target: TargetApplication?,
        session: DictationSessionID
    ) async -> InsertionOutcome {
        // Last point where cancellation is still possible. Then the event goes into
        // someone else's application and does not respond.
        guard shouldContinue(session) else {
            await finishWithoutInsertion(session: session)
            return .abandoned
        }

        let marks: InsertionMarks
        do {
            let inserter = inserter
            let written = note.map { WhisperNote.text(output.text, with: $0, in: target) } ?? output.text
            let deadline = insertionDeadline + inserter.extraTime(for: written, into: target)
            marks = try await withInsertionDeadline(deadline, for: session) {
                guard let takesWords = target?.takesWords else {
                    return try await inserter.insertReportingMarks(written, into: target)
                }
                try await takesWords(output.text)
                return InsertionMarks()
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
        lastWordsWentInAt = marks.pasteDispatchedAt ?? .now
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
        // when the user never released the modifier. A note is read before it is sent.
        if output.command == .pressReturn, note == nil, target?.takesWords == nil {
            do {
                let inserter = inserter
                try await withInsertionDeadline(returnDeadline, for: session) {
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
    /// irreversible boundary before the watchdog fired. Whoever is told to
    /// paste has the words twice then, so they look first.
    private func insertionTimeoutNotice(text: String) -> DictationNotice {
        return DictationNotice(
            kind: .warning,
            topic: .mayBeThere,
            message: L10n.tr("If your words aren’t there, press ⌘V."),
            recoverableText: text,
            wordsDidNotLand: true
        )
    }

    /// The text was inserted, but pressing Return failed.
    ///
    /// The general denial thread would lie twice here: it would say “the text is not
    /// inserted" when it is in place, and would save a second copy of the dictated
    /// to disk. The person looks at the text and presses Return, so only the journal hears of it.
    private func returnFailureNotice() -> DictationNotice {
        DictationNotice(kind: .warning, topic: .returnNotPressed)
    }

    /// The text was recognized, but it was not possible to insert it - we save it so that it does not disappear.
    /// Why it failed goes along for the card (`WaitingWords`), which offers what works now.
    private func insertionFailureNotice(_ error: Error, text: String) -> DictationNotice {
        return DictationNotice(
            kind: .warning,
            topic: .notPasted,
            message: L10n.tr("Not pasted."),
            recoverableText: text,
            wordsDidNotLand: true,
            reason: (error as? TextInsertionError)?.failureReason ?? .pasteFailed,
            insertionFailure: error as? TextInsertionError
        )
    }

    // MARK: - Pause

    /// The microphone can be ahead of the recognizer. An opening or stopped take
    /// must never pause the one that still owns the input.
    public var queuedHandsFreeMicrophone: (session: DictationSessionID, since: Date)? {
        guard let take = nextTakes.last, take.isHandsFree, take.isOpen,
              take.session == microphoneOwner, case let .open(_, since) = take.microphone else { return nil }
        return (take.session, since)
    }

    /// Keep what is said from now on out of the take, or let it in again.
    /// `false` when nothing is being recorded or the microphone cannot pause.
    public func setPaused(_ paused: Bool) -> Bool {
        let queued = queuedHandsFreeMicrophone != nil
        guard queued || (state == .listening && microphoneOwner == currentSession && !deferredStopRequested) else {
            return false
        }
        let sampleBeforePause = capture.recordedSampleCount
        let isDone = capture.setPaused(paused)
        guard isDone else { return false }
        // The sound leaves the pause out and the camera's clock doesn't, so nobody
        // could say any more which picture belongs to which word on the legacy path.
        if queued, let index = nextTakes.indices.last {
            if paused {
                nextTakes[index].lips?.end()
                nextTakes[index].lips = nil
            }
            nextTakes[index].eyes?.notePause(paused, at: sampleBeforePause, seam: capture.pauseSeamSamples)
        } else {
            if paused { endLips() }
            eyes?.notePause(paused, at: sampleBeforePause, seam: capture.pauseSeamSamples)
        }
        return true
    }

    /// The person moved the pointer onto or off the small dictation window.
    public func setLiveWordsPointed(_ pointed: Bool) {
        activeLiveWords?.setPointed(pointed)
    }

    /// "Show words while I talk" changed while a take is running.
    public func setLiveWordsAlwaysShows(_ alwaysShows: Bool) {
        if state == .preparing || state == .listening {
            liveWords?.setAlwaysShows(alwaysShows)
        }
        for take in nextTakes where take.isOpen {
            take.live?.setAlwaysShows(alwaysShows)
        }
    }

    /// What hides live words ("Only me" or "Hide the text") changed mid-take.
    public func setLiveWordsCover(_ cover: LivePreviewCover?) {
        if state == .preparing || state == .listening {
            liveWords?.setCover(cover)
        }
        for take in nextTakes where take.isOpen {
            take.live?.setCover(cover)
        }
    }

    private var activeLiveWords: LiveWords? {
        if let next = nextTakes.last, next.isOpen { return next.live }
        guard state == .preparing || state == .listening else { return nil }
        return liveWords
    }

    /// Whose words are written has changed. What was read ahead in every take that isn't written
    /// yet was read the old way: a colleague's words would stay in it, or be missing. The words
    /// that show while one speaks are everybody's, so they end with it.
    public func audienceChanged() {
        if state == .preparing || state == .listening {
            streamedSegments?.cancel()
            streamedSegments = nil
            earlyReadings?.cancel()
            endLiveWords()
            onLivePreviewChange?(nil)
        }
        for index in nextTakes.indices {
            nextTakes[index].stream?.cancel()
            nextTakes[index].stream = nil
            nextTakes[index].words = nil
            nextTakes[index].early?.cancel()
            nextTakes[index].live?.stop()
            nextTakes[index].live = nil
        }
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
        guard DictationStopPolicy.canCancel(state: state), let session = currentSession else { return }
        cancelCurrentSession(session)
    }

    /// Cancels a specific session even while another take is queued behind it
    /// or insertion is already in flight, e.g. when its owning History entry is deleted.
    public func cancel(session: DictationSessionID) {
        if let index = nextTakes.firstIndex(where: { $0.session == session }) {
            cancelNextTake(at: index)
            return
        }
        guard isCurrent(session), state != .idle else { return }
        if state == .inserting { inserter.endTheReadWait() }
        cancelCurrentSession(session)
    }

    private func cancelCurrentSession(_ session: DictationSessionID) {
        _ = capture.callOffStart(of: session)
        discardWhisperOwnerAudio(for: session)
        streamedSegments?.cancel()
        earlyReadings?.cancel()
        endLips(for: session)
        endEyes(for: session)
        endCleaner(for: session)
        endLiveWords()
        onLivePreviewChange?(nil)

        // The order is important: first the flag, then cancel the task. Canceling a task does not
        // interrupts an already ongoing wait, and the flag is checked after each of them.
        cancellationRequested = true
        currentTake?.cancel()
        currentDisposition?.requestDelete()
        activeRecoveryTickets[session]?.requestDelete()
        finalizationTask?.cancel()
        letTheWordsLand()

        if awakeSession == session { dismissOverlay(session: session) }
        stopHearing(session)
        let recordingURL = activeRecordingURL
        // Never abort capture once a queued take has taken over the microphone.
        if microphoneOwner == nil || microphoneOwner == session {
            let capture = capture
            Task.detached(priority: .userInitiated) {
                await capture.abortRecording(session: session, expectedURL: recordingURL)
            }
        }
        if let recordingURL, microphoneOwner != session {
            disposer.submit(recordingURL)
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
    public func interrupt(reason message: String, topic: NoticeTopic = .microphoneStopped) {
        guard let session = currentSession else { return }
        interrupt(session: session, reason: message, topic: topic)
    }

    /// Token-scoped live failure delivery. Validation happens at the final
    /// MainActor mutation point, after every observer/queue hop.
    public func interrupt(
        session: DictationSessionID, reason message: String, topic: NoticeTopic = .microphoneStopped
    ) {
        if loseNextTake(session, to: .interrupt(message, topic)) { return }
        guard isCurrent(session) else { return }
        guard state == .preparing || state == .listening else { return }
        guard finalizationTask == nil else { return }

        cancellationRequested = true
        endLips()
        endEyes()
        endCleaner(for: session)
        leaveFailedCaptureForRecovery(session)
        markStopRequested()
        // Nobody closed its file, so only the next start can say what is in it.
        let notice = state == .listening && topic == .microphoneStopped
            ? Self.notice(topic, message, .perhaps, reason: .captureInterrupted)
            : DictationNotice(kind: .failure, topic: topic, message: message, reason: .captureInterrupted)
        containRecording(session, url: activeRecordingURL)
        let task = Task { [weak self] in
            guard let self else { return }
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
    public func preserveActiveRecording(
        session: DictationSessionID, reason message: String, topic: NoticeTopic = .microphoneStopped
    ) {
        if loseNextTake(session, to: .preserve(message, topic)) { return }
        guard isCurrent(session) else { return }
        preserveActiveRecording(reason: message, topic: topic)
    }

    /// System permission or device disappeared while recording.
    /// Close the WAV and save it for an explicit Retry/Delete without trying
    /// recognize or insert into an already untrusted system state.
    public func preserveActiveRecording(reason message: String, topic: NoticeTopic = .microphoneStopped) {
        guard state == .preparing || state == .listening else { return }
        if state == .preparing {
            guard finalizationTask == nil, let session = currentSession else { return }
            cancellationRequested = true
            endLips()
            endEyes()
            endCleaner(for: session)
            leaveFailedCaptureForRecovery(session)
            markStopRequested()
            let notice = DictationNotice(kind: .failure, topic: topic, message: message, reason: .recordingInterrupted)
            containRecording(session, url: activeRecordingURL)
            let task = Task { [weak self] in
                guard let self else { return }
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
        endLips(for: session)
        endEyes(for: session)
        endCleaner(for: session)
        currentDisposition?.keepInBackground()
        markStopRequested()
        let recordingURL = activeRecordingURL
        let task = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else {
                await self.cleanup(session: session)
                return
            }
            let recording: CapturedRecording?
            do {
                guard let expectedURL = recordingURL else {
                    throw AudioCaptureError.notRecording
                }
                recording = try await self.freezeCapture(
                    session: session,
                    expectedURL: expectedURL
                )
            } catch {
                recording = nil
                self.leaveFailedCaptureForRecovery(session)
                self.containRecording(session, url: recordingURL)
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

            if let recording,
               !DictationDurationPolicy.isWorthTranscribing(duration: recording.duration) {
                await self.endWordlessTake(
                    recording, samples: recording.samples, target: self.targetApplication, session: session,
                    interruption: DictationNotice(
                        kind: .failure, topic: topic, message: message, reason: .recordingInterrupted
                    )
                )
                return
            }
            let say = { @MainActor in Self.notice(topic, message, $0, reason: .recordingInterrupted) }
            var sound: SoundPlace? = .lost
            if let recording {
                sound = await self.preserveWithinForegroundGrace(recording, session: session, say: say)
                guard !Task.isCancelled else {
                    await self.discard(sound?.url ?? recording.url, session: session)
                    await self.cleanup(session: session)
                    return
                }
            }
            if let sound { await self.report(say(sound), session: session) }
            await self.cleanup(session: session)
        }
        finalizationTask = task
        state = .transcribing
    }

    // MARK: - Completion

    /// Only where a second one that leads follows the take: Voice 5.1 alone hears more
    /// digits wrong in pieces than in the whole take.
    private func streamsUnbroken(_ take: TakeScope, followedBy early: EarlyReadings<String>?) -> Bool {
        streamsUnbrokenTakes && (take.expectsEnglish ? streamsUnbrokenEnglishTakes && early?.english != nil : early?.leading != nil)
    }

    private static func streamsFrom(_ take: TakeScope) -> Int {
        take.expectsEnglish ? OverlappedStreamPolicy.beginsInEnglish : OverlappedStreamPolicy.begins
    }

    /// Is the session for which the wait began still ongoing?
    private func isCurrent(_ session: DictationSessionID) -> Bool { session == currentSession }

    /// Bytes of a text that is cleaned beside the main thread: about two minutes
    /// of talk.
    private static let longText = 2_000

    private func shouldContinue(_ session: DictationSessionID) -> Bool {
        guard isCurrent(session), currentTake?.isAlive == true else { return false }
        return DictationFinalizationPolicy.shouldContinue(
            state: state,
            cancellationRequested: cancellationRequested,
            taskCancelled: Task.isCancelled
        )
    }

    private func fail(session: DictationSessionID, _ sound: SoundPlace = .lost) async {
        // There is no reason to show the failure of a canceled session: the person has already closed it, but
        // the message would fall on top of the one that is going now.
        guard isCurrent(session), !cancellationRequested else { return }

        await report(Self.microphoneStopped(sound, reason: .captureFailed), session: session)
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
    private func cleanup(session: DictationSessionID, offer: TakeBackOffer? = nil) async {
        guard isCurrent(session) else { return }
        // A quiet ending may have had neither text nor a notice of its own.
        if let notice = currentTake?.earlyStopNotice, !cancellationRequested {
            await report(notice, session: session)
            guard isCurrent(session) else { return }
        }
        streamedSegments?.cancel()
        streamedSegments = nil
        earlyReadings?.cancel()
        earlyReadings = nil
        endLips(for: session)
        filmOfNoWords?.end()
        filmOfNoWords = nil
        endEyes(for: session)
        endCleaner(for: session)
        takeFollower?.forget()
        takeFollower = nil
        endLiveWords()
        onLivePreviewChange?(nil)
        transformBeforeInsert = nil

        // Issue the terminal HUD command while N is still current, then make
        // its identity terminal before publishing any externally observable
        // idle state. An idle observer is allowed to start N+1 synchronously.
        dismissOverlay(session: session, offer: offer)
        // User cancellation already changed both dispositions synchronously in
        // `cancel()`. Technical containment also sets `cancellationRequested`
        // to stop recognition, but it must keep the raw take; never infer file
        // deletion from this transient control-flow flag.
        if pendingFiles[session] == nil { activeRecoveryTickets[session] = nil }
        cancelMicrophoneStartWatchdog()
        beganAt = nil
        currentTake?.cancel()
        currentTake = nil
        currentDisposition = nil
        finalizationTask = nil
        deferredStopRequested = false
        cancellationRequested = false
        isHandsFree = false
        if !isNextTakeOpen { isHandsFreeActive = false }
        targetApplication = nil
        recordingStartedAt = nil
        activeRecordingURL = nil
        // The release mark is reset along with the rest of the session state.
        // Otherwise, t0 of the canceled dictation would flow into the next one, and it would report
        // would be about time, including someone else's waiting.
        stopRequestedAt = nil
        stopSLORequestedAt = nil
        releasedAt = nil
        recordingAhead = nil
        recordingEndedAt = nil
        queuedPress = nil
        keyHold = nil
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
        // The person goes on. Whatever Eyes second reading could still add to the
        // last take isn't worth making the next one wait: it keeps today's text.
        // So do words spoken aloud, whose lips end as soon as the next camera opens.
        // A whisper goes on being read, because its lips may be all there is to it,
        // and nobody waits for it before the next key comes up.
        endEyes()
        let take = NextTake(
            take: TakeScope(expectsEnglish: expectsEnglish, clock: takeClock),
            disposition: RecordingDisposition(dispose: { [disposer] in disposer.submit($0) }),
            beganAt: .now,
            pressedAt: monotonicNow(),
            target: target,
            isHandsFree: handsFree
        )
        lastAdmission = take.session
        nextTakes.append(take)
        isHandsFreeActive = handsFree
        guard state == .inserting else {
            openNextMicrophone()
            tellPanel(.preparing, elapsed: 0, session: take.session)
            return
        }
        // The press may have been about the paste: then its wait ends now, and
        // no microphone opens for it. Otherwise the words are in place.
        Task { [weak self] in
            try? await Task.sleep(for: Self.endOfAReadWait)
            guard let self, let queued = self.nextTakes.first(where: { $0.session == take.session }) else { return }
            self.openNextMicrophone()
            // Release may have shown writing while the paste was still finishing.
            if queued.isOpen { self.tellPanel(.preparing, elapsed: 0, session: take.session) }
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
        watchQueuedStart(at: index)
        let eyesTake = take.isOpen ? eyesSource().map { EyesTake(take.take, source: $0) } : nil
        let camera = (take.isOpen && eyesTake == nil) ? lipCamera() : nil
        let heard = launchCapture(
            take: take.take, disposition: take.disposition, turn: take.turn,
            lipSound: camera?.sound, lipHears: camera?.hears, eyesTake: eyesTake
        )
        (nextTakes[index].stream, nextTakes[index].live, nextTakes[index].early, nextTakes[index].cleaner) = heard
        if let stopped = take.stopped, heard.cleaner != nil {
            limitOptionalWork(take.take, from: stopped.released, hasCleaner: true)
        }
        nextTakes[index].lips = camera.map {
            LipTake(session: take.session, source: $0.source, sound: $0.sound, hears: $0.hears, by: coordinator(of: $0.source))
        }
        nextTakes[index].eyes = eyesTake
    }

    /// The key can hold up the previous paste, so the start cannot wait for handover.
    private func startDeadline(for take: NextTake) -> ContinuousClock.Instant {
        let start = take.beganAt + microphoneStartDeadline
        guard let stopped = take.stopped else { return start }
        return min(start, stopped.released + preparingStopDeadline)
    }

    private func watchQueuedStart(at index: Int) {
        guard case .opening = nextTakes[index].microphone else { return }
        let session = nextTakes[index].session, deadline = startDeadline(for: nextTakes[index])
        nextTakes[index].startWatchdog?.cancel()
        nextTakes[index].startWatchdog = Task { [weak self] in
            try? await Task.sleep(until: deadline)
            guard !Task.isCancelled, let self,
                  let index = self.nextTakes.firstIndex(where: { $0.session == session }),
                  case .opening = self.nextTakes[index].microphone else { return }
            self.queuedStartFailed(at: index, timedOut: true)
        }
    }

    private func microphoneAnswered(_ outcome: CaptureStartOutcome, nextTakeAt index: Int) {
        let session = nextTakes[index].session
        switch outcome {
        case let .started(url):
            nextTakes[index].startWatchdog?.cancel()
            nextTakes[index].startWatchdog = nil
            nextTakes[index].microphone = .open(url, since: now())
            if nextTakes[index].isOpen {
                showListeningOnceAwake(session: session)
            } else {
                closeMicrophone(ofNextTakeAt: index)
            }
        case .failed:
            queuedStartFailed(at: index, timedOut: false)
        }
    }

    private func queuedStartFailed(at index: Int, timedOut: Bool) {
        let take = nextTakes[index]
        let session = take.session
        // Its key was up before its turn came, so it never began.
        let cameTooLate = take.stopped != nil && capture.callOffStart(of: session)
        if cameTooLate, let released = take.stopped?.released,
           wasTapped(take.keyHold ?? take.beganAt.duration(to: released)) {
            cancelNextTake(at: index)
            return
        }
        if timedOut {
            keepForRecovery(take.disposition, session: session)
            containRecording(session, url: nil)
        }
        // They are speaking into nothing, and hear of it now.
        forgetNextTake(at: index)
        // The failed press still counts when the previous take reports
        // its own ending. A dropped shortcut, by contrast, does not.
        if index == nextTakes.count { shownTake = session }
        let notice = cameTooLate || timedOut
            ? Self.microphoneCameTooLate
            : Self.microphoneStopped(.lost, reason: .captureFailed)
        onNotice?(notice)
        if notice.wordsDidNotLand { soundDispatcher.submit(session: session) }
        presentNotice(notice, session: session)
    }

    /// The key of the next take is up. The microphone closes now, not when its
    /// turn comes.
    private func stopNextTake(at index: Int, releasedAt: ContinuousClock.Instant = .now) {
        guard nextTakes[index].isOpen else { return }
        nextTakes[index].stopped = (monotonicNow(), now(), releasedAt)
        watchQueuedStart(at: index)
        // Its microphone may still wait for its turn. What is said until then isn't for Ramble.
        _ = capture.callOffStart(of: nextTakes[index].session)
        limitOptionalWork(nextTakes[index].take, from: releasedAt, hasCleaner: nextTakes[index].cleaner != nil)
        nextTakes[index].stream?.keyUp()
        if !nextTakes[index].turn.hasCome { nextTakes[index].early?.cancel() }
        // The person waits for these words now, so the take before stops waiting
        // for more. Not after a tap: it has no words. Only the key's own hold tells
        // a tap, because the keyboard reports it after the double-tap window.
        let hold = nextTakes[index].keyHold ?? nextTakes[index].beganAt.duration(to: releasedAt)
        if hold < .zero || hold >= .seconds(SilentTakePolicy.tap) {
            currentTake?.endOptionalWaits()
            endLips()
        }
        nextTakes[index].live?.stop()
        nextTakes[index].lips?.keyIsUp()
        nextTakes[index].eyes?.keyIsUp()
        nextTakes[index].cleaner?.runner.stopLiveChecks()
        isHandsFreeActive = false
        closeMicrophone(ofNextTakeAt: index)
        tellPanel(.transcribing, elapsed: nextTakes[index].length, session: nextTakes[index].session)
        stopHearing(nextTakes[index].session)
        letTheWordsLand()
    }

    private func closeMicrophone(ofNextTakeAt index: Int) {
        guard case let .open(url, _) = nextTakes[index].microphone else { return }
        let session = nextTakes[index].session
        switch nextTakes[index].loss?.reason {
        case .interrupt:
            let contained = containRecording(session, url: url)
            Task { [weak self] in
                await contained.value
                self?.giveBackMicrophone(session)
            }
            return
        case .preserve:
            // What it heard is kept, also where some of the sound was lost.
            nextTakes[index].disposition.keepInBackground()
        case nil:
            break
        }
        let recording = Task.detached(priority: .userInitiated) { [capture] in
            try Task.checkCancellation()
            return try await capture.freezeRecording(session: session, expectedURL: url)
        }
        nextTakes[index].take.addCancelHandler { recording.cancel() }
        nextTakes[index].recording = recording
        Task { [weak self] in
            // Also after a damaged one. Only a take that is thrown away still has it.
            if case let .failure(error) = await recording.result, error is CancellationError { return }
            self?.giveBackMicrophone(session)
        }
    }

    /// Its microphone is gone. It closes now, so that the next take can be heard.
    /// What this one heard is told when its turn comes, and then the take ends
    /// like any other that lost its microphone.
    private func loseNextTake(_ session: DictationSessionID, to loss: NextTake.Loss) -> Bool {
        guard let index = nextTakes.firstIndex(where: { $0.session == session }) else { return false }
        if nextTakes[index].isOpen {
            nextTakes[index].loss = (loss, now())
            nextTakes[index].endCamera()
            nextTakes[index].cleaner?.cancel()
            nextTakes[index].cleaner = nil
            closeMicrophone(ofNextTakeAt: index)
            tellPanel(.transcribing, elapsed: nextTakes[index].length, session: session)
            isHandsFreeActive = false
            stopHearing(session)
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
        _ = capture.callOffStart(of: take.session)
        take.disposition.requestDelete()
        forgetNextTake(at: index)
        let url: URL? = if case let .open(url, _) = take.microphone { url } else { nil }
        // One that never had its turn has nothing to abort. The capture would throw away every
        // take before it, too, and the first may still be on its way.
        let hadItsTurn = if case .taken = take.microphone { false } else { true }
        Task.detached(priority: .userInitiated) { [capture, disposer] in
            if hadItsTurn { await capture.abortRecording(session: take.session, expectedURL: url) }
            if let recording = try? await take.recording?.value {
                disposer.submit(recording.url)
            }
        }
    }

    private func forgetNextTake(at index: Int) {
        let take = nextTakes.remove(at: index)
        take.startWatchdog?.cancel()
        take.disposition.endWork()
        take.take.cancel()
        stopHearing(take.session)
        take.turn.neverComes()
        take.stream?.cancel()
        take.early?.cancel()
        take.lips?.end()
        take.eyes?.end()
        take.cleaner?.cancel()
        take.live?.stop()
        isHandsFreeActive = nextTakes.last.map { $0.isOpen && $0.isHandsFree } ?? false
        giveBackMicrophone(take.session)
        letTheWordsLand()

        // Only the last press had the window. Restore its predecessor
        // even if the state is unchanged and tellPanel sends no command.
        guard index == nextTakes.count else { return }
        if let last = nextTakes.last {
            shownTake = last.session
            tellPanel(.transcribing, elapsed: last.length, session: last.session)
        } else if let current = currentSession {
            shownTake = current
            tellPanel(state, elapsed: state == .transcribing ? recordedLength : 0, session: current)
        } else {
            tellPanel(nil, elapsed: 0, session: take.session)
        }
    }

    /// The running take has its words. The recognizer is free for the next one,
    /// also while that one is still said. The words are not pasted while its key
    /// is down: a held key would make another shortcut of the paste. They wait
    /// for the release, and then land first.
    private func handOverToTheNextTake(beforeWritingTo target: TargetApplication?, session: DictationSessionID) async {
        let pastes = target?.takesWords == nil
        if pastes, !holdsInsertion(for: session) { await inserter.waitOutAClick() }
        if let next = nextTakes.first { reachRecognizer(next) }
        guard pastes else { return }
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
        take.startWatchdog?.cancel()
        reachRecognizer(take)
        currentTake = take.take
        currentDisposition = take.disposition
        followedAnotherTake = true
        isHandsFree = take.isHandsFree
        streamedSegments = take.stream
        liveWords = take.live
        earlyReadings = take.early
        lips = take.lips
        eyes = take.eyes
        voiceCleanerTake = take.cleaner
        beganAt = take.beganAt
        queuedPress = take.pressedAt
        keyHold = take.keyHold
        targetApplication = take.target
        recordingAhead = take.recording
        if let stopped = take.stopped {
            deferredStopRequested = true
            recordingEndedAt = stopped.date
            stopRequestedAt = stopped.at
            // The time a stop may take begins with its turn.
            stopSLORequestedAt = .now
            releasedAt = stopped.released
        }
        state = .preparing
        guard isCurrent(take.session), state == .preparing, !cancellationRequested else { return }
        // A paste may finish before the delayed check in beginNextTake. That check no longer owns this take.
        if take.isOpen, shownTake != take.session {
            tellPanel(.preparing, elapsed: 0, session: take.session)
        }

        if case let .open(url, since) = take.microphone {
            microphoneOpened(session: take.session, url: url, at: since)
            if let words = take.words, isCurrent(take.session), !cancellationRequested {
                onLivePreviewChange?(words)
            }
            if isCurrent(take.session), state == .listening, !cancellationRequested {
                liveWords?.reemitIfShowing()
            }
        } else {
            armMicrophoneStartWatchdog(
                session: take.session,
                until: startDeadline(for: take)
            )
            if take.stopped != nil { stopArrivedBeforeTheMicrophoneOpened(session: take.session) }
        }
        switch take.loss?.reason {
        case let .preserve(message, topic): preserveActiveRecording(session: take.session, reason: message, topic: topic)
        case let .interrupt(message, topic): interrupt(session: take.session, reason: message, topic: topic)
        case nil: break
        }
    }

    /// Turns the camera off for every take, without disturbing what is heard: the
    /// screen was locked, the Mac sleeps, a screen recording begins, the app quits.
    public func cancelLipReadingCamera() {
        currentTake?.camera?.revoke()
        endLips()
        endEyes()
        for index in nextTakes.indices {
            nextTakes[index].endCamera()
        }
    }

    /// Asked at every key-down. Nil, and nothing is made, while the hidden
    /// switch is off, the voice model has no hints file, or the camera may not open.
    private func eyesSource() -> EyesTakeSource? {
        guard let source = encoderHints?(),
              EyesHintsPolicy.shouldOpenCamera(source.config) == .capture else {
            return nil
        }
        return source
    }

    private func cleaner(for session: DictationSessionID) -> (any VoiceCleanerTakeRunning)? {
        voiceCleanerTake?.session == session ? voiceCleanerTake?.runner : nil
    }

    private func takeCleaner(for session: DictationSessionID) -> (any VoiceCleanerTakeRunning)? {
        guard voiceCleanerTake?.session == session else { return nil }
        let runner = voiceCleanerTake?.runner
        voiceCleanerTake = nil
        return runner
    }

    private func endCleaner(for session: DictationSessionID? = nil) {
        guard session == nil || voiceCleanerTake?.session == session else { return }
        voiceCleanerTake?.cancel()
        voiceCleanerTake = nil
    }

    private func eyes(for session: DictationSessionID) -> EyesTake? {
        eyes?.session == session ? eyes : nil
    }

    private func endEyes(for session: DictationSessionID? = nil) {
        guard session == nil || eyes?.session == session else { return }
        eyes?.end()
        eyes = nil
    }

    /// Asked at every key-down. Nil, and nothing is made, while the hidden
    /// switch is off or the camera may not be used.
    private func lipCamera() -> (source: LipReadingSource, sound: LipLiveSound, hears: EnglishLockTrack?)? {
        guard let source = lipReading?(), LipReadingPolicy.shouldCapture(source.config) == .capture else { return nil }
        return (
            source, LipLiveSound(acoustics: source.acoustics, sampleRate: Self.sampleRate),
            source.russian == nil ? nil : EnglishLockTrack()
        )
    }

    private func coordinator(of source: LipReadingSource) -> LipTakeCoordinator {
        if let shared = source.coordinator ?? lipTakeCoordinatorStorage { return shared }
        let created = LipTakeCoordinator()
        lipTakeCoordinatorStorage = created
        return created
    }

    private func lips(for session: DictationSessionID) -> LipTake? {
        lips?.session == session ? lips : nil
    }

    /// AirPods, a microphone on the desk or a closed MacBook can't be aimed. A whisper is a
    /// whisper there, too, and without its sign nobody would ask the lips. Whoever has no
    /// camera on waits for nothing.
    private func withTheSigns(of recording: CapturedRecording, in session: DictationSessionID) async -> CapturedRecording {
        guard recording.aimSigns == nil, recording.pieceSigns.isEmpty, !recording.holdsSeveralMicrophones,
              lips(for: session) != nil, let signsOfOneMicrophone, let samples = recording.samples,
              let signs = await signsOfOneMicrophone(samples) else { return recording }
        var recording = recording
        recording.aimSigns = signs.ofOneMicrophone
        return recording
    }

    /// Reads the lips of a whisper that was heard with Voice Lock. Nil without a camera.
    private func lookAtLips(of samples: [Float], for session: DictationSessionID) -> LipLook? {
        let isAlsoAskedAlone = readsLipsWithoutASound?() == true
        guard let lips = lips(for: session), let end = lips.end(of: samples),
              let look = lips.look(at: samples, for: isAlsoAskedAlone ? OnlyLips.patience : nil) else { return nil }
        let clock = lips.source.deadlineClock, seconds = Double(samples.count) / 16_000
        var read = look
        if isAlsoAskedAlone {
            // The end of this wait isn't theirs: a reader that is stopped is done with the take,
            // and where nobody was heard it is asked alone. What it read by then it doesn't read again.
            read = { [weak self] in await self?.readOnce(look, for: session).value }
        } else if let reading = lips.reading {
            read = { await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() } }
        }
        return LipLook(
            mouth: lips.coordinator.mouth(for: session, take: lips.number), take: (lips.coordinator, lips.number), read: read,
            left: { clock.now.duration(to: end) }, isInTime: { [coordinator = lips.coordinator] in coordinator.pace.isRead(seconds, within: $0) }
        )
    }

    private func readOnce(_ look: @escaping @Sendable () async -> LipReading?, for session: DictationSessionID) -> Task<LipReading?, Never> {
        if let known = lips(for: session)?.reading { return known }
        let reading = Task(priority: .userInitiated) { await look() }
        if lips(for: session) != nil { lips?.reading = reading }
        return reading
    }

    /// Begins with the lips as soon as the key is up, for a take that `readTwice` will ask
    /// them about: an English whisper beside the camera, heard with Voice Lock.
    /// The cleaner has nothing to do in such a take, so its end isn't the end of the lips, nor
    /// of the reading that follows the person's voice where others speak.
    private func lookAhead(
        at recording: CapturedRecording, by helper: SecondEarSource?, in scope: TakeScope, releasedAt: ContinuousClock.Instant
    ) -> Bool {
        guard let signs = recording.aimSigns, scope.expectsEnglish,
              let samples = recording.samples, samples.count <= SecondEarSource.longestTake,
              !recording.mayMissAWord, eyes(for: scope.id) == nil,
              let helper, helper.sureEnglish != nil else { return false }
        let film = helper.lipListeners == nil ? nil : lips(for: scope.id)
        let isUntaught = knowsVoice?() == false
        let readsLips = film.map { isUntaught ? LipListeners.mayHelpSomebodyNew(signs, in: samples) : $0.source.isVoiceLockOn() } == true
        guard signs.isWhisper, !signs.isNobody(firstWords: 1) else {
            // A whisper that nobody noticed, perhaps (`SeenSpeaking`). The rest of the take goes on as ever.
            if readsLips, !isUntaught, SeenSpeaking.isPossible(signs, firstWords: 1), let film,
               film.coordinator.mouth(for: scope.id, take: film.number).isThePersons() {
                lips?.readAhead(samples, orAlone: readsLipsWithoutASound?() == true)
            }
            return false
        }
        let follows = helper.followingEnglish != nil || helper.followingAWhisper != nil
        guard readsLips || follows && !signs.isAlone else { return false }
        if readsLips { lips?.readAhead(samples, orAlone: readsLipsWithoutASound?() == true) }
        if cleaner(for: scope.id) != nil { leaveTheCleanersEnd(of: scope, releasedAt: releasedAt) }
        return readsLips
    }

    /// What is known first stands, unless they had a say after all.
    private func note(_ outcome: LipsReport.Outcome?, aboutLipsOf session: DictationSessionID) {
        guard let outcome, lips?.session == session, lips?.outcome == nil || outcome == .hadASay else { return }
        lips?.outcome = outcome
    }

    /// `unasked` is why they had no say, where nobody knows better.
    /// - Parameter session: that take is done with its lips. Without one the camera ends for all of them, and
    ///   nobody asks what it saw any more.
    private func endLips(for session: DictationSessionID? = nil, unasked: LipsReport.Outcome = .notAsked) {
        if session == nil {
            stopAskingOnlyTheLips?()
            filmOfNoWords?.end()
            filmOfNoWords = nil
        }
        guard let lips, session == nil || lips.session == session else { return }
        let report = LipsReport(lips.sight, lips.outcome ?? (lips.isLate ? .tooLate : unasked))
        if session != nil, lips.released != nil, isCurrent(lips.session), readsLipsWithoutASound?() == true {
            filmOfNoWords = lips
        } else {
            lips.end()
        }
        self.lips = nil
        lastSight = (lips.session, report)
        onLipsReport?(report)
    }

    /// They were asked alone and moved, but not clearly enough for a guess.
    private func lipsWereUnclear(in session: DictationSessionID) -> Bool {
        lastSight?.session == session && lastSight?.report.outcome == .notSure
    }

    /// The camera had the person in the picture for half of the take.
    private func sawTheFace(in session: DictationSessionID) -> Bool {
        if let lips, lips.session == session { return (lips.sight.face ?? 0) >= 0.5 }
        guard let lastSight, lastSight.session == session else { return false }
        return lastSight.report.isCameraOpen && (lastSight.report.face ?? 0) >= 0.5
    }

    private func sawTooFewPictures(in session: DictationSessionID) -> Bool {
        lastSight?.session == session && lastSight?.report.obstacle == .tooFewPictures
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
        currentTake?.earlyStopNotice = nil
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

    private func dismissOverlay(session: DictationSessionID, offer: TakeBackOffer? = nil) {
        guard isCurrent(session) else { return }
        tellPanel(nil, elapsed: 0, session: session, offer: offer)
    }

    /// Show how far a take is, or with nil that it is over. The panel belongs to
    /// the take that was said last, so an earlier one changes nothing on it.
    private func tellPanel(
        _ state: DictationState?, elapsed: TimeInterval, session: DictationSessionID, offer: TakeBackOffer? = nil
    ) {
        guard !nextTakes.contains(where: { $0.session > session }) else { return }
        guard panel == nil || panel?.state != state || session > panel!.session else { return }
        let (owner, revision) = nextPanelCommand(session)
        panel?.state = state
        shownTake = session
        overlayDispatcher.submit(
            state.map { .present($0, elapsed, owner, revision) } ?? .dismiss(owner, revision, offer)
        )
    }

    /// What became of a take is told to the panel, also when a later one has it. Then the panel keeps
    /// silent, or says it once that one is over (`NoticeTopic.outlastsTheNextTake`).
    private func presentNotice(_ notice: DictationNotice, session: DictationSessionID) {
        var notice = notice
        notice.isOfEarlierTake = shownTake.map { $0 > session } ?? false || nextTakes.contains { $0.session > session }
        let (owner, revision) = nextPanelCommand(session)
        overlayDispatcher.submit(.notice(notice, owner, revision))
    }

    private func nextPanelCommand(_ session: DictationSessionID) -> (DictationSessionID, UInt64) {
        if let panel, panel.session >= session {
            precondition(panel.revision < UInt64.max, "overlay revision exhausted")
            self.panel?.revision += 1
        } else {
            panel = (session, 1, panel?.state)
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

    func clear() { lock.withLock { value = nil } }
}

typealias DurationBox = MeasurementBox<Duration>
