import XCTest
@testable import DictationCore

/// Six lines, and Ramble knows a voice, a whisper and a mouth.
final class OneReadingTests: XCTestCase {
    /// A voice or a whisper in bursts, over the hiss of a quiet room.
    private func sound(_ seconds: Double = 5, voice: Double) -> [Float] {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var last = 0.0
        return (0..<Int(seconds * 16_000)).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2 - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000
            let burst = abs(sin(turn * 0.7))
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float((0.0004 + 0.01 * burst) * hiss + voice * burst * folds)
        }
    }
    private func aloud(_ seconds: Double = 5) -> [Float] { sound(seconds, voice: 0.15) }
    private func whispered(_ seconds: Double = 5) -> [Float] { sound(seconds, voice: 0) }

    /// The person's voice, and what is more or less like it.
    private func numbers(like: Float = 1, _ place: Int = 1) -> [Float] {
        (0..<256).map { $0 == 0 ? like : $0 == place ? (1 - like * like).squareRoot() : 0 }
    }

    private func words(_ text: String, from: Double = 0, to: Double = 5) -> [WordTimestamp] {
        let all = text.split(separator: " ").map(String.init), step = (to - from) / Double(max(1, all.count))
        return all.enumerated().map {
            WordTimestamp(text: $1, start: from + Double($0) * step, end: from + Double($0 + 1) * step)
        }
    }

    /// Reads the line on the screen, as it is asked for, or something else.
    @discardableResult
    private func read(
        _ reading: inout OneReading, saying other: String? = nil, hearing sound: [Float]? = nil, voice: [Float]? = nil
    ) -> OneReading.Answer {
        let isWhisper = reading.way == .whispered
        let text = other ?? reading.line ?? ""
        switch reading.piece(of: sound ?? (isWhisper ? whispered() : aloud()), heard: text, words: words(text)) {
        case let .failure(why): return reading.miss(why)
        case let .success(piece):
            return reading.learn(piece, embedding: voice ?? numbers(like: isWhisper ? 0.5 : 1), on: "built-in")
        }
    }

    private func newPerson() throws -> OneReading { try XCTUnwrap(OneReading(known: nil)) }

    func testCafeUsesTheSpokenLanguageForBothHalvesWithoutChangingTheLipLesson() throws {
        let normal = ["Сегодня я читаю в своём обычном темпе", "У каждого человека свой голос"]
        let soft = ["Я говорю совсем тихо и не мешаю соседям"]
        var reading = try XCTUnwrap(OneReading(known: nil, spokenLines: normal, whisperedLines: soft))
        for line in [normal[0], "Αυτή είναι η φωνή μου σε μια συνηθισμένη μέρα", "Tämä on minun ääneni tavallisena päivänä"] {
            var test = try XCTUnwrap(OneReading(known: nil, spokenLines: [line]))
            XCTAssertEqual(read(&test, saying: "Someone in the next room."), .again(.otherWords))
            XCTAssertEqual(read(&test, saying: line.uppercased() + "."), .counts)
        }
        for index in 0..<6 {
            XCTAssertEqual(reading.line, index < 3 ? normal[index % 2] : soft[0])
            XCTAssertEqual(read(&reading), .counts)
        }
        XCTAssertTrue(reading.isWhole)
        XCTAssertEqual(try newPerson().line, OneReading.aloud.first)
    }

    func testSixLinesAreAVoiceAndAWhisper() throws {
        var reading = try newPerson()
        XCTAssertEqual(reading.all, 6)
        var ways: [OneReading.Way] = [], lines: Set<String> = []
        while let way = reading.way, let line = reading.line {
            ways.append(way)
            lines.insert(line)
            XCTAssertEqual(reading.all, 6, "the reeds don't move away from whoever reads")
            XCTAssertEqual(read(&reading), .counts)
        }
        XCTAssertEqual(ways, [.aloud, .aloud, .aloud, .whispered, .whispered, .whispered])
        XCTAssertEqual(lines.count, 6)
        XCTAssertTrue(reading.isWhole)
        XCTAssertNil(reading.line)
        XCTAssertEqual(reading.done, 6)
        XCTAssertEqual(reading.all, 6)

        // The same as after both lessons.
        let voice = try XCTUnwrap(reading.voice)
        XCTAssertGreaterThanOrEqual(voice.enrolledSeconds, VoiceLockGate.defaultRequiredEnrolledSeconds)
        XCTAssertEqual(voice.enrolledDeviceUID, "built-in")
        XCTAssertNotNil(voice.spokenVoicingRatio)
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(voice.mark(in: .whispered)).voicedSeconds, VoiceLockGate.defaultRequiredWhisperedMarkSeconds
        )
    }

    /// Whoever reads fast needs one line more for the same seconds.
    func testAFastReaderReadsOneMore() throws {
        var reading = try newPerson()
        for _ in 0..<3 { read(&reading, hearing: aloud(3.6)) }
        XCTAssertEqual(reading.way, .aloud)
        read(&reading, hearing: aloud(3.6))
        XCTAssertEqual(reading.way, .whispered)
    }

    func testNobodyReadsWhatRambleKnows() throws {
        var first = try newPerson()
        while first.way == .aloud { read(&first) }
        let voice = try XCTUnwrap(first.voice)
        var whisper = try XCTUnwrap(OneReading(known: voice))
        XCTAssertEqual(whisper.way, .whispered)
        XCTAssertEqual(whisper.all, 3)
        while whisper.way != nil { read(&whisper) }
        XCTAssertEqual(whisper.done, 3)
        XCTAssertNil(OneReading(known: whisper.voice), "both are known")

        // A lesson that was left in the middle is no voice.
        let half = VoiceLockProfile(embedding: numbers(), enrolledSeconds: 4, sampleCount: 1, enrolledDeviceUID: nil)
        XCTAssertEqual(OneReading(known: half)?.way, .aloud)
    }

    /// A colleague who talks along says other words, and neither lesson could tell before.
    func testOnlyTheLineOnTheScreenTeaches() throws {
        var reading = try newPerson()
        let line = try XCTUnwrap(reading.line)
        for other in ["the numbers for the third quarter look a little better than we thought last week", "", "This is my"] {
            var one = reading
            XCTAssertEqual(read(&one, saying: other), .again(.otherWords), other)
            XCTAssertEqual(one.done, 0)
            XCTAssertEqual(one.line, line)
        }
        let both = line + " and then she said that we have to do all of it again before the end of the month, can you believe it"
        XCTAssertEqual(read(&reading, saying: both), .again(.otherWords))
        XCTAssertEqual(read(&reading, saying: "This is my voice on an ordinary day and only my computer's taking note"), .counts)
    }

    /// Voice Lock may leave a whisper blank that it doesn't know yet.
    func testAWhisperNeedsNoWords() throws {
        var reading = try newPerson()
        while reading.way == .aloud { read(&reading) }
        XCTAssertEqual(read(&reading, saying: ""), .counts)
        // Somebody else's words beside it, and once more: then its sound alone decides.
        let others = "the numbers for the third quarter look a little better than we thought last week"
        XCTAssertEqual(read(&reading, saying: others), .again(.otherWords))
        XCTAssertEqual(read(&reading, saying: others), .counts)
    }

    func testWhatIsWrongIsSaid() throws {
        var reading = try newPerson()
        XCTAssertEqual(read(&reading, hearing: aloud().map { $0 * 0.01 }), .again(.tooQuiet))
        XCTAssertEqual(reading.last, .again(.tooQuiet))
        XCTAssertEqual(read(&reading, hearing: [Float](repeating: 0, count: 80_000)), .again(.nothing))
        XCTAssertEqual(read(&reading), .counts)
        XCTAssertEqual(reading.last, .counts)
        XCTAssertEqual(read(&reading, voice: numbers(like: 0.1)), .again(.anotherVoice))
        while reading.way == .aloud { read(&reading) }
        XCTAssertEqual(read(&reading, hearing: aloud()), .again(.notAWhisper), "it was read aloud")
        XCTAssertEqual(read(&reading, voice: numbers(like: 0.1)), .again(.anotherVoice))
        XCTAssertEqual(reading.way, .whispered)
    }

    /// Two tries for a line, and an end for whoever isn't understood at all.
    func testALineThatDoesntWorkIsPassedOver() throws {
        var reading = try newPerson()
        let first = try XCTUnwrap(reading.line)
        read(&reading, saying: "something else")
        XCTAssertEqual(reading.line, first)
        read(&reading, saying: "something else")
        XCTAssertNotEqual(reading.line, first)
        var tries = 2
        while reading.way != nil { read(&reading, saying: "something else"); tries += 1 }
        XCTAssertEqual(tries, OneReading.mostMisses)
        XCTAssertFalse(reading.isWhole)
        XCTAssertNil(reading.line)
        XCTAssertNil(reading.voice)
    }

    /// Whoever holds the key for long before they begin has no longer a voice for that.
    func testOnlyTheWordsCount() throws {
        let reading = try newPerson(), line = try XCTUnwrap(reading.line)
        let long = [Float](repeating: 0, count: 64_000) + aloud() + [Float](repeating: 0, count: 64_000)
        let piece = try reading.piece(of: long, heard: line, words: words(line, from: 4, to: 9)).get()
        XCTAssertEqual(Double(piece.samples.count) / 16_000, 5.5, accuracy: 0.01)
        XCTAssertLessThanOrEqual(piece.stats.voicedSeconds, 5.5)
        // Times that can't be, and none.
        XCTAssertEqual(try reading.piece(of: long, heard: line, words: []).get().samples.count, long.count)
        XCTAssertEqual(try reading.piece(of: aloud(), heard: line, words: words(line, from: 7, to: 9)).get().samples.count, 80_000)
    }

    /// What was measured of the voice beside its numbers stays with it through the whisper.
    func testAVoiceIsCompletedBeforeTheWhisperBegins() throws {
        var reading = try newPerson()
        while reading.way == .aloud { read(&reading) }
        var voice = try XCTUnwrap(reading.voice)
        voice.enrollmentSelfLikeness = 0.7
        voice.keepInputLevel(-6)
        reading.complete(voice)
        while reading.way != nil { read(&reading) }
        XCTAssertEqual(reading.voice?.enrollmentSelfLikeness, 0.7)
        XCTAssertNotNil(reading.voice?.lessonLoudness(on: "built-in", level: -6))
        // Too late, and nothing of the whisper is lost.
        reading.complete(voice)
        XCTAssertTrue(reading.isWhole)
    }

    /// Read off the lips with every second word wrong it is still this line, and no other.
    func testTheLipsSayWhichLineItWas() {
        let line = OneReading.aloud[0]
        XCTAssertTrue(OneReading.lipsSay(line, "this is my voice on a normal day and my computer is taking"))
        XCTAssertFalse(OneReading.lipsSay(line, "this is my"))
        XCTAssertFalse(OneReading.lipsSay(line, ""))
        let all = OneReading.aloud + OneReading.whispered
        for one in all { for other in all where one != other { XCTAssertFalse(OneReading.lipsSay(one, other), other) } }
    }

    /// The reader of the lips writes letters only, and a line is long enough for its seconds.
    func testTheLinesCanBeReadOffTheLips() {
        for line in OneReading.aloud + OneReading.whispered {
            XCTAssertNil(line.rangeOfCharacter(from: .decimalDigits), line)
            XCTAssertTrue((13...17).contains(line.split(separator: " ").count), line)
            XCTAssertTrue(line.hasSuffix("."), line)
        }
    }

    /// Whispering in a humming MacBook room must not poison the spoken anchor of `OneReading(.aloud)`.
    func testMacBookRoomHumWhisperDoesNotTeachSpokenVoice() throws {
        var reading = try newPerson()
        let line = try XCTUnwrap(reading.line)
        let count = 5 * 16_000
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var prevW = 0.0, b1 = 0.0, b2 = 0.0, bHP = 0.0, lp1 = 0.0
        var y1 = 0.0, y2 = 0.0, f1_1 = 0.0, f1_2 = 0.0
        let a1_2 = -2.0 * 0.90 * cos(2.0 * .pi * 1_800.0 / 16_000.0), a2_2 = 0.90 * 0.90
        let a1_1 = -2.0 * 0.88 * cos(2.0 * .pi * 650.0 / 16_000.0), a2_1 = 0.88 * 0.88
        var whisperInHum = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let w = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0
            let hp = w - 0.85 * prevW
            prevW = w
            lp1 = 0.55 * lp1 + 0.45 * hp
            let y = 0.25 * lp1 - a1_2 * y1 - a2_2 * y2
            (y2, y1) = (y1, y)
            let z = 0.16 * lp1 - a1_1 * f1_1 - a2_1 * f1_2
            (f1_2, f1_1) = (f1_1, z)
            b1 = 0.96 * b1 + 0.04 * w
            b2 = 0.96 * b2 + 0.04 * b1
            bHP = 0.992 * bHP + 0.008 * b2
            let bn = (b2 - bHP) * 14.0
            let turn = 2.0 * .pi * Double(i) / 16_000.0
            let burst = pow(max(0.0, sin(turn * 1.5)), 2.0)
            let hm = 0.55 * sin(turn * 60.0) + 0.83 * sin(turn * 120.0 + 0.7)
            whisperInHum[i] = Float(0.009 * hm + 0.009 * bn + (0.0002 + 0.025 * burst) * (y + z))
        }
        XCTAssertEqual(read(&reading, saying: line, hearing: whisperInHum), .again(.tooNoisy))
        XCTAssertEqual(reading.done, 0)
    }
}

/// A mouth that was seen reading a line.
extension KnownMouthTests {
    func testAMouthThatReadTheLineIsKnownForGood() {
        final class Told: @unchecked Sendable { var all: [Bool] = [] }
        let told = Told()
        let takes = LipTakeCoordinator { told.all.append($0) }
        XCTAssertFalse(takes.remembersMouth)
        takes.meetMouth()
        XCTAssertTrue(takes.remembersMouth)
        XCTAssertTrue(takes.mouth.isThePersons())
        XCTAssertEqual(told.all, [true])
        takes.meetMouth()
        XCTAssertEqual(told.all, [true])
        // Two takes that contradict it still take it back, and so does "Forget".
        takes.forgetMouth()
        XCTAssertFalse(takes.remembersMouth)
        XCTAssertFalse(takes.mouth.isThePersons())
    }
}
