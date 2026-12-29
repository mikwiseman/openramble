import XCTest
@testable import DictationCore

/// Beside others nobody noticed that the person whispered, or that they spoke at all.
final class SeenSpeakingTests: XCTestCase {
    private let voiceBeside: [Double] = [0.02, 0, 0.95, 0.03, 0, 0], theirs = "please move the meeting to friday"
    private let colleague = "and then we went to the beach with everybody"

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func add(_ what: String) { lock.withLock { counts[what, default: 0] += 1 } }
        subscript(_ what: String) -> Int { lock.withLock { counts[what] ?? 0 } }
    }

    private func read(
        heard first: String, lips: String?, sureness: Double = -0.1, free: String? = nil, own: String = "", likeness: Float = 0.1,
        signs: [Double]? = nil, ofOne: Bool = true, isKnown: Bool = true, english: Bool = true, calls: Calls = Calls()
    ) async throws -> TwiceRead {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in english })
        let free = free ?? colleague
        source.sureEnglish = { _ in
            calls.add("second")
            return free.split(separator: " ").enumerated().map {
                .init(text: String($0.element), certainty: 0.9, start: Double($0.offset) / 3, end: Double($0.offset + 1) / 3)
            }
        }
        source.followingEnglish = { _, _ in own }
        source.lipListeners = LipListeners(
            judge: { sentences, _ in
                sentences.map { .init(chances: $0.split(separator: " ").map { _ in -0.1 } + [-0.1], written: $0.capitalized + ".") }
            }, follow: { _, _ in own }, likeness: { _ in [likeness] }
        )
        let mouth = KnownMouth()
        if isKnown {
            _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4)
            mouth.accept(.forAWhile)
        }
        let look = LipLook(mouth: mouth, read: {
            calls.add("lips")
            return lips.map { said in
                LipReading(sentence: said, sureness: sureness) { sentences in
                    sentences.map { text in Array(repeating: text == said ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
                }
            }
        }, isAsked: { calls.add("asked") }, cameTooLate: { calls.add("late") })
        let heard = try XCTUnwrap(AimSigns(signs ?? voiceBeside))
        return await DictationController.readTwice(
            ofOne ? heard.ofOneMicrophone : heard,
            recognized: ASRResult(text: first, audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true),
            samples: [Float](repeating: 0.1, count: 64_000), by: source, expectsEnglish: true, scope: TakeScope(), look: look
        ) { calls.add("begins") }
    }

    /// Voice Lock left nothing, or a colleague's words. One microphone or three.
    func testWhatTheMouthSaidIsWritten() async throws {
        for ofOne in [true, false] {
            for heard in ["", "so we will see what he says about it"] {
                let calls = Calls(), read = try await read(heard: heard, lips: theirs, ofOne: ofOne, calls: calls)
                XCTAssertEqual(read.words(orFirst: heard)?.lowercased(), theirs + ".", "\(ofOne) \(heard)")
                guard case let .text(_, _, byMouth, lips) = read else { return XCTFail("\(read)") }
                XCTAssertFalse(byMouth, "no ear heard the person")
                XCTAssertEqual(lips?.without, heard)
                XCTAssertEqual([calls["lips"], calls["begins"]], [1, 1])
            }
        }
    }

    /// With one microphone "nobody" isn't believed. With three it is.
    func testNobodyIsOnlyBelievedOfThreeMicrophones() async throws {
        let nobody = [0.02, 0, 0.05, 0.03, 0.9, -2]
        let one = try await read(heard: "", lips: theirs, signs: nobody)
        XCTAssertEqual(one.words(orFirst: "")?.lowercased(), theirs + ".")
        let calls = Calls(), three = try await read(heard: "", lips: theirs, signs: nobody, ofOne: false, calls: calls)
        XCTAssertEqual(three, .nobody)
        XCTAssertEqual(calls["lips"], 0)
    }

    /// Whoever listens to colleagues has a mouth that is still, or eats. The reader isn't sure of it then.
    func testAMouthThatIsNotSureNeedsAnEar() async throws {
        for heard in ["", colleague] {
            let calls = Calls(), alone = try await read(heard: heard, lips: theirs, sureness: -0.5, calls: calls)
            XCTAssertEqual(alone, .notAsked, "everything goes on as ever")
            XCTAssertEqual([calls["begins"], calls["asked"], calls["late"]], [0, 0, 0], "and nobody hears of it")
            let borneOut = try await read(heard: heard, lips: theirs, sureness: -0.5, own: "please move the meeting to Friday")
            XCTAssertEqual(borneOut.words(orFirst: heard)?.lowercased().replacingOccurrences(of: ".", with: ""), theirs)
        }
    }

    /// Who sits behind the person says what everybody hears.
    func testAColleagueInThePictureWritesNothing() async throws {
        let theirs = try await read(heard: "", lips: colleague, own: "")
        XCTAssertEqual(theirs, .notAsked)
    }

    /// The one in the picture speaks, and even the reading that follows the person's voice follows them.
    /// Voice Lock heard nobody, so it waits for a click.
    func testWhereTheLockHeardNobodyAKnownMouthSparesNoClick() async throws {
        for (free, likeness) in [(colleague, Float(0.26)), (theirs, 0.1)] {
            let read = try await read(heard: "", lips: colleague, free: free, own: colleague, likeness: likeness)
            guard case let .text(_, _, byMouth, _) = read else { return XCTFail("\(read)") }
            XCTAssertFalse(byMouth)
        }
    }

    /// The lips say what was heard: nobody reads anything twice.
    func testWhereTheLipsSayTheSameNothingChanges() async throws {
        let same = try await read(heard: "Please move the meeting to Friday.", lips: theirs)
        XCTAssertEqual(same, .notAsked)
    }

    func testNobodyWaitsForTheLipsWithoutNeed() async throws {
        let alone = [0, 0, 0.02, 0.95, 0.03, 0.0]
        let cases: [(String, (Calls) async throws -> TwiceRead)] = [
            ("surely the person's voice", { try await self.read(heard: self.colleague, lips: self.theirs, likeness: 0.35, calls: $0) }),
            ("nobody else is there", { try await self.read(heard: "", lips: self.theirs, signs: alone, calls: $0) }),
            ("a mouth that isn't known", { try await self.read(heard: "", lips: self.theirs, isKnown: false, calls: $0) }),
            ("another language", { try await self.read(heard: self.colleague, lips: self.theirs, english: false, calls: $0) }),
        ]
        for (name, ask) in cases {
            let calls = Calls(), read = try await ask(calls)
            XCTAssertEqual(read, .notAsked, name)
            XCTAssertEqual([calls["lips"], calls["second"], calls["begins"]], [0, 0, 0], name)
        }
    }

    /// Spoken aloud and well heard, after a dictation in English. The lip reader knows no other language.
    func testAFewWordsInAnotherLanguageStay() async throws {
        for heard in ["merci beaucoup", "bis morgen"] {
            let read = try await read(heard: heard, lips: theirs, free: "mercy book", own: "mercy book", likeness: 0.2, english: false)
            XCTAssertEqual(read, .notAsked, heard)
        }
    }

    /// Two short words are found in any mouth, and without a film there is nothing to compare.
    func testTooLittleIsNoSentence() async throws {
        for lips in [nil, "you know"] {
            let read = try await read(heard: "", lips: lips)
            XCTAssertEqual(read, .notAsked)
        }
    }
}
