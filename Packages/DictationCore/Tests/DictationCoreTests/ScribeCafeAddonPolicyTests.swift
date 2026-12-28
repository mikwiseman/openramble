import XCTest
@testable import DictationCore

final class ScribeCafeAddonPolicyTests: XCTestCase {
    func testAbsentAddonIsAlwaysOffAcrossAllModes() {
        for mode in ScribeCafeAddonMode.allCases {
            for isWhispered in [false, true] {
                for isNoisy in [false, true] {
                    XCTAssertFalse(
                        ScribeCafeAddonPolicy.shouldEnable(
                            mode: mode,
                            hasAddon: false,
                            isWhispered: isWhispered,
                            isNoisy: isNoisy
                        ),
                        "mode=\(mode) whispered=\(isWhispered) noisy=\(isNoisy)"
                    )
                }
            }
        }
    }

    func testNoisyNonWhisperModeActivatesOnlyOnNoisyNonWhisperTakes() {
        XCTAssertTrue(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .noisyNonWhisper, hasAddon: true, isWhispered: false, isNoisy: true
            )
        )
        XCTAssertFalse(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .noisyNonWhisper, hasAddon: true, isWhispered: false, isNoisy: false
            ),
            "quiet room takes must stay bit-identical to base Scribe"
        )
        XCTAssertFalse(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .noisyNonWhisper, hasAddon: true, isWhispered: true, isNoisy: true
            ),
            "whispered takes must never activate the cafe add-on"
        )
        XCTAssertFalse(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .off, hasAddon: true, isWhispered: false, isNoisy: true
            )
        )
        XCTAssertTrue(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .always, hasAddon: true, isWhispered: false, isNoisy: false
            )
        )
        XCTAssertFalse(
            ScribeCafeAddonPolicy.shouldEnable(
                mode: .always, hasAddon: true, isWhispered: true, isNoisy: true
            ),
            "even .always keeps whispered takes untouched"
        )
    }

    func testIsNoisyDistinguishesQuietSpeechCafeNoiseAndDigitalSilence() {
        // 1. Digital silence is not cafe noise.
        XCTAssertFalse(ScribeCafeAddonPolicy.isNoisy([Float](repeating: 0, count: 32_000)))

        // 2. Too-short audio (< 0.3 s) stays off.
        XCTAssertFalse(ScribeCafeAddonPolicy.isNoisy([Float](repeating: 0.1, count: 1_600)))

        // 3. Quiet speech: loud speech bursts alternating with very soft room silence (> 28 dB spread).
        var quiet = [Float](repeating: 0, count: 32_000)
        for i in 0..<32_000 {
            let phase = Float(i) * 2 * .pi * 440 / 16_000
            if (8_000..<24_000).contains(i) {
                quiet[i] = 0.25 * sin(phase)
            } else {
                quiet[i] = 0.0005 * sin(phase)
            }
        }
        XCTAssertFalse(ScribeCafeAddonPolicy.isNoisy(quiet))

        // 4. Cafe / noisy speech: steady broadband/tonal noise floor (~0.06) + speech (~0.18) -> spread ~10 dB <= 28 dB.
        var cafe = [Float](repeating: 0, count: 32_000)
        var rng: UInt32 = 0x1234_5678
        for i in 0..<32_000 {
            rng = rng &* 1_664_525 &+ 1_013_904_223
            let noise = (Float(rng >> 8) / Float(1 << 24) - 0.5) * 0.16
            let speech: Float = (8_000..<24_000).contains(i) ? 0.18 * sin(Float(i) * 2 * .pi * 320 / 16_000) : 0
            cafe[i] = noise + speech
        }
        XCTAssertTrue(ScribeCafeAddonPolicy.isNoisy(cafe))

        // 5. Voice Lock energy rows take precedence when >= 4 rows (320 ms) are present.
        var quietLock: [Float] = []
        var noisyLock: [Float] = []
        for step in 0..<10 {
            // Column 2 is log10(rms); 20 * (0.0 - (-2.0)) = 40 dB > 28 dB -> quiet.
            let qLevel: Float = step < 3 ? -2.0 : 0.0
            quietLock += [0.8, 0.8, qLevel, step < 3 ? 0 : 1]
            // 20 * (-0.3 - (-0.8)) = 10 dB <= 28 dB -> noisy.
            let nLevel: Float = step < 3 ? -0.8 : -0.3
            noisyLock += [0.4, 0.4, nLevel, 1]
        }
        XCTAssertFalse(ScribeCafeAddonPolicy.isNoisy(cafe, lock: quietLock))
        XCTAssertTrue(ScribeCafeAddonPolicy.isNoisy(quiet, lock: noisyLock))
    }

    func testLeadingEnglishSourceRoutesWhispersToWhisperClosures() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var normalReads = 0
            var whisperReads = 0
            var normalAhead = 0
            var whisperAhead = 0
            func bump(_ keyPath: ReferenceWritableKeyPath<Counter, Int>) {
                lock.withLock { self[keyPath: keyPath] += 1 }
            }
        }
        let counter = Counter()
        let whisperSteps = (0..<12).map { _ in
            WhisperMode.Step(spokenLong: 0.25, whisperedLong: 0.72, loudness: 0.05, isVoiced: true)
        }
        let voice = LeadingEarSource.Voice(mark: [Float](repeating: 0.1, count: 256), lock: [], whisperSteps: whisperSteps)
        let source = LeadingEnglishSource(
            voice: { _ in voice },
            hearAhead: { _, _ in counter.bump(\.normalAhead) },
            readWhisper: { _, _, _ in
                counter.bump(\.whisperReads)
                return "whispered text"
            },
            hearAheadWhisper: { _, _ in counter.bump(\.whisperAhead) },
            read: { _, _, _ in
                counter.bump(\.normalReads)
                return "normal text"
            }
        )
        let samples = [Float](repeating: 0.01, count: 16_000)
        let text = await source.reading(ofWhisper: samples, by: voice, knowing: "")
        await source.hearAhead(samples, recorded: samples)

        XCTAssertEqual(text, "whispered text")
        XCTAssertEqual(counter.whisperReads, 1)
        XCTAssertEqual(counter.normalReads, 0)
        XCTAssertEqual(counter.whisperAhead, 1)
        XCTAssertEqual(counter.normalAhead, 0)
    }
}
