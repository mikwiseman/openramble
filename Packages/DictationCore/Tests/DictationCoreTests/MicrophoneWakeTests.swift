import XCTest
@testable import DictationCore

/// When the panel may say "listening".
final class MicrophoneWakeTests: XCTestCase {
    /// How loud a room is, in dBFS, as the takes of October 2026 had it.
    private static let room = -63.0

    /// The built-in microphone of a MacBook Pro against the room it settles
    /// at, in 10 ms from its first sample: the median of 40 takes.
    private static let dip: [Double] = [
        -1, -8, -19, -25, -33, -41, -51, -59, -66, -75, -84, -92,
        -99, -108, -117, -86, -49, -25, -12, -4, -1, 0, 0, -1,
    ]

    /// One of the 40 began when the sound was fading already.
    private static let dipHalfOver: [Double] = [
        -68, -77, -88, -96, -102, -110, -120, -74, -42, -22, -11, -1, 0, -2, 1, 0,
    ]

    /// Sound of these levels, 10 ms each, the last one held for a second.
    private func sound(_ levels: [Double]) -> [Float] {
        let held = levels + Array(repeating: levels.last ?? 0, count: 100)
        return held.flatMap { level in
            let height = Float(pow(10, level / 20))
            return (0..<MicrophoneWake.blockSamples).map { $0.isMultiple(of: 2) ? height : -height }
        }
    }

    /// Milliseconds from the first sample to the moment the microphone is
    /// awake, when it hands over `cycle` samples at a time.
    private func wakes(
        after sound: [Float],
        cycle: Int = MicrophoneWake.blockSamples,
        kind: MicrophoneKind = .other
    ) -> Int? {
        var wake = MicrophoneWake(kind: kind)
        for start in stride(from: 0, to: sound.count, by: cycle) {
            let end = min(start + cycle, sound.count)
            if wake.hear(Array(sound[start..<end])) { return end / 16 }
        }
        return nil
    }

    private func wakes(after levels: [Double], kind: MicrophoneKind = .other) -> Int? {
        wakes(after: sound(levels), kind: kind)
    }

    func testTheBuiltInMicrophoneIsAwakeWhenTheRoomIsBack() {
        // Within 20 dB of the room from 180 ms, within 10 dB from 190 ms.
        XCTAssertEqual(wakes(after: Self.dip.map { $0 + Self.room }), 190)
        XCTAssertEqual(wakes(after: Self.dip.map { $0 - 40 }), 190, "a loud room fades and returns with it")
        // Back from 100 ms.
        XCTAssertEqual(wakes(after: Self.dipHalfOver.map { $0 + Self.room }), 110)
    }

    func testAMicrophoneThatHearsAtOnceIsAwakeAfterEightyMilliseconds() {
        XCTAssertEqual(wakes(after: [Self.room]), 80)
        XCTAssertEqual(wakes(after: [-63, -59, -66, -61, -68, -60, -65, -67, -62]), 80, "a room is never quite even")
        XCTAssertEqual(wakes(after: [-105]), 80, "a very quiet microphone is not a sleeping one")
    }

    func testAKeyClickIsNotTheFade() {
        let click = [-63.0, -30, -41, -55, -63]
        XCTAssertEqual(wakes(after: click), 140, "louder than the room behind it, so it is watched a little longer")
    }

    /// Somebody talks from the first moment on, louder than the room by far:
    /// 80 ms in, the fading word still sounds like a quiet one.
    func testAWordSpokenIntoTheFadeDoesNotPassForAnAwakeMicrophone() {
        let word: [Double] = [-60, -52, -44, -36, -30, -25, -22, -20]
        let spoken = Self.dip.indices.map { Self.dip[$0] + (word.indices.contains($0) ? word[$0] : -20) }
        XCTAssertGreaterThan(spoken[7], MicrophoneWake.deadLevel, "or the fade would be plain to see")
        XCTAssertEqual(wakes(after: spoken), 190)

        // The same word where nothing fades.
        XCTAssertEqual(wakes(after: word), 80)
    }

    func testAMutedMicrophoneIsNotWaitedForLongerThanTheLimit() {
        XCTAssertEqual(wakes(after: [-.infinity]), 400)
        XCTAssertEqual(wakes(after: [-130]), 400)
    }

    /// A headset hands over zeros until its call link is up.
    func testSoundAfterDigitalSilenceIsAnAwakeMicrophone() {
        XCTAssertEqual(wakes(after: Array(repeating: -.infinity, count: 15) + [Self.room]), 170)
    }

    /// Bluetooth HFP/SCO bringup often hands over digital zeros for 0.5-2.0 s.
    /// Lighting the red listening sign at 400 ms asks the person to speak into
    /// zeros and loses their first words.
    func testBluetoothHeadsetWaitsPastFourHundredMillisecondsOfDigitalZeros() {
        let zeros900ms = Array(repeating: -Double.infinity, count: 90)
        XCTAssertEqual(wakes(after: zeros900ms + [Self.room], kind: .bluetooth), 920)
        let neverHears = Array(repeating: -Double.infinity, count: MicrophoneWake.bluetoothLimit + 10)
        XCTAssertEqual(wakes(after: neverHears, kind: .bluetooth), MicrophoneWake.bluetoothLimit * 10)
    }

    func testItWakesOnceHoweverTheSoundIsCut() {
        let sound = sound(Self.dip.map { $0 + Self.room })
        // 512 frames of 48 kHz are 170 or 171 samples here.
        XCTAssertEqual(wakes(after: sound, cycle: 171), 192)
        XCTAssertEqual(wakes(after: sound, cycle: 1), 190)
        XCTAssertEqual(wakes(after: sound, cycle: sound.count), sound.count / 16)

        var wake = MicrophoneWake()
        XCTAssertFalse(wake.hear([]))
        XCTAssertTrue(wake.hear(sound))
        XCTAssertFalse(wake.hear(sound), "said once")
    }
}
