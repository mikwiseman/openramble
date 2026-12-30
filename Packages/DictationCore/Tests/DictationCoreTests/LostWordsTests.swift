import Foundation
import XCTest
@testable import DictationCore

/// Pure table tests and controller integration tests for `LostWords`
/// (`DictationController.findsLostWords`, off by default).
/// Every sentence here is invented, in English and Russian.
@MainActor
final class LostWordsTests: XCTestCase {

    // MARK: - Synthetic signal helpers

    /// Builds timed words spaced at `step` seconds starting at `start`.
    nonisolated private static func say(
        _ text: String,
        from start: Double = 0,
        step: Double = 0.35,
        wordLength: Double = 0.28,
        confidence: Double = 0.9
    ) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { index, token in
            let begin = start + Double(index) * step
            return ASRResult.Word(
                text: String(token),
                start: begin,
                end: begin + wordLength,
                confidence: confidence
            )
        }
    }

    /// 20 ms loudness frames (`LoudnessEnvelope.frame`) for `seconds` with
    /// speech-like syllabic modulation inside `active` ranges and `floor` elsewhere.
    nonisolated private static func speechLoudness(
        seconds: Double,
        active: [Range<Double>],
        level: Float = 0.05,
        floor: Float = 0.0004
    ) -> [Float] {
        let count = Int((seconds / LostWords.loudnessStep).rounded())
        return (0..<count).map { frame in
            let time = (Double(frame) + 0.5) * LostWords.loudnessStep
            guard active.contains(where: { $0.contains(time) }) else { return floor }
            // ~4 Hz syllabic modulation: peaks at level, dips to 0.25 * level.
            let phase = sin(2.0 * .pi * 4.0 * time)
            return Float(Double(level) * (0.625 + 0.375 * phase))
        }
    }

    /// 20 ms loudness frames for steady background music (flat envelope, low modulation).
    nonisolated private static func musicLoudness(
        seconds: Double,
        active: [Range<Double>],
        level: Float = 0.04,
        floor: Float = 0.0004
    ) -> [Float] {
        let count = Int((seconds / LostWords.loudnessStep).rounded())
        return (0..<count).map { frame in
            let time = (Double(frame) + 0.5) * LostWords.loudnessStep
            guard active.contains(where: { $0.contains(time) }) else { return floor }
            let ripple = Float(0.03 * sin(2.0 * .pi * 2.0 * time))
            return level * (1 + ripple)
        }
    }

    /// 20 ms loudness frames for staccato laughter ("ha ... ha ... ha"):
    /// brief 120 ms bursts separated by 220 ms drops.
    nonisolated private static func laughterLoudness(
        seconds: Double,
        active: [Range<Double>],
        level: Float = 0.07,
        floor: Float = 0.0004
    ) -> [Float] {
        let count = Int((seconds / LostWords.loudnessStep).rounded())
        return (0..<count).map { frame in
            let time = (Double(frame) + 0.5) * LostWords.loudnessStep
            guard active.contains(where: { $0.contains(time) }) else { return floor }
            let cycle = time.truncatingRemainder(dividingBy: 0.34)
            return cycle < 0.10 ? level : floor
        }
    }

    /// 80 ms FDDT marks `[sim_short, sim_long, rel_energy, voiced]` over `seconds`.
    nonisolated private static func marks(
        seconds: Double,
        segments: [(range: Range<Double>, short: Float, long: Float, energy: Float, voiced: Float)],
        defaultEnergy: Float = -3.0
    ) -> [Float] {
        let count = Int((seconds / LostWords.markStep).rounded())
        var rows: [Float] = []
        rows.reserveCapacity(count * 4)
        for index in 0..<count {
            let time = (Double(index) + 0.5) * LostWords.markStep
            if let hit = segments.first(where: { $0.range.contains(time) }) {
                rows.append(contentsOf: [hit.short, hit.long, hit.energy, hit.voiced])
            } else {
                rows.append(contentsOf: [0, 0, defaultEnergy, 0])
            }
        }
        return rows
    }

    /// Generates 16 kHz audio containing a modulated 220 Hz tone in `active` ranges
    /// so `LoudnessEnvelope` (100 Hz high-pass) produces realistic non-zero RMS.
    nonisolated private static func speechAudio(
        seconds: Double,
        active: [Range<Double>],
        amplitude: Float = 0.12
    ) -> [Float] {
        let count = Int((seconds * Double(LostWords.sampleRate)).rounded())
        return (0..<count).map { index in
            let t = Double(index) / Double(LostWords.sampleRate)
            guard active.contains(where: { $0.contains(t) }) else { return 0 }
            let envelope = 0.6 + 0.4 * sin(2.0 * .pi * 4.0 * t)
            return Float(Double(amplitude) * envelope * sin(2.0 * .pi * 220.0 * t))
        }
    }

    // MARK: - Table test: 10 required scenarios

    func testTableScenarios() {
        struct Case {
            let name: String
            let input: LostWords.Input
            let expectsStretch: Bool
            let expectedRange: Range<Double>?
            let expectsOtherVoice: Bool?
        }

        // 1. Silence (3 s take, nothing written, silent loudness, unvoiced marks).
        let silence = Case(
            name: "silence",
            input: LostWords.Input(
                words: [],
                duration: 3.0,
                loudness: Self.speechLoudness(seconds: 3.0, active: []),
                voiceMarks: Self.marks(seconds: 3.0, segments: []),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 2. Breath (3 s take, soft unvoiced breath 0.5..2.0 s, voiced == 0).
        let breath = Case(
            name: "breath",
            input: LostWords.Input(
                words: [],
                duration: 3.0,
                loudness: Self.musicLoudness(seconds: 3.0, active: [0.5..<2.0], level: 0.008),
                voiceMarks: Self.marks(seconds: 3.0, segments: [
                    (0.5..<2.0, short: 0.05, long: 0.05, energy: -1.5, voiced: 0),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 3. Laughter (3 s take, choppy bursts 0.4..2.4 s with low owner likeness and unvoiced gaps).
        let laughterSegments: [(Range<Double>, Float, Float, Float, Float)] = [
            (0.40..<0.56, 0.08, 0.09, -0.3, 1),
            (0.80..<0.96, 0.06, 0.08, -0.2, 1),
            (1.20..<1.36, 0.07, 0.08, -0.3, 1),
            (1.60..<1.76, 0.09, 0.09, -0.2, 1),
            (2.00..<2.16, 0.05, 0.07, -0.3, 1),
        ]
        let laughter = Case(
            name: "laughter",
            input: LostWords.Input(
                words: [],
                duration: 3.0,
                loudness: Self.laughterLoudness(seconds: 3.0, active: [0.4..<2.4]),
                voiceMarks: Self.marks(seconds: 3.0, segments: laughterSegments),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 4a. Instrumental music (steady loudness, unvoiced).
        let instrumentalMusic = Case(
            name: "music (instrumental)",
            input: LostWords.Input(
                words: [],
                duration: 4.0,
                loudness: Self.musicLoudness(seconds: 4.0, active: [0.0..<4.0], level: 0.045),
                voiceMarks: Self.marks(seconds: 4.0, segments: [
                    (0.0..<4.0, short: 0.02, long: 0.02, energy: -0.4, voiced: 0),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 4b. Vocal music / café song (steady loudness, voiced but singer is not the owner).
        let vocalMusic = Case(
            name: "music (vocal)",
            input: LostWords.Input(
                words: [],
                duration: 4.0,
                loudness: Self.musicLoudness(seconds: 4.0, active: [0.0..<4.0], level: 0.045),
                voiceMarks: Self.marks(seconds: 4.0, segments: [
                    (0.0..<4.0, short: 0.04, long: 0.06, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 4c. Music when Voice Lock is off (unlocked, no voice marks -> flat steady loudness rejected).
        let unlockedMusic = Case(
            name: "music (unlocked)",
            input: LostWords.Input(
                words: [],
                duration: 4.0,
                loudness: Self.musicLoudness(seconds: 4.0, active: [0.0..<4.0], level: 0.045),
                lockJudgement: .unlocked
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 5. A stranger alone (voiced speech 0.5..3.0 s, low owner likeness in both recorded and cleaned).
        let strangerAlone = Case(
            name: "a stranger alone",
            input: LostWords.Input(
                words: [],
                duration: 3.5,
                loudness: Self.speechLoudness(seconds: 3.5, active: [0.5..<3.0], level: 0.06),
                voiceMarks: Self.marks(seconds: 3.5, segments: [
                    (0.5..<3.0, short: 0.06, long: 0.08, energy: -0.4, voiced: 1),
                ]),
                cleanedVoiceMarks: Self.marks(seconds: 3.5, segments: [
                    (0.5..<3.0, short: 0.04, long: 0.07, energy: -0.5, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 6. The owner quiet (low loudness 0.006, voiced owner likeness 0.26, whole clause missing).
        let ownerQuiet = Case(
            name: "the owner quiet",
            input: LostWords.Input(
                words: Self.say("we will meet", from: 0.1) + Self.say("near the park", from: 3.2),
                duration: 4.5,
                loudness: Self.speechLoudness(seconds: 4.5, active: [0.1..<1.1, 1.3..<2.9, 3.2..<4.2], level: 0.006),
                voiceMarks: Self.marks(seconds: 4.5, segments: [
                    (0.1..<1.1, short: 0.50, long: 0.52, energy: -0.8, voiced: 1),
                    (1.3..<2.9, short: 0.24, long: 0.28, energy: -1.4, voiced: 1),
                    (3.2..<4.2, short: 0.50, long: 0.52, energy: -0.8, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: true,
            expectedRange: 1.3..<2.9,
            expectsOtherVoice: false
        )

        // 7. Both at once (owner + stranger overlapping in a loud cafe; recorded dips low on stranger
        //    steps, half-cleaned mix proves owner spoke).
        let bothRecorded: [(Range<Double>, Float, Float, Float, Float)] = [
            (0.2..<1.0, short: 0.05, long: 0.14, energy: 0.2, voiced: 1),
            (1.0..<1.8, short: 0.28, long: 0.20, energy: 0.1, voiced: 1),
            (1.8..<2.6, short: 0.08, long: 0.15, energy: 0.2, voiced: 1),
            (2.6..<3.2, short: 0.24, long: 0.19, energy: 0.1, voiced: 1),
        ]
        let bothAtOnce = Case(
            name: "both at once",
            input: LostWords.Input(
                words: [],
                duration: 3.5,
                loudness: Self.musicLoudness(seconds: 3.5, active: [0.2..<3.2], level: 0.08),
                voiceMarks: Self.marks(seconds: 3.5, segments: bothRecorded),
                cleanedVoiceMarks: Self.marks(seconds: 3.5, segments: [
                    (0.2..<3.2, short: 0.16, long: 0.22, energy: -0.3, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: true,
            expectedRange: 0.2..<3.2,
            expectsOtherVoice: true
        )

        // 8. A pause to think (2.5 s quiet gap between two clauses; unvoiced during pause).
        let pauseToThink = Case(
            name: "a pause to think",
            input: LostWords.Input(
                words: Self.say("мы можем поехать", from: 0.1) + Self.say("завтра утром", from: 3.8),
                duration: 4.8,
                loudness: Self.speechLoudness(seconds: 4.8, active: [0.1..<1.2, 3.8..<4.6], level: 0.05, floor: 0.0005),
                voiceMarks: Self.marks(seconds: 4.8, segments: [
                    (0.1..<1.2, short: 0.62, long: 0.64, energy: -0.4, voiced: 1),
                    (3.8..<4.6, short: 0.60, long: 0.63, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 9a. Take of one word (already written -> nothing lost).
        let oneWordWritten = Case(
            name: "takes of one word (written)",
            input: LostWords.Input(
                words: Self.say("Готово.", from: 0.2, step: 0.5, wordLength: 0.45),
                duration: 1.2,
                loudness: Self.speechLoudness(seconds: 1.2, active: [0.2..<0.65], level: 0.05),
                voiceMarks: Self.marks(seconds: 1.2, segments: [
                    (0.2..<0.65, short: 0.65, long: 0.66, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 9b. Take of one word (short 0.6 s missed < 0.8 s -> below threshold, not read again).
        let oneShortWordMissed = Case(
            name: "takes of one word (too short)",
            input: LostWords.Input(
                words: [],
                duration: 0.9,
                loudness: Self.speechLoudness(seconds: 0.9, active: [0.15..<0.75], level: 0.05),
                voiceMarks: Self.marks(seconds: 0.9, segments: [
                    (0.15..<0.75, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: false,
            expectedRange: nil,
            expectsOtherVoice: nil
        )

        // 9c. Take of one long word missed (0.9 s >= 0.8 s -> found).
        let oneLongWordMissed = Case(
            name: "takes of one word (missed >= 0.8 s)",
            input: LostWords.Input(
                words: [],
                duration: 1.2,
                loudness: Self.speechLoudness(seconds: 1.2, active: [0.1..<1.0], level: 0.04),
                voiceMarks: Self.marks(seconds: 1.2, segments: [
                    (0.1..<1.0, short: 0.45, long: 0.48, energy: -0.5, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: true,
            expectedRange: 0.1..<1.0,
            expectsOtherVoice: false
        )

        // 10. Take of 60 s with one missing clause in the middle (27.5..30.5 s).
        var words60: [ASRResult.Word] = []
        var t = 0.2
        while t < 26.8 {
            words60.append(.init(text: "word", start: t, end: t + 0.35, confidence: 0.9))
            t += 0.5
        }
        t = 31.2
        while t < 59.5 {
            words60.append(.init(text: "word", start: t, end: t + 0.35, confidence: 0.9))
            t += 0.5
        }
        let take60 = Case(
            name: "takes of 60 s",
            input: LostWords.Input(
                words: words60,
                duration: 60.0,
                loudness: Self.speechLoudness(seconds: 60.0, active: [0.2..<27.0, 27.5..<30.5, 31.2..<59.8], level: 0.05),
                voiceMarks: Self.marks(seconds: 60.0, segments: [
                    (0.2..<27.0, short: 0.58, long: 0.60, energy: -0.4, voiced: 1),
                    (27.5..<30.5, short: 0.35, long: 0.38, energy: -0.7, voiced: 1),
                    (31.2..<59.8, short: 0.58, long: 0.60, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: .lockedOwnerAllowed
            ),
            expectsStretch: true,
            expectedRange: 27.5..<30.5,
            expectsOtherVoice: false
        )

        let cases = [
            silence, breath, laughter, instrumentalMusic, vocalMusic, unlockedMusic,
            strangerAlone, ownerQuiet, bothAtOnce, pauseToThink,
            oneWordWritten, oneShortWordMissed, oneLongWordMissed, take60,
        ]

        for entry in cases {
            let found = LostWords.find(entry.input)
            if entry.expectsStretch {
                XCTAssertEqual(found.count, 1, "[\(entry.name)] expected 1 stretch, got \(found)")
                if let stretch = found.first, let expected = entry.expectedRange {
                    XCTAssertEqual(stretch.time.lowerBound, expected.lowerBound, accuracy: 0.10, "[\(entry.name)] start")
                    XCTAssertEqual(stretch.time.upperBound, expected.upperBound, accuracy: 0.10, "[\(entry.name)] end")
                    // Half a second of sound at both sides, clamped to [0, duration].
                    let expectedReadStart = max(0, stretch.time.lowerBound - 0.5)
                    let expectedReadEnd = min(entry.input.duration, stretch.time.upperBound + 0.5)
                    XCTAssertEqual(stretch.readTime.lowerBound, expectedReadStart, accuracy: 0.001, "[\(entry.name)] read start")
                    XCTAssertEqual(stretch.readTime.upperBound, expectedReadEnd, accuracy: 0.001, "[\(entry.name)] read end")
                    if let other = entry.expectsOtherVoice {
                        XCTAssertEqual(stretch.hasOtherVoice, other, "[\(entry.name)] hasOtherVoice")
                    }
                }
            } else {
                XCTAssertTrue(found.isEmpty, "[\(entry.name)] expected no stretch, got \(found)")
            }
        }
    }

    // MARK: - Threshold, padding, 60 s cap, and single extra reading limit

    func testExactZeroPointEightSecondThresholdAndPadding() {
        // 0.76 s uncovered owner speech -> below 0.8 s, ignored.
        let shortInput = LostWords.Input(
            words: Self.say("start", from: 0.0, step: 0.4, wordLength: 0.99)
                + Self.say("end", from: 1.76, step: 0.4, wordLength: 0.4),
            duration: 2.5,
            loudness: Self.speechLoudness(seconds: 2.5, active: [0.0..<2.2], level: 0.05),
            voiceMarks: Self.marks(seconds: 2.5, segments: [
                (0.0..<2.2, short: 0.5, long: 0.5, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        XCTAssertTrue(LostWords.find(shortInput).isEmpty)

        // Exact 0.80 s uncovered owner speech (2.1..<2.9, tricky IEEE-754 subtraction).
        let exactInput = LostWords.Input(
            words: [.init(text: "before", start: 0.5, end: 2.1, confidence: 0.9),
                    .init(text: "after", start: 2.9, end: 3.5, confidence: 0.9)],
            duration: 4.0,
            loudness: Self.speechLoudness(seconds: 4.0, active: [0.5..<3.5], level: 0.05),
            voiceMarks: Self.marks(seconds: 4.0, segments: [
                (0.5..<3.5, short: 0.5, long: 0.5, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        let exact = LostWords.find(exactInput)
        XCTAssertEqual(exact.count, 1)
        XCTAssertEqual(exact[0].time.lowerBound, 2.1, accuracy: 0.01)
        XCTAssertEqual(exact[0].time.upperBound, 2.9, accuracy: 0.01)
        XCTAssertEqual(exact[0].readTime.lowerBound, 1.6, accuracy: 0.01)
        XCTAssertEqual(exact[0].readTime.upperBound, 3.4, accuracy: 0.01)
    }

    func testSixtySecondTakeSelectsAtMostOneStretchAndCapsReadAtThirtySeconds() {
        // Two missing stretches in one 60 s take -> select() picks at most ONE (the longer one).
        var words: [ASRResult.Word] = []
        for sec in stride(from: 0.2, to: 10.0, by: 0.5) {
            words.append(.init(text: "word", start: sec, end: sec + 0.35, confidence: 0.9))
        }
        for sec in stride(from: 12.0, to: 35.0, by: 0.5) {
            words.append(.init(text: "word", start: sec, end: sec + 0.35, confidence: 0.9))
        }
        for sec in stride(from: 39.5, to: 59.5, by: 0.5) {
            words.append(.init(text: "word", start: sec, end: sec + 0.35, confidence: 0.9))
        }
        let multiGap = LostWords.Input(
            words: words,
            duration: 60.0,
            loudness: Self.speechLoudness(seconds: 60.0, active: [0.0..<60.0], level: 0.05),
            voiceMarks: Self.marks(seconds: 60.0, segments: [
                (0.0..<60.0, short: 0.45, long: 0.48, energy: -0.5, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        XCTAssertEqual(LostWords.find(multiGap).count, 2)
        let chosen = LostWords.select(multiGap)
        XCTAssertNotNil(chosen)
        XCTAssertEqual(chosen?.time.lowerBound ?? 0, 35.0, accuracy: 0.25)
        XCTAssertEqual(chosen?.time.upperBound ?? 0, 39.5, accuracy: 0.25)

        // Completely empty 60 s take -> single selected stretch capped at <= 30 s.
        let empty60 = LostWords.Input(
            words: [],
            duration: 60.0,
            loudness: Self.speechLoudness(seconds: 60.0, active: [0.0..<60.0], level: 0.05),
            voiceMarks: Self.marks(seconds: 60.0, segments: [
                (0.0..<60.0, short: 0.40, long: 0.45, energy: -0.5, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        let selectedEmpty60 = LostWords.select(empty60)
        XCTAssertNotNil(selectedEmpty60)
        XCTAssertLessThanOrEqual(selectedEmpty60?.readSamples.count ?? .max, SecondEarSource.longestTake)
    }

    // MARK: - First 10 words after a change of language (EN <-> RU)

    func testFirstTenWordsAfterLanguageChangeEnglishToRussianAndBack() {
        // 1. Mid-take English -> Russian: first 10 Russian words (2.0..5.6 s) are missing.
        let enBefore = Self.say("We checked the report", from: 0.1, step: 0.42, wordLength: 0.34)
        let ruAfter = Self.say("чтобы успеть до вечера", from: 5.7, step: 0.42, wordLength: 0.34)
        let enToRu = LostWords.Input(
            words: enBefore + ruAfter,
            duration: 7.5,
            loudness: Self.speechLoudness(seconds: 7.5, active: [0.1..<7.3], level: 0.05),
            voiceMarks: Self.marks(seconds: 7.5, segments: [
                (0.1..<7.3, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        let enToRuStretch = LostWords.select(enToRu)
        XCTAssertNotNil(enToRuStretch)
        XCTAssertEqual(enToRuStretch?.cause, .afterLanguageChange(from: .english, to: .russian))
        XCTAssertEqual(enToRuStretch?.language, .russian)

        let tenMissingRu = "а потом мы сразу открыли новый список задач для команды"
        XCTAssertEqual(tenMissingRu.split(separator: " ").count, 10)
        // Reader receives 0.5 s pad on both sides and echoes boundary words.
        let ruUntimed = "report \(tenMissingRu) чтобы успеть"
        let ruJoined = LostWords.join(.untimed(ruUntimed), for: enToRuStretch!, into: enBefore + ruAfter)
        XCTAssertTrue(ruJoined.didChange)
        XCTAssertEqual(ruJoined.insertedWords.count, 10)
        XCTAssertEqual(
            ruJoined.text,
            "We checked the report а потом мы сразу открыли новый список задач для команды чтобы успеть до вечера"
        )

        // 2. Mid-take Russian -> English: first 10 English words (2.0..5.6 s) are missing.
        let ruBefore = Self.say("Мы открыли документ", from: 0.1, step: 0.55, wordLength: 0.42)
        let enAfter = Self.say("before the evening train", from: 5.7, step: 0.42, wordLength: 0.34)
        let ruToEn = LostWords.Input(
            words: ruBefore + enAfter,
            duration: 7.5,
            loudness: Self.speechLoudness(seconds: 7.5, active: [0.1..<7.3], level: 0.05),
            voiceMarks: Self.marks(seconds: 7.5, segments: [
                (0.1..<7.3, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )
        let ruToEnStretch = LostWords.select(ruToEn)
        XCTAssertNotNil(ruToEnStretch)
        XCTAssertEqual(ruToEnStretch?.cause, .afterLanguageChange(from: .russian, to: .english))
        XCTAssertEqual(ruToEnStretch?.language, .english)

        let tenMissingEn = "and then we packed our small green bags very quickly"
        XCTAssertEqual(tenMissingEn.split(separator: " ").count, 10)
        let enJoined = LostWords.join(
            .untimed("документ \(tenMissingEn) before the"),
            for: ruToEnStretch!,
            into: ruBefore + enAfter
        )
        XCTAssertTrue(enJoined.didChange)
        XCTAssertEqual(enJoined.insertedWords.count, 10)
        XCTAssertEqual(
            enJoined.text,
            "Мы открыли документ and then we packed our small green bags very quickly before the evening train"
        )

        // 3. Take-to-take switch: previous take was English, current take starts with missing
        //    first 10 Russian words (0.1..3.8 s) before remaining Russian words (3.9..5.5 s).
        let ruTail = Self.say("и закрыли окно", from: 3.9, step: 0.45, wordLength: 0.35)
        let crossTakeEnToRu = LostWords.Input(
            words: ruTail,
            duration: 5.6,
            loudness: Self.speechLoudness(seconds: 5.6, active: [0.1..<5.4], level: 0.05),
            voiceMarks: Self.marks(seconds: 5.6, segments: [
                (0.1..<5.4, short: 0.50, long: 0.52, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed,
            previousLanguage: .english
        )
        let crossStretch = LostWords.select(crossTakeEnToRu)
        XCTAssertEqual(crossStretch?.cause, .afterLanguageChange(from: .english, to: .russian))
        XCTAssertEqual(crossStretch?.language, .russian)

        // 4. Take-to-take switch back: previous take was Russian, current take starts with missing
        //    first 10 English words before remaining English words.
        let enTail = Self.say("and closed the gate", from: 3.9, step: 0.40, wordLength: 0.30)
        let crossTakeRuToEn = LostWords.Input(
            words: enTail,
            duration: 5.6,
            loudness: Self.speechLoudness(seconds: 5.6, active: [0.1..<5.4], level: 0.05),
            voiceMarks: Self.marks(seconds: 5.6, segments: [
                (0.1..<5.4, short: 0.50, long: 0.52, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed,
            previousLanguage: .russian
        )
        let crossBack = LostWords.select(crossTakeRuToEn)
        XCTAssertEqual(crossBack?.cause, .afterLanguageChange(from: .russian, to: .english))
        XCTAssertEqual(crossBack?.language, .english)
    }

    // MARK: - RefusedSound, join dedup, numbers & codes left alone

    func testNeverRecoversRefusedSoundOrStrangerLockedTake() {
        let refusedRange = (1 * 16_000)..<(4 * 16_000)
        let refused = RefusedSound([refusedRange])

        // Gap completely inside RefusedSound -> never detected.
        let blocked = LostWords.Input(
            words: Self.say("hello", from: 0.1, step: 0.5, wordLength: 0.4)
                + Self.say("goodbye", from: 4.2, step: 0.5, wordLength: 0.4),
            duration: 5.0,
            loudness: Self.speechLoudness(seconds: 5.0, active: [0.1..<4.8], level: 0.05),
            voiceMarks: Self.marks(seconds: 5.0, segments: [
                (0.1..<4.8, short: 0.55, long: 0.55, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed,
            refused: refused
        )
        XCTAssertTrue(LostWords.find(blocked).isEmpty)

        // Lock judgement .strangerOnly or .unavailable -> never detected.
        for judgement in [LostWords.LockJudgement.strangerOnly, .unavailable] {
            let input = LostWords.Input(
                words: [],
                duration: 3.0,
                loudness: Self.speechLoudness(seconds: 3.0, active: [0.1..<2.8], level: 0.05),
                voiceMarks: Self.marks(seconds: 3.0, segments: [
                    (0.1..<2.8, short: 0.6, long: 0.6, energy: -0.4, voiced: 1),
                ]),
                lockJudgement: judgement
            )
            XCTAssertTrue(LostWords.find(input).isEmpty)
        }

        // Untimed reader disallowed if readSamples overlaps RefusedSound.
        let gapStretch = LostWords.Stretch(
            time: 4.2..<5.4,
            readTime: 3.7..<5.9,
            readSamples: Int(3.7 * 16_000)..<Int(5.9 * 16_000),
            language: .english,
            cause: .missingSpeech,
            hasOtherVoice: false,
            ownerScore: 0.5
        )
        let untimedOnly = LostWords.AvailableReaders(
            hasRussianTaughtHelper: false,
            hasEnglishTaughtHelper: true,
            helperLanguages: [.english],
            hasCleanedVoice51: false
        )
        XCTAssertNil(
            LostWords.chooseReader(
                for: gapStretch,
                lockJudgement: .lockedOwnerAllowed,
                refused: refused,
                available: untimedOnly
            )
        )
        // Untimed join also refuses to insert when readSamples overlaps RefusedSound.
        let rejectedUntimed = LostWords.join(.untimed("secret phrase"), for: gapStretch, into: [], refused: refused)
        XCTAssertFalse(rejectedUntimed.didChange)
        XCTAssertTrue(rejectedUntimed.words.isEmpty)

        // Timed join drops any word whose midpoint lies in RefusedSound.
        let mixedTimed: [ASRResult.Word] = [
            .init(text: "stranger", start: 3.75, end: 3.95, confidence: 0.9),
            .init(text: "owner", start: 4.30, end: 4.70, confidence: 0.9),
            .init(text: "words", start: 4.80, end: 5.20, confidence: 0.9),
        ]
        let filtered = LostWords.join(.timed(mixedTimed), for: gapStretch, into: [], refused: refused)
        XCTAssertEqual(filtered.words.map(\.text), ["owner", "words"])
    }

    func testNothingDoubledAtJoinsAndNumbersAndCodesLeftAlone() {
        // 1. Mid-word cut artifact + repeated context words on both sides -> zero doubling.
        let left = Self.say("we checked the server", from: 0.1, step: 0.42, wordLength: 0.35)
        let right = Self.say("and sent the link", from: 3.6, step: 0.42, wordLength: 0.35)
        let stretch = LostWords.Stretch(
            time: 1.8..<3.6,
            readTime: 1.3..<4.1,
            readSamples: Int(1.3 * 16_000)..<Int(4.1 * 16_000),
            language: .english,
            cause: .missingSpeech,
            hasOtherVoice: false,
            ownerScore: 0.5
        )
        let withCutBleed = LostWords.join(
            .untimed("cked the server before the lunch break and sent."),
            for: stretch,
            into: left + right
        )
        XCTAssertEqual(withCutBleed.text, "we checked the server before the lunch break and sent the link")

        // 2. Numbers and codes at boundaries: digits vs spoken words, hyphenated codes,
        //    paths, flags, and CamelCase identifiers stay intact and are never doubled or lowercased.
        let codeLeft: [ASRResult.Word] = [
            .init(text: "Check", start: 0.1, end: 0.4, confidence: 0.9),
            .init(text: "NW-4-4729", start: 0.5, end: 1.0, confidence: 0.9),
            .init(text: "in", start: 1.1, end: 1.3, confidence: 0.9),
            .init(text: "2026", start: 1.35, end: 1.75, confidence: 0.9),
        ]
        let codeRight: [ASRResult.Word] = [
            .init(text: "on", start: 3.6, end: 3.8, confidence: 0.9),
            .init(text: "/etc/hosts", start: 3.85, end: 4.3, confidence: 0.9),
            .init(text: "--dry-run", start: 4.35, end: 4.8, confidence: 0.9),
        ]
        let codeJoined = LostWords.join(
            .untimed("twenty twenty six for TextPipeline.Output on /etc/hosts"),
            for: stretch,
            into: codeLeft + codeRight
        )
        XCTAssertEqual(
            codeJoined.text,
            "Check NW-4-4729 in 2026 for TextPipeline.Output on /etc/hosts --dry-run"
        )

        // 3. Russian number at boundary: "25" already written, extra reading spells "двадцать пять".
        let ruNumLeft: [ASRResult.Word] = [
            .init(text: "Всего", start: 0.1, end: 0.6, confidence: 0.9),
            .init(text: "25", start: 0.7, end: 1.5, confidence: 0.9),
        ]
        let ruNumRight: [ASRResult.Word] = [
            .init(text: "на", start: 3.6, end: 3.8, confidence: 0.9),
            .init(text: "складе", start: 3.9, end: 4.4, confidence: 0.9),
        ]
        let ruNumJoined = LostWords.join(
            .untimed("двадцать пять новых коробок на складе"),
            for: stretch,
            into: ruNumLeft + ruNumRight
        )
        XCTAssertEqual(ruNumJoined.text, "Всего 25 новых коробок на складе")

        // 4. Hyphenated code at boundary: "NW-4-4729" already written, extra reading spells "NW 4 4729".
        let codeOnlyLeft: [ASRResult.Word] = [
            .init(text: "Order", start: 0.1, end: 0.6, confidence: 0.9),
            .init(text: "NW-4-4729", start: 0.7, end: 1.6, confidence: 0.9),
        ]
        let codeOnlyRight: [ASRResult.Word] = [
            .init(text: "tomorrow", start: 3.6, end: 4.2, confidence: 0.9),
        ]
        let codeEcho = LostWords.join(
            .untimed("NW 4 4729 ships out tomorrow."),
            for: stretch,
            into: codeOnlyLeft + codeOnlyRight
        )
        XCTAssertEqual(codeEcho.text, "Order NW-4-4729 ships out tomorrow")
    }

    // MARK: - Controller integration: switch off by default, loud cafe empty, middle gap, 1 reading max, deadline

    private actor FixedCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let samples: [Float]
        let duration: TimeInterval

        init(samples: [Float]) {
            self.samples = samples
            self.duration = Double(samples.count) / Double(LostWords.sampleRate)
        }

        func startRecording() async throws -> URL { url }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, duration) }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: url, duration: duration, samples: samples)
        }
        func abortRecording() async {}
    }

    private final class MockCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let recorded: LeadingEarSource.Voice?
        let mix: LeadingEarSource.Voice?
        let readStretchHandler: @Sendable (Range<Int>, [Float]) async -> ASRResult?
        private let lock = NSLock()
        private(set) var readStretchCalls: [Range<Int>] = []

        init(
            recorded: LeadingEarSource.Voice? = nil,
            mix: LeadingEarSource.Voice? = nil,
            readStretch: @escaping @Sendable (Range<Int>, [Float]) async -> ASRResult? = { _, _ in nil }
        ) {
            self.recorded = recorded
            self.mix = mix
            self.readStretchHandler = readStretch
        }

        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func recordedVoice(of _: [Float]) async -> LeadingEarSource.Voice? { recorded }
        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? { mix }
        func readCleanedStretch(_ range: Range<Int>, of samples: [Float]) async -> ASRResult? {
            lock.withLock { readStretchCalls.append(range) }
            return await readStretchHandler(range, samples)
        }
        func cancel() {}
    }

    private final class RecorderBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Value] = []
        func append(_ value: Value) { lock.withLock { items.append(value) } }
        var values: [Value] { lock.withLock { items } }
    }

    private func dictate(_ controller: DictationController) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
    }

    func testSwitchDefaultsToOffAndLeavesEmptyCafeTakeUntouched() async throws {
        let samples = Self.speechAudio(seconds: 3.0, active: [0.2..<2.8], amplitude: 0.10)
        let inserter = FakeInserter()
        let cleaner = MockCleaner(
            recorded: .init(mark: [1], lock: Self.marks(seconds: 3.0, segments: [
                (0.2..<2.8, short: 0.30, long: 0.35, energy: -0.4, voiced: 1),
            ])),
            mix: .init(mark: [1], lock: Self.marks(seconds: 3.0, segments: [
                (0.2..<2.8, short: 0.25, long: 0.30, energy: -0.4, voiced: 1),
            ])),
            readStretch: { _, _ in
                ASRResult(
                    text: "Should never run when switch is off",
                    words: Self.say("Should never run when switch is off", from: 0.2),
                    audioDuration: 3.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            }
        )
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 3.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(text: "", words: [], audioDuration: 3.0, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        XCTAssertFalse(controller.findsLostWords, "findsLostWords must default to OFF")
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }

        try await dictate(controller)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, [])
        XCTAssertTrue(cleaner.readStretchCalls.isEmpty)
    }

    func testControllerRecoversLoudCafeEmptyTakeWhenSwitchIsOn() async throws {
        let samples = Self.speechAudio(seconds: 3.0, active: [0.3..<2.7], amplitude: 0.10)
        let inserter = FakeInserter()
        let cleaner = MockCleaner(
            recorded: .init(mark: [1], lock: Self.marks(seconds: 3.0, segments: [
                (0.3..<2.7, short: 0.14, long: 0.18, energy: 0.1, voiced: 1),
            ])),
            mix: .init(mark: [1], lock: Self.marks(seconds: 3.0, segments: [
                (0.3..<2.7, short: 0.20, long: 0.26, energy: -0.4, voiced: 1),
            ])),
            readStretch: { range, _ in
                let offset = Double(range.lowerBound) / Double(LostWords.sampleRate)
                return ASRResult(
                    text: "We need two more chairs for the table",
                    words: Self.say("We need two more chairs for the table", from: 0.3 - offset, step: 0.28, wordLength: 0.22),
                    audioDuration: Double(range.count) / Double(LostWords.sampleRate),
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            }
        )
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 3.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(text: "", words: [], audioDuration: 3.0, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }

        try await dictate(controller)
        XCTAssertEqual(cleaner.readStretchCalls.count, 1)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted.first, "We need two more chairs for the table")
    }

    func testControllerRecoversMissingMiddleClauseWithHalfSecondPaddingAndSingleExtraReading() async throws {
        // 8 s take with missing clause at 2.4..4.4 s; voice helper gets ONLY [1.9..4.9 s] (0.5 s pad each side).
        let samples = Self.speechAudio(seconds: 8.0, active: [0.2..<7.8], amplitude: 0.10)
        let inserter = FakeInserter()
        let leftWords = Self.say("We booked the train", from: 0.2, step: 0.5, wordLength: 0.4) // ends ~2.1 s
        let rightWords = Self.say("near the river station", from: 4.6, step: 0.5, wordLength: 0.4)
        let readCalls = RecorderBox<Int>()
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 8.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: (leftWords + rightWords).map(\.text).joined(separator: " "),
                    words: leftWords + rightWords,
                    audioDuration: 8.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { slice, _ in
                    readCalls.append(slice.count)
                    // Only answer the short padded slice, not the whole 8 s take (regular SecondEar).
                    if slice.count == samples.count { return nil }
                    return "the train for Tuesday morning near the"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller)
        // Regular SecondEar ran once on 8 s (128_000) and returned nil; LostWords ran ONCE on ~3.5 s padded slice.
        let lostWordSlices = readCalls.values.filter { $0 < samples.count }
        XCTAssertEqual(lostWordSlices.count, 1)
        let firstSlice = try XCTUnwrap(lostWordSlices.first)
        let sliceSeconds = Double(firstSlice) / Double(LostWords.sampleRate)
        XCTAssertGreaterThanOrEqual(sliceSeconds, 3.0)
        XCTAssertLessThanOrEqual(sliceSeconds, 4.0)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(
            pasted.first,
            "We booked the train for Tuesday morning near the river station"
        )
    }

    // MARK: - Long stretches (>= 3 s) inside a Russian take: priority & raw sound

    func testLongRussianInteriorStretchIsWeightedHighestAndUsesRawSound() {
        // Two missing stretches in one Russian take:
        // - 1.4 s gap near the start (0.0..1.4 s)
        // - 3.6 s interior stretch (4.0..7.6 s) between written Russian clauses
        let firstClause = Self.say("Мы вчера договорились", from: 1.5, step: 0.6, wordLength: 0.45) // ends ~3.15
        let secondClause = Self.say("и сразу позвонили домой", from: 7.7, step: 0.5, wordLength: 0.40)
        let input = LostWords.Input(
            words: firstClause + secondClause,
            duration: 10.0,
            loudness: Self.speechLoudness(seconds: 10.0, active: [0.0..<1.4, 1.5..<3.2, 4.0..<7.6, 7.7..<9.8], level: 0.06),
            voiceMarks: Self.marks(seconds: 10.0, segments: [
                (0.0..<1.4, short: 0.45, long: 0.48, energy: -0.4, voiced: 1),
                (1.5..<3.2, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
                (4.0..<7.6, short: 0.14, long: 0.22, energy: -0.2, voiced: 1),
                (7.7..<9.8, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
            ]),
            cleanedVoiceMarks: Self.marks(seconds: 10.0, segments: [
                (4.0..<7.6, short: 0.22, long: 0.26, energy: -0.4, voiced: 1),
            ]),
            lockJudgement: .lockedOwnerAllowed
        )

        let selected = LostWords.select(input)
        XCTAssertNotNil(selected)
        XCTAssertTrue(selected?.isLongRussianInterior == true)
        XCTAssertEqual(selected?.time.lowerBound ?? 0, 4.0, accuracy: 0.1)
        XCTAssertEqual(selected?.time.upperBound ?? 0, 7.6, accuracy: 0.1)

        // With taught Russian helper + cleaned Voice 5.1 + raw Voice 5.1 -> chooses raw sound!
        let allReaders = LostWords.AvailableReaders(
            hasRussianTaughtHelper: true,
            hasEnglishTaughtHelper: false,
            helperLanguages: [.russian],
            hasCleanedVoice51: true,
            hasRawVoice51: true
        )
        XCTAssertEqual(
            LostWords.chooseReader(
                for: selected!,
                lockJudgement: .lockedOwnerAllowed,
                refused: .none,
                available: allReaders
            ),
            .russianTaughtHelper(audio: .raw)
        )

        // Without taught helper, even with cafe chatter (`hasOtherVoice == true`), raw Voice 5.1 is allowed!
        let voice51Readers = LostWords.AvailableReaders(
            hasRussianTaughtHelper: false,
            hasEnglishTaughtHelper: false,
            helperLanguages: [.russian],
            hasCleanedVoice51: true,
            hasRawVoice51: true
        )
        XCTAssertEqual(
            LostWords.chooseReader(
                for: selected!,
                lockJudgement: .lockedOwnerAllowed,
                refused: .none,
                available: voice51Readers
            ),
            .voice51(audio: .raw)
        )
    }

    func testControllerLongRussianInteriorUsesRawSoundWithoutWaitingForCleaner() async throws {
        // 10 s Russian take in a loud cafe: 3.6 s interior stretch (3.0..6.6 s) of 9 words missing.
        // Cleaner has no cleaned reading (returns nil), raw Voice 5.1 reads ONLY the padded slice [2.5..7.1 s].
        let samples = Self.speechAudio(seconds: 10.0, active: [0.2..<9.8], amplitude: 0.10)
        let leftWords = Self.say("Мы открыли тетрадь и записали", from: 0.2, step: 0.5, wordLength: 0.4) // ends ~2.6
        let rightWords = Self.say("перед самой встречей", from: 6.7, step: 0.55, wordLength: 0.45)
        let sliceLengths = RecorderBox<Int>()
        let inserter = FakeInserter()

        let cleaner = MockCleaner(
            recorded: .init(mark: [1], lock: Self.marks(seconds: 10.0, segments: [
                (0.2..<2.8, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
                (3.0..<6.6, short: 0.14, long: 0.20, energy: -0.2, voiced: 1),
                (6.7..<9.8, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
            ])),
            mix: .init(mark: [1], lock: Self.marks(seconds: 10.0, segments: [
                (3.0..<6.6, short: 0.20, long: 0.25, energy: -0.4, voiced: 1),
            ])),
            readStretch: { _, _ in nil }
        )

        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 10.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { audio in
                sliceLengths.append(audio.count)
                if audio.count == samples.count {
                    return ASRResult(
                        text: (leftWords + rightWords).map(\.text).joined(separator: " "),
                        words: leftWords + rightWords,
                        audioDuration: 10.0,
                        processingDuration: 0,
                        usedSpeakerConditioning: true
                    )
                }
                // Extra raw reading on padded slice (~4.6 s): returns 9 missing words + pad echoes.
                let sliceWords = Self.say(
                    "записали все важные пункты плана на эту неделю для команды перед",
                    from: 0.1,
                    step: 0.38,
                    wordLength: 0.30
                )
                return ASRResult(
                    text: sliceWords.map(\.text).joined(separator: " "),
                    words: sliceWords,
                    audioDuration: Double(audio.count) / Double(LostWords.sampleRate),
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }

        try await dictate(controller)
        // Initial whole-take decode + at most ONE raw slice decode; cleaner readCleanedStretch was NOT needed.
        XCTAssertEqual(sliceLengths.values.count, 2)
        XCTAssertTrue(cleaner.readStretchCalls.isEmpty)
        let extraSeconds = Double(sliceLengths.values[1]) / Double(LostWords.sampleRate)
        XCTAssertGreaterThanOrEqual(extraSeconds, 4.2)
        XCTAssertLessThanOrEqual(extraSeconds, 5.0)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(
            pasted.first,
            "Мы открыли тетрадь и записали все важные пункты плана на эту неделю для команды перед самой встречей"
        )
    }

    func testControllerNeverExceedsOneExtraReadingOnMultiGapSixtySecondTake() async throws {
        // 60 s unlocked take with TWO gaps (10..12 s and 35..39 s). Helper must be asked ONCE for 35..39 s only.
        let samples = Self.speechAudio(seconds: 60.0, active: [0.2..<59.5], amplitude: 0.08)
        var words: [ASRResult.Word] = []
        for s in stride(from: 0.2, to: 9.8, by: 0.5) {
            words.append(.init(text: "alpha", start: s, end: s + 0.35, confidence: 0.9))
        }
        for s in stride(from: 12.2, to: 34.8, by: 0.5) {
            words.append(.init(text: "beta", start: s, end: s + 0.35, confidence: 0.9))
        }
        for s in stride(from: 39.2, to: 59.3, by: 0.5) {
            words.append(.init(text: "gamma", start: s, end: s + 0.35, confidence: 0.9))
        }
        let frozenWords = words
        let calls = RecorderBox<Int>()
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 60.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: frozenWords.map(\.text).joined(separator: " "),
                    words: frozenWords,
                    audioDuration: 60.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { slice, _ in
                    calls.append(slice.count)
                    return "beta recovered clause gamma"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller)
        // Regular SecondEar skips > 30 s when hearsLongTakes == false, so ONLY LostWords calls the reader — ONCE.
        XCTAssertEqual(calls.values.count, 1)
        let onlyCall = try XCTUnwrap(calls.values.first)
        let readSeconds = Double(onlyCall) / Double(LostWords.sampleRate)
        XCTAssertEqual(readSeconds, 5.4, accuracy: 0.4)
        let pasted = await inserter.insertedTexts
        XCTAssertTrue(pasted.first?.contains("recovered clause") == true)
    }

    func testControllerHonorsTimeLimitAndRefusedFilterWordsAndStrangerOnly() async throws {
        // 1. Stalled helper past the existing limit -> take finishes without hanging and pastes original text.
        let samples = Self.speechAudio(seconds: 5.0, active: [0.1..<4.8], amplitude: 0.10)
        let left = Self.say("we arrived early", from: 0.1, step: 0.4, wordLength: 0.3)
        let right = Self.say("for the morning flight", from: 3.4, step: 0.4, wordLength: 0.3)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 5.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: (left + right).map(\.text).joined(separator: " "),
                    words: left + right,
                    audioDuration: 5.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in
                    try? await Task.sleep(for: .seconds(5))
                    return "late words that must not arrive"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .milliseconds(80) }
            return source
        }

        let started = ContinuousClock.now
        try await dictate(controller)
        let elapsed = started.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(2))
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted.first, "We arrived early for the morning flight")

        // 2. Viterbi filter removed stranger words in the middle -> LostWords NEVER recovers them.
        let allWords: [ASRResult.Word] = [
            .init(text: "owner", start: 0.1, end: 0.5, confidence: 0.9),
            .init(text: "stranger", start: 1.0, end: 2.0, confidence: 0.9),
            .init(text: "talk", start: 2.0, end: 3.0, confidence: 0.9),
            .init(text: "done", start: 3.6, end: 4.1, confidence: 0.9),
        ]
        let refusedHelperCalls = RecorderBox<Int>()
        let inserter2 = FakeInserter()
        let controller2 = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 5.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: allWords.map(\.text).joined(separator: " "),
                    words: allWords,
                    audioDuration: 5.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter2,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller2.findsLostWords = true
        controller2.lostWordsFilling = .everyReader
        controller2.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: [0, 3]) }
        controller2.voiceMarksForLostWords = { _ in
            .init(mark: [1], lock: Self.marks(seconds: 5.0, segments: [
                (0.1..<4.2, short: 0.6, long: 0.6, energy: -0.4, voiced: 1),
            ]))
        }
        controller2.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { slice, _ in
                    refusedHelperCalls.append(slice.count)
                    return "forbidden stranger words"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller2)
        XCTAssertTrue(refusedHelperCalls.values.isEmpty)
        let pasted2 = await inserter2.insertedTexts
        XCTAssertEqual(pasted2.first, "Owner done")

        // 3. Locked empty take where only a stranger spoke -> ZERO extra readings, stays empty.
        let strangerCleaner = MockCleaner(
            recorded: .init(mark: [1], lock: Self.marks(seconds: 5.0, segments: [
                (0.2..<4.5, short: 0.05, long: 0.07, energy: -0.3, voiced: 1),
            ])),
            mix: .init(mark: [1], lock: Self.marks(seconds: 5.0, segments: [
                (0.2..<4.5, short: 0.04, long: 0.06, energy: -0.4, voiced: 1),
            ])),
            readStretch: { _, _ in
                ASRResult(text: "stranger text", audioDuration: 5.0, processingDuration: 0, usedSpeakerConditioning: true)
            }
        )
        let inserter3 = FakeInserter()
        let controller3 = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 5.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(text: "", words: [], audioDuration: 5.0, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter3,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller3.findsLostWords = true
        controller3.lostWordsFilling = .everyReader
        controller3.voiceCleaner = { VoiceCleanerSource { strangerCleaner } }

        try await dictate(controller3)
        XCTAssertTrue(strangerCleaner.readStretchCalls.isEmpty)
        let pasted3 = await inserter3.insertedTexts
        XCTAssertTrue(pasted3.isEmpty)
    }

    func testControllerCrossTakeLanguageChangeEnglishToRussianAndBack() async throws {
        // Previous take was English; current take starts with missing first 10 Russian words (0.2..3.6 s).
        let samples = Self.speechAudio(seconds: 6.0, active: [0.2..<5.8], amplitude: 0.10)
        let ruTail = Self.say("после утренней прогулки", from: 3.8, step: 0.55, wordLength: 0.45)
        let ruInserter = FakeInserter()
        let ruController = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 6.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: ruTail.map(\.text).joined(separator: " "),
                    words: ruTail,
                    audioDuration: 6.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: ruInserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        ruController.findsLostWords = true
        ruController.lostWordsFilling = .everyReader
        ruController.previousTakeLanguage = .english
        ruController.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.russian: { slice, _ in
                    if slice.count == samples.count { return nil }
                    return "сегодня мы решили купить теплый хлеб и свежие яблоки домой после"
                }],
                isEnglish: { _ in false }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(ruController)
        let ruPasted = await ruInserter.insertedTexts
        XCTAssertEqual(
            ruPasted.first,
            "Сегодня мы решили купить тёплый хлеб и свежие яблоки домой после утренней прогулки"
        )
        XCTAssertEqual(ruController.previousTakeLanguage, .russian)

        // Now switch back Russian -> English on the next take (first 10 English words missing).
        let enTail = Self.say("before the quiet sunset", from: 3.8, step: 0.5, wordLength: 0.4)
        let enInserter = FakeInserter()
        let enController = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 6.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: enTail.map(\.text).joined(separator: " "),
                    words: enTail,
                    audioDuration: 6.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: enInserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        enController.findsLostWords = true
        enController.lostWordsFilling = .everyReader
        enController.previousTakeLanguage = .russian
        enController.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { slice, _ in
                    if slice.count == samples.count { return nil }
                    return "today we walked along the narrow stone path near trees before the"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(enController)
        let enPasted = await enInserter.insertedTexts
        XCTAssertEqual(
            enPasted.first,
            "Today we walked along the narrow stone path near trees before the quiet sunset"
        )
        XCTAssertEqual(enController.previousTakeLanguage, .english)
    }

    /// The same gap as above. A helper that writes down strangers and noise as well
    /// may not fill it by itself.
    func testAHelperThatNeverWritesAloneFillsNoGap() async throws {
        let samples = Self.speechAudio(seconds: 6.0, active: [0.2..<5.8], amplitude: 0.10)
        let tail = Self.say("после утренней прогулки", from: 3.8, step: 0.55, wordLength: 0.45)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 6.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: tail.map(\.text).joined(separator: " "),
                    words: tail,
                    audioDuration: 6.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.previousTakeLanguage = .english
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.russian: { slice, _ in
                    if slice.count == samples.count { return nil }
                    return "сегодня мы решили купить теплый хлеб и свежие яблоки домой после"
                }],
                isEnglish: { _ in false }
            )
            source.limit = { _ in .seconds(2) }
            source.russianNeverWritesAlone = true
            return source
        }

        try await dictate(controller)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted.first, "После утренней прогулки")
    }

    func testMalformedInputsAndSingleDigitAndInventedNumberGuards() {
        // NaN/infinite/negative durations and malformed voice marks never trap and fail closed.
        for badDuration in [Double.nan, .infinity, -.infinity, -1.0, 0.0, 0.5] {
            let input = LostWords.Input(
                words: [.init(text: "bad", start: .nan, end: .infinity)],
                duration: badDuration,
                loudness: [.nan, .infinity, -1],
                voiceMarks: [0.5, 0.5, 0.5], // ragged, not multiple of 4
                lockJudgement: .lockedOwnerAllowed
            )
            XCTAssertTrue(LostWords.find(input).isEmpty)
        }

        // Single-digit number boundary dedup ("5" vs "five" and "5" vs "пять").
        let stretch = LostWords.Stretch(
            time: 1.5..<3.5,
            readTime: 1.0..<4.0,
            readSamples: 16_000..<64_000,
            language: .english,
            cause: .missingSpeech,
            hasOtherVoice: false,
            ownerScore: 0.5
        )
        let singleEn = LostWords.join(
            .untimed("five fresh apples left"),
            for: stretch,
            into: [
                .init(text: "Keep", start: 0.1, end: 0.5),
                .init(text: "5", start: 0.6, end: 1.4),
                .init(text: "left", start: 3.6, end: 4.1),
            ]
        )
        XCTAssertEqual(singleEn.text, "Keep 5 fresh apples left")

        // Backticks and URLs left untouched.
        let backtickJoin = LostWords.join(
            .untimed("open `LostWords` at https://example.com/a/b now"),
            for: stretch,
            into: [
                .init(text: "Please", start: 0.1, end: 0.6),
                .init(text: "now", start: 3.6, end: 4.1),
            ]
        )
        XCTAssertEqual(backtickJoin.text, "Please open `LostWords` at https://example.com/a/b now")

        // Invented boundary number guard: "сто" before gap + "двадцать пять" at gap start must not fuse into 125.
        let fusedNumber = LostWords.join(
            .untimed("двадцать пять стульев"),
            for: stretch,
            into: [
                .init(text: "Купили", start: 0.1, end: 0.6),
                .init(text: "сто", start: 0.7, end: 1.4),
            ]
        )
        XCTAssertFalse(fusedNumber.didChange)

        // Reverse number, currency, percent, and multi-token number+prefix boundary dedup.
        let ruReverse = LostWords.join(
            .untimed("35 новых задач"),
            for: stretch,
            into: [
                .init(text: "Осталось", start: 0.1, end: 0.5),
                .init(text: "тридцать", start: 0.6, end: 1.0),
                .init(text: "пять", start: 1.05, end: 1.45),
            ]
        )
        XCTAssertEqual(ruReverse.text, "Осталось тридцать пять новых задач")

        let currency = LostWords.join(
            .untimed("twenty five dollars for lunch"),
            for: stretch,
            into: [
                .init(text: "Paid", start: 0.1, end: 0.5),
                .init(text: "$25", start: 0.6, end: 1.4),
            ]
        )
        XCTAssertEqual(currency.text, "Paid $25 for lunch")

        let percentEn = LostWords.join(
            .untimed("fifteen percent faster now"),
            for: stretch,
            into: [
                .init(text: "Runs", start: 0.1, end: 0.5),
                .init(text: "15%", start: 0.6, end: 1.4),
            ]
        )
        XCTAssertEqual(percentEn.text, "Runs 15% faster now")

        let percentRu = LostWords.join(
            .untimed("пятнадцать процентов быстрее"),
            for: stretch,
            into: [
                .init(text: "Работает", start: 0.1, end: 0.5),
                .init(text: "15%", start: 0.6, end: 1.4),
            ]
        )
        XCTAssertEqual(percentRu.text, "Работает 15% быстрее")

        let prefixAndYear = LostWords.join(
            .untimed("for twenty twenty six planning"),
            for: stretch,
            into: [
                .init(text: "Budget", start: 0.1, end: 0.4),
                .init(text: "for", start: 0.5, end: 0.8),
                .init(text: "2026", start: 0.9, end: 1.4),
            ]
        )
        XCTAssertEqual(prefixAndYear.text, "Budget for 2026 planning")

        let singleRu = LostWords.join(
            .untimed("пять новых писем"),
            for: stretch,
            into: [
                .init(text: "Пришло", start: 0.1, end: 0.5),
                .init(text: "5", start: 0.6, end: 1.4),
            ]
        )
        XCTAssertEqual(singleRu.text, "Пришло 5 новых писем")

        // Bare punctuation extra reading leaves take untouched.
        let barePunct = LostWords.join(
            .untimed("... — "),
            for: stretch,
            into: [.init(text: "Hello", start: 0.1, end: 0.6)]
        )
        XCTAssertFalse(barePunct.didChange)

        // Out-of-order / inverted timed words normalize safely and stay monotonic.
        let invertedTimed = LostWords.join(
            .timed([
                .init(text: "second", start: 2.8, end: 2.4),
                .init(text: "first", start: 2.1, end: 1.9),
            ]),
            for: stretch,
            into: [
                .init(text: "start", start: 0.1, end: 1.4),
                .init(text: "end", start: 3.6, end: 4.1),
            ]
        )
        XCTAssertTrue(invertedTimed.didChange)
        XCTAssertEqual(invertedTimed.words.map(\.text), ["start", "first", "second", "end"])
        for pair in zip(invertedTimed.words, invertedTimed.words.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0.start, pair.1.start)
        }
        for word in invertedTimed.words {
            XCTAssertLessThanOrEqual(word.start, word.end)
        }

        // Manual Stretch overlapping an existing word never deletes or modifies the existing word.
        let overlapsExisting = LostWords.join(
            .untimed("replacement"),
            for: stretch,
            into: [.init(text: "existing", start: 2.0, end: 2.5)]
        )
        XCTAssertFalse(overlapsExisting.didChange)
        XCTAssertEqual(overlapsExisting.words.map(\.text), ["existing"])
    }

    func testControllerLongRussianInteriorUsesTaughtRussianHelperOnRawSound() async throws {
        // 11 s locked Russian take where Voice 5.1 dropped 3.6 s (3.0..6.6 s) in the middle.
        // LeadingEar.pieces cuts at pauses > 1.5 s (skipping 3.0..6.6 s during regular hearAgain!),
        // and then LostWords hands LeadingEar ONLY [2.5..7.1 s] on the RAW sound without asking halfCleaned.
        let samples = Self.speechAudio(seconds: 11.0, active: [0.2..<10.6], amplitude: 0.10)
        let leftWords = Self.say("Мы открыли карту города", from: 0.2, step: 0.6, wordLength: 0.45) // ends ~2.45
        let rightWords = Self.say("и поехали на вокзал", from: 6.7, step: 0.6, wordLength: 0.45)
        let rawVoice = LeadingEarSource.Voice(
            mark: [1],
            lock: Self.marks(seconds: 11.0, segments: [
                (0.2..<2.6, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
                (3.0..<6.6, short: 0.14, long: 0.22, energy: -0.1, voiced: 1),
                (6.7..<10.6, short: 0.55, long: 0.58, energy: -0.4, voiced: 1),
            ])
        )
        let leadingCalls = RecorderBox<[Range<Int>]>()
        let halfCleanedCalled = RecorderBox<Bool>()
        let inserter = FakeInserter()

        final class TrackingCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
            let recorded: LeadingEarSource.Voice
            let mix: LeadingEarSource.Voice
            let onHalfCleaned: @Sendable () -> Void
            init(recorded: LeadingEarSource.Voice, mix: LeadingEarSource.Voice, onHalfCleaned: @escaping @Sendable () -> Void) {
                self.recorded = recorded; self.mix = mix; self.onHalfCleaned = onHalfCleaned
            }
            func hear(_: [Float]) {}
            func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
            func recordedVoice(of _: [Float]) async -> LeadingEarSource.Voice? { recorded }
            func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? { mix }
            func halfCleaned(_: [Float]) async -> HalfCleanedTake? {
                onHalfCleaned()
                return nil
            }
            func cancel() {}
        }

        let mixVoice = LeadingEarSource.Voice(
            mark: [1],
            lock: Self.marks(seconds: 11.0, segments: [
                (3.0..<6.6, short: 0.22, long: 0.28, energy: -0.4, voiced: 1),
            ])
        )
        let cleaner = TrackingCleaner(recorded: rawVoice, mix: mixVoice) { halfCleanedCalled.append(true) }

        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 11.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(
                    text: (leftWords + rightWords).map(\.text).joined(separator: " "),
                    words: leftWords + rightWords,
                    audioDuration: 11.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [:], isEnglish: { _ in false })
            source.leading = LeadingEarSource(
                voice: { _ in rawVoice },
                read: { _, pieces, _ in
                    leadingCalls.append(pieces)
                    // During regular hearAgain, LeadingEar.pieces splits into 2 pieces skipping 2.85..6.30.
                    if pieces.count == 2 {
                        return [leftWords, rightWords]
                    }
                    // LostWords asks ONLY for the single padded missing stretch [~2.5..7.1 s] on raw sound!
                    return [Self.say("города чтобы найти ближайшую станцию метро около старого моста и", from: 2.55, step: 0.42, wordLength: 0.34)]
                }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller)
        // One call from regular hearAgain (2 pieces) + ONE raw-sound call from LostWords (1 padded piece).
        let singlePieceCalls = leadingCalls.values.filter { $0.count == 1 }
        XCTAssertEqual(singlePieceCalls.count, 1)
        let readSeconds = Double(try XCTUnwrap(singlePieceCalls.first?.first).count) / Double(LostWords.sampleRate)
        XCTAssertGreaterThanOrEqual(readSeconds, 4.2)
        XCTAssertLessThanOrEqual(readSeconds, 5.0)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(
            pasted.first,
            "Мы открыли карту города чтобы найти ближайшую станцию метро около старого моста и поехали на вокзал"
        )
    }

    // MARK: - The counted form, which the app uses

    func testOnlyTakesWithEnglishInThemAreWorthASecondLook() {
        XCTAssertFalse(LostWords.isWorthALook([]))
        XCTAssertFalse(LostWords.isWorthALook(Self.say("Мы открыли карту города", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertFalse(LostWords.isWorthALook(Self.say("Мы открыли Google и поехали", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertTrue(LostWords.isWorthALook(Self.say("We checked the map", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertTrue(LostWords.isWorthALook(Self.say("Мы открыли the map и поехали", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertFalse(LostWords.isWorthALook(Self.say("A 7 I 12", from: 0.2, step: 0.6, wordLength: 0.45)), "single letters are no words")
    }

    func testRussianIsAWordOfTwoLettersOrMore() {
        XCTAssertFalse(LostWords.hasRussian(Self.say("We checked the map", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertFalse(LostWords.hasRussian(Self.say("plan я B", from: 0.2, step: 0.6, wordLength: 0.45)))
        XCTAssertTrue(LostWords.hasRussian(Self.say("We checked ёлку", from: 0.2, step: 0.6, wordLength: 0.45)))
    }

    func testInTheAppOnlyTheRussianHelperFillsAGapAndNotAShortOne() throws {
        func stretch(_ gap: TimeInterval) throws -> LostWords.Stretch {
            let left = Self.say("We checked the map", from: 0.2, step: 0.45, wordLength: 0.35)
            let end = try XCTUnwrap(left.last?.end)
            let right = Self.say("before the meeting", from: end + gap, step: 0.45, wordLength: 0.35)
            let seconds = try XCTUnwrap(right.last?.end) + 0.2
            let marks = Self.marks(seconds: seconds, segments: [(0.2..<(seconds - 0.2), short: 0.55, long: 0.58, energy: -0.4, voiced: 1)])
            return try XCTUnwrap(LostWords.select(.init(
                words: left + right, duration: seconds,
                loudness: LostWords.loudnessFrames(of: Self.speechAudio(seconds: seconds, active: [0.2..<(seconds - 0.2)], amplitude: 0.10)),
                voiceMarks: marks, lockJudgement: .lockedOwnerAllowed
            )))
        }
        let everyone = LostWords.AvailableReaders(
            hasRussianTaughtHelper: true, hasEnglishTaughtHelper: true, helperLanguages: [.english, .russian],
            hasCleanedVoice51: true, hasRawVoice51: true
        )
        let withoutHelper = LostWords.AvailableReaders(
            hasEnglishTaughtHelper: true, helperLanguages: [.english, .russian], hasCleanedVoice51: true, hasRawVoice51: true
        )
        let long = try stretch(2.2)
        XCTAssertEqual(LostWords.readerInTheApp(for: long, lockJudgement: .lockedOwnerAllowed, available: everyone), .russianTaughtHelper(audio: .raw))
        XCTAssertNil(LostWords.readerInTheApp(for: long, lockJudgement: .lockedOwnerAllowed, available: withoutHelper))
        XCTAssertNil(LostWords.readerInTheApp(for: long, lockJudgement: .strangerOnly, available: everyone))
        XCTAssertNil(LostWords.readerInTheApp(for: long, lockJudgement: .unavailable, available: everyone))
        XCTAssertNil(LostWords.readerInTheApp(for: try stretch(1.0), lockJudgement: .lockedOwnerAllowed, available: everyone))
    }

    func testInAnEnglishTakeOnlyARussianClauseIsPutIn() async throws {
        let samples = Self.speechAudio(seconds: 8.0, active: [0.2..<7.6], amplitude: 0.10)
        let left = Self.say("We checked the map", from: 0.2, step: 0.45, wordLength: 0.35)
        let right = Self.say("before the meeting", from: 5.8, step: 0.5, wordLength: 0.4)
        let voice = LeadingEarSource.Voice(
            mark: [1],
            lock: Self.marks(seconds: 8.0, segments: [(0.2..<7.6, short: 0.55, long: 0.58, energy: -0.4, voiced: 1)])
        )
        let table: [(found: String, pasted: String)] = [
            ("и нашли старый мост", "We checked the map и нашли старый мост before the meeting"),
            ("and found the old bridge", "We checked the map before the meeting"),
        ]
        for (found, wanted) in table {
            let inserter = FakeInserter()
            let gapsRead = RecorderBox<[Range<Int>]>()
            let controller = DictationController(
                capture: FixedCapture(samples: samples),
                transcribe: { _ in ASRResult(text: "", audioDuration: 8.0, processingDuration: 0, usedSpeakerConditioning: true) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: (left + right).map(\.text).joined(separator: " "), words: left + right,
                        audioDuration: 8.0, processingDuration: 0, usedSpeakerConditioning: true
                    )
                },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds()
            )
            controller.findsLostWords = true
            controller.secondEar = {
                var source = SecondEarSource(taught: [], readers: [:], isEnglish: { _ in true })
                source.leading = LeadingEarSource(voice: { _ in voice }, read: { _, pieces, _ in
                    guard pieces.count == 1, let piece = pieces.first, piece.lowerBound > 8_000 else { return nil }
                    gapsRead.append(pieces)
                    return [Self.say(found, from: 2.6, step: 0.6, wordLength: 0.5)]
                })
                source.limit = { _ in .seconds(2) }
                return source
            }
            try await dictate(controller)
            let pasted = await inserter.insertedTexts
            XCTAssertEqual(gapsRead.values.count, 1, found)
            XCTAssertEqual(pasted.first, wanted)
        }
    }

    func testControllerLeavesAPurelyRussianTakeAsItIs() async throws {
        // The long Russian gap of the test above, now as the app runs: nothing is read again.
        let samples = Self.speechAudio(seconds: 11.0, active: [0.2..<10.6], amplitude: 0.10)
        let words = Self.say("Мы открыли карту города", from: 0.2, step: 0.6, wordLength: 0.45)
            + Self.say("и поехали на вокзал", from: 6.7, step: 0.6, wordLength: 0.45)
        let calls = RecorderBox<Int>()
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 11.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: words.map(\.text).joined(separator: " "), words: words, audioDuration: 11.0, processingDuration: 0)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { slice, _ in
                if slice.count < samples.count { calls.append(slice.count) }
                return nil
            }], isEnglish: { _ in false })
            source.limit = { _ in .seconds(2) }
            return source
        }
        try await dictate(controller)
        XCTAssertEqual(calls.values, [])
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted.first, "Мы открыли карту города и поехали на вокзал")
    }

    func testControllerMidTakeLanguageChangeAndBothAtOnceUnlockedSafety() async throws {
        // 1. Mid-take EN -> RU: Russian helper recovers all 10 missing Russian words from the padded gap.
        let samples = Self.speechAudio(seconds: 8.0, active: [0.1..<7.7], amplitude: 0.10)
        let enBefore = Self.say("We checked the map", from: 0.1, step: 0.45, wordLength: 0.35) // ends ~1.8
        let ruAfter = Self.say("до начала собрания", from: 5.7, step: 0.55, wordLength: 0.45)
        let askedLanguages = RecorderBox<SecondEar.Language>()
        let inserter = FakeInserter()

        let controller = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 8.0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: (enBefore + ruAfter).map(\.text).joined(separator: " "),
                    words: enBefore + ruAfter,
                    audioDuration: 8.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.findsLostWords = true
        controller.lostWordsFilling = .everyReader
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [
                    .english: { slice, _ in
                        if slice.count < samples.count { askedLanguages.append(.english) }
                        return nil
                    },
                    .russian: { slice, _ in
                        if slice.count == samples.count { return nil }
                        askedLanguages.append(.russian)
                        return "map а потом сразу подготовили короткий список всех главных вопросов команды до начала"
                    },
                ],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller)
        XCTAssertEqual(askedLanguages.values, [.russian])
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(
            pasted.first,
            "We checked the map а потом сразу подготовили короткий список всех главных вопросов команды до начала собрания"
        )

        // 2. Both at once (owner + stranger) on a locked take with ONLY an unlocked plain helper
        //    (no taught helper, no cleaner): MUST NOT invoke the unlocked plain helper!
        let plainCalls = RecorderBox<Int>()
        let inserter2 = FakeInserter()
        let controller2 = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 8.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(
                    text: (Self.say("hello", from: 0.1) + Self.say("world", from: 4.5)).map(\.text).joined(separator: " "),
                    words: Self.say("hello", from: 0.1) + Self.say("world", from: 4.5),
                    audioDuration: 8.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter2,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller2.findsLostWords = true
        controller2.lostWordsFilling = .everyReader
        controller2.voiceMarksForLostWords = { _ in
            // Overlapping owner + stranger in 1.0..4.0 s -> hasOtherVoice == true.
            LeadingEarSource.Voice(mark: [1], lock: Self.marks(seconds: 8.0, segments: [
                (0.1..<0.5, short: 0.60, long: 0.60, energy: -0.4, voiced: 1),
                (1.0..<2.5, short: 0.06, long: 0.16, energy: 0.1, voiced: 1),
                (2.5..<4.0, short: 0.36, long: 0.32, energy: 0.0, voiced: 1),
                (4.5..<5.0, short: 0.60, long: 0.60, energy: -0.4, voiced: 1),
            ]))
        }
        controller2.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { slice, _ in
                    if slice.count < samples.count { plainCalls.append(slice.count) }
                    return "stranger leaked words"
                }],
                isEnglish: { _ in true }
            )
            source.limit = { _ in .seconds(2) }
            return source
        }

        try await dictate(controller2)
        XCTAssertTrue(plainCalls.values.isEmpty, "unlocked plain helper must never run on a locked stretch with another voice")

        // 3. Unconditioned Voice 5.1 result on a locked take is rejected.
        let unconditionedCleaner = MockCleaner(
            recorded: .init(mark: [1], lock: Self.marks(seconds: 8.0, segments: [
                (0.3..<3.5, short: 0.14, long: 0.18, energy: 0.1, voiced: 1),
            ])),
            mix: .init(mark: [1], lock: Self.marks(seconds: 8.0, segments: [
                (0.3..<3.5, short: 0.20, long: 0.26, energy: -0.4, voiced: 1),
            ])),
            readStretch: { _, _ in
                ASRResult(
                    text: "Unconditioned leak",
                    words: Self.say("Unconditioned leak", from: 0.3),
                    audioDuration: 3.5,
                    processingDuration: 0,
                    usedSpeakerConditioning: false
                )
            }
        )
        let inserter3 = FakeInserter()
        let controller3 = DictationController(
            capture: FixedCapture(samples: samples),
            transcribe: { _ in ASRResult(text: "", audioDuration: 8.0, processingDuration: 0, usedSpeakerConditioning: true) },
            transcribeSamples: { _ in
                ASRResult(text: "", words: [], audioDuration: 8.0, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter3,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller3.findsLostWords = true
        controller3.lostWordsFilling = .everyReader
        controller3.voiceCleaner = { VoiceCleanerSource { unconditionedCleaner } }

        try await dictate(controller3)
        let pasted3 = await inserter3.insertedTexts
        XCTAssertTrue(pasted3.isEmpty, "unconditioned Voice 5.1 output must never be accepted on a locked take")
    }
}
