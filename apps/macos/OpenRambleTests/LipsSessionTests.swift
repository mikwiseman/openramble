import DictationCore
import Foundation
import LocalASR
import XCTest

/// Which takes the cleaner's session has read with what the camera saw, from
/// which sound, and what it says about them. Every sentence is invented.
final class LipsSessionTests: XCTestCase {
    private final class Cleaner: VoiceCleanerBacking, VoiceCleanerTakeBacking, @unchecked Sendable {
        let file = URL(fileURLWithPath: "/dev/null")
        private let lock = NSLock()
        private var tails: [Int] = []
        private var takeCount = 0
        private var cancelled = false
        private var heardSamples = 0
        /// How many streaming takes were begun.
        var takes: Int { lock.withLock { takeCount } }
        /// How many samples were still to be cleaned after the key, for each take.
        var ends: [Int] { lock.withLock { tails } }
        var wasCancelled: Bool { lock.withLock { cancelled } }
        var heardTotal: Int { lock.withLock { heardSamples } }
        func owner(from _: [Float]) async -> [Float]? { nil }
        func startStreamingTake(
            owner _: [Float], pieceSeconds _: Float, afterSeconds _: Float, threads _: Int
        ) -> (any VoiceCleanerTakeBacking)? {
            lock.withLock { takeCount += 1 }
            return self
        }
        func rest() {}
        func hear(_ samples: [Float]) { lock.withLock { heardSamples += samples.count } }
        func cleanedSoFar() async -> [Float] { [] }
        func finish(tail: [Float]) async -> [Float]? {
            let total = lock.withLock { () -> Int in
                tails.append(tail.count)
                return max(OreVoiceCleaner.minimumTakeSamples, heardSamples + tail.count)
            }
            return Array(LipsSessionTests.recorded.prefix(total)).map { $0 / 4 }
        }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        @discardableResult func increment() -> Int { lock.withLock { n += 1; return n } }
    }

    /// Every reading of Voice 5.1: the sound, the Lock's numbers and what was seen.
    private final class Readings: @unchecked Sendable {
        struct Reading { let samples: [Float], rows: [Float], hints: EncoderHints? }
        private let lock = NSLock()
        private var list: [Reading] = []
        var all: [Reading] { lock.withLock { list } }
        func note(_ reading: Reading) { lock.withLock { list.append(reading) } }
    }

