import XCTest
@testable import DictationCore

/// The second recognizer at work beside the first one. Every sentence is invented.
final class EnglishWritingTests: XCTestCase {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Float] = []
        var first: [Float] { lock.withLock { all } }
        func note(_ samples: [Float]) { lock.withLock { all.append(samples.first ?? -1) } }
    }

    private let heard = Heard(), ahead = Heard()
    /// How much it read each time.
    private let lengths = MeasurementBox<[Int]>()
    private let recorded = [Float](repeating: 0.5, count: 8 * 16_000)
    private let half = [Float](repeating: 0.25, count: 8 * 16_000)

    private func first(_ text: String, isLocked: Bool = true) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.3)
        }
        return ASRResult(text: text, words: words, audioDuration: 8, processingDuration: 0, usedSpeakerConditioning: isLocked)
    }

    private func writing(
        _ text: String?, slow: Duration = .zero, samples: [Float]? = nil, early: EarlyEnglish? = nil,
        mix: @escaping @Sendable () async -> [Float]? = { nil }
    ) -> EnglishWriting {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("oui") })
        source.leadingEnglish = LeadingEnglishSource(hearAhead: { [ahead] in ahead.note($0) }) { [heard, lengths] samples, _ in
            heard.note(samples)
            lengths.set((lengths.get() ?? []) + [samples.count])
            try? await Task.sleep(for: slow)
            return text
        }
        return EnglishWriting(source, samples: samples ?? recorded, early: early, mix: mix)
    }

    /// What is done before the words are there is nothing where it would be for
    /// another piece than the one that is read.
    func testItHearsAheadWhatItReadsInOnePiece() async {
        let begun = EarlyEnglish(LeadingEnglishSource { _, _ in "We should call." }) { _ in true }
        begun.hear(.init(repeating: 0.5, count: 11 * 16_000))
        XCTAssertTrue(begun.hasBegun)
        let fresh = EarlyEnglish(LeadingEnglishSource { _, _ in nil }) { _ in true }
        let longer = [Float](repeating: 0.5, count: 24 * 16_000), long = [Float](repeating: 0.5, count: 31 * 16_000)
        for (samples, early, heardAhead) in [
            (recorded, fresh, [Float(0.25)]), (recorded, begun, [0.25]), (longer, fresh, [0.25]), (longer, begun, []), (long, nil, []),
        ] {
            let writing = writing(clean, samples: samples, early: early) { .init(repeating: 0.25, count: samples.count) }
            let before = ahead.first.count
            writing.hearAhead()
            for _ in 0..<100 where ahead.first.count == before { try? await Task.sleep(for: .milliseconds(2)) }
            writing.hearAhead()
            writing.begin(first(printer))
            _ = await writing.isWritten()
            XCTAssertEqual(Array(ahead.first.dropFirst(before)), heardAhead, "\(samples.count)")
        }
        let late = writing(clean)
        late.begin(first(printer))
        late.hearAhead()
        _ = await late.isWritten()
        XCTAssertEqual(ahead.first.count, 3, "the words were there already")
    }

    /// The words come while it still listens to the sound that is read next. That is
    /// the longer part of the reading, and it isn't begun again.
    func testTheWordsDoNotStopWhoeverListensToTheSameSound() async {
        for (isSame, expected) in [(true, "listened to the end"), (false, "given up")] {
            let notes = Notes(), half = half
            let parts = EarlyEnglish(LeadingEnglishSource { _, _ in nil }) { _ in true }
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource(hearAhead: { _ in
                notes.note("listens")
                do { try await Task.sleep(for: .milliseconds(150)); notes.note("listened to the end") } catch { notes.note("given up") }
            }) { [clean] _, _ in clean }
            let writing = EnglishWriting(source, samples: recorded, early: parts) { isSame ? half : nil }
            writing.hearAhead()
            for _ in 0..<30_000 where notes.all.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
            // Only a part of the take has words, and only that is read.
            writing.begin(first(isSame ? printer : "um we"))
            _ = await writing.isWritten()
            if isSame { XCTAssertFalse(notes.all.contains("given up")) }
            for _ in 0..<30_000 where notes.all.count < 2 { try? await Task.sleep(for: .milliseconds(2)) }
            XCTAssertEqual(notes.all, ["listens", expected])
        }
    }

    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var noted: [String] = []
        var all: [String] { lock.withLock { noted } }
        func note(_ one: String) { lock.withLock { noted.append(one) } }
    }

    private func text(_ writing: EnglishWriting, within patience: Duration = .seconds(20)) async -> String? {
        await writing.finish(by: .now + patience)?.writer?.outcome()?.text
    }

    private let printer = "um we we should call the printer tomorrow and ask about the paper"
    private let clean = "We should call the printer tomorrow, and ask about the paper."

    func testItReadsTheHalfCleanedTake() async {
        let writing = writing(clean) { [half] in half }
        XCTAssertFalse(writing.isAccepted)
        writing.begin(first(printer))
        writing.begin(first("something else"))
        let text = await text(writing)
        XCTAssertEqual(text, clean)
        XCTAssertTrue(writing.isAccepted)
        XCTAssertEqual(heard.first, [0.25], "once, and not the recorded take")
        writing.cancel()
        XCTAssertFalse(writing.isAccepted)
    }

    func testWithoutOneItReadsTheRecordedTake() async {
        for mix: [Float]? in [nil, [0.25, 0.25]] {
            let writing = writing(clean) { mix }
            writing.begin(first(printer))
            let text = await text(writing)
            XCTAssertEqual(text, clean)
        }
        let slow = writing(clean) { [half] in
            try? await Task.sleep(for: .seconds(10))
            return half
        }
        slow.begin(first(printer))
        let text = await text(slow)
        XCTAssertEqual(text, clean, "it doesn't wait for long")
        XCTAssertEqual(heard.first, [0.5, 0.5, 0.5])
    }

    func testWithoutTheLockWordsOnlyItHasAreRefused() async {
        let writing = writing(clean + " Has anybody seen where the bus to the station stops?")
        writing.begin(first(printer, isLocked: false))
        let isWritten = await writing.isWritten()
        XCTAssertFalse(isWritten)
        let written = await text(writing)
        XCTAssertNil(written)
        XCTAssertFalse(writing.isAccepted)
    }

    /// Where the first one listens once more, its last words are the ones that count.
    func testItIsHeldAgainstTheWordsAfterListeningAgain() async {
        let writing = writing(clean)
        writing.begin(first(printer.split(separator: " ").dropLast(5).joined(separator: " ")), isFinal: false)
        let early = await writing.isWritten()
        XCTAssertFalse(early, "nobody knows yet")
        writing.settle(first(printer))
        let late = await writing.isWritten()
        XCTAssertTrue(late)
        let written = await writing.finish(by: .now + .seconds(20))
        XCTAssertEqual(written?.writer?.outcome()?.text, clean)
        XCTAssertEqual(written?.words, first(printer).words)
        XCTAssertEqual(heard.first.count, 1, "read once")
    }

    func testTheSameWordsAgainAreSettledAtOnce() async {
        let writing = writing(clean)
        writing.begin(first(printer), isFinal: false)
        _ = await writing.isWritten()
        writing.settle(first(printer))
        XCTAssertTrue(writing.isAccepted)
        writing.settle(first("something else"))
        XCTAssertTrue(writing.isAccepted, "only once")
    }

    func testTheLastWordsMayComeBeforeItBegins() async {
        let shorter = first(printer.split(separator: " ").dropLast(5).joined(separator: " "))
        for isFinal in [false, true] {
            let writing = writing(clean)
            writing.settle(first(printer))
            writing.begin(shorter, isFinal: isFinal)
            let isWritten = await writing.isWritten()
            XCTAssertTrue(isWritten)
            let written = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(written?.words, isFinal ? shorter.words : first(printer).words)
        }
    }

    func testWithoutTheLastWordsItIsLate() async {
        let writing = writing(clean)
        writing.begin(first(printer), isFinal: false)
        let written = await text(writing, within: .milliseconds(200))
        XCTAssertNil(written)
    }

    /// While the person speaks the cleaner is a little behind.
    func testWhatIsReadAheadIsHalfCleanedToo() async {
        for (cleaned, expected) in [(true, Float(0.25)), (false, 0.5)] {
            let early = EarlyEnglish(LeadingEnglishSource { [heard] samples, _ in
                heard.note(samples)
                return "We should call."
            }) { _ in true }
            let asked = MeasurementBox<Int>()
            early.clean { stretch in
                guard cleaned else { return nil }
                if stretch.count > 1_600 { asked.set((asked.get() ?? 0) + 1) }
                // Not there at the first two questions.
                return stretch.count == 1_600 || asked.get() ?? 0 > 2 ? .init(repeating: 0.25, count: stretch.count) : nil
            }
            let before = heard.first.count
            early.hear(.init(repeating: 0.5, count: 11 * 16_000))
            for _ in 0..<6_000 where heard.first.count == before { try? await Task.sleep(for: .milliseconds(10)) }
            let pieces = await early.finish()
            XCTAssertEqual(pieces.map(\.text), ["We should call."])
            XCTAssertEqual(heard.first.last, expected)
        }
    }

    /// A long take with several microphones ends as their joined sound. Whoever follows it
    /// hears that sound, so only its end is left to read when the key goes up.
    func testOfALongJoinedTakeOnlyTheEndIsLeftToRead() async {
        let lengths = lengths
        let live = EarlyEnglish(LeadingEnglishSource { [heard] samples, _ in
            heard.note(samples)
            return "We should call."
        }) { _ in true }
        let readings = EarlyReadings<Int>(beyond: 0, wants: { _ in false }) { _, _ in nil }
        readings.english = live
        func sound(_ level: Float, _ seconds: Int) -> [Float] { .init(repeating: level, count: seconds * 16_000) }
        func read(_ count: Int) async {
            for _ in 0..<30_000 where heard.first.count < count { try? await Task.sleep(for: .milliseconds(2)) }
        }
        live.hear(sound(0.5, 14))
        await read(1)
        XCTAssertIdentical(readings.english, live, "until it is joined, today's way")
        live.hear(sound(0.5, 18))
        // Whoever hears the joined sound takes over from this one, also in the middle of a reading.
        await read(2)
        readings.submit(.joined(samples: sound(0.25, 24), baseOffset: 0))
        await read(4)
        let before = heard.first.count
        live.hear(sound(0.5, 14))
        readings.submit(.joined(samples: sound(0.25, 12), baseOffset: 24 * 16_000))
        await read(before + 1)
        XCTAssertEqual(heard.first.first, 0.5)
        XCTAssertEqual(Set(heard.first.suffix(2)), [0.25])
        let take = sound(0.25, 36) + sound(0.125, 6)
        readings.english?.takeIsOver(count: take.count)
        let words = String(repeating: "we should call ", count: 35)
        lengths.set([])
        let writing = writing("We should call.", samples: take, early: readings.english)
        writing.begin(first(words))
        _ = await writing.isWritten()
        XCTAssertEqual(lengths.get()?.count, 1, "\(lengths.get() ?? [])")
        XCTAssertLessThanOrEqual(lengths.get()?.first ?? .max, 16 * 16_000)
        XCTAssertFalse(live.matches(take))
    }

    /// Most people pause before they let the key go: the take is read then, and
    /// what comes after the pause is nothing or another take.
    func testAPauseIsEnoughToReadTheTake() async {
        let speech = [Float](repeating: 0.5, count: 5 * 16_000), quiet = [Float](repeating: 0.001, count: 16_000)
        for (what, rest, last, cleaned, isReadAgain) in [
            ("nothing was said since", quiet, printer, false, false),
            ("the first one has set other marks", quiet, "Um, we we should call the printer tomorrow and ask about the paper.", false, false),
            ("he went on", Array(speech.prefix(3 * 16_000)), printer, false, true),
            ("one soft word more", quiet, printer + " please", false, true),
            ("somebody cleans the take", quiet, printer, true, true),
        ] {
            let counts = Heard()
            let early = EarlyEnglish(LeadingEnglishSource { [clean] samples, _ in
                counts.note([Float(samples.count)])
                return clean
            }) { _ in true }
            early.clean { stretch in cleaned ? .init(repeating: 0.25, count: stretch.count) : nil }
            early.hear(speech + quiet)
            early.heard(first(printer), in: Array((speech + quiet).prefix(86_400)), baseOffset: 0)
            // Another pause without a word between says nothing new.
            early.heard(first(printer), in: speech + quiet, baseOffset: 0)
            early.hear(rest)
            if !cleaned { for _ in 0..<30_000 where counts.first.isEmpty { try? await Task.sleep(for: .milliseconds(2)) } }
            early.takeIsOver()

            let before = heard.first.count, samples = speech + quiet + rest
            let writing = writing("We should call the printer tomorrow, and ask about the paper, please.", samples: samples, early: early) {
                cleaned ? .init(repeating: 0.25, count: samples.count) : nil
            }
            writing.begin(first(last))
            let written = await text(writing)
            XCTAssertEqual(counts.first, cleaned ? [] : [86_400], what)
            XCTAssertEqual(heard.first.count - before, isReadAgain ? 1 : 0, what)
            if !isReadAgain { XCTAssertEqual(written, clean, what) }
        }
    }

    /// A fifth of a second is too short for the first one, and the second one's look
    /// at the sound needs no words. What it looked at is what it reads after the key.
    func testAShortPauseIsEnoughToLookAtTheTake() async {
        let speech = [Float](repeating: 0.5, count: 5 * 16_000), quiet = [Float](repeating: 0.001, count: 3_200)
        for (what, expects, rest, last, cleaned, looked, read) in [
            ("nothing was said since", true, quiet, printer, false, [83_200], 83_200),
            ("he went on, and paused again", true, speech.prefix(32_000) + quiet, printer, false, [83_200, 118_400], 118_400),
            ("he went on", true, Array(speech.prefix(32_000)), printer, false, [83_200], 115_200),
            ("one soft word more", true, quiet, printer + " please", false, [83_200], 86_400),
            ("another language, as far as anybody knows", false, quiet, printer, false, [], 86_400),
            ("somebody cleans the take", true, quiet, printer, true, [], 86_400),
        ] as [(String, Bool, [Float], String, Bool, [Int], Int)] {
            let counts = MeasurementBox<[Int]>()
            counts.set([])
            let early = EarlyEnglish(LeadingEnglishSource(hearAhead: {
                counts.set((counts.get() ?? []) + [$0.count])
            }) { _, _ in nil }, expectsEnglish: expects) { _ in true }
            early.clean { stretch in cleaned ? .init(repeating: 0.25, count: stretch.count) : nil }
            early.hear(speech)
            early.hear(quiet)
            for _ in 0..<100 where counts.get()?.isEmpty == true { try? await Task.sleep(for: .milliseconds(2)) }
            for start in stride(from: 0, to: rest.count, by: 1_600) { early.hear(Array(rest[start..<start + 1_600])) }
            for _ in 0..<100 where (counts.get()?.count ?? 0) < looked.count { try? await Task.sleep(for: .milliseconds(2)) }
            early.takeIsOver()
            XCTAssertEqual(counts.get(), looked, what)

            let samples = speech + quiet + rest, before = lengths.get() ?? []
            let writing = writing(clean, samples: samples, early: early) {
                cleaned ? .init(repeating: 0.25, count: samples.count) : nil
            }
            writing.begin(first(last))
            _ = await writing.isWritten()
            XCTAssertEqual(lengths.get()?.dropFirst(before.count).first, read, what)
        }
    }

    /// The key can overtake the live sound. How long the take is, only the recording says:
    /// a short one is read whole anyway, and of a long one the begun piece is needed.
    func testALateLiveSoundDoesNotMakeALongTakeAShortOne() async {
        for (seconds, isKept) in [(19, false), (30, true)] {
            let begun = ReadyLatch<Bool>(), keyIsUp = ReadyLatch<Bool>()
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in
                begun.resolve(true)
                _ = await keyIsUp.wait(upTo: .seconds(20))
                return clean
            }) { _ in true }
            early.heard(first(printer), in: .init(repeating: 0.5, count: 12 * 16_000), baseOffset: 0)
            early.hear(.init(repeating: 0.5, count: 12 * 16_000))
            _ = await begun.wait(upTo: .seconds(20))
            early.takeIsOver(count: seconds * 16_000)
            keyIsUp.resolve(true)
            let pieces = await early.finish()
            XCTAssertEqual(!pieces.isEmpty, isKept, "\(seconds) s")
            XCTAssertEqual(early.hasBegun, isKept, "\(seconds) s")
        }
    }

    /// He goes on before it is read: it gives the processor back, and the next pause
    /// begins anew. What was read before he went on is kept, should he say nothing.
    func testWhereHeGoesOnTheReadingStops() async {
        let speech = [Float](repeating: 0.5, count: 5 * 16_000), quiet = [Float](repeating: 0.001, count: 16_000)
        let begun = MeasurementBox<Int>(), stopped = MeasurementBox<Int>(), slow = MeasurementBox<Bool>()
        let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in
            begun.set((begun.get() ?? 0) + 1)
            if slow.get() == true, (try? await Task.sleep(for: .seconds(20))) == nil { stopped.set(1); return nil }
            return clean
        }) { _ in true }
        early.hear(speech + quiet)
        slow.set(true)
        early.heard(first("um we we should"), in: speech + quiet, baseOffset: 0)
        for _ in 0..<30_000 where begun.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
        early.goesOn()
        for _ in 0..<30_000 where stopped.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(stopped.get(), 1)

        slow.set(false)
        early.hear(quiet)
        early.heard(first(printer), in: speech + quiet + quiet, baseOffset: 0)
        let take = speech + quiet + quiet
        let read = await early.whole(of: take + quiet, saying: printer)
        XCTAssertEqual(read?.text, clean)
        early.goesOn()
        let kept = await early.whole(of: take, saying: printer)
        XCTAssertEqual(kept?.text, clean)
        // Three microphones joined at the end are another sound than the first one alone.
        let joined = await early.whole(of: take.map { $0 / 2 }, saying: printer)
        XCTAssertNil(joined)
        XCTAssertEqual(begun.get(), 2)
    }

    /// While it is still being read when the key comes up, nobody begins again.
    func testTheReadingOfThePauseIsWaitedFor() async {
        let speech = [Float](repeating: 0.5, count: 5 * 16_000), quiet = [Float](repeating: 0.001, count: 16_000)
        let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in
            try? await Task.sleep(for: .milliseconds(150))
            return Task.isCancelled ? nil : clean
        }) { _ in true }
        early.hear(speech + quiet)
        early.heard(first(printer), in: speech + quiet, baseOffset: 0)
        early.takeIsOver()
        let writing = writing("Another text.", samples: speech + quiet, early: early)
        writing.begin(first(printer))
        let written = await text(writing)
        XCTAssertEqual(written, clean)
        XCTAssertEqual(heard.first, [])
    }

    /// The whole take came to nothing: the parts of it that were read may lack a word
    /// the first one has heard, even a "not". So the first one's text stays.
    func testAWholeReadingThatFailsLeavesTheFirstText() async {
        let spoken = "please do not send the blue parcel to the office before the driver calls the front desk and confirms the street address with the manager this afternoon"
        for seconds in [14, 19] {
            // While the person speaks it misses the "not".
            let early = EarlyEnglish(LeadingEnglishSource { samples, _ in
                spoken.split(separator: " ").filter { $0 != "not" }.prefix(samples.count / 6_400).joined(separator: " ")
            }) { _ in true }
            early.hear(.init(repeating: 0.5, count: 11 * 16_000))
            _ = await early.finish()
            let writing = writing(nil, samples: .init(repeating: 0.5, count: seconds * 16_000), early: early)
            writing.begin(first(spoken))
            let written = await text(writing)
            XCTAssertTrue(written == nil || written == spoken, written ?? "")
        }
    }

    /// What was read while the person spoke counts only where the whole take isn't
    /// there in time: words get lost where two readings meet.
    func testAShortTakeIsReadWhole() async {
        let spoken = "so we should call the printer tomorrow because the paper is gone and nobody has ordered any more of it then ask the office for the key to the cellar and bring two lamps"
        let whole = "So we should call the printer tomorrow because the paper is gone and nobody has ordered any more of it, then ask the office for the key to the cellar and bring two lamps."
        for slow in [Duration.zero, .seconds(30)] {
            // What it reads early it writes in capitals.
            let early = EarlyEnglish(LeadingEnglishSource { samples, _ in
                spoken.uppercased().split(separator: " ").prefix(samples.count / 6_400).joined(separator: " ")
            }) { _ in true }
            early.hear(.init(repeating: 0.5, count: 11 * 16_000))
            _ = await early.finish()
            let before = heard.first.count
            let writing = writing(whole, slow: slow, samples: .init(repeating: 0.5, count: 14 * 16_000), early: early)
            writing.begin(first(spoken))
            let written = await text(writing, within: slow == .zero ? .seconds(20) : .milliseconds(300)) ?? ""
            XCTAssertEqual(heard.first.count, before + 1, "it is asked for the take once")
            guard slow != .zero else { XCTAssertEqual(written, whole); continue }
            XCTAssertEqual(written.lowercased(), spoken)
            XCTAssertTrue(written.hasPrefix("SO WE SHOULD CALL"), written)
            XCTAssertTrue(written.hasSuffix("bring two lamps"), written)
        }
    }

    func testLateIsNothing() async {
        let writing = writing(clean, slow: .seconds(10))
        writing.begin(first(printer))
        let began = ContinuousClock.now
        let written = await text(writing, within: .milliseconds(200))
        XCTAssertNil(written)
        XCTAssertLessThan(began.duration(to: .now), .seconds(5))
    }

    func testAnotherLanguageOrNothingIsNotRead() async {
        for text in ["", "oui on va appeler l'imprimeur demain"] {
            let writing = writing(clean)
            writing.begin(first(text))
            let written = await writing.finish(by: .now + .seconds(20))
            XCTAssertNil(written, text)
        }
        XCTAssertEqual(heard.first, [])
    }

    func testCancelledItIsNothing() async {
        let writing = writing(clean) {
            try? await Task.sleep(for: .seconds(60))
            return nil
        }
        writing.begin(first(printer))
        writing.cancel()
        let written = await writing.finish(by: .now + .seconds(20))
        XCTAssertNil(written)
        XCTAssertFalse(writing.isAccepted)
        writing.begin(first(printer))
        XCTAssertFalse(writing.isAccepted)
    }
}

