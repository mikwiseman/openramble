import DictationCore
import LocalASR
import VoiceLessons
import XCTest

/// The row "Learn from my dictations" in every state: what it says is true now, and it
/// offers one thing at most.
final class LearnMyVoicePlanTests: XCTestCase {
    private let idea = "Ramble can learn from saved dictations while your Mac charges at night. Everything stays on this Mac."
    private let need = "Needs one download of 868 MB."

    func testOffSaysWhatItWouldDo() {
        var facts = facts(teacher: .notInstalled)
        facts.isOn = false
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, idea + " " + need)
        XCTAssertNil(LearnMyVoicePlan(facts).press, "the switch is enough")

        facts.download.parts[0].state = here
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, idea)

        facts.personal = .ready(directory: URL(filePath: "/voice"))
        XCTAssertEqual(
            LearnMyVoicePlan(facts).hint,
            "Ramble uses the normal model. What it learned stays on this Mac until you delete it."
        )
    }

    func testNothingToLearnFrom() {
        var facts = facts()
        facts.keepsDictations = false
        let plan = LearnMyVoicePlan(facts)
        XCTAssertEqual(plan.hint, "There is nothing to learn from while “Keep my dictations” is set to “Never”.")
        XCTAssertNil(plan.press)
    }

    /// After an update a switch that was on downloads nothing by itself.
    func testOnWithoutTheTeacherOffersTheDownload() {
        var facts = facts(teacher: .notInstalled)
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, idea + " " + need)
        XCTAssertEqual(LearnMyVoicePlan(facts).press, .download(megabytes: 868))
        XCTAssertEqual(LearnMyVoicePlan(facts).press?.title, "Download · 868 MB")

        facts.personal = .ready(directory: URL(filePath: "/voice"))
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Ramble has learned from your dictations. " + need)
    }

    func testTheDownloadOnItsWay() {
        var plan = LearnMyVoicePlan(facts(teacher: .downloading(receivedBytes: 373_240_000, totalBytes: 868_000_000)))
        XCTAssertEqual(plan.hint, "Downloading, 43%")
        XCTAssertEqual(try XCTUnwrap(plan.progress), 0.43, accuracy: 0.001)
        XCTAssertEqual(plan.press, .cancelDownload)

        plan = LearnMyVoicePlan(facts(teacher: .verifying(checked: 3, total: 11)))
        XCTAssertEqual(plan.hint, "Verifying download")
        XCTAssertNil(plan.press)
    }

    func testADownloadThatFailed() {
        var plan = LearnMyVoicePlan(facts(teacher: .failed(.download("offline"))))
        XCTAssertEqual(plan.hint, ModelStatus.message(for: .download("offline")))
        XCTAssertEqual(plan.press, .tryAgain)
        XCTAssertTrue(plan.isProblem)

        plan = LearnMyVoicePlan(facts(teacher: .repairRequired("x")))
        XCTAssertEqual(plan.press, .downloadAgain(megabytes: 868))
        XCTAssertTrue(plan.isProblem)

        plan = LearnMyVoicePlan(facts(teacher: .failed(.cancelled)))
        XCTAssertFalse(plan.isProblem, "pressing Cancel is no failure")
        XCTAssertEqual(plan.press, .download(megabytes: 868))
    }

    func testBeforeTheFirstLesson() {
        var facts = facts()
        facts.waitsFor = .minutes(have: 12.9, need: 20)
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "12 of 20 minutes of your dictations so far.")
        XCTAssertNil(LearnMyVoicePlan(facts).press)

        facts.waitsFor = nil
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Learns tonight, while your Mac is charging.")
        XCTAssertEqual(LearnMyVoicePlan(facts).press, .learnNow)

        facts.waitsFor = .charger
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Learns tonight, while your Mac is charging.")
        XCTAssertNil(LearnMyVoicePlan(facts).press)

        facts.waitsFor = .space
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "A lesson needs 5 GB of free space on this Mac.")
        facts.waitsFor = .lowPower
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Ramble does not learn in Low Power Mode.")
    }

    func testALessonShowsHowFarItIs() {
        var facts = facts()
        facts.lesson = .init(share: 0.4, isResting: false)
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Learning, 40%")
        XCTAssertEqual(LearnMyVoicePlan(facts).progress, 0.4)
        XCTAssertEqual(LearnMyVoicePlan(facts).press, .stop)
        facts.lesson?.isResting = true
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Learning, 40%. It goes on when Ramble is free.")
    }

    func testAfterALesson() {
        let learned = "Learned from 41 minutes: 14% fewer mistakes in dictations it had never heard."
        var facts = facts()
        facts.personal = .ready(directory: URL(filePath: "/voice"))
        facts.record = record(.better(result))
        facts.waitsFor = .minutes(have: 3, need: 10)
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, learned)
        XCTAssertNil(LearnMyVoicePlan(facts).press)

        facts.waitsFor = nil
        facts.record = record(.notBetter(result), better: result)
        XCTAssertEqual(
            LearnMyVoicePlan(facts).hint, learned + " The last lesson made nothing better, so nothing changed."
        )
        XCTAssertEqual(LearnMyVoicePlan(facts).press, .learnNow)

        facts.record = record(.failed(reason: "gone"), better: result)
        XCTAssertEqual(
            LearnMyVoicePlan(facts).hint, learned + " The last lesson broke off. Ramble tries again another night."
        )
        XCTAssertTrue(LearnMyVoicePlan(facts).isProblem)

        // What stands in the way matters more than how the last one went.
        facts.waitsFor = .space
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, learned + " A lesson needs 5 GB of free space on this Mac.")
    }

    func testAfterALessonWithoutAVersion() {
        var facts = facts()
        facts.record = record(.notBetter(result))
        facts.waitsFor = .minutes(have: 4, need: 10)
        XCTAssertEqual(
            LearnMyVoicePlan(facts).hint,
            "The last lesson made nothing better, so nothing changed. 4 of 10 new minutes of your dictations so far."
        )
        // The helper leaves out what others said, and says how much is missing.
        facts.record = record(.tooLittle(minutes: 8, needed: 20))
        facts.waitsFor = .minutes(have: 0, need: 12)
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "0 of 12 new minutes of your dictations so far.")
    }

    /// Made elsewhere, so there are no numbers, or no longer of use.
    func testAVersionWithoutNumbers() {
        var facts = facts()
        facts.personal = .ready(directory: URL(filePath: "/voice"))
        XCTAssertEqual(LearnMyVoicePlan(facts).hint, "Ramble has learned from your dictations.")
        for personal in [PersonalModel.outdated, .damaged] {
            facts.personal = personal
            XCTAssertEqual(LearnMyVoicePlan(facts).hint, PersonalModelRow.detail(for: personal))
            XCTAssertEqual(LearnMyVoicePlan(facts).press, .learnNow)
        }
    }

    func testFailedDeletionIsReportedAsAProblem() {
        var facts = facts()
        facts.problem = "Couldn’t delete everything."
        let plan = LearnMyVoicePlan(facts)
        XCTAssertTrue(plan.isProblem)
        XCTAssertEqual(plan.hint, "Couldn’t delete everything.")
    }

    // MARK: Helpers

    private let here = ModelState.ready(directory: URL(filePath: "/x"))
    private let result = LessonResult(taught: 41.2, tested: 9, words: 1200, plain: 70, before: 70, after: 60)

    private func facts(teacher: ModelState? = nil) -> LearnMyVoicePlan.Facts {
        var facts = LearnMyVoicePlan.Facts()
        facts.isOn = true
        facts.download = LessonDownload(parts: [.init(state: teacher ?? here, bytes: 868_000_000)])
        return facts
    }

    private func record(_ last: LessonOutcome, better: LessonResult? = nil) -> LessonRecord {
        var record = LessonRecord(base: "a", ended: Date(), heard: Date(), last: last, better: better)
        if case let .better(result) = last { record.better = result }
        return record
    }
}
