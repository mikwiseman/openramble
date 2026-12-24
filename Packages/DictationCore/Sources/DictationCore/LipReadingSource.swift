import Foundation

/// Tracks strictly monotonic take numbers (`1, 2, 3, ...`) and any active
/// lip-reading resolution across takes so:
/// - Every take carries an explicit `takeNumber` and `deadline`.
/// - When Take 2 begins (or enters lip reading), any in-flight Take 1 lip
///   resolution is superseded and cancelled immediately: Take 1 returns today's
///   text byte-for-byte without waiting for a slow or cancellation-deaf reader,
///   and Take 2 never queues behind Take 1.
/// - A late result from an earlier `takeNumber` can never replace a later take.
public final class LipTakeCoordinator: @unchecked Sendable {
    private struct InFlight {
        let takeNumber: UInt64
        let sessionID: DictationSessionID
        let supersede: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var nextNumber: UInt64 = 0
    private var latestNumber: UInt64 = 0
    private var cancelledThrough: UInt64 = 0
    private var inFlight: InFlight?

    public init() {}

    /// Most recently issued take number (`0` before any take begins).
    public var currentTakeNumber: UInt64 {
        lock.withLock { latestNumber }
    }

    /// Allocates the next strictly increasing take number and immediately
    /// supersedes any in-flight lip-reading work from an earlier take so the
    /// new take never waits behind the previous one.
    public func beginTake(sessionID: DictationSessionID) -> UInt64 {
        let (allocated, previous): (UInt64, InFlight?) = lock.withLock {
            nextNumber &+= 1
            if nextNumber == 0 { nextNumber = 1 }
            let number = nextNumber
            latestNumber = number
            if let old = inFlight, old.takeNumber < number {
                inFlight = nil
                return (number, old)
            }
            return (number, nil)
        }
        previous?.supersede()
        return allocated
    }

    /// Marks `takeNumber` cancelled and supersedes it immediately if it is the
    /// currently in-flight resolution. Never disturbs any later take.
    public func cancelTake(takeNumber: UInt64) {
        guard takeNumber > 0 else { return }
        let matching: InFlight? = lock.withLock {
            if takeNumber > cancelledThrough {
                cancelledThrough = takeNumber
            }
            guard let current = inFlight, current.takeNumber == takeNumber else {
                return nil
            }
            inFlight = nil
            return current
        }
        matching?.supersede()
    }

    /// Whether `takeNumber` is still the latest live take (neither cancelled
    /// nor superseded by a newer take).
    public func isCurrent(takeNumber: UInt64) -> Bool {
        lock.withLock {
            takeNumber > 0
                && takeNumber > cancelledThrough
                && takeNumber == latestNumber
        }
    }

    /// Registers an active resolution flight for `takeNumber`. Returns `false`
    /// without registering if `takeNumber` was already cancelled or superseded.
    fileprivate func registerFlight(
        takeNumber: UInt64,
        sessionID: DictationSessionID,
        supersede: @escaping @Sendable () -> Void
    ) -> Bool {
        let (accepted, staleOlder): (Bool, InFlight?) = lock.withLock {
            guard takeNumber > 0, takeNumber > cancelledThrough else {
                return (false, nil)
            }
            if latestNumber > takeNumber {
                return (false, nil)
            }
            if takeNumber > latestNumber {
                latestNumber = takeNumber
                if nextNumber < takeNumber { nextNumber = takeNumber }
            }
            let old = inFlight
            inFlight = InFlight(takeNumber: takeNumber, sessionID: sessionID, supersede: supersede)
            return (true, old)
        }
        if let staleOlder, staleOlder.takeNumber != takeNumber {
            staleOlder.supersede()
        }
        return accepted
    }

    /// Removes `takeNumber` from `inFlight` if it is still the registered flight.
    fileprivate func clearFlight(takeNumber: UInt64) {
        lock.withLock {
            if inFlight?.takeNumber == takeNumber {
                inFlight = nil
            }
        }
    }
}

/// One clock for the whole lip budget, including formatting and the final
/// paste check. The camera's timestamps have a separate origin.
protocol LipDeadlineClock: Clock where Instant == ContinuousClock.Instant {}

extension ContinuousClock: LipDeadlineClock {}

/// Per-take bundle of lip-reading dependencies supplied by the Mac app to
/// `DictationController` when the hidden switch is on and eligible.
///
/// When the hidden switch is off (or in Release builds), `DictationController`'s
/// `lipReading` closure returns `nil`, so nothing in this file runs, opens the
/// camera, checks permissions, reads files, or allocates memory.
public struct LipReadingSource: Sendable {
    public let config: LipReadingPolicy.Configuration
    public let camera: any LipCameraCapturing
    public let joiner: any LipPieceJoining
    public let acoustics: any LipAcousticClassifying
    public let cropFinder: any LipCropFinding
    public let keyboardLanguage: String?
    public let isEnglishDetector: (@Sendable (String) -> Bool)?
    public let nowSeconds: @Sendable () -> Double
    var deadlineClock: any LipDeadlineClock = ContinuousClock()
    /// Whether Voice Lock is on. Asked when today's text is ready, not at the
    /// key-down: the person may turn it on while they speak.
    public let isVoiceLockOn: @MainActor @Sendable () -> Bool
    /// Optional shared take coordinator for monotonic take numbers and immediate
    /// superseding of Take 1 when Take 2 begins.
    public let coordinator: LipTakeCoordinator?

