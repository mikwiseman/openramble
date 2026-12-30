import XCTest
@testable import DictationCore

/// An English take in which the second recognizer begins to write while the first
/// one still listens. Every sentence is invented.
@MainActor
final class TakeWritingTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private let file = URL(fileURLWithPath: "/tmp/take-writing.wav")
        private let samples: [Float]
        init(_ samples: [Float]) { self.samples = samples }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 8) }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: file, duration: 8, samples: samples, consumedSampleCount: 0)
        }
        func abortRecording() async {}
    }

    /// Cleans every take.
    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var isOver = false, isAsked = false
        private let mixed: [Float]?
        /// What the first one reads of it, at once. Without one it reads until it is given up.
        private let reading: ASRResult?
        private let others: Bool, isStuck: Bool
        var isCancelled: Bool { lock.withLock { isOver } }
        /// Whether the first one was sent to read what it cleaned.
        var isRead: Bool { lock.withLock { isAsked } }

        init(mixed: [Float]?, reading: ASRResult?, others: Bool = false, isStuck: Bool = false) {
            (self.mixed, self.reading, self.others, self.isStuck) = (mixed, reading, others, isStuck)
        }

        var isOwnerValid: Bool { true }
        var touchedRecognizer: Bool { true }
        func hear(_: [Float]) {}
        func mix(_: [Float]) async -> [Float]? { isCancelled ? nil : mixed }
        func hearsOthers(_: [Float]) async -> Bool {
            if isStuck { try? await Task.sleep(for: .seconds(60)) }
            return others
        }
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            lock.withLock { isAsked = true }
            if let reading { return .init(result: reading, cleanedSamples: mixed ?? plainSamples) }
            while !isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            return nil
        }
        func stopLiveChecks() {}
        func cancel() { lock.withLock { isOver = true } }
    }

    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var sounds: [Float] = [], ahead: [Float] = [], firsts: [Bool?] = [], again: [Bool] = []
        /// The first sample of each sound the second one read.
        var read: [Float] { lock.withLock { sounds } }
        /// What the first one was asked along with the take: whether both read the same sound.
        var asked: [Bool?] { lock.withLock { firsts } }
        /// The same of what it was given before anybody knew a word.
        var heardAhead: [Float] { lock.withLock { ahead } }
        /// Whether the first one began to listen again, for each take.
        var listensAgain: [Bool] { lock.withLock { again } }
        func note(listensAgain: Bool) { lock.withLock { again.append(listensAgain) } }
        func hearAhead(_ samples: [Float]) { lock.withLock { ahead.append(samples.first ?? -1) } }
        func note(read sample: Float?) { lock.withLock { sounds.append(sample ?? -1) } }
        func note(asked first: FirstListen?) { lock.withLock { firsts.append(first?.isSameSound) } }
    }

    private nonisolated static let recorded = [Float](repeating: 0.5, count: 8 * 16_000)
    /// The same with nobody in its second half.
    private nonisolated static let endsQuiet = [Float](repeating: 0.5, count: 4 * 16_000) + [Float](repeating: 0.0005, count: 4 * 16_000)
    private let half = [Float](repeating: 0.25, count: 8 * 16_000)
    private let printer = "um we we should call the printer tomorrow and ask about the paper"
    private let clean = "We should call the printer tomorrow, and ask about the paper."
    private var reports: [VoiceCleanerReport] = []

    private nonisolated static func heard(_ text: String) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.3, confidence: 0.4)
        }
        return ASRResult(text: text, words: words, audioDuration: 8, processingDuration: 0, usedSpeakerConditioning: true)
    }

    /// The camera has spoken, and nobody needs this writer any more. The sound it waits for is read next
    /// by whoever knows the voice.
    func testASoundThatIsReadNextIsCleanedToItsEnd() async {
        for isLeft in [true, false] {
            let hasBegun = ReadyLatch<Bool>(), mayEnd = ReadyLatch<Bool>()
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            var leading = LeadingEnglishSource(hearAhead: { _ in }) { _, _ in nil }
            leading.patience = .seconds(20)
            source.leadingEnglish = leading
            let writing = EnglishWriting(source, samples: Self.recorded, early: nil) { [half] in
                hasBegun.resolve(true)
                return await mayEnd.waitUntilResolved() == nil ? nil : half
            }
            let sound = Task { await writing.sound() }
            _ = await hasBegun.waitUntilResolved()
            writing.cancel(leavesSound: isLeft)
            mayEnd.resolve(true)
            let first = await sound.value.first
            XCTAssertEqual(first, isLeft ? 0.25 : 0.5)
        }
    }

    /// Where the first one is asked along with the take, it hears `first`, hands
    /// it on, and listens until that is enough or `patience` is over. Then it has
    /// heard `last`.
    private func write(
        _ writes: String?, cleaner: Cleaner?, notes: Notes, patience: Duration = .seconds(5),
        first: String? = nil, last: String? = nil, wait: @escaping @Sendable () -> Bool = { true },
        writesAfter isReady: @escaping @Sendable () -> Bool = { true }, tone: ToneProfile? = nil, whispered: Bool = false,
        sound: [Float] = TakeWritingTests.recorded
    ) async -> [String] {
        let inserter = FakeInserter(), first = Self.heard(first ?? printer), last = Self.heard(last ?? printer)
        let controller = DictationController(
            capture: Capture(sound),
            transcribe: { _ in last },
            transcribeSamples: { _ in
                let asked = FirstListen.current
                notes.note(asked: asked)
                guard let asked else { return last }
                asked.hasLooked()
                for _ in 0..<60_000 where !wait() { try await Task.sleep(for: .milliseconds(1)) }
                asked.heard(first)
                notes.note(listensAgain: !asked.isEnough())
                let end = ContinuousClock.now + patience
                while !asked.isEnough() {
                    guard ContinuousClock.now < end else { return last }
                    try await Task.sleep(for: .milliseconds(1))
                }
                return Self.heard("what it heard at last counts for nothing")
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(replacements: [], toneProfile: tone) }
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .seconds(20) }
            source.leadingEnglish = LeadingEnglishSource(hearAhead: { notes.hearAhead($0) }) { samples, _ in
                notes.note(read: samples.first)
                for _ in 0..<60_000 where !isReady() { try? await Task.sleep(for: .milliseconds(1)) }
                return writes
            }
            if whispered {
                let steps = Array(repeating: WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.9, loudness: 1, isVoiced: true), count: 50)
                source.whisperVoice = { _ in .init(mark: [], lock: [], whisperSteps: steps) }
            }
            return source
        }
        if let cleaner { controller.voiceCleaner = { VoiceCleanerSource { cleaner } } }
        reports = []
        controller.onVoiceCleaner = { [weak self] in self?.reports.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }
        return await inserter.insertedTexts
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it never came to that")
    }

    func testTheFirstListenIsEnoughToBeginAndTheRestIsGivenUp() async {
        let cleaner = Cleaner(mixed: half, reading: nil), notes = Notes()
        let written = await write(clean, cleaner: cleaner, notes: notes)
        XCTAssertEqual(written, [clean])
        XCTAssertEqual(notes.read, [0.25], "once, and the half cleaned take")
        XCTAssertEqual(notes.asked, [false])
        XCTAssertEqual(reports.map(\.usedCleaned), [true])
        XCTAssertTrue(cleaner.isCancelled, "nobody needs its sound any more")
    }

    /// The first one is through before the second one, whose text stands.
    func testNobodyReadsTheMixASecondTime() async {
        let cleaner = Cleaner(mixed: half, reading: Self.heard(bus)), notes = Notes()
        let written = await write(clean, cleaner: cleaner, notes: notes, patience: .zero)
        XCTAssertEqual(written, [clean])
        XCTAssertFalse(cleaner.isRead)
        XCTAssertEqual(notes.read, [0.25])
        XCTAssertEqual(reports.map(\.usedCleaned), [true])
    }

    /// Where the second one takes long, the first one reads the half cleaned take
    /// beside it: that reading ends as soon as the other text stands.
    func testTheReadingOfTheMixIsGivenUpToo() async {
        let cleaner = Cleaner(mixed: half, reading: nil), notes = Notes()
        let written = await write(clean, cleaner: cleaner, notes: notes, patience: .zero, writesAfter: { cleaner.isRead })
        XCTAssertEqual(written, [clean])
        XCTAssertEqual(notes.read, [0.25])
        XCTAssertEqual(reports.map(\.usedCleaned), [true])
    }

    func testARefusedTextLeavesTheReadingOfTheMix() async {
        let cleaner = Cleaner(mixed: half, reading: Self.heard("we should call the printer tomorrow and ask about the paper"))
        let written = await write(
            "Has anybody seen where the bus to the station stops?", cleaner: cleaner, notes: Notes(), patience: .zero
        )
        XCTAssertEqual(written, ["We should call the printer tomorrow and ask about the paper"])
        XCTAssertEqual(reports.map(\.usedCleaned), [true])
        XCTAssertTrue(cleaner.isCancelled)
    }

    private let bus = "has anybody seen where the bus to the station stops"

    func testTheSecondOneHearsTheMixBeforeTheFirstWords() async {
        let cleaner = Cleaner(mixed: half, reading: nil), notes = Notes()
        let written = await write(clean, cleaner: cleaner, notes: notes, wait: { !notes.heardAhead.isEmpty })
        XCTAssertEqual(written, [clean])
        XCTAssertEqual(notes.heardAhead, [0.25])
    }

    /// With one person in the take its text is held against what was heard first.
    func testOfOnePersonTheFirstWordsAreTheMeasure() async {
        let cleaner = Cleaner(mixed: half, reading: nil)
        let written = await write(clean, cleaner: cleaner, notes: Notes(), patience: .milliseconds(200), last: bus)
        XCTAssertEqual(written, [clean])
    }

    /// The first one would have listened again beside it, and both would have come
    /// later. A refused text or none leaves it to do that.
    func testOfOnePersonTheFirstOneWaitsForTheText() async {
        for (writes, listensAgain) in [(clean, false), (bus, true), (nil, true)] {
            let notes = Notes(), cleaner = Cleaner(mixed: nil, reading: nil)
            _ = await write(writes, cleaner: cleaner, notes: notes, patience: .milliseconds(200))
            XCTAssertEqual(notes.listensAgain, [listensAgain], writes ?? "nothing")
        }
        let notes = Notes()
        _ = await write(clean, cleaner: nil, notes: notes, patience: .milliseconds(200))
        XCTAssertEqual(notes.listensAgain, [false], "nor without Voice Lock")
        let two = Notes(), cleaner = Cleaner(mixed: half, reading: Self.heard(printer), others: true)
        _ = await write(clean, cleaner: cleaner, notes: two, patience: .milliseconds(200))
        XCTAssertEqual(two.listensAgain, [true], "with two its last words are the measure")
    }

    /// Where somebody else speaks, too, the first one listens to the end, and its
    /// last words are the measure.
    func testWithAnotherVoiceTheLastWordsAreTheMeasure() async {
        for (first, last, isWritten) in [(bus, printer, true), (printer, bus, false)] {
            let cleaner = Cleaner(mixed: half, reading: Self.heard(last), others: true), notes = Notes()
            let written = await write(
                clean, cleaner: cleaner, notes: notes, patience: .milliseconds(200), first: first, last: last
            )
            XCTAssertEqual(written == [clean], isWritten, "\(written)")
            XCTAssertEqual(notes.read, [0.25], "read once")
        }
    }

    /// In a ramble of 38 seconds beside louder colleagues Voice 5.1 stopped after 12 and
    /// found the rest when it listened again. The English text had all of it, and what
    /// the first words left out was cut out of it as a stranger's.
    func testAFirstListenThatLeavesOutSpeechIsNotTheMeasure() async {
        let half = "um we we should call the printer tomorrow"
        for cleaner in [nil, Cleaner(mixed: nil, reading: nil)] {
            let notes = Notes()
            let written = await write(clean, cleaner: cleaner, notes: notes, patience: .milliseconds(200), first: half)
            XCTAssertEqual(written, [clean])
            XCTAssertEqual(notes.listensAgain, [true])
            XCTAssertEqual(notes.read, [0.5], "read once")
        }
    }

    /// Who only stops to think has nothing to wait for.
    func testAQuietEndLeavesTheFirstListenAsItIs() async {
        let notes = Notes(), short = "We should call the printer tomorrow."
        let written = await write(
            short, cleaner: nil, notes: notes, patience: .milliseconds(200),
            first: "um we we should call the printer tomorrow", sound: Self.endsQuiet
        )
        XCTAssertEqual(written, [short])
        XCTAssertEqual(notes.listensAgain, [false])
    }

    func testWithoutACleanerBothReadTheSameSound() async {
        let notes = Notes()
        let written = await write(clean, cleaner: nil, notes: notes)
        XCTAssertEqual(written, [clean])
        XCTAssertEqual(notes.read, [0.5])
        XCTAssertEqual(notes.asked, [true])
        XCTAssertEqual(notes.heardAhead, [], "the first one shares its work with it")
        XCTAssertEqual(reports.count, 0)
    }

    /// Whether somebody else speaks is never found out: today's text comes in time.
    func testALookThatNeverEndsHoldsNothingUp() async {
        let cleaner = Cleaner(mixed: half, reading: Self.heard(printer), isStuck: true), began = ContinuousClock.now
        let written = await write(clean, cleaner: cleaner, notes: Notes(), patience: .milliseconds(100))
        XCTAssertEqual(written.count, 1)
        XCTAssertNotEqual(written, [clean])
        XCTAssertLessThan(began.duration(to: .now), .seconds(15))
    }

    func testAMissingMixIsNoReasonToWait() async {
        let notes = Notes()
        let written = await write(clean, cleaner: Cleaner(mixed: nil, reading: nil), notes: notes)
        XCTAssertEqual(written, [clean])
        XCTAssertEqual(notes.read, [0.5])
        XCTAssertFalse(reports.contains(where: \.usedCleaned))
    }

    func testAWhisperedTakeHasItsOwnWay() async {
        let notes = Notes()
        _ = await write(clean, cleaner: nil, notes: notes, patience: .zero, whispered: true)
        XCTAssertEqual(notes.read, [], "nobody writes it for a reader")
    }

    func testAPersonWhoWantsEveryWordIsNotWrittenFor() async {
        let notes = Notes()
        _ = await write(clean, cleaner: Cleaner(mixed: half, reading: Self.heard(printer)), notes: notes, tone: .literal)
        XCTAssertEqual(notes.asked, [nil])
        XCTAssertEqual(notes.read, [])
    }
}
