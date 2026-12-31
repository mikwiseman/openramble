@testable import DictationCore
import Foundation
import XCTest

/// When a dictation is read by the second recognizer for `TwoReaders`, and when it isn't.
final class TwiceReadTests: XCTestCase {
    private func take(_ text: String) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index), end: Double(index) + 0.4, confidence: 0.9)
        }
        return ASRResult(text: text, words: words, audioDuration: 4, processingDuration: 0.1)
    }

    private func source(hears text: String?, asked: Counter = Counter()) -> SecondEarSource {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("nicht") })
        source.limit = { _ in .seconds(10) }
        source.sureEnglish = { _ in
            asked.add()
            return text?.split(separator: " ").enumerated().map { index, word in
                TwoReaders.Word(text: String(word), certainty: 0.99, start: Double(index), end: Double(index) + 0.4)
            }
        }
        return source
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var count: Int { lock.withLock { number } }
        func add() { lock.withLock { number += 1 } }
    }

    private func read(
        _ signs: [Double], _ first: ASRResult, _ source: SecondEarSource, expectsEnglish: Bool = true, samples: Int = 16_000
    ) async throws -> TwiceRead {
        try await DictationController.readTwice(
            XCTUnwrap(AimSigns(signs)), recognized: first, samples: [Float](repeating: 0.1, count: samples), by: source,
            expectsEnglish: expectsEnglish, scope: TakeScope(), begins: {}
        )
    }

    private let whisper = [1.0, 0, 0, 0, 0, -0.5], voice = [0.0, 0, 1, 0, 0, -0.5]

    /// After a dictation in Russian the first one misses a soft English whisper. The second
    /// one is asked all the same, and knows whether it was English. Whatever it can't say
    /// for sure leaves the ways back from silence open.
    func testAfterAnotherLanguageOnlyASureEnglishWhisperCounts() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0], nobody = [0, 0, 0.2, 0, 0.8, -20]
        for (what, signs, first, hears, certainty, counts, reads) in [
            ("missed", whisper, "", "so I told him", 0.99, true, 1), ("three words", whisper, "mend it", "so I told him", 0.8, true, 1),
            ("alone", alone, "", "so I told him", 0.99, true, 1), ("unsure", whisper, "", "so I told him", 0.79, false, 1),
            ("too short", whisper, "", "so I told", 0.99, false, 1), ("German", whisper, "", "das war es nicht", 0.99, false, 1),
            ("no answer", whisper, "", nil, 0, false, 1), ("nobody", nobody, "", "so I told him", 0.99, false, 0),
            ("aloud", voice, "", "so I told him", 0.99, false, 0), ("Russian", whisper, "это было вчера", "so I told him", 0.99, false, 0),
        ] as [(String, [Double], String, String?, Double, Bool, Int)] {
            let asked = Counter(), began = Counter(), lips = Counter()
            var source = source(hears: hears, likeness: 0.4, following: "so I told him")
            source.sureEnglish = { _ in
                asked.add()
                return hears?.split(separator: " ").map { .init(text: String($0), certainty: certainty, start: 0, end: 1) }
            }
            var look = look("so I told him", isKnown: true)
            look.isAsked = { lips.add() }
            let read = try await DictationController.readTwice(
                XCTUnwrap(AimSigns(signs)), recognized: take(first), samples: [Float](repeating: 0.1, count: 32_000), by: source,
                expectsEnglish: false, scope: TakeScope(), look: look, begins: { began.add() }
            )
            if counts {
                guard case .text("so I told him", _, true, _) = read else { XCTFail("\(what): \(read)"); continue }
            } else {
                XCTAssertEqual(read, .notAsked, what)
            }
            XCTAssertEqual([asked.count, began.count, lips.count], [reads, counts ? 1 : 0, reads], what)
        }
    }

    // MARK: - The reading that follows the person's voice (`SecondEarSource.followingEnglish`)

    private func source(
        hears text: String?, following own: String?, asked: Counter = Counter(), after pause: Duration = .zero
    ) -> SecondEarSource {
        var source = source(hears: text)
        source.followingEnglish = { english, _ in
            XCTAssertEqual(english, text, "it reads faster knowing the other one")
            asked.add()
            try? await Task.sleep(for: pause)
            return own
        }
        return source
    }

    func testAReadingThatLostMostOfTheWordsLeavesTheFirstOnes() async throws {
        for own in ["send", "", "... ..."] {
            let read = try await read(
                whisper, take("send the blue file to me"), source(hears: "so I told him that we should go", following: own)
            )
            XCTAssertEqual(read, .first, own)
        }
    }

    /// Voice Lock gives a whisper up beside a loud neighbour sooner than the English model does.
    func testABlankLockBesideOthersIsReadByTheOneThatFollowsTheVoice() async throws {
        let heard = try await read(whisper, take(""), source(hears: "so I told him that", following: "call him in march"))
        guard case .text("call him in march", _, false, nil) = heard else { return XCTFail("\(heard)") }
        for own in ["", nil] {
            let nothing = try await read(whisper, take(""), source(hears: "so I told him that", following: own))
            XCTAssertEqual(nothing, .blank, "what the free one heard is somebody else's")
        }
        let both = try await read(whisper, take(""), source(hears: "so I told him that", following: "so I told him that"))
        XCTAssertEqual(both.words(orFirst: "-"), "so I told him that")
    }

    /// The reading that follows the voice can lose its way in a long whisper and write one sentence to the end, slowly
    /// enough to be believed. Then it has heard nothing.
    func testAReadingThatGoesInCirclesHasHeardNothing() async throws {
        let circle = "so I told him " + String(repeating: "and I will write on it ", count: 12)
        for seen in [nil, "call him in march about the house"] as [String?] {
            var texts: [String] = []
            for own in [circle, ""] {
                var source = source(hears: "so I told him that we should go", following: own)
                source.lipListeners = listeners(following: own)
                let read = try await read("send the blue file to me", source, look(seen, isKnown: true), samples: 416_000)
                texts.append(read.words(orFirst: "send the blue file to me") ?? "")
            }
            XCTAssertFalse(texts[0].contains("write"), seen ?? "-")
            XCTAssertEqual(texts[0], texts[1], seen ?? "-")
        }
    }

    // MARK: - The lips (`LipTeam`)

    private func listeners(likeness: Float = 0.4, following own: String? = nil) -> LipListeners {
        LipListeners(
            judge: { sentences, _ in
                sentences.map { .init(chances: $0.split(separator: " ").map { _ in -0.1 } + [-0.1], written: $0.capitalized + ".") }
            },
            follow: own.map { own in { @Sendable _, _ in own } },
            likeness: { _ in [likeness, likeness, 0, 0.9] }
        )
    }

    /// The lips say a sentence and are sure of it, less so of the others.
    private func look(_ sentence: String?, isKnown: Bool = false, asked: Counter = Counter()) -> LipLook {
        let mouth = KnownMouth()
        if isKnown {
            _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4)
            mouth.accept(.forAWhile)
        }
        return LipLook(mouth: mouth) {
            asked.add()
            return sentence.map { sentence in
                LipReading(sentence: sentence) { sentences in
                    sentences.map { text in Array(repeating: text == sentence ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
                }
            }
        }
    }

    private func read(
        _ first: String, _ source: SecondEarSource, _ look: LipLook, signs: [Double]? = nil, expectsEnglish: Bool = true,
        samples: Int = 32_000, isProven: Bool = true, isUntaught: Bool = false
    ) async throws -> TwiceRead {
        try await DictationController.readTwice(
            XCTUnwrap(AimSigns(signs ?? whisper)), recognized: take(first), samples: [Float](repeating: 0.1, count: samples), by: source,
            expectsEnglish: expectsEnglish, scope: TakeScope(), look: look, isProven: isProven, isUntaught: isUntaught, begins: {}
        )
    }

    /// Every ear hears only the colleague, one dictation after the other. The third one is read off the lips, too.
    func testUnderAVeryLoudColleagueTheLipsAreBelievedEveryTime() async throws {
        let mouth = KnownMouth()
        _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4)
        mouth.accept(.forAWhile)
        var source = source(hears: "so many of us had to wait", likeness: 0.05)
        source.lipListeners = listeners(likeness: 0.05, following: "they all know a man who sold it")
        func written(_ kept: Double) async throws -> String? {
            let look = LipLook(mouth: mouth) {
                LipReading(sentence: "bring the green cup", sureness: -0.1) { texts in
                    texts.map { text in Array(repeating: text == "bring the green cup" ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
                }
            }
            var signs = whisper
            signs[5] = kept
            return try await read("", source, look, signs: signs, isProven: false).words(orFirst: "")
        }
        for _ in 0..<5 {
            let text = try await written(-12)
            XCTAssertEqual(text, "Bring The Green Cup.")
        }
        // Where nobody was louder, somebody else may sit there after the second time.
        for _ in 0..<2 { _ = try await written(-1) }
        let text = try await written(-1)
        XCTAssertNotEqual(text, "Bring The Green Cup.")
    }

    /// A film of 22 seconds, read in as many stretches as there are sentences, 4 seconds each.
    /// - Parameter asked: gets what the lips are asked about in each of them.
    private func longLook(_ sentences: [String], sureness: Double = -0.1, asked: @escaping @Sendable (Int, [String]) -> Void = { _, _ in }) -> LipLook {
        let mouth = KnownMouth()
        _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4)
        mouth.accept(.forAWhile)
        return LipLook(mouth: mouth) {
            LipReading(parts: sentences.enumerated().map { index, sentence in
                LipReading.Part(sentence: sentence, end: Double(index + 1) * 4 - 0.3) { texts in
                    asked(index, texts)
                    return texts.map { text in
                        guard !text.isEmpty else { return [] }
                        return Array(repeating: text == sentence ? -0.1 : -4, count: text.split(separator: " ").count + 1)
                    }
                }
            }, sureness: sureness)
        }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int: [String]] = [:]
        subscript(part: Int) -> [String]? { lock.withLock { all[part] } }
        func add(_ part: Int, _ texts: [String]) { lock.withLock { all[part] = texts } }
    }

    /// Four words in each stretch, a word a second. The colleague is louder in the first, the
    /// second has it wrong in the last, and nobody saw the mouth in the middle.
    func testALongWhisperIsDecidedStretchByStretch() async throws {
        let asked = Asked()
        let look = longLook(["call him in march", "", "bring the green cup"], asked: { asked.add($0, $1) })
        let read = try await read(
            "Call him in March and send the file bring the clean cup",
            source(hears: "so I told him and send the file bring the green cup", likeness: 0.4), look, samples: 352_000
        )
        guard case let .text(text, _, _, _) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(LipTeam.words(text), LipTeam.words("call him in march and send the file bring the green cup"))
        XCTAssertEqual(asked[0], ["so I told him", "Call him in March", "call him in march"], "and nothing of another stretch")
        XCTAssertNil(asked[1], "no mouth to ask")
        XCTAssertEqual(asked[2], ["bring the green cup", "bring the clean cup", "bring the green cup"])
    }

    /// Nobody saw the mouth in the middle, and no reading followed the voice. The free one wrote the
    /// colleague there, and the first one knows the person.
    func testWhereNobodySawTheMouthTheFirstReadingStays() async throws {
        let read = try await read(
            "Call him in March and send the file bring the green cup",
            source(hears: "call him in march so I told him bring the green cup", likeness: 0.4),
            longLook(["call him in march", "", "bring the green cup"]), samples: 352_000
        )
        guard case let .text(text, _, _, _) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(LipTeam.words(text), LipTeam.words("call him in march and send the file bring the green cup"))
    }

    /// Alone in the room somebody turns away for the end, and the English model stops there.
    func testWhereNobodySawTheMouthTheEnglishModelLosesNoWords() async throws {
        for all in ["call him in march but do not tell him yet", "call him in march but not before noon"] {
            let read = try await read(
                all, source(hears: "call him in march", likeness: 0.4, following: "call him in march"),
                longLook(["call him in march", ""]), signs: [0, 1, 0, 0, 0, 0], samples: 224_000
            )
            XCTAssertEqual(LipTeam.words(read.words(orFirst: all) ?? ""), LipTeam.words(all))
        }
    }

    /// Over 18 seconds a hand and a turned head made the reader guess, and its guesses replaced a sentence that the
    /// ears had right.
    func testAGuessOfTheLipsLeavesALongWhisperToTheEars() async throws {
        for (sureness, expected) in [(-0.6, "call him in marsh bring the green cup"), (-0.3, "call him in march bring the green cup")] {
            let read = try await read(
                "", source(hears: "so I told him that we go now", likeness: 0.4, following: "call him in marsh bring the green cup"),
                longLook(["call him in march", "bring the green cup"], sureness: sureness), samples: 352_000
            )
            XCTAssertEqual(LipTeam.words(read.words(orFirst: "") ?? ""), LipTeam.words(expected))
        }
    }

    /// Of somebody whose voice nobody taught, a film in stretches has no say. So nobody reads it, and the words wait for nothing.
    func testNobodyWaitsForALongFilmOfSomebodyNew() async throws {
        for (samples, reads) in [(160_000, 1), (224_000, 0)] {
            let asked = Counter(), film = longLook(["call him in march", "bring the green cup"])
            let read = try await read(
                "call him in march", source(hears: "call him in march", likeness: 0.4),
                LipLook(mouth: film.mouth) {
                    asked.add()
                    return await film.read()
                }, samples: samples, isUntaught: true
            )
            XCTAssertEqual(LipTeam.words(read.words(orFirst: "call him in march") ?? ""), LipTeam.words("call him in march"))
            XCTAssertEqual(asked.count, reads, "\(samples)")
        }
    }

    /// Beside a loud colleague only the reading that follows the voice has the person, and the lips
    /// know better what it has wrong.
    func testTheLipsWriteAStretchOfALongWhisper() async throws {
        let read = try await read(
            "", source(hears: "so I told him that we go now", likeness: 0.4, following: "call him in marsh bring the green cup"),
            longLook(["call him in march", "bring the green cup"]),
            samples: 352_000
        )
        guard case let .text(text, _, _, _) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(LipTeam.words(text), LipTeam.words("call him in march bring the green cup"))
    }

    /// `own` is what the second one hears while it follows the person's voice.
    private func source(hears text: String?, likeness: Float, following own: String? = nil) -> SecondEarSource {
        var source = source(hears: text)
        source.lipListeners = listeners(likeness: likeness, following: own)
        return source
    }

    func testWhereTheLipsHaveNoSayTheReadingThatFollowsTheVoiceWrites() async throws {
        let source = source(hears: "so I told him", likeness: 0.1, following: "call him in march")
        for seen in [nil, "", "mend a blue tile"] {
            for first in ["so I told him that", ""] {
                let read = try await read(first, source, look(seen))
                guard case .text("call him in march", _, false, _) = read else { return XCTFail("\(read)") }
            }
        }
        let silent = try await read("", self.source(hears: "so I told him", likeness: 0.1, following: ""), look(nil))
        XCTAssertEqual(silent, .blank, "nobody heard the person")
    }

    /// Alone in the room both readings of the second one say nearly the same: nobody asks the lips.
    func testAloneTheLipsAreWaitedForOnlyToVouch() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let source = source(hears: "Send the new blue file.", likeness: 0.4, following: "send a new blue file")
        let known = KnownMouth()
        known.accept(.forAWhile)
        let slow = LipLook(mouth: known) {
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        guard case .text("Send the new blue file.", _, false, _) = try await read("send the blue file", source, slow, signs: alone) else {
            return XCTFail("waits")
        }
        let asked = Counter(), look = look("send the new blue files", isKnown: true, asked: asked)
        let doubtful = try await read("send the blue file", source, look, signs: alone, isProven: false)
        guard case .text("Send the new blue file.", _, true, _) = doubtful else { return XCTFail("\(doubtful)") }
        XCTAssertEqual(asked.count, 1)
    }

    /// Beside others, or while nothing shows yet whose whisper it is, the lips may take longer
    /// than the second one. Alone, for a proven voice that both ears heard the same, they may not.
    func testHowLongTheLipsAreWaitedFor() {
        func wait(_ left: Duration?, alone: Bool, proven: Bool, agree: Bool = true) -> Duration {
            LipPatience.wait(ordinary: .milliseconds(600), left: left, isAlone: alone, isProven: proven, earsAgree: agree)
        }
        XCTAssertEqual(wait(.seconds(2), alone: false, proven: true), .seconds(2))
        XCTAssertEqual(wait(.seconds(2), alone: false, proven: false), .seconds(2))
        XCTAssertEqual(wait(.seconds(2), alone: true, proven: false), .seconds(2), "it spares a click")
        XCTAssertEqual(wait(.seconds(2), alone: true, proven: true), .milliseconds(600))
        XCTAssertEqual(wait(.seconds(2), alone: true, proven: true, agree: false), .seconds(2), "a soft whisper")
        XCTAssertEqual(wait(nil, alone: false, proven: false), .milliseconds(600), "no camera")
        XCTAssertEqual(wait(.milliseconds(200), alone: false, proven: true), .milliseconds(600), "never shorter than ever")
        XCTAssertEqual(LipPatience.longest(for: 3), .milliseconds(2_500))
        XCTAssertEqual(LipPatience.longest(for: 12), .milliseconds(2_500))
        XCTAssertEqual(LipPatience.longest(for: 30), .milliseconds(3_400), "ears and lips have more to read")
        XCTAssertEqual(LipPatience.toChoose(for: 12), .milliseconds(300))
        XCTAssertEqual(LipPatience.toChoose(for: 24), .milliseconds(600), "compared stretch by stretch")
    }

    /// The second one has 600 seconds, the lips 2,000. The clock stands until somebody sleeps
    /// until `sleeper`, and goes to `then` in one step.
    private func readSlowly(
        _ first: String = "so I told him that", lipsAfter: Duration, followedAfter: Duration = .zero, sees: Bool = true, sleeper: Duration, then: Duration
    ) async throws -> TwiceRead {
        let clock = HandClock(), own = "call him in march"
        var source = source(hears: "so I told him", likeness: 0.1, following: own)
        source.limit = { _ in .seconds(600) }
        let judge = try XCTUnwrap(source.lipListeners?.judge)
        source.lipListeners = LipListeners(
            judge: judge,
            follow: { _, _ in
                try? await clock.sleep(until: clock.start + followedAfter, tolerance: nil)
                return own
            },
            likeness: { _ in [0.1] }
        )
        let quick = look(own, isKnown: true)
        let look = LipLook(mouth: quick.mouth, read: {
            guard sees else { return nil }
            try? await clock.sleep(until: clock.start + lipsAfter, tolerance: nil)
            return Task.isCancelled ? nil : await quick.read()
        }, left: { .seconds(2_000) })
        let reading = Task { [whisper, source, first = take(first)] in
            try await DictationController.readTwice(
                XCTUnwrap(AimSigns(whisper)), recognized: first, samples: [Float](repeating: 0.1, count: 32_000), by: source,
                expectsEnglish: true, scope: TakeScope(id: .init(), clock: clock), look: look, begins: {}
            )
        }
        await clock.hasSleeper(until: clock.start + sleeper)
        try await Task.sleep(for: .milliseconds(100))
        clock.advance(to: clock.start + then)
        return try await reading.value
    }

    /// Too late even for that: whoever follows the person's voice was through long ago.
    func testLipsThatNeverAnswerLeaveTheChoiceToTheReadingThatFollowsTheVoice() async throws {
        let end = Duration.seconds(2_000) - LipPatience.toChoose(for: 0)
        let read = try await readSlowly(lipsAfter: .seconds(9_000), sleeper: end, then: end)
        guard case .text("call him in march", _, false, _) = read else { return XCTFail("\(read)") }
    }

    /// The next dictation has been said, so nobody waits for the lips any longer. What the
    /// second one heard of the person's voice lies there already and is written, just as it
    /// is where the camera sees no mouth.
    func testWhenTheNextTakeIsSaidTheReadingThatFollowsTheVoiceWrites() async throws {
        for (first, isScoring) in [("", false), ("so I told him that", false), ("", true), ("so I told him that", true)] {
            let scope = TakeScope(), known = look("call him in march", isKnown: true), earsAreThrough = ReadyLatch<Bool>()
            var source = source(hears: "so I told him", likeness: 0.1)
            source.lipListeners = LipListeners(
                judge: { _, _ in nil }, follow: { _, _ in "call him in march" },
                likeness: { _ in
                    earsAreThrough.resolve(true)
                    return [0.1]
                }
            )
            let nextIsSaid: @Sendable () async -> Void = {
                _ = await earsAreThrough.wait(upTo: .seconds(10))
                scope.endOptionalWaits()
                try? await Task.sleep(for: .seconds(30))
            }
            let look = LipLook(mouth: known.mouth) {
                if !isScoring { await nextIsSaid() }
                return LipReading(sentence: "call him in march") { _ in
                    await nextIsSaid()
                    return nil
                }
            }
            let read = try await DictationController.readTwice(
                XCTUnwrap(AimSigns(whisper)), recognized: take(first), samples: [Float](repeating: 0.1, count: 32_000), by: source,
                expectsEnglish: true, scope: scope, look: look, begins: {}
            )
            guard case .text("call him in march", _, false, nil) = read else { return XCTFail("\(isScoring), \(first): \(read)") }
        }
    }

    /// On a Mac that is short of memory the English model is read from the disk again and
    /// needs longer than its 600 seconds. The lips know the sentence, and nobody asks them
    /// without its words.
    func testTheEnglishModelMayTakeAsLongAsTheLips() async throws {
        for (sees, hasLips) in [(true, true), (false, true), (true, false)] {
            let clock = HandClock(), isLate = ReadyLatch<Bool>()
            var source = source(hears: nil, likeness: 0.4)
            source.limit = { _ in .seconds(600) }
            source.sureEnglish = { _ in
                try? await clock.sleep(until: clock.start + .seconds(900), tolerance: nil)
                return "send the new file".split(separator: " ").map { .init(text: String($0), certainty: 0.9, start: 0, end: 1) }
            }
            let quick = look("send the blue files", isKnown: true)
            let look = LipLook(
                mouth: quick.mouth, read: { sees ? await quick.read() : nil }, left: { .seconds(2_000) },
                cameTooLate: { isLate.resolve(true) }
            )
            let reading = Task { [whisper, source, first = take("mend the blue file")] in
                try await DictationController.readTwice(
                    XCTUnwrap(AimSigns(whisper)), recognized: first, samples: [Float](repeating: 0.1, count: 32_000), by: source,
                    expectsEnglish: true, scope: TakeScope(id: .init(), clock: clock), look: hasLips ? look : nil, begins: {}
                )
            }
            await clock.hasSleeper(until: clock.start + .seconds(600))
            try await Task.sleep(for: .milliseconds(100))
            clock.advance(to: clock.start + .seconds(600))
            if sees, hasLips {
                await clock.hasSleeper(until: clock.start + .seconds(2_600) - LipPatience.toChoose(for: 0) * 2)
                clock.advance(to: clock.start + .seconds(900))
                guard case .text(_, _, _, .some) = try await reading.value else { return XCTFail("the lips had no say") }
                XCTAssertNil(isLate.currentValue)
            } else {
                let read = try await reading.value
                XCTAssertEqual(read, .first, "nobody waits longer without a face")
            }
        }
    }

    /// Both ears heard the same, and nobody else is there. The lips could only vouch, so nobody
    /// waits for them, and nobody says that the Mac was too busy.
    func testLipsThatNobodyWaitsForAreNotTooLate() async throws {
        var source = source(hears: "Send the new file.", likeness: 0.4)
        source.limit = { _ in .milliseconds(300) }
        for (first, isLate) in [("send the new file", false), ("mend the new file", true)] {
            let late = ReadyLatch<Bool>(), began = ContinuousClock.now
            let slow = LipLook(mouth: KnownMouth(), read: {
                try? await Task.sleep(for: .seconds(30))
                return nil
            }, left: { .milliseconds(1_200) - began.duration(to: .now) }, cameTooLate: { late.resolve(true) })
            guard case .text("Send the new file.", _, false, nil) = try await read(first, source, slow, signs: [0, 1, 0, 0, 0, 0])
            else { return XCTFail("\(first)") }
            XCTAssertEqual(late.currentValue == true, isLate, first)
            if !isLate { XCTAssertLessThan(began.duration(to: .now), .milliseconds(800)) }
        }
    }

    /// No face in the picture is as good as no camera: the reading that follows the person's voice
    /// has as long as it has there, and where Voice Lock heard nothing its words aren't lost.
    func testWithoutAFaceTheReadingThatFollowsTheVoiceHasItsTime() async throws {
        for (first, after, then, words) in [
            ("so I told him that", 900, 900, "call him in march"), ("", 900, 900, "call him in march"),
            ("so I told him that", 9_000, 2_000, "so I told him"), ("", 9_000, 2_000, nil),
        ] as [(String, Int, Int, String?)] {
            let read = try await readSlowly(
                first, lipsAfter: .zero, followedAfter: .seconds(after), sees: false, sleeper: .seconds(after), then: .seconds(then)
            )
            if let words {
                guard case .text(words, _, false, _) = read else { XCTFail("\(first), \(after): \(read)"); continue }
            } else {
                XCTAssertEqual(read, .blank)
            }
        }
    }

    /// Whoever else sits in front of the camera says something else.
    func testAnUnknownMouthThatNobodyBearsOutHasNoWord() async throws {
        let source = source(hears: "send the new file", likeness: 0.4)
        let without = try await read(whisper, take("send the blue file"), source)
        guard case .text("send the new file", _, _, _) = without else { return XCTFail("\(without)") }
        let read = try await read("send the blue file", source, look("call him in march"))
        guard case .text("send the new file", _, _, _) = read else { return XCTFail("\(read)") }
    }

    func testWhereTheEarsAgreeTheLipsOnlyVouch() async throws {
        let source = source(hears: "Send the new file.", likeness: 0.4)
        let first = Counter(), later = Counter(), look = look("send a new file", asked: first)
        guard case .text("Send the new file.", _, _, _) = try await read("send the new file", source, look) else { return XCTFail() }
        XCTAssertTrue(look.mouth.isKnown())
        XCTAssertEqual(first.count, 1)
        look.mouth.accept(.forGood)
        let slow = LipLook(mouth: look.mouth) {
            later.add()
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        guard case .text("Send the new file.", _, _, _) = try await read("send the new file", source, slow) else { return XCTFail("waits") }
    }

    /// The numbers count what the lips changed, so both sentences are known.
    func testItIsKnownWhatWouldBeWrittenWithoutTheLips() async throws {
        func lips(_ read: TwiceRead) -> LipsSaid? {
            guard case let .text(_, _, _, lips) = read else { return nil }
            return lips
        }
        let source = source(hears: "send the new file", likeness: 0.4)
        let chosen = try await read("send the blue file", source, look("send the blue files"))
        XCTAssertEqual(lips(chosen)?.without, "send the new file")
        XCTAssertEqual(lips(chosen)?.evidence?.proof(typed: "Send the blue file"), .forGood)
        XCTAssertNil(lips(chosen)?.evidence?.proof(typed: "Call me"), "other words went in")
        let agreed = try await read("send the new file", source, look("send a new file"))
        XCTAssertEqual(lips(agreed)?.without, "send the new file", "nothing to change")
        XCTAssertEqual(lips(agreed)?.evidence?.proof(typed: "Send the new file"), .forGood)
        let unseen = try await read("send the blue file", source, look(nil))
        XCTAssertNil(lips(unseen))
        // Beside a loud colleague nobody else heard the person.
        let own = self.source(hears: "so I told him", likeness: 0.1, following: "")
        let known = try await read("", own, look("call him in march", isKnown: true))
        if case .text = known { XCTAssertEqual(lips(known)?.without, "") }
        XCTAssertEqual(TwiceRead.first.words(orFirst: "as heard"), "as heard")
        XCTAssertNil(TwiceRead.notAsked.words(orFirst: ""), "there are other ways back from silence")
    }

    func testWithoutTheLipsEverythingGoesOnAsEver() async throws {
        let source = source(hears: "send the new file", likeness: 0.4)
        for seen in [nil, "", "um"] {
            let read = try await read("send the blue file", source, look(seen))
            guard case .text("send the new file", _, _, _) = read else { return XCTFail("\(read)") }
        }
        let asked = Counter()
        _ = try await read("send the blue file", self.source(hears: "send the new file"), look("send it", asked: asked))
        _ = try await read("send the blue file", source, look("send it", asked: asked), signs: voice)
        _ = try await read("so I told him", source, look("send it", asked: asked), signs: [0, 0, 0.2, 0, 0.8, 0])
        XCTAssertEqual(asked.count, 0, "switched off, a voice, nobody")
    }

    /// Nobody asks whose whisper it is only where the lips said the very sentence that is written.
    func testTheMouthVouchesForItsOwnSentenceOnly() async throws {
        let theirs = "send the blue file", colleague = "so I told him about the contract"
        var source = source(hears: colleague)
        source.lipListeners = LipListeners(
            judge: { sentences, _ in
                sentences.map { text in
                    .init(chances: text.split(separator: " ").map { _ in text == colleague ? -0.02 : -11 } + [-0.1], written: text)
                }
            },
            likeness: { _ in [0.1] }
        )
        let look = LipLook(mouth: KnownMouth()) {
            LipReading(sentence: theirs) { sentences in sentences.map { Array(repeating: -0.2, count: $0.split(separator: " ").count + 1) } }
        }
        let read = try await read(theirs, source, look, isProven: false)
        guard case .text(colleague, _, false, _) = read else { return XCTFail("\(read)") }

        let alone = [0.0, 1, 0, 0, 0, 0]
        let settled = try await self.read(
            theirs, self.source(hears: "call him in march", likeness: 0.4, following: "call him in march"), self.look(theirs), signs: alone
        )
        guard case .text("call him in march", _, false, _) = settled else { return XCTFail("\(settled)") }
        let short = try await self.read("no", self.source(hears: "no", likeness: 0.4), self.look("no"), isProven: false)
        guard case .text(_, _, false, _) = short else { return XCTFail("chance: \(short)") }
    }

    /// The reading that follows the voice may hear nothing, or never end. The person's words stay.
    func testAFailedReadingOfTheVoiceTakesNoWords() async throws {
        let soft = try await read(
            "", source(hears: "call him in march", likeness: 0.4, following: ""), look("call him in march", isKnown: true)
        )
        guard case .text(let text, _, _, _) = soft else { return XCTFail("\(soft)") }
        XCTAssertEqual(LipTeam.words(text), ["call", "him", "in", "march"])

        let page = Array(repeating: "echo", count: 40).joined(separator: " ")
        let kept = try await read(
            "send the blue file", source(hears: "so I told him today", likeness: 0.1, following: page), look(nil)
        )
        guard case .text("send the blue file", _, false, _) = kept else { return XCTFail("\(kept)") }
    }

    /// Alone and without a face in the picture, the rule without a camera decides at once.
    func testAloneWithoutAFaceNobodyFollowsTheVoice() async throws {
        let asked = Counter(), waited = Counter()
        var source = source(hears: "send the new file")
        let sure = try XCTUnwrap(source.sureEnglish)
        source.sureEnglish = { samples in
            for _ in 0..<12_000 where waited.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .milliseconds(50))
            return await sure(samples)
        }
        source.lipListeners = LipListeners(
            judge: { _, _ in nil },
            follow: { _, _ in
                asked.add()
                return "send the new file"
            },
            likeness: { _ in [0.4] }
        )
        let read = try await read("send the blue file", source, look(nil, asked: waited), signs: [0, 1, 0, 0, 0, 0])
        guard case .text("send the new file", _, false, _) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(asked.count, 0)
    }

    func testLipChoiceProtectsTaughtWordsAndSnippetTriggersButAllowsOtherChanges() async throws {
        for (written, change) in [("WeekEnd", "open weak and tomorrow"), ("week end", "open week at end tomorrow")] {
            // Snippet triggers are taught with identical spoken and written forms.
            var helper = SecondEarSource(
                taught: [DictionaryReplacement(spoken: "week end", written: written, inflects: false)],
                readers: [.english: { _, _ in nil }], isEnglish: { _ in true }
            )
            helper.sureEnglish = source(hears: change).sureEnglish
            helper.lipListeners = listeners()
            let result = try await read("open week end tomorrow", helper, look(change))
            XCTAssertEqual(result, .first)

            let own = "open week end today"
            helper.lipListeners = listeners(following: own)
            let corrected = try await read("open week end tomorrow", helper, look(own, isKnown: true))
            guard case .text(own, _, true, _) = corrected else { return XCTFail("\(corrected)") }
        }
    }

    func testLipChoiceKeepsDiallingSignOnlyForTheSameNumber() async throws {
        for number in ["15550199", "15550198"] {
            let heard = "please call \(number) again tomorrow"
            let reply = try await read("please call +15550199 again tomorrow",
                                       source(hears: heard, likeness: 0.6), look(heard, isKnown: true), samples: 80_000)
            guard case .text(let text, _, _, _) = reply else { return XCTFail("\(reply)") }
            XCTAssertEqual(text, number == "15550199" ? "please call +15550199 again tomorrow" : heard)
        }
    }

    /// A short whisper in another language beside others stays as the first recognizer heard it
    /// unless the English model is sure of English and the lips vouch for it.
    func testShortNonEnglishWhisperBesideOthersStaysUntouchedWithoutLips() async throws {
        func frenchHelper(hears english: String) -> SecondEarSource {
            var helper = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in nil }],
                isEnglish: { !$0.contains("Merci") && !$0.contains("beaucoup") }
            )
            helper.limit = { _ in .seconds(10) }
            helper.sureEnglish = source(hears: english).sureEnglish
            helper.followingEnglish = { _, _ in english }
            helper.lipListeners = listeners(likeness: 0.4, following: english)
            return helper
        }

        let fourEnglish = frenchHelper(hears: "so I told him")
        // Without a face in the camera, or with an unknown mouth that cannot vouch,
        // the reading that follows the voice must not overwrite non-English words.
        let unseen = try await read("Merci beaucoup", fourEnglish, look(nil))
        XCTAssertEqual(unseen, .notAsked)
        let unknown = try await read("Merci beaucoup", fourEnglish, look("unrelated words here", isKnown: false))
        XCTAssertEqual(unknown, .notAsked)
        // A short English guess (fewer than four words) never replaces non-English words even with a known mouth.
        let twoEnglish = frenchHelper(hears: "mercy book")
        let short = try await read("Merci beaucoup", twoEnglish, look("mercy book", isKnown: true))
        XCTAssertEqual(short, .notAsked)
    }
}
