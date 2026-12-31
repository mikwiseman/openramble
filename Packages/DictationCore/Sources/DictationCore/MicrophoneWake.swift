import Foundation

/// Says when a microphone that was just opened really hears the room.
///
/// The built-in microphone of a MacBook gives about 20 ms of sound, fades to
/// nothing, and has the room back 180 ms after its first sample, whatever
/// opened it. A word said into that hole is gone, so nothing may ask for one
/// yet (research/first-word-2026-10 in pull request 80).
///
/// It judges the level of each 10 ms. On the 80 takes measured in October 2026
/// it answers 0 to 30 ms after the room is back, 20 in the middle, and never
/// before it. A microphone with no such hole is awake after 80 ms.
///
/// Pure: samples in, an answer out. The time it knows is the sound it was given.
public struct MicrophoneWake: Sendable {
    /// 10 ms at the 16 kHz every take is recorded at.
    static let blockSamples = 160
    /// In dBFS. The hole's floor lies near -180. A microphone that hears can be
    /// very quiet too, with its gain turned down, but not this quiet.
    static let deadLevel = -110.0
    /// In dB. The fade and the return move by more than this within a few
    /// blocks, and a quiet room stays within it.
    private static let step = 15.0
    /// Blocks to listen for the fade: at 80 ms it is 50 dB deep.
    private static let look = 8
    /// Blocks to listen when the sound did fall: a word spoken at once can
    /// hide the fade at 80 ms, and at 140 ms it hardly can.
    private static let longLook = 14
    /// Blocks after which it is awake whatever it hears: a muted microphone
    /// may stay silent for good.
    private static let limit = 40
    /// Blocks after which a Bluetooth headset is awake even if its call link
    /// still hands over digital silence (4.5 s, matching `CaptureStreamHealth`'s
    /// Bluetooth startup allowance for HFP/SCO bringup).
    static let bluetoothLimit = 450

    private let kind: MicrophoneKind
    private var energy = 0.0
    private var samplesInBlock = 0
    private var blocks = 0
    private var loudest = -Double.infinity
    private var previous = -Double.infinity
    private var wasDead = false
    private var isAwake = false

    public init(kind: MicrophoneKind = .other) {
        self.kind = kind
    }

    /// The next samples of the microphone, 16 kHz, in any portions.
    /// True once: when it is awake.
    public mutating func hear(_ samples: [Float]) -> Bool {
        guard !isAwake else { return false }
        for sample in samples {
            energy += Double(sample) * Double(sample)
            samplesInBlock += 1
            guard samplesInBlock == Self.blockSamples else { continue }
            isAwake = isAwake(at: 10 * log10(energy / Double(Self.blockSamples)))
            if isAwake { return true }
            energy = 0
            samplesInBlock = 0
        }
        return false
    }

    private mutating func isAwake(at level: Double) -> Bool {
        defer { previous = level }
        blocks += 1
        loudest = max(loudest, level)
        let cap = kind == .bluetooth ? Self.bluetoothLimit : Self.limit
        if blocks >= cap { return true }
        if level < Self.deadLevel {
            wasDead = true
            return false
        }
        // Back from the hole once it no longer climbs.
        if wasDead { return level - previous < Self.step }
        return blocks >= Self.longLook || (blocks >= Self.look && level > loudest - Self.step)
    }
}
