import DictationCore
import Foundation
import Observation
import os

/// Writes a take down while it is still being spoken.
///
/// The recorder hands over the audio as it is heard, and `LiveTake` says what
/// to do with it. A look puts words on the page that may still change; a piece
/// puts words there for keeps and frees its audio. One thing is recognized at
/// a time, in the order it was asked for, and a look always gives way: to a
/// piece, and to the end of the take, so showing words never makes the person
/// wait for them.
///
/// Unless the look is the end. When only quiet followed the last breath, the
/// look at it heard everything the end would hear, and the take ends with it.
/// If it still runs, it is waited for.
///
/// **Nothing here can lose a take.** The recording is in its file whatever
/// happens in this type. If any piece fails, or the speech never pauses,
/// `finish()` answers `nil` and the owner writes the whole file, as it did
/// before words were shown as they were spoken.
@MainActor
@Observable
final class LiveWriting {
    /// What the engine heard in a whole take: its own words, before cleanup.
    struct Heard: Sendable, Equatable {
        var text: String
        var words: [ASRResult.Word]
        var usedSpeakerConditioning: Bool = false
    }

    /// Recognizes one stretch of audio. It throws `ASREngineError.cancelled`
    /// when `shouldYield` answers true while it works.
    typealias Listen = @Sendable (_ samples: [Float], _ shouldYield: @escaping @Sendable () -> Bool) async throws -> ASRResult

    /// Whether anything is said in `samples` from the sample `after` on, as
    /// the engine's speech detector hears it. `nil` when it has none.
    typealias HasSpeech = @Sendable (_ after: Int, _ samples: [Float]) async throws -> Bool?

    /// The words that are kept: every finished piece, cleaned up.
    private(set) var settled = ""
    /// The words heard so far in the piece still being spoken. They may change.
    private(set) var tentative = ""
    /// Whether anybody can see the page. Without a reader there are no looks,
    /// only pieces, which is all a recording under a locked screen needs.
    @ObservationIgnored var hasReader = true

    // Recognition can finish before a speaker check. Keep its raw result for
    // final word filtering, but never publish an unchecked preview or draft.
    typealias PreviewCheck = @MainActor ([Float], [ASRResult.Word]) async -> Bool
    @ObservationIgnored var previewCheck: PreviewCheck?
    @ObservationIgnored private var visiblePieces: [Heard] = []
    @ObservationIgnored private let listen: Listen
    /// The same for a look into speech, whose words may still change.
    @ObservationIgnored private let lookListen: Listen
    @ObservationIgnored private let hasSpeech: HasSpeech?
    @ObservationIgnored private let retryLimit: Int
    /// Hears the thinking pauses a second time, after a breath or a piece, so
    /// that a full stop in the middle of a sentence goes.
    @ObservationIgnored private let pauses: PauseListener
    @ObservationIgnored private let pausesMayRun: Switch
    /// The end of the take, when it was recognized as a piece of its own.
    @ObservationIgnored private var tail: (heard: ASRResult, samples: [Float], offset: Int)?
    @ObservationIgnored private let polish: Polish
    @ObservationIgnored private var rule: LiveTake
    /// Audio heard and not yet kept as a piece.
    @ObservationIgnored private var waiting: [Float] = []
    @ObservationIgnored private var pieces: [Heard] = []
    // The last finished read. The microphone may already have queued a newer piece.
    @ObservationIgnored private var previous: EmptyPiece.Previous?
    /// The newest piece's audio, for a tail too short to be recognized alone.
    @ObservationIgnored private var newestPiece: [Float] = []
    @ObservationIgnored private var keptSamples = 0
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// The looks being recognized: one into speech, and one at a breath.
    @ObservationIgnored private var steady: Look?
    @ObservationIgnored private var breath: Look?
    /// The look at the last breath, while only quiet has followed it.
    @ObservationIgnored private var early: Look?
    /// Changes whenever the waiting audio stops being what a look looked at.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var gaveUp = false
    @ObservationIgnored private var ended = false