extension EnglishWritingTests {
    func testLastWordQueuedBehindKeyUpIsReadEvenWhenQuiet() async {
        let speech = [Float](repeating: 0.3, count: 86_400)
        let fresh = "We should call the printer tomorrow, and ask about the paper, please."
        for level: Float in [0.4, 0.001] {
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in clean }) { _ in true }
            early.hear(speech)
            early.heard(first(printer), in: speech, baseOffset: 0)
            let paused = await early.whole(of: speech, saying: printer)
            XCTAssertEqual(paused?.text, clean)
            early.goesOn()
            let tail = [Float](repeating: level, count: 16_000)
            early.takeIsOver()
            early.hear(tail)
            let writing = writing(fresh, samples: speech + tail, early: early)
            writing.begin(first(printer))
            let written = await text(writing)
            XCTAssertEqual(written, fresh)
            XCTAssertEqual(lengths.get()?.last, speech.count + tail.count)
        }
    }

    /// The key overtakes the last buffer, and there is one more quiet word in it. The
    /// first one hears that only when it listens once more, and by then the text of the
    /// pause was taken for the whole take. Without a new word it still is.
    func testAWordTheFirstOneHearsAtLastIsNotLostToThePause() async {
        let pause = [Float](repeating: 0.3, count: 80_000) + [Float](repeating: 0, count: 6_400)
        let tail = [Float](repeating: 0.012, count: 1_600)
        let fresh = "We should call the printer tomorrow, and ask about the paper, please."
        let known = first(printer).words
        func heard(_ words: [ASRResult.Word]) -> ASRResult {
            .init(text: words.map(\.text).joined(separator: " "), words: words, audioDuration: 5.5, processingDuration: 0, usedSpeakerConditioning: true)
        }
        // It listens once more, and every word is a little later or spelled in another way.
        var again = known.map { ASRResult.Word(text: $0.text, start: $0.start + 0.04, end: $0.end + 0.04, confidence: 0.9) }
        again[2] = .init(text: "calls", start: again[2].start, end: again[2].end)
        let more = known + [.init(text: "please", start: 5.40, end: 5.49)]
        for (what, isRead, last, expected, readings) in [
            ("a new word", true, more, fresh, [88_000]), ("no new word", true, again, clean, []),
            ("a new word, only looked at in the pause", false, more, fresh, [86_400, 88_000]),
            ("no new word, only looked at", false, again, clean, [86_400]),
        ] {
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in isRead ? clean : nil }, expectsEnglish: true) { _ in true }
            early.hear(Array(pause.prefix(80_000)))
            early.hear(Array(pause.dropFirst(80_000)))
            if isRead {
                early.heard(first(printer), in: pause, baseOffset: 0)
                let paused = await early.whole(of: pause, saying: printer)
                XCTAssertEqual(paused?.text, clean, what)
            }
            early.takeIsOver()
            lengths.set([])
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource { [clean, lengths] samples, _ in
                lengths.set((lengths.get() ?? []) + [samples.count])
                return samples.count == 88_000 ? fresh : clean
            }
            let writing = EnglishWriting(source, samples: pause + tail, early: early)
            writing.begin(first(printer), isFinal: false)
            _ = await writing.isWritten()
            writing.settle(heard(last))
            let written = await text(writing)
            XCTAssertEqual(written, expected, what)
            XCTAssertEqual(lengths.get(), readings, what)
        }
    }

    /// The key comes up while the pause is being looked at, and the first one's words are
    /// there before that is through. It is the sound that will be written: nobody
    /// stops it to begin again.
    func testTheKeyDoesNotStopTheLookAtThePause() async {
        let speech = [Float](repeating: 0.3, count: 80_000), quiet = [Float](repeating: 0.001, count: 3_200)
        let looks = MeasurementBox<Int>(), stopped = MeasurementBox<Int>()
        let early = EarlyEnglish(LeadingEnglishSource(voice: nil, hearAhead: { _, _ in
            looks.set((looks.get() ?? 0) + 1)
            if (try? await Task.sleep(for: .milliseconds(300))) == nil { stopped.set((stopped.get() ?? 0) + 1) }
        }, read: { _, _, _ in nil }), expectsEnglish: true) { _ in true }
        early.hear(speech)
        early.hear(quiet)
        for _ in 0..<30_000 where looks.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
        early.takeIsOver()
        let writing = writing(clean, samples: speech + quiet, early: early)
        writing.begin(first(printer))
        let written = await text(writing)
        XCTAssertEqual(written, clean)
        XCTAssertEqual(looks.get(), 1)
        XCTAssertNil(stopped.get())
        // Something loud: that was not the end of the take.
        let more = EarlyEnglish(LeadingEnglishSource(voice: nil, hearAhead: { _, _ in
            looks.set(5)
            if (try? await Task.sleep(for: .seconds(20))) == nil { stopped.set(1) }
        }, read: { _, _, _ in nil }), expectsEnglish: true) { _ in true }
        more.hear(speech)
        more.hear(quiet)
        for _ in 0..<30_000 where looks.get() != 5 { try? await Task.sleep(for: .milliseconds(2)) }
        more.hear(speech)
        for _ in 0..<30_000 where stopped.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(stopped.get(), 1)
    }

    /// The look goes on, but he spoke again after the pause, so quietly that nothing loud
    /// came: the take is read with those words, whether they are known at once or only
    /// when the first one has listened once more.
    func testTheLookAtAPauseNeverStandsForQuietWordsAfterIt() async {
        let looked = [Float](repeating: 0.3, count: 80_000) + [Float](repeating: 0.001, count: 3_200)
        let take = looked + [Float](repeating: 0.012, count: 16_000)
        let known = first(printer).words, fresh = "We should call the printer tomorrow, and ask about the paper, please."
        let more = known + [ASRResult.Word(text: "please", start: 5.5, end: 5.9)]
        func heard(_ words: [ASRResult.Word]) -> ASRResult {
            .init(text: words.map(\.text).joined(separator: " "), words: words, audioDuration: 6.2, processingDuration: 0, usedSpeakerConditioning: true)
        }
        for isLate in [false, true] {
            let looks = MeasurementBox<Int>()
            let early = EarlyEnglish(LeadingEnglishSource(voice: nil, hearAhead: { _, _ in
                looks.set(1)
                try? await Task.sleep(for: .milliseconds(200))
            }, read: { _, _, _ in nil }), expectsEnglish: true) { _ in true }
            early.hear(Array(looked.prefix(80_000)))
            early.hear(Array(looked.suffix(3_200)))
            for _ in 0..<30_000 where looks.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
            early.hear(Array(take.suffix(16_000)))
            early.takeIsOver()
            lengths.set([])
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource { [clean, lengths] samples, _ in
                lengths.set((lengths.get() ?? []) + [samples.count])
                return samples.count == take.count ? fresh : clean
            }
            let writing = EnglishWriting(source, samples: take, early: early)
            writing.begin(heard(isLate ? known : more), isFinal: !isLate)
            if isLate {
                _ = await writing.isWritten()
                writing.settle(heard(more))
            }
            let written = await text(writing)
            XCTAssertEqual(written, fresh, "late: \(isLate)")
            XCTAssertEqual(lengths.get()?.last, take.count, "late: \(isLate)")
        }
    }

    /// He goes on so softly that the first one doesn't hear it. The second one's text is
    /// enough to spare it another listening, so that text has to be one of all the sound.
    func testAPauseStandsOnlyWhereNothingBehindItIsUnread() async {
        func sounds(_ loudness: Float, _ count: Int) -> [Float] {
            (0..<count).map { ($0 / 40).isMultiple(of: 2) ? loudness : -loudness }
        }
        let speech = sounds(0.3, 80_000), quiet = [Float](repeating: 0.0001, count: 3_200), soft = sounds(0.012, 6_400)
        let click = [Float](repeating: 0.012, count: 320) + [Float](repeating: 0.0001, count: 6_080)
        for (what, isRead, gap, tail, readings) in [
            ("read, then soft words", true, 8_000, soft, [97_600]), ("looked at, then soft words", false, 8_000, soft, [97_600]),
            // So little quiet in all of the take that the soft words are its quietest tenth.
            ("read, then soft words soon", true, 3_200, soft, [92_800]), ("looked at, then soft words soon", false, 3_200, soft, [92_800]),
            ("read, then the key", true, 8_000, click, []), ("looked at, then the key", false, 8_000, click, [83_200]),
        ] {
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in isRead ? clean : nil }, expectsEnglish: true) { _ in true }
            early.hear(speech)
            early.hear(quiet)
            if isRead {
                early.heard(first(printer), in: speech + quiet, baseOffset: 0)
                let paused = await early.whole(of: speech + quiet, saying: printer)
                XCTAssertEqual(paused?.text, clean, what)
            }
            let rest = [Float](repeating: 0.0001, count: gap) + tail
            early.hear(rest)
            early.takeIsOver()
            lengths.set([])
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource { [clean, lengths] samples, _ in
                lengths.set((lengths.get() ?? []) + [samples.count])
                return clean
            }
            let writing = EnglishWriting(source, samples: speech + quiet + rest, early: early)
            writing.begin(first(printer))
            let isEnough = await writing.isWritten()
            XCTAssertTrue(isEnough, what)
            XCTAssertEqual(lengths.get(), readings, what)
        }
    }

    func testTheLastWordOnceMoreIsNewAlsoWhereAnEarlierOneWasCorrected() {
        let before = ["code", "five", "seven", "five"]
        for (words, isNew) in [
            (["code", "five", "seven", "five"], false), (["Code", "5", "seven,", "Five."], false),
            (["code", "five", "seven", "five", "five"], true), (["code", "nine", "seven", "five", "five"], true),
            (["code", "five", "seven", "nine"], true), (["code", "nine", "seven", "five"], false),
        ] { XCTAssertEqual(EarlyEnglish.endsAnew(words, since: before), isNew, words.joined(separator: " ")) }
    }

    /// Voice 5.1 ends the last word of a take late, up to six tenths of a second behind
    /// the last loud place. What was looked at in the pause is still all of the take.
    func testAWordThatEndsLateDoesNotCostThePause() async {
        let quiet = [Float](repeating: 0.001, count: 1_600)
        var said = first(printer).words
        said[said.count - 1] = .init(text: said.last!.text, start: 4.8, end: 5.55)
        for (what, isRead, last, readings) in [
            ("read", true, said, []), ("only looked at", false, said, [83_200]),
            ("a new word in the quiet", false, said.dropLast() + [ASRResult.Word(text: "paper", start: 5.1, end: 5.55)], [92_800]),
            ("a word that goes on", false, said.dropLast() + [ASRResult.Word(text: "paper", start: 4.8, end: 6.1)], [92_800]),
        ] as [(String, Bool, [ASRResult.Word], [Int])] {
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in isRead ? clean : nil }, expectsEnglish: true) { _ in true }
            var sound = [Float](repeating: 0.3, count: 80_000)
            early.hear(sound)
            for _ in 0..<2 { early.hear(quiet); sound += quiet }
            if isRead {
                early.heard(first(printer), in: sound, baseOffset: 0)
                let paused = await early.whole(of: sound, saying: printer)
                XCTAssertEqual(paused?.text, clean, what)
            }
            for _ in 0..<6 { early.hear(quiet); sound += quiet }
            early.takeIsOver()
            lengths.set([])
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource { [clean, lengths] samples, _ in
                lengths.set((lengths.get() ?? []) + [samples.count])
                return clean
            }
            let writing = EnglishWriting(source, samples: sound, early: early)
            writing.begin(.init(text: printer, words: last, audioDuration: 5.8, processingDuration: 0, usedSpeakerConditioning: true))
            let written = await text(writing)
            XCTAssertEqual(written, clean, what)
            XCTAssertEqual(lengths.get(), readings, what)
        }
    }

    func testShortPauseCannotStandForAnUndeliveredQuietTail() async {
        let early = EarlyEnglish(LeadingEnglishSource { _, _ in nil }, expectsEnglish: true) { _ in true }
        let speech = [Float](repeating: 0.3, count: 80_000)
        let quiet = [Float](repeating: 0.001, count: EarlyEnglish.pause)
        early.hear(speech)
        early.hear(quiet)
        early.takeIsOver()
        XCTAssertNotNil(early.lookedAhead(of: speech + quiet))
        XCTAssertNil(early.lookedAhead(of: speech + quiet + quiet))
    }
}

