@testable import DictationCore
import LocalASR
import XCTest

/// Six lines from the first one to what is on the disk in the end. The microphone, the camera and
/// both models are played here.
@MainActor
final class ReadingLessonTests: XCTestCase {
    private let mac = PlayedMac()

    func testSixLinesAreAVoiceAWhisperAndAMouth() async throws {
        let lesson = try makeLesson()
        for number in 1...6 {
            // Sometimes the film is there first, and sometimes the words are.
            try await read(lesson, filmFirst: number.isMultiple(of: 2))
            XCTAssertEqual(lesson.reading.done, number)
            // A voice that is whole stays, also if somebody leaves now.
            XCTAssertEqual(mac.voices.count, number < 3 ? 0 : 1)
            try await wait { self.mac.metMouths == 1 }
        }
        XCTAssertEqual(lesson.stage, .over(.done))
        XCTAssertEqual(mac.ends, [.done])
        let voice = try XCTUnwrap(mac.voices.first)
        XCTAssertEqual(voice.profile.enrollmentSelfLikeness, 0.7, "what is measured beside the numbers comes along")
        XCTAssertEqual(voice.profile.enrolledDeviceUID, "built-in")
        XCTAssertEqual(voice.seconds, 15, accuracy: 0.1, "all that was read aloud, and no whisper")
        XCTAssertEqual(mac.whispers.count, 1)
        XCTAssertEqual(mac.whispers.first?.hasWhisperedMark, true)
        XCTAssertEqual(mac.whispers.first?.enrollmentSelfLikeness, 0.7)
        XCTAssertTrue(lesson.knowsMouth)
        XCTAssertEqual(mac.looks, 1, "the first line was enough, and the camera stays shut from then on")
    }

    func testOnlyLipsThatSayTheLineAreTheMouth() async throws {
        let lesson = try makeLesson()
        mac.lipsSay = "all of this was said by somebody else at the next table"
        try await read(lesson)
        try await wait { self.mac.looks == 1 }
        // The reader fails, and nobody was in the picture.
        mac.lipsSay = nil
        try await read(lesson)
        try await wait { self.mac.looks == 2 }
        try await read(lesson, seeing: .empty)
        XCTAssertFalse(lesson.knowsMouth)
        XCTAssertEqual(mac.metMouths, 0)

        // A whisper says it, and the reading is over long before the lips are read.
        mac.lipsSay = PlayedMac.theLine
        for _ in 0..<2 { try await read(lesson, seeing: .empty) }
        try await read(lesson)
        XCTAssertEqual(lesson.stage, .over(.done))
        try await wait { self.mac.metMouths == 1 }
        XCTAssertEqual(mac.looks, 3)
    }

    func testAMouthThatIsKnownIsNotLookedAt() async throws {
        let lesson = try makeLesson(knowsMouth: true)
        for _ in 0..<6 { try await read(lesson) }
        XCTAssertEqual(lesson.stage, .over(.done))
        XCTAssertEqual(mac.looks, 0)
        XCTAssertEqual(mac.metMouths, 0)
    }

    func testALineThatDidNotCountIsReadOnceMore() async throws {
        let lesson = try makeLesson(), line = lesson.reading.line
        try await read(lesson, saying: "what they say at the next table all day long")
        XCTAssertEqual(lesson.reading.last, .again(.otherWords))
        XCTAssertEqual(lesson.reading.line, line)
        XCTAssertEqual(lesson.reading.done, 0)
        mac.hasNumbers = false
        try await read(lesson)
        XCTAssertEqual(lesson.reading.last, .again(.nothing))
        XCTAssertEqual(mac.looks, 0, "nobody looks at the lips of a line that doesn't count")

        for _ in 0..<6 { try await read(lesson, saying: "") }
        XCTAssertEqual(lesson.stage, .over(.notHeard))
        XCTAssertEqual(mac.ends, [.notHeard])
        XCTAssertTrue(mac.voices.isEmpty)
    }

    func testWhatIsNotOnTheDiskIsNotKnown() async throws {
        mac.hasRoom = false
        let lesson = try makeLesson()
        for _ in 0..<3 { try await read(lesson) }
        XCTAssertEqual(lesson.stage, .over(.notSaved))
        XCTAssertEqual(mac.ends, [.notSaved])
    }

    /// Two lines in a hurry, and the text of one that came twice.
    func testLinesAreJudgedInTheirOrder() async throws {
        let lesson = try makeLesson(), session = DictationSessionID()
        let first = take(session, OneReading.aloud[0], aloud), second = take(DictationSessionID(), OneReading.aloud[1], aloud)
        lesson.heard(first)
        lesson.heard(first)
        lesson.heard(second)
        lesson.heard(first)
        try await wait { lesson.reading.done == 2 }
        XCTAssertEqual(lesson.reading.last, .counts)
        XCTAssertEqual(lesson.reading.line, OneReading.aloud[2])
    }

    func testWhoeverLeavesKeepsTheVoiceAndNothingElseHappens() async throws {
        let lesson = try makeLesson()
        mac.lipsSay = nil
        for _ in 0..<4 { try await read(lesson) }
        lesson.leave()
        lesson.leave()
        XCTAssertEqual(lesson.stage, .over(.left))
        XCTAssertEqual(mac.ends, [.left])
        XCTAssertEqual(mac.voices.count, 1)
        // What is still on its way comes too late.
        let looks = mac.looks
        mac.lipsSay = PlayedMac.theLine
        let session = DictationSessionID()
        lesson.saw(film(), in: session)
        lesson.heard(take(session, OneReading.whispered[1], whispered))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(lesson.reading.done, 4)
        XCTAssertEqual(mac.looks, looks)
        XCTAssertEqual(mac.metMouths, 0)
        XCTAssertTrue(mac.whispers.isEmpty)
    }

