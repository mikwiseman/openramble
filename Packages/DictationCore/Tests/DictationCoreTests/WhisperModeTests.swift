import Foundation
import XCTest
@testable import DictationCore

/// Pure policy tests for `WhisperMode`: every decision branch, no whispered
/// mark, very short takes under 1 s, only strangers, the person's quarter,
/// leader selection, FDDT step construction, and shared conformance fixtures.
final class WhisperModeTests: XCTestCase {
    private func row(_ spoken: Float, _ whispered: Float, loudness: Float, voiced: Bool = true) -> WhisperMode.Step {
        WhisperMode.Step(spokenLong: spoken, whisperedLong: whispered, loudness: loudness, isVoiced: voiced)
    }

    func testMeasuredConstantsMatchSpec() {
        XCTAssertEqual(WhisperMode.margin, 0.07)
        XCTAssertEqual(WhisperMode.minWhisperLikeness, 0.36)
        XCTAssertEqual(PersonsQuarter.share, 0.25)
        XCTAssertEqual(WhisperMode.minSecondWordShare, 0.5)
        XCTAssertEqual(WhisperMode.stepSeconds, 0.08)
    }

    func testNoWhisperedMarkNeverActivatesWhisperMode() {
        let rows = [
            row(0.10, 0.55, loudness: -0.5),
            row(0.10, 0.55, loudness: 0.5),
            row(0.10, 0.55, loudness: 1.0),
        ]
        let decision = WhisperMode.decide(
            hasWhisperedMark: false,
            steps: rows,
            firstText: "voice five text",
            secondText: "second model text"
        )
        XCTAssertFalse(decision.isWhisperMode)
        XCTAssertEqual(decision.source, .today)
        XCTAssertEqual(decision.reason, .noWhisperedMark)
        XCTAssertEqual(decision.text, "voice five text")
    }

    func testOutsideWhisperModeAndExact007BoundaryKeepTodayRules() {
        let ordinary = [
            row(0.72, 0.35, loudness: -0.6),
            row(0.74, 0.34, loudness: 0.2),
            row(0.75, 0.33, loudness: 0.8),
            row(0.73, 0.36, loudness: 1.1),
        ]
        let ordDecision = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: ordinary,
            firstText: "ordinary spoken take",
            secondText: "unlocked second model"
        )
        XCTAssertFalse(ordDecision.isWhisperMode)
        XCTAssertEqual(ordDecision.source, .today)
        XCTAssertEqual(ordDecision.reason, .belowMargin)
        XCTAssertEqual(ordDecision.text, "ordinary spoken take")