extension EnglishWritingTests {
    func testOnlyANewWordBeyondThePauseReopensAFinalReading() async {
        let speech = [Float](repeating: 0.3, count: 80_000)
        let quiet = [Float](repeating: 0, count: 6_400)
        let pause = speech + quiet, samples = pause + [Float](repeating: 0.012, count: 1_600)
        let old = first(printer)
        let fresh = "We should call the printer tomorrow, and ask about the paper, please."
        for (read, settledEarly, word, start, end, again, expired) in [
            (true, false, "please", 5.3, 5.49, true, false), (true, true, "please", 5.3, 5.49, true, false),
            (false, false, "please", 5.3, 5.49, true, false), (true, false, "please", 5.3, 5.4, false, false),
            (true, false, "Paper.", 5.3, 5.49, false, false), (true, false, "please", 5.3, 5.49, false, true),
            // It began before the quiet: its end is only late, and the second one has heard it.
            (true, false, "please", 4.8, 5.49, false, false), (false, false, "please", 4.8, 5.49, false, false),
            // The last word once more, as in "five five", is a new word, too.
            (true, false, "paper", 5.3, 5.49, true, false), (true, true, "paper", 5.3, 5.49, true, false),
            (false, false, "paper", 5.3, 5.49, true, false), (true, false, "paper", 5.3, 5.49, false, true)
        ] {
            let early = EarlyEnglish(LeadingEnglishSource { [clean] _, _ in clean }) { _ in true }
            early.hear(speech)
            early.hear(quiet)
            if read { early.heard(old, in: pause, baseOffset: 0) }
            early.takeIsOver()
            let words = (word == "Paper." ? Array(old.words.dropLast()) : old.words)
                + [ASRResult.Word(text: word, start: start, end: end)]
            let last = ASRResult(text: words.map(\.text).joined(separator: " "), words: words,
                                 audioDuration: 5.5, processingDuration: 0, usedSpeakerConditioning: true)
            lengths.set([])
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.scope = TakeScope(end: .now + .seconds(5))
            source.leadingEnglish = LeadingEnglishSource { [lengths] data, _ in
                lengths.set((lengths.get() ?? []) + [data.count])
                return fresh
            }
            let writing = EnglishWriting(source, samples: samples, early: early)
            if settledEarly { writing.settle(last) }
            writing.begin(old)
            if !settledEarly {
                _ = await writing.isWritten()
                if expired { source.scope?.cap(at: .now) }
                writing.settle(last)
            }
            let result = await text(writing)
            XCTAssertEqual(result, expired ? nil : again || !read ? fresh : clean, "\(word) at \(start), settled early \(settledEarly)")
            XCTAssertEqual(lengths.get(), (read ? [] : [pause.count]) + (again ? [samples.count] : []))
        }
    }
}

