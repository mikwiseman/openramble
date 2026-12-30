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
