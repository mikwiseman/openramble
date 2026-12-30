import Foundation

/// An English take on its way to the second recognizer while the first one still
/// listens: who begins, when the first one may stop, and from which sound.
final class TakeWriting: @unchecked Sendable {
    let reading: EnglishWriting
    private let isWhispered: @Sendable () async -> Bool
    private let isRussian: @Sendable (String) -> Bool
    private let hearsOthers: @Sendable () async -> Bool
    /// Whether both read the same sound: nobody cleans the take, and the second one
    /// hasn't looked at it already, up to its last pause.
    private let isSameSound: Bool

    private let allowance: Duration
    private let scope: TakeScope?
    private var patience: Duration { scope?.remaining(upTo: allowance) ?? allowance }
    /// The camera of the take, for the second one. It is asked before anybody writes.
    private let eyes: EnglishEyesTake?
    private let ask: @Sendable (ASRResult) async -> EnglishEyesAnswer?
    /// Whether anybody else is in the take, so that the camera may have it.
    private let mayAsk: @Sendable () async -> Bool

    /// Whether a reading that begins now can still count.
    private let hasTime: @Sendable () -> Bool

    /// Whether a stretch as loud as these words has none of them.
    private let missesSpeech: @Sendable (ASRResult) -> Bool

    private let lock = NSLock()
    private var isCancelled = false
    private var starting: Task<Void, Never>?
    private var asking: Task<EnglishEyesAnswer?, Never>?
    private var answer: EnglishEyesAnswer?

    init(
        _ source: SecondEarSource, samples: [Float], early: EarlyEnglish?, cleaner: (any VoiceCleanerTakeRunning)?,
        eyes: EnglishEyesTake? = nil
    ) {
        self.eyes = eyes
        isSameSound = cleaner == nil && early?.lookedAhead(of: samples) == nil
        scope = source.scope
        hasTime = { source.hasTime(for: samples.count, early: early) }
        missesSpeech = { !UnheardSpeech.stretches(in: samples, words: $0.words).isEmpty }
        allowance = source.leadingEnglish?.patience ?? .zero
        isWhispered = { await DictationController.isWhispered(samples, by: source) }
        isRussian = { source.language(of: $0) == .russian }
        hearsOthers = { await cleaner?.hearsOthers(samples) ?? false }
        let reading = EnglishWriting(source, samples: samples, early: early, cleaner: cleaner) {
            guard let cleaner, cleaner.isOwnerValid else { return nil }
            return await cleaner.mix(samples)
        }
        self.reading = reading
        ask = { first in await eyes?.answer(samples, first: first, by: source, cleaner: cleaner) { await reading.sound() } }
        mayAsk = {
            guard eyes != nil, let leading = source.leadingEnglish else { return false }
            return await EnglishEyesTake.voice(in: samples, by: leading, scope: source.scope) != nil
        }
    }

    /// The first one has heard the take, but may listen again. A whispered take
    /// has its own way. Where somebody else speaks, too, the words to hold the
    /// second one's text against are the last ones and not these: counted on
    /// practice takes, 5.6 wrong words of 100 instead of 6.6 with a stranger near.
    /// - Parameter isMeasure: false where these are not the words to hold it against,
    ///   whoever speaks.
    func begin(_ first: ASRResult, isMeasure: Bool = true) {
        lock.withLock {
            guard !isCancelled, starting == nil, scope?.remaining() != .zero, hasTime() else { return }
            let asking = asked(first)
            let looksOnWhisper = !isRussian(first.text)
            starting = Task(priority: .userInitiated) { [reading, isWhispered, hearsOthers, eyes] in
                if first.usedSpeakerConditioning, await isWhispered() { return reading.cancel(looksOn: looksOnWhisper) }
                if let answer = await asking?.value, eyes?.reads.isRevoked != true, answer.choice != .today {
                    // Where the mouth has no say, the Lock reads the same sound a moment later. Cut off
                    // here, it was the recorded one, with everybody in it.
                    return reading.cancel(leavesSound: true)
                }
                let hasOthers = await hearsOthers()
                reading.begin(first, isFinal: isMeasure && !hasOthers)
            }
        }
    }

    /// The camera alone, for a take in which the first one hears nobody.
    func look(_ first: ASRResult) {
        lock.withLock {
            guard !isCancelled else { return }
            _ = asked(first)
        }
    }