extension EnglishWritingTests {
    private struct Spelling: TextProcessing {
        func run(_ text: String) -> TextPipeline.Run { TextPipeline().run(text) }

        func run(_ text: String, timedWords: [TimedWordSpan], scoreSpan: AcousticSpanScorer?) -> TextPipeline.Run {
            let score = scoreSpan?(text, 0, 100)
            return run(score == 1 ? "Scored original." : text)
        }
    }

    func testLateLockedReadingLeavesTimeToCheckTheDraft() async {
        let first = first(printer), samples = recorded
        for (shared, scores, slow) in [(true, false, false), (false, true, false), (true, true, true)] {
            let entered = MeasurementBox<Bool>(), checked = MeasurementBox<Bool>()
            let clock = HandClock(), stalled = DispatchSemaphore(value: 0)
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource(voice: { _ in
                .init(mark: [1], lock: (0..<100).flatMap { _ in [0.4, 0.4, 1, 1] })
            }, hearAhead: { _, _ in }) { [clean] _, _, person in
                if person == nil { return clean + " And ask him about the folders." }
                // The draft is written by now, and this reading only ends when it is given up.
                entered.set(true)
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
            let scope = TakeScope(end: clock.start + .milliseconds(shared ? 250 : 2500), clock: clock)
            source.scope = scope
            let writing = EnglishWriting(source, samples: samples, early: nil)
            scope.addOptionalWait { if !writing.isAccepted { writing.cancel() } }
            writing.begin(first)
            let score: AcousticSpanScorer = { [printer] text, _, _ in
                if text == printer { return slow ? 1 : nil }
                checked.set(true)
                if slow {
                    // It takes 20 of the 25 ms that are left, and never answers.
                    clock.advance(by: .milliseconds(20))
                    stalled.wait()
                }
                return nil
            }
            let take = SecondHearing(
                text: printer, words: first.words, samples: samples, stretches: [.init(range: samples.indices, text: printer)],
                early: nil, source: source, isLocked: true, pipeline: Spelling(), scorer: scores ? score : nil,
                displaced: false, cleaning: nil, writing: writing
            )
            async let answer = DictationController.hearAgain(take)
            // The last 25 ms of the shared end, or of the 350 a person waits for it.
            let lastMoments = clock.start + .milliseconds((shared ? 250 : 350) - 25)
            await clock.hasSleeper(until: lastMoments)
            await untilTrue("the second reading begins") { entered.get() == true }
            clock.advance(to: lastMoments)
            let result = await answer
            stalled.signal()
            scope.cancel()
            XCTAssertEqual(entered.get(), true)
            XCTAssertEqual(checked.get() == true, scores)
            XCTAssertEqual(result.written?.text, slow ? nil : clean)
            if slow { XCTAssertEqual(result.run.output.text, "Scored original.") }
        }
    }

    /// The draft can land after the last moments have begun. What is left of them still
    /// checks it.
    func testADraftThatLandsInTheLastMomentsLeavesTheRestForTheCheck() async {
        let clock = HandClock(), end = clock.start + .milliseconds(250), entered = MeasurementBox<Bool>()
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.scope = TakeScope(end: end + .seconds(1), clock: clock)
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in
            .init(mark: [1], lock: (0..<100).flatMap { _ in [0.4, 0.4, 1, 1] })
        }, hearAhead: { _, _ in }) { [clean] _, _, person in
            guard person == nil else {
                // The draft is written by now, and this reading only ends when it is given up.
                entered.set(true)
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
            try? await clock.sleep(until: end - .milliseconds(18), tolerance: .zero)
            return clean + " And ask him about the folders."
        }
        let writing = EnglishWriting(source, samples: recorded, early: nil)
        writing.begin(first(printer))
        async let answer = writing.finish(by: end, checkingSpelling: true)
        // It looks for a draft with 25 and with 20 ms left, and there is none yet.
        for left in [25, 20] {
            await clock.hasSleeper(until: end - .milliseconds(left))
            XCTAssertNil(entered.get())
            clock.advance(to: end - .milliseconds(left))
        }
        await clock.hasSleeper(until: end - .milliseconds(15))
        clock.advance(to: end - .milliseconds(18))
        await untilTrue("the second reading begins") { entered.get() == true }
        clock.advance(to: end - .milliseconds(15))
        let written = await answer
        XCTAssertEqual(written?.isDraft, true)
        XCTAssertEqual(clock.now.duration(to: end), .milliseconds(15))
    }

