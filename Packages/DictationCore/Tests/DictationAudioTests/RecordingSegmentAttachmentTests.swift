import DictationCore
import XCTest
@testable import DictationAudio

/// The piece between the microphone and the segmenter.
///
/// It is fed from the audio thread inside the sequenced lossless commit, so the
/// two things worth proving are that it hands back exactly the audio it was
/// given, in order, and that the count it reports at freeze is the truth — the
/// tail the controller decodes starts at that number, so a wrong one either
/// loses words or says them twice.
final class RecordingSegmentAttachmentTests: XCTestCase {
    /// A segmenter with a short segment floor, so a ten-second fixture can earn
    /// a cut. The shipped floor is far higher and is pinned by
    /// `SpeechSegmenterTests`; these tests are about the plumbing around it, not
    /// about the number.
    private var mechanism: SpeechSegmenter {
        SpeechSegmenter(
            parameters: .init(minimumPause: .milliseconds(700), minimumSegment: .seconds(4))
        )
    }

    /// Frames of the size the real tap delivers.
    private func feed(_ attachment: RecordingSegmentAttachment, _ level: Float, seconds: Double) {
        var remaining = Int(seconds * 16_000)
        while remaining > 0 {
            let count = min(2048, remaining)
            attachment.submit([Float](repeating: level, count: count))
            remaining -= count
        }
    }

    /// Frames of the size the HAL I/O proc delivers: 512 frames at 48 kHz,
    /// 170.67 samples at 16 kHz, so 171 and 170 in turn.
    private func feedCycles(_ attachment: RecordingSegmentAttachment, _ level: Float, seconds: Double) {
        var remaining = Int(seconds * 16_000)
        var cycle = 0
        while remaining > 0 {
            let count = min(cycle % 3 == 2 ? 170 : 171, remaining)
            attachment.submit([Float](repeating: level, count: count))
            remaining -= count
            cycle += 1
        }
    }