    /// What the camera has to say, or nothing where it isn't there in time.
    func seen() async -> EnglishEyesAnswer? {
        guard let eyes, !eyes.reads.isRevoked, let asking = lock.withLock({ isCancelled ? nil : asking }) else { return nil }
        let limit = scope?.remaining(upTo: eyes.patience) ?? eyes.patience
        guard limit > .zero, let answer = try? await withTranscriptionDeadline(limit, operation: { await asking.value }) else {
            asking.cancel()
            return nil
        }
        return eyes.reads.isRevoked ? nil : answer
    }

    /// Explicit shutdown can come after the camera has finished recording.
    func cancelCamera() {
        lock.withLock { asking }?.cancel()
    }

    /// With the lock held.
    private func asked(_ first: ASRResult) -> Task<EnglishEyesAnswer?, Never>? {
        guard !isCancelled, let eyes, asking == nil, scope?.remaining() != .zero, eyes.reads.allows(first.text) else { return asking }
        let task = Task(priority: .userInitiated) { [self] () -> EnglishEyesAnswer? in
            guard await !isWhispered(), !Task.isCancelled, let answer = await ask(first), !Task.isCancelled else { return nil }
            lock.withLock { self.answer = answer }
            return answer
        }
        asking = task
        return task
    }

    /// The first one has words and is about to listen again. With one person in the
    /// take it waits for the second one's text, which most often ends its work: two
    /// that share the graphics processor both come later.
    ///
    /// Where its words leave out speech it isn't waited for. With Voice Lock what the
    /// first one hears there only at last would be cut out of the text as a stranger's.
    private func heard(_ first: ASRResult) {
        guard !lock.withLock({ isCancelled }), scope?.remaining() != .zero else { return }
        let isMeasure = !missesSpeech(first)
        begin(first, isMeasure: isMeasure)
        guard isMeasure else { return }
        let isRead = DispatchSemaphore(value: 0)
        let waiting = Task(priority: .userInitiated) { [self] in
            if await !hearsOthers() { _ = await isWritten() }
            isRead.signal()
        }
        if isRead.wait(timeout: .now() + patience.dispatched) == .timedOut { waiting.cancel() }
    }

    /// The first one is through with the take.
    func settle(_ last: ASRResult, isFromLips: Bool = false) {
        guard !lock.withLock({ isCancelled }) else { return }
        begin(last)
        reading.settle(last, isFromLips: isFromLips)
    }

    /// Whether the second one's text stands, once that is settled.
    func isWritten() async -> Bool {
        await hasBegun()
        return await reading.isWritten()
    }

    /// The same for whoever would read the take once more. It pays to wait: most
    /// texts stand, and two that read at once both come later.
    func isWrittenSoon() async -> Bool {
        guard !lock.withLock({ isCancelled }) else { return false }
        _ = try? await withTranscriptionDeadline(patience) { await self.isWritten() }
        return reading.isAccepted
    }

    /// Nobody asks for a text before somebody has begun to write it. Until then the
    /// voices are looked at, and where that takes too long there is no text.
    func hasBegun() async {
        guard let starting = lock.withLock({ starting }) else { return }
        _ = try? await withTranscriptionDeadline(patience) { await starting.value }
    }

    /// What the recognizer is asked along with its reading of the whole take.
    var firstListen: FirstListen {
        FirstListen(
            isSameSound: isSameSound, heard: { [self] in heard($0) },
            isEnough: { [self] in scope?.remaining() != .zero && (reading.isAccepted || isSeen) },
            hasLooked: { [self] in
                guard !isSameSound, scope?.remaining() != .zero else { return }
                guard eyes != nil else { return reading.hearAhead() }
                Task(priority: .userInitiated) { [reading, mayAsk] in
                    if await mayAsk() { _ = await reading.sound() } else { reading.hearAhead() }
                }
            }
        )
    }

    /// Whether the second one's text with the camera is there, and stands.
    private var isSeen: Bool {
        eyes?.reads.isRevoked != true && lock.withLock { answer }.map { $0.choice != nil && $0.choice != .today } == true
    }

    func cancel() {
        let (starting, asking) = lock.withLock {
            isCancelled = true
            return (self.starting, self.asking)
        }
        starting?.cancel()
        asking?.cancel()
        reading.cancel()
    }
}

private extension Duration {
    var dispatched: DispatchTimeInterval {
        .nanoseconds(Int(components.seconds) * 1_000_000_000 + Int(components.attoseconds / 1_000_000_000))
    }
}
