import DictationCore
@testable import LocalASR
import VoiceLessons
import XCTest

/// What everyday dictations teach the lips, from the film to the lesson. The reader's eyes, History
/// and the helper are played here.
@MainActor
final class EverydayLipsTests: XCTestCase {
    private var models: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    private var lips: PersonalLips { PersonalLips(inModels: models) }
    private var history: [UUID: String] = [:]
    private var night = EverydayLipsTests.quiet
    private let eyes = Eyes(), helper = Helper()

    private static var quiet: LessonNight {
        var night = LessonNight()
        (night.isOnCharger, night.sinceTouch, night.sinceDictation) = (true, 100_000, 100_000)
        return night
    }

    override func setUp() async throws {
        models = FileManager.default.temporaryDirectory.appending(path: "everyday-lips-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        suite = "everyday-lips-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: models)
    }

    func testOnlyNumbersOfWhatTheOwnerSaidWaitForALesson() async throws {
        let everyday = make()
        night.isBusy = true
        let id = say("send the new file to anna", to: everyday)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(eyes.asked, [], "never while the next one is said")
        night.isBusy = false
        try await wait { everyday.minutes > 0 }
        XCTAssertEqual(eyes.asked, ["send the new file to anna"])
        XCTAssertEqual(eyes.rests, 1)
        XCTAssertEqual(try names(), [id.uuidString + ".eyes"])

        // The words may come before the film.
        say("and the old one to peter", to: everyday, filmFirst: false)
        try await wait { (try? self.names().count) == 2 }
    }

    func testSomebodyElseTeachesNothing() async throws {
        let everyday = make()
        say("somebody elses words here", to: everyday, isTheirs: false)
        say("somebody elses words there", to: everyday, isOther: true)
        // Their voice, and another face in the picture.
        eyes.seen = -4.5
        say("words of the person themselves", to: everyday)
        try await wait { self.eyes.asked == ["words of the person themselves"] && self.eyes.rests == 1 }
        XCTAssertEqual(everyday.minutes, 0)
        XCTAssertEqual(try names(), [])
    }

    func testWhatIsDeletedTeachesNothing() async throws {
        let everyday = make()
        let id = say("send the new file to anna", to: everyday)
        try await wait { everyday.minutes > 0 }
        history[id] = nil
        everyday.historyChanged(to: Set(history.keys))
        XCTAssertEqual(everyday.minutes, 0)
        XCTAssertEqual(try names(), [])

        // Deleted before the eyes came to it.
        night.isBusy = true
        let early = say("this one goes at once", to: everyday)
        history[early] = nil
        night.isBusy = false
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(eyes.asked.count, 1)
    }

    func testALessonComesWhenTheMacIsLeftAloneAndTakesTheWordsFromHistory() async throws {
        night.isOnCharger = false
        let everyday = make()
        while everyday.minutes < LipLessonNight.firstMinutes {
            let before = everyday.minutes
            say("a sentence said with a familiar voice", to: everyday)
            try await wait { everyday.minutes > before }
        }
        XCTAssertNil(helper.job)
        night.isOnCharger = true
        everyday.look()
        try await wait { self.helper.job != nil }
        let job = try XCTUnwrap(helper.job)
        XCTAssertEqual(Set(job.takes.map(\.said)), ["a sentence said with a familiar voice"])
        XCTAssertEqual(job.personal, lips.root.path)
        XCTAssertTrue(everyday.isLearning)
        helper.say(.said(.done(.notBetter(LipLessonResult(
            taught: 1, tested: 0.4, plain: 2, before: 2, after: 1, otherPlain: 4, otherAfter: 4
        )))), .gone(status: 0))
        try await wait { !everyday.isLearning }
        // The same dictations don't bring another one.
        helper.job = nil
        everyday.look()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertNil(helper.job)
    }

    func testForgettingLeavesNothingBehind() async throws {
        let everyday = make()
        say("send the new file to anna", to: everyday)
        try await wait { everyday.minutes > 0 }
        everyday.leave()
        XCTAssertEqual(everyday.minutes, 0)
        XCTAssertEqual(try names(), [])
        say("too late for this one", to: everyday)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(eyes.asked.count, 1)
    }

    // MARK: - Played

    private func make() -> EverydayLips {
        EverydayLips(reader: "/reader/lips.gguf", lips: lips, defaults: defaults, surroundings: .init(
            look: { [eyes] in eyes.look(at: $0, $1) }, rest: { [eyes] in eyes.rest() },
            said: { [weak self] in self?.history[$0] }, night: { [weak self] in self?.night ?? LessonNight() },
            start: { [helper] in try helper.start($0) }, patience: .seconds(5),
            whileNear: .milliseconds(10), whileLearning: .milliseconds(10), whileBusy: .milliseconds(5)
        ))
    }

    @discardableResult
    private func say(
        _ words: String, to everyday: EverydayLips, isTheirs: Bool = true, isOther: Bool = false, filmFirst: Bool = true
    ) -> UUID {
        let session = DictationSessionID(), id = UUID()
        history[id] = words
        let said = words.split(separator: " ").enumerated().map {
            WordTimestamp(text: String($1), start: 0.4 + 0.4 * Double($0), end: 0.7 + 0.4 * Double($0))
        }
        let take = FinishedTake(
            session: session, text: words, audio: URL(filePath: "/dev/null"), target: nil, leftOutByLock: false,
            microphone: nil, words: said, duration: 10, isLate: false, isOtherVoice: isOther
        )
        if filmFirst { everyday.saw(film(), in: session) }
        everyday.filed(take, as: id, isTheirs: isTheirs)
        if !filmFirst { everyday.saw(film(), in: session) }
        return id
    }

    /// Ten seconds in which somebody looks into the camera.
    private func film() -> LipCutTakeSnapshot {
        let pixels = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop)
        let cuts = (0..<250).map {
            LipCutFrame(
                timestampSeconds: 10 + Double($0) / 25, lip: pixels, face: pixels, faceSeen: true,
                faceObservation: .init(faceCount: 1, centerX: 300, centerY: 240, size: 150)
            )
        }
        return LipCutTakeSnapshot(cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 20, cuts: cuts)
    }

    private func names() throws -> [String] {
        let folder = lips.root.appending(path: LipLessonShelf.name)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    private func wait(_ condition: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<12_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), line: line)
    }

    private final class Eyes: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = [], rested = 0, chance = -1.0
        var asked: [String] { lock.withLock { texts } }
        var rests: Int { lock.withLock { rested } }
        /// How likely the words are with the film. Without a picture it is -5.
        var seen: Double {
            get { lock.withLock { chance } }
            set { lock.withLock { chance = newValue } }
        }
        func rest() { lock.withLock { rested += 1 } }
        func look(at film: LipCropSequence, _ text: String) -> OreLipEyes.Testimony? {
            lock.withLock {
                texts.append(text)
                let rows = LipRows(reader: 7, width: 768, numbers: [Float](repeating: 1, count: 768 * film.frameCount))
                return OreLipEyes.Testimony(rows: rows, seen: chance, blind: -5)
            }
        }
    }

    @MainActor
    private final class Helper: LessonRun {
        private(set) var news = AsyncStream<HelperNews<LipLessonMessage>> { $0.finish() }
        private var teller: AsyncStream<HelperNews<LipLessonMessage>>.Continuation?
        var job: LipLessonJob?

        func start(_ job: LipLessonJob) throws -> any LessonRun<LipLessonMessage> {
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
        func end() {}
    }
}
