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

    func testAWhisperBesideOthersIsReadByBoth() async throws {
        let read = try await read(whisper, take("send the blue file"), source(hears: "send the new file"))
        guard case .text("send the new file", _, _, _) = read else { return XCTFail("\(read)") }
    }

    func testAVoiceGoesOnAsEver() async throws {
        let asked = Counter()
        let read = try await read(voice, take("send the blue file"), source(hears: "send the new file", asked: asked))
        XCTAssertEqual(read, .notAsked)
        XCTAssertEqual(asked.count, 0)
    }

    func testAnotherLanguageAndALongTakeGoOnAsEver() async throws {
        let german = try await read(whisper, take("das nicht"), source(hears: "that"))
        XCTAssertEqual(german, .notAsked)
        let long = try await read(
            whisper, take("send it"), source(hears: "send it now"), samples: SecondEarSource.longestTake + 1
        )
        XCTAssertEqual(long, .notAsked)
    }

    /// Whoever speaks French and tries `WhisperTongue` doesn't get the English that nobody said.
    func testInventedEnglishDoesNotStayEnglish() async throws {
        func inFrance(knows french: String?) -> SecondEarSource {
            var source = self.source(hears: "send the new file")
            source.tongue = WhisperTongue(personal: ["fr"], judge: { text, _ in text.contains("bleu") ? "fr" : "en" }) { _, _, _, _ in
                french
            }
            let steps = (0..<20).map {
                WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: Float($0) / 10 - 1, isVoiced: true)
            }
            source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
            return source
        }
        let french = try await read(whisper, take("send the blue file"), inFrance(knows: "envoie le dossier bleu"))
        guard case .text("envoie le dossier bleu", _, _, _) = french else { return XCTFail("\(french)") }
        for heard in [nil, "send the blue file"] {
            let english = try await read(whisper, take("send the blue file"), inFrance(knows: heard))
            guard case .text("send the new file", _, _, _) = english else { return XCTFail("\(english)") }
        }
    }

    func testSpokenOwnerDoesNotLoseAimedEnglishToAProbe() async throws {
        let asked = Counter()
        var helper = source(hears: "send the new file")
        helper.limit = { _ in .milliseconds(300) }
        let step = WhisperMode.Step(spokenLong: 0.6, whisperedLong: 0.1, loudness: 1, isVoiced: true)
        helper.whisperVoice = { _ in .init(mark: [], lock: [], whisperSteps: Array(repeating: step, count: 20)) }
        helper.tongue = WhisperTongue(personal: ["en", "fr"], judge: { _, _ in "en" }) { _, _, _, _ in
            asked.add()
            try? await Task.sleep(for: .seconds(2))
            return nil
        }
        let result = try await read(whisper, take("send the blue file"), helper)
        XCTAssertEqual(asked.count, 0)
        guard case .text("send the new file", _, _, _) = result else { return XCTFail("\(result)") }
    }

    func testPunctuationDoesNotCountTowardsHalfTheSpokenWords() async throws {
        let first = take("please send the blue folder")
        let short = try await read(whisper, first, source(hears: "please ... ..."))
        XCTAssertEqual(short, .first)
        let enough = try await read(whisper, first, source(hears: "send ... blue folder"))
        guard case .text("send ... blue folder", _, _, _) = enough else { return XCTFail("\(enough)") }
    }

    func testWhatFailsChangesNothing() async throws {
        let silent = try await read(whisper, take("send the blue file"), source(hears: nil))
        XCTAssertEqual(silent, .notAsked, "the second one gave no answer")
        let lost = try await read(whisper, take("send the blue file"), source(hears: "send"))
        XCTAssertEqual(lost, .first, "it lost more than half")
    }

    func testMarksAloneAreNoWords() async throws {
        let dots = try await read([0, 1, 0, 0, 0, 0], take("bring the blue folder"), source(hears: "... ..."))
        XCTAssertEqual(dots, .first)
        let silence = try await read([0, 1, 0, 0, 0, 0], take(""), source(hears: "... ..."))
        XCTAssertEqual(silence, .notAsked)
        let blank = try await read(whisper, take("..."), source(hears: "so I told him"))
        XCTAssertEqual(blank, .blank, "the first one heard nobody")
    }

    func testWhoHadNoTimeIsNotAskedAgain() async throws {
        var slow = source(hears: "send the new file")
        slow.limit = { _ in .milliseconds(50) }
        slow.sureEnglish = { _ in
            try? await Task.sleep(for: .seconds(20))
            return nil
        }
        let late = try await read(whisper, take("send the blue file"), slow)
        XCTAssertEqual(late, .first)
    }

    func testNobodyIsNobodyAndABlankLockBesideOthersStaysBlank() async throws {
        let nobody = try await read([0, 0, 0.2, 0, 0.8, -20], take("so I told him"), source(hears: "so I told him"))
        XCTAssertEqual(nobody, .nobody)
        let asked = Counter()
        let beside = try await read(whisper, take(""), source(hears: "so I told him", asked: asked))
        XCTAssertEqual(beside, .blank)
        XCTAssertEqual(asked.count, 0, "its words could only be somebody else's")
        let otherLanguage = try await read(whisper, take(""), source(hears: "so I told him"), expectsEnglish: false)
        XCTAssertEqual(otherLanguage, .notAsked)
    }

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

    /// The same without a camera: the reading that follows the person's voice says whose words they are.
    func testAfterAnotherLanguageTheReadingThatFollowsTheVoiceIsAsked() async throws {
        var source = source(hears: "so I sold them")
        source.followingEnglish = { _, _ in "so I told him" }
        let sure = try await read(whisper, take(""), source, expectsEnglish: false)
        guard case .text("so I told him", _, false, nil) = sure else { return XCTFail("\(sure)") }
        source.followingEnglish = { _, _ in nil }
        let nothing = try await read(whisper, take(""), source, expectsEnglish: false)
        XCTAssertEqual(nothing, .notAsked, "no blank take that the ways back from silence couldn't open")
    }

    /// Where the network says that nobody spoke and still leaves the sound as it was, it is
    /// wrong, and the take goes on as if it had never been asked.
    func testAVoiceThatTheNetworkDidNotTakeAwayGoesOnAsEver() async throws {
        let asked = Counter()
        for (first, answer) in [
            ("please bring the blue folder back", TwiceRead.notAsked), ("send it", .notAsked), ("", .nobody), ("...", .nobody)
        ] {
            let read = try await read([0, 0, 0, 0.1, 0.9, -2], take(first), source(hears: "send it", asked: asked))
            XCTAssertEqual(read, answer, first)
        }
        XCTAssertEqual(asked.count, 0)
    }

    /// It can be a stranger who whispers at this Mac. Who it is, the second one can't tell.
    func testAWhisperAloneThatTheFirstOneMissedGoesOnAsWithoutTheRule() async throws {
        let asked = Counter()
        let missed = try await read([0, 1, 0, 0, 0, 0], take(""), source(hears: "call me back", asked: asked))
        XCTAssertEqual(missed, .notAsked, "the ways back from silence ask for the person's own whisper")
        XCTAssertEqual(asked.count, 0)
    }

    func testTwoSecondsCannotBeAPageEvenWhenWhisperingAlone() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let page = (1...80).map { "word\($0)" }.joined(separator: " ")
        let answer = try await read(alone, take("please keep these words"), source(hears: page), samples: 32_000)
        XCTAssertEqual(answer, .first)
        let empty = try await read(alone, take(""), source(hears: page), samples: 32_000)
        XCTAssertEqual(empty, .notAsked)
    }

    func testAimedWhisperKeepsTaughtWordsAndStillCorrectsOtherWords() async throws {
        var helper = SecondEarSource(
            taught: [DictionaryReplacement(spoken: "week end", written: "WeekEnd", inflects: false)],
            readers: [.english: { _, _ in nil }], isEnglish: { _ in true }
        )
        let first = take("open week end tomorrow")
        helper.sureEnglish = source(hears: "open weak and tomorrow").sureEnglish
        for signs in [whisper, [0, 1, 0, 0, 0, 0]] {
            let result = try await read(signs, first, helper)
            XCTAssertEqual(result, .first)
        }
        helper.sureEnglish = source(hears: "open week end today").sureEnglish
        let result = try await read(whisper, first, helper)
        guard case .text("open week end today", _, _, _) = result else { return XCTFail("\(result)") }
    }

    func testLoneAimedWhisperKeepsInternationalDiallingSignForTheSameNumber() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let reply = try await read(
            alone, take("please call +15550199 again tomorrow"),
            source(hears: "please call 15550199 again tomorrow"), samples: 80_000
        )
        guard case .text("please call +15550199 again tomorrow", _, _, _) = reply else { return XCTFail("\(reply)") }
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

    func testBesideOthersTheReadingThatFollowsTheVoiceSaysWhoseWordsTheyAre() async throws {
        let free = "so I told him that send the new file", own = "send the new file"
        let read = try await read(whisper, take("send the blue file"), source(hears: free, following: own))
        XCTAssertEqual(read.words(orFirst: "-"), own, "the free one wrote the neighbour, too")
        let near = try await self.read(
            whisper, take("send the blue file"),
            source(hears: "please send the new file to Anna today", following: "please send the new file to Hannah today")
        )
        XCTAssertEqual(near.words(orFirst: "-"), "please send the new file to Anna today", "nearly the same: the free one writes better")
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

    func testOnlyAWhisperBesideOthersIsReadAThirdTime() async throws {
        let asked = Counter()
        func ask(_ signs: [Double], _ first: String, hears text: String) async throws -> TwiceRead {
            try await read(signs, take(first), source(hears: text, following: "nobody asked", asked: asked))
        }
        let alone = try await ask([0, 1, 0, 0, 0, -0.5], "send the blue file", hears: "send the new file")
        XCTAssertEqual(alone.words(orFirst: "-"), "send the new file")
        let agreed = try await ask(whisper, "send the new file", hears: "Send the new file.")
        XCTAssertEqual(agreed.words(orFirst: "-"), "Send the new file.")
        let nobody = try await ask([0, 0, 0.2, 0, 0.8, -20], "so I told him", hears: "so I told him")
        XCTAssertEqual(nobody, .nobody)
        // Asked without the network's word that somebody whispers here, it writes strangers.
        for aloud in [voice, [0.49, 0, 0.51, 0, 0, -0.5], [0.2, 0.29, 0.5, 0, 0.01, -0.5]] {
            for first in ["send the blue file", ""] {
                let read = try await ask(aloud, first, hears: "send the new file")
                XCTAssertEqual(read, .notAsked)
            }
        }
        XCTAssertEqual(asked.count, 0)
    }

    /// The take's own end holds for it, too, and the second one's words are there already.
    func testAReadingThatComesTooLateLeavesTheRuleOfTwo() async throws {
        for (first, words) in [("send the blue file", "send the new file"), ("", "")] {
            let slow = source(hears: "send the new file", following: "never", after: .seconds(20))
            let began = ContinuousClock.now
            let late = try await DictationController.readTwice(
                XCTUnwrap(AimSigns(whisper)), recognized: take(first), samples: [Float](repeating: 0.1, count: 16_000), by: slow,
                expectsEnglish: true, scope: TakeScope(end: began + .milliseconds(300)), begins: {}
            )
            XCTAssertEqual(late.words(orFirst: "-"), words)
            XCTAssertLessThan(began.duration(to: .now), .seconds(5))
        }
    }

    /// It takes as long as the second one did. Where so much isn't left, nobody waits for nothing.
    func testWhereTheTimeCannotBeEnoughItIsNotAsked() async throws {
        for (pause, asks) in [(Duration.milliseconds(700), 0), (.milliseconds(5), 1)] {
            let asked = Counter()
            var slow = source(hears: "send the new file", following: "send the new folder", asked: asked)
            let sure = try XCTUnwrap(slow.sureEnglish)
            slow.sureEnglish = { samples in
                try? await Task.sleep(for: pause)
                return await sure(samples)
            }
            let read = try await DictationController.readTwice(
                XCTUnwrap(AimSigns(whisper)), recognized: take("send the blue file"), samples: [Float](repeating: 0.1, count: 16_000),
                by: slow, expectsEnglish: true, scope: TakeScope(end: .now + .milliseconds(1_200)), begins: {}
            )
            XCTAssertEqual(asked.count, asks)
            XCTAssertEqual(read.words(orFirst: "-"), "send the new file")
        }
    }

    func testTaughtWordsAndImpossibleOnesHoldForItToo() async throws {
        var helper = SecondEarSource(
            taught: [DictionaryReplacement(spoken: "week end", written: "WeekEnd", inflects: false)],
            readers: [.english: { _, _ in nil }], isEnglish: { _ in true }
        )
        let other = source(hears: "so I told him that we go", following: "open weak and tomorrow")
        (helper.sureEnglish, helper.followingEnglish) = (other.sureEnglish, other.followingEnglish)
        let taught = try await read(whisper, take("open week end tomorrow"), helper)
        XCTAssertEqual(taught, .first)
        let page = (1...80).map { "word\($0)" }.joined(separator: " ")
        let endless = try await read(whisper, take(""), source(hears: "so I told him that", following: page), samples: 32_000)
        XCTAssertEqual(endless, .blank)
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
        samples: Int = 32_000, isProven: Bool = true
    ) async throws -> TwiceRead {
        try await DictationController.readTwice(
            XCTUnwrap(AimSigns(signs ?? whisper)), recognized: take(first), samples: [Float](repeating: 0.1, count: samples), by: source,
            expectsEnglish: expectsEnglish, scope: TakeScope(), look: look, isProven: isProven, begins: {}
        )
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
        let all = "call him in march but do not tell him yet"
        let read = try await read(
            all, source(hears: "call him in march", likeness: 0.4, following: "call him in march"),
            longLook(["call him in march", ""]), signs: [0, 1, 0, 0, 0, 0], samples: 224_000
        )
        XCTAssertEqual(LipTeam.words(read.words(orFirst: all) ?? ""), LipTeam.words(all))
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

    /// Beside a loud colleague both ears write the colleague, or nothing.
    func testTheReadingThatFollowsTheVoiceVouchesForTheMouth() async throws {
        for (first, isKnown) in [("", true), ("so I told him that", true), ("", false), ("so I told him that", false)] {
            let look = look("call him in march", isKnown: isKnown)
            let source = source(hears: "so I told him", likeness: 0.1, following: "call him in march")
            let read = try await read(first, source, look)
            guard case .text("call him in march", _, isKnown, _) = read else { return XCTFail("\(read)") }
            XCTAssertTrue(look.mouth.isKnown())
        }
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

    /// A known mouth may choose the sentence. Whose whisper it is it says only by saying the same.
    func testAKnownMouthOpensNoDoorByItself() async throws {
        let read = try await read("mend a blue tile", source(hears: "sun the few flies", likeness: 0.2), look("call him in march", isKnown: true))
        guard case .text(_, _, false, _) = read else { return XCTFail("\(read)") }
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

    func testAKnownMouthHasASentenceOfItsOwn() async throws {
        for first in ["mend a blue tile", "mend", ""] {
            let read = try await read(first, source(hears: "sun the few flies", likeness: 0.2), look("call him in march", isKnown: true))
            guard case .text("Call Him In March.", _, _, _) = read else { return XCTFail("written by the English model: \(read)") }
        }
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

    func testBesideOthersLateLipsStillChooseTheSentence() async throws {
        let read = try await readSlowly(lipsAfter: .seconds(900), sleeper: .seconds(900), then: .seconds(900))
        guard case .text("call him in march", _, true, _) = read else { return XCTFail("\(read)") }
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

    /// A mouth that says what the Lock let through may choose between two readings.
    func testAMouthVouchesForItself() async throws {
        let look = look("send the blue files")
        let read = try await read("send the blue file", source(hears: "send the new file", likeness: 0.4), look)
        guard case .text(let text, _, _, _) = read else { return XCTFail("\(read)") }
        XCTAssertTrue(text.lowercased().contains("blue"), text)
        XCTAssertTrue(look.mouth.isKnown())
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

    func testNobodySaysSoMuchInSoShortATime() async throws {
        let long = Array(repeating: "call him in march and in june", count: 4).joined(separator: " ")
        let read = try await read("mend a blue tile", source(hears: "mend the new tile", likeness: 0.2), look(long, isKnown: true), samples: 16_000)
        guard case .text(let text, _, _, _) = read else { return XCTAssertEqual(read, .first) }
        XCTAssertFalse(text.lowercased().contains("march"), text)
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
}