    public init(
        config: LipReadingPolicy.Configuration,
        camera: any LipCameraCapturing,
        joiner: any LipPieceJoining,
        acoustics: any LipAcousticClassifying = WhenToLook(),
        cropFinder: any LipCropFinding = GridLipCropFinder(),
        keyboardLanguage: String? = "en",
        isEnglishDetector: (@Sendable (String) -> Bool)? = nil,
        nowSeconds: @escaping @Sendable () -> Double = { LipMonotonicClock.seconds() },
        isVoiceLockOn: @escaping @MainActor @Sendable () -> Bool = { false },
        coordinator: LipTakeCoordinator? = nil
    ) {
        self.config = config
        self.camera = camera
        self.joiner = joiner
        self.acoustics = acoustics
        self.cropFinder = cropFinder
        self.keyboardLanguage = keyboardLanguage
        self.isEnglishDetector = isEnglishDetector
        self.nowSeconds = nowSeconds
        self.isVoiceLockOn = isVoiceLockOn
        self.coordinator = coordinator
    }
}

/// Something given once and waited for by one.
private final class Promised<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Value?
    private var waiting: CheckedContinuation<Value, Never>?

    var given: Value? { lock.withLock { answer } }

    var value: Value {
        get async {
            await withCheckedContinuation { continuation in
                let known = lock.withLock { () -> Value? in
                    if answer == nil { waiting = continuation }
                    return answer
                }
                if let known { continuation.resume(returning: known) }
            }
        }
    }

    /// Only the first counts.
    func give(_ value: Value) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, Never>? in
            guard answer == nil else { return nil }
            answer = value
            defer { self.waiting = nil }
            return self.waiting
        }
        waiting?.resume(returning: value)
    }
}

/// Listens, while the key is held, for whether the lips are worth reading: in a
/// loud room, or when somebody whispers. Until then the reader isn't touched, so
/// a quiet take loads nothing.
public final class LipLiveSound: @unchecked Sendable {
    private let acoustics: any LipAcousticClassifying
    private let sampleRate: Int
    private let verdict = Promised<Bool>()
    private let lock = NSLock()
    private var isBusy = false

    public init(
        acoustics: any LipAcousticClassifying, sampleRate: Int = LipReadingCoordinator.defaultSampleRate
    ) {
        self.acoustics = acoustics
        self.sampleRate = sampleRate
    }

    /// Returns at once. One stretch is weighed at a time, and one that comes
    /// meanwhile is left out: another one follows.
    public func submit(_ event: LiveSegmentEvent) {
        let samples: [Float]
        switch event {
        case let .startSpeculative(heard, _), let .look(heard, _): samples = heard
        case .commit, .cancelSpeculative: return
        }
        guard verdict.given == nil, begin() else { return }
        Task.detached(priority: .utility) { [self] in
            if acoustics.classify(samples: samples, sampleRate: sampleRate).warrantsLips { verdict.give(true) }
            lock.withLock { isBusy = false }
        }
    }

    /// Whether the lips turned out to be worth reading while the key was held.
    public var isOpen: Bool { verdict.given == true }

    /// Waits until that is known. After `close()` it is.
    public func isWorthLooking() async -> Bool { await verdict.value }

    /// The key is up: what isn't known by now doesn't matter any more.
    public func close() { verdict.give(false) }

    private func begin() -> Bool {
        lock.withLock {
            guard !isBusy else { return false }
            isBusy = true
            return true
        }
    }
}

/// The camera of one take, from its key-down until its text is settled.
///
/// - `finish` stops the camera at the key-up and never waits for the ear.
/// - `cancel` stops the camera and the reader for this take, also after `finish`
///   and while the camera still answers it: it is how the controller says that
///   the take is over.
/// - Neither ever stops a later take.
/// - The pictures go to the reader while the key is held, once `sound` found the
///   take worth it. Until then they wait in the camera's stream.
public final class LipTakeCaptureHandle: @unchecked Sendable {
    private enum Phase {
        case active
        case finishing
        case finished
        case cancelled
    }