    /// The next take can need the recognizer while the draft's spelling is asked for.
    /// The original was heard and checked by then, and it stays checked.
    func testTheCheckedOriginalStaysWhereTheDraftIsCutOff() async {
        let first = first(printer), samples = recorded, asked = MeasurementBox<Bool>()
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource(read: { [clean] _, _ in clean })
        let scope = TakeScope(end: .now + .seconds(20))
        source.scope = scope
        let writing = EnglishWriting(source, samples: samples, early: nil)
        writing.begin(first)
        let result = await DictationController.hearAgain(SecondHearing(
            text: printer, words: first.words, samples: samples, stretches: [.init(range: samples.indices, text: printer)],
            early: nil, source: source, isLocked: false, pipeline: Spelling(), scorer: { [printer] text, _, _ in
                if text == printer { return 1 }
                asked.set(true)
                scope.endOptionalWaits()
                return nil
            }, displaced: false, cleaning: nil, writing: writing
        ))
        XCTAssertEqual(asked.get(), true)
        XCTAssertNil(result.written)
        XCTAssertEqual(result.run.output.text, "Scored original.")
    }

    /// The next key release can end optional waits after the original finished
    /// scoring but before the helper's voice-specific pass completes. Because
    /// the checked original is stored as soon as its own task completes, the
    /// checked name survives instead of re-running unscored.
    func testNextKeyUpAfterCheckedOriginalBeforeDraftScoringKeepsCheckedName() async throws {
        let first = first(printer), samples = recorded
        let checked = MeasurementBox<Bool>(), retrying = MeasurementBox<Bool>()
        let scope = TakeScope(end: .now + .seconds(2))
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.scope = scope
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in
            .init(mark: [1], lock: (0..<75).flatMap { _ in [0.4, 0.4, 1, 1] })
        }, hearAhead: { _, _ in }) { [clean] _, _, person in
            if person == nil { return clean + " And ask him about the folders." }
            retrying.set(true)
            try? await Task.sleep(for: .seconds(4))
            return nil
        }
        let writing = EnglishWriting(source, samples: samples, early: nil)
        scope.addOptionalWait { if !writing.isAccepted { writing.cancel() } }
        writing.begin(first)
        let take = SecondHearing(
            text: printer, words: first.words, samples: samples, stretches: [.init(range: samples.indices, text: printer)],
            early: nil, source: source, isLocked: true, pipeline: Spelling(),
            scorer: { [printer] text, _, _ in
                guard text == printer else { return nil }
                checked.set(true)
                return 1
            }, displaced: false, cleaning: nil, writing: writing
        )
        let answer = Task { await DictationController.hearAgain(take) }
        for _ in 0..<200 where checked.get() != true || retrying.get() != true {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(checked.get(), true)
        XCTAssertEqual(retrying.get(), true)
        try await Task.sleep(for: .milliseconds(25))
        scope.endOptionalWaits()
        let output = await answer.value
        XCTAssertEqual(output.run.output.text, "Scored original.")
        scope.cancel()
    }
}
