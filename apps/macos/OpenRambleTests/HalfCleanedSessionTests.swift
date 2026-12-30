import DictationCore
import Foundation
import LocalASR
import XCTest

/// What the second recognizer is given of a take it leads or writes: half
/// cleaned, half as recorded, and never a reading of Voice 5.1. The stand-in
/// cleaner takes the other voice out as the real one does: upside down and about
/// 15 dB quieter.
final class HalfCleanedSessionTests: XCTestCase {
    private final class Cleaner: VoiceCleanerBacking, VoiceCleanerTakeBacking, @unchecked Sendable {
        let file = URL(fileURLWithPath: "/dev/null")
        private let cleaned: [Float]
        private let lock = NSLock()
        private var count = 0
        /// How many takes were begun.
        var takes: Int { lock.withLock { count } }

        init(cleaned: [Float]) { self.cleaned = cleaned }
        func owner(from _: [Float]) async -> [Float]? { nil }
        func startStreamingTake(
            owner _: [Float], pieceSeconds _: Float, afterSeconds _: Float, threads _: Int
        ) -> (any VoiceCleanerTakeBacking)? {
            lock.withLock { count += 1 }
            return self
        }
        func rest() {}
        func hear(_: [Float]) {}
        func finish(tail _: [Float]) async -> [Float]? { cleaned }
        func cleanedSoFar() async -> [Float] { Array(cleaned.prefix(12_000)) }
        func cancel() {}
    }

    /// Which sounds were looked at, by which of the two engines.
    private final class Looks: @unchecked Sendable {
        private let lock = NSLock()
        private var sounds: [[Float]] = []
        var all: [[Float]] { lock.withLock { sounds } }
        func note(_ samples: [Float]) { lock.withLock { sounds.append(samples) } }
    }

    private static func tone(_ hertz: Float, _ level: Float) -> [Float] {
        (0..<32_000).map { level * sin(2 * .pi * hertz * Float($0) / 16_000) }
    }
    private static let person = tone(200, 0.3), other = tone(440, 0.2)
    private static let recorded = zip(person, other).map(+)

    private static func found(_ likeness: Float, strangers: Int = 5) -> SpeakerConditioning? {
        SpeakerConditioning(
            ownerEmbedding: [1] + [Float](repeating: 0, count: OreSpeakerEngine.embeddingDimension - 1),
            fddt: (0..<20).flatMap { [$0 < strangers ? 0.1 : likeness, likeness, -1, 1] }
        )
    }