    public let sessionID: DictationSessionID
    public let takeNumber: UInt64
    public let audioStartTimestamp: Double

    private let source: LipReadingSource
    private let sound: LipLiveSound
    private let camera: Task<(any LipCameraTake)?, Never>
    private let forwarder: Task<Void, Never>
    private let lock = NSLock()
    private var phase: Phase = .active

    public init(
        sessionID: DictationSessionID,
        takeNumber: UInt64 = 0,
        source: LipReadingSource,
        sound: LipLiveSound
    ) {
        let startTimestamp = source.nowSeconds()
        let camera = Task(priority: .userInitiated) {
            await source.camera.startCapture(session: sessionID, audioStartTimestamp: startTimestamp)
        }
        self.sessionID = sessionID
        self.takeNumber = takeNumber
        self.audioStartTimestamp = startTimestamp
        self.source = source
        self.sound = sound
        self.camera = camera
        forwarder = Task(priority: .userInitiated) {
            guard let take = await camera.value, await sound.isWorthLooking(), !Task.isCancelled else { return }
            let joiner = source.joiner
            await joiner.beginTake(session: sessionID, gridStart: startTimestamp)
            for await cut in take.cuts {
                await joiner.feedCut(cut, session: sessionID)
            }
        }
    }

    deinit {
        cancel()
    }

    /// Stops the camera and returns only compact `96 x 96` cuts (never raw
    /// frames), once the reader has had those that were still on their way.
    /// Idempotent; calling after cancel returns `.empty`.
    public func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
        let isFirst = lock.withLock {
            guard phase == .active else { return false }
            phase = .finishing
            return true
        }
        guard isFirst else { return .empty }
        sound.close()
        guard let take = await camera.value, lock.withLock({ phase == .finishing }) else { return .empty }
        let snapshot = await take.finish(audioEndTimestamp: audioEndTimestamp)
        lock.withLock { if phase == .finishing { phase = .finished } }
        await forwarder.value
        return snapshot
    }

    /// The take is over: stops the camera if it still runs, and the reader if it
    /// was given anything of this take while the key was held.
    public func cancel() {
        let before = lock.withLock {
            defer { phase = .cancelled }
            return phase
        }
        guard before != .cancelled else { return }
        sound.close()
        camera.cancel()
        forwarder.cancel()
        let session = sessionID
        let joiner = source.joiner
        let isReading = sound.isOpen
        // Neither waits for the other one.
        if isReading {
            Task.detached(priority: .userInitiated) { await joiner.cancelTake(session: session) }
        }
        if before != .finished {
            Task.detached(priority: .userInitiated) { [camera] in await camera.value?.cancel() }
        }
    }
}

/// Decides whether the lips of a finished take are read, reads them, and gives
/// the take's text within the deadline.
///
/// The clock starts when today's text is ready, and everything the camera needs
/// after that runs inside one race against it: the last pictures, the sound, the
/// plan, the reader and the join. When the race is lost, and in every other case
/// where the lips don't help, today's text comes out byte for byte. An answer is
/// late by the clock, not by which of the two tasks happened to run first.
///
/// Never writes pictures, crops, or scores to disk or to any log.
public enum LipReadingCoordinator {
    public static let defaultSampleRate = 16_000

