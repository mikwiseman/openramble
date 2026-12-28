import DictationCore
import Foundation
@testable import LocalASR
import XCTest

/// The small network that aims the MacBook's three microphones: where it works,
/// and that a take is never lost to it.
final class OreKeeperTests: XCTestCase {
    private func hum(_ count: Int, _ pitch: Double, _ loud: Double, delay: Int = 0) -> [Float] {
        (0..<count).map { Float(loud * sin(2 * .pi * pitch * Double($0 - delay) / 16_000) * (0.6 + 0.4 * sin(Double($0) / 1_700))) }
    }

    /// A copy of the code without the weights has nothing to test here. Where the
    /// file lies, it has to open.
    private func opened() throws -> OreKeeper {
        try XCTSkipIf(OreKeeper.bundledModelURL() == nil, "the weights are not in this copy")
        return try XCTUnwrap(OreKeeper.openBundled(), "aim-at-me.bin does not open")
    }

    private func microphones(_ count: Int = 32_000) -> [[Float]] {
        [hum(count, 220, 0.01), hum(count, 220, 0.009, delay: 2), hum(count, 220, 0.011, delay: 1)]
    }

    private func loudness(_ sound: [Float]) -> Double {
        (sound.reduce(0) { $0 + Double($1) * Double($1) } / Double(sound.count)).squareRoot()
    }

    func testTheWeightsAreInTheAppAndTheSoundKeepsItsLengthAndLoudness() throws {
        let keeper = try opened()
        let take = microphones()
        let aimed = try XCTUnwrap(keeper.aim(take))
        XCTAssertEqual(aimed.sound.count, take[0].count)
        XCTAssertEqual(loudness(aimed.sound) / loudness(take[0]), 1, accuracy: 0.001)
        let signs = aimed.signs
        let sum = signs.whisperBeside + signs.whisperAlone + signs.voiceBeside + signs.voiceAlone + signs.nobody
        XCTAssertEqual(sum, 1, accuracy: 0.001)
        XCTAssertEqual(keeper.aim(take)?.sound, aimed.sound, "the same take twice")
    }

    /// Whatever it can't aim stays the first microphone's.
    func testWhatItCannotAimItLeavesAlone() throws {
        let keeper = try opened()
        XCTAssertNil(keeper.aim([]))
        XCTAssertNil(keeper.aim([[], [], []]))
        XCTAssertNil(keeper.aim(Array(microphones().prefix(2))))
        XCTAssertNil(keeper.aim([hum(1_600, 200, 0.1), hum(1_600, 200, 0.1), hum(1_599, 200, 0.1)]))
        let tooLong = [Float](repeating: 0.01, count: OreKeeper.longest + 1)
        XCTAssertNil(keeper.aim([tooLong, tooLong, tooLong]))
        var broken = microphones()
        broken[1][500] = .nan
        if let aimed = keeper.aim(broken) { XCTAssertTrue(aimed.sound.allSatisfy(\.isFinite)) }
        XCTAssertNil(OreKeeper(url: URL(fileURLWithPath: "/nowhere/aim-at-me.bin")))
    }

    /// Off, or before its file is open, the microphones do what they did before.
    func testItAimsOnlyWhenSwitchedOnAndOpen() throws {
        let missing = OreKeeperLoader(open: { nil })
        XCTAssertNil(missing.load())
        let broken = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { true }, keepers: missing)
        XCTAssertFalse(broken.aims())
        XCTAssertFalse(broken.isEnabled(), "without the file a take is one microphone's")

        let keepers = OreKeeperLoader()
        let on = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { true }, keepers: keepers)
        XCTAssertFalse(on.aims(), "nobody waits for the file when a take begins")
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        XCTAssertTrue(on.aims())
        XCTAssertTrue(on.isEnabled(), "it needs no taught voice")
        XCTAssertEqual(on.joinMode(), .offline)

        let off = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { false }, keepers: keepers)
        XCTAssertFalse(off.isEnabled())
        XCTAssertEqual(off.joinMode(), .live)
    }

    /// 48 kHz as the MacBook gives them: the aimed sound is exactly the take at 16 kHz.
    func testATakeOfTheMacBookIsAimedWholeAndUpToAPause() throws {
        let keepers = OreKeeperLoader()
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { true }, keepers: keepers)
        let session = try XCTUnwrap(provider.openSession(sampleRate: 48_000, channels: 3))
        XCTAssertFalse(session.needsVoiceLockMarks)
        XCTAssertTrue(session.joinsWhispers)
        let take = (0..<3).map { index in
            (0..<96_003).map { Float(0.01 * sin(2 * .pi * 300 * Double($0 - index) / 48_000)) }
        }
        let whole = try XCTUnwrap(session.joinedWithSigns(planar: take, fddt: nil))
        XCTAssertEqual(whole.sound.count, 32_001)
        XCTAssertNotNil(whole.signs)
        XCTAssertEqual(session.joinOffline(planar: take.map { Array($0[..<48_000]) }, fddt: nil)?.count, 16_000)
        XCTAssertNil(provider.openSession(sampleRate: 48_000, channels: 2), "another device")
        XCTAssertNil(provider.openSession(sampleRate: 44_100, channels: 3))
    }
}