    private func session(
        _ cleaner: Cleaner, halves: Looks = Looks(),
        strangers: Int = 5, cleanedLikeness: Float = 0.6, looksAhead: Bool = true,
        readsWordlessTakes: Bool = false, reading: String? = nil, isValid: @escaping @Sendable () -> Bool = { true }
    ) -> VoiceCleanerSession {
        let look: @Sendable ([Float]) async -> SpeakerConditioning? = { samples in
            halves.note(samples)
            return Self.found(0.55)
        }
        return VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: isValid,
            hearTake: { _, _ in Self.found(0.5, strangers: strangers) },
            hearVoice: { _ in Self.found(0.6, strangers: strangers) },
            hearHalfCleaned: look,
            looksAhead: looksAhead,
            readsWordlessTakes: readsWordlessTakes,
            scanLikeness: { samples, _ in samples.count == Self.recorded.count && samples[100] == Self.recorded[100] ? 0.5 : cleanedLikeness },
            readCleaned: { samples, voice, _ in
                if reading == nil { XCTFail("Voice 5.1 must not read here") }
                XCTAssertEqual(voice.fddt, Self.found(0.55)?.fddt, "with the Lock's numbers for that very sound")
                return ASRResult(
                    text: reading ?? "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true
                )
            }
        )
    }

    private var asTheCleanerGivesIt: Cleaner { Cleaner(cleaned: Self.person.map { $0 / -5.45 }) }

    func testThePersonComesOutUprightAndTheOtherVoiceHalfAsLoud() async {
        let halves = Looks()
        let take = session(asTheCleanerGivesIt, halves: halves)
        let found = await take.halfCleaned(Self.recorded), half = found?.sound
        XCTAssertEqual(found?.likeness, 0.6)
        let wanted = zip(Self.person, Self.other).map { $0 + $1 / 2 }
        let apart = zip(half?.samples ?? [], wanted).map { abs($0 - $1) }.max() ?? 1
        XCTAssertEqual(half?.samples.count, wanted.count)
        XCTAssertLessThan(apart, 1e-3)
        XCTAssertEqual(half?.voice.lock, Self.found(0.55)?.fddt, "the Lock's numbers are those of this very sound")
        XCTAssertEqual(halves.all, half.map { [LocalTranscriber.levelled($0.samples)] })
        XCTAssertFalse(take.touchedRecognizer)
    }

    func testItIsLookedAtBeforeAnybodyAsksAndOnlyOnce() async throws {
        let halves = Looks(), cleaner = asTheCleanerGivesIt
        let take = session(cleaner, halves: halves)
        take.takeIsOver(Self.recorded, isReadWhole: true)
        for _ in 0..<12_000 where halves.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(halves.all.count, 1)
        let half = await take.halfCleaned(Self.recorded)
        XCTAssertNotNil(half?.sound)
        XCTAssertEqual(halves.all.count, 1)
        XCTAssertEqual(cleaner.takes, 1)
    }

    /// However little of the person is left in the cleaned sound: there are no other words.
    func testATakeWithoutWordsIsReadHalfCleanedWhereThatIsInUse() async {
        let nothing = ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        let unused = await session(asTheCleanerGivesIt).finish(plainSamples: Self.recorded, plainResult: nothing)
        XCTAssertNil(unused)
        let take = session(asTheCleanerGivesIt, cleanedLikeness: 0.1, readsWordlessTakes: true, reading: "too quiet")
        let found = await take.finish(plainSamples: Self.recorded, plainResult: nothing), mix = await take.mix(Self.recorded)
        XCTAssertEqual(found?.result.text, "too quiet")
        XCTAssertEqual(found?.cleanedSamples, mix)
        XCTAssertNil(found?.lips)
        let alone = await session(asTheCleanerGivesIt, strangers: 0, readsWordlessTakes: true)
            .finish(plainSamples: Self.recorded, plainResult: nothing)
        XCTAssertNil(alone, "nobody else spoke")
    }

    /// Whoever writes the take from it needs the processor that looks at voices.
    func testWhereItIsWrittenTheVoicesWaitUntilSomebodyAsks() async throws {
        let halves = Looks(), take = session(asTheCleanerGivesIt, halves: halves, looksAhead: false)
        take.takeIsOver(Self.recorded, isReadWhole: true)
        let mix = await take.mix(Self.recorded)
        XCTAssertNotNil(mix)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(halves.all, [])
        let half = await take.halfCleaned(Self.recorded)
        XCTAssertEqual(half?.sound?.voice.lock, Self.found(0.55)?.fddt)
        XCTAssertEqual(halves.all, [mix])
    }

    /// An English take is written from it where somebody else speaks, too.
    func testATakeOfOnePersonHasNone() async throws {
        let wanted = LocalTranscriber.levelled(HalfCleaned.mix(Self.recorded, with: Self.person.map { $0 / -5.45 }) ?? [])
        let cleaner = asTheCleanerGivesIt, take = session(cleaner)
        take.hear(Array(Self.recorded.prefix(16_000)))
        for _ in 0..<12_000 where cleaner.takes == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(cleaner.takes, 1, "while the key is held")
        take.takeIsOver(Self.recorded, isReadWhole: true)
        let mix = await take.mix(Self.recorded), hearsOthers = await take.hearsOthers(Self.recorded)
        XCTAssertEqual(mix, wanted)
        XCTAssertTrue(hearsOthers)
        XCTAssertEqual(cleaner.takes, 1)
        // Too short for a look while it was spoken, and cleaned all the same.
        let short = await session(asTheCleanerGivesIt).mix(Self.recorded)
        XCTAssertEqual(short, wanted)

        let idle = asTheCleanerGivesIt, alone = session(idle, strangers: 0)
        alone.hear(Array(Self.recorded.prefix(16_000)))
        alone.takeIsOver(Self.recorded, isReadWhole: true)
        let nothing = await alone.mix(Self.recorded), hearsNobody = await !alone.hearsOthers(Self.recorded)
        XCTAssertNil(nothing)
        XCTAssertTrue(hearsNobody)
        XCTAssertEqual(idle.takes, 0, "nobody has to work for it")
        let given = session(asTheCleanerGivesIt)
        given.cancel()
        let cancelled = await given.mix(Self.recorded)
        XCTAssertNil(cancelled)
    }

    func testAStretchIsThereBeforeTheTakeIsOver() async throws {
        let cleaner = asTheCleanerGivesIt
        let take = session(cleaner)
        let early = await take.mixSoFar(0..<8_000)
        XCTAssertNil(early, "nothing was said yet")
        take.hear(Array(Self.recorded.prefix(20_000)))
        for _ in 0..<12_000 where cleaner.takes == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let mix = await take.mixSoFar(4_000..<12_000)
        let wanted = zip(Self.person, Self.other).map { $0 + $1 / 2 }[4_000..<12_000]
        XCTAssertEqual(mix?.count, 8_000)
        XCTAssertLessThan(zip(mix ?? [], wanted).map { abs($0 - $1) }.max() ?? 1, 1e-3)
        let tooFar = await take.mixSoFar(4_000..<12_001)
        XCTAssertNil(tooFar)
        take.takeIsOver(Self.recorded, isReadWhole: true)
        let late = await take.mixSoFar(4_000..<12_000)
        XCTAssertNil(late, "now there is the whole one")
    }

    func testTheTakeStaysAsRecordedWhereCleaningWouldNotHelp() async {
        let alone = asTheCleanerGivesIt
        let nobodyElse = await session(alone, strangers: 2).halfCleaned(Self.recorded)
        XCTAssertNil(nobodyElse)
        XCTAssertEqual(alone.takes, 0, "one voice alone is not even cleaned")
        let wrongVoice = await session(asTheCleanerGivesIt, cleanedLikeness: 0.4).halfCleaned(Self.recorded)
        XCTAssertEqual(wrongVoice, .init(sound: nil, likeness: 0.4), "the cleaned sound is less like the person")
        let silence = await session(Cleaner(cleaned: [Float](repeating: 0, count: 32_000))).halfCleaned(Self.recorded)
        XCTAssertNil(silence)
        let deleted = await session(asTheCleanerGivesIt, isValid: { false }).halfCleaned(Self.recorded)
        XCTAssertNil(deleted)
        let given = session(asTheCleanerGivesIt)
        given.cancel()
        let cancelled = await given.halfCleaned(Self.recorded)
        XCTAssertNil(cancelled)
    }
}