    /// - Parameters:
    ///   - engineRun: the one run of the engine that `todayText` came from.
    ///   - usedVoiceLock: whether that run heard through Voice Lock.
    ///   - needsVoiceLock: whether Voice Lock is on.
    ///   - pictures: what the camera saw. Only waited for inside the race.
    ///   - due: when the lips have to be done, on the caller's clock. Without
    ///     one it is the source's deadline from now.
    public static func resolveTake(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int = defaultSampleRate,
        engineRun: UInt64?,
        usedVoiceLock: Bool,
        needsVoiceLock: Bool,
        pictures: @escaping @Sendable () async -> LipCutTakeSnapshot,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        takeNumber: UInt64? = nil,
        coordinator: LipTakeCoordinator? = nil,
        until due: ContinuousClock.Instant? = nil
    ) async -> LipReadingPolicy.Resolution {
        let clock = source.deadlineClock
        let end = due ?? clock.now.advanced(by: source.config.deadline)
        let today: @Sendable (LipReadingPolicy.SkipReason) -> LipReadingPolicy.Resolution = {
            .init(text: todayText, source: .today, skipReason: $0)
        }
        let coordinator = coordinator ?? source.coordinator
        // A caller that didn't number the take at its key-down is a new take now.
        let takeNumber = takeNumber ?? coordinator?.beginTake(sessionID: sessionID) ?? 1

        // What costs nothing to know.
        if case let .skip(reason) = LipReadingPolicy.shouldCapture(source.config) { return today(reason) }
        guard clock.now < end else { return today(.timedOut) }
        guard !samples.isEmpty, sampleRate > 0 else { return today(.acousticsUnknown) }
        guard Double(samples.count) <= LipReadingPolicy.longestTakeSeconds * Double(sampleRate) else {
            return today(.takeTooLong)
        }
        guard let engineRun else { return today(.heardInPieces) }
        guard usedVoiceLock || !needsVoiceLock else { return today(.heardWithoutVoiceLock) }
        guard LipVisibilityPlanner.hasTimeForEveryWord(
            of: todayText, in: todayWords, duration: Double(samples.count) / Double(sampleRate)
        ) else {
            return today(.wordsWithoutTimes)
        }

        let answer = Promised<LipReadingPolicy.Resolution>()
        let giveUp: @Sendable () -> Void = { answer.give(today(.cancelled)) }
        if let coordinator,
           !coordinator.registerFlight(takeNumber: takeNumber, sessionID: sessionID, supersede: giveUp) {
            return today(.cancelled)
        }
        let work = Task.detached(priority: .userInitiated) {
            answer.give(await read(
                todayText: todayText, todayWords: todayWords, samples: samples, sampleRate: sampleRate,
                engineRun: engineRun, usedVoiceLock: usedVoiceLock, pictures: pictures,
                source: source, sessionID: sessionID, until: end
            ))
        }
        let timer = Task.detached(priority: .userInitiated) {
            try? await clock.sleep(until: end, tolerance: nil)
            if !Task.isCancelled { answer.give(today(.timedOut)) }
        }
        let resolution = await withTaskCancellationHandler {
            await answer.value
        } onCancel: {
            giveUp()
        }
        timer.cancel()
        coordinator?.clearFlight(takeNumber: takeNumber)

        if resolution.skipReason == .timedOut || resolution.skipReason == .cancelled {
            // Nobody waits for it any more, so it stops where it is.
            work.cancel()
            Task.detached(priority: .userInitiated) { await source.joiner.cancelTake(session: sessionID) }
        }
        if resolution.source != .today, clock.now >= end { return today(.timedOut) }
        // A newer take may have begun while the answer was on its way.
        if resolution.source != .today, let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
            return today(.cancelled)
        }
        return resolution
    }

    /// The whole of the camera's work after the key came up. It asks for the
    /// reader last, so a take that turns out quiet, without a face or not
    /// English never touches it.
    private static func read(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int,
        engineRun: UInt64,
        usedVoiceLock: Bool,
        pictures: @Sendable () async -> LipCutTakeSnapshot,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        until end: ContinuousClock.Instant
    ) async -> LipReadingPolicy.Resolution {
        func today(_ reason: LipReadingPolicy.SkipReason) -> LipReadingPolicy.Resolution {
            .init(text: todayText, source: .today, skipReason: reason)
        }
        guard LipReadingPolicy.isEnglishSupported(
            todayText: todayText,
            keyboardLanguage: source.keyboardLanguage,
            isEnglishDetector: source.isEnglishDetector
        ) else { return today(.languageUnsupported) }

        let snapshot = await pictures()
        guard snapshot.seenCount > 0 else { return today(.noValidCrops) }
        guard !Task.isCancelled else { return today(.cancelled) }
        let acoustics = source.acoustics.classify(samples: samples, sampleRate: sampleRate)
        guard acoustics.warrantsLips else { return today(acoustics == .quiet ? .quietRoom : .acousticsUnknown) }

        let seconds = Double(samples.count) / Double(sampleRate)
        let start = startOfSound(in: snapshot, lasting: seconds)
        let spans = LipVisibilityPlanner.plan(
            samples: samples,
            sampleRate: sampleRate,
            words: todayWords,
            todayText: todayText,
            crops: source.cropFinder.alignCrops(from: snapshot, windowStart: start, windowEnd: start + seconds)
        )
        guard spans.contains(where: \.isAudioVisual) else { return today(.noValidCrops) }

        guard !Task.isCancelled else { return today(.cancelled) }
        let decision = LipReadingPolicy.shouldRead(
            config: source.config,
            acoustics: acoustics,
            isReaderReady: await source.joiner.isReady,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: todayText
        )
        guard case let .read(_, lipWeight, wordBonus, _, _) = decision else {
            return LipReadingPolicy.resolve(todayText: todayText, decision: decision, outcome: nil)
        }
        let outcome = await join(spans, by: source, until: end) { range, crops, text, left in
            let from = Double(range.lowerBound) / Double(sampleRate)
            let to = Double(range.upperBound) / Double(sampleRate)
            return LipPieceJoinRequest(
                engineRun: engineRun,
                seconds: range == samples.indices ? nil : from..<to,
                crops: crops,
                todayText: text,
                lipWeight: lipWeight,
                wordBonus: wordBonus,
                useVoiceLock: usedVoiceLock,
                sessionID: sessionID,
                deadline: left
            )
        }
        // Nobody waits for the reader to put its things away.
        Task.detached(priority: .userInitiated) { await source.joiner.cancelTake(session: sessionID) }
        return LipReadingPolicy.resolve(todayText: todayText, decision: decision, outcome: outcome)
    }

    /// Words without a picture stay as the ear heard them, the others are joined
    /// with the lips. One stretch that fails keeps the whole of today's text.
    private static func join(
        _ spans: [LipVisibilityPlanner.Span],
        by source: LipReadingSource,
        until end: ContinuousClock.Instant,
        request: (Range<Int>, LipCropSequence, String, Duration) -> LipPieceJoinRequest
    ) async -> LipReadingPolicy.LipReadingOutcome {
        var texts: [String] = []
        var lipsBest: [String] = []
        for span in spans {
            guard !Task.isCancelled else { return .cancelled }
            switch span {
            case let .earOnly(text, _):
                texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .audioVisual(range, crops, text, _):
                let left = source.deadlineClock.now.duration(to: end)
                guard left > .zero else { return .timedOut }
                guard let joined = try? await source.joiner.joinPiece(request(range, crops, text, left)) else {
                    return .failed
                }
                let written = joined.joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !written.isEmpty else { return .emptyJoin }
                guard LipReadingPolicy.isPlausibleJoinedText(written, forTodayText: text) else { return .nonsense }
                texts.append(written)
                if let best = joined.lipsBest?.trimmingCharacters(in: .whitespacesAndNewlines), !best.isEmpty {
                    lipsBest.append(best)
                }
            }
        }
        return .joined(
            text: texts.filter { !$0.isEmpty }.joined(separator: " "),
            lipsBest: lipsBest.isEmpty ? nil : lipsBest.joined(separator: " ")
        )
    }

    /// Where the sound starts on the clock of the pictures.
    ///
    /// The microphone opens a little after the key goes down, so the beginning is
    /// counted back from the key-up. A clock that ran for much less than the
    /// sound lasts is a made-up one, and its start is taken as it is.
    private static func startOfSound(in snapshot: LipCutTakeSnapshot, lasting seconds: Double) -> Double {
        let held = snapshot.audioEndTimestamp - snapshot.audioStartTimestamp
        return held > 0 && held >= seconds * 0.5 ? snapshot.audioEndTimestamp - seconds : snapshot.audioStartTimestamp
    }

    /// Gives the words of the joined text their times. A word that the lips left
    /// alone keeps its own, because the spelling check listens there, and what is
    /// new shares the time between the ones around it.
    public static func realignWords(
        _ todayWords: [ASRResult.Word],
        to joinedText: String
    ) -> [ASRResult.Word] {
        let tokens = joinedText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !todayWords.isEmpty, !tokens.isEmpty else { return [] }
        let shorter = min(tokens.count, todayWords.count)
        var head = 0
        while head < shorter, tokens[head] == todayWords[head].text { head += 1 }
        var tail = 0
        while tail < shorter - head,
              tokens[tokens.count - 1 - tail] == todayWords[todayWords.count - 1 - tail].text { tail += 1 }

        let after = todayWords.count - tail
        let heard = todayWords[head..<after]
        let new = tokens[head..<(tokens.count - tail)]
        let between: [ASRResult.Word]
        if heard.count == new.count {
            between = zip(new, heard).map { text, old in
                ASRResult.Word(text: text, start: old.start, end: old.end, confidence: old.confidence)
            }
        } else {
            let start = heard.first?.start ?? (head > 0 ? todayWords[head - 1].end : 0)
            let end = max(start, heard.last?.end ?? (tail > 0 ? todayWords[after].start : start))
            let step = (end - start) / Double(max(1, new.count))
            between = new.enumerated().map { index, text in
                ASRResult.Word(
                    text: text, start: start + step * Double(index), end: start + step * Double(index + 1),
                    confidence: nil
                )
            }
        }
        return Array(todayWords[..<head]) + between + Array(todayWords[after...])
    }
}
