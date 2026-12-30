import DictationCore
import os
import XCTest
@testable import LocalASR

final class VoiceAheadTests: XCTestCase {
    private let second = [Float](repeating: 0.1, count: 16_000)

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
        for _ in 0..<12_000 where !until() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(until())
    }
}
