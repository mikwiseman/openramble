import DictationCore
import Foundation
@testable import LocalASR
import os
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

    func testDeadFirstMicrophoneKeepsTheNextLiveChannelLevel() throws {
        let keeper = try opened()
        var take = microphones(8_000)
        for channel in 1...2 {
            take[channel - 1] = Array(repeating: 0, count: take[0].count)
            let aimed = try XCTUnwrap(keeper.aim(take))
            XCTAssertEqual(loudness(aimed.sound) / loudness(take[channel]), 1, accuracy: 0.001)
        }
    }

    /// Its opinion of such a take would silence the person.
    func testADeadOrCoveredMicrophoneIsNotAskedForAnOpinion() throws {
        let keeper = try opened()
        let session = try XCTUnwrap(OreKeeperSession(keeper: keeper, sampleRate: 16_000, channels: 3))
        let take = microphones()
        XCTAssertNotNil(session.joinedWithSigns(planar: take, fddt: nil)?.signs)
        for left in [Float(0), 0.1] {
            var covered = take
            covered[0] = take[0].map { $0 * left }
            let other = try XCTUnwrap(session.joinedWithSigns(planar: covered, fddt: nil))
            XCTAssertNil(other.signs)
            XCTAssertEqual(other.sound, take[2], "the louder of the two that hear")
            for index in 1...2 {
                covered = take
                covered[index] = take[index].map { $0 * left }
                XCTAssertNil(session.joinedWithSigns(planar: covered, fddt: nil), "microphone 1 is read as ever")
            }
        }
    }

    func testSessionChecksRawFramesBeforeRoundingTo16kHz() throws {
        let keeper = try opened()
        let session = try XCTUnwrap(OreKeeperSession(keeper: keeper, sampleRate: 48_000, channels: 3))
        let raw = hum(4_802, 200, 0.01)
        XCTAssertNil(session.joinOffline(planar: [raw, Array(raw.dropLast()), raw], fddt: nil))
        XCTAssertEqual(session.joinOffline(planar: [raw, raw, raw], fddt: nil)?.count, 1_600)
        XCTAssertNil(OreKeeperSession(keeper: keeper, sampleRate: 44_100, channels: 3))
    }

    func testSessionDeclinesOlderWeightsThatNeedAnExplicitPlace() throws {
        guard let url = OreKeeper.bundledModelURL() else { throw XCTSkip("No bundled model") }
        var bytes = try LocalFile.read(url)
        // OREKEEP1 has the same weights but no usual seat at the end.
        bytes.removeLast(257 * 6 * MemoryLayout<Float>.size)
        bytes.replaceSubrange(0..<8, with: "OREKEEP1".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        let loader = OreKeeperLoader { OreKeeper(url: file) }
        XCTAssertNil(loader.load())
        XCTAssertNil(loader.loaded)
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
        let broken = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true }, keepers: missing)
        XCTAssertFalse(broken.aims())
        XCTAssertFalse(broken.isEnabled(), "without the file a take is one microphone's")

        let keepers = OreKeeperLoader()
        let on = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true }, keepers: keepers)
        XCTAssertFalse(on.aims(), "nobody waits for the file when a take begins")
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        XCTAssertTrue(on.aims())
        XCTAssertTrue(on.isEnabled(), "it needs no taught voice")
        XCTAssertEqual(on.joinMode(), .offline)

        let off = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in false }, keepers: keepers)
        XCTAssertFalse(off.isEnabled())
        XCTAssertEqual(off.joinMode(), .live)
    }

    /// "Only me" brings the three along, and takes them away with the next question.
    func testWhereTheVoiceIsKnownNobodyHasToAskForThem() throws {
        let keepers = OreKeeperLoader()
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { knowsVoice in knowsVoice }, keepers: keepers)
        let whisper = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, 0]))
        provider.setWhisperListener { _ in }
        for knowsVoice in [false, true, false] {
            provider.knowsVoice = knowsVoice
            XCTAssertEqual(provider.aims(), knowsVoice)
            XCTAssertEqual(provider.isEnabled(), knowsVoice)
            XCTAssertEqual(provider.joinMode(), knowsVoice ? .offline : .live)
            XCTAssertEqual(provider.afterWriting([0.1], signs: [whisper]) != nil, knowsVoice)
        }
    }

    /// Whether somebody whispers it says without the switch, too, and opens its file for that: the take is over.
    func testItSaysWhatOneMicrophoneHeardWithoutTheSwitch() throws {
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let keepers = OreKeeperLoader(open: {
            opened.withLock { $0 += 1 }
            return OreKeeper.openBundled()
        })
        let off = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in false }, keepers: keepers)
        let hum = microphones()[0]
        XCTAssertNil(off.signs(ofOneMicrophone: [Float](repeating: 0.01, count: OreKeeper.longest + 1)))
        XCTAssertEqual(opened.withLock { $0 }, 0, "nobody opens it for a take that is too long")
        let signs = off.signs(ofOneMicrophone: hum)
        XCTAssertEqual(opened.withLock { $0 }, 1)
        XCTAssertFalse(off.aims(), "and it aims nothing all the same")
        try XCTSkipIf(keepers.loaded == nil, "the weights are not in this copy")
        XCTAssertNotNil(signs)
        XCTAssertNotNil(off.signs(ofOneMicrophone: hum))
        XCTAssertEqual(opened.withLock { $0 }, 1)
    }

    /// The finished take waits for the paste. A deletion in between installs a new listener.
    func testAnOldWhisperCannotReachANewListener() throws {
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true })
        let whisper = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, 0]))
        let heard = OSAllocatedUnfairLock(initialState: [Int]())
        provider.setWhisperListener { _ in heard.withLock { $0.append(1) } }
        let deliver = try XCTUnwrap(provider.afterWriting([0.1], signs: [whisper]))
        provider.setWhisperListener { _ in heard.withLock { $0.append(2) } }
        deliver()
        provider.heard([0.2], signs: [whisper])
        XCTAssertEqual(heard.withLock { $0 }, [1, 2])
    }

    /// Only what was aimed and whispered can lead the next whisper, and its first seconds are enough.
    func testOnlyAnAimedWhisperIsHandedOn() throws {
        let keepers = OreKeeperLoader(), handed = OSAllocatedUnfairLock(initialState: [Int]())
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true }, keepers: keepers)
        provider.setWhisperListener { samples in handed.withLock { $0.append(samples.count) } }
        let whisper = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, 0])), voice = try XCTUnwrap(AimSigns([0, 0, 0, 1, 0, 0]))
        let seconds = { [Float](repeating: 0, count: $0 * 16_000) }
        provider.heard(seconds(4), signs: [voice])
        provider.heard(seconds(4), signs: [])
        provider.heard(seconds(40), signs: [voice, whisper])
        // Beside louder colleagues nobody knows whose voice is left.
        provider.heard(seconds(4), signs: [try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, -3]))])
        XCTAssertEqual(handed.withLock { $0 }, [])
        provider.heard(seconds(4), signs: [whisper])
        provider.heard(seconds(40), signs: [whisper, voice])
        XCTAssertEqual(handed.withLock { $0 }, [4 * 16_000, Int(LastWhisper.longest) * 16_000])
    }

    /// Every take has the three where they are, however it is spoken. A lesson learns how one
    /// microphone hears the person, and teaches nothing about the next whisper.
    func testEveryTakeButALessonHasTheThreeMicrophones() throws {
        let joined = OreThreeMicProvider(isEnabled: { true })
        XCTAssertFalse(joined.isEnabled(), "the older way needs a voice to go by")
        joined.knowsVoice = true
        XCTAssertTrue(joined.isEnabled())
        XCTAssertTrue(joined.wantsThreeMicrophones())
        joined.hearsOneMicrophone = true
        XCTAssertFalse(joined.wantsThreeMicrophones())

        let keepers = OreKeeperLoader(), handed = OSAllocatedUnfairLock(initialState: 0)
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        let aimed = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true }, keepers: keepers)
        aimed.setWhisperListener { _ in handed.withLock { $0 += 1 } }
        XCTAssertTrue(aimed.wantsThreeMicrophones())
        aimed.hearsOneMicrophone = true
        XCTAssertTrue(aimed.isEnabled(), "a call makes the MacBook quiet, and that is still put right")
        XCTAssertFalse(aimed.wantsThreeMicrophones())
        let whisper = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, 0])), take = [Float](repeating: 0, count: 32_000)
        aimed.heard(take, signs: [whisper])
        XCTAssertEqual(handed.withLock { $0 }, 0)
        aimed.hearsOneMicrophone = false
        XCTAssertTrue(aimed.wantsThreeMicrophones())
        aimed.heard(take, signs: [whisper])
        XCTAssertEqual(handed.withLock { $0 }, 1)
    }

    /// 48 kHz as the MacBook gives them: the aimed sound is exactly the take at 16 kHz.
    func testATakeOfTheMacBookIsAimedWholeAndUpToAPause() throws {
        let keepers = OreKeeperLoader()
        try XCTSkipIf(keepers.load() == nil, "the weights are not in this copy")
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true }, keepers: keepers)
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