    /// Makes twice of everything, and notes what it was asked for.
    private final class Doubling: PieceJoining, @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [String] = []
        var read: [String] { lock.withLock { pieces } }
        func piece(_ heard: [Float], from start: Int, stays: Bool) -> [Float] {
            lock.withLock { pieces.append("\(start)+\(heard.count)\(stays ? "" : "?")") }
            return heard.map { $0 * 2 }
        }
    }

    /// Whoever reads a piece reads it from all the microphones, a pause behind it too.
    func testEveryPieceIsReadFromTheJoinedSound() {
        let events = CollectedEvents(), joining = Doubling()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism, liveSink: { events.append($0) })
        attachment.setEarlySound { $0.map { $0 * 3 } }
        attachment.setPieces(joining)
        feed(attachment, 0.1, seconds: 5)
        feed(attachment, 0, seconds: 1)
        feed(attachment, 0.1, seconds: 5)
        feed(attachment, 0, seconds: 0.5)
        let left = attachment.drainConsumedSampleCount()
        XCTAssertGreaterThan(left, 5 * 16_000)
        var kinds: [String] = []
        for event in events.events {
            switch event {
            case let .startSpeculative(samples, base):
                kinds.append("pause")
                XCTAssertEqual(samples.max() ?? 0, base == 0 ? 0.3 : 0.2, accuracy: 1e-6, "the first may end a take that is joined as a whole")
            case let .joined(samples, base):
                kinds.append("joined")
                XCTAssertEqual([base, samples.count], [0, left])
                XCTAssertEqual(samples.max() ?? 0, 0.2, accuracy: 1e-6)
            case let .commit(samples):
                kinds.append("piece")
                XCTAssertEqual(samples.count, left)
                XCTAssertEqual(samples.max() ?? 0, 0.2, accuracy: 1e-6)
            default: break
            }
        }
        XCTAssertEqual(kinds, ["pause", "joined", "piece", "pause"])
        XCTAssertEqual(joining.read.first, "0+\(left)")
        XCTAssertEqual(joining.read.last?.hasPrefix("\(left)+"), true)
        XCTAssertEqual(joining.read.last?.last, "?")
    }

    /// Nobody pauses, so nothing leaves. The take is joined on its way all the same, or
    /// all of it would have to be when the key goes up. Whoever reads ahead gets it once
    /// it is longer than what is joined as a whole, without a hole and nothing twice.
    func testUnbrokenSpeechIsJoinedOnItsWay() {
        let joining = Doubling(), events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism, liveSink: { events.append($0) })
        attachment.setPieces(joining)
        feed(attachment, 0.1, seconds: 29)
        _ = attachment.retainedSampleCount
        XCTAssertGreaterThanOrEqual(joining.read.count, 2)
        XCTAssertEqual(events.events.count, 0, "all of it may still be joined at once")
        feed(attachment, 0.1, seconds: 40)
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0)
        var end = 0
        for event in events.events {
            guard case let .joined(samples, base) = event else { return XCTFail("\(event)") }
            XCTAssertEqual(base, end)
            XCTAssertTrue(samples.allSatisfy { $0 == 0.2 })
            if base > 0 { XCTAssertTrue((6 * 16_000...12 * 16_000).contains(samples.count), "\(samples.count)") }
            end += samples.count
        }
        XCTAssertGreaterThanOrEqual(end, 57 * 16_000)
    }

    /// The pause rule was measured on frames of about 100 ms, and a frame
    /// holding any speech counts as speech, so those frames are part of what
    /// "700 ms" means. Fed 10.7 ms cycles one by one, the same rule cut at
    /// pauses it never cut before. Grouped back into blocks of at least 90 ms,
    /// a 750 ms pause stays uncut whatever the alignment, and a real pause
    /// still earns its cut.
    func testTheIOProcsShortCyclesCutAtThePausesTheEngineFramesDid() {
        let short = Collected()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism)
        attachment.setSink { short.append($0) }
        feedCycles(attachment, 0.5, seconds: 5)
        feedCycles(attachment, 0, seconds: 0.75)
        feedCycles(attachment, 0.5, seconds: 3)
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0, "a 750 ms pause carries no cut")
        XCTAssertTrue(short.segments.isEmpty)

        let real = Collected()
        let realAttachment = RecordingSegmentAttachment(segmenter: mechanism)
        realAttachment.setSink { real.append($0) }
        feedCycles(realAttachment, 0.5, seconds: 5)
        feedCycles(realAttachment, 0, seconds: 1.2)
        feedCycles(realAttachment, 0.5, seconds: 3)
        let consumed = realAttachment.drainConsumedSampleCount()
        XCTAssertEqual(real.segments.count, 1, "a real pause still earns its cut")
        XCTAssertEqual(real.segments.first?.count, consumed)
    }

    func testWithoutASinkNothingIsSegmentedAtAll() {
        let attachment = RecordingSegmentAttachment()
        feed(attachment, 0.5, seconds: 30)
        feed(attachment, 0, seconds: 2)
        XCTAssertEqual(
            attachment.drainConsumedSampleCount(), 0,
            "a capture nobody asked to segment must behave exactly as it did before"
        )
    }

    func testSegmentsCarryTheAudioTheyWereGivenAndTheCountMatches() {
        let collected = Collected()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism)
        attachment.setSink { collected.append($0) }

        // Ten seconds of speech, then a pause long enough to earn a cut.
        feed(attachment, 0.5, seconds: 10)
        feed(attachment, 0, seconds: 1.5)
        // And more speech, which stays pending as the tail.
        feed(attachment, 0.5, seconds: 3)

        let consumed = attachment.drainConsumedSampleCount()
        let segments = collected.segments

        XCTAssertEqual(segments.count, 1, "one pause, one segment")
        XCTAssertEqual(
            segments.first?.count, consumed,
            "the reported count must be exactly what left in segments"
        )
        // Everything shipped came from the speech at the start, so it is that
        // level: proof the bytes are the ones handed in, not a reconstruction.
        XCTAssertEqual(segments.first?.first, 0.5)
    }

    func testTheReportedCountIsAConsistentPrefixOfTheTake() {
        let collected = Collected()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism)
        attachment.setSink { collected.append($0) }

        for _ in 0..<3 {
            feed(attachment, 0.5, seconds: 8)
            feed(attachment, 0, seconds: 1.2)
        }

        let consumed = attachment.drainConsumedSampleCount()
        let total = collected.segments.reduce(0) { $0 + $1.count }
        XCTAssertEqual(
            consumed, total,
            "the tail begins where the segments end; anything else double-counts or drops audio"
        )
        XCTAssertGreaterThan(collected.segments.count, 1)
    }

    func testDrainingIsABarrierSoNothingArrivesAfterTheCount() {
        let collected = Collected()
        let attachment = RecordingSegmentAttachment(segmenter: mechanism)
        attachment.setSink { collected.append($0) }

        feed(attachment, 0.5, seconds: 10)
        feed(attachment, 0, seconds: 1.5)
        let consumed = attachment.drainConsumedSampleCount()
        let after = collected.segments.reduce(0) { $0 + $1.count }

        XCTAssertEqual(consumed, after,
                       "every submitted frame must be processed before the count is read")

        // And a frame that arrives late, after the take is over, is ignored
        // rather than appended behind the tail the controller already has.
        feed(attachment, 0.5, seconds: 10)
        feed(attachment, 0, seconds: 1.5)
        XCTAssertEqual(attachment.drainConsumedSampleCount(), consumed)
    }

    func testLiveSinkEmitsSpeculativeStartAndCancelOnShortTakeWithoutAdvancingConsumed() {
        let events = CollectedEvents()
        // Shipped defaults (15 s minimumSegment): a 5 s take never commits,
        // yet emits speculative start on pause and cancel when speech resumes.
        let attachment = RecordingSegmentAttachment()
        attachment.setLiveSink { events.append($0) }

        feed(attachment, 0.5, seconds: 4.5)
        feed(attachment, 0.0, seconds: 0.5)
        feed(attachment, 0.5, seconds: 1.0)
        feed(attachment, 0.0, seconds: 0.5)

        let consumed = attachment.drainConsumedSampleCount()
        XCTAssertEqual(consumed, 0, "speculative snapshots must never advance consumed sample count")

        let recorded = events.events
        XCTAssertEqual(recorded.count, 3, "expected start, cancel, start; got \(recorded.count)")
        guard recorded.count == 3,
              case let .startSpeculative(firstSamples, firstBase) = recorded[0],
              case .cancelSpeculative = recorded[1],
              case let .startSpeculative(secondSamples, secondBase) = recorded[2] else {
            return XCTFail("unexpected event sequence")
        }
        XCTAssertEqual(firstBase, 0)
        XCTAssertEqual(secondBase, 0)
        XCTAssertGreaterThan(secondSamples.count, firstSamples.count)
    }

    /// What an event is, for comparing two takes.
    private func trace(_ event: LiveSegmentEvent) -> String {
        switch event {
        case let .commit(samples): "piece of \(samples.count)"
        case let .commitOverlapped(_, base, core, overlap, unbroken):
            "overlapped \(base)+\(core) ov=\(overlap) unbroken=\(unbroken)"
        case let .startSpeculative(samples, base): "pause at \(base + samples.count)"
        case .cancelSpeculative: "speech again"
        case let .look(samples, base): "look at \(base)+\(samples.count)"
        case let .unbroken(samples, base): "unbroken \(base)+\(samples.count)"
        case let .joined(samples, base): "joined \(base)+\(samples.count)"
        }
    }

    private func take(looks: LiveLooks.Parameters?, ends: Bool = false) -> (events: [String], consumed: Int) {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(looks: looks, endsUnbrokenSpeech: ends)
        attachment.setLiveSink { events.append($0) }
        feed(attachment, 0.5, seconds: 13)
        feed(attachment, 0, seconds: 0.5)
        feed(attachment, 0.5, seconds: 5)
        feed(attachment, 0, seconds: 1.5)
        feed(attachment, 0.5, seconds: 3)
        let consumed = attachment.drainConsumedSampleCount()
        return (events.events.map(trace), consumed)
    }

    /// The take is cut and recognized at the same samples whether its words
    /// are shown or not: this is why the text cannot differ.
    func testLooksChangeNothingAboutTheTake() {
        let plain = take(looks: nil)
        let read = take(looks: .init(breath: nil, steady: .seconds(2)))
        XCTAssertFalse(plain.events.contains { $0.hasPrefix("look") }, "nobody asked for looks")
        XCTAssertGreaterThan(read.events.filter { $0.hasPrefix("look") }.count, 5)
        XCTAssertEqual(read.events.filter { !$0.hasPrefix("look") }, plain.events)
        XCTAssertEqual(read.consumed, plain.consumed)
        XCTAssertGreaterThan(plain.consumed, 0, "the take has a piece")
    }

    /// The take is cut and recognized at the same samples with a second
    /// recognizer beside it and without: nothing the person reads today changes.
    func testEndingUnbrokenSpeechChangesNothingAboutTheTake() {
        let plain = take(looks: nil), followed = take(looks: nil, ends: true)
        XCTAssertEqual(followed.events, plain.events, "with pauses there is nothing to end")
        XCTAssertEqual(followed.consumed, plain.consumed)
    }

    /// In a noisy place no pause is found. The second recognizer gets all of the
    /// take but its end, in stretches one behind the other, and the first one
    /// still gets the take whole.
    func testSpeechWithoutAPauseIsHandedOutInStretches() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(endsUnbrokenSpeech: true)
        attachment.setLiveSink { events.append($0) }
        // The numbers of the samples, so that a stretch shows where it is from.
        let take = (0..<80 * 16_000).map { 0.5 + Float($0) / 4_000_000 }
        for start in stride(from: 0, to: take.count, by: 171) {
            attachment.submit(Array(take[start..<min(start + 171, take.count)]))
        }
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0)
        var end = 0
        for event in events.events {
            guard case let .unbroken(samples, base) = event else { return XCTFail(trace(event)) }
            XCTAssertEqual(base, end)
            XCTAssertEqual(samples, Array(take[base..<base + samples.count]))
            XCTAssertLessThanOrEqual(samples.count, QuietestPlace.longest)
            end = base + samples.count
        }
        XCTAssertGreaterThanOrEqual(events.events.count, 3)
        XCTAssertLessThan(take.count - end, QuietestPlace.longest + 2_048)
    }

    func testOneLargeDeliveryStillGivesTheSecondReaderShortStretches() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(endsUnbrokenSpeech: true)
        attachment.setLiveSink { events.append($0) }
        let count = 80 * 16_000
        attachment.submit([Float](repeating: 0.25, count: count))
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0)
        var end = 0
        for event in events.events {
            guard case let .unbroken(samples, base) = event else { return XCTFail(trace(event)) }
            XCTAssertEqual(base, end)
            XCTAssertLessThanOrEqual(samples.count, QuietestPlace.longest)
            end += samples.count
        }
        XCTAssertGreaterThanOrEqual(events.events.count, 3)
        XCTAssertLessThan(count - end, QuietestPlace.longest)
    }

    /// Somebody turns the noise off: the pause cuts the take as ever, and the
    /// next stretch begins there.
    func testAPauseBeginsTheNextStretch() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(endsUnbrokenSpeech: true)
        attachment.setLiveSink { events.append($0) }
        feed(attachment, 0.5, seconds: 40)
        feed(attachment, 0, seconds: 1.5)
        feed(attachment, 0.5, seconds: 27)
        let consumed = attachment.drainConsumedSampleCount()
        let bases = events.events.compactMap { event -> Int? in
            if case let .unbroken(_, base) = event { base } else { nil }
        }
        XCTAssertGreaterThan(consumed, 40 * 16_000)
        XCTAssertEqual(bases, [0, consumed])
    }

    func testALookHearsTheLastSecondsOnTheClockOfTheTake() {
        let looks = take(looks: .init(breath: nil, steady: .seconds(2))).events.filter { $0.hasPrefix("look") }
        XCTAssertEqual(looks.first, "look at 0+32768", "everything while there is little")
        for look in looks {
            let count = Int(look.split(separator: "+")[1]) ?? 0
            XCTAssertLessThanOrEqual(count, RecordingSegmentAttachment.lookReach)
        }
        XCTAssertTrue(looks.contains { $0.hasSuffix("+160000") && !$0.hasPrefix("look at 0+") })
    }

    func testAWhisperIsLookedAtToo() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(looks: .init(breath: nil, steady: .seconds(2)))
        attachment.setLiveSink { events.append($0) }
        for _ in 0..<30 {
            feed(attachment, 0.01, seconds: 0.4)
            feed(attachment, 0.001, seconds: 0.3)
        }
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0, "and is cut nowhere, as before")
        XCTAssertGreaterThan(events.events.map(trace).filter { $0.hasPrefix("look") }.count, 4)
    }

    /// What was recognized at a pause may be the answer the take ends with, and
    /// the engine is then asked about the sound behind single words of it. A
    /// look in between would make it answer about other sound.
    func testNothingIsLookedAtWhileThePauseMayBeTheEnd() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(looks: .init(breath: nil, steady: .seconds(1)))
        attachment.setLiveSink { events.append($0) }
        feed(attachment, 0.1, seconds: 5)
        feed(attachment, 0.001, seconds: 0.5)
        // A rustle: a sound to somebody who speaks softly, and no speech to
        // the rule that cuts the take.
        feed(attachment, 0.015, seconds: 4)
        feed(attachment, 0.1, seconds: 2)
        _ = attachment.drainConsumedSampleCount()

        let kinds = events.events.map { trace($0).prefix(4) }
        XCTAssertEqual(kinds.drop { $0 != "paus" }.prefix(3), ["paus", "spee", "look"])
    }

    func testUnshownSpeechBurstAtFreezeCancelsActiveSpeculativeDecode() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment()
        attachment.setLiveSink { events.append($0) }

        feed(attachment, 0.5, seconds: 4.5)
        feed(attachment, 0.0, seconds: 0.5)
        // Sub-block speech burst (< CaptureBlock.minimumSamples = 1440) right before freeze.
        attachment.submit([Float](repeating: 0.4, count: 400))

        _ = attachment.drainConsumedSampleCount()
        guard case .cancelSpeculative = events.events.last else {
            return XCTFail("unshown trailing speech burst must cancel active speculative decode on drain")
        }
    }

    func testNothingIsCutBeforeTheTakeIsAsLongAsItsLanguageAsks() {
        for (seconds, isCut) in [(44, false), (46, true)] {
            let events = CollectedEvents()
            let attachment = RecordingSegmentAttachment(
                streamsUnbrokenSpeech: true, streamsFrom: OverlappedStreamPolicy.beginsInEnglish
            )
            attachment.setLiveSink { events.append($0) }
            for block in 0..<seconds * 10 { attachment.submit([Float](repeating: 0.35 + Float(block) / 10_000, count: 1_600)) }
            XCTAssertEqual(attachment.drainConsumedSampleCount() > 0, isCut, "\(seconds) s")
        }
    }

    func testStreamingUnbrokenSpeechCutsNoisyAudioWithOverlapAndAdvancesConsumed() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(
            endsUnbrokenSpeech: true,
            streamsUnbrokenSpeech: true
        )
        attachment.setLiveSink { events.append($0) }

        let total = 45 * 16_000
        let take = (0..<total).map { 0.35 + Float($0) / 4_000_000 }
        for start in stride(from: 0, to: take.count, by: 1_600) {
            attachment.submit(Array(take[start..<min(start + 1_600, take.count)]))
        }
        let consumed = attachment.drainConsumedSampleCount()

        let committed = events.events.compactMap { event -> (samples: [Float], base: Int, core: Int, overlap: Int, unbroken: Bool)? in
            if case let .commitOverlapped(samples, base, core, overlap, unbroken) = event {
                return (samples, base, core, overlap, unbroken)
            }
            return nil
        }
        let unbrokenEvents = events.events.compactMap { event -> (samples: [Float], base: Int)? in
            if case let .unbroken(samples, base) = event { return (samples, base) }
            return nil
        }

        XCTAssertGreaterThanOrEqual(committed.count, 3, "45 s unbroken take must produce >= 3 pieces under 12 s")
        // The second one keeps longer ones of its own, and all of their sound.
        XCTAssertEqual(unbrokenEvents.count, 2)
        for event in unbrokenEvents {
            XCTAssertGreaterThan(event.samples.count, OverlappedStreamPolicy.unbrokenLongest)
            XCTAssertEqual(event.samples, Array(take[event.base..<event.base + event.samples.count]))
        }

        var cursor = 0
        for (idx, piece) in committed.enumerated() {
            XCTAssertEqual(piece.base, cursor)
            XCTAssertTrue(piece.unbroken)
            XCTAssertLessThanOrEqual(piece.core, OverlappedStreamPolicy.unbrokenLongest)
            let expectedOverlap = idx == 0 ? 0 : min(OverlappedStreamPolicy.overlap, cursor)
            XCTAssertEqual(piece.overlap, expectedOverlap)
            XCTAssertEqual(piece.samples.count, piece.overlap + piece.core)
            XCTAssertEqual(
                piece.samples,
                Array(take[(cursor - piece.overlap)..<(cursor + piece.core)])
            )
            cursor += piece.core
        }
        XCTAssertEqual(consumed, cursor)
        XCTAssertLessThan(
            total - consumed,
            OverlappedStreamPolicy.unbrokenLongest + 2_048,
            "tail left for key-up stays bounded under 12 s"
        )
    }

    func testATakeOfUpToThirtySecondsStaysWhole() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(endsUnbrokenSpeech: true, streamsUnbrokenSpeech: true)
        attachment.setLiveSink { events.append($0) }
        feed(attachment, 0.5, seconds: 30)
        XCTAssertEqual(attachment.drainConsumedSampleCount(), 0)
        XCTAssertFalse(events.events.contains { if case .commitOverlapped = $0 { true } else { false } })
    }

    func testSilenceCutAfterUnbrokenCutCarriesOverlapThenClearsIt() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(
            segmenter: mechanism,
            endsUnbrokenSpeech: true,
            streamsUnbrokenSpeech: true
        )
        attachment.setLiveSink { events.append($0) }

        // Flat speech cuts near 12 and 24 s. Pause after another 10 s, before the
        // third forced cut, so the segment clears this fixture’s four-second floor.
        feed(attachment, 0.5, seconds: 34)
        feed(attachment, 0.0, seconds: 1.5)
        // 5 s more speech + 1.5 s silence -> second silence commit should have NO overlap.
        feed(attachment, 0.5, seconds: 5)
        feed(attachment, 0.0, seconds: 1.5)

        let consumed = attachment.drainConsumedSampleCount()
        XCTAssertGreaterThan(consumed, 38 * 16_000)

        let overlapped = events.events.compactMap { event -> (overlap: Int, unbroken: Bool)? in
            if case let .commitOverlapped(_, _, _, overlap, unbroken) = event {
                return (overlap, unbroken)
            }
            return nil
        }
        let plainCommits = events.events.filter {
            if case .commit = $0 { return true }
            return false
        }
        XCTAssertEqual(overlapped.first?.unbroken, true)
        XCTAssertEqual(overlapped.first?.overlap, 0)
        // The first silence cut after an unbroken cut carries the 2 s overlap with endedUnbroken == false.
        XCTAssertTrue(overlapped.contains { $0.overlap == OverlappedStreamPolicy.overlap && !$0.unbroken })
        // The next silence cut after a clean silence cut emits a regular zero-overlap `.commit`.
        XCTAssertFalse(plainCommits.isEmpty)
    }

    func testShortTailAfterUnbrokenCutWaitsForTheNextPause() {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(
            segmenter: mechanism,
            endsUnbrokenSpeech: true,
            streamsUnbrokenSpeech: true
        )
        attachment.setLiveSink { events.append($0) }

        // The third forced cut falls just before 36 s. The tail plus the
        // first pause is too short to commit, so it must keep the overlap.
        feed(attachment, 0.5, seconds: 31)
        feed(attachment, 0.5, seconds: 5)
        feed(attachment, 0.0, seconds: 1.5)
        feed(attachment, 0.5, seconds: 5)
        feed(attachment, 0.0, seconds: 1.5)

        let consumed = attachment.drainConsumedSampleCount()
        XCTAssertGreaterThan(consumed, 42 * 16_000)
        let pauseOverlaps = events.events.compactMap { event -> Int? in
            switch event {
            case let .commitOverlapped(_, _, _, overlap, false): return overlap
            case .commit: return 0
            default: return nil
            }
        }
        XCTAssertEqual(pauseOverlaps, [OverlappedStreamPolicy.overlap])
    }
}

