import DictationCore
import os
import XCTest
@testable import LocalASR

final class VoiceAheadTests: XCTestCase {
    private let second = [Float](repeating: 0.1, count: 16_000)

    /// Every second of new sound is worth one look, and only one runs at a time.
    func testItLooksAtTheGrowingStretch() async throws {
        let looks = OSAllocatedUnfairLock(initialState: [Int]())
        let ahead = VoiceAhead(work: { sound, _ in looks.withLock { $0.append(sound.count) } }, done: {})
        ahead.hear(Array(second.prefix(8_000)))
        for _ in 0..<3 {
            ahead.hear(second)
            let count = looks.withLock { $0.count }
            try await wait { looks.withLock { $0.count } > count }
        }
        XCTAssertEqual(looks.withLock { $0 }, [24_000, 40_000, 56_000])
    }

    /// The recognizer reads the next stretch from the cut, wherever its sound is by then.
    func testANewStretchBeginsAtTheCut() async throws {
        let looks = OSAllocatedUnfairLock(initialState: [[Float]]())
        let ahead = VoiceAhead(work: { sound, _ in looks.withLock { $0.append(sound) } }, done: {})
        ahead.hear(second)
        try await wait { looks.withLock { $0.count } == 1 }
        ahead.stretchEnded(20_000)
        let after = (0..<24_000).map { Float($0) / 24_000 }
        ahead.hear(after)
        try await wait { looks.withLock { $0.count } == 2 }
        XCTAssertEqual(looks.withLock { $0[1] }, Array(after[4_000...]))
    }

    func testOverlappedCutKeepsOverlapTailAndSilenceCutClearsIt() async throws {
        let looks = OSAllocatedUnfairLock(initialState: [[Float]]())
        let ahead = VoiceAhead(work: { sound, _ in looks.withLock { $0.append(sound) } }, done: {})
        let piece1 = (0..<48_000).map { Float($0) / 100_000 }
        ahead.hear(piece1)
        try await wait { looks.withLock { $0.count } == 1 }
        // Keep the last 16_000 samples as left overlap for the next stretch.
        ahead.stretchEnded(48_000, keepOverlap: 16_000)
        let piece2 = (48_000..<80_000).map { Float($0) / 100_000 }
        ahead.hear(piece2)
        try await wait { looks.withLock { $0.count } == 2 }
        XCTAssertEqual(looks.withLock { $0[1] }, Array(piece1[32_000...]) + piece2)
        // A clean silence cut clears the previous overlap completely.
        ahead.stretchEnded(32_000, keepOverlap: 0)
        let piece3 = (80_000..<112_000).map { Float($0) / 100_000 }
        ahead.hear(piece3)
        try await wait { looks.withLock { $0.count } == 3 }
        XCTAssertEqual(looks.withLock { $0[2] }, piece3)
    }

    func testTheKeyStopsALook() async throws {
        let state = OSAllocatedUnfairLock(initialState: (began: false, stopped: false, forgotten: 0))
        let ahead = VoiceAhead(
            work: { _, goesOn in
                state.withLock { $0.began = true }
                while goesOn() { await Task.yield() }
                state.withLock { $0.stopped = true }
            },
            done: { state.withLock { $0.forgotten += 1 } }
        )
        ahead.hear(second)
        try await wait { state.withLock { $0.began } }
        ahead.takeIsOver()
        try await wait { state.withLock { $0.stopped } }
        ahead.hear(second)
        ahead.hear(second)
        ahead.forget()
        try await wait { state.withLock { $0.forgotten } == 1 }
    }

    func testAVeryLongStretchIsLeftAlone() async throws {
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let ahead = VoiceAhead(longest: 24_000, work: { _, _ in looks.withLock { $0 += 1 } }, done: {})
        ahead.hear(second + second)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(looks.withLock { $0 }, 0)
    }

    /// With the real engine: the same answer, however much was done before.
    func testTheAnswerIsTheSame() async throws {
        guard let models = VoiceLockCoreMLTests.speakerModelDirectory(),
              OreSpeakerEngine.weightFileURL(in: models) != nil else { throw XCTSkip("no speaker weights") }
        let sound = VoiceLockCoreMLTests.syntheticVoice(fundamentalHz: 130, durationSeconds: 7, amplitude: 0.2)
        let plain = CoreMLSpeakerDiarizer(), ahead = CoreMLSpeakerDiarizer()
        let voice = await plain.voiceEmbedding(samples: Array(sound.prefix(48_000)), modelDirectory: models)
        let profile = VoiceLockProfile(
            embedding: try XCTUnwrap(voice), enrolledSeconds: 20, sampleCount: 1, enrolledDeviceUID: nil
        )
        for count in [48_000, 64_000, 100_000] {
            await ahead.workAhead(samples: Array(sound.prefix(count)), modelDirectory: models) { true }
        }
        for count in [sound.count, 100_000, 70_000] {
            let clip = Array(sound.prefix(count))
            let one = await plain.speakerConditioning(samples: clip, profile: profile, modelDirectory: models)
            let other = await ahead.speakerConditioning(samples: clip, profile: profile, modelDirectory: models)
            XCTAssertNotNil(one)
            XCTAssertEqual(one, other)
        }
        await ahead.forgetSoundAhead()
    }

    private func wait(_ until: () -> Bool) async throws {
        for _ in 0..<2_000 where !until() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(until())
    }
}
