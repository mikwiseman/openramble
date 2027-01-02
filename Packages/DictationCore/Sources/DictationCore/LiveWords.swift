import Foundation

/// Shows the words of a running take while the person still talks.
///
/// It listens beside `StreamedSegmentRecognizer` and never stands in its way.
/// Two things give it words: what that type recognizes at the pauses anyway,
/// which costs nothing more, and looks, recognitions of the last few seconds
/// made only to be read (`LiveLooks` says when). `CalmWords` puts both down.
///
/// **The take does not know about it.** Nothing here reaches the text that is
/// inserted, a look gives way as soon as a pause, a piece or the end of the
/// take needs the engine, and a look that fails is only a look less.
public final class LiveWords: @unchecked Sendable {
    /// Where the words come from.
    ///
    /// Voice Lock has no place here: with it on there is no source at all. A
    /// voice can be told apart well enough for a finished take, but not for a
    /// word half a second old. Any rule that let no stranger's word through
    /// left out a third or more of the person's own, and none could promise it.
    public struct Source: Sendable {
        /// Recognizes audio only to show it. Cancelling the task stops it.
        public typealias Look = @Sendable (_ samples: [Float]) async throws -> ASRResult

        /// When to look; nil when only the pauses may give words.
        public var looks: LiveLooks.Parameters?
        /// Whether words are shown for the whole take (`true`), or only while
        /// the person points at the small window (`false`).
        public var alwaysShows: Bool
        public var look: Look

        public init(looks: LiveLooks.Parameters?, alwaysShows: Bool = true, look: @escaping Look) {
            self.looks = looks
            self.alwaysShows = alwaysShows
            self.look = look
        }
    }

    private struct Transition {
        var looksChangedTo: Bool?
        var cancelLook: Task<Void, Never>?
        var cancelLinger: Task<Void, Never>?
        var scheduleLinger: (id: UInt64, deadline: ContinuousClock.Instant)?
        var displayUpdate: (emit: Bool, text: String?)
    }

    private static let sampleRate = 16_000.0

    private let source: Source
    private let clock: any LipDeadlineClock
    private let onLooksChange: @Sendable (Bool) -> Void
    private let show: @MainActor @Sendable (String?) -> Void
    private let lock = NSLock()
    /// Everything that puts words down, one thing at a time and in order.
    private var tail: Task<Void, Never>?
    private var look: Task<Void, Never>?
    private var lookID: UInt64 = 0
    private var linger: Task<Void, Never>?
    private var lingerID: UInt64 = 0
    private var scheduledLingerDeadline: ContinuousClock.Instant?
    private var words = CalmWords()
    private var peek: LiveWordsPeek
    private var lastLooksAllowed: Bool
    private var lastShown: String?

    public convenience init(
        source: Source,
        show: @escaping @MainActor @Sendable (String) -> Void
    ) {
        self.init(
            source: source,
            clock: ContinuousClock(),
            onLooksChange: { _ in },
            show: { if let text = $0 { show(text) } }
        )
    }

    init(
        source: Source,
        clock: any LipDeadlineClock = ContinuousClock(),
        onLooksChange: @escaping @Sendable (Bool) -> Void = { _ in },
        show: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        self.source = source
        self.clock = clock
        self.onLooksChange = onLooksChange
        self.show = show
        let peek = LiveWordsPeek(alwaysShows: source.alwaysShows)
        self.peek = peek
        self.lastLooksAllowed = peek.allowsLooks(at: clock.now)
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        switch event {
        case let .look(samples, baseOffset):
            startLook(samples, baseOffset: baseOffset)
        case .commit, .commitOverlapped, .startSpeculative:
            // The engine is needed for the take itself.
            lock.withLock { look }?.cancel()
        case .cancelSpeculative, .unbroken, .joined:
            break
        }
    }