    private static let recorded: [Float] = (0..<32_000).map { 0.3 * sin(2 * .pi * 200 * Float($0) / 16_000) }
    private static let words = "we should call the printer tomorrow"
    private static let hints = EncoderHints(dimension: 2, values: [Float](repeating: 1, count: 50))
    private static let plain = ASRResult(
        text: "we should call the painter tomorrow", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true
    )
    private static let nothing = ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)

    private static func look(_ likeness: Float, strangers: Int = 0, door: Float? = nil, isWhispered: Bool = false) -> SpeakerConditioning? {
        var look = SpeakerConditioning(
            ownerEmbedding: [1] + [Float](repeating: 0, count: OreSpeakerEngine.embeddingDimension - 1),
            fddt: (0..<20).flatMap { [$0 < strangers ? 0.1 : likeness, likeness, -1, 1] }
        )
        look?.eyesDoor = door
        look?.usedWhisperedMark = isWhispered
        return look
    }

    private var cleaner = Cleaner()
    private var readings = Readings()

    /// `door` is the look's own score, `strangers` how many of twenty steps are
    /// somebody else's.
    private func session(
        door: Float? = 0.2, strangers: Int = 0, isWhispered: Bool = false, seesMouth: Bool = true,
        text: String = words, isLocked: Bool = true, cleanedLikeness: Float = 0.6
    ) -> VoiceCleanerSession {
        let cleaner = Cleaner(), readings = Readings()
        (self.cleaner, self.readings) = (cleaner, readings)
        return VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in Self.look(0.5, strangers: strangers, door: door, isWhispered: isWhispered) },
            hearVoice: { _ in Self.look(0.6) },
            hearHalfCleaned: { _ in Self.look(0.55) },
            seesMouth: seesMouth,
            scanLikeness: { samples, _ in samples[100] == Self.recorded[100] ? 0.5 : cleanedLikeness },
            readCleaned: { samples, look, _ in
                readings.note(.init(samples: samples, rows: look.fddt, hints: RecognitionHints.current))
                return ASRResult(text: text, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: isLocked)
            }
        )
    }

    private func finish(
        _ session: VoiceCleanerSession, _ plain: ASRResult = LipsSessionTests.plain, hints: EncoderHints? = LipsSessionTests.hints
    ) async -> CleanedTakeReading? {
        await RecognitionHints.$current.withValue(hints) {
            await session.finish(plainSamples: Self.recorded, plainResult: plain)
        }
    }

    /// The half cleaned take, at the usual loudness, with the Lock's numbers of
    /// that very sound.
    func testEitherDoorHasTheMixReadWithWhatWasSeen() async throws {
        for (door, strangers) in [(0.2, 0), (0.6, 5), (nil, 5), (0.2, 5)] as [(Float?, Int)] {
            let read = await finish(session(door: door, strangers: strangers))
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertEqual(read?.lips, .init(door: door))
            let reading = try XCTUnwrap(readings.all.first)
            XCTAssertEqual(readings.all.count, 1)
            XCTAssertEqual(reading.hints, Self.hints)
            XCTAssertEqual(reading.rows, Self.look(0.55)?.fddt)
            let mix = LocalTranscriber.levelled(HalfCleaned.mix(Self.recorded, with: Self.recorded.map { $0 / 4 }) ?? [])
            XCTAssertEqual(reading.samples, mix)
            XCTAssertEqual(read?.cleanedSamples, mix)
        }
    }

    func testWithBothDoorsShutNothingIsRead() async {
        for door: Float? in [0.33, 0.6, nil] {
            let read = await finish(session(door: door, strangers: 2))
            XCTAssertNil(read)
            XCTAssertTrue(readings.all.isEmpty)
        }
        let unseen = await finish(session(seesMouth: false))
        XCTAssertNil(unseen, "that door is only there with a camera")
        XCTAssertTrue(readings.all.isEmpty)
    }

    /// Whatever the lips read is the answer: the owner may have said nothing.
    func testTheirWordsAreNotAskedWhetherTheyFit() async {
        for text in ["", "something else altogether was said in this take by its owner"] {
            let read = await finish(session(text: text, cleanedLikeness: 0.1))
            XCTAssertEqual(read?.result.text, text)
        }
        let empty = await finish(session(), Self.nothing)
        XCTAssertEqual(empty?.result.text, Self.words, "where the plain reading heard nobody")
        let unlocked = await finish(session(isLocked: false))
        XCTAssertNil(unlocked, "read without the Lock it would bring strangers back")
    }

    /// The camera was late, or saw nobody: as without one.
    func testWithoutWhatWasSeenItIsTheCleanersOwnTake() async {
        let hard = await finish(session(), hints: nil)
        XCTAssertNil(hard, "nobody else speaks in it")
        XCTAssertTrue(readings.all.isEmpty)
        let others = await finish(session(strangers: 5), hints: nil)
        XCTAssertEqual(others?.result.text, Self.words)
        XCTAssertNil(others?.lips)
        XCTAssertNil(readings.all.first?.hints)
        let farther = await finish(session(strangers: 5, cleanedLikeness: 0.4), hints: nil)
        XCTAssertNil(farther)
        let empty = await finish(session(strangers: 5), Self.nothing, hints: nil)
        XCTAssertNil(empty)
    }

    func testAWhisperIsNeverReadWithIt() async {
        let alone = await finish(session(isWhispered: true))
        XCTAssertNil(alone)
        let others = await finish(session(strangers: 5, isWhispered: true))
        XCTAssertEqual(others?.result.text, Self.words)
        XCTAssertNil(others?.lips)
        XCTAssertEqual(readings.all.count, 1)
        XCTAssertNil(readings.all.first?.hints)
        let nothing = await finish(session(strangers: 5, isWhispered: true), Self.nothing)
        XCTAssertNil(nothing)
    }

    /// Three microphones joined after the key are another sound than the one that
    /// came in: all of it is cleaned again.
    func testAnotherSoundThanTheOneThatCameInIsCleanedFromItsStart() async throws {
        for (heard, left) in [(Array(Self.recorded.prefix(20_000)), 12_000), ([Float](repeating: 0.1, count: 20_000), 32_000)] {
            let session = session(strangers: 5)
            session.hear(heard)
            session.takeIsOver(Self.recorded, isReadWhole: true)
            let read = await finish(session)
            XCTAssertEqual(read?.result.text, Self.words)
            let last = try XCTUnwrap(cleaner.ends.last)
            XCTAssertTrue(last == left || last == 32_000, "\(last)")
            if left == 32_000 { XCTAssertEqual(cleaner.ends, [32_000]) }
        }
    }

    /// The common words let these through; the system doesn't.
    func testTheSystemKnowsWhatIsNoEnglish() {
        for text in ["wir rufen morgen in der druckerei an", "we komen morgen in de hal en dan is het klaar of was het toch laat"] {
            XCTAssertTrue(EyesDoor.isEnglish(text), text)
            XCTAssertFalse(SecondEars.isEnglish(text), text)
        }
        for text in ["Yes.", Self.words] { XCTAssertTrue(SecondEars.isEnglish(text), text) }
    }

    // MARK: - Key-hold work-ahead gating with camera on (JOB-3 Commit 1)

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<12_000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Owner alone in a quiet room must not start the voice cleaner while the key
    /// is held or at key-up, even when the camera is on.
    func testOwnerAloneInQuietRoomDoesNotStartCleanerWhileKeyIsHeldOrAtKeyUp() async {
        let cleaner = Cleaner(), checks = Counter()
        let take = VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in Self.look(0.7, strangers: 0, door: 0.65) },
            hearVoice: { _ in
                checks.increment()
                return Self.look(0.7, strangers: 0, door: 0.65)
            },
            hearHalfCleaned: { _ in Self.look(0.65) },
            seesMouth: true,
            looksAhead: false,
            scanLikeness: { _, _ in 0.7 },
            readCleaned: { _, _, _ in
                XCTFail("owner alone must never re-read cleaned audio")
                return Self.plain
            }
        )
        take.hear(Array(Self.recorded.prefix(16_000)))
        await waitUntil { checks.value >= 1 }
        take.hear(Array(Self.recorded[16_000..<24_000]))
        await waitUntil { checks.value >= 2 }
        XCTAssertEqual(cleaner.takes, 0, "owner alone in quiet room must not start cleaner while key is held")

        take.takeIsOver(Self.recorded, isReadWhole: true)
        let mix = await take.mix(Self.recorded)
        let read = await finish(take)
        XCTAssertNil(mix, "owner alone must read plain sound, not cleaned mix")
        XCTAssertNil(read)
        XCTAssertEqual(cleaner.takes, 0, "owner alone must never start cleaner at key-up either")
    }

    /// With camera on, another voice starts the cleaner during key-hold so only the
    /// trailing tail remains at key-up (even when looksAhead is false); an open
    /// EyesDoor with no other voice does not trigger speculative hold cleaning,
    /// cleans at key-up instead, and whispers stay off.
    func testStrangerStartsCleanerDuringKeyHoldAndEyesDoorOnlyCleansAtKeyUp() async throws {
        // 1. Another voice detected during hold starts cleaner while key is held.
        do {
            let cleaner = Cleaner()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.6, strangers: 5, door: 0.6) },
                hearVoice: { _ in Self.look(0.6, strangers: 5, door: 0.6) },
                hearHalfCleaned: { _ in Self.look(0.55) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            take.hear(Array(Self.recorded.prefix(16_000)))
            await waitUntil { cleaner.takes == 1 }
            XCTAssertEqual(cleaner.takes, 1, "stranger must start cleaner while key is held")
            take.hear(Array(Self.recorded[16_000..<24_000]))
            take.takeIsOver(Self.recorded, isReadWhole: true)
            let mix = await take.mix(Self.recorded)
            XCTAssertNotNil(mix)
            XCTAssertEqual(cleaner.ends, [8_000], "only the 0.5 s tail remains at key-up")
            let read = await finish(take)
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertEqual(cleaner.takes, 1)
        }

        // 2. Open EyesDoor with no other voice does NOT start cleaner during hold
        //    (quiet room must never false-trigger), and cleans at key-up for lips.
        do {
            let cleaner = Cleaner(), checks = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 0, door: 0.2) },
                hearVoice: { _ in
                    checks.increment()
                    return Self.look(0.5, strangers: 0, door: 0.2)
                },
                hearHalfCleaned: { _ in Self.look(0.55) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            take.hear(Array(Self.recorded.prefix(16_000)))
            await waitUntil { checks.value >= 1 }
            XCTAssertEqual(cleaner.takes, 0, "no other voice heard -> must not start cleaner while key is held")
            take.hear(Array(Self.recorded[16_000..<24_000]))
            take.takeIsOver(Self.recorded, isReadWhole: true)
            let mix = await take.mix(Self.recorded)
            XCTAssertNotNil(mix, "open EyesDoor still supplies half-cleaned mix at key-up")
            let read = await finish(take)
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertEqual(cleaner.takes, 1)
            XCTAssertEqual(cleaner.ends, [32_000])
        }

        // 3. Whispered take with open EyesDoor and no stranger does NOT clean at all.
        do {
            let cleaner = Cleaner(), checks = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 0, door: 0.2, isWhispered: true) },
                hearVoice: { _ in
                    checks.increment()
                    return Self.look(0.5, strangers: 0, door: 0.2, isWhispered: true)
                },
                hearHalfCleaned: { _ in Self.look(0.55) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in Self.plain }
            )
            take.hear(Array(Self.recorded.prefix(16_000)))
            await waitUntil { checks.value >= 1 }
            XCTAssertEqual(cleaner.takes, 0, "whisper must not start cleaner during hold")
            take.takeIsOver(Self.recorded, isReadWhole: true)
            let mix = await take.mix(Self.recorded)
            let read = await finish(take)
            XCTAssertNil(mix, "whispered take with no stranger has no cleaned mix")
            XCTAssertNil(read)
            XCTAssertEqual(cleaner.takes, 0)
        }
    }

    /// A transient live blip that started the cleaner is cancelled once the whole
    /// take shows both doors shut.
    func testFalseAlarmLiveTriggerIsCancelledWhenWholeTakeDoorsAreShut() async {
        let cleaner = Cleaner()
        let take = VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in Self.look(0.7, strangers: 0, door: 0.65) },
            hearVoice: { _ in Self.look(0.5, strangers: 5, door: 0.6) },
            hearHalfCleaned: { _ in Self.look(0.55) },
            seesMouth: true,
            looksAhead: false,
            scanLikeness: { _, _ in 0.6 },
            readCleaned: { _, _, _ in Self.plain }
        )
        take.hear(Array(Self.recorded.prefix(16_000)))
        await waitUntil { cleaner.takes == 1 }
        take.takeIsOver(Self.recorded, isReadWhole: true)
        let read = await finish(take)
        XCTAssertNil(read)
        XCTAssertTrue(cleaner.wasCancelled, "wasted cleaner take must be cancelled when both doors are shut")
    }

    /// Cancelled take, take under a second, and mid-take microphone switch (owner
    /// invalidated) never hang or leak cleaner takes with camera on.
    func testCancelledSubSecondAndMidTakeMicChangeWithCameraOn() async {
        // (a) Cancelled mid-hold cancels active cleaner take cleanly.
        do {
            let cleaner = Cleaner()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearVoice: { _ in Self.look(0.5, strangers: 5, door: 0.2) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in Self.plain }
            )
            take.hear(Array(Self.recorded.prefix(16_000)))
            await waitUntil { cleaner.takes == 1 }
            take.cancel()
            XCTAssertTrue(cleaner.wasCancelled)
            let read = await finish(take)
            XCTAssertNil(read)
        }

        // (b) Take under a second (0.5 s = 8,000 samples < 16,000 firstCheckSamples).
        do {
            let short = Array(Self.recorded.prefix(8_000))
            let quietCleaner = Cleaner()
            let quietTake = VoiceCleanerSession(
                lookUp: { (quietCleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.7, strangers: 0, door: 0.65) },
                hearVoice: { _ in Self.look(0.7, strangers: 0, door: 0.65) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in Self.plain }
            )
            quietTake.hear(short)
            quietTake.takeIsOver(short, isReadWhole: true)
            let quietRes = await RecognitionHints.$current.withValue(Self.hints) {
                await quietTake.finish(plainSamples: short, plainResult: Self.plain)
            }
            XCTAssertNil(quietRes)
            XCTAssertEqual(quietCleaner.takes, 0)

            let loudCleaner = Cleaner()
            let loudTake = VoiceCleanerSession(
                lookUp: { (loudCleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearVoice: { _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearHalfCleaned: { _ in Self.look(0.55) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 0.5, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            loudTake.hear(short)
            XCTAssertEqual(loudCleaner.takes, 0, "sub-second take does not run live check")
            loudTake.takeIsOver(short, isReadWhole: true)
            let loudRes = await RecognitionHints.$current.withValue(Self.hints) {
                await loudTake.finish(plainSamples: short, plainResult: Self.plain)
            }
            XCTAssertEqual(loudRes?.result.text, Self.words)
            XCTAssertEqual(loudCleaner.takes, 1)
        }

        // (c) Mid-take microphone change invalidating owner cancels active cleaner take cleanly.
        do {
            final class Validity: @unchecked Sendable {
                private let lock = NSLock()
                private var ok = true
                var isValid: Bool { lock.withLock { ok } }
                func invalidate() { lock.withLock { ok = false } }
            }
            let cleaner = Cleaner(), validity = Validity()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { validity.isValid },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearVoice: { _ in Self.look(0.5, strangers: 5, door: 0.2) },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in Self.plain }
            )
            take.hear(Array(Self.recorded.prefix(16_000)))
            await waitUntil { cleaner.takes == 1 }
            validity.invalidate()
            take.hear(Array(Self.recorded[16_000..<20_000]))
            XCTAssertTrue(cleaner.wasCancelled, "mic switch invalidating owner must cancel active cleaner")
            let mix = await take.mix(Self.recorded)
            let read = await finish(take)
            XCTAssertNil(mix)
            XCTAssertNil(read)
        }
    }

    // MARK: - Overlap half's voice with plain words & skip wasted nearness (JOB-3 Commit 3)

    /// With camera on, `half's voice` (`hearHalfCleaned`) starts eagerly right after
    /// cleaning completes inside `takeIsOver` (overlapping plain `words`), even when
    /// `looksAhead == false` or `door == nil`; speculative `nearness` (`hearVoice` +
    /// `scanLikeness` on the cleaned sound) is skipped because lips readings never use it.
    func testHalfsVoiceOverlapsWithPlainWordsAndSkipsWastedNearnessWhenCameraIsOn() async throws {
        for (looksAhead, door) in [(false, Float?(0.2)), (false, nil), (true, Float?(0.2))] {
            let cleaner = Cleaner(), halfVoices = Counter(), nearnessVoices = Counter(), scans = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: door) },
                hearVoice: { _ in
                    nearnessVoices.increment()
                    return Self.look(0.6, strangers: 5, door: door)
                },
                hearHalfCleaned: { _ in
                    halfVoices.increment()
                    return Self.look(0.55)
                },
                seesMouth: true,
                looksAhead: looksAhead,
                scanLikeness: { samples, _ in
                    scans.increment()
                    return samples[100] == Self.recorded[100] ? 0.5 : 0.6
                },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            take.takeIsOver(Self.recorded, isReadWhole: true)
            await waitUntil { halfVoices.value == 1 }
            XCTAssertEqual(halfVoices.value, 1, "half's voice must start eagerly during plain words (looksAhead=\(looksAhead), door=\(String(describing: door)))")
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertEqual(nearnessVoices.value, 0, "must not waste a speculative nearness hearVoice GPU pass when camera is on")
            XCTAssertEqual(scans.value, 0, "must not run speculative scanLikeness when camera is on")

            let read = await finish(take)
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertEqual(halfVoices.value, 1, "half's voice must be reused, never computed twice")
            XCTAssertEqual(nearnessVoices.value, 0, "lips reading with hints never needs nearness")
            XCTAssertEqual(scans.value, 0)
        }
    }

    /// When camera hints turn out missing/late at finish, `nearness` still computes
    /// lazily and returns the exact same cleaned reading; with camera OFF and
    /// `looksAhead == false`, both wait lazily as before.
    func testNearnessStillRunsLazilyWhenHintsAreMissingAndCameraOffIsUnchanged() async throws {
        // 1. Camera ON, hints missing -> nearness runs lazily at finish and produces exact same text.
        do {
            let cleaner = Cleaner(), halfVoices = Counter(), nearnessVoices = Counter(), scans = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.6) },
                hearVoice: { _ in
                    nearnessVoices.increment()
                    return Self.look(0.6)
                },
                hearHalfCleaned: { _ in
                    halfVoices.increment()
                    return Self.look(0.55)
                },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { samples, _ in
                    scans.increment()
                    return samples[100] == Self.recorded[100] ? 0.5 : 0.65
                },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            take.takeIsOver(Self.recorded, isReadWhole: true)
            await waitUntil { halfVoices.value == 1 }
            XCTAssertEqual(nearnessVoices.value, 0)

            let read = await finish(take, hints: nil)
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertNil(read?.lips)
            XCTAssertEqual(halfVoices.value, 1)
            XCTAssertEqual(nearnessVoices.value, 1, "missing hints must fall back to nearness lazily")
            XCTAssertEqual(scans.value, 2)
        }

        // 2. Camera OFF with looksAhead == false -> neither starts eagerly (zero change with camera off).
        do {
            let cleaner = Cleaner(), halfVoices = Counter(), nearnessVoices = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearVoice: { _ in
                    nearnessVoices.increment()
                    return Self.look(0.6)
                },
                hearHalfCleaned: { _ in
                    halfVoices.increment()
                    return Self.look(0.55)
                },
                seesMouth: false,
                looksAhead: false,
                scanLikeness: { samples, _ in samples[100] == Self.recorded[100] ? 0.5 : 0.65 },
                readCleaned: { _, _, _ in Self.plain }
            )
            take.takeIsOver(Self.recorded, isReadWhole: true)
            let mix = await take.mix(Self.recorded)
            XCTAssertNotNil(mix)
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertEqual(halfVoices.value, 0, "camera off + looksAhead false must stay lazy")
            XCTAssertEqual(nearnessVoices.value, 0)
            take.cancel()
        }
    }

    /// Sub-second take, cancelled take, and whispered take with camera on do not hang
    /// or trigger wasted nearness/half's voice work.
    func testHalfsVoiceOverlapEdgeCasesCancelSubSecondAndWhisper() async throws {
        // Whisper with strangers + camera on + looksAhead false -> no eager half's voice (whisper is not read with lips).
        do {
            let cleaner = Cleaner(), halfVoices = Counter(), nearnessVoices = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2, isWhispered: true) },
                hearVoice: { _ in
                    nearnessVoices.increment()
                    return Self.look(0.6)
                },
                hearHalfCleaned: { _ in
                    halfVoices.increment()
                    return Self.look(0.55)
                },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { samples, _ in samples[100] == Self.recorded[100] ? 0.5 : 0.65 },
                readCleaned: { _, _, _ in Self.plain }
            )
            take.takeIsOver(Self.recorded, isReadWhole: true)
            let mix = await take.mix(Self.recorded)
            XCTAssertNotNil(mix)
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertEqual(halfVoices.value, 0, "whispered take with looksAhead=false must not eagerly run half's voice")
            XCTAssertEqual(nearnessVoices.value, 0)
            take.cancel()
        }

        // Sub-second (0.5 s) stranger take with camera on -> half's voice overlaps and finish succeeds without nearness.
        do {
            let short = Array(Self.recorded.prefix(8_000))
            let cleaner = Cleaner(), halfVoices = Counter(), nearnessVoices = Counter()
            let take = VoiceCleanerSession(
                lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
                isOwnerStillValid: { true },
                hearTake: { _, _ in Self.look(0.5, strangers: 5, door: 0.2) },
                hearVoice: { _ in
                    nearnessVoices.increment()
                    return Self.look(0.6)
                },
                hearHalfCleaned: { _ in
                    halfVoices.increment()
                    return Self.look(0.55)
                },
                seesMouth: true,
                looksAhead: false,
                scanLikeness: { _, _ in 0.6 },
                readCleaned: { _, _, _ in
                    ASRResult(text: Self.words, audioDuration: 0.5, processingDuration: 0, usedSpeakerConditioning: true)
                }
            )
            take.hear(short)
            take.takeIsOver(short, isReadWhole: true)
            await waitUntil { halfVoices.value == 1 }
            let read = await RecognitionHints.$current.withValue(Self.hints) {
                await take.finish(plainSamples: short, plainResult: Self.plain)
            }
            XCTAssertEqual(read?.result.text, Self.words)
            XCTAssertEqual(halfVoices.value, 1)
            XCTAssertEqual(nearnessVoices.value, 0)
        }
    }

    // MARK: - Owner-alone doors-shut fast path (JOB-3 Commit 6)

    func testIsKnownNotToCleanBecomesTrueOnlyWhenWholeTakeDoorsAreShut() async {
        // 1. Quiet owner-alone take -> false before takeIsOver, true once look proves both doors shut.
        let alone = session(door: 0.65, strangers: 0, seesMouth: true)
        XCTAssertFalse(alone.isKnownNotToClean)
        alone.takeIsOver(Self.recorded, isReadWhole: true)
        await waitUntil { alone.isKnownNotToClean }
        XCTAssertTrue(alone.isKnownNotToClean, "quiet owner-alone take must report both doors shut")
        let aloneRead = await finish(alone)
        XCTAssertNil(aloneRead)

        // 2. Stranger present -> stays false.
        let withOther = session(door: 0.65, strangers: 5, seesMouth: true)
        withOther.takeIsOver(Self.recorded, isReadWhole: true)
        let otherRead = await finish(withOther)
        XCTAssertEqual(otherRead?.result.text, Self.words)
        XCTAssertFalse(withOther.isKnownNotToClean)

        // 3. Open EyesDoor (hard-to-hear owner) -> stays false.
        let hard = session(door: 0.2, strangers: 0, seesMouth: true)
        hard.takeIsOver(Self.recorded, isReadWhole: true)
        let hardRead = await finish(hard)
        XCTAssertEqual(hardRead?.result.text, Self.words)
        XCTAssertFalse(hard.isKnownNotToClean)

        // 4. Cancelled take -> stays false, no hang.
        let cancelled = session(door: 0.65, strangers: 0, seesMouth: true)
        cancelled.cancel()
        XCTAssertFalse(cancelled.isKnownNotToClean)
    }
}