private final class CollectedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LiveSegmentEvent] = []

    func append(_ event: LiveSegmentEvent) {
        lock.withLock { storage.append(event) }
    }

    var events: [LiveSegmentEvent] { lock.withLock { storage } }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [[Float]] = []

    func append(_ samples: [Float]) {
        lock.withLock { storage.append(samples) }
    }

    var segments: [[Float]] { lock.withLock { storage } }
}

extension RecordingSegmentAttachmentTests {
    func testRollingSoundNeverMakesAnUnbrokenStretchAPrimaryCut() {
        for ends in [false, true] {
            let events = CollectedEvents()
            let attachment = RecordingSegmentAttachment(looks: .betweenPauses, endsUnbrokenSpeech: ends)
            attachment.setLiveSink { events.append($0) }
            for second in 0..<125 {
                attachment.submit([Float](repeating: Float(second + 1), count: 16_000))
            }
            XCTAssertLessThanOrEqual(attachment.retainedSampleCount, 2 * QuietestPlace.longest)
            feed(attachment, 0, seconds: 1.5)
            // A real pause cannot turn a suffix into the whole segment. The
            // controller must still read from the first sample at freeze.
            XCTAssertEqual(attachment.drainConsumedSampleCount(), 0)
            var end = 0, lastLook = 0
            for event in events.events {
                switch event {
                case let .unbroken(samples, base):
                    XCTAssertEqual(base, end)
                    XCTAssertEqual(samples.first, Float(base / 16_000 + 1))
                    end += samples.count
                case let .look(samples, base):
                    XCTAssertEqual(samples.first, Float(base / 16_000 + 1))
                    lastLook = base + samples.count
                case .commit, .commitOverlapped, .startSpeculative:
                    XCTFail("a partial primary segment would omit speech")
                case .cancelSpeculative, .joined:
                    break
                }
            }
            if ends { XCTAssertGreaterThan(end, 90 * 16_000) }
            XCTAssertGreaterThan(lastLook, 120 * 16_000)
        }
    }

