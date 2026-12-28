import DictationCore
import LocalASR
import VoiceLessons
import XCTest

/// The small rules around a lesson: what counts as new, what goes to the
/// helper, what its lines mean and what may be written down about it.
final class LessonRecordTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)
    private let result = LessonResult(taught: 41, tested: 9, words: 1200, plain: 70, before: 70, after: 60)

    // MARK: What stays of a lesson

    func testDictationsBecomeOldOnceAFinishedLessonHadThem() {
        for outcome in [LessonOutcome.better(result), .notBetter(result), .tooLittle(minutes: 12, needed: 20)] {
            let record = LessonRecord.after(nil, outcome: outcome, base: "a", newest: day, now: day + 60)
            XCTAssertEqual(record.heard, day)
            XCTAssertEqual(record.last, outcome)
            XCTAssertEqual(record.ended, day + 60)
        }
        for outcome in [LessonOutcome.failed(reason: "memory"), nil] {
            let record = LessonRecord.after(nil, outcome: outcome, base: "a", newest: day, now: day)
            XCTAssertNil(record.heard, "it taught nothing, so they are still new")
            XCTAssertEqual(record.ended, day, "and it was this night's lesson all the same")
        }
    }

    func testTheNumbersOfTheVersionInUseOutliveALessonThatMadeNothingBetter() {
        let first = LessonRecord.after(nil, outcome: .better(result), base: "a", newest: day, now: day)
        let worse = LessonResult(taught: 60, tested: 12, words: 1500, plain: 80, before: 66, after: 69)
        let second = LessonRecord.after(first, outcome: .notBetter(worse), base: "a", newest: day + 9, now: day + 10)
        XCTAssertEqual(second.better, result)
        XCTAssertEqual(second.last, .notBetter(worse))

        let stopped = LessonRecord.after(second, outcome: nil, base: "a", newest: day + 20, now: day + 21)
        XCTAssertEqual(stopped.last, .notBetter(worse), "a lesson stopped by hand says nothing new")
        XCTAssertEqual(stopped.heard, day + 9)

        let newModel = LessonRecord.after(second, outcome: .failed(reason: "gone"), base: "b", newest: day, now: day)
        XCTAssertNil(newModel.better, "numbers of another speech model mean nothing")
    }

    func testANightKnowsWhatIsNew() {
        let takes = [take(at: day, minutes: 25), take(at: day + 100, minutes: 4)]
        func night(_ record: LessonRecord?, base: String = "a", personal: PersonalModel) -> LessonNight {
            var night = LessonNight()
            LessonRecord.fill(&night, takes: takes, record: record, base: base, personal: personal, now: day + 3600)
            return night
        }
        let ready = PersonalModel.ready(directory: URL(filePath: "/voice"))
        let record = LessonRecord.after(nil, outcome: .better(result), base: "a", newest: day, now: day + 50)

        XCTAssertEqual(night(nil, personal: .none).newMinutes, 29, accuracy: 0.001)
        XCTAssertNil(night(nil, personal: .none).sinceLesson)

        XCTAssertEqual(night(record, personal: ready).minutes, 29, accuracy: 0.001)
        XCTAssertEqual(night(record, personal: ready).newMinutes, 4, accuracy: 0.001)
        XCTAssertEqual(night(record, personal: ready).sinceLesson, 3550)

        // With a new speech model, or without the version, all of it is new.
        // The night's rest still counts, or a version that never opens would
        // be taught again all night long.
        for other in [night(record, base: "b", personal: .outdated), night(record, personal: .damaged), night(record, personal: .none)] {
            XCTAssertEqual(other.newMinutes, 29, accuracy: 0.001)
            XCTAssertEqual(other.sinceLesson, 3550)
        }
    }

    func testALessonThatFoundTooLittleSaysHowMuchWasMissing() {
        let record = LessonRecord.after(nil, outcome: .tooLittle(minutes: 8, needed: 20), base: "a", newest: day, now: day)
        XCTAssertEqual(record.missing, 12)
        XCTAssertEqual(LessonRecord.after(nil, outcome: .notBetter(result), base: "a", newest: day, now: day).missing, 0)
    }

    /// The reason comes from another program. A sentence of the system in it
    /// can hold a path, and a path holds a name.
    func testOnlyAShortCodeIsKeptOfAReason() {
        XCTAssertEqual(LessonRecord.code("out-of-memory"), "out-of-memory")
        for reason in ["", "The file “Ann.wav” couldn’t be opened.", "/Users/ann/x.wav", String(repeating: "a", count: 41)] {
            XCTAssertEqual(LessonRecord.code(reason), "other")
        }
        let record = LessonRecord.after(nil, outcome: .failed(reason: "/Users/ann"), base: "a", newest: nil, now: day)
        XCTAssertEqual(record.last, .failed(reason: "other"))
    }

    // MARK: What goes to the helper

    func testOnlyDictationsWithWordsAndSoundAreTaught() {
        let whole = entry("Hello there", seconds: 12)
        let silent = entry("", seconds: 12)
        let soundless = entry("Its sound is gone", seconds: 12, audio: nil)
        let hebrew = entry("שלום", seconds: 12, language: "he-IL")
        let old = entry("From an older version", seconds: nil)
        let takes = LessonTakes.from(
            [whole, silent, soundless, hebrew, old],
            sound: { entry in entry.audioFileName.map { URL(filePath: "/History/\($0)") } },
            seconds: { _ in 7 }
        )
        XCTAssertEqual(takes.map(\.id), [whole.id.uuidString, old.id.uuidString])
        XCTAssertEqual(takes.map(\.seconds), [12, 7], "a file says how long it is where the entry does not")
        XCTAssertEqual(takes.first?.path, "/History/take.wav")
        XCTAssertFalse("\(takes)".contains("Hello"), "no words go to the helper")
    }

    func testOnlyPotentialSoloTakesCountBeforeALessonLooksUpAudio() {
        let whole = entry("One voice", seconds: 60)
        let held = HistoryEntry(date: day, text: "Held", audioFileName: "a.wav", isOtherVoice: true)
        let mixed = HistoryEntry(date: day, text: "Filtered", audioFileName: "b.wav", voiceLockDeviceKey: "mic")
        let unfinished = HistoryEntry(date: day, text: "Draft", audioFileName: "c.wav", isUnfinished: true)
        let blank = entry(" \n ", seconds: nil)
        var lookedUp: [UUID] = []
        let takes = LessonTakes.from(
            [held, whole, mixed, unfinished, blank],
            sound: { item in
                lookedUp.append(item.id)
                return URL(filePath: "/History/\(item.id).wav")
            },
            seconds: { _ in 300 }
        )
        XCTAssertEqual(lookedUp, [whole.id])
        XCTAssertEqual(takes.map(\.id), [whole.id.uuidString])
        XCTAssertEqual(LessonChooser.minutes(takes), 1)
    }

    // MARK: What the helper says

    func testLinesComeInPiecesAndSomeAreNoMessages() throws {
        let working = LessonMessage.working(.teacher, share: 0.5)
        let done = LessonMessage.done(.notBetter(result))
        var bytes = try JSONEncoder().encode(working)
        bytes.append(contentsOf: "\nMLX says something\n\n".utf8)
        bytes.append(try JSONEncoder().encode(done))
        bytes.append(contentsOf: "\n".utf8)

        var whole = LessonLines()
        XCTAssertEqual(whole.take(bytes), [working, done])

        var pieces = LessonLines()
        XCTAssertEqual(bytes.flatMap { pieces.take(Data([$0])) }, [working, done])
    }

    func testAnEndlessLineIsForgottenAndTheNextOneIsRead() throws {
        var lines = LessonLines()
        for _ in 0..<40 { XCTAssertEqual(lines.take(Data(repeating: 65, count: 4096)), []) }
        _ = lines.take(Data("\n".utf8))
        let message = LessonMessage.working(.test, share: 1)
        XCTAssertEqual(lines.take(try JSONEncoder().encode(message) + Data("\n".utf8)), [message])
    }

    func testTheShareOfAWholeLessonOnlyGrows() {
        var last = -1.0
        for step in LessonMessage.Step.allCases {
            for share in [0, 0.5, 1] {
                XCTAssertGreaterThanOrEqual(step.overall(share), last)
                last = step.overall(share)
            }
        }
        XCTAssertEqual(last, 1, accuracy: 0.0001)
        XCTAssertEqual(LessonMessage.Step.voices.overall(-3), 0)
    }

    // MARK: The download

    func testSeveralDownloadsAreOne() {
        let here = ModelState.ready(directory: URL(filePath: "/x"))
        var download = LessonDownload(parts: [.init(state: .notInstalled, bytes: 868_000_000), .init(state: here, bytes: 14_000_000)])
        XCTAssertFalse(download.isReady)
        XCTAssertEqual(download.missingMegabytes, 868)
        XCTAssertNil(download.share)

        download.parts[0].state = .downloading(receivedBytes: 427_000_000, totalBytes: 868_000_000)
        XCTAssertEqual(try XCTUnwrap(download.share), 0.5, accuracy: 0.001)
        download.parts[0].state = .verifying(checked: 1, total: 11)
        XCTAssertTrue(download.isVerifying)

        download.parts[0].state = .failed(.cancelled)
        XCTAssertNil(download.failure, "pressing Cancel is no failure")
        download.parts[0].state = .failed(.download("offline"))
        XCTAssertEqual(download.failure, .download("offline"))

        download.parts[0].state = here
        XCTAssertTrue(download.isReady)
        XCTAssertEqual(download.missingMegabytes, 0)
        XCTAssertFalse(LessonDownload(parts: []).isReady)
    }

    // MARK: Helpers

    private func take(at date: Date, minutes: Double) -> LessonTake {
        LessonTake(id: UUID().uuidString, path: "/x.wav", date: date, seconds: minutes * 60)
    }

    private func entry(
        _ text: String, seconds: Double?, audio: String? = "take.wav", language: String? = "en"
    ) -> HistoryEntry {
        HistoryEntry(date: day, text: text, audioFileName: audio, durationSeconds: seconds, language: language)
    }
}
