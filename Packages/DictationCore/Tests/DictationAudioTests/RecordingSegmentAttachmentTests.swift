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
        case let .startSpeculative(samples, base): "pause at \(base + samples.count)"
        case .cancelSpeculative: "speech again"
        case let .look(samples, base): "look at \(base)+\(samples.count)"
        }
    }

    private func take(looks: LiveLooks.Parameters?) -> (events: [String], consumed: Int) {
        let events = CollectedEvents()
        let attachment = RecordingSegmentAttachment(looks: looks)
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