    /// With looks off at start, nothing is copied or emitted until enabled mid-take;
    /// enabling looks immediately at unspent speech (even during a Spacebar pause
    /// or whisper) and disabling stops further looks without altering primary cuts.
    func testDynamicLooksStayQuietUntilEnabledLookImmediatelyWhenPausedAndLeaveCutsUnchanged() {
        let plain = take(looks: nil)
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(looks: nil)
        attachment.setLiveSink { events.append($0) }

        // 5 s of quiet whisper speech before pointing: zero looks emitted.
        for _ in 0..<8 {
            feed(attachment, 0.01, seconds: 0.4)
            feed(attachment, 0.001, seconds: 0.25)
        }
        _ = attachment.retainedSampleCount
        XCTAssertFalse(events.events.contains { if case .look = $0 { true } else { false } })

        // Pointing while paused (no new audio frames submitted!) triggers an immediate look.
        attachment.setLiveLooks(.betweenPauses)
        _ = attachment.retainedSampleCount
        let afterFirstPoint = events.events.filter { if case .look = $0 { true } else { false } }
        XCTAssertEqual(afterFirstPoint.count, 1)

        // Turning looks off stops further looks even while loud speech continues.
        attachment.setLiveLooks(nil)
        feed(attachment, 0.5, seconds: 5)
        _ = attachment.retainedSampleCount
        let afterDisable = events.events.filter { if case .look = $0 { true } else { false } }
        XCTAssertEqual(afterDisable.count, 1)

        // Enabling again looks immediately at the new unspent speech.
        attachment.setLiveLooks(.betweenPauses)
        _ = attachment.retainedSampleCount
        let afterSecondPoint = events.events.filter { if case .look = $0 { true } else { false } }
        XCTAssertEqual(afterSecondPoint.count, 2)
        _ = attachment.drainConsumedSampleCount()

        // Primary cuts with dynamic enable/disable match a plain take identically.
        let dynamicEvents = CollectedEvents()
        let dynamicAttachment = RecordingSegmentAttachment(looks: nil)
        dynamicAttachment.setLiveSink { dynamicEvents.append($0) }
        feed(dynamicAttachment, 0.5, seconds: 13)
        dynamicAttachment.setLiveLooks(.betweenPauses)
        feed(dynamicAttachment, 0, seconds: 0.5)
        feed(dynamicAttachment, 0.5, seconds: 5)
        dynamicAttachment.setLiveLooks(nil)
        feed(dynamicAttachment, 0, seconds: 1.5)
        feed(dynamicAttachment, 0.5, seconds: 3)
        let dynamicConsumed = dynamicAttachment.drainConsumedSampleCount()
        XCTAssertEqual(dynamicEvents.events.map(trace).filter { !$0.hasPrefix("look") }, plain.events)
        XCTAssertEqual(dynamicConsumed, plain.consumed)
    }
}
