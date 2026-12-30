import DictationCore
import LocalASR
import VoiceLessons
import XCTest

/// A lesson of the lips from the first line that is read to what the page says in the end. The
/// camera, the reader's eyes and the helper are played here.
@MainActor
final class LipLessonTests: XCTestCase {
    private var models: URL!
    private var lips: PersonalLips { PersonalLips(inModels: models) }
    private let helper = Helper()
    private let eyes = Eyes()
    private var ends: [LipLesson.End] = []

    override func setUp() async throws {
        models = FileManager.default.temporaryDirectory.appending(path: "lip-lesson-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: models)
    }

    func testSixteenLinesBecomeALessonAndLeaveNothingButWhatWasLearned() async throws {
        let worn = try lay("the lesson before")
        let lesson = try makeLesson()
        for number in 0..<16 {
            XCTAssertEqual(lesson.stage, .reading)
            XCTAssertEqual(lesson.sitting.done, number)
            // Sometimes the film is there first, and sometimes the words are.
            try read(lesson, filmFirst: number.isMultiple(of: 3))
        }
        try await wait { self.helper.job != nil }
        let job = try XCTUnwrap(helper.job)
        XCTAssertEqual(job.takes.map(\.said), helper.lines)
        XCTAssertEqual(job.takes.count { $0.onlyTests == true }, 4)
        XCTAssertEqual(job.reader, "/reader/lips.gguf")
        XCTAssertEqual(job.current, worn.path)
        XCTAssertEqual(job.personal, lips.root.path)
        for (number, take) in job.takes.enumerated() {
            // Each line has its own film, in the order in which they were read.
            let numbers = try EyeNumbers(Data(contentsOf: URL(filePath: take.eyes)))
            XCTAssertEqual(numbers.reader, 7)
            XCTAssertEqual(numbers.numbers(0..<1), [Float(number + 1)])
        }
        XCTAssertEqual(eyes.rests, 1, "their memory goes back before the helper needs it")

        helper.say(.said(.working(share: 0.5)))
        try await wait { lesson.stage == .learning(0.5) }
        // What the helper does at its end.
        let learned = try lay("this lesson")
        try FileManager.default.removeItem(at: worn.deletingLastPathComponent())
        helper.say(.said(.done(.better(result))), .gone(status: 0))
        try await wait { lesson.stage == .over(.better) }
        XCTAssertEqual(ends, [.better])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: lips.root.path).sorted(),
                       [learned.deletingLastPathComponent().lastPathComponent, "lips.json"].sorted())
    }

    func testALineThatWasNotHeardOrNotSeenComesOnceMore() async throws {
        let lesson = try makeLesson(patience: .milliseconds(20))
        let first = try XCTUnwrap(lesson.sitting.line)
        try read(lesson, saying: "what stands on another page")
        XCTAssertEqual(lesson.last, .again)
        XCTAssertEqual(lesson.sitting.line, first)
        try read(lesson)
        XCTAssertEqual(lesson.last, .counts(onlyTests: false))

        // Nobody was in the picture.
        let second = try XCTUnwrap(lesson.sitting.line)
        try read(lesson, seeing: .empty)
        XCTAssertEqual(lesson.last, .again)
        // The camera was shut, so no film comes at all.
        lesson.heard(take(DictationSessionID(), second), isTheirs: true)
        try await wait { lesson.last == .passedOver }
        XCTAssertNotEqual(lesson.sitting.line, second)
        XCTAssertEqual(lesson.sitting.done, 1)
    }

    /// The words are right, and nobody knows whose lips they were.
    func testALineTeachesOnlyInTheOwnersVoice() throws {
        let lesson = try makeLesson(), line = try XCTUnwrap(lesson.sitting.line)
        for (isUnsure, isOther) in [(true, false), (false, true)] {
            let session = DictationSessionID(), read = try XCTUnwrap(lesson.sitting.line)
            lesson.saw(film(), in: session)
            lesson.heard(take(session, read, isOther: isOther), isTheirs: !isUnsure)
        }
        XCTAssertEqual(lesson.last, .passedOver)
        XCTAssertNotEqual(lesson.sitting.line, line)
        XCTAssertEqual(lesson.sitting.done, 0)
    }

    func testAnotherTextForTheSameTakeIsNoOtherLine() throws {
        let lesson = try makeLesson(), session = DictationSessionID()
        let line = try XCTUnwrap(lesson.sitting.line)
        lesson.saw(film(), in: session)
        lesson.heard(take(session, line), isTheirs: true)
        let next = try XCTUnwrap(lesson.sitting.line)
        lesson.heard(take(session, next), isTheirs: true)
        XCTAssertEqual(lesson.sitting.line, next)
        XCTAssertEqual(lesson.sitting.done, 1)
    }

    func testWhoeverIsNotUnderstoodIsToldSo() throws {
        let lesson = try makeLesson()
        while lesson.stage == .reading { try read(lesson, saying: "") }
        XCTAssertEqual(lesson.stage, .over(.tooLittle))
        XCTAssertNil(helper.job)
        XCTAssertFalse(hasLines)
    }

    func testNothingStaysWhereTheEyesOrTheHelperFail() async throws {
        eyes.areThere = false
        let blind = try makeLesson()
        try read(blind)
        try await wait { blind.stage == .over(.failed) }
        XCTAssertFalse(hasLines)

        eyes.areThere = true
        let lesson = try makeLesson()
        for _ in 0..<16 { try read(lesson) }
        try await wait { self.helper.job != nil }
        XCTAssertTrue(hasLines)
        helper.say(.gone(status: 9))
        try await wait { lesson.stage == .over(.failed) }
        XCTAssertFalse(hasLines)

        helper.isThere = false
        let alone = try makeLesson()
        for _ in 0..<16 { try read(alone) }
        try await wait { alone.stage == .over(.failed) }
        XCTAssertFalse(hasLines)
    }

    func testAnExamThatWasNotPassedChangesNothing() async throws {
        let worn = try lay("the lesson before"), lesson = try makeLesson()
        for _ in 0..<16 { try read(lesson) }
        try await wait { self.helper.job != nil }
        helper.say(.said(.done(.notBetter(result))), .gone(status: 0))
        try await wait { lesson.stage == .over(.notBetter) }
        XCTAssertEqual(lips.file?.path, worn.path)
        XCTAssertFalse(hasLines)
    }

    func testWhoeverGoesAwayLeavesNothingBehind() async throws {
        let half = try makeLesson()
        try read(half)
        try await wait { self.hasLines }
        half.leave()
        XCTAssertEqual(half.stage, .over(.left))
        XCTAssertFalse(hasLines)
        // What is still on its way comes too late.
        half.saw(film(), in: DictationSessionID())
        half.heard(take(DictationSessionID(), "too late"), isTheirs: true)
        XCTAssertEqual(half.sitting.done, 1)

        let lesson = try makeLesson()
        for _ in 0..<16 { try read(lesson) }
        try await wait { self.helper.job != nil }
        lesson.leave()
        XCTAssertTrue(helper.hasEnded)
        XCTAssertFalse(hasLines)
        helper.say(.said(.working(share: 0.9)), .gone(status: 15))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(lesson.stage, .over(.left))
        XCTAssertEqual(ends, [.left, .left])
    }

    // MARK: - Played

    private let result = LipLessonResult(
        taught: 1, tested: 0.4, plain: 2, before: 2, after: 1, otherPlain: 4, otherAfter: 4
    )
    private var hasLines: Bool { FileManager.default.fileExists(atPath: lips.root.appending(path: LipLessonDesk.name).path) }

    private final class Eyes: @unchecked Sendable {
        private let lock = NSLock()
        private var there = true, looks = 0, rested = 0
        var areThere: Bool {
            get { lock.withLock { there } }
            set { lock.withLock { there = newValue } }
        }
        var rests: Int { lock.withLock { rested } }
        func rest() { lock.withLock { rested += 1 } }
        func look(at film: LipCropSequence) -> LipRows? {
            lock.withLock {
                guard there else { return nil }
                looks += 1
                return LipRows(reader: 7, width: 1, numbers: [Float](repeating: Float(looks), count: film.frameCount))
            }
        }
    }

    @MainActor
    private final class Helper: LessonRun {
        private(set) var news = AsyncStream<HelperNews<LipLessonMessage>> { $0.finish() }
        private var teller: AsyncStream<HelperNews<LipLessonMessage>>.Continuation?
        private(set) var job: LipLessonJob?
        private(set) var hasEnded = false
        var isThere = true
        /// Those that were read as they stand.
        var lines: [String] = []

        func start(_ job: LipLessonJob) throws -> any LessonRun<LipLessonMessage> {
            guard isThere else { throw CocoaError(.fileNoSuchFile) }
            (news, teller) = AsyncStream.makeStream(of: HelperNews<LipLessonMessage>.self)
            self.job = job
            return self
        }

        func say(_ all: HelperNews<LipLessonMessage>...) {
            for one in all {
                teller?.yield(one)
                if case .gone = one { teller?.finish() }
            }
        }

        func pause() {}
        func goOn() {}
        func end() { hasEnded = true }
        func forget() { (job, lines) = (nil, []) }
    }

    private func makeLesson(patience: Duration = .seconds(5)) throws -> LipLesson {
        helper.forget()
        return try LipLesson(
            turn: 0, reader: "/reader/lips.gguf", lips: lips,
            surroundings: .init(
                look: { [eyes] in eyes.look(at: $0) }, rest: { [eyes] in eyes.rest() },
                start: { [helper] in try helper.start($0) }, isOver: { [weak self] in self?.ends.append($0) }, patience: patience
            )
        )
    }

    /// Four seconds in which somebody looks into the camera.
    private func film() -> LipCutTakeSnapshot {
        let pixels = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop)
        let cuts = (0..<100).map {
            LipCutFrame(
                timestampSeconds: 10 + Double($0) / 25, lip: pixels, face: pixels, faceSeen: true,
                faceObservation: .init(faceCount: 1, centerX: 300, centerY: 240, size: 150)
            )
        }
        return LipCutTakeSnapshot(cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 14, cuts: cuts)
    }

    private func take(_ session: DictationSessionID, _ text: String, isOther: Bool = false) -> FinishedTake {
        FinishedTake(
            session: session, text: text, audio: URL(filePath: "/dev/null"), target: nil, leftOutByLock: false,
            microphone: nil, words: [WordTimestamp(text: "word", start: 0.4, end: 3.6)],
            duration: 4, isLate: false, isOtherVoice: isOther
        )
    }

    private func read(
        _ lesson: LipLesson, saying words: String? = nil, seeing seen: LipCutTakeSnapshot? = nil, filmFirst: Bool = true
    ) throws {
        let line = try XCTUnwrap(lesson.sitting.line), session = DictationSessionID()
        if words == nil { helper.lines.append(line) }
        if filmFirst { lesson.saw(seen ?? film(), in: session) }
        lesson.heard(take(session, words ?? line), isTheirs: true)
        if !filmFirst { lesson.saw(seen ?? film(), in: session) }
    }

    @discardableResult
    private func lay(_ part: String) throws -> URL {
        let name = String(repeating: part == "this lesson" ? "b" : "a", count: 64)
        let file = lips.root.appending(path: "\(name.prefix(12))/lips.gguf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(part.utf8).write(to: file)
        try Data(#"{"base":"x","sha256":"\#(name)","byteCount":1}"#.utf8).write(to: lips.root.appending(path: "lips.json"))
        return file
    }

    private func wait(_ condition: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<12_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), line: line)
    }
}