        // Strict > 0.07: exact 0.07 stays outside whisper mode.
        let exact = [
            row(0.30, 0.37, loudness: -0.4),
            row(0.30, 0.37, loudness: 0.6),
        ]
        let exactDecision = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: exact,
            firstText: "regular speech",
            secondText: "unlocked second"
        )
        XCTAssertFalse(exactDecision.isWhisperMode)
        XCTAssertEqual(exactDecision.source, .today)
        XCTAssertEqual(exactDecision.reason, .belowMargin)
    }

    /// Colleagues talk as loud as he whispers, and most of the time: the steps most
    /// like him tell, however quiet they are.
    func testTheStepsMostLikeThePersonDecideHoweverLoudTheOthersAre() {
        let office = [
            row(0.24, 0.52, loudness: -0.9),
            row(0.25, 0.50, loudness: -0.7),
        ] + (0..<6).map { row(0.16, 0.08, loudness: 0.4 + Float($0) / 10) }
        let whisper = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: office,
            firstText: "close the door",
            secondText: "close the front door"
        )
        XCTAssertTrue(whisper.isWhisperMode)
        XCTAssertEqual(whisper.assessment.personSteps, 2)
        XCTAssertEqual(whisper.assessment.meanWhisperedLong, 0.51, accuracy: 1e-6)
        XCTAssertEqual(whisper.source, .second)
        XCTAssertEqual(whisper.text, "close the front door")

        // The same colleagues without him.
        let colleagues = WhisperMode.assess(hasWhisperedMark: true, steps: Array(office.dropFirst(2)))
        XCTAssertFalse(colleagues.isActive)

        // He speaks, and somebody beside him whispers a little like him.
        let spoken = [
            row(0.10, 0.60, loudness: 0.5),
            row(0.10, 0.58, loudness: 1.1),
            row(0.68, 0.40, loudness: -1.5),
            row(0.68, 0.42, loudness: -1.0),
        ]
        let ordinary = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: spoken,
            firstText: "spoken softly",
            secondText: "must not lead"
        )
        XCTAssertEqual(ordinary.assessment.personSteps, 2, "steps as like as the last one of the quarter count, too")
        XCTAssertFalse(ordinary.isWhisperMode)
        XCTAssertEqual(ordinary.source, .today)
        XCTAssertEqual(ordinary.reason, .belowMargin)
    }

    func testWhisperModeWordRatioBranches() {
        let rows = [
            row(0.20, 0.48, loudness: -0.2),
            row(0.20, 0.48, loudness: 0.8),
        ]
        // Exact half (3 of 6) -> second leads.
        let exactHalf = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: rows,
            firstText: "one two three four five six",
            secondText: "one two three"
        )
        XCTAssertEqual(exactHalf.source, .second)
        XCTAssertEqual(exactHalf.reason, .secondLed)
        XCTAssertEqual(exactHalf.text, "one two three")

        // Under half (2 of 6) -> Voice 5.1 kept.
        let underHalf = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: rows,
            firstText: "one two three four five six",
            secondText: "one two"
        )
        XCTAssertEqual(underHalf.source, .first)
        XCTAssertEqual(underHalf.reason, .firstKeptShortSecond)
        XCTAssertEqual(underHalf.text, "one two three four five six")

        // Odd count under half (2 of 5: 2*2=4 < 5) -> Voice 5.1 kept.
        let oddUnder = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: rows,
            firstText: "one two three four five",
            secondText: "one two"
        )
        XCTAssertEqual(oddUnder.source, .first)
        XCTAssertEqual(oddUnder.reason, .firstKeptShortSecond)

        // Odd count at/above half (3 of 5: 3*2=6 >= 5) -> second leads.
        let oddOver = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: rows,
            firstText: "one two three four five",
            secondText: "one two three"
        )
        XCTAssertEqual(oddOver.source, .second)
        XCTAssertEqual(oddOver.reason, .secondLed)

        // Nil second text -> Voice 5.1 kept.
        let missing = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: rows,
            firstText: "keep this line",
            secondText: nil
        )
        XCTAssertEqual(missing.source, .first)
        XCTAssertEqual(missing.reason, .firstKeptShortSecond)
    }

    func testOnlyTheOwnersOwnWhisperEntersWhisperMode() {
        // Owner whisper dropped by Voice 5.1, likeness over 0.36 -> second leads.
        let owner = [
            row(0.12, 0.37, loudness: -0.2),
            row(0.12, 0.37, loudness: 0.8),
        ]
        let ok = WhisperMode.decide(hasWhisperedMark: true, steps: owner, firstText: "", secondText: "quiet note")
        XCTAssertTrue(ok.isWhisperMode)
        XCTAssertEqual(ok.source, .second)
        XCTAssertEqual(ok.reason, .secondLedFromSilence)
        XCTAssertEqual(ok.text, "quiet note")

        // A stranger whispers: more like the whispered mark than the spoken one, and
        // like neither. The second one writes nothing, whether Voice 5.1 heard words or not.
        let strangerWhisper = [
            row(0.14, 0.35, loudness: -0.2),
            row(0.14, 0.35, loudness: 0.6),
            row(0.14, 0.35, loudness: 1.0),
        ]
        for first in ["", "their words"] {
            let blocked = WhisperMode.decide(
                hasWhisperedMark: true,
                steps: strangerWhisper,
                firstText: first,
                secondText: "stranger whisper"
            )
            XCTAssertFalse(blocked.isWhisperMode)
            XCTAssertEqual(blocked.source, .today)
            XCTAssertEqual(blocked.reason, .belowMargin)
            XCTAssertEqual(blocked.text, first)
        }

        // Only talking stranger: both low, margin <= 0.07 -> outside whisper mode (today's rules).
        let strangerTalk = [
            row(0.03, 0.02, loudness: -0.3),
            row(0.04, 0.05, loudness: 0.6),
            row(0.02, 0.04, loudness: 0.9),
        ]
        let outside = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: strangerTalk,
            firstText: "",
            secondText: "stranger talk"
        )
        XCTAssertFalse(outside.isWhisperMode)
        XCTAssertEqual(outside.source, .today)
        XCTAssertEqual(outside.reason, .belowMargin)

        // Both empty (ignoring punctuation-only tokens).
        let bothEmpty = WhisperMode.decide(hasWhisperedMark: true, steps: owner, firstText: "  ", secondText: "...")
        XCTAssertTrue(bothEmpty.isWhisperMode)
        XCTAssertEqual(bothEmpty.source, .empty)
        XCTAssertEqual(bothEmpty.reason, .bothEmpty)
    }

    /// The limits were measured with a quarter of ALL steps, the pauses in it.
    func testPausesCountForTheQuarter() {
        let silence = Array(repeating: row(0, 0, loudness: -2, voiced: false), count: 4)
        let rows = silence + [
            row(0.10, 0.20, loudness: 0.2), row(0.10, 0.20, loudness: 0.3),
            row(0.20, 0.40, loudness: 0.8), row(0.20, 0.42, loudness: 0.9),
        ]
        let assessment = WhisperMode.assess(hasWhisperedMark: true, steps: rows)
        XCTAssertEqual(assessment.personSteps, 2)
        XCTAssertEqual(assessment.margin, 0.21, accuracy: 1e-6)
        XCTAssertTrue(assessment.isActive)
        XCTAssertEqual(WhisperMode.assess(hasWhisperedMark: true, steps: Array(rows.dropFirst(4))).personSteps, 1)

        // A loud step without a voice in it is like nobody and tells nothing.
        let withClick = WhisperMode.assess(
            hasWhisperedMark: true, steps: [row(0, 0, loudness: 3, voiced: false)] + rows.dropFirst()
        )
        XCTAssertEqual(withClick, assessment)
    }

    func testVeryShortTakesUnderOneSecond() {
        // 0 steps -> noVoicedSteps.
        let d0 = WhisperMode.decide(hasWhisperedMark: true, steps: [], firstText: "ok", secondText: "okay")
        XCTAssertFalse(d0.isWhisperMode)
        XCTAssertEqual(d0.reason, .noVoicedSteps)

        // Unvoiced-only 0.40 s (5 steps) -> noVoicedSteps.
        let unvoiced = Array(repeating: row(0.10, 0.50, loudness: -1.0, voiced: false), count: 5)
        let dUnv = WhisperMode.decide(hasWhisperedMark: true, steps: unvoiced, firstText: "", secondText: "noise")
        XCTAssertFalse(dUnv.isWhisperMode)
        XCTAssertEqual(dUnv.reason, .noVoicedSteps)

        // Single voiced 80 ms step (0.08 s): a quarter of it is still one step.
        let oneStep = [row(0.15, 0.40, loudness: 0.0)]
        let dOne = WhisperMode.decide(hasWhisperedMark: true, steps: oneStep, firstText: "yes", secondText: "yes")
        XCTAssertTrue(dOne.isWhisperMode)
        XCTAssertEqual(dOne.assessment.personSteps, 1)
        XCTAssertEqual(dOne.source, .second)

        // 0.64 s clip (8 steps, 6 voiced) with empty Voice 5.1 and strong owner whisper.
        let short8 = [
            row(0.0, 0.0, loudness: -2.0, voiced: false),
            row(0.18, 0.40, loudness: -0.5),
            row(0.18, 0.42, loudness: -0.1),
            row(0.18, 0.44, loudness: 0.2),
            row(0.18, 0.46, loudness: 0.5),
            row(0.18, 0.45, loudness: 0.7),
            row(0.18, 0.47, loudness: 0.9),
            row(0.0, 0.0, loudness: -2.0, voiced: false),
        ]
        let dShort = WhisperMode.decide(hasWhisperedMark: true, steps: short8, firstText: "", secondText: "done")
        XCTAssertTrue(dShort.isWhisperMode)
        XCTAssertEqual(dShort.assessment.voicedSteps, 6)
        XCTAssertEqual(dShort.assessment.personSteps, 2)
        XCTAssertEqual(dShort.source, .second)
        XCTAssertEqual(dShort.reason, .secondLedFromSilence)
    }

    func testLeaderSelectionAndFDDTStepBuilder() {
        XCTAssertEqual(
            WhisperMode.leader(for: .english, hasEnglishScribe: true, hasRussianTaughtEar: true, hasRussianEar: true),
            .englishScribe
        )
        XCTAssertNil(
            WhisperMode.leader(for: .english, hasEnglishScribe: false, hasRussianTaughtEar: true, hasRussianEar: true)
        )
        XCTAssertEqual(
            WhisperMode.leader(for: .russian, hasEnglishScribe: true, hasRussianTaughtEar: true, hasRussianEar: true),
            .russianTaughtEar
        )
        XCTAssertEqual(
            WhisperMode.leader(for: .russian, hasEnglishScribe: true, hasRussianTaughtEar: false, hasRussianEar: true),
            .russianEar
        )
        XCTAssertNil(
            WhisperMode.leader(for: .russian, hasEnglishScribe: true, hasRussianTaughtEar: false, hasRussianEar: false)
        )

        // FDDT + rawLong -> WhisperMode.Step mapping.
        let fddt: [Float] = [
            0.30, 0.35, -0.5, 1.0,
            0.32, 0.38, 0.6, 1.0,
            0.0, 0.0, -2.0, 0.0,
        ]
        let rawLong: [Float] = [
            0.20, 0.50,
            0.22, 0.53,
            0.0, 0.0,
        ]
        let built = WhisperMode.steps(fromFDDT: fddt, rawLongSimilarities: rawLong, prototypeCount: 2, spokenIndex: 0, whisperedIndex: 1)
        XCTAssertEqual(built.count, 3)
        XCTAssertTrue(built[0].isVoiced)
        XCTAssertFalse(built[2].isVoiced)
        let assessment = WhisperMode.assess(hasWhisperedMark: true, steps: built)
        XCTAssertTrue(assessment.isActive)
        XCTAssertEqual(assessment.voicedSteps, 2)
        XCTAssertEqual(assessment.personSteps, 1)
        XCTAssertEqual(assessment.meanSpokenLong, 0.22, accuracy: 1e-6)
        XCTAssertEqual(assessment.meanWhisperedLong, 0.53, accuracy: 1e-6)
    }

    func testWhisperModeMatchesSharedConformanceFixtures() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let fixtureURL = root.appending(path: "core/conformance/fixtures/whisper-mode.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("whisper-mode.json not present at \(fixtureURL.path)")
        }

        struct FixtureFile: Decodable {
            struct DecisionCase: Decodable {
                let name: String
                let hasWhisperedMark: Bool
                let steps: [WhisperMode.Step]
                let firstText: String
                let secondText: String?
                let expectedIsWhisperMode: Bool
                let expectedSource: WhisperMode.Source
                let expectedReason: WhisperMode.Reason
                let expectedText: String
                let expectedMargin: Double
                let expectedMeanWhisperedLong: Double
                let expectedPersonSteps: Int
            }
            struct LeaderCase: Decodable {
                let name: String
                let language: SecondEar.Language
                let hasEnglishScribe: Bool
                let hasRussianTaughtEar: Bool
                let hasRussianEar: Bool
                let expectedLeader: WhisperMode.Leader?
            }
            let decisionCases: [DecisionCase]
            let leaderCases: [LeaderCase]
        }

        let fixtures = try JSONDecoder().decode(FixtureFile.self, from: Data(contentsOf: fixtureURL))
        XCTAssertEqual(fixtures.decisionCases.count, 20)
        XCTAssertEqual(fixtures.leaderCases.count, 5)

        for dc in fixtures.decisionCases {
            let got = WhisperMode.decide(
                hasWhisperedMark: dc.hasWhisperedMark,
                steps: dc.steps,
                firstText: dc.firstText,
                secondText: dc.secondText
            )
            XCTAssertEqual(got.isWhisperMode, dc.expectedIsWhisperMode, dc.name)
            XCTAssertEqual(got.source, dc.expectedSource, dc.name)
            XCTAssertEqual(got.reason, dc.expectedReason, dc.name)
            XCTAssertEqual(got.text, dc.expectedText, dc.name)
            XCTAssertEqual(got.assessment.margin, dc.expectedMargin, accuracy: 1e-6, dc.name)
            XCTAssertEqual(got.assessment.meanWhisperedLong, dc.expectedMeanWhisperedLong, accuracy: 1e-6, dc.name)
            XCTAssertEqual(got.assessment.personSteps, dc.expectedPersonSteps, dc.name)
        }

        for lc in fixtures.leaderCases {
            let got = WhisperMode.leader(
                for: lc.language,
                hasEnglishScribe: lc.hasEnglishScribe,
                hasRussianTaughtEar: lc.hasRussianTaughtEar,
                hasRussianEar: lc.hasRussianEar
            )
            XCTAssertEqual(got, lc.expectedLeader, lc.name)
        }
    }

    /// The quarter most like the person is like neither of their marks. One of the two is enough,
    /// and without a voice nobody can be told apart.
    func testAWhisperLikeNeitherMarkIsNobodysInParticular() {
        func steps(_ spoken: Float, _ whispered: Float, isVoiced: Bool = true) -> [WhisperMode.Step] {
            (0..<40).map {
                // Three quarters are neighbours. They say nothing.
                $0 % 4 == 0
                    ? .init(spokenLong: spoken, whisperedLong: whispered, loudness: 0, isVoiced: isVoiced)
                    : .init(spokenLong: 0.02, whisperedLong: 0.04, loudness: 0, isVoiced: isVoiced)
            }
        }
        for (spoken, whispered, isUnlike) in [
            (0.1, 0.29, true), (0.29, 0.1, true), (0.1, 0.31, false), (0.31, 0.1, false), (0.05, 0.08, true),
        ] as [(Float, Float, Bool)] {
            XCTAssertEqual(WhisperMode.isUnlikeThePerson(steps(spoken, whispered)), isUnlike, "\(spoken) \(whispered)")
        }
        XCTAssertFalse(WhisperMode.isUnlikeThePerson(steps(0.1, 0.1, isVoiced: false)))
        XCTAssertFalse(WhisperMode.isUnlikeThePerson([]))
    }

    /// Behind the door the whispered mark counts as much as the spoken one. Spoken aloud it
    /// isn't asked at all, and nothing that is kept on disk changes.
    func testInAWhisperTheWhisperedMarkCountsAsMuchAsTheSpokenOne() {
        func mark(_ slot: VoiceLockPrototypeSlot) -> VoiceLockPrototype {
            VoiceLockPrototype(
                slot: slot, embedding: [1, 0], voicedSeconds: 12, rmsDBFS: -30, immutable: false, updatedAt: .distantPast
            )
        }
        let taught = [mark(.anchorClean), mark(.altStyle), mark(.whispered)]
        XCTAssertEqual(taught.map(\.handicap), [0, 0, 0.15])
        let whispered = WhisperMode.marks(taught, isActive: true)
        XCTAssertEqual(whispered.map(\.slot), taught.map(\.slot))
        XCTAssertEqual(whispered.map(\.handicap), [0, 0, 0])
        XCTAssertEqual(WhisperMode.marks(taught, isActive: false), Array(taught[..<2]))
        XCTAssertEqual(WhisperMode.marks([mark(.whispered)], isActive: false), [])
    }
}