    /// The take recognized a stretch of its audio for itself: a pause or a piece.
    public func heard(_ result: ASRResult, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            guard !peek.isStopped, peek.cover == nil else { return }
            let previous = tail
            tail = Task { [weak self] in
                await previous?.value
                await self?.putDown(result.words, in: samples, baseOffset: baseOffset, cut: false)
            }
        }
    }

    /// The pointer entered or left the small dictation window.
    @MainActor
    public func setPointed(_ pointed: Bool) {
        applyMainActor { peek, now in peek.setPointed(pointed, at: now) }
    }

    /// The setting "Show words while I talk" changed mid-take.
    @MainActor
    public func setAlwaysShows(_ alwaysShows: Bool) {
        applyMainActor { peek, now in peek.setAlwaysShows(alwaysShows, at: now) }
    }

    /// What hides live words ("Only me" or "Hide the text") changed mid-take.
    @MainActor
    public func setCover(_ cover: LivePreviewCover?) {
        applyMainActor { peek, now in peek.setCover(cover, at: now) }
    }

    /// Re-emits accumulated words if this take is already showing (e.g. after a queued take takes the foreground).
    @MainActor
    func reemitIfShowing() {
        let text: String? = lock.withLock {
            guard !peek.isStopped, peek.display == .words, !words.text.isEmpty else { return nil }
            lastShown = words.text
            return words.text
        }
        if let text { show(text) }
    }

    /// The key is up, or the take was thrown away: nothing more is shown.
    public func stop() {
        let tasks: [Task<Void, Never>?] = lock.withLock {
            peek.stop()
            lastLooksAllowed = false
            scheduledLingerDeadline = nil
            lingerID &+= 1
            lookID &+= 1
            lastShown = nil
            let running = [linger, look, tail]
            linger = nil
            look = nil
            return running
        }
        tasks.forEach { $0?.cancel() }
    }

    /// Waits until everything heard so far is put down. For tests.
    func idle() async { await lock.withLock { tail }?.value }

    @MainActor
    private func applyMainActor(_ mutate: (inout LiveWordsPeek, ContinuousClock.Instant) -> Void) {
        let transition = lock.withLock { mutateLocked(mutate) }
        execute(transition)
        if transition.displayUpdate.emit {
            show(transition.displayUpdate.text)
        }
    }

    private func expireLinger(id: UInt64) {
        let transition = lock.withLock { () -> Transition? in
            guard lingerID == id, !peek.isStopped else { return nil }
            return mutateLocked { peek, now in peek.tick(at: now) }
        }
        guard let transition else { return }
        execute(transition)
        if transition.displayUpdate.emit {
            let text = transition.displayUpdate.text
            Task { @MainActor [weak self] in self?.show(text) }
        }
    }

    private func mutateLocked(_ mutate: (inout LiveWordsPeek, ContinuousClock.Instant) -> Void) -> Transition {
        let now = clock.now
        mutate(&peek, now)
        peek.tick(at: now)

        var transition = Transition(displayUpdate: (false, nil))
        let nowAllowed = peek.allowsLooks(at: now)
        if nowAllowed != lastLooksAllowed {
            lastLooksAllowed = nowAllowed
            transition.looksChangedTo = nowAllowed
            if !nowAllowed {
                transition.cancelLook = look
                look = nil
                lookID &+= 1
            }
        }

        let wantedDeadline = peek.nextDeadline
        if wantedDeadline != scheduledLingerDeadline {
            transition.cancelLinger = linger
            linger = nil
            lingerID &+= 1
            scheduledLingerDeadline = wantedDeadline
            if let wantedDeadline {
                transition.scheduleLinger = (lingerID, wantedDeadline)
            }
        }

        if peek.display == .words {
            let text = words.text.isEmpty ? nil : words.text
            if text != lastShown {
                lastShown = text
                transition.displayUpdate = (true, text)
            }
        } else if lastShown != nil {
            lastShown = nil
            transition.displayUpdate = (true, nil)
        }
        return transition
    }

    private func execute(_ transition: Transition) {
        transition.cancelLinger?.cancel()
        transition.cancelLook?.cancel()
        if let allowed = transition.looksChangedTo {
            onLooksChange(allowed)
        }
        if let (id, deadline) = transition.scheduleLinger {
            let task = Task { [weak self, clock] in
                do {
                    try await clock.sleep(until: deadline, tolerance: nil)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.expireLinger(id: id)
            }
            let keep = lock.withLock { () -> Bool in
                guard !peek.isStopped, lingerID == id else { return false }
                linger = task
                return true
            }
            if !keep { task.cancel() }
        }
    }

    private func startLook(_ samples: [Float], baseOffset: Int) {
        lock.withLock {
            let now = clock.now
            peek.tick(at: now)
            // A Mac that has not finished the last look gets no second one, and
            // no display look runs before the first point or after linger ends.
            guard !peek.isStopped, peek.allowsLooks(at: now), look == nil else { return }
            let previous = tail
            lookID &+= 1
            let id = lookID
            let task = Task { [weak self, source] in
                await previous?.value
                if !Task.isCancelled,
                   let result = try? await source.look(samples),
                   !Task.isCancelled {
                    await self?.putDown(result.words, in: samples, baseOffset: baseOffset, cut: true)
                }
                self?.endLook(id)
            }
            look = task
            tail = task
        }
    }

    private func endLook(_ id: UInt64) {
        lock.withLock {
            if lookID == id { look = nil }
        }
    }

    private func putDown(_ heard: [ASRResult.Word], in samples: [Float], baseOffset: Int, cut: Bool) async {
        let start = Double(baseOffset) / Self.sampleRate
        let end = start + Double(samples.count) / Self.sampleRate
        let shouldShow: Bool = lock.withLock {
            guard !peek.isStopped, peek.cover == nil,
                  words.hear(heard.map { $0.moved(by: start) }, cut: cut ? end : nil)
            else { return false }
            return peek.display == .words
        }
        guard shouldShow else { return }
        await MainActor.run {
            let current: String? = lock.withLock {
                guard !peek.isStopped, peek.display == .words,
                      !words.text.isEmpty, words.text != lastShown
                else { return nil }
                lastShown = words.text
                return words.text
            }
            if let current { show(current) }
        }
    }
}

extension ASRResult.Word {
    /// The same word on a clock that began `seconds` earlier.
    func moved(by seconds: TimeInterval) -> Self {
        .init(text: text, start: start + seconds, end: end + seconds, confidence: confidence)
    }
}