    // MARK: - Played

    private lazy var aloud = Self.sound(voice: 0.15)
    private lazy var whispered = Self.sound(voice: 0)

    /// Five seconds of a voice or a whisper in bursts, over the hiss of a quiet room.
    private static func sound(voice: Double) -> [Float] {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var last = 0.0
        return (0..<80_000).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2 - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000, burst = abs(sin(turn * 0.7))
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float((0.0004 + 0.01 * burst) * hiss + voice * burst * folds)
        }
    }

    /// Five seconds in which somebody looks into the camera.
    private func film() -> LipCutTakeSnapshot {
        let pixels = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop)
        let cuts = (0..<125).map {
            LipCutFrame(
                timestampSeconds: 10 + Double($0) / 25, lip: pixels, face: pixels, faceSeen: true,
                faceObservation: .init(faceCount: 1, centerX: 300, centerY: 240, size: 150)
            )
        }
        return LipCutTakeSnapshot(cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 15, cuts: cuts)
    }

    private func take(_ session: DictationSessionID, _ text: String, _ sound: [Float]) -> FinishedTake {
        FinishedTake(
            session: session, text: text, audio: URL(filePath: "/dev/null"), target: nil, leftOutByLock: false,
            microphone: nil, words: text.isEmpty ? [] : [WordTimestamp(text: "word", start: 0, end: 5)],
            duration: 5, isLate: false, sound: sound
        )
    }

    private func makeLesson(knowsMouth: Bool = false) throws -> ReadingLesson {
        ReadingLesson(try XCTUnwrap(OneReading(known: nil)), knowsMouth: knowsMouth, surroundings: mac.surroundings)
    }

    private func read(
        _ lesson: ReadingLesson, saying other: String? = nil, seeing seen: LipCutTakeSnapshot? = nil, filmFirst: Bool = true,
        line: UInt = #line
    ) async throws {
        let session = DictationSessionID(), before = lesson.reading, isWhisper = before.way == .whispered
        let text = try XCTUnwrap(before.line)
        mac.reads(text, isWhisper: isWhisper)
        if filmFirst { lesson.saw(seen ?? film(), in: session) }
        lesson.heard(take(session, other ?? text, isWhisper ? whispered : aloud))
        if !filmFirst { lesson.saw(seen ?? film(), in: session) }
        // Counted, or missed for the first or the second time.
        try await wait(line: line) {
            lesson.stage != .reading || lesson.reading.done != before.done || lesson.reading.misses != before.misses
        }
        // Until what was learned is on the disk.
        try await wait(line: line) { !lesson.isJudging }
    }

    private func wait(line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<12_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), line: line)
    }
}

/// What the lesson needs of a Mac, and what became of it.
@MainActor
private final class PlayedMac {
    /// For `lipsSay`: whatever line stands there.
    nonisolated static let theLine = "*"

    private final class Models: @unchecked Sendable {
        private let lock = NSLock()
        private var line = "", isWhisper = false, answer: String?, there = true, looked = 0
        var looks: Int { lock.withLock { looked } }
        func reads(_ line: String, isWhisper: Bool) { lock.withLock { (self.line, self.isWhisper) = (line, isWhisper) } }
        func answers(_ words: String?) { lock.withLock { answer = words } }
        func areThere(_ are: Bool) { lock.withLock { there = are } }
        func lips() -> String? {
            lock.withLock {
                looked += 1
                return answer == PlayedMac.theLine ? line : answer
            }
        }
        /// A whisper is only half like the voice that whispers.
        func numbers() -> [Float]? {
            lock.withLock {
                guard there else { return nil }
                return (0..<256).map { $0 == 0 ? (isWhisper ? 0.5 : 1) : $0 == 1 && isWhisper ? Float(0.75).squareRoot() : 0 }
            }
        }
    }

    private let models = Models()
    private(set) var voices: [(profile: VoiceLockProfile, seconds: Double)] = []
    private(set) var whispers: [VoiceLockProfile] = []
    private(set) var metMouths = 0
    private(set) var ends: [ReadingLesson.End] = []
    var hasRoom = true
    var hasNumbers = true { didSet { models.areThere(hasNumbers) } }
    var lipsSay: String? = theLine { didSet { models.answers(lipsSay) } }
    var looks: Int { models.looks }

    init() { models.answers(Self.theLine) }

    func reads(_ line: String, isWhisper: Bool) { models.reads(line, isWhisper: isWhisper) }

    var surroundings: ReadingLesson.Surroundings {
        .init(
            voice: { [models] _ in models.numbers() },
            microphone: { "built-in" },
            measured: { voice, _ in
                var voice = voice
                voice.enrollmentSelfLikeness = 0.7
                return voice
            },
            keepVoice: { [weak self] voice, sound in
                guard let self, hasRoom else { return false }
                voices.append((voice, Double(sound.count) / 16_000))
                return true
            },
            keepWhisper: { [weak self] whole in
                guard let self, hasRoom else { return false }
                whispers.append(whole)
                return true
            },
            lips: { [models] _, _ in models.lips() },
            meetMouth: { [weak self] in self?.metMouths += 1 },
            isOver: { [weak self] in self?.ends.append($0) }
        )
    }
}
