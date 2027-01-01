import DictationCore
import LocalASR
import XCTest

/// The way from a take's samples to the parts that were whispered, on computed
/// sound. What the numbers behind it do is tested in `engine/tests/test_tone.c`.
final class OreWhisperFinderTests: XCTestCase {
    private static let rate = 16_000

    /// The same noise in every run.
    private struct Noise {
        private var seed: UInt32 = 29_419
        mutating func next() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / 8_388_608 - 1
        }
    }

    /// Eight seconds: an ordinary voice, and from 2.6 to 5 s a whisper, if `whispers`.
    private func take(speaks: Bool = true, whispers: Bool = true, loud: Float = 1) -> [Float] {
        var noise = Noise(), phase = 0.0
        var sound = (0..<8 * Self.rate).map { at -> Float in
            let time = Double(at) / Double(Self.rate)
            guard speaks, time < 2.2 || time >= 5.4 else { return 0.0005 * noise.next() }
            phase += 2 * .pi * (150 + 10 * sin(2 * .pi * 1.7 * time)) / Double(Self.rate)
            let voice = (0.14 + 0.1 * cos(2 * .pi * 3.2 * time)) * (sin(phase) + 0.6 * sin(4 * phase) + 0.25 * sin(10 * phase))
            return Float(voice) + 0.0005 * noise.next()
        }
        if whispers {
            // Four bands of noise that come and go like the sounds of speech.
            let bands = [650.0, 1_550, 2_750, 4_600].map { Float(-1.6 * cos(2 * .pi * $0 / Double(Self.rate))) }
            var before = [(Float, Float)](repeating: (0, 0), count: 4)
            for at in 0..<Int(2.4 * Double(Self.rate)) {
                let time = Double(at) / Double(Self.rate), breath = noise.next()
                var sum: Float = 0
                for band in bands.indices {
                    let value = 0.35 * breath - bands[band] * before[band].0 - 0.64 * before[band].1
                    before[band] = (value, before[band].0)
                    sum += Float(pow(0.5 + 0.5 * sin(2 * .pi * (1.7 + 0.91 * Double(band)) * time + Double(band) * 1.4), 4)) * value
                }
                sound[at + Int(2.6 * Double(Self.rate))] += 0.03 * Float(0.25 + 0.75 * (0.5 + 0.5 * sin(2 * .pi * 3.7 * time))) * sum
            }
        }
        return sound.map { min(1, max(-1, $0 * loud)) }
    }

    func testAWhisperBetweenSpokenWordsIsFoundWhereItIs() throws {
        let found = try XCTUnwrap(OreWhisperFinder.parts(of: take()))
        XCTAssertFalse(found.isWhole)
        XCTAssertEqual(found.parts.count, 1)
        let part = try XCTUnwrap(found.parts.first)
        XCTAssertEqual(part.lowerBound, 2.5, accuracy: 0.3)
        XCTAssertEqual(part.upperBound, 5.1, accuracy: 0.3)
    }

    func testAWholeTakeAndAnOrdinaryOneAreToldApart() throws {
        let whispered = try XCTUnwrap(OreWhisperFinder.parts(of: take(speaks: false)))
        XCTAssertTrue(whispered.isWhole)
        XCTAssertEqual(whispered.parts.count, 1)
        XCTAssertEqual(OreWhisperFinder.parts(of: take(whispers: false)), WhisperedParts(parts: [], isWhole: false))
    }

    func testWhereTheSoundIsNoUseNothingIsSaid() async {
        XCTAssertNil(OreWhisperFinder.parts(of: []))
        XCTAssertNil(OreWhisperFinder.parts(of: [0.1, 0.2]), "too short")
        XCTAssertNil(OreWhisperFinder.parts(of: [Float](repeating: 0, count: 48_000)), "silence")
        XCTAssertNil(OreWhisperFinder.parts(of: take(loud: 200)), "clipped")
        XCTAssertNil(OreWhisperFinder.parts(of: [Float](repeating: .nan, count: 48_000)))
        let sound = take()
        let forgotten = Task { () -> WhisperedParts? in
            while !Task.isCancelled { await Task.yield() }
            return OreWhisperFinder.parts(of: sound)
        }
        forgotten.cancel()
        let parts = await forgotten.value
        XCTAssertNil(parts, "the take was cancelled")
    }
}