    /// The engine is given at most this much per frame of loudness.
    private static let frame = 1_600

    init(
        listen: @escaping Listen, look: Listen? = nil, hasSpeech: HasSpeech? = nil,
        maxSeconds: Int = 30, polish: Polish = Polish(), rule: LiveTake = LiveTake()
    ) {
        self.listen = listen
        let mayRun = Switch()
        pausesMayRun = mayRun
        pauses = PauseListener { samples in try await listen(samples) { !mayRun.isOn } }
        lookListen = look ?? listen
        self.hasSpeech = hasSpeech
        retryLimit = maxSeconds * 16_000
        self.polish = polish
        self.rule = rule
    }

    /// Everything on the page, kept words first.
    var text: String {
        [settled, tentative].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Hears the next stretch of audio, 16 kHz mono.
    func hear(_ samples: [Float]) {
        guard !ended, !gaveUp, !samples.isEmpty else { return }
        waiting.append(contentsOf: samples)
        var start = 0
        while start < samples.count, !gaveUp {
            let end = min(start + Self.frame, samples.count)
            var peak: Float = 0
            for index in start..<end { peak = max(peak, abs(samples[index])) }
            let step = rule.hear(peak: peak, count: end - start, looks: hasReader && breath == nil, steady: steady == nil)
            if rule.ending == nil { early = nil }
            switch step {
            case let .keep(count): keep(count)
            case let .look(count): look(count)
            case .giveUp: giveUp()
            case nil: break
            }
            start = end
        }
    }

    /// Ends the take and answers with everything heard, or `nil` when the
    /// take must be written from its file instead.
    func finish() async -> Heard? {
        guard !ended else { return nil }
        ended = true
        let tail = waiting
        waiting = []
        // A look in flight stops now, unless the take ends with it: the last
        // words are what matter.
        let early = lastLook(within: tail.count)
        stopLooks()
        pausesMayRun.isOn = false
        if gaveUp || tail.isEmpty && keptSamples == 0 {
            await queue?.value
            return nil
        }
        let piece = newestPiece
        newestPiece = []
        let offset = keptSamples, nothingSaid = rule.ending == 0
        enqueue { [self] in
            // The pieces hold everything that was said. A blank one gets its
            // second chance with the quiet after it.
            let isHeard = pieces.last.map { !$0.text.isEmpty || $0.usedSpeakerConditioning } ?? false
            if nothingSaid, isHeard, await isQuiet(piece + tail, after: piece.count) { return }
            if offset == 0 || rule.standsAlone(tail.count) {
                await recognize(tail, at: offset, replacingNewest: false, early: early, isTail: true)
            } else if !tail.isEmpty {
                // Too short to be trusted alone: recognized again together with
                // the piece before it.
                await recognize(piece + tail, at: offset - piece.count, replacingNewest: true, isTail: true)
            }
        }
        await queue?.value
        return failed ? nil : await settled(joined(pieces))
    }

    /// The take without the full stops that thinking pauses put into its
    /// sentences. What nobody has heard again yet is heard now, for a short time.
    private func settled(_ take: Heard) async -> Heard {
        pausesMayRun.isOn = true
        await pauses.listenToTheEnd(
            tail?.heard, samples: tail?.samples ?? [], baseOffset: tail?.offset ?? 0, peak: rule.speech
        )
        pausesMayRun.isOn = false
        tail = nil
        let result = pauses.settled(
            ASRResult(text: take.text, words: take.words, audioDuration: 0, processingDuration: 0)
        )
        return Heard(text: result.text, words: result.words, usedSpeakerConditioning: take.usedSpeakerConditioning)
    }

    /// Hears the pauses in what was just recognized again, unless the take ends.
    private func hearPauses(in heard: ASRResult, _ samples: [Float], at offset: Int, isKept: Bool) async {
        let mayRun = pausesMayRun
        await pauses.listen(
            to: heard, samples: samples, baseOffset: offset, isKept: isKept, peak: rule.speech
        ) { mayRun.isOn }
    }

    /// Waits until everything asked for so far has been recognized.
    func idle() async {
        await queue?.value
    }

    /// The take was thrown away.
    func cancel() {
        guard !ended else { return }
        ended = true
        stopLooks()
        pausesMayRun.isOn = false
        waiting = []
        newestPiece = []
    }

    // MARK: - Pieces and looks

    private func keep(_ count: Int) {
        // The piece ends in the quiet of the last breath. If somebody listens
        // there already, or has, that is the piece.
        let early = lastLook(within: count)
        self.early = nil
        stopLooks()
        let piece = Array(waiting.prefix(count))
        waiting.removeFirst(count)
        let offset = keptSamples
        keptSamples += count
        newestPiece = piece
        epoch += 1
        enqueue { [self] in await recognize(piece, at: offset, replacingNewest: false, early: early) }
    }

    private func look(_ count: Int) {
        let snapshot = Array(waiting.prefix(count))
        let epoch = epoch
        let look = Look(count: count)
        // At a breath the look may be the end, so it is recognized as the end is.
        let listen = rule.ending == nil ? lookListen : listen
        let isBreath = rule.ending != nil, offset = keptSamples
        if !isBreath {
            steady = look
        } else {
            // A look into speech gives way: this one says all it would, and more.
            steady?.stop()
            breath = look
            early = look
        }
        enqueue { [self] in
            defer {
                if steady === look { steady = nil }
                if breath === look { breath = nil }
            }
            guard !look.isStopped else { return }
            let cut = RecognitionCut.piece(before: offset > 0, after: true)
            let result = try? await RecognitionCut.$current.withValue(cut) {
                try await listen(snapshot, { look.isStopped })
            }
            guard let heard = result else { return }
            look.heard = heard
            guard !ended, epoch == self.epoch else { return }
            if isBreath {
                enqueue { [self] in await hearPauses(in: heard, snapshot, at: offset, isKept: false) }
            }
            guard await previewCheck?(snapshot, heard.words) != false else {
                if epoch == self.epoch { tentative = "" }
                return
            }
            let polish = polish
            let text = await Task.detached { polish(heard.text, words: heard.words) }.value
            guard !ended, epoch == self.epoch else { return }
            tentative = text
        }
    }

    /// The words already shown stay on the page: they were said. Nothing
    /// more is shown, and the take is written from its file when it ends.
    private func giveUp() {
        gaveUp = true
        stopLooks()
        epoch += 1
        waiting = []
        newestPiece = []
    }

    /// The look at the last breath, if only quiet followed it and the first
    /// `count` samples waiting may be written with it. It is then waited for.
    private func lastLook(within count: Int) -> Look? {
        guard let early, early.count <= count, keptSamples == 0 || rule.standsAlone(early.count) else { return nil }
        early.isAwaited = true
        return early
    }

    /// Stops the looks that only show words.
    private func stopLooks() {
        for look in [steady, breath] where look?.isAwaited == false { look?.stop() }
    }

    /// What was already heard of `samples` at the last breath, if that is all
    /// there is. A look that heard no words is no answer.
    private func known(of samples: [Float], from early: Look?) async -> ASRResult? {
        guard let early, let heard = early.heard,
              !heard.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              await isQuiet(samples, after: early.count)
        else { return nil }
        return heard
    }

    /// Whether nothing is said in `samples` from `end` on. The rule heard no
    /// speech there, but a last word can be softer than that. So nothing may
    /// stand out from the room, the engine is asked, as on the Mac, and any
    /// answer but a clear no means the sound is recognized again.
    ///
    /// Silence can wait for a minute, more than a keyboard has the memory to
    /// hear at once, so it is asked about in stretches.
    private func isQuiet(_ samples: [Float], after end: Int) async -> Bool {
        guard SpeechSegmenter.postCutPeak(in: samples, after: end) >= rule.softest else { return true }
        var from = end
        while from < samples.count {
            let start = max(0, from - 2 * 16_000), to = min(samples.count, from + 6 * 16_000)
            let heard = Array(samples[start..<to])
            guard !SpeechSegmenter.standsOut(in: heard, after: from - start),
                  (try? await hasSpeech?(from - start, heard)) == false
            else { return false }
            from = to
        }
        return true
    }

    private func recognize(
        _ samples: [Float], at offset: Int, replacingNewest: Bool, early: Look? = nil, isTail: Bool = false
    ) async {
        guard !failed, !gaveUp else { return }
        do {
            var initial = await known(of: samples, from: early)
            if initial == nil {
                let cut = RecognitionCut.piece(before: offset > 0, after: !isTail)
                initial = try await RecognitionCut.$current.withValue(cut) {
                    try await listen(samples) { false }
                }
            }
            guard let first = initial else { return }
            let heard = try await EmptyPiece.checked(
                first, samples: samples, at: offset, after: !isTail,
                previous: replacingNewest ? nil : previous, limit: retryLimit, hasSpeechAfter: hasSpeech
            ) { [listen] audio in try await listen(audio) { false } }
            guard !gaveUp else { return }
            previous = isTail ? nil : EmptyPiece.Previous(samples, heard)
            let shift = Double(offset) / 16_000
            let piece = Heard(
                text: heard.text.trimmingCharacters(in: .whitespacesAndNewlines),
                words: heard.words.map {
                    ASRResult.Word(text: $0.text, start: $0.start + shift, end: $0.end + shift, confidence: $0.confidence)
                },
                usedSpeakerConditioning: heard.usedSpeakerConditioning
            )
            if replacingNewest, let previous = pieces.last {
                // A blank retry must not erase settled speech. Respect a
                // speaker filter on either pass, which may exclude a voice.
                if piece.text.isEmpty, !piece.usedSpeakerConditioning, !previous.usedSpeakerConditioning { return }
                pieces[pieces.count - 1] = piece
            } else {
                pieces.append(piece)
            }
            guard !isTail else {
                tail = (heard, samples, offset)
                return
            }
            guard !ended else {
                // Only remembered: the end is heard together with it.
                await hearPauses(in: heard, samples, at: offset, isKept: true)
                return
            }
            enqueue { [self] in await hearPauses(in: heard, samples, at: offset, isKept: true) }
            if await previewCheck?(samples, heard.words) != false {
                visiblePieces.append(piece)
            }
            guard !ended, !gaveUp else { return }
            let all = joined(visiblePieces)
            let polish = polish
            let text = await Task.detached { polish(all.text, words: all.words) }.value
            guard !ended, !gaveUp else { return }
            settled = text
            tentative = ""
        } catch {
            failed = true
        }
    }

    private func joined(_ pieces: [Heard]) -> Heard {
        Heard(
            text: pieces.map(\.text).filter { !$0.isEmpty }.joined(separator: " "),
            words: pieces.flatMap(\.words),
            usedSpeakerConditioning: !pieces.isEmpty && pieces.allSatisfy(\.usedSpeakerConditioning)
        )
    }

    /// One thing at a time, in the order asked.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// On until it is switched off, and asked on the engine's thread.
    private final class Switch: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: true)
        var isOn: Bool {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    /// One look at the waiting audio.
    private final class Look: Sendable {
        /// How much of the waiting audio it hears.
        let count: Int
        /// What it heard, once it has.
        @MainActor var heard: ASRResult?
        /// Whether a piece or the end of the take is written with it.
        @MainActor var isAwaited = false
        /// Asked on the engine's thread while it works.
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(count: Int) { self.count = count }

        var isStopped: Bool { stopped.withLock { $0 } }
        func stop() { stopped.withLock { $0 = true } }
    }
}
