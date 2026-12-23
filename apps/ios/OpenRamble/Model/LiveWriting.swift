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
    /// The same for a look, whose words may still change.
    @ObservationIgnored private let lookListen: Listen
    @ObservationIgnored private let polish: Polish
    @ObservationIgnored private var rule: LiveTake
    /// Audio heard and not yet kept as a piece.
    @ObservationIgnored private var waiting: [Float] = []
    @ObservationIgnored private var pieces: [Heard] = []
    /// The newest piece's audio, for a tail too short to be recognized alone.
    @ObservationIgnored private var newestPiece: [Float] = []
    @ObservationIgnored private var keptSamples = 0
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var looking = false
    /// Changes whenever the waiting audio stops being what a look looked at.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var gaveUp = false
    @ObservationIgnored private var ended = false
    @ObservationIgnored private let urgent = Urgent()

    /// The engine is given at most this much per frame of loudness.
    private static let frame = 1_600

    init(
        listen: @escaping Listen, look: Listen? = nil, polish: Polish = Polish(), rule: LiveTake = LiveTake()
    ) {
        self.listen = listen
        lookListen = look ?? listen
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
            switch rule.hear(peak: peak, count: end - start, looks: hasReader && !looking) {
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
        // A look in flight stops now: the last words are what matter.
        urgent.begin()
        let tail = waiting
        waiting = []
        if gaveUp || tail.isEmpty && keptSamples == 0 {
            await queue?.value
            return nil
        }
        if keptSamples == 0 {
            enqueue { [self] in await recognize(tail, at: 0, replacingNewest: false) }
        } else if rule.standsAlone(tail.count) {
            let offset = keptSamples
            enqueue { [self] in await recognize(tail, at: offset, replacingNewest: false) }
        } else if !tail.isEmpty {
            // Too short to be trusted alone: recognized again together with
            // the piece before it.
            let together = newestPiece + tail
            let offset = keptSamples - newestPiece.count
            enqueue { [self] in await recognize(together, at: offset, replacingNewest: true) }
        }
        newestPiece = []
        await queue?.value
        return failed ? nil : joined(pieces)
    }

    /// Waits until everything asked for so far has been recognized.
    func idle() async {
        await queue?.value
    }

    /// The take was thrown away.
    func cancel() {
        guard !ended else { return }
        ended = true
        urgent.begin()
        waiting = []
        newestPiece = []
    }

    // MARK: - Pieces and looks

    private func keep(_ count: Int) {
        let piece = Array(waiting.prefix(count))
        waiting.removeFirst(count)
        let offset = keptSamples
        keptSamples += count
        newestPiece = piece
        epoch += 1
        urgent.begin()
        enqueue { [self] in
            await recognize(piece, at: offset, replacingNewest: false)
            urgent.end()
        }
    }

    private func look(_ count: Int) {
        let snapshot = Array(waiting.prefix(count))
        let epoch = epoch
        looking = true
        enqueue { [self] in
            defer { looking = false }
            guard !ended, !urgent.isRaised, epoch == self.epoch else { return }
            guard let heard = try? await lookListen(snapshot, { [urgent] in urgent.isRaised }) else { return }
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
        epoch += 1
        waiting = []
        newestPiece = []
    }

    private func recognize(_ samples: [Float], at offset: Int, replacingNewest: Bool) async {
        guard !failed, !gaveUp else { return }
        do {
            let heard = try await listen(samples) { false }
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
            guard !ended else { return }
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

    /// Raised while something that must not wait is queued or running.
    private final class Urgent: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)

        var isRaised: Bool { count.withLock { $0 > 0 } }
        func begin() { count.withLock { $0 += 1 } }
        func end() { count.withLock { $0 -= 1 } }
    }
}
